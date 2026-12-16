import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The folder receipt PDFs are saved in, relative to the app's Documents
/// folder. On Windows that is `C:\Users\<you>\Documents\Flipper\Receipts`.
///
/// Receipts used to land loose in Documents. [moveLegacyReceiptsOnce] moves
/// them here; readers still look in the Documents root for any it left
/// behind (see `StoredReceiptLoader`).
const List<String> receiptsSubfolder = ['Flipper', 'Receipts'];

/// `<documents>/Flipper/Receipts`, with the platform's separator.
String receiptsPathIn(String documentsPath) =>
    p.joinAll([documentsPath, ...receiptsSubfolder]);

/// The receipts folder, created on first use.
///
/// [documents] stands in for `getApplicationDocumentsDirectory` in tests.
Future<Directory> receiptsDirectory({
  Future<Directory> Function()? documents,
}) async {
  final docs = await (documents ?? getApplicationDocumentsDirectory)();
  final dir = Directory(receiptsPathIn(docs.path));
  await dir.create(recursive: true);
  return dir;
}

/// Where each receipt PDF is being saved in [receiptsDirectory], by the bytes
/// themselves. Weak: an entry goes when its PDF is no longer used.
final Expando<Future<String?>> _savedReceipts = Expando('savedReceipts');

/// Records that [pdf] is being written to the receipts folder; [path]
/// completes with the file's path, or null when the write failed (a OneDrive
/// or Controlled Folder Access lock).
///
/// The receipt package calls this before its first await, so the record is
/// there before the PDF reaches Flipper's printer picker. "Save as PDF" then
/// opens that file instead of writing a second copy to Temp.
///
/// Keyed by the bytes, not the transaction id: the picker opens a file only
/// when it holds exactly the PDF being shown. A copy or refund is saved under
/// its own row's id (#1074) while the picker still has the sale, and a bill
/// printed for a sale is never saved at all.
void rememberSavedReceipt(Uint8List pdf, Future<String?> path) {
  _savedReceipts[pdf] = path;
}

/// The file [pdf] was saved to in the receipts folder, or null when it was
/// not saved there, the save failed, the file is gone, or the save has not
/// finished within [wait]. Never throws.
Future<String?> savedReceiptPath(
  Uint8List pdf, {
  Duration wait = const Duration(seconds: 3),
}) async {
  final pending = _savedReceipts[pdf];
  if (pending == null) return null;
  try {
    final path = await pending.timeout(wait);
    if (path == null) return null;
    return await File(path).exists() ? path : null;
  } catch (_) {
    return null;
  }
}

/// [error] made safe for a receipt log line: without a file path or receipt
/// name, which now carry the customer's name.
///
/// A [FileSystemException] keeps its message and OS error, and a
/// [ProcessException] its message and code, but not the path or arguments.
/// Anything else is its text with every one of [names] (file names or paths
/// that may appear in it, such as an R2 upload URL) replaced by `<receipt>`.
String receiptErrorForLog(Object error, {Iterable<String?> names = const []}) {
  if (error is FileSystemException) {
    final os = error.osError;
    return 'FileSystemException: ${error.message}${os == null ? '' : ' ($os)'}';
  }
  if (error is ProcessException) {
    return 'ProcessException: ${error.message} (code ${error.errorCode})';
  }
  var text = '$error';
  for (final name in names) {
    if (name != null && name.isNotEmpty) {
      text = text.replaceAll(name, '<receipt>');
    }
  }
  return text;
}

/// The receipts folder for a receipt that was saved at [localPath] in the
/// Documents root, or null when [localPath] is not directly in a folder.
String? movedReceiptPath(String localPath) {
  final dir = p.dirname(localPath);
  if (dir == localPath || dir == '.') return null;
  return p.join(receiptsPathIn(dir), p.basename(localPath));
}

