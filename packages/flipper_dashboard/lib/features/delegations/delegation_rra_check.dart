import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flutter/material.dart';

/// Nobody here knows whether RRA signed the receipt of job [id], so the person
/// decides. Returns what to tell them, or null when they did not answer.
Future<String?> askWhetherRraHasIt(
  BuildContext context,
  DittoDelegationJobStore store,
  String id,
) async {
  final l10n = context.flipperL10n;
  // The answer counts only for the try they are asked about.
  DelegationJob? job;
  try {
    job = await store.read(id);
  } catch (e, s) {
    talker.error('[delegation-ui] job not read: $e', s);
  }
  if (job == null) return l10n.delegationRetryError;
  if (!context.mounted) return null;
  final hasIt = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      backgroundColor: PosTokens.surface,
      title: Text(l10n.delegationCheckRraTitle),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Text(l10n.delegationCheckRraBody),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.cancel),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.delegationCheckRraSignNow),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.delegationCheckRraHasIt),
        ),
      ],
    ),
  );
  if (hasIt == null) return null;
  try {
    if (await store.answerUnknown(job, hasIt: hasIt)) {
      return hasIt
          ? l10n.delegationCheckRraConfirmed
          : l10n.delegationRetryQueued;
    }
  } catch (e, s) {
    talker.error('[delegation-ui] answer not saved: $e', s);
  }
  return l10n.delegationRetryError;
}
