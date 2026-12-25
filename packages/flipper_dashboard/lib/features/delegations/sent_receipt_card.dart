import 'dart:async';
import 'dart:typed_data';

import 'package:flipper_dashboard/features/delegations/delegation_computer_picker.dart';
import 'package:flipper_dashboard/features/delegations/delegation_list_screen.dart'
    show delegationStoreProvider;
import 'package:flipper_dashboard/features/delegations/delegation_rra_check.dart';
import 'package:flipper_dashboard/features/delegations/sent_receipt_state.dart';
import 'package:flipper_dashboard/services/pdf_presentation_service.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/helpers/receipt_pdf_filename.dart';
import 'package:flipper_models/helpers/receipts_directory.dart';
import 'package:flipper_models/providers/device_provider.dart';
import 'package:flipper_services/delegated_receipt.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/posthog_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:supabase_models/brick/models/device.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

/// Lays out a receipt that was sent away, for "Save as PDF".
final sentReceiptPdfProvider =
    Provider<Future<Uint8List> Function(DelegationJob)>((ref) {
      final store = ref.watch(delegationStoreProvider);
      return (job) => pdfOfSentReceipt(
        job,
        store: store,
        capella: getIt<SyncStrategy>(
          instanceName: 'strategy',
        ).getStrategy(Strategy.capella),
      );
    });

/// Counts how delegation does, without anything about the sale or customer.
final delegationMeasureProvider =
    Provider<void Function(String event, Map<String, Object> properties)>(
      (ref) =>
          (event, properties) => unawaited(
            PosthogService.instance.capture(event, properties: properties),
          ),
    );

/// Follows one receipt sent to another computer until it is printed. When it
/// is not, says why, with the one or two things that help.
class SentReceiptCard extends ConsumerStatefulWidget {
  const SentReceiptCard({
    super.key,
    required this.receipt,
    required this.onClose,
  });

  final ReceiptSentAwayEvent receipt;
  final VoidCallback onClose;

  @override
  ConsumerState<SentReceiptCard> createState() => _SentReceiptCardState();
}

class _SentReceiptCardState extends ConsumerState<SentReceiptCard> {
  final _since = Stopwatch()..start();
  final _measured = <SentReceiptState>{};
  StreamSubscription<DelegationJob?>? _job;
  Timer? _patience;
  Timer? _closing;
  DelegationJob? _latest;
  late SentReceiptState _state;
  bool _busy = false;

  /// What went wrong with the button just pressed.
  String? _trouble;

  /// The computer picked here instead of the one in settings.
  Device? _other;

  LocalStorage get _box => getIt<LocalStorage>();

  @override
  void initState() {
    super.initState();
    final id = widget.receipt.jobId;
    _state = id == null ? SentReceiptState.notSent : SentReceiptState.sending;
    if (id == null) {
      _measure();
      return;
    }
    _wait();
    _job = ref
        .read(delegationStoreProvider)
        .watchJob(id)
        .listen(
          _onJob,
          onError: (Object e, StackTrace s) =>
              talker.error('[delegation-ui] receipt not followed: $e', s),
        );
  }

  @override
  void dispose() {
    _patience?.cancel();
    _closing?.cancel();
    unawaited(_job?.cancel());
    super.dispose();
  }

  void _wait() {
    _patience?.cancel();
    if (_state != SentReceiptState.sending &&
        _state != SentReceiptState.printing) {
      return;
    }
    _patience = Timer(
      SentReceiptState.patience(_state),
      () => _show(SentReceiptState.of(_latest, silent: true)),
    );
  }

  void _onJob(DelegationJob? job) {
    // Not readable yet, or cleaned up: nothing new to say.
    if (job == null || !mounted) return;
    _latest = job;
    _show(SentReceiptState.of(job));
    _wait();
  }

  void _show(SentReceiptState state) {
    if (!mounted) return;
    setState(() {
      if (state != _state) _trouble = null;
      _state = state;
    });
    _measure();
    _closing?.cancel();
    if (state == SentReceiptState.over) {
      widget.onClose();
    } else if (state == SentReceiptState.printed) {
      _closing = Timer(const Duration(seconds: 3), widget.onClose);
    }
  }

