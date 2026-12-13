import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:flipper_models/bulk_rra_client.dart';
import 'package:flipper_models/data_connector_client.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:http/http.dart' as http;

/// Cloudflare R2 object storage through data-connector's `POST /api/files/presign`.
///
/// The app holds no storage credentials: it asks the connector for a short-lived
/// presigned URL, then PUTs / GETs / DELETEs that URL directly. Keys keep the
/// layout the app has always used, `public/<kind>-<branchId>/<name>`.
///
/// **Offline contract.** Nothing here may block a sale or a save. Every call
/// has a timeout, and anything that looks like "no network" (socket error,
/// timeout, DNS, 5xx, Local mode) is an [R2NetworkException] so callers can
/// queue the work and carry on. Only a definite refusal (4xx) is an
/// [R2RejectedException]; retrying that cannot help.
enum R2Op { put, get, delete }

/// The network is unavailable, slow or the server is unwell. Retry later.
class R2NetworkException implements Exception {
  R2NetworkException(this.message);
  final String message;
  @override
  String toString() => 'R2NetworkException: $message';
}

/// The connector or storage refused the request (4xx). Retrying will not help.
class R2RejectedException implements Exception {
  R2RejectedException(this.statusCode, this.message);
  final int statusCode;
  final String message;
  @override
  String toString() => 'R2RejectedException($statusCode): $message';
}

class R2Presigned {
  const R2Presigned({
    required this.url,
    required this.method,
    required this.headers,
    required this.expiresInSecs,
    required this.key,
  });

  final Uri url;
  final String method;
  final Map<String, String> headers;
  final int expiresInSecs;
  final String key;
}

class R2StorageService {
  R2StorageService({
    Future<String> Function()? baseUrl,
    http.Client? connectorClient,
    http.Client? transferClient,
    this.presignTimeout = const Duration(seconds: 8),
    this.stallTimeout = const Duration(seconds: 30),
    bool Function()? isDisabled,
  }) : _baseUrl = baseUrl ?? resolveDataConnectorBaseUrl,
       _connectorClient = connectorClient,
       _transferClient = transferClient ?? http.Client(),
       _isDisabled = isDisabled ?? (() => LocalMode.isOn);

  final Future<String> Function() _baseUrl;
  final http.Client? _connectorClient;
  final http.Client _transferClient;
  final bool Function() _isDisabled;
  final Duration presignTimeout;
  final Duration stallTimeout;

  /// The type the connector will accept for [kind] and [name]. The connector
  /// signs the type into the upload URL, so it must be one of its allowed ones
  /// (images for `branch`, PDF for `invoices`).
  static String contentTypeFor(String kind, String name) {
    if (kind == 'invoices') return 'application/pdf';
    final dot = name.lastIndexOf('.');
    final ext = dot < 0 ? '' : name.substring(dot + 1).toLowerCase();
    return switch (ext) {
      'png' => 'image/png',
      'webp' => 'image/webp',
      'gif' => 'image/gif',
      'heic' => 'image/heic',
      'heif' => 'image/heif',
      _ => 'image/jpeg',
    };
  }

  /// `public/<kind>-<branchId>/<name>`, the same key the connector builds.
  static String objectKey(String kind, String branchId, String name) =>
      'public/$kind-$branchId/$name';

  void _guard() {
    // Local mode is offline on purpose: nothing leaves the device.
    if (_isDisabled()) throw R2NetworkException('local mode: storage is off');
  }

