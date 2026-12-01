import 'dart:async';

import 'package:flipper_dashboard/features/branch_location/branch_services.dart';
import 'package:flipper_dashboard/features/config/system_config_tokens.dart';
import 'package:flipper_dashboard/features/config/widgets/config_chrome.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/ebm_init_errors.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:supabase_models/brick/models/BusinessInfo.dart';

/// How long the dialog waits for the branch's saved EBM details before
/// showing empty fields instead.
@visibleForTesting
Duration ebmPrefillTimeout = const Duration(seconds: 5);

/// Re-initialize EBM: asks RRA's VSDC again for this branch's device details
/// (TIN, BHF ID, device serial), in the same chrome as System Configuration.
/// On success the taxpayer and branch RRA returned replace the form.
class ReInitializeEbmDialog extends ConsumerStatefulWidget {
  const ReInitializeEbmDialog({super.key});

  @override
  ConsumerState<ReInitializeEbmDialog> createState() =>
      _ReInitializeEbmDialogState();
}

class _ReInitializeEbmDialogState extends ConsumerState<ReInitializeEbmDialog> {
  final _formKey = GlobalKey<FormState>();
  final _tin = TextEditingController();
  final _bhfId = TextEditingController();
  final _serial = TextEditingController();

  bool _loading = true;
  bool _noBranch = false;
  bool _submitting = false;
  String? _error;
  BusinessInfo? _result;

  @override
  void initState() {
    super.initState();
    _prefill();
  }

  @override
  void dispose() {
    _tin.dispose();
    _bhfId.dispose();
    _serial.dispose();
    super.dispose();
  }

  Future<void> _prefill() async {
    final services = ref.read(branchServicesProvider);
    final branchId = services.box.getBranchId();
    if (branchId == null) {
      // Runs from initState, so no context lookups here: build says it.
      _noBranch = true;
      _loading = false;
      return;
    }
    try {
      final ebm = await services.strategy
          .ebm(branchId: branchId)
          .timeout(ebmPrefillTimeout);
      if (ebm != null) {
        _tin.text = ebm.tinNumber.toString();
        _bhfId.text = ebm.bhfId;
        _serial.text = ebm.dvcSrlNo;
      }
    } catch (e) {
      // Nothing to pre-fill: the fields stay empty for the cashier to type.
      debugPrint('Re-initialize EBM: could not load saved details: $e');
    }
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _submit() async {
    if (_submitting || !(_formKey.currentState?.validate() ?? false)) return;
    setState(() {
      _submitting = true;
      _error = null;
    });
    try {
      final info = await ref
          .read(branchServicesProvider)
          .strategy
          .initializeEbm(
            tin: _tin.text.trim(),
            bhfId: _bhfId.text.trim(),
            dvcSrlNo: _serial.text.trim(),
          );
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _result = info;
      });
    } catch (e, st) {
      debugPrint('Re-initialize EBM failed: $e\n$st');
      if (!mounted) return;
      setState(() {
        _submitting = false;
        _error = _messageFor(e);
      });
    }
  }

  /// Only RRA's own refusal is shown word for word; internal errors (missing
  /// EBM row, HTTP status, HTML bodies) get a plain localized line.
  String _messageFor(Object error) {
    final l10n = context.flipperL10n;
    switch (classifyEbmInitError(error)) {
      case EbmInitFailure.rejected:
        final message = (error as EbmInitRejected).message;
        return message.isEmpty ? l10n.ebmInitFailedGeneric : message;
      case EbmInitFailure.unreachable:
        return l10n.ebmInitUnreachable;
      case EbmInitFailure.noBranch:
        return l10n.ebmNoActiveBranch;
      case EbmInitFailure.other:
        return l10n.ebmInitFailedGeneric;
    }
  }

  String? _required(String? value, String message) =>
      (value?.trim().isEmpty ?? true) ? message : null;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Dialog(
      backgroundColor: Colors.transparent,
      elevation: 0,
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      child: ConfigDialogCard(
        maxWidth: 520,
        header: ConfigHeader(
          icon: Icons.sync,
          title: l10n.reinitializeEbm,
          subtitle: l10n.ebmReinitSubtitle,
          onClose: _submitting ? null : () => Navigator.of(context).maybePop(),
        ),
        body: _loading
            ? const Padding(
                padding: EdgeInsets.symmetric(vertical: 32),
                child: Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.5,
                      color: SystemConfigTokens.accent,
                    ),
                  ),
                ),
              )
            : _result != null
            ? _Success(info: _result!)
            : _buildForm(context),
      ),
    );
  }

  Widget _buildForm(BuildContext context) {
    final l10n = context.flipperL10n;
    final digitsOnly = [FilteringTextInputFormatter.digitsOnly];
    return Form(
      key: _formKey,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConfigTextField(
            fieldKey: const ValueKey('ebmTin'),
            controller: _tin,
            label: 'TIN',
            prefixIcon: Icons.tag,
            keyboardType: TextInputType.number,
            inputFormatters: digitsOnly,
            validator: (v) => _required(v, l10n.ebmTinRequired),
          ),
          const SizedBox(height: 14),
          ConfigTextField(
            fieldKey: const ValueKey('ebmBhfId'),
            controller: _bhfId,
            label: 'BHF ID',
            prefixIcon: Icons.store_outlined,
            keyboardType: TextInputType.number,
            inputFormatters: digitsOnly,
            validator: (v) => _required(v, l10n.ebmBhfIdRequired),
          ),
          const SizedBox(height: 14),
          ConfigTextField(
            fieldKey: const ValueKey('ebmDeviceSerial'),
            controller: _serial,
            label: l10n.ebmDeviceSerial,
            prefixIcon: Icons.point_of_sale_outlined,
            validator: (v) => _required(v, l10n.ebmDeviceSerialRequired),
            onFieldSubmitted: (_) => _submit(),
          ),
          if (_noBranch) ...[
            const SizedBox(height: 16),
            ConfigNotice(
              key: const ValueKey('ebmReinitNoBranch'),
              tone: ConfigNoticeTone.warning,
              message: l10n.ebmNoActiveBranch,
            ),
          ],
          if (_error != null) ...[
            const SizedBox(height: 16),
            ConfigNotice(
              key: const ValueKey('ebmReinitError'),
              tone: ConfigNoticeTone.error,
              message: _error!,
              onDismiss: _submitting
                  ? null
                  : () => setState(() => _error = null),
            ),
          ],
          const SizedBox(height: 20),
          Align(
            alignment: Alignment.centerRight,
            child: ConfigActionButton(
              key: const ValueKey('ebmReinitSubmit'),
              label: _submitting ? l10n.ebmProcessing : l10n.ebmReinitialize,
              icon: Icons.sync,
              busy: _submitting,
              onPressed: _submitting || _noBranch ? null : _submit,
            ),
          ),
        ],
      ),
    );
  }
}

