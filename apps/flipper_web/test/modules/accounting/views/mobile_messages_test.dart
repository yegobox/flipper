import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_web/modules/accounting/data/accounting_models.dart';
import 'package:flipper_web/modules/accounting/data/accounting_providers.dart';
import 'package:flipper_web/modules/accounting/data/services/journal_approval_service.dart';
import 'package:flipper_web/modules/accounting/routing/accounting_route.dart';
import 'package:flipper_web/modules/accounting/views/mobile/mobile_views.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../../helpers/books_message.dart';
import '../../../helpers/fake_accounting_ledger_repository.dart';

const _phone = Size(400, 2600);

const _pending = JournalEntry(
  id: 'JE-9',
  date: '2026-10-02',
  memo: 'Office rent',
  ref: 'R9',
  status: JournalStatus.pending,
  src: 'Manual',
  lines: [
    JournalLine(ac: '6100', dr: 10),
    JournalLine(ac: '1020', cr: 10),
  ],
  uuid: 'je-uuid-9',
);

class _Approvals extends JournalApprovalService {
  _Approvals(this.answer);

  final JournalApproveResult Function() answer;

  @override
  Future<JournalApproveResult> approve({
    required String entryId,
    String? businessId,
  }) async => answer();
}

/// What this device's own ledger does when the connector is out of reach.
class _LocalLedger extends FakeAccountingLedgerRepository {
  _LocalLedger(this.posts) : super(entries: const [_pending]);

  final bool Function() posts;

  @override
  Future<bool> postJournalEntry({
    required String businessId,
    required String entryId,
    bool onlyIfPending = false,
  }) async => posts();
}

JournalApproveResult _result({bool posted = false, String status = 'posted'}) =>
    JournalApproveResult(posted: posted, entryId: 'e', status: status);

Never _offline() => throw JournalApprovalException('no net', isOffline: true);

void main() {
  group('Approving an entry on a phone', () {
    Future<void> approve(
      WidgetTester tester,
      JournalApproveResult Function() answer, {
      bool Function()? localPost,
    }) async {
      await pumpBooks(
        tester,
        const AccountingApprovalsTab(),
        size: _phone,
        overrides: [
          accountingLedgerRepositoryProvider.overrideWithValue(
            _LocalLedger(localPost ?? () => true),
          ),
          journalApprovalServiceProvider.overrideWithValue(_Approvals(answer)),
        ],
      );
      await tapAndSettle(tester, find.text('Approve'));
    }

    testWidgets('posted', (tester) async {
      await approve(tester, () => _result(posted: true));
      expectMessage(tester, 'Approved & posted', detail: 'JE-9');
    });

    testWidgets('already posted elsewhere', (tester) async {
      await approve(tester, _result);
      expectMessage(
        tester,
        'Already approved',
        detail: 'JE-9',
        tone: FlipperMessageTone.info,
      );
    });

    testWidgets('no longer pending', (tester) async {
      await approve(tester, () => _result(status: 'draft'));
      expectMessage(
        tester,
        'Cannot approve',
        detail: 'draft',
        tone: FlipperMessageTone.warning,
      );
    });

    testWidgets('refused by the server', (tester) async {
      await approve(tester, () => throw JournalApprovalException('locked'));
      expectMessage(
        tester,
        'Approval failed',
        detail: 'locked',
        tone: FlipperMessageTone.error,
      );
    });

    testWidgets('an unexpected error', (tester) async {
      await approve(tester, () => throw StateError('boom'));
      expectMessage(
        tester,
        'Approval failed',
        detail: 'boom',
        tone: FlipperMessageTone.error,
      );
    });

    testWidgets('offline: posted on this device, with a warning', (
      tester,
    ) async {
      await approve(tester, _offline);
      expectMessage(
        tester,
        'Approved offline',
        detail: 'Reconnect to confirm',
        tone: FlipperMessageTone.warning,
      );
    });

    testWidgets('offline: already posted', (tester) async {
      await approve(tester, _offline, localPost: () => false);
      expectMessage(tester, 'Already approved', tone: FlipperMessageTone.info);
    });

    testWidgets('offline: this device cannot post it either', (tester) async {
      await approve(
        tester,
        _offline,
        localPost: () => throw StateError('disk full'),
      );
      expectMessage(
        tester,
        'Offline approval failed',
        detail: 'disk full',
        tone: FlipperMessageTone.error,
      );
    });
  });

  group('More tab', () {
    Future<void> pump(WidgetTester tester, {bool refreshFails = false}) async {
      final container = await pumpBooks(
        tester,
        const AccountingMoreTab(),
        size: _phone,
        overrides: [
          accountingPostSyncBootstrapProvider.overrideWith((ref) async {
            if (refreshFails) throw StateError('no cloud');
          }),
        ],
      );
      // As in the app, where the Books shell listens to it: without a
      // listener Riverpod never runs the retries.
      container.listen(accountingPostSyncBootstrapProvider, (_, _) {});
    }

    testWidgets('refreshing from the cloud', (tester) async {
      await pump(tester);
      await tapAndSettle(tester, find.text('Refresh from cloud'));
      expectMessage(tester, 'Books data refreshed from cloud');
    });

    testWidgets('a refresh that fails', (tester) async {
      await pump(tester, refreshFails: true);
      await tester.tap(find.text('Refresh from cloud'));
      await pumpUntilRefreshGivesUp(tester);
      expect(find.textContaining('Refresh failed'), findsOneWidget);
      expect(find.byIcon(Icons.error_outline_rounded), findsOneWidget);
    });

    testWidgets('a section and the desktop workspace need a wider screen', (
      tester,
    ) async {
      await pump(tester);
      final view = accountingNavGroups.first.items.first.view;
      await tapAndSettle(tester, find.text(view.label).first);
      expectMessage(
        tester,
        view.label,
        detail: 'wider screen',
        tone: FlipperMessageTone.info,
      );

      await tapAndSettle(tester, find.text('Open desktop workspace'));
      expectMessage(
        tester,
        'Use a wider screen for the full desktop workspace.',
        tone: FlipperMessageTone.warning,
      );
    });
  });
}