  Future<R2Presigned> presign(
    R2Op op, {
    required String kind,
    required String branchId,
    required String name,
    String? contentType,
    int? contentLength,
  }) async {
    _guard();
    try {
      final raw = await _baseUrl().timeout(presignTimeout);
      final base = raw.endsWith('/') ? raw : '$raw/';
      final client = _connectorClient ?? DataConnectorClient(baseUrl: base);
      try {
        final res = await client
            .post(
              Uri.parse('${base}api/files/presign'),
              headers: await dataConnectorJsonHeaders(
                baseUrl: base,
              ).timeout(presignTimeout),
              body: jsonEncode({
                'op': op.name,
                'kind': kind,
                'branchId': branchId,
                'name': name,
                if (contentType != null) 'contentType': contentType,
                if (contentLength != null) 'contentLength': contentLength,
              }),
            )
            .timeout(presignTimeout);
        if (res.statusCode >= 500) {
          throw R2NetworkException('presign ${res.statusCode}');
        }
        if (res.statusCode >= 400) {
          throw R2RejectedException(res.statusCode, _errorText(res.body));
        }
        final map = jsonDecode(res.body) as Map<String, dynamic>;
        return R2Presigned(
          url: Uri.parse(map['url'] as String),
          method: (map['method'] as String?) ?? _methodFor(op),
          headers: {
            for (final e in ((map['headers'] as Map?) ?? const {}).entries)
              e.key.toString(): e.value.toString(),
          },
          expiresInSecs: (map['expiresInSecs'] as num?)?.toInt() ?? 0,
          key: (map['key'] as String?) ?? objectKey(kind, branchId, name),
        );
      } finally {
        if (_connectorClient == null) client.close();
      }
    } on R2NetworkException {
      rethrow;
    } on R2RejectedException {
      rethrow;
    } on TimeoutException {
      throw R2NetworkException('presign timed out');
    } on SocketException catch (e) {
      throw R2NetworkException('presign: ${e.message}');
    } on http.ClientException catch (e) {
      throw R2NetworkException('presign: ${e.message}');
    } on FormatException catch (e) {
      throw R2NetworkException('presign: bad reply (${e.message})');
    }
  }

  /// Uploads [file]. Re-presigns once if storage answers 403 (expired URL).
  Future<void> uploadFile({
    required String kind,
    required String branchId,
    required String name,
    required File file,
    String? contentType,
    void Function(double fraction)? onProgress,
  }) async {
    final length = await file.length();
    await _put(
      kind: kind,
      branchId: branchId,
      name: name,
      contentType: contentType,
      length: length,
      stream: () => file.openRead(),
      onProgress: onProgress,
    );
  }

  Future<void> uploadBytes({
    required String kind,
    required String branchId,
    required String name,
    required Uint8List bytes,
    String? contentType,
    void Function(double fraction)? onProgress,
  }) => _put(
    kind: kind,
    branchId: branchId,
    name: name,
    contentType: contentType,
    length: bytes.length,
    stream: () => _chunks(bytes),
    onProgress: onProgress,
  );

  Future<void> _put({
    required String kind,
    required String branchId,
    required String name,
    required String? contentType,
    required int length,
    required Stream<List<int>> Function() stream,
    required void Function(double fraction)? onProgress,
  }) async {
    for (var attempt = 0; attempt < 2; attempt++) {
      final p = await presign(
        R2Op.put,
        kind: kind,
        branchId: branchId,
        name: name,
        contentType: contentType ?? contentTypeFor(kind, name),
        contentLength: length,
      );
      var sent = 0;
      final res = await _sendPut(
        p.url,
        p.headers,
        length,
        stream().map((chunk) {
          sent += chunk.length;
          if (length > 0) onProgress?.call((sent / length).clamp(0.0, 1.0));
          return chunk;
        }),
      );
      await _drain(res);
      if (res.statusCode >= 200 && res.statusCode < 300) {
        onProgress?.call(1.0);
        return;
      }
      // 403 on a presigned URL is the expiry signal: sign again, once.
      if (res.statusCode == 403 && attempt == 0) continue;
      _throwFor(res.statusCode, 'upload');
    }
  }

