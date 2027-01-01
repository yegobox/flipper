import 'dart:async';

import 'package:flipper_accounting/closed_periods.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_web/modules/accounting/data/accounting_document_poster.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_v3_providers.dart';
import 'package:flipper_web/modules/accounting/data/default_chart_of_accounts_seed.dart';
import 'package:flipper_web/modules/accounting/views/desktop/billing_views.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/legacy.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_documents_repository.dart';
import '../../../helpers/fake_accounting_ledger_repository.dart';

/// 11,800 with VAT.
const _doc = AccountingDocument(
  id: 'INV-7',
  who: 'Globex',
  date: '1 Oct 2026',
  due: '31 Oct 2026',
  status: DocStatus.sent,
  lines: [DocLine(desc: 'Rice', qty: 1, price: 10000)],
  uuid: 'uuid-7',
);

/// Cannot delete while there is an [error].
class _FailingLedger extends FakeAccountingLedgerRepository {
  _FailingLedger(this.error);

  Object? error;

  @override
  Future<void> deleteDocument({
    required String businessId,
    required String documentId,
    required String transactionId,
    required String source,
    required bool posted,
  }) async {
    if (error case final error?) throw error;
    await super.deleteDocument(
      businessId: businessId,
      documentId: documentId,
      transactionId: transactionId,
      source: source,
      posted: posted,
    );
  }
}

/// Deletes once [wait] is over.
class _SlowLedger extends FakeAccountingLedgerRepository {
  final wait = Completer<void>();

  @override
  Future<void> deleteDocument({
    required String businessId,
    required String documentId,
    required String transactionId,
    required String source,
    required bool posted,
  }) async {
    await wait.future;
    await super.deleteDocument(
      businessId: businessId,
      documentId: documentId,
      transactionId: transactionId,
      source: source,
      posted: posted,
    );
  }
}

/// Keeps the audit entries it is given.
class _AuditStore extends Fake implements DittoService {
  final logs = <Map<String, dynamic>>[];

  @override
  bool isReady() => true;

  @override
  Future<void> upsertAccountingAuditLog(
    String businessId,
    Map<String, dynamic> data,
    String docId,
  ) async => logs.add(data);
}

