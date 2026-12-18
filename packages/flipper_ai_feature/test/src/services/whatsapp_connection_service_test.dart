import 'dart:convert';

import 'package:flipper_ai_feature/src/services/whatsapp_connection_service.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/whatsapp_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository.dart';

class _MockWhatsAppService extends Mock implements WhatsAppService {}

class _MockRepository extends Mock implements Repository {}

void main() {
  var closed = 0;

  WhatsAppConnectionService service({
    Map<String, dynamic>? status,
    Object? openError,
    int statusCode = 200,
    Future<String?> Function()? legacy,
  }) =>
      WhatsAppConnectionService(
        whatsappService: _MockWhatsAppService(),
        repository: _MockRepository(),
        legacyPhone: legacy ?? () async => null,
        openClient: (branch) async {
          if (openError != null) throw openError;
          return WhatsAppBranchClient(
            branch: branch,
            base: 'https://connector.example/',
            client: _ClosingClient(
              MockClient(
                (_) async => http.Response(jsonEncode(status), statusCode),
              ),
              () => closed++,
            ),
          );
        },
      );

  setUp(() => closed = 0);

  test("the branch's own number comes first", () async {
    final state = await service(
      status: {'connected': true, 'phone_number_id': '321'},
      legacy: () async => 'old',
    ).getConnectionState(branchId: 'b1');
    expect(state.isConnected, isTrue);
    expect(state.phoneNumberId, '321');
    expect(state.branchId, 'b1');
    expect(state.legacy, isFalse);
    expect(state.senderPhone, '321');
    expect(closed, 1);
  });

  test('a shop connected the old way keeps its inbox', () async {
    final state = await service(
      status: {'connected': false},
      legacy: () async => 'old',
    ).getConnectionState(branchId: 'b1');
    expect(state.isConnected, isTrue);
    expect(state.phoneNumberId, 'old');
    expect(state.legacy, isTrue);
    // The connector refuses the number header for an unlinked branch.
    expect(state.senderPhone, isNull);
  });

  test('an unreachable connector still finds the old connection', () async {
    final state = await service(
      statusCode: 503,
      legacy: () async => 'old',
    ).getConnectionState(branchId: 'b1');
    expect(state.legacy, isTrue);
    expect(state.failure, isNull);
  });

  test('nothing connected: disconnected, with the reason', () async {
    final none = await service(
      status: {'connected': true, 'phone_number_id': ''},
      legacy: () async => '',
    ).getConnectionState(branchId: 'b1');
    expect(none.isConnected, isFalse);
    expect(none.failure, isNull);

    final down = await service(statusCode: 503).getConnectionState(
      branchId: 'b1',
    );
    expect(down.isConnected, isFalse);
    expect(
      (down.failure as WhatsAppSetupError).code,
      WhatsAppSetupErrorCode.unavailable,
    );
    expect(down.error, contains('unavailable'));
  });

  test('Local mode never reads the old connection', () async {
    var asked = false;
    final state = await service(
      openError: const WhatsAppSetupError(WhatsAppSetupErrorCode.needsCloud),
      legacy: () async {
        asked = true;
        return 'old';
      },
    ).getConnectionState();
    expect(asked, isFalse);
    expect(state.isConnected, isFalse);
    expect(
      (state.failure as WhatsAppSetupError).code,
      WhatsAppSetupErrorCode.needsCloud,
    );
  });

  test('a failing or slow old-connection lookup never blocks', () async {
    final failing = await service(
      status: {'connected': false},
      legacy: () async => throw StateError('no business'),
    ).getConnectionState(branchId: 'b1');
    expect(failing.isConnected, isFalse);

    final slow = await service(
      status: {'connected': false},
      legacy: () => Future<String?>.delayed(
        const Duration(seconds: 6),
        () => 'old',
      ),
    ).getConnectionState(branchId: 'b1');
    expect(slow.isConnected, isFalse);
  });

  test('by default a read without a branch fails as a setup error', () async {
    final state = await WhatsAppConnectionService(
      whatsappService: _MockWhatsAppService(),
      repository: _MockRepository(),
      legacyPhone: () async => null,
    ).getConnectionState();
    expect(state.isConnected, isFalse);
    expect(state.failure, isA<WhatsAppSetupError>());
  });

  test('by default it uses the app repository, which must be set up', () {
    expect(
      () => WhatsAppConnectionService(whatsappService: _MockWhatsAppService()),
      throwsStateError,
    );
  });

  test('copyWith keeps the branch and the legacy flag', () {
    const state = WhatsAppConnectionState(
      isConnected: true,
      phoneNumberId: 'old',
      branchId: 'b1',
      legacy: true,
    );
    final loading = state.copyWith(isLoading: true);
    expect(loading.branchId, 'b1');
    expect(loading.legacy, isTrue);
    expect(loading.isLoading, isTrue);
  });
}

class _ClosingClient extends http.BaseClient {
  _ClosingClient(this._inner, this._onClose);
  final http.Client _inner;
  final void Function() _onClose;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) =>
      _inner.send(request);

  @override
  void close() {
    _onClose();
    _inner.close();
  }
}
