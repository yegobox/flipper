import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_ui/dialogs/WorkOrderDetailsDialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:supabase_models/brick/models/work_order.model.dart';

void main() {
  setUpAll(() => GoogleFonts.config.allowRuntimeFetching = false);

  Future<void> pump(
    WidgetTester tester,
    List<WorkOrderMaterial> materials,
  ) async {
    tester.view.physicalSize = const Size(1200, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: FlipperLocalizationDelegates.delegates,
        supportedLocales: FlipperLocalizationDelegates.supportedLocales,
        home: WorkOrderDetailsDialog(
          workOrder: WorkOrder(
            id: 'a1b2c3d4-0000-4000-8000-000000000001',
            branchId: 'b1',
            businessId: 'biz1',
            variantId: 'bread',
            variantName: 'Bread',
            plannedQuantity: 10,
            targetDate: DateTime(2026, 12, 25),
            materials: materials,
          ),
        ),
      ),
    );
    // The first fonts load in real time and schedule a relayout: let them land
    // here, not after the test ends.
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('lists each raw material for the whole order', (tester) async {
    await pump(tester, const [
      WorkOrderMaterial(
        variantId: 'flour',
        name: 'Flour',
        qtyPerUnit: 0.25,
        unit: 'kg',
      ),
      WorkOrderMaterial(variantId: 'egg', name: 'Egg', qtyPerUnit: 2),
    ]);
    expect(find.text('Raw materials'), findsOneWidget);
    expect(find.text('Flour'), findsOneWidget);
    expect(find.text('2.5 kg'), findsOneWidget);
    expect(find.text('20'), findsOneWidget);
  });

  testWidgets('an older order shows no materials section', (tester) async {
    await pump(tester, const []);
    expect(find.text('Raw materials'), findsNothing);
  });
}
