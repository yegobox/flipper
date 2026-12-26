import 'dart:async';

import 'package:flipper_dashboard/features/delegations/delegation_list_screen.dart'
    show delegationStoreProvider;
import 'package:flipper_dashboard/features/delegations/printer_stations_provider.dart';
import 'package:flipper_dashboard/features/delegations/delegation_measure.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_models/delegation/send_receipt_to_print.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_models/brick/models/device.model.dart';

/// The computers among [devices] that can print for [thisDeviceId].
List<Device> otherComputers(List<Device> devices, String? thisDeviceId) => [
  for (final device in devices)
    if (device.deletedAt == null &&
        device.id != thisDeviceId &&
        const {
          'windows',
          'macos',
          'linux',
        }.contains(device.deviceName?.trim().toLowerCase()))
      device,
];

/// What to call [computer] in a list with [all]: with the start of its id when
/// another one has the same name.
String computerLabel(Device computer, List<Device> all) {
  final name = computer.displayLabel;
  final isShared = all.any(
    (d) => d.id != computer.id && d.displayLabel == name,
  );
  return isShared ? '$name · ${computer.id.split('-').first}' : name;
}

/// The branch's other computers, each with whether it can print right now.
class DelegationComputerPicker extends ConsumerWidget {
  const DelegationComputerPicker({
    super.key,
    required this.branchId,
    required this.computers,
    required this.selectedId,
    required this.onSelected,
    this.actionFor,
  });

  final String branchId;
  final List<Device> computers;
  final String? selectedId;
  final ValueChanged<Device> onSelected;

  /// An extra control at the end of a row.
  final Widget? Function(Device computer)? actionFor;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final stations = ref.watch(printerStationsProvider(branchId)).value;
    return RadioGroup<String>(
      groupValue: selectedId,
      onChanged: (id) {
        for (final computer in computers) {
          if (computer.id == id) onSelected(computer);
        }
      },
      child: Column(
        children: [
          for (final computer in computers)
            RadioListTile<String>(
              value: computer.id,
              dense: true,
              contentPadding: EdgeInsets.zero,
              activeColor: PosTokens.blue,
              title: Text(
                computerLabel(computer, computers),
                style: PosTokens.bodyStrong,
              ),
              subtitle: StationHealthLine(
                health: stations?.healthOf(computer.id),
                printer: stations?.printerOf(computer.id),
              ),
              secondary: actionFor?.call(computer),
            ),
        ],
      ),
    );
  }
}

/// "Ready · POS-80", with a dot in the matching colour.
class StationHealthLine extends StatelessWidget {
  const StationHealthLine({super.key, required this.health, this.printer});

  /// Null while nothing has been read yet.
  final StationHealth? health;
  final String? printer;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final (label, dot, ink) = switch (health) {
      StationHealth.ready => (
        [l10n.delegationReady, ?printer].join(' · '),
        PosTokens.gain,
        PosTokens.gainInk,
      ),
      StationHealth.printerProblem => (
        l10n.delegationPrinterProblem,
        PosTokens.warnAmber,
        PosTokens.warnInk,
      ),
      StationHealth.unchecked => (
        l10n.delegationPrinterUnchecked,
        PosTokens.warnAmber,
        PosTokens.ink3,
      ),
      StationHealth.offline => (
        l10n.delegationOffline,
        PosTokens.loss,
        PosTokens.lossInk,
      ),
      StationHealth.unknown => (
        l10n.delegationNotSeen,
        PosTokens.ink4,
        PosTokens.ink3,
      ),
      StationHealth.checking ||
      null => (l10n.delegationChecking, PosTokens.ink4, PosTokens.ink3),
    };
    return Row(
      children: [
        Container(
          width: 8,
          height: 8,
          decoration: BoxDecoration(color: dot, shape: BoxShape.circle),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: Text(label, style: PosTokens.body.copyWith(color: ink)),
        ),
      ],
    );
  }
}

/// Prints a small page on [computer] and says whether it came out.
class DelegationTestPrint extends ConsumerStatefulWidget {
  const DelegationTestPrint({
    super.key,
    required this.branchId,
    required this.computer,
    required this.from,
  });

  final String branchId;
  final Device computer;

  /// This device's name, printed on the page.
  final String from;

  @override
  ConsumerState<DelegationTestPrint> createState() =>
      _DelegationTestPrintState();
}

class _DelegationTestPrintState extends ConsumerState<DelegationTestPrint> {
  StreamSubscription<DelegationJob?>? _job;
  Timer? _patience;
  final _since = Stopwatch();
  bool _busy = false;
  String? _result;
  Color _ink = PosTokens.ink3;

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  void _stop() {
    _patience?.cancel();
    unawaited(_job?.cancel());
    _job = null;
  }

  void _say(String text, Color ink, {bool done = true}) {
    if (!mounted) return;
    if (done) _stop();
    setState(() {
      _busy = !done;
      _result = text;
      _ink = ink;
    });
  }

  /// After [time] without news it can be tried again. This one is still
  /// followed: the computer may only be slow.
  void _waitFor(Duration time, String name) {
    _patience?.cancel();
    _patience = Timer(time, () {
      if (!mounted) return;
      _measure('no_answer');
      _say(
        context.flipperL10n.delegationNoAnswer(name),
        PosTokens.warnInk,
        done: false,
      );
      setState(() => _busy = false);
    });
  }

  void _measure(String outcome) {
    ref.read(delegationMeasureProvider)('delegation_test_print', {
      'outcome': outcome,
      'seconds': _since.elapsed.inSeconds,
    });
  }

  Future<void> _send() async {
    _since
      ..reset()
      ..start();
    final l10n = context.flipperL10n;
    final name = widget.computer.displayLabel;
    final store = ref.read(delegationStoreProvider);
    _stop();
    _say(l10n.delegationTillSending(name), PosTokens.ink3, done: false);
    try {
      final sent = await sendTestPrint(
        store: store,
        toDeviceId: widget.computer.id,
        branchId: widget.branchId,
        lines: [
          l10n.delegationTestPageTitle,
          l10n.delegationTestPageFrom(widget.from),
          l10n.delegationTestPageWorks,
        ],
      );
      if (!mounted) return;
      _waitFor(const Duration(seconds: 10), name);
      _job = store.watchJob(sent.id).listen((job) {
        switch (job?.step) {
          case DelegationStep.printed:
            _measure('printed');
            _say(l10n.delegationTestWorks(name), PosTokens.gainInk);
          case DelegationStep.printFailed:
            _measure('not_printed');
            _say(
              l10n.delegationTestFailed('${job!.doc['errorMessage'] ?? ''}'),
              PosTokens.lossInk,
            );
          case null || DelegationStep.sent:
            break;
          default:
            _say(
              l10n.delegationTillPrinting(name),
              PosTokens.ink3,
              done: false,
            );
            // Longer than it gives its printer.
            _waitFor(const Duration(minutes: 1), name);
        }
      }, onError: (Object e) => _say('$e', PosTokens.lossInk));
    } catch (e) {
      if (mounted) _measure('not_sent');
      _say('$e', PosTokens.lossInk);
    }
  }

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      FlipperButton(
        text: context.flipperL10n.delegationTestSend,
        height: 40,
        radius: PosTokens.radiusMd,
        color: PosTokens.blue,
        isLoading: _busy,
        onPressed: _busy ? null : _send,
      ),
      if (_result != null) ...[
        const SizedBox(height: 8),
        Text(_result!, style: PosTokens.body.copyWith(color: _ink)),
      ],
    ],
  );
}
