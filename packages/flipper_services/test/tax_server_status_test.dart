import 'dart:async';

import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/providers/ebm_provider.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/status.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/all_models.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/tax_server_status_test.dart
//
// The tax server banner used to treat anything but 200 as "down". A VSDC's
// base URL (turbo.yegobox.com) answers 302/404 by design, so the banner was a
// false alarm on every EBM branch.

class _MockBox extends Mock implements LocalStorage {}

class _MockStrategy extends Mock implements SyncStrategy {}

class _MockDb extends Mock implements DatabaseSyncInterface {}

class _MockClient extends Mock implements http.Client {}

const _taxUrl = 'https://vsdc.example.test/';
const _downMsg = 'Tax Server is down';

void main() {
  late _MockBox box;
  late _MockDb db;
  late _MockClient client;

  setUpAll(() {
    registerFallbackValue(http.Request('GET', Uri.parse(_taxUrl)));
  });

  setUp(() async {
    await getIt.reset();
    box = _MockBox();
    db = _MockDb();
    client = _MockClient();
    final strategy = _MockStrategy();
    when(() => strategy.current).thenReturn(db);
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');

    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.stopTaxService()).thenReturn(false);
    when(() => box.vatEnabled()).thenReturn(true);
    when(() => box.getServerUrl()).thenAnswer((_) async => _taxUrl);
    when(
      () => box.writeBool(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => box.writeString(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => db.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer(
      (_) async => Ebm(
        mrc: 'WIS00253379',
        bhfId: '01',
        tinNumber: 108754813,
        dvcSrlNo: '1351571294',
        userId: 'u1',
        taxServerUrl: _taxUrl,
        businessId: 'biz',
        branchId: 'b1',
        vatEnabled: true,
      ),
    );
  });

  tearDown(() async => getIt.reset());

  StatusAppBarForWindowsAndWeb status() => StatusAppBarForWindowsAndWeb(
    httpClient: client,
    taxServerTimeout: const Duration(milliseconds: 50),
  );

  http.StreamedResponse streamed(int statusCode) =>
      http.StreamedResponse(Stream.value(const <int>[]), statusCode);

  void answer(int statusCode) {
    when(
      () => client.send(any()),
    ).thenAnswer((_) async => streamed(statusCode));
  }

  for (final code in [200, 302, 404]) {
    test('HTTP $code means the server answers: no banner', () async {
      answer(code);
      final s = status();
      s.statusText.value = _downMsg;

      await s.checkTaxServerStatus();

      expect(s.statusText.value, '');
      expect(s.statusColor.value, Colors.black);
    });
  }

  for (final code in [502, 503, 504]) {
    test('HTTP $code is a gateway error: banner', () async {
      answer(code);
      final s = status();

      await s.checkTaxServerStatus();

      expect(s.statusText.value, _downMsg);
      expect(s.statusColor.value, Colors.red);
    });
  }

  test('a network error shows the banner', () async {
    when(
      () => client.send(any()),
    ).thenThrow(http.ClientException('connection refused'));
    final s = status();

    await s.checkTaxServerStatus();

    expect(s.statusText.value, _downMsg);
  });

  test('a request past the timeout shows the banner', () async {
    final never = Completer<http.StreamedResponse>();
    when(() => client.send(any())).thenAnswer((_) => never.future);
    final s = status();

    await s.checkTaxServerStatus();

    expect(s.statusText.value, _downMsg);
  });

  test('a check in flight makes the next one a no-op', () async {
    final pending = Completer<http.StreamedResponse>();
    when(() => client.send(any())).thenAnswer((_) => pending.future);
    final s = StatusAppBarForWindowsAndWeb(httpClient: client);

    final first = s.checkTaxServerStatus();
    // Let the first check reach its (hung) request.
    await pumpEventQueue();
    await s.checkTaxServerStatus();
    verify(() => client.send(any())).called(1);

    pending.complete(streamed(302));
    await first;

    // Once it lands, the next tick probes again.
    answer(503);
    await s.checkTaxServerStatus();
    verify(() => client.send(any())).called(1);
    expect(s.statusText.value, _downMsg);
  });

  test('a 302 counts as up even when its target is unreachable', () async {
    // Following the redirect would land on a host that refuses the
    // connection; the probe must judge the tax server's own answer.
    when(() => client.send(any())).thenAnswer((invocation) async {
      final request = invocation.positionalArguments.single as http.BaseRequest;
      if (request.followRedirects) {
        throw http.ClientException('redirect target refused the connection');
      }
      return streamed(302);
    });
    final s = status();
    s.statusText.value = _downMsg;

    await s.checkTaxServerStatus();

    expect(s.statusText.value, '');
    final sent =
        verify(() => client.send(captureAny())).captured.single
            as http.BaseRequest;
    expect(sent.followRedirects, isFalse);
    expect(sent.method, 'GET');
    expect(sent.url, Uri.parse(_taxUrl));
  });

  test(
    'on the web the browser follows redirects: 302 still means up',
    () async {
      // BrowserClient throws on a redirect when followRedirects is false, so
      // the web keeps the default and judges what the browser lands on.
      when(() => client.send(any())).thenAnswer((invocation) async {
        final request =
            invocation.positionalArguments.single as http.BaseRequest;
        if (!request.followRedirects) {
          throw http.ClientException('redirect blocked by BrowserClient');
        }
        return streamed(302);
      });
      final s = StatusAppBarForWindowsAndWeb(httpClient: client, web: true);
      s.statusText.value = _downMsg;

      await s.checkTaxServerStatus();

      expect(s.statusText.value, '');
      final sent =
          verify(() => client.send(captureAny())).captured.single
              as http.BaseRequest;
      expect(sent.followRedirects, isTrue);
    },
  );

  test('native mode keeps followRedirects false', () async {
    answer(302);
    final s = StatusAppBarForWindowsAndWeb(httpClient: client, web: false);

    await s.checkTaxServerStatus();

    final sent =
        verify(() => client.send(captureAny())).captured.single
            as http.BaseRequest;
    expect(sent.followRedirects, isFalse);
    expect(s.statusText.value, isNot(_downMsg));
  });

  void ebmRow(Ebm? row) {
    when(
      () => db.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer((_) async => row);
  }

  test('an EBM branch that is not VAT-registered is still probed', () async {
    ebmRow(
      Ebm(
        mrc: 'WIS00253379',
        bhfId: '01',
        tinNumber: 108754813,
        dvcSrlNo: '1351571294',
        taxServerUrl: _taxUrl,
        businessId: 'biz',
        branchId: 'b1',
        vatEnabled: false,
        ebmEnabled: true,
      ),
    );
    answer(503);
    final s = status();

    await s.checkTaxServerStatus();

    expect(s.statusText.value, _downMsg);
    // The box keeps VAT registration, not "EBM on", with its branch.
    verify(() => box.writeBool(key: 'vatEnabled', value: false)).called(1);
    verify(
      () => box.writeString(key: vatEnabledBranchIdKey, value: 'b1'),
    ).called(1);
  });

  test('EBM switched off clears the banner without a probe', () async {
    ebmRow(
      Ebm(
        mrc: 'WIS00253379',
        bhfId: '01',
        tinNumber: 108754813,
        dvcSrlNo: '1351571294',
        taxServerUrl: _taxUrl,
        businessId: 'biz',
        branchId: 'b1',
        vatEnabled: true,
        ebmEnabled: false,
      ),
    );
    final s = status();
    s.statusText.value = _downMsg;

    await s.checkTaxServerStatus();

    expect(s.statusText.value, '');
    verifyNever(() => client.send(any()));
  });

  test('no local EBM row keeps the cached VAT flag and probes', () async {
    ebmRow(null);
    answer(503);
    final s = status();

    await s.checkTaxServerStatus();

    expect(s.statusText.value, _downMsg);
    verifyNever(
      () => box.writeBool(
        key: 'vatEnabled',
        value: any(named: 'value'),
      ),
    );
    verifyNever(
      () => box.writeString(
        key: vatEnabledBranchIdKey,
        value: any(named: 'value'),
      ),
    );
  });

  // #1052: the check wrote the flag without its branch. A switch to a VAT
  // branch B left (B's "on", A) in the box, and back on A a failed lookup
  // read that as A's flag: A's tax-D products vanished from the POS.
  test(
    'a branch switch never hands one branch\'s VAT flag to another',
    () async {
      final store = <String, Object?>{
        'vatEnabled': false,
        vatEnabledBranchIdKey: 'A',
      };
      Future<void> put(Invocation i) async =>
          store[i.namedArguments[#key] as String] = i.namedArguments[#value];
      when(
        () => box.writeBool(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer(put);
      when(
        () => box.writeString(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer(put);
      when(
        () => box.vatEnabled(),
      ).thenAnswer((_) => store['vatEnabled'] == true);
      when(
        () => box.readString(key: vatEnabledBranchIdKey),
      ).thenAnswer((_) => store[vatEnabledBranchIdKey] as String?);

      // On branch B, the periodic check reads B's row: VAT on.
      when(() => box.getBranchId()).thenReturn('B');
      ebmRow(
        Ebm(
          mrc: 'WIS00253379',
          bhfId: '01',
          tinNumber: 108754813,
          dvcSrlNo: '1351571294',
          taxServerUrl: _taxUrl,
          businessId: 'biz',
          branchId: 'B',
          vatEnabled: true,
        ),
      );
      answer(200);
      await status().checkTaxServerStatus();
      expect(store, {'vatEnabled': true, vatEnabledBranchIdKey: 'B'});

      // Back on A, A's lookup fails: B's flag must not stand in for A.
      when(() => box.getBranchId()).thenReturn('A');
      when(
        () => db.ebm(
          branchId: any(named: 'branchId'),
          fetchRemote: any(named: 'fetchRemote'),
        ),
      ).thenThrow(Exception('ditto unavailable'));

      expect(cachedVatEnabledFor('A'), isFalse);
      expect(await getVatEnabledFromEbm(), isFalse);
      expect(cachedVatEnabledFor('B'), isTrue);
    },
  );

  test('without an injected client it makes and closes its own', () async {
    // Nothing listens on port 1, so this fails fast and offline.
    expect(await taxServerAnswers('http://127.0.0.1:1/'), isFalse);
  });
}
