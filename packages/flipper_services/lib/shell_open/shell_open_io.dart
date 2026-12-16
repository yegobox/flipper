import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:win32/win32.dart';

// shellapi.h; package:win32 does not export them.
/// Return only once the open has been handed over, even to a DDE viewer.
const _kSeeMaskNoAsync = 0x00000100;

/// Never show the shell's own error dialog: the caller falls back instead.
const _kSeeMaskFlagNoUi = 0x00000400;

/// Opens [path] in its associated app through `ShellExecuteExW` on Windows
/// and returns true when the shell accepted it. False on any other platform,
/// or when the shell refused (no app for the type, file gone), so the caller
/// can fall back to `OpenFilex`.
///
/// `OpenFilex` on Windows runs `cmd /c start "" <path>` and waits for cmd to
/// exit, so every Save as PDF first started a console process. The shell call
/// here is direct. It runs in a background isolate so a slow handler never
/// stalls the till's UI thread.
Future<bool> shellOpenFile(String path) async {
  if (!Platform.isWindows) return false;
  try {
    return await Isolate.run(
      () => _shellExecuteOpen(path),
      debugName: 'shell-open',
    );
  } catch (_) {
    return false;
  }
}

/// `ShellExecuteExW` with verb `open` and `SW_SHOWNORMAL`.
///
/// `SEE_MASK_NOASYNC` makes the call wait until the file is handed over. The
/// isolate uninitialises COM right after, so without it a DDE viewer (Adobe
/// Acrobat) could lose the open while success was reported.
/// `SEE_MASK_FLAG_NO_UI` keeps the shell's error dialog away, so a failure
/// does not show one dialog here and another from the `OpenFilex` fallback.
///
/// Success is a non-zero return and `hInstApp` above 32. COM is initialised
/// apartment-threaded for this thread first, as the shell may hand the file
/// to a COM-based handler.
bool _shellExecuteOpen(String path) {
  final hr = CoInitializeEx(
    nullptr,
    COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE,
  );
  final verb = 'open'.toNativeUtf16();
  final file = path.toNativeUtf16();
  final info = calloc<SHELLEXECUTEINFO>();
  try {
    info.ref
      ..cbSize = sizeOf<SHELLEXECUTEINFO>()
      ..fMask = _kSeeMaskNoAsync | _kSeeMaskFlagNoUi
      ..hwnd = NULL
      ..lpVerb = verb
      ..lpFile = file
      ..lpParameters = nullptr
      ..lpDirectory = nullptr
      ..nShow = SW_SHOWNORMAL;
    final ok = ShellExecuteEx(info) != FALSE;
    return ok && info.ref.hInstApp > 32;
  } finally {
    free(info);
    free(verb);
    free(file);
    if (hr >= 0) CoUninitialize();
  }
}
