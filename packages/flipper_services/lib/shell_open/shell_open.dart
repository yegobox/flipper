/// Opens a file with the app the OS associates with it, without a console.
///
/// [shellOpenFile] returns false where there is no native path (web, macOS,
/// Linux) or the shell refused, so callers fall back to `OpenFilex`.
library;

export 'package:flipper_services/shell_open/shell_open_stub.dart'
    if (dart.library.ffi) 'package:flipper_services/shell_open/shell_open_io.dart';