  /// Downloads to [dest] (written to a temp file, then renamed, so a
  /// half-finished download is never mistaken for a cached file).
  Future<void> downloadToFile({
    required String kind,
    required String branchId,
    required String name,
    required File dest,
    void Function(double fraction)? onProgress,
  }) async {
    final p = await presign(
      R2Op.get,
      kind: kind,
      branchId: branchId,
      name: name,
    );
    final res = await _send(
      http.Request('GET', p.url)..headers.addAll(p.headers),
    );
    if (res.statusCode != 200) {
      await _drain(res);
      _throwFor(res.statusCode, 'download');
    }
    final total = res.contentLength ?? 0;
    final tmp = File('${dest.path}.part');
    await tmp.parent.create(recursive: true);
    final sink = tmp.openWrite();
    var received = 0;
    try {
      await for (final chunk in res.stream.timeout(stallTimeout)) {
        sink.add(chunk);
        received += chunk.length;
        if (total > 0) onProgress?.call((received / total).clamp(0.0, 0.99));
      }
      await sink.close();
    } on TimeoutException {
      await sink.close();
      if (await tmp.exists()) await tmp.delete();
      throw R2NetworkException('download stalled');
    } on SocketException catch (e) {
      await sink.close();
      if (await tmp.exists()) await tmp.delete();
      throw R2NetworkException('download: ${e.message}');
    } on http.ClientException catch (e) {
      await sink.close();
      if (await tmp.exists()) await tmp.delete();
      throw R2NetworkException('download: ${e.message}');
    }
    await tmp.rename(dest.path);
    onProgress?.call(1.0);
  }

  /// Same as [downloadToFile], but the transfer and the disk write run in a
  /// background isolate so a batch of downloads never costs the UI a frame.
  ///
  /// Only the presign (one small request that needs the auth token) happens on
  /// the calling isolate. Offline behaviour is identical: [R2NetworkException]
  /// or [R2RejectedException], and nothing half-written is left at [dest].
  Future<void> downloadToFileInBackground({
    required String kind,
    required String branchId,
    required String name,
    required File dest,
  }) async {
    final p = await presign(
      R2Op.get,
      kind: kind,
      branchId: branchId,
      name: name,
    );
    final url = p.url.toString();
    final headers = Map<String, String>.of(p.headers);
    final destPath = dest.path;
    final stall = stallTimeout;
    await Isolate.run(() => r2FetchToFile(url, headers, destPath, stall));
  }

  /// A URL an `Image.network` can load. Needs the network; call only online.
  Future<Uri> getUrl({
    required String kind,
    required String branchId,
    required String name,
  }) async =>
      (await presign(R2Op.get, kind: kind, branchId: branchId, name: name)).url;

  /// Deletes the object. A 404 counts as deleted.
  Future<void> delete({
    required String kind,
    required String branchId,
    required String name,
  }) async {
    final p = await presign(
      R2Op.delete,
      kind: kind,
      branchId: branchId,
      name: name,
    );
    final res = await _send(
      http.Request('DELETE', p.url)..headers.addAll(p.headers),
    );
    await _drain(res);
    if (res.statusCode == 404 ||
        (res.statusCode >= 200 && res.statusCode < 300)) {
      return;
    }
    _throwFor(res.statusCode, 'delete');
  }

  /// Splits [bytes] into [_chunkSize] pieces so a stall is noticed per chunk
  /// (one chunk for the whole body would only ever show "all or nothing").
  static Stream<List<int>> _chunks(Uint8List bytes) async* {
    for (var i = 0; i < bytes.length; i += _chunkSize) {
      final end = i + _chunkSize < bytes.length ? i + _chunkSize : bytes.length;
      yield Uint8List.sublistView(bytes, i, end);
    }
  }

  static const _chunkSize = 64 * 1024;

