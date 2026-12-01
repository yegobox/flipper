import 'dart:async';

import 'package:flipper_dashboard/ReinitializeEbm.dart';
import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/ebm_init_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:supabase_models/brick/models/BusinessInfo.dart';
import 'package:supabase_models/brick/repository/storage.dart';

class _Box implements LocalStorage {
  _Box(this.branchId);

  final String? branchId;

  @override
  String? getBranchId() => branchId;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _Db implements DatabaseSyncInterface {
  Ebm? saved;
  bool ebmHangs = false;
  Object? initError;
  final calls = <({String tin, String bhfId, String dvcSrlNo})>[];

  @override
  Future<Ebm?> ebm({required String branchId, bool fetchRemote = true}) {
    if (ebmHangs) return Completer<Ebm?>().future;
    return Future.value(saved);
  }

  @override
  Future<BusinessInfo> initializeEbm({
    required String tin,
    required String bhfId,
    required String dvcSrlNo,
  }) async {
    calls.add((tin: tin, bhfId: bhfId, dvcSrlNo: dvcSrlNo));
    if (initError != null) throw initError!;
    return BusinessInfo(
      tin: tin,
      taxprNm: 'YEGOBOX LTD',
      bhfId: bhfId,
      bhfNm: 'Kigali HQ',
      bhfOpenDt: '20240101',
      prvncNm: '',
      dstrtNm: '',
      sctrNm: '',
      locDesc: '',
      hqYn: 'N',
      mgrNm: '',
      mgrTelNo: '',
      mgrEmail: '',
      dvcId: 'dvc-1',
      lastPchsInvcNo: 0,
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Services extends BranchServices {
  _Services(this.db, {String? branchId = 'br'}) : _box = _Box(branchId);

  final _Db db;
  final _Box _box;

  @override
  LocalStorage get box => _box;

  @override
  DatabaseSyncInterface get strategy => db;
}

Future<void> _open(
  WidgetTester tester,
  _Db db, {
  String? branchId = 'br',
}) async {
  tester.view.physicalSize = const Size(900, 1400) * 2;
  tester.view.devicePixelRatio = 2;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        branchServicesProvider.overrideWithValue(
          _Services(db, branchId: branchId),
        ),
      ],
      child: MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: FlipperAppLocalizations.localizationsDelegates,
        supportedLocales: FlipperAppLocalizations.supportedLocales,
        home: Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: TextButton(
                onPressed: () => showDialog<void>(
                  context: context,
                  builder: (_) => const ReInitializeEbmDialog(),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

String _text(WidgetTester tester, String key) =>
    tester.widget<TextFormField>(find.byKey(ValueKey(key))).controller!.text;

Ebm _savedEbm() => Ebm(
  bhfId: '04',
  tinNumber: 122010961,
  dvcSrlNo: '108754814',
  businessId: 'biz',
  branchId: 'br',
  mrc: '',
);

void main() {
  testWidgets('pre-fills the saved details and shows what RRA returned', (
    tester,
  ) async {
    final db = _Db()..saved = _savedEbm();
    await _open(tester, db);

    expect(_text(tester, 'ebmTin'), '122010961');
    expect(_text(tester, 'ebmBhfId'), '04');
    expect(_text(tester, 'ebmDeviceSerial'), '108754814');

    await tester.tap(find.byKey(const ValueKey('ebmReinitSubmit')));
    await tester.pumpAndSettle();

    expect(db.calls.single, (
      tin: '122010961',
      bhfId: '04',
      dvcSrlNo: '108754814',
    ));
    expect(find.byKey(const ValueKey('ebmReinitSuccess')), findsOneWidget);
    expect(find.text('YEGOBOX LTD'), findsOneWidget);
    expect(find.text('Kigali HQ (04)'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ebmReinitDone')));
    await tester.pumpAndSettle();
    expect(find.byType(ReInitializeEbmDialog), findsNothing);
  });

  testWidgets("RRA's own error is shown as it is", (tester) async {
    final db = _Db()
      ..saved = _savedEbm()
      ..initError = const EbmInitRejected(
        resultCd: '901',
        message: 'Invalid device',
      );
    await _open(tester, db);

    await tester.tap(find.byKey(const ValueKey('ebmReinitSubmit')));
    await tester.pumpAndSettle();

    expect(find.text('Invalid device'), findsOneWidget);
    // Still the form, so the cashier can fix a field and retry.
    expect(find.byKey(const ValueKey('ebmTin')), findsOneWidget);
  });

  testWidgets('a VSDC that does not answer says to check the connection', (
    tester,
  ) async {
    final db = _Db()
      ..saved = _savedEbm()
      ..initError = TimeoutException('no answer', const Duration(seconds: 30));
    await _open(tester, db);

    await tester.tap(find.byKey(const ValueKey('ebmReinitSubmit')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        "Couldn't reach the EBM server. Check the connection and try again.",
      ),
      findsOneWidget,
    );
    expect(find.textContaining('TimeoutException'), findsNothing);
  });

  testWidgets('internal errors are not shown as if RRA said them', (
    tester,
  ) async {
    final db = _Db()
      ..saved = _savedEbm()
      ..initError = Exception('Ebm not found for branch br');
    await _open(tester, db);

    await tester.tap(find.byKey(const ValueKey('ebmReinitSubmit')));
    await tester.pumpAndSettle();

    expect(
      find.text(
        "Couldn't initialize EBM. Check this branch's EBM settings and try "
        'again.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('Ebm not found'), findsNothing);
  });

  testWidgets('a branch lost mid-way says there is no active branch', (
    tester,
  ) async {
    final db = _Db()
      ..saved = _savedEbm()
      ..initError = const EbmNoActiveBranch();
    await _open(tester, db);

    await tester.tap(find.byKey(const ValueKey('ebmReinitSubmit')));
    await tester.pumpAndSettle();

    expect(find.text('No active branch found'), findsOneWidget);
  });

  testWidgets('empty fields are refused before calling RRA', (tester) async {
    final db = _Db();
    await _open(tester, db);

    await tester.tap(find.byKey(const ValueKey('ebmReinitSubmit')));
    await tester.pumpAndSettle();

    expect(find.text('TIN is required'), findsOneWidget);
    expect(find.text('BHF ID is required'), findsOneWidget);
    expect(find.text('Device Serial Number is required'), findsOneWidget);
    expect(db.calls, isEmpty);
  });

  testWidgets('saved details that never load still open the form', (
    tester,
  ) async {
    final previous = ebmPrefillTimeout;
    ebmPrefillTimeout = const Duration(milliseconds: 200);
    addTearDown(() => ebmPrefillTimeout = previous);

    await _open(tester, _Db()..ebmHangs = true);

    expect(find.byKey(const ValueKey('ebmTin')), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('with no branch it says so', (tester) async {
    final db = _Db();
    await _open(tester, db, branchId: null);
    expect(find.text('No active branch found'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('ebmReinitSubmit')));
    await tester.pumpAndSettle();
    expect(db.calls, isEmpty);
  });
}
