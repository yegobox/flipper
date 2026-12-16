import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

/// Opens [path] in its associated app through `ShellExecuteW` on Windows and
/// returns true when the shell accepted it. False on any other platform, or
/// when the shell refused (no app for the type, file gone), so the caller can
/// fall back to `OpenFilex`.
///
/// `OpenFilex` on Windows runs `cmd /c start "" <path>` and waits for cmd to
/// exit, so every Save as PDF first started a console process. The shell call
/// here is direct. It runs in a background isolate so a slow handler never
/// stalls the till's UI thread.
Future<bool> shellOpenFile(String path) async {
  if (!Platform.isWindows) return false;
  try {
    return await Isolate.run(
      () => _shellExecuteOpen(path) > 32,
      debugName: 'shell-open',
    );
  } catch (_) {
    return false;
  }
}

/// `ShellExecuteW(0, "open", path, NULL, NULL, SW_SHOWNORMAL)`. Values above
/// 32 mean success. COM is initialised for this thread first, as the shell
/// may hand the file to a COM-based handler.
int _shellExecuteOpen(String path) {
  final hr = CoInitializeEx(
    nullptr,
    COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE,
  );
  final verb = 'open'.toNativeUtf16();
  final file = path.toNativeUtf16();
  try {
    return ShellExecute(NULL, verb, file, nullptr, nullptr, SW_SHOWNORMAL);
  } finally {
    free(verb);
    free(file);
    if (hr >= 0) CoUninitialize();
  }
}