  void _measure() {
    if (!_state.isProblem && _state != SentReceiptState.printed) return;
    if (!_measured.add(_state)) return;
    ref.read(delegationMeasureProvider)('delegated_receipt', {
      'outcome': _state.name,
      'job': _isPrintOnly ? 'print_only' : 'sign_and_print',
      'seconds': _since.elapsed.inSeconds,
    });
  }

  /// Only a print-only job can fail to be sent without Pay failing too.
  bool get _isPrintOnly =>
      widget.receipt.jobId == null || (_latest?.isPrintOnly ?? false);

  String _name(FlipperAppLocalizations l10n) {
    final other = _other;
    if (other != null) return other.displayLabel;
    final to = widget.receipt.toDeviceId;
    final name = _box.readString(key: 'selectedDelegationDeviceName');
    return to == _box.selectedDelegationDeviceId() &&
            name != null &&
            name.isNotEmpty
        ? name
        : l10n.delegationOtherComputer;
  }

  /// Runs [action] once at a time. It returns what to say when it did not
  /// work, or null.
  Future<void> _do(Future<String?> Function() action) async {
    if (_busy) return;
    final failed = context.flipperL10n.delegationRetryError;
    setState(() {
      _busy = true;
      _trouble = null;
    });
    String? trouble;
    try {
      trouble = await action();
    } catch (e, s) {
      talker.error('[delegation-ui] $_state not sorted out: $e', s);
      trouble = failed;
    }
    if (!mounted) return;
    setState(() {
      _busy = false;
      _trouble = trouble;
    });
  }

  Future<void> _printAgain() => _do(() async {
    final l10n = context.flipperL10n;
    final store = ref.read(delegationStoreProvider);
    return await store.retry(_latest!.id) ? null : l10n.delegationRetryError;
  });

  Future<void> _sendAgain() => _do(() async {
    // This says so with a card of its own.
    await widget.receipt.sendAgain!();
    widget.onClose();
    return null;
  });

  Future<void> _check() => _do(() async {
    final message = await askWhetherRraHasIt(
      context,
      ref.read(delegationStoreProvider),
      _latest!.id,
    );
    return mounted && message == context.flipperL10n.delegationRetryError
        ? message
        : null;
  });

  Future<void> _sendElsewhere() => _do(() async {
    final l10n = context.flipperL10n;
    final job = _latest!;
    final store = ref.read(delegationStoreProvider);
    final computer = await showDialog<Device>(
      context: context,
      builder: (_) => _PickComputer(
        branchId: job.branchId!,
        thisDeviceId: _box.getThisDeviceId(),
      ),
    );
    if (computer == null || !mounted) return null;
    // It may have moved on while they were choosing.
    if (!await store.sendTo(_latest!, computer.id)) {
      return l10n.delegationRetryError;
    }
    if (mounted) setState(() => _other = computer);
    return null;
  });

