import 'dart:async';

import 'package:flipper_dashboard/utils/ticket_handover_finalize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helperModels/RwApiResponse.dart';
import 'package:flipper_models/helpers/ticket_review_actions.dart';
import 'package:flipper_models/sync/interfaces/stock_interface.dart';
import 'package:flipper_models/tax_api.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/repository/storage.dart';

import 'test_helpers/mocks.dart';

// flutter test test/ticket_handover_finalize_test.dart
//
// The ticket was completed last, after the printer and RRA's stock report, so
// a printed ticket could stay open, and be opened in the cart again.

class _Capella extends Mock implements DatabaseSyncInterface {}

class _Model extends Mock implements CoreViewModel {}

class _Jobs extends Mock implements DelegationJobStore {}

class _Context extends Fake implements BuildContext {}

class _Box extends MockBox {
  final Map<String, String> strings = {};
  @override
  String? readString({required String key}) => strings[key];
  @override
  Future<void> writeString({required String key, required String value}) async {
    strings[key] = value;
  }

  @override
  void remove({required String key}) => strings.remove(key);
}

ITransaction _ticket({String status = AWAITING_HANDOVER, int? invoice}) =>
    ITransaction(
      id: 't1',
      branchId: 'b1',
      agentId: 'a1',
      status: status,
      transactionType: 'sale',
      paymentType: 'Cash',
      receiptType: 'NS',
      cashReceived: 500,
      subTotal: 500,
      customerChangeDue: 0,
      updatedAt: DateTime(2026, 12, 3),
      isIncome: true,
      isExpense: false,
      invoiceNumber: invoice,
    );

TransactionItem _line({int shipped = 0}) => TransactionItem(
  id: 'l1',
  name: 'Soda',
  qty: 1,
  price: 500,
  discount: 0,
  prc: 500,
  ttCatCd: 'B',
  variantId: 'v1',
  itemTyCd: '2',
  quantityShipped: shipped,
);