/// The receipt queued for upload at [localPath]: that file, or the same name
/// in the receipts folder once [moveLegacyReceiptsOnce] has moved it. Null
/// when neither exists.
Future<File?> findQueuedReceipt(String localPath) async {
  final file = File(localPath);
  if (await file.exists()) return file;
  final moved = movedReceiptPath(localPath);
  if (moved == null) return null;
  final movedFile = File(moved);
  return await movedFile.exists() ? movedFile : null;
}

const _movedFlagKey = 'legacy_receipts_moved_v1';

/// Moves receipts that older builds saved loose in Documents into
/// [receiptsSubfolder], once per device. Every failure is logged and ignored.
///
/// Only the Documents lookup (a plugin call) runs on the calling isolate. The
/// listing and the renames run in a background isolate, and a rename within
/// one folder tree is a metadata change, so no file is read or copied (a
/// OneDrive file that lives only in the cloud stays there).
///
/// The device is marked done only when Documents could be listed, so a
/// folder that was briefly unavailable (OneDrive not mounted) is tried again
/// at the next launch. Returns how many receipts moved, or null when it did
/// not run to the end. [documents] stands in for the Documents lookup in
/// tests.
Future<int?> moveLegacyReceiptsOnce({
  Future<Directory> Function()? documents,
}) async {
  if (kIsWeb) return null;
  try {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(_movedFlagKey) ?? false) return null;
    final docs = await (documents ?? getApplicationDocumentsDirectory)();
    final path = docs.path;
    final moved = await Isolate.run(() => moveLegacyReceiptsIn(path));
    if (moved == null) {
      debugPrint('Old receipts not moved: could not list $path');
      return null;
    }
    await prefs.setBool(_movedFlagKey, true);
    debugPrint('Moved $moved old receipt(s) into ${receiptsPathIn(path)}');
    return moved;
  } catch (e) {
    debugPrint('Old receipts not moved: $e');
    return null;
  }
}

/// Old receipt names: `yyyyMMdd_HHmmss.pdf`.
final _legacyReceiptName = RegExp(
  r'^(\d{4})(\d{2})(\d{2})_(\d{2})(\d{2})(\d{2})\.pdf$',
);

/// How far a receipt's modified time may be from the time in its name.
/// Flipper wrote the file the moment it named it, so a file whose times
/// disagree by more than this is someone else's (a scan, a copy) and stays.
const legacyReceiptClockSlack = Duration(minutes: 10);

/// Moves Flipper's old receipts from [documentsPath] into its receipts folder
/// and returns how many moved, or null when [documentsPath] could not be
/// listed. Synchronous: run it off the main isolate.
///
/// A file moves only when its name is exactly `yyyyMMdd_HHmmss.pdf` and its
/// modified time matches that name. Nothing is overwritten. A file that is
/// open or locked stays where it is.
@visibleForTesting
int? moveLegacyReceiptsIn(String documentsPath) {
  final List<FileSystemEntity> entries;
  try {
    entries = Directory(documentsPath).listSync(followLinks: false);
  } catch (_) {
    return null;
  }
  final target = Directory(receiptsPathIn(documentsPath));
  var moved = 0;
  for (final entry in entries) {
    if (entry is! File) continue;
    final name = p.basename(entry.path);
    final m = _legacyReceiptName.firstMatch(name);
    if (m == null) continue;
    try {
      final named = DateTime(
        int.parse(m[1]!),
        int.parse(m[2]!),
        int.parse(m[3]!),
        int.parse(m[4]!),
        int.parse(m[5]!),
        int.parse(m[6]!),
      );
      final age = entry.lastModifiedSync().difference(named).abs();
      if (age > legacyReceiptClockSlack) continue;
      target.createSync(recursive: true);
      final dest = p.join(target.path, name);
      if (File(dest).existsSync()) continue;
      entry.renameSync(dest);
      moved++;
    } catch (_) {
      // In use, locked or unreadable: the reprint lookup still finds it.
    }
  }
  return moved;
}
