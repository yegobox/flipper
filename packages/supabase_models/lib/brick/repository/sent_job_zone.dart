import 'dart:async';

import 'package:flutter/foundation.dart' show visibleForTesting;

/// The receipt another till sent, while this computer signs and prints it.
///
/// Everything started inside [run] sees that till's branch and values, even if
/// someone here switches branch or serves a customer meanwhile. Code outside
/// never sees them.
class SentJobZone {
  SentJobZone({this.branchId, this.businessId, this.till});

  final String? branchId;
  final String? businessId;

  /// What the sending till had in its own box.
  final Object? till;

  DateTime? _doneAt;

  /// Long enough for the stock report that follows a signed sale. After that,
  /// a listener or timer first created inside the job sees this till again.
  @visibleForTesting
  static Duration afterwards = const Duration(minutes: 2);

  static const _key = #flipperSentJob;

  static SentJobZone? get current {
    final job = Zone.current[_key] as SentJobZone?;
    final doneAt = job?._doneAt;
    if (doneAt == null) return job;
    return DateTime.now().difference(doneAt) < afterwards ? job : null;
  }

  Future<T> run<T>(Future<T> Function() body) =>
      runZoned(body, zoneValues: {_key: this}).whenComplete(
        () => _doneAt = DateTime.now(),
      );
}
