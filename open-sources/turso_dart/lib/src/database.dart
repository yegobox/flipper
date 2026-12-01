import 'dart:ffi';

import 'package:turso_dart/src/connection.dart';
import 'package:turso_dart/src/ffi.g.dart' as g;
import 'package:turso_dart/src/helpers.dart';

class Database implements Finalizable {
  Database._(this._ptr) {
    _finalizer.attach(this, _ptr.cast(), detach: this);
  }

  static final NativeFinalizer _finalizer = NativeFinalizer(
    Native.addressOf<NativeFunction<Void Function(Pointer<Void>)>>(
      g.database_dispose,
    ).cast(),
  );

  final Pointer<Void> _ptr;

  Connection connect() {
    final result = g.database_connect(_ptr);
    final g.FFIResponse(:ptr, :error_message) = result;
    checkIfError(error_message);
    return newConnection(ptr);
  }

  bool pull() {
    final result = g.database_pull(_ptr);
    final g.FFIBoolResponse(:value, :error_message) = result;
    checkIfError(error_message);
    return value;
  }

  /// Native address of this database, for [waitChangesAt] on another isolate.
  int get address => _ptr.address;

  /// Downloads remote changes for the database at [address] without touching
  /// the main database file, so another isolate can run this while this
  /// database keeps serving queries. Returns a handle for [applyChanges], or
  /// 0 when the remote has nothing new.
  ///
  /// The database at [address] must stay open until this returns.
  static int waitChangesAt(int address) {
    final result = g.database_wait_changes(Pointer<Void>.fromAddress(address));
    final g.FFIResponse(:ptr, :error_message) = result;
    checkIfError(error_message);
    return ptr.address;
  }

  /// Writes (and frees) a handle from [waitChangesAt]. The database is unsafe
  /// to read while this runs: call it with no open transaction and nothing
  /// else using the connection.
  void applyChanges(int changes) {
    final result = g.database_apply_changes(
      _ptr,
      Pointer<Void>.fromAddress(changes),
    );
    final g.FFIResponse(:error_message) = result;
    checkIfError(error_message);
  }

  /// Frees a handle from [waitChangesAt] that will not be applied.
  static void disposeChanges(int changes) {
    if (changes != 0) g.changes_dispose(Pointer<Void>.fromAddress(changes));
  }

  void push() {
    final result = g.database_push(_ptr);
    final g.FFIResponse(:error_message) = result;
    checkIfError(error_message);
  }
}

Database newDatabase(Pointer<Void> ptr) => Database._(ptr);