/// What RRA returned: the taxpayer and branch this till now signs for.
class _Success extends StatelessWidget {
  const _Success({required this.info});

  final BusinessInfo info;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ConfigNotice(
          key: const ValueKey('ebmReinitSuccess'),
          tone: ConfigNoticeTone.success,
          message: l10n.ebmInitSuccess,
        ),
        const SizedBox(height: 16),
        ConfigGroup(
          children: [
            _InfoRow(
              first: true,
              icon: Icons.person_outline,
              label: l10n.ebmTaxpayerName,
              value: info.taxprNm,
            ),
            _InfoRow(
              icon: Icons.store_outlined,
              label: l10n.branchesName,
              value: '${info.bhfNm} (${info.bhfId})',
            ),
          ],
        ),
        const SizedBox(height: 20),
        Align(
          alignment: Alignment.centerRight,
          child: ConfigActionButton(
            key: const ValueKey('ebmReinitDone'),
            label: l10n.done,
            onPressed: () => Navigator.of(context).maybePop(),
          ),
        ),
      ],
    );
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.label,
    required this.value,
    this.first = false,
  });

  final IconData icon;
  final String label;
  final String value;
  final bool first;

  @override
  Widget build(BuildContext context) {
    return ConfigGroupRow(
      first: first,
      child: Row(
        children: [
          Icon(icon, size: 18, color: SystemConfigTokens.accent),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: GoogleFonts.outfit(
                    fontSize: 12,
                    color: SystemConfigTokens.muted,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: GoogleFonts.outfit(
                    fontSize: 14.5,
                    fontWeight: FontWeight.w600,
                    color: SystemConfigTokens.ink,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
