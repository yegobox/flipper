import 'package:flipper_dashboard/widgets/add_new_customer_button.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Widget _host(Widget child) => MaterialApp(
  localizationsDelegates: FlipperLocalizationDelegates.delegates,
  supportedLocales: FlipperLocalizationDelegates.supportedLocales,
  home: Scaffold(body: Center(child: child)),
);

void main() {
  testWidgets('fills the column by default (phone layout)', (tester) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 600,
          child: AddNewCustomerButton(
            label: 'Add new customer',
            onPressed: () {},
          ),
        ),
      ),
    );

    expect(tester.getSize(find.byType(AddNewCustomerButton)).width, 600);
  });

  testWidgets('desktop passes a bounded width and is not stretched', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1400, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _host(
        SizedBox(
          width: 1000,
          child: Row(
            children: [
              AddNewCustomerButton(
                width: 240,
                label: 'Add new customer',
                onPressed: () {},
              ),
            ],
          ),
        ),
      ),
    );

    expect(tester.getSize(find.byType(AddNewCustomerButton)).width, 240);
  });
}
