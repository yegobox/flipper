import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flipper_design_system/flipper_design_system.dart';

class BarToast extends StatefulWidget {
  const BarToast({super.key, required this.message, required this.onDone});

  final String message;
  final VoidCallback onDone;

  @override
  State<BarToast> createState() => _BarToastState();
}

class _BarToastState extends State<BarToast> {
  Timer? _timer;

  @override
  void initState() {
    super.initState();
    _timer = Timer(const Duration(milliseconds: 3200), widget.onDone);
  }

  @override
  void dispose() {
    _timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FlipperMessagePosition(
    child: FlipperMessageCard(
      title: widget.message,
      tone: FlipperMessageTone.success,
      onClose: widget.onDone,
    ),
  );
}
