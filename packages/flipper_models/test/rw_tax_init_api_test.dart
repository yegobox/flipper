import 'dart:async';
import 'dart:convert';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/ebm_init_errors.dart';
import 'package:flipper_models/rw_tax.dart';
import 'package:flipper_services/keypad_service.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/rw_tax_init_api_test.dart
//
// Re-initialize EBM (`initApi`): the token is optional, a missing branch and
// RRA's own refusal are typed, and nothing it waits on can hang the dialog.

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockKeyPad extends Mock implements KeyPadService {}

/// Records what initApi sent and answers with [handler].
class _Client extends http.BaseClient {
  _Client(this.handler);

  final Future<http.StreamedResponse> Function(http.BaseRequest) handler;
  final requests = <http.BaseRequest>[];
  bool closed = false;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) {
    requests.add(request);
    return handler(request);
  }

  @override
  void close() => closed = true;
}

http.StreamedResponse _json(Map<String, dynamic> body, {int status = 200}) =>
    http.StreamedResponse(Stream.value(utf8.encode(jsonEncode(body))), status);

void main() {
  late _MockDb db;
  late _MockBox box;
  late _Client client;
  final previousClient = ebmInitHttpClient;
  final previousRequestTimeout = ebmInitRequestTimeout;
  final previousLookupTimeout = ebmRowLookupTimeout;

  Ebm ebmRow() => Ebm(
    bhfId: '00',
    tinNumber: 999909695,
    dvcSrlNo: 'dvc',
    taxServerUrl: 'https://tax.example/',
    businessId: 'biz1',
    branchId: 'b1',
    mrc: 'mrc',
  );

  Future<BusinessInfo> init() =>
      RWTax().initApi(tinNumber: '999909695', bhfId: '00', dvcSrlNo: 'dvc');

  setUp(() async {
    await getIt.reset();
    db = _MockDb();
    box = _MockBox();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<KeyPadService>(_MockKeyPad());
    getIt.registerSingleton<SyncStrategy>(
      SyncStrategy(capella: db, cloudSync: db),
      instanceName: 'strategy',
    );
    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.readString(key: 'bearerToken')).thenReturn(null);
    when(
      () => db.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) async => ebmRow());
    client = _Client(
      (_) async => _json({'resultCd': '901', 'resultMsg': 'Invalid device'}),
    );
    ebmInitHttpClient = () => client;
  });

  tearDown(() async {
    ebmInitHttpClient = previousClient;
    ebmInitRequestTimeout = previousRequestTimeout;
    ebmRowLookupTimeout = previousLookupTimeout;
    await getIt.reset();
  });

  test(
    'with no branch it throws EbmNoActiveBranch and sends nothing',
    () async {
      when(() => box.getBranchId()).thenReturn(null);

      await expectLater(init(), throwsA(isA<EbmNoActiveBranch>()));
      expect(client.requests, isEmpty);
    },
  );

  test("RRA's refusal is EbmInitRejected with its code and message", () async {
    await expectLater(
      init(),
      throwsA(
        isA<EbmInitRejected>()
            .having((e) => e.resultCd, 'resultCd', '901')
            .having((e) => e.message, 'message', 'Invalid device'),
      ),
    );
    final request = client.requests.single;
    expect(
      request.url.toString(),
      'https://tax.example/initializer/selectInitInfo',
    );
    expect(client.closed, isTrue);
  });

  test('sends no Authorization header without a token', () async {
    await expectLater(init(), throwsA(isA<EbmInitRejected>()));
    expect(client.requests.single.headers.containsKey('Authorization'), false);
  });

  test('sends the token as Authorization when the box has one', () async {
    when(() => box.readString(key: 'bearerToken')).thenReturn('Bearer t0k');

    await expectLater(init(), throwsA(isA<EbmInitRejected>()));
    expect(client.requests.single.headers['Authorization'], 'Bearer t0k');
  });

  test('an EBM row lookup that never ends times out as unreachable', () async {
    ebmRowLookupTimeout = const Duration(milliseconds: 50);
    when(
      () => db.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) => Completer<Ebm?>().future);

    final error = await init().then<Object?>((_) => null, onError: (e) => e);
    expect(error, isA<TimeoutException>());
    expect(classifyEbmInitError(error!), EbmInitFailure.unreachable);
    expect(client.requests, isEmpty);
  });

  test(
    'a VSDC that never answers times out and the client is closed',
    () async {
      ebmInitRequestTimeout = const Duration(milliseconds: 50);
      client = _Client((_) => Completer<http.StreamedResponse>().future);

      await expectLater(init(), throwsA(isA<TimeoutException>()));
      expect(client.closed, isTrue);
    },
  );

  test('a body that never finishes times out too', () async {
    ebmInitRequestTimeout = const Duration(milliseconds: 50);
    client = _Client(
      (_) async =>
          http.StreamedResponse(StreamController<List<int>>().stream, 200),
    );

    await expectLater(init(), throwsA(isA<TimeoutException>()));
  });

  test('an HTML error page is not mistaken for RRA', () async {
    client = _Client(
      (_) async => http.StreamedResponse(
        Stream.value(utf8.encode('<html>502 Bad Gateway</html>')),
        502,
      ),
    );

    final error = await init().then<Object?>((_) => null, onError: (e) => e);
    expect(error, isNot(isA<EbmInitRejected>()));
    expect(classifyEbmInitError(error!), EbmInitFailure.other);
  });

  test('a connection failure is unreachable', () {
    expect(
      classifyEbmInitError(http.ClientException('Connection refused')),
      EbmInitFailure.unreachable,
    );
    expect(
      classifyEbmInitError(Exception('Ebm not found for branch b1')),
      EbmInitFailure.other,
    );
  });
}
