// Runs the doubled copy/refund repair's DQL against a real local Ditto store
// in DQL_STRICT_MODE, as production does. `flutter test` has no Ditto native
// library, so this skips unless LIBDITTOFFI_PATH points at one:
//
//   LIBDITTOFFI_PATH=<app>/macos/Pods/DittoFlutter/DittoCore.xcframework/\
//     macos-arm64_x86_64/DittoCore.framework/DittoCore \
//     flutter test test/receipt_copy_repair_ditto_test.dart
import 'dart:io';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/helpers/receipt_copy_repair.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

class _FakePaths extends Fake
    with MockPlatformInterfaceMixin
    implements PathProviderPlatform {
  _FakePaths(this.dir);
  final String dir;
  @override
  Future<String?> getApplicationDocumentsPath() async => dir;
  @override
  Future<String?> getApplicationSupportPath() async => dir;
  @override
  Future<String?> getTemporaryPath() async => dir;
}

void main() {
  final hasDitto = Platform.environment['LIBDITTOFFI_PATH'] != null;
  const skip = 'set LIBDITTOFFI_PATH to run against a real Ditto store';

  late Ditto ditto;
  late Store store;

  Future<void> txn(
    String id,
    num subTotal, {
    String type = 'CS',
    String? originalId,
    String? exchangeId,
    String branchId = 'b1',
  }) => store.execute(
    'INSERT INTO transactions DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
    arguments: {
      'doc': {
        '_id': id,
        'id': id,
        'branchId': branchId,
        'receiptType': type,
        'subTotal': subTotal,
        'originalTransactionId': originalId,
        'exchangeId': exchangeId,
      },
    },
  );

  Future<void> line(String transactionId, String id, {num? totAmt}) =>
      store.execute(
        'INSERT INTO transaction_items DOCUMENTS (:doc)',
        arguments: {
          'doc': {
            '_id': id,
            'transactionId': transactionId,
            'totAmt': totAmt,
            'price': 500,
            'qty': 2,
          },
        },
      );

  Future<num?> subTotal(String id) async {
    final r = await store.execute(
      'SELECT subTotal FROM transactions WHERE _id = :id',
      arguments: {'id': id},
    );
    return r.items.single.value['subTotal'] as num?;
  }

  setUpAll(() async {
    if (!hasDitto) return;
    TestWidgetsFlutterBinding.ensureInitialized();
    final dir = await Directory.systemTemp.createTemp('ditto_copy_repair');
    PathProviderPlatform.instance = _FakePaths(dir.path);
    await Ditto.init();
    ditto = await Ditto.open(
      DittoConfig(
        databaseID: 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeee7',
        connect: const DittoConfigConnectSmallPeersOnly(),
        persistenceDirectory: dir.path,
      ),
    );
    store = ditto.store;
    await store.execute('ALTER SYSTEM SET DQL_STRICT_MODE = true');

    await txn('sale', 32000, type: 'NS');
    await line('sale', 'l-sale', totAmt: 32000);
    // Copies saved at twice the sale; int and double subTotals both occur.
    for (var i = 0; i < 5; i++) {
      await txn('cs$i', i.isEven ? 64000 : 64000.0, originalId: 'sale');
      await line('cs$i', 'l-cs$i', totAmt: 32000);
    }
    // A refund whose lines carry no totAmt: price × qty, twice.
    await txn('sale-nr', 1000, type: 'NS');
    await txn('nr', 2000, type: 'NR', originalId: 'sale-nr');
    await line('nr', 'l-nr');
    // Looks doubled, but its sale is not on this till: never written.
    await txn('orphan', 64000, originalId: 'elsewhere');
    await line('orphan', 'l-orphan', totAmt: 32000);
    await txn('ok', 32000, originalId: 'sale');
    await line('ok', 'l-ok', totAmt: 32000);
    await txn('ex', 64000, type: 'NR', exchangeId: 'x1');
    await line('ex', 'l-ex', totAmt: 32000);
    await txn('other-branch', 64000, branchId: 'b2');
    await line('other-branch', 'l-ob', totAmt: 32000);
  });

  tearDownAll(() async {
    if (hasDitto) await ditto.close();
  });

  test(
    'pages by _id, repairs only doubled rows, and a rerun writes nothing',
    skip: hasDitto ? false : skip,
    () async {
      final repairStore = DittoReceiptCopyStore(ditto);
      final pages = <int>[];
      Future<ReceiptCopyRepairResult> run({required bool write}) =>
          runReceiptCopyRepair(
            repairStore,
            branchId: 'b1',
            write: write,
            pageSize: 3,
            settle: () async {},
            yieldToUi: () async => pages.add(0),
          );

      final dry = await run(write: false);
      expect(dry.rows, 8, reason: 'cs0..cs4, nr, ok, orphan; not ex, NS, b2');
      expect(dry.doubled, 6);
      expect(dry.unverified, 1);
      expect(dry.fixed, 0);
      expect(pages.length, greaterThanOrEqualTo(3), reason: 'paged by 3');
      expect(await subTotal('cs0'), 64000);

      final first = await run(write: true);
      expect(first.fixed, 6);
      for (var i = 0; i < 5; i++) {
        expect(await subTotal('cs$i'), 32000, reason: 'cs$i');
      }
      expect(await subTotal('nr'), 1000);
      expect(await subTotal('ok'), 32000);
      expect(await subTotal('orphan'), 64000);
      expect(await subTotal('ex'), 64000);
      expect(await subTotal('other-branch'), 64000);
      expect(await subTotal('sale'), 32000);

      final again = await run(write: true);
      expect(again.doubled, 0);
      expect(again.fixed, 0);
    },
  );

  test(
    'the write is conditional on the subTotal it read',
    skip: hasDitto ? false : skip,
    () async {
      await txn('cas', 50000);
      final repairStore = DittoReceiptCopyStore(ditto);

      expect(
        await repairStore.setSubTotal(
          'cas',
          from: 64000,
          to: 32000,
          updatedAt: '2026-12-16T00:00:00Z',
        ),
        isFalse,
      );
      expect(await subTotal('cas'), 50000);
      expect(
        await repairStore.setSubTotal(
          'cas',
          from: 50000,
          to: 25000,
          updatedAt: '2026-12-16T00:00:00Z',
        ),
        isTrue,
      );
      expect(await subTotal('cas'), 25000);
    },
  );
}