void main() {
  late _Capella capella;
  late _Model model;
  late MockTaxApi tax;
  late List<String> steps;
  late Set<String> claimed;

  setUpAll(() {
    registerFallbackValue(_ticket());
    registerFallbackValue(<TransactionItem>[]);
    registerFallbackValue(_Context());
  });

  setUp(() async {
    await getIt.reset();
    steps = [];
    claimed = {};
    capella = _Capella();
    model = _Model();
    tax = MockTaxApi();
    final box = _Box();
    final strategies = MockSyncStrategy();
    when(() => strategies.getStrategy(Strategy.capella)).thenReturn(capella);
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<TaxApi>(tax);
    getIt.registerSingleton<SyncStrategy>(strategies, instanceName: 'strategy');
    when(box.isProformaMode).thenReturn(false);
    when(box.isTrainingMode).thenReturn(false);
    when(box.stopTaxService).thenReturn(false);
    when(box.getBranchId).thenReturn('b1');
    when(box.getBusinessId).thenReturn('biz');
    when(box.bhfId).thenAnswer((_) async => '00');
    when(
      () => capella.isTaxEnabled(businessId: 'biz', branchId: 'b1'),
    ).thenAnswer((_) async => true);
    when(
      () => capella.ebm(
        branchId: any(named: 'branchId'),
        fetchRemote: any(named: 'fetchRemote'),
      ),
    ).thenAnswer(
      (_) async => Ebm(
        bhfId: '00',
        tinNumber: 1,
        dvcSrlNo: 'dvc',
        businessId: 'biz',
        branchId: 'b1',
        mrc: 'mrc',
        taxServerUrl: 'http://vsdc/',
      ),
    );
    when(
      () => model.getFilterType(transactionType: any(named: 'transactionType')),
    ).thenReturn(FilterType.NS);
    when(() => capella.batchGetVariantsByIds(any())).thenAnswer(
      (_) async => {
        'v1': Variant(id: 'v1', name: 'Soda', branchId: 'b1', stockId: 's1'),
      },
    );
    when(() => capella.batchGetStocksByIds(any())).thenAnswer(
      (_) async => {'s1': Stock(id: 's1', branchId: 'b1', currentStock: 9)},
    );
    when(() => capella.claimSaleLineStockDeduction(any())).thenAnswer(
      (i) async => {
        for (final id in i.positionalArguments.first as List<String>)
          if (claimed.add(id)) id,
      },
    );
    when(() => capella.releaseSaleLineStockDeduction(any())).thenAnswer((
      i,
    ) async {
      claimed.removeAll(i.positionalArguments.first as Iterable<String>);
    });
    when(() => capella.batchDeductStocks(any())).thenAnswer((_) async {
      steps.add('stock');
      return {};
    });
    when(
      () => capella.updateTransactionItem(
        transactionItemId: any(named: 'transactionItemId'),
        quantityShipped: any(named: 'quantityShipped'),
        ignoreForReport: any(named: 'ignoreForReport'),
        skipParentSaleSubtotalRecalc: any(
          named: 'skipParentSaleSubtotalRecalc',
        ),
      ),
    ).thenAnswer((_) async {});
    when(
      () => tax.syncStockAfterSuccessfulSaveSales(
        receiptType: any(named: 'receiptType'),
        items: any(named: 'items'),
        transaction: any(named: 'transaction'),
        highestInvcNo: any(named: 'highestInvcNo'),
        sarTyCd: any(named: 'sarTyCd'),
      ),
    ).thenAnswer((_) async => steps.add('rra stock'));
  });
  tearDown(getIt.reset);

  void stored(ITransaction? ticket, {int shipped = 0}) {
    when(
      () => capella.getTransaction(id: 't1', branchId: 'b1'),
    ).thenAnswer((_) async => ticket);
    when(
      () => capella.transactionItems(
        transactionId: 't1',
        branchId: 'b1',
        active: true,
      ),
    ).thenAnswer((_) async => [_line(shipped: shipped)]);
  }

  void signs({
    bool delegated = false,
    Object? error,
    Future<void> Function()? print,
  }) =>
      when(
        () => model.finalizeSaleForHandover(
          transaction: any(named: 'transaction'),
          context: any(named: 'context'),
          items: any(named: 'items'),
        ),
      ).thenAnswer((i) async {
        if (error != null) throw error;
        steps.add(delegated ? 'send' : 'sign');
        if (!delegated) {
          (i.namedArguments[#transaction] as ITransaction).invoiceNumber = 7;
        }
        return (
          response: RwApiResponse(
            resultCd: '000',
            resultMsg: 'ok',
            delegated: delegated,
          ),
          present:
              print ??
              () async {
                if (!delegated) steps.add('print');
              },
        );
      });

  Future<bool> handOver({
    Future<void> Function()? record,
    bool signedByAnother = false,
  }) => finalizeTicketHandover(
    context: _Context(),
    ticket: _ticket(),
    handoverByUserId: 'a1',
    viewModel: model,
    onCompleted: () => steps.add('say'),
    recordHandover: record ?? () async => steps.add('complete'),
    signedByAnother: (_) async => signedByAnother,
    stockRetryDelay: Duration.zero,
  );

  test('signed here: completed before stock, printing and RRA stock', () async {
    stored(_ticket());
    signs();
    expect(await handOver(), isTrue);
    await pumpEventQueue();
    expect(steps.take(3), ['sign', 'complete', 'say']);
    expect(steps.skip(3), unorderedEquals(['print', 'stock', 'rra stock']));
  });

  test('sent away: no print, and the other one reports the stock', () async {
    stored(_ticket());
    signs(delegated: true);
    expect(await handOver(), isTrue);
    await pumpEventQueue();
    expect(steps, ['send', 'complete', 'say', 'stock']);
  });

  test('signing fails: it stays open, nothing else runs', () async {
    stored(_ticket());
    signs(error: Exception('RRA down'));
    await expectLater(handOver(), throwsException);
    expect(steps, isEmpty);
    // And it can be tried again.
    signs();
    expect(await handOver(), isTrue);
    expect(steps, contains('complete'));
  });

  test('not completed after signing: it still prints, and says so', () async {
    stored(_ticket());
    signs();
    await expectLater(
      handOver(
        record: () async =>
            throw const TicketHandoverNotRecordedException('t1', PARKED),
      ),
      throwsA(isA<TicketHandoverNotRecordedException>()),
    );
    expect(steps, ['sign', 'print']);
  });

  test('trying again: no second signature or print', () async {
    stored(_ticket(invoice: 7));
    expect(await handOver(), isTrue);
    await pumpEventQueue();
    expect(steps, ['complete', 'say', 'stock', 'rra stock']);
  });

  test('trying again what another computer signed', () async {
    stored(_ticket(invoice: 7), shipped: 0);
    expect(await handOver(signedByAnother: true), isTrue);
    await pumpEventQueue();
    expect(steps, ['complete', 'say', 'stock']);
  });

  test('stock already taken out is left alone', () async {
    stored(_ticket(invoice: 7), shipped: 1);
    expect(await handOver(), isTrue);
    expect(steps, ['complete', 'say']);
  });

  test('stock that fails twice is taken out once', () async {
    stored(_ticket());
    signs();
    var tries = 0;
    when(() => capella.batchDeductStocks(any())).thenAnswer((_) async {
      if (++tries < 3) throw StateError('busy');
      steps.add('stock');
      return {};
    });
    expect(await handOver(), isTrue);
    expect(tries, 3);
    expect(steps.where((s) => s == 'stock'), hasLength(1));
  });

  test('the receipt never waits for the stock', () async {
    stored(_ticket());
    signs();
    final stock = Completer<void>();
    when(() => capella.batchDeductStocks(any())).thenAnswer((_) async {
      await stock.future;
      return {};
    });
    final done = handOver();
    await pumpEventQueue();
    expect(steps, ['sign', 'complete', 'say', 'print']);
    // Still busy, so a second tap does nothing.
    expect(await handOver(), isTrue);
    expect(steps.where((s) => s == 'sign'), hasLength(1));
    stock.complete();
    expect(await done, isTrue);
  });

  test('stock that keeps failing: completed, printed, and reported', () async {
    stored(_ticket());
    signs();
    when(
      () => capella.batchDeductStocks(any()),
    ).thenThrow(StateError('broken'));
    expect(await handOver(), isFalse);
    expect(steps, ['sign', 'complete', 'say', 'print']);
    verify(() => capella.batchDeductStocks(any())).called(3);
  });

  for (final (what, taken, tries) in [
    ('some stock was taken: no second try', {'s1': 1.0, 's2': 0.0}, 1),
    ('no stock was taken: tried again', {'s1': 0.0}, 3),
  ]) {
    test(what, () async {
      stored(_ticket());
      signs();
      when(
        () => capella.batchDeductStocks(any()),
      ).thenThrow(StockDeductionException(taken: taken, cause: 'busy'));
      expect(await handOver(), isFalse);
      verify(() => capella.batchDeductStocks(any())).called(tries);
    });
  }

  test('already completed by another till: nothing is signed', () async {
    stored(_ticket(status: COMPLETE));
    expect(await handOver(), isTrue);
    expect(steps, ['say']);
  });

  test('opened in a cart meanwhile: nothing is signed', () async {
    stored(_ticket(status: PENDING));
    await expectLater(
      handOver(),
      throwsA(isA<TicketHandoverNotRecordedException>()),
    );
    expect(steps, isEmpty);
  });

  test('a second tap while it runs does nothing', () async {
    stored(_ticket());
    final printer = Completer<void>();
    signs(print: () => printer.future);
    when(
      () => tax.syncStockAfterSuccessfulSaveSales(
        receiptType: any(named: 'receiptType'),
        items: any(named: 'items'),
        transaction: any(named: 'transaction'),
        highestInvcNo: any(named: 'highestInvcNo'),
        sarTyCd: any(named: 'sarTyCd'),
      ),
    ).thenAnswer((_) => Completer<void>().future);
    final first = handOver();
    await pumpEventQueue();
    // Completed and stock taken out, though the printer and RRA hang.
    expect(steps.take(4), ['sign', 'complete', 'say', 'stock']);
    expect(await handOver(), isTrue);
    expect(steps.where((s) => s == 'sign'), hasLength(1));
    printer.complete();
    expect(await first, isTrue);
  });

  test('with no Ditto store it is an error, never "recorded"', () async {
    stored(_ticket(invoice: 7));
    await expectLater(
      finalizeTicketHandover(
        context: _Context(),
        ticket: _ticket(),
        handoverByUserId: 'a1',
        viewModel: model,
        onCompleted: () => steps.add('say'),
      ),
      throwsA(isA<TicketHandoverNotRecordedException>()),
    );
    expect(steps, isEmpty);
  });

  test('signed by another: only for a job that was sent to sign', () async {
    final jobs = _Jobs();
    Future<bool> sentAway(DelegationJob? job) {
      when(() => jobs.read('t1')).thenAnswer((_) async => job);
      return saleSignedByAnother('t1', store: jobs);
    }

    expect(await sentAway(null), isFalse);
    expect(await sentAway(DelegationJob({'_id': 't1'})), isTrue);
    expect(
      await sentAway(DelegationJob({'_id': 't1', 'kind': 'print'})),
      isFalse,
    );
  });
}
