import 'package:flipper_dashboard/features/incoming_orders/desktop/orders_status_chip.dart';
import 'package:flipper_dashboard/features/incoming_orders/widgets/status_delivery_info.dart';
import 'package:flipper_dashboard/features/transfers_report/transfers_report_provider.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_services/constants.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// Sent 5, the receiver confirmed 3 and lost 1: one still on the road.
InventoryRequest _inTransit() => InventoryRequest(
  id: 'r1',
  branchId: 'B',
  status: RequestStatus.approved,
  createdAt: DateTime(2026, 12, 2, 9),
  receiptRequired: true,
  transactionItems: [
    TransactionItem(
      id: 'a',
      name: 'Tea',
      qty: 5,
      price: 1,
      discount: 0,
      prc: 1,
      ttCatCd: 'B',
      quantityRequested: 5,
      quantityApproved: 5,
    ),
  ],
  receipts: {'a': const TransferLineReceipt(received: 3, lost: 1)},
);

Widget _app(Widget child) => MaterialApp(
  localizationsDelegates: FlipperLocalizationDelegates.delegates,
  supportedLocales: FlipperLocalizationDelegates.supportedLocales,
  home: Scaffold(body: child),
);

void main() {
  test('labels know the in-transit display status', () {
    final l10n = FlipperL10n.current;
    expect(
      requestStatusLabel(l10n, RequestStatus.inTransit),
      l10n.incomingOrdersStatusInTransit,
    );
    expect(
      transfersReportStatusLabel(l10n, RequestStatus.inTransit),
      l10n.transfersReportStatusInTransit,
    );
  });

  testWidgets('the status block says in transit and shows what was lost', (
    tester,
  ) async {
    await tester.pumpWidget(_app(StatusDeliveryInfo(request: _inTransit())));

    final l10n = FlipperL10n.current;
    expect(
      find.text(l10n.incomingOrdersStatusInTransit.toUpperCase()),
      findsOneWidget,
    );
    expect(find.text(l10n.transferReceiveLost(1)), findsOneWidget);
  });

  testWidgets('nothing lost: no lost line', (tester) async {
    await tester.pumpWidget(
      _app(
        StatusDeliveryInfo(
          request: InventoryRequest(
            id: 'r2',
            branchId: 'B',
            status: RequestStatus.pending,
          ),
        ),
      ),
    );
    expect(find.textContaining('Lost in transit'), findsNothing);
  });

  testWidgets('the chip shows in transit in blue', (tester) async {
    await tester.pumpWidget(
      _app(const OrdersStatusChip(status: RequestStatus.inTransit)),
    );

    final label = tester.widget<Text>(
      find.text(FlipperL10n.current.incomingOrdersStatusInTransit),
    );
    expect(label.style?.color, PosTokens.blue);
  });
}
