import 'dart:async';

import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/perf/perf_track.dart';
import 'package:flipper_models/sync/shared_store_observers.dart'
    show afterFirstPaint;
import 'package:flipper_models/sync/utils/rra_new_variant_register.dart';
import 'package:flipper_models/sync/utils/rra_reg_state_store.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;

/// How far back a legacy half-registered item (no `rraRegState`) is still
/// finished. Older ones are left alone.
const rraLegacyResumeWindow = Duration(days: 14);

/// Rejections in a row before a sweep gives up until its next run.
const _maxConsecutiveFailures = 3;

/// Branches with a sweep running, so two never overlap.
final Set<String> _sweepsInFlight = <String>{};

/// Items a sweep failed on (RRA refused them), so they wait before the next
/// try and the items behind them are reached: 30 min after the first
/// failure, doubling, at most a day. Cleared when the item is finished.
final Map<String, ({int failures, DateTime at})> _sweepFailures = {};

/// How long an item waits after its [failures]th failed sweep.
@visibleForTesting
Duration rraSweepBackoff(int failures) {
  final minutes = 30 * (1 << (failures - 1).clamp(0, 6));
  return Duration(minutes: minutes.clamp(30, 24 * 60));
}

bool _coolingDown(String variantId, DateTime now) {
  final failed = _sweepFailures[variantId];
  return failed != null &&
      now.isBefore(failed.at.add(rraSweepBackoff(failed.failures)));
}

/// Finishes up to [limit] RRA registrations on [branchId] that stopped half
/// way: `pending` or `itemSaved` items, and legacy half-registered ones
/// touched in the last 14 days. Returns how many it finished.
///
/// One item at a time. It stops at the first item RRA does not answer for
/// (the next run tries again), after three rejections in a row, and as soon
/// as the till is on another branch. An item RRA refused waits out its
/// back-off ([rraSweepBackoff]) before it is tried again, so refused items
/// never keep the sweep from the rest. A legacy service has no stock to send,
/// so it is only marked done. Nothing in local mode, on a branch without EBM,
/// or while another sweep of the branch runs. Only the local Ditto work is
/// timed with [PerfTrack]; the RRA calls are not. Never throws.
Future<int> resumeHalfRegisteredVariants(
  String branchId, {
  RraRegisterDeps? deps,
  DateTime? now,
  int limit = 20,
}) async {
  if (branchId.isEmpty || LocalMode.isOn) return 0;
  if (!_sweepsInFlight.add(branchId)) return 0;
  var finished = 0;
  try {
    final d = deps ?? rraRegisterDeps();
    if (!await d.supports(branchId)) return 0;
    final at = now ?? DateTime.now();
    final cutoff = at.subtract(rraLegacyResumeWindow);
    final waiting = {
      for (final id in _sweepFailures.keys)
        if (_coolingDown(id, at)) id,
    };
    final found = await PerfTrack.track(
      'rra.resume_sweep',
      () => d.store.candidates(
        branchId,
        legacyCutoff: cutoff,
        // Room for the rows filtered out here.
        limit: limit * 2 + waiting.length,
      ),
    );
    var failures = 0;
    final due = found.where((c) => !waiting.contains(c.variant.id));
    for (final (:variant, :snap) in due.take(limit)) {
      // A branch switch writes the new id first: stop before touching more.
      if (d.currentBranchId() != branchId) break;
      if (snap.legacyHalfRegistered && variant.itemTyCd == '3') {
        final marked = await withRraVariantLock<bool>(
          variant.id,
          () => PerfTrack.track(
            'rra.resume_sweep.write',
            () => _completeLegacyService(variant.id, branchId, d),
          ),
          skipIfBusy: true,
        );
        if (marked == null) continue;
        if (marked) {
          finished++;
          failures = 0;
          continue;
        }
        // No longer a legacy service: the normal resume decides.
      }
      final outcome = await resumeRraRegistration(
        variant.id,
        branchId: branchId,
        trigger: 'sweep',
        deps: d,
      );
      switch (outcome) {
        case RraResumeOutcome.done:
          _sweepFailures.remove(variant.id);
          finished++;
          failures = 0;
        case RraResumeOutcome.notAnswering:
          return finished;
        case RraResumeOutcome.failed:
          final before = _sweepFailures[variant.id]?.failures ?? 0;
          _sweepFailures[variant.id] = (failures: before + 1, at: at);
          if (++failures >= _maxConsecutiveFailures) return finished;
        case RraResumeOutcome.skipped:
          break;
      }
    }
  } catch (e) {
    talker.warning('rra: resume sweep on $branchId failed: $e');
  } finally {
    _sweepsInFlight.remove(branchId);
  }
  return finished;
}

/// Marks legacy half-registered service [variantId] done, after reading it
/// again under its lock: the candidate list is from before the sweep's
/// earlier RRA calls, and a save as goods since then needs its stock master.
/// Returns false, writing nothing, when it is no longer such a service.
Future<bool> _completeLegacyService(
  String variantId,
  String branchId,
  RraRegisterDeps d,
) async {
  final snap = await d.store.read(variantId);
  if (snap == null || !snap.legacyHalfRegistered) return false;
  final variant = await d.getVariant(variantId);
  if (variant == null ||
      variant.branchId != branchId ||
      variant.itemTyCd != '3') {
    return false;
  }
  await d.store.write(
    variantId,
    state: RraRegState.done,
    ebmSynced: true,
    stockSynchronized: true,
  );
  return true;
}

/// Runs [resumeHalfRegisteredVariants] on the current branch 30 s after the
/// first paint and then every 15 minutes, once per launch.
abstract final class RraResumeSweepSchedule {
  static const firstRunDelay = Duration(seconds: 30);
  static const interval = Duration(minutes: 15);

  // Static: CronService.schedule() can run twice and is never disposed.
  static bool _started = false;
  static RraRegisterDeps? _deps;

  @visibleForTesting
  static Future<void> Function() waitFirstPaint = afterFirstPaint;

  @visibleForTesting
  static Timer Function(Duration, void Function()) timer = Timer.new;

  @visibleForTesting
  static Timer Function(Duration, void Function(Timer)) periodic =
      Timer.periodic;

  @visibleForTesting
  static Future<int> Function(String branchId, RraRegisterDeps deps) run =
      _sweep;

  static Future<int> _sweep(String branchId, RraRegisterDeps deps) =>
      resumeHalfRegisteredVariants(branchId, deps: deps);

  /// Starts the timers and hands each to [keep] (the owner cancels them).
  /// A second call does nothing.
  static void start({
    required void Function(Timer) keep,
    RraRegisterDeps? deps,
  }) {
    if (_started) return;
    _started = true;
    _deps = deps;
    unawaited(waitFirstPaint().then((_) => keep(timer(firstRunDelay, _tick))));
    keep(periodic(interval, (_) => _tick()));
  }

  static void _tick() => unawaited(_runOnCurrentBranch());

  static Future<void> _runOnCurrentBranch() async {
    if (LocalMode.isOn) return;
    try {
      final deps = _deps ?? rraRegisterDeps();
      final branchId = deps.currentBranchId();
      if (branchId == null || branchId.isEmpty) return;
      await run(branchId, deps);
    } catch (e) {
      talker.warning('rra: resume sweep could not start: $e');
    }
  }

  @visibleForTesting
  static void reset() {
    _started = false;
    _deps = null;
    _sweepsInFlight.clear();
    _sweepFailures.clear();
    waitFirstPaint = afterFirstPaint;
    timer = Timer.new;
    periodic = Timer.periodic;
    run = _sweep;
  }
}
