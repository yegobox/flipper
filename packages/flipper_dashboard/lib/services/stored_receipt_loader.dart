import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flipper_models/helpers/receipts_directory.dart';
import 'package:flipper_models/services/r2_storage_service.dart';
import 'package:flipper_services/proxy.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_models/brick/models/transaction.model.dart';

/// Resolved receipt PDF bytes from local disk or R2 (no new RRA request).
class StoredReceipt {
  const StoredReceipt({required this.bytes, this.localPath});

  final Uint8List bytes;
  final String? localPath;
}

/// Fetches one stored receipt PDF from remote storage into [dest].
typedef StoredReceiptDownload =
    Future<void> Function({
      required String branchId,
      required String name,
      required File dest,
    });

/// Loads a receipt PDF already generated at sale time.
class StoredReceiptLoader {
  StoredReceiptLoader({
    StoredReceiptDownload? download,
    Future<Directory> Function()? tempDir,
    this.remoteBudget = const Duration(seconds: 6),
  }) : _download = download ?? _downloadWithR2,
       _tempDir = tempDir ?? getTemporaryDirectory;

  static const _pendingUploadsKey = 'pending_receipt_uploads';

  /// How long Print / View waits for the signed PDF from R2 before it builds
  /// a copy on the device instead. R2's own limits (8s presign, 30s stall)
  /// suit background sync, not a person holding the Print button: receipts
  /// from before the R2 move (#1061) are not in R2 at all.
  final Duration remoteBudget;
  final StoredReceiptDownload _download;
  final Future<Directory> Function() _tempDir;

  static Future<void> _downloadWithR2({
    required String branchId,
    required String name,
    required File dest,
  }) => R2StorageService().downloadToFile(
    kind: 'invoices',
    branchId: branchId,
    name: name,
    dest: dest,
  );

  Future<StoredReceipt?> load(ITransaction transaction) async {
    final receiptFileName = transaction.receiptFileName?.trim();
    if (receiptFileName == null || receiptFileName.isEmpty) {
      return null;
    }

    final fromLocal = await _loadFromDocuments(receiptFileName);
    if (fromLocal != null) return fromLocal;

    final fromPending = await _loadFromPendingQueue(
      transactionId: transaction.id,
      receiptFileName: receiptFileName,
    );
    if (fromPending != null) return fromPending;

    final branchId = transaction.branchId ?? ProxyService.box.getBranchId();
    if (branchId == null || branchId.isEmpty) return null;

    return _downloadFromR2(
      branchId: branchId,
      receiptFileName: receiptFileName,
    );
  }

  /// Looks in `Documents/Flipper/Receipts`, then in the Documents root, where
  /// builds before that folder saved receipts.
  Future<StoredReceipt?> _loadFromDocuments(String receiptFileName) async {
    if (receiptFileName.isEmpty) return null;
    try {
      final docs = await getApplicationDocumentsDirectory();
      for (final folder in [receiptsPathIn(docs.path), docs.path]) {
        final path = '$folder${Platform.pathSeparator}$receiptFileName';
        final file = File(path);
        if (!await file.exists()) continue;
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) continue;
        return StoredReceipt(bytes: bytes, localPath: path);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  Future<StoredReceipt?> _loadFromPendingQueue({
    required String transactionId,
    required String receiptFileName,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_pendingUploadsKey);
      if (raw == null || raw.isEmpty) return null;

      final list = jsonDecode(raw) as List<dynamic>;
      for (final entry in list) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        if (map['transactionId']?.toString() != transactionId) continue;

        final localPath = map['localPath']?.toString() ?? '';
        if (localPath.isEmpty) continue;

        final file = File(localPath);
        if (!await file.exists()) continue;

        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) continue;
        return StoredReceipt(bytes: bytes, localPath: localPath);
      }

      // Filename match when transaction id differs (legacy queue entries).
      for (final entry in list) {
        if (entry is! Map) continue;
        final map = Map<String, dynamic>.from(entry);
        final fileName = map['fileName']?.toString() ?? '';
        if (!receiptFileName.startsWith(fileName) && fileName.isNotEmpty) {
          continue;
        }
        final localPath = map['localPath']?.toString() ?? '';
        if (localPath.isEmpty) continue;
        final file = File(localPath);
        if (!await file.exists()) continue;
        final bytes = await file.readAsBytes();
        if (bytes.isEmpty) continue;
        return StoredReceipt(bytes: bytes, localPath: localPath);
      }
    } catch (_) {
      return null;
    }
    return null;
  }

  /// Downloads still running, by the temp path they publish to. Shared by
  /// every loader: Print and View build a new one per tap.
  static final Map<String, Future<bool>> _inFlight = {};
  static int _attempt = 0;

  Future<StoredReceipt?> _downloadFromR2({
    required String branchId,
    required String receiptFileName,
  }) async {
    try {
      final tempDir = await _tempDir();
      final localPath = '${tempDir.path}/$receiptFileName';

      // A download that finished after an earlier tap gave up serves this one.
      final cached = await _readNonEmpty(localPath);
      if (cached != null) return cached;

      // Offline, missing or slow: return null within [remoteBudget], so the
      // caller builds a copy on the device instead of leaving "Preparing…" up.
      // `timeout` does not cancel the download, so a second tap joins the one
      // still running instead of starting another writer.
      var pending = _inFlight[localPath];
      if (pending == null) {
        final started = _fetchOnce(
          branchId: branchId,
          receiptFileName: receiptFileName,
          localPath: localPath,
        );
        pending = _inFlight[localPath] = started;
        unawaited(
          started.whenComplete(() {
            if (identical(_inFlight[localPath], started)) {
              _inFlight.remove(localPath);
            }
          }),
        );
      }
      if (!await pending.timeout(remoteBudget)) return null;

      return _readNonEmpty(localPath);
    } catch (_) {
      return null;
    }
  }

  /// One download into a name of its own, then an atomic rename onto
  /// [localPath], so no reader ever sees a half-written PDF. Never throws:
  /// nobody may be listening once the budget has passed.
  Future<bool> _fetchOnce({
    required String branchId,
    required String receiptFileName,
    required String localPath,
  }) async {
    final attempt = File('$localPath.${++_attempt}.download');
    try {
      await _download(branchId: branchId, name: receiptFileName, dest: attempt);
      if (!await attempt.exists() || await attempt.length() == 0) return false;
      await attempt.rename(localPath);
      return true;
    } catch (_) {
      return false;
    } finally {
      // Whatever a failed attempt left behind, including the R2 client's own
      // `.part` file.
      for (final leftover in [attempt, File('${attempt.path}.part')]) {
        try {
          if (await leftover.exists()) await leftover.delete();
        } catch (_) {}
      }
    }
  }

  Future<StoredReceipt?> _readNonEmpty(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    final bytes = await file.readAsBytes();
    if (bytes.isEmpty) return null;
    return StoredReceipt(bytes: bytes, localPath: path);
  }
}