  /// PUTs [body] and returns the response, giving up only when the transfer
  /// makes no progress for [stallTimeout].
  ///
  /// A deadline on the whole request would turn every slow-but-working upload
  /// (a 3 MB photo at 80 KB/s takes ~40 s) into "offline" and retry it
  /// forever. Instead a timer is re-armed each time the client takes a chunk;
  /// after the last chunk it also covers the wait for response headers. When
  /// it fires the request is aborted and the failure is an
  /// [R2NetworkException].
  Future<http.StreamedResponse> _sendPut(
    Uri url,
    Map<String, String> headers,
    int length,
    Stream<List<int>> body,
  ) async {
    final stalled = Completer<void>();
    Timer? timer;
    void arm() {
      timer?.cancel();
      timer = Timer(stallTimeout, () {
        if (!stalled.isCompleted) stalled.complete();
      });
    }

    final req =
        http.AbortableStreamedRequest('PUT', url, abortTrigger: stalled.future)
          ..contentLength = length
          ..headers.addAll(headers);
    arm();
    final sending = _transferClient.send(req);
    unawaited(
      req.sink
          .addStream(
            body.map((chunk) {
              arm();
              return chunk;
            }),
          )
          // A failing source reaches the request as a stream error (the
          // client then fails the send); the sink still has to be closed.
          .then((_) => req.sink.close()),
    );
    try {
      return await Future.any([
        sending,
        stalled.future.then<http.StreamedResponse>(
          (_) => throw R2NetworkException('storage stalled'),
        ),
      ]);
    } on SocketException catch (e) {
      throw R2NetworkException(e.message);
    } on http.ClientException catch (e) {
      throw R2NetworkException(e.message);
    } finally {
      timer?.cancel();
      // If the stall won, the aborted send completes with an error later.
      sending.ignore();
    }
  }

  /// Reads and discards a response body, giving up when it stalls: a server
  /// that sends headers and then goes quiet must not hold a sync forever.
  Future<void> _drain(http.StreamedResponse res) async {
    try {
      await res.stream.drain<void>().timeout(stallTimeout);
    } on TimeoutException {
      throw R2NetworkException('storage timed out');
    }
  }

  Future<http.StreamedResponse> _send(http.BaseRequest req) async {
    try {
      return await _transferClient.send(req).timeout(stallTimeout);
    } on TimeoutException {
      throw R2NetworkException('storage timed out');
    } on SocketException catch (e) {
      throw R2NetworkException(e.message);
    } on http.ClientException catch (e) {
      throw R2NetworkException(e.message);
    }
  }

  static Never _throwFor(int status, String what) {
    if (status >= 500 || status == 408 || status == 429) {
      throw R2NetworkException('$what: storage answered $status');
    }
    throw R2RejectedException(status, '$what refused');
  }

  static String _methodFor(R2Op op) => switch (op) {
    R2Op.put => 'PUT',
    R2Op.get => 'GET',
    R2Op.delete => 'DELETE',
  };

  static String _errorText(String body) {
    try {
      final m = jsonDecode(body);
      if (m is Map && m['error'] != null) return m['error'].toString();
    } catch (_) {}
    return body.length > 200 ? body.substring(0, 200) : body;
  }

  /// Whether [e] means "try again later" (network, timeout, 5xx, Local mode).
  static bool isRetryable(Object e) =>
      e is R2NetworkException ||
      e is SocketException ||
      e is TimeoutException ||
      e is http.ClientException;
}

/// Top-level so it can run in a background isolate (`Isolate.run`): fetches
/// [url] into [destPath] via a `.part` file and an atomic rename.
Future<void> r2FetchToFile(
  String url,
  Map<String, String> headers,
  String destPath,
  Duration stall,
) async {
  final client = http.Client();
  final tmp = File('$destPath.part');
  try {
    final req = http.Request('GET', Uri.parse(url))..headers.addAll(headers);
    final res = await client.send(req).timeout(stall);
    if (res.statusCode != 200) {
      await res.stream.drain<void>().timeout(stall);
      if (res.statusCode >= 500 ||
          res.statusCode == 408 ||
          res.statusCode == 429) {
        throw R2NetworkException(
          'download: storage answered ${res.statusCode}',
        );
      }
      throw R2RejectedException(res.statusCode, 'download refused');
    }
    await tmp.parent.create(recursive: true);
    final sink = tmp.openWrite();
    try {
      await for (final chunk in res.stream.timeout(stall)) {
        sink.add(chunk);
      }
    } finally {
      await sink.close();
    }
    await tmp.rename(destPath);
  } catch (e) {
    if (await tmp.exists()) await tmp.delete();
    if (e is TimeoutException) throw R2NetworkException('download stalled');
    // `http.Client` reports socket and protocol failures as ClientException.
    if (e is SocketException || e is http.ClientException) {
      throw R2NetworkException('download: $e');
    }
    rethrow;
  } finally {
    client.close();
  }
}
