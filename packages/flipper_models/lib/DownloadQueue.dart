import 'package:flipper_models/helperModels/talker.dart';

import 'dart:collection';

import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as path;
import 'package:path_provider/path_provider.dart';
import 'package:flipper_models/services/r2_storage_service.dart';

class DownloadQueue {
  final Queue<DownloadParams> _queue = Queue();
  final int _maxConcurrentDownloads;
  int _activeDownloads = 0;

  DownloadQueue(this._maxConcurrentDownloads);

  void addToQueue(DownloadParams params) {
    _queue.add(params);
    _processQueue();
  }

  void _processQueue() {
    while (_activeDownloads < _maxConcurrentDownloads && _queue.isNotEmpty) {
      final params = _queue.removeFirst();
      _activeDownloads++;
      _startDownload(params);
    }
  }

  void _startDownload(DownloadParams params) async {
    try {
      await downloadAssetTask(params);
      talker.warning('Download completed for ${params.assetName}');
    } catch (e) {
      talker.error('Error downloading ${params.assetName}: $e');
    } finally {
      _downloadCompleted();
    }
  }

  void _downloadCompleted() {
    _activeDownloads--;
    _processQueue();
  }
}

Future<void> downloadAssetTask(DownloadParams params) async {
  try {
    Directory directoryPath;
    if (Platform.isAndroid) {
      directoryPath = await getApplicationCacheDirectory();
    } else {
      directoryPath = await getApplicationCacheDirectory();
    }

    final filePath = path.join(directoryPath.path, params.assetName);
    final file = File(filePath);

    if (await file.exists()) {
      talker.warning('File already exists: $filePath');
      return;
    }

    talker.warning("filePathIsolate: $filePath");

    // Performance: the transfer and the disk write run in a background
    // isolate (never on the UI isolate); only the tiny presign stays here.
    await R2StorageService().downloadToFileInBackground(
      kind: params.subPath,
      branchId: params.branchId,
      name: params.assetName,
      dest: file,
    );
  } catch (error) {
    talker.error('Error in downloadAssetTask: $error');
    rethrow;
  }
}

class DownloadParams {
  final String branchId;
  final String assetName;
  final String subPath;

  DownloadParams({
    required this.branchId,
    required this.assetName,
    required this.subPath,
  });
}
