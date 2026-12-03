import 'package:uuid/uuid.dart';

/// The id a new stock request is written under: the caller's own (so a
/// retry of the same send lands on the same request) or a fresh one.
String stockRequestId(String? requested) => requested ?? const Uuid().v4();
