import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_ui/style_widget/button.dart';
import 'package:flutter/material.dart';

/// Primary CTA below customer search — same [FlipperButton] as Pay.
class AddNewCustomerButton extends StatelessWidget {
  const AddNewCustomerButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.isLoading = false,
    this.width = double.infinity,
  });

  final String label;
  final VoidCallback? onPressed;
  final bool isLoading;

  /// Full width by default (phone column); desktop passes a bounded width.
  final double width;

  @override
  Widget build(BuildContext context) {
    return FlipperButton(
      width: width,
      height: PosTokens.payButtonHeight,
      color: PosTokens.blue,
      text: isLoading ? context.flipperL10n.addCustomerOpening : label,
      isLoading: isLoading,
      onPressed: onPressed,
    );
  }
}