void main() {
  late FakeAccountingLedgerRepository ledger;
  late _AuditStore auditStore;
  late StateProvider<List<AccountingDocument>> listed;

  /// The list with [doc] in it, posted to the ledger unless it is a draft,
  /// with its panels beside it.
  Future<ProviderContainer> show(
    WidgetTester tester, {
    AccountingDocument doc = _doc,
    DocKind kind = DocKind.invoice,
    FakeAccountingLedgerRepository? books,
    bool posted = true,
  }) async {
    ledger = books ?? FakeAccountingLedgerRepository();
    auditStore = _AuditStore();
    listed = StateProvider((ref) => [doc]);
    final poster = DocumentJournalPoster(ledger, defaultChartOfAccountsSeed);
    if (posted && doc.status != DocStatus.draft) {
      await (kind == DocKind.invoice
          ? poster.postInvoiceSent(businessId: 'biz', doc: doc)
          : poster.postBillRecorded(businessId: 'biz', doc: doc));
    }
    return pumpBooks(
      tester,
      Stack(
        children: [
          AccountingDocListView(kind: kind),
          const Positioned.fill(
            child: Align(
              alignment: Alignment.bottomRight,
              child: SizedBox(
                width: 10,
                height: 1200,
                child: AccountingBillingPanelHost(),
              ),
            ),
          ),
        ],
      ),
      overrides: [
        accountingInvoicesProvider.overrideWith((ref) => ref.watch(listed)),
        accountingBillsProvider.overrideWith((ref) => ref.watch(listed)),
        accountingCustomersProvider.overrideWithValue(const []),
        accountingSuppliersProvider.overrideWithValue(const []),
        accountingDocumentsRepositoryProvider.overrideWithValue(
          FakeAccountingDocumentsRepository(documents: [doc]),
        ),
        dittoServiceProvider.overrideWithValue(auditStore),
        accountingLedgerRepositoryProvider.overrideWithValue(ledger),
        booksVatPositionProvider.overrideWith((ref) async => null),
      ],
    );
  }

  Future<void> pickDelete(WidgetTester tester) async {
    await tapAndSettle(tester, find.byType(PopupMenuButton<String>));
    await tapAndSettle(tester, find.text(booksEn.delete));
  }

  Future<void> answer(WidgetTester tester, String button) => tapAndSettle(
    tester,
    find.descendant(of: find.byType(AlertDialog), matching: find.text(button)),
  );

  for (final kind in DocKind.values) {
    testWidgets('a posted ${kind.name} goes, with its amount', (tester) async {
      final container = await show(tester, kind: kind);
      await pickDelete(tester);
      expect(find.text(booksEn.booksDeleteNamed('INV-7')), findsOneWidget);
      expect(find.text(booksEn.booksDeletePostedDocBody), findsOneWidget);
      await answer(tester, booksEn.delete);

      expectMessage(tester, booksEn.booksDeleted, detail: 'INV-7');
      expect(ledger.deletedDocuments, ['uuid-7']);
      expect(ledger.entries.single.lines, isEmpty);
      final audit = container.read(auditLogProvider).single;
      expect(audit.action, 'deleted');
      expect(audit.detail, contains('Globex (RWF 11,800)'));
      expect(auditStore.logs.single['detail'], audit.detail);
    });
  }

  testWidgets('a draft', (tester) async {
    await show(tester, doc: _doc.copyWith(status: DocStatus.draft));
    await pickDelete(tester);
    expect(find.text(booksEn.actionCannotBeUndone), findsOneWidget);
    await answer(tester, booksEn.delete);
    expect(ledger.deletedDocuments, ['uuid-7']);
  });

  testWidgets('nothing happens when the question is cancelled', (tester) async {
    await show(tester);
    await pickDelete(tester);
    await answer(tester, booksEn.cancel);
    expect(ledger.deletedDocuments, isEmpty);
    expect(ledger.entries.single.lines, isNotEmpty);
    expect(find.byType(SnackBar), findsNothing);
  });

  testWidgets('a bill from a purchase stays', (tester) async {
    await show(
      tester,
      doc: _doc.copyWith(purchaseId: 'purchase-1'),
      kind: DocKind.bill,
    );
    await pickDelete(tester);
    expectMessage(
      tester,
      booksEn.booksDocNotDeleted('INV-7'),
      detail: booksEn.booksBillFromPurchase,
      tone: FlipperMessageTone.warning,
    );
    expect(ledger.deletedDocuments, isEmpty);
  });

  Future<void> expectKept(WidgetTester tester, String why) async {
    expectMessage(
      tester,
      booksEn.booksDocNotDeleted('INV-7'),
      detail: why,
      tone: FlipperMessageTone.error,
    );
    expect(ledger.deletedDocuments, isEmpty);
  }

  testWidgets('one with payments stays', (tester) async {
    await show(tester, doc: _doc.copyWith(amountPaid: 5000));
    await pickDelete(tester);
    expect(find.byType(AlertDialog), findsNothing);
    await expectKept(tester, booksEn.booksDocHasPayments);
  });

  testWidgets('one paid while the question is up stays', (tester) async {
    final container = await show(tester);
    await pickDelete(tester);
    container.read(listed.notifier).state = [_doc.copyWith(amountPaid: 5000)];
    await answer(tester, booksEn.delete);
    await expectKept(tester, booksEn.booksDocHasPayments);
    expect(ledger.entries.single.lines, isNotEmpty);
  });

  testWidgets('one in a closed month stays', (tester) async {
    await show(
      tester,
      books: _FailingLedger(ClosedPeriodException(DateTime(2026, 10, 1))),
    );
    await pickDelete(tester);
    await answer(tester, booksEn.delete);
    await expectKept(tester, booksEn.booksMonthIsClosed('Oct 2026'));
  });

  testWidgets('one whose entry has not synced yet stays', (tester) async {
    await show(tester, posted: false);
    await pickDelete(tester);
    await answer(tester, booksEn.delete);
    await expectKept(tester, booksEn.booksEntryNotSynced);
  });

  testWidgets('a failure says so, and trying again finishes it', (
    tester,
  ) async {
    final books = _FailingLedger(StateError('store closed'));
    await show(tester, books: books);
    await pickDelete(tester);
    await answer(tester, booksEn.delete);
    await expectKept(tester, 'store closed');

    expect(auditStore.logs, isEmpty);

    books.error = null;
    await pickDelete(tester);
    await answer(tester, booksEn.delete);
    expect(ledger.deletedDocuments, ['uuid-7']);
    expect(ledger.entries.single.lines, isEmpty);
  });

  testWidgets('leaving the page neither stops it nor skips the audit log', (
    tester,
  ) async {
    final books = _SlowLedger();
    await show(tester, books: books);
    await pickDelete(tester);
    await answer(tester, booksEn.delete);
    await tester.pumpWidget(const SizedBox());
    books.wait.complete();
    await tester.pumpAndSettle();
    expect(auditStore.logs.single['action'], 'deleted');
    expect(auditStore.logs.single['user'], 'Owner');
    expect(ledger.deletedDocuments, ['uuid-7']);
    expect(ledger.entries.single.lines, isEmpty);
  });

  group('an open panel', () {
    for (final (name, ui) in [
      ('editor', const BillingUiState(kind: DocKind.invoice, editing: _doc)),
      ('preview', const BillingUiState(kind: DocKind.invoice, preview: _doc)),
      ('payment', const BillingUiState(kind: DocKind.invoice, paying: _doc)),
    ]) {
      testWidgets('closes when its document is deleted: $name', (tester) async {
        final container = await show(tester);
        await pickDelete(tester);
        container.read(billingUiProvider.notifier).state = ui;
        await answer(tester, booksEn.delete);
        expect(container.read(billingUiProvider), isNull);
      });
    }

    testWidgets('stays while the list loads again, or fails to', (
      tester,
    ) async {
      final streams = <StreamController<List<AccountingDocument>>>[];
      final container = await pumpBooks(
        tester,
        const AccountingBillingPanelHost(),
        overrides: [
          invoicesStreamProvider.overrideWith((ref) {
            final next = StreamController<List<AccountingDocument>>();
            addTearDown(next.close);
            streams.add(next);
            return next.stream;
          }),
          accountingCustomersProvider.overrideWithValue(const []),
          accountingDocumentsRepositoryProvider.overrideWithValue(
            FakeAccountingDocumentsRepository(),
          ),
          billingUiProvider.overrideWith(
            (ref) => const BillingUiState(kind: DocKind.invoice, paying: _doc),
          ),
        ],
      );
      streams.last.add([_doc]);
      await tester.pumpAndSettle();
      expect(container.read(accountingInvoicesProvider), hasLength(1));

      container.invalidate(invoicesStreamProvider);
      await tester.pump();
      expect(streams, hasLength(2));
      expect(container.read(billingUiProvider), isNotNull);

      streams.last.addError(StateError('store closed'));
      await tester.pump();
      expect(container.read(billingUiProvider), isNotNull);

      streams.last.add([]);
      await tester.pumpAndSettle();
      expect(container.read(billingUiProvider), isNull);
    });

    testWidgets('closes when another computer deleted it, except the editor', (
      tester,
    ) async {
      final container = await show(tester);
      Future<BillingUiState?> deletedWith(BillingUiState ui) async {
        container.read(listed.notifier).state = [_doc];
        container.read(billingUiProvider.notifier).state = ui;
        await tester.pump();
        container.read(listed.notifier).state = [];
        await tester.pump();
        return container.read(billingUiProvider);
      }

      const kind = DocKind.invoice;
      expect(
        await deletedWith(const BillingUiState(kind: kind, paying: _doc)),
        isNull,
      );
      expect(
        await deletedWith(const BillingUiState(kind: kind, preview: _doc)),
        isNull,
      );
      // What is being typed is not thrown away.
      expect(
        await deletedWith(const BillingUiState(kind: kind, editing: _doc)),
        isNotNull,
      );
    });
  });
}
