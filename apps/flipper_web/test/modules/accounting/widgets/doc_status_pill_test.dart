import 'package:flipper_web/modules/accounting/data/accounting_v3_models.dart';
import 'package:flipper_web/modules/accounting/theme/accounting_tokens.dart';
import 'package:flipper_web/modules/accounting/widgets/doc_status_pill.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

AccountingDocument _bill(DocStatus status, {int? total = 100}) =>
    AccountingDocument(
      id: 'BILL-1',
      who: 'Kigali Wholesale',
      date: '1 Jun 2026',
      due: '1 Jul 2026',
      status: status,
      lines: const [],
      total: total,
      purchaseId: 'p-1',
    );

void main() {
  Future<Color?> pump(
    WidgetTester tester,
    AccountingDocument doc,
    String label,
  ) async {
    await tester.pumpWidget(MaterialApp(home: DocStatusPill(doc: doc)));
    return tester.widget<Text>(find.text(label)).style?.color;
  }

  testWidgets('names each status', (tester) async {
    for (final (status, label, color) in [
      (DocStatus.draft, 'Draft', AccountingTokens.ink3),
      (DocStatus.sent, 'Unpaid', AccountingTokens.accent),
      (DocStatus.partiallyPaid, 'Part paid', AccountingTokens.accent),
      (DocStatus.paid, 'Paid', AccountingTokens.gainInk),
      (DocStatus.overdue, 'Overdue', AccountingTokens.lossInk),
    ]) {
      expect(await pump(tester, _bill(status), label), color);
    }
  });

  // Bills written before they carried a total never said what was paid.
  testWidgets('does not call an old purchase bill unpaid', (tester) async {
    final old = _bill(DocStatus.sent, total: null);
    expect(await pump(tester, old, 'Recorded'), AccountingTokens.ink3);
    expect(find.text('Unpaid'), findsNothing);
  });
}
