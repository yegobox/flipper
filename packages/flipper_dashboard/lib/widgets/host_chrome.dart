import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// The host's count of open claims. Safe to change after it is disposed: a
/// page closing with the host can release its claim a frame late.
class HostChromeClaims extends ValueNotifier<int> {
  HostChromeClaims() : super(0);

  bool _disposed = false;

  void _add(int by) {
    if (_disposed) return;
    final next = value + by;
    value = next < 0 ? 0 : next;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The bar of an app that hosts the POS (Books on the web draws
/// "← Books | POS" above it).
///
/// A full page pushed over the POS (Settings → WhatsApp Business, SMS Bridge,
/// Online shop) brings its own back button. With the host's bar still showing,
/// there would be two back controls, one inside the other. While such a page
/// holds a [HostChromeClaim], the host hides its bar, so the page's own header
/// is the only navigation. Native apps have no host and nothing changes.
class HostChrome extends InheritedWidget {
  const HostChrome({super.key, required this.claims, required super.child});

  /// How many pages currently want the host's bar out of the way.
  final HostChromeClaims claims;

  static HostChromeClaims? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<HostChrome>()?.claims;

  @override
  bool updateShouldNotify(HostChrome oldWidget) => claims != oldWidget.claims;
}

/// Asks the [HostChrome] above it, if any, to hide its bar for as long as
/// this widget is mounted.
class HostChromeClaim extends StatefulWidget {
  const HostChromeClaim({super.key, required this.child});

  final Widget child;

  @override
  State<HostChromeClaim> createState() => _HostChromeClaimState();
}

class _HostChromeClaimState extends State<HostChromeClaim> {
  HostChromeClaims? _claims;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final claims = HostChrome.maybeOf(context);
    if (identical(claims, _claims)) return;
    _release();
    _claims = claims;
    if (claims != null) _change(claims, 1);
  }

  @override
  void dispose() {
    _release();
    super.dispose();
  }

  void _release() {
    final claims = _claims;
    if (claims != null) _change(claims, -1);
    _claims = null;
  }

  /// Applied after the frame: the host is an ancestor that may be building
  /// right now, and a notifier change mid-build would rebuild it mid-frame.
  static void _change(HostChromeClaims claims, int by) {
    SchedulerBinding.instance.addPostFrameCallback((_) => claims._add(by));
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
