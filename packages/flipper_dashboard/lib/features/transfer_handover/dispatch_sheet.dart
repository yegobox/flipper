import 'package:flipper_dashboard/features/transfer_handover/handover_kit.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_providers.dart';
import 'package:flipper_dashboard/features/transfer_handover/handover_sheets.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/transfer_driver_logic.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';

/// What the sender chose when sending a transfer.
class DispatchChoice {
  const DispatchChoice({this.driver});

  /// Who carries it; null when nobody is assigned.
  final TransferDriver? driver;
}

/// "Send stock to Remera": optional driver, then Send. A sheet on phones, a
/// dialog on desktop. Null when cancelled.
Future<DispatchChoice?> showDispatchSheet(
  BuildContext context, {
  required String destinationName,
  required String summary,
  bool offerDriver = true,
}) {
  final l10n = context.flipperL10n;
  return showHandoverPanel<DispatchChoice>(
    context,
    builder: (dialog) => HandoverSheetFrame(
      dialog: dialog,
      title: l10n.dispatchTitle(destinationName),
      subtitle: summary,
      child: _DispatchBody(offerDriver: offerDriver),
    ),
  );
}

class _DispatchBody extends ConsumerStatefulWidget {
  const _DispatchBody({required this.offerDriver});

  final bool offerDriver;

  @override
  ConsumerState<_DispatchBody> createState() => _DispatchBodyState();
}

class _DispatchBodyState extends ConsumerState<_DispatchBody> {
  TransferDriver? _driver;
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final drivers = widget.offerDriver
        ? ref.watch(transferDriversProvider)
        : const AsyncValue<List<TransferDriver>>.data([]);
    final all = drivers.value ?? const <TransferDriver>[];
    final q = _query.trim().toLowerCase();
    final shown = q.isEmpty
        ? all
        : all
              .where(
                (d) =>
                    d.name.toLowerCase().contains(q) ||
                    (d.phone ?? '').contains(q),
              )
              .toList();

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.offerDriver) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 6),
            child: Text(
              l10n.dispatchDriverLabel.toUpperCase(),
              style: const TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w800,
                letterSpacing: 0.06 * 11.5,
                color: PosTokens.ink3,
              ),
            ),
          ),
          if (all.length > 6)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 4, 16, 6),
              child: TextField(
                onChanged: (v) => setState(() => _query = v),
                decoration: InputDecoration(
                  hintText: l10n.dispatchSearchDriver,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  isDense: true,
                  filled: true,
                  fillColor: PosTokens.surface2,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
          Flexible(
            child: drivers.isLoading
                ? const Padding(
                    padding: EdgeInsets.all(24),
                    child: Center(
                      child: CircularProgressIndicator(strokeWidth: 2.4),
                    ),
                  )
                : ListView(
                    shrinkWrap: true,
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    children: [
                      _DriverRow(
                        key: const ValueKey('driver-none'),
                        title: l10n.dispatchNoDriver,
                        subtitle: l10n.dispatchNoDriverHint,
                        leading: Container(
                          width: 40,
                          height: 40,
                          decoration: const BoxDecoration(
                            color: PosTokens.surface2,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.storefront_outlined,
                            size: 20,
                            color: PosTokens.ink3,
                          ),
                        ),
                        selected: _driver == null,
                        onTap: () => setState(() => _driver = null),
                      ),
                      for (final d in shown) ...[
                        _DriverRow(
                          key: ValueKey('driver-${d.userId}'),
                          title: d.name,
                          subtitle: d.phone,
                          leading: PersonAvatar(initials: d.initials),
                          selected: _driver?.userId == d.userId,
                          onTap: () => setState(() => _driver = d),
                        ),
                        if (_driver?.userId == d.userId)
                          Padding(
                            padding: const EdgeInsets.fromLTRB(64, 4, 12, 8),
                            child: Text(
                              l10n.dispatchDriverNeedsPhone(
                                d.name.split(' ').first,
                              ),
                              key: const ValueKey('driver-needs-phone'),
                              style: const TextStyle(
                                fontSize: 13,
                                color: PosTokens.ink3,
                              ),
                            ),
                          ),
                      ],
                      // A failed lookup is not an empty roster: say so and
                      // offer it again. Sending without a driver still works.
                      if (drivers.hasError && drivers.value == null)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 4, 4, 8),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  l10n.dispatchDriversFailed,
                                  style: const TextStyle(
                                    fontSize: 13,
                                    color: PosTokens.ink3,
                                  ),
                                ),
                              ),
                              TextButton(
                                onPressed: () =>
                                    ref.invalidate(transferDriversProvider),
                                child: Text(l10n.retry),
                              ),
                            ],
                          ),
                        )
                      else if (all.isEmpty && !drivers.isLoading)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                          child: Text(
                            l10n.dispatchNoDriversYet,
                            style: const TextStyle(
                              fontSize: 13,
                              color: PosTokens.ink3,
                            ),
                          ),
                        ),
                    ],
                  ),
          ),
        ],
        HandoverFooter(
          children: [
            HandoverPrimaryButton(
              key: const ValueKey('dispatch-send'),
              label: _driver == null
                  ? l10n.dispatchSend
                  : l10n.dispatchSendWith(_driver!.name.split(' ').first),
              icon: Icons.send_rounded,
              onPressed: () =>
                  Navigator.of(context).pop(DispatchChoice(driver: _driver)),
            ),
          ],
        ),
      ],
    );
  }
}

class _DriverRow extends StatelessWidget {
  const _DriverRow({
    super.key,
    required this.title,
    required this.leading,
    required this.selected,
    required this.onTap,
    this.subtitle,
  });

  final String title;
  final String? subtitle;
  final Widget leading;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? PosTokens.blueTint : Colors.transparent,
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: () {
          HapticFeedback.selectionClick();
          onTap();
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              leading,
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w700,
                        color: PosTokens.ink1,
                      ),
                    ),
                    if (subtitle != null && subtitle!.isNotEmpty)
                      Text(
                        subtitle!,
                        style: const TextStyle(
                          fontSize: 13,
                          color: PosTokens.ink3,
                        ),
                      ),
                  ],
                ),
              ),
              AnimatedSwitcher(
                duration: const Duration(milliseconds: 150),
                child: selected
                    ? const Icon(
                        Icons.check_circle_rounded,
                        key: ValueKey('on'),
                        color: PosTokens.blue,
                        size: 22,
                      )
                    : const Icon(
                        Icons.circle_outlined,
                        key: ValueKey('off'),
                        color: PosTokens.lineStrong,
                        size: 22,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
