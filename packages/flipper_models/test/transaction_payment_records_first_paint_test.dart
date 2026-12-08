// The payment-records sync subscription registers only after the screen has
// painted, whoever asks first. The Tickets payment sums ask as soon as the
// seeded tickets arrive, ahead of the paint the open-tickets stream waits
// for; registering there (a synchronous FFI call that took up to 60 s on a
// till) put the stall back in front of the tickets.
//
// Run from `flipper/packages/flipper_models`:
//   flutter test test/transaction_payment_records_first_paint_test.dart

import 'package:flipper_models/sync/transaction_payment_records_sync.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fake_ditto.dart';

/// A Ditto whose sync subscriptions cannot be registered.
class _BrokenSync extends FakeDittoSync {
  @override
  FakeDittoSubscription registerSubscription(
    String dql, {
    Map<String, dynamic>? arguments,
  }) => throw StateError('sync is down');
}

class _BrokenDitto {
  final store = FakeDittoStore();
  final sync = _BrokenSync();
}

/// The seeded rows reach their widgets, then the frame that shows them.
Future<void> _paint(WidgetTester tester) async {
  await tester.binding.delayed(Duration.zero);
  await tester.pump();
}

void main() {
  setUp(resetTransactionPaymentRecordsSyncSubscriptionKeysForTest);
  tearDown(resetTransactionPaymentRecordsSyncSubscriptionKeysForTest);

  testWidgets('waits for the paint, then registers once for every caller', (
    tester,
  ) async {
    await tester.pumpWidget(const SizedBox());
    final ditto = FakeDitto();

    // The Tickets payment sums, then their first read, then the stream.
    ensureTransactionPaymentRecordsSyncSubscription(ditto);
    ensureTransactionPaymentRecordsSyncSubscription(ditto);
    ensureTransactionPaymentRecordsSyncSubscription(ditto);

    // Time passes with no frame: nothing registered ahead of the paint.
    await tester.binding.delayed(const Duration(seconds: 1));
    expect(ditto.sync.registered, isEmpty);

    await tester.pump();
    expect(ditto.sync.registered.map((r) => r.dql), [
      kTransactionPaymentRecordsAllSql,
    ]);

    // Already registered: a later caller adds nothing.
    ensureTransactionPaymentRecordsSyncSubscription(ditto);
    await _paint(tester);
    expect(ditto.sync.registered, hasLength(1));
  });

  testWidgets('a failed registration lets the next caller try again', (
    tester,
  ) async {
    await tester.pumpWidget(const SizedBox());

    ensureTransactionPaymentRecordsSyncSubscription(_BrokenDitto());
    await _paint(tester);

    final ditto = FakeDitto();
    ensureTransactionPaymentRecordsSyncSubscription(ditto);
    expect(ditto.sync.registered, isEmpty);
    await _paint(tester);
    expect(ditto.sync.registered, hasLength(1));
  });

  test('no Ditto, nothing to register', () {
    ensureTransactionPaymentRecordsSyncSubscription(null);
  });
}