  Future<void> _savePdf() => _do(() async {
    final job = _latest!;
    final layOut = ref.read(sentReceiptPdfProvider);
    // Its own message says what went wrong.
    await PdfPresentationService(saveDirectory: receiptsDirectory).present(
      context,
      mode: PdfPresentationMode.download,
      build: () => layOut(job),
      filename: () => buildReceiptPdfFilename(
        customerName: job.doc['customerName'] as String?,
      ),
    );
    return null;
  });

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final name = _name(l10n);
    final reason = _latest?.doc['errorMessage'] as String?;
    final canMove = _latest?.canGoElsewhere ?? false;
    final (title, detail) = switch (_state) {
      SentReceiptState.sending => (l10n.delegationTillSending(name), null),
      SentReceiptState.printing => (l10n.delegationTillPrinting(name), null),
      SentReceiptState.printed ||
      SentReceiptState.over => (l10n.delegationTillPrinted(name), null),
      SentReceiptState.noAnswer => (
        l10n.delegationTillNoAnswer(name),
        _isPrintOnly ? null : l10n.delegationTillSignWaits,
      ),
      SentReceiptState.notPrinted => (
        l10n.delegationTillNotPrinted(name),
        reason,
      ),
      SentReceiptState.waitingForRra => (
        l10n.delegationTillNotSigned,
        l10n.delegationTillRraWaits(name),
      ),
      SentReceiptState.notSigned => (l10n.delegationTillNotSigned, reason),
      SentReceiptState.unknown => (l10n.delegationTillUnknown, null),
      SentReceiptState.notSent => (l10n.delegationTillNotSent, null),
    };
    final buttons = switch (_state) {
      SentReceiptState.notPrinted => [(l10n.delegationPrintAgain, _printAgain)],
      SentReceiptState.noAnswer when canMove => [
        (l10n.delegationSendOther, _sendElsewhere),
        (l10n.delegationSavePdf, _savePdf),
      ],
      SentReceiptState.notSigned when canMove => [
        (l10n.delegationSendOther, _sendElsewhere),
      ],
      SentReceiptState.unknown => [(l10n.delegationCheck, _check)],
      SentReceiptState.notSent when widget.receipt.sendAgain != null => [
        (l10n.delegationSendAgain, _sendAgain),
      ],
      _ => const <(String, Future<void> Function())>[],
    };
    final (icon, ink) = switch (_state) {
      SentReceiptState.printed ||
      SentReceiptState.over => (Icons.check_circle_rounded, PosTokens.gainInk),
      SentReceiptState.noAnswer || SentReceiptState.waitingForRra => (
        Icons.schedule_rounded,
        PosTokens.warnInk,
      ),
      final state when state.isProblem => (
        Icons.error_outline_rounded,
        PosTokens.lossInk,
      ),
      _ => (Icons.print_outlined, PosTokens.blue),
    };

    return Semantics(
      liveRegion: true,
      container: true,
      child: Material(
        color: PosTokens.surface,
        elevation: 8,
        shadowColor: Colors.black38,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(PosTokens.radiusMd),
          side: const BorderSide(color: PosTokens.line),
        ),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(14, 6, 4, 6),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(icon, color: ink, size: 20),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      title,
                      style: PosTokens.bodyStrong.copyWith(
                        color: _state.isProblem ? ink : PosTokens.ink1,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    iconSize: 18,
                    visualDensity: VisualDensity.compact,
                    color: PosTokens.ink3,
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close_rounded),
                  ),
                ],
              ),
              for (final text in [detail, _trouble])
                if (text != null && text.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(30, 0, 10, 6),
                    child: Text(
                      text,
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                      style: PosTokens.body.copyWith(
                        color: text == detail
                            ? PosTokens.ink2
                            : PosTokens.lossInk,
                      ),
                    ),
                  ),
              if (buttons.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(30, 2, 10, 8),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      for (final (label, action) in buttons)
                        FlipperButton(
                          text: label,
                          height: 40,
                          radius: PosTokens.radiusMd,
                          color: PosTokens.blue,
                          onPressed: _busy ? null : action,
                        ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PickComputer extends ConsumerWidget {
  const _PickComputer({required this.branchId, required this.thisDeviceId});

  final String branchId;
  final String? thisDeviceId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.flipperL10n;
    final devices = ref.watch(devicesForBranchProvider(branchId: branchId));
    return AlertDialog(
      backgroundColor: PosTokens.surface,
      title: Text(l10n.delegationChooseComputer),
      content: SizedBox(
        width: 420,
        child: devices.when(
          data: (all) {
            final computers = otherComputers(all, thisDeviceId);
            if (computers.isEmpty) return Text(l10n.delegationNoComputers);
            return SingleChildScrollView(
              child: DelegationComputerPicker(
                branchId: branchId,
                computers: computers,
                selectedId: null,
                onSelected: (computer) => Navigator.of(context).pop(computer),
              ),
            );
          },
          loading: () => const SizedBox(
            height: 80,
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (e, _) => Text(l10n.printDelegationLoadDevicesError('$e')),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
      ],
    );
  }
}
