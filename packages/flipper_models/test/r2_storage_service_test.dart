import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flipper_models/services/r2_storage_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// Presign replies from a fake connector; storage replies from a fake R2.
class _Harness {
  _Harness({this.storage, this.presign});
  final List<http.BaseRequest> presignCalls = [];
  final List<Map<String, dynamic>> presignBodies = [];
  final List<http.BaseRequest> storageCalls = [];
  Future<http.Response> Function(http.Request)? presign;
  Future<http.StreamedResponse> Function(http.BaseRequest)? storage;
  int presignCount = 0;

  late final connector = MockClient((req) async {
    presignCalls.add(req);
    presignBodies.add(jsonDecode(req.body) as Map<String, dynamic>);
    presignCount++;
    if (presign != null) return presign!(req);
    return http.Response(
      jsonEncode({
        'url':
            'https://acct.r2.test/flipper/public/branch-b1/a.jpg?sig=$presignCount',
        'method': 'PUT',
        'headers': {'Content-Type': 'image/jpeg'},
        'expiresInSecs': 900,
        'key': 'public/branch-b1/a.jpg',
      }),
      200,
    );
  });

  late final transfer = _FakeTransfer(this);

  R2StorageService service({
    bool disabled = false,
    Duration stall = const Duration(milliseconds: 200),
  }) => R2StorageService(
    baseUrl: () async => 'https://connector.test/',
    connectorClient: connector,
    transferClient: transfer,
    presignTimeout: const Duration(milliseconds: 200),
    stallTimeout: stall,
    isDisabled: () => disabled,
  );
}

class _FakeTransfer extends http.BaseClient {
  _FakeTransfer(this.h);
  final _Harness h;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    h.storageCalls.add(request);
    if (request is http.StreamedRequest) {
      await request.finalize().drain<void>();
    }
    if (h.storage != null) return h.storage!(request);
    return http.StreamedResponse(Stream.value(const []), 200);
  }
}

http.StreamedResponse _resp(int code, [List<int> body = const []]) =>
    http.StreamedResponse(Stream.value(body), code, contentLength: body.length);

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('r2test'));
  tearDown(() => dir.deleteSync(recursive: true));

  test('objectKey keeps the layout the app has always used', () {
    expect(
      R2StorageService.objectKey('invoices', 'b1', 'R-1.pdf'),
      'public/invoices-b1/R-1.pdf',
    );
  });

  test('upload declares the type and exact size the connector signs', () async {
    final h = _Harness();
    final f = File('${dir.path}/pic.PNG')..writeAsBytesSync(List.filled(7, 1));
    await h.service().uploadFile(
      kind: 'branch',
      branchId: 'b1',
      name: 'pic.PNG',
      file: f,
    );
    expect(h.presignBodies.single['contentType'], 'image/png');
    expect(h.presignBodies.single['contentLength'], 7);
    final h2 = _Harness();
    await h2.service().uploadBytes(
      kind: 'invoices',
      branchId: 'b1',
      name: 'R.pdf',
      bytes: Uint8List(3),
    );
    expect(h2.presignBodies.single['contentType'], 'application/pdf');
    expect(h2.presignBodies.single['contentLength'], 3);
  });

  test('contentTypeFor only yields types the connector allows', () {
    expect(R2StorageService.contentTypeFor('branch', 'a.jpg'), 'image/jpeg');
    expect(R2StorageService.contentTypeFor('branch', 'a.bmp'), 'image/jpeg');
    expect(R2StorageService.contentTypeFor('branch', 'noext'), 'image/jpeg');
    expect(R2StorageService.contentTypeFor('branch', 'a.HEIC'), 'image/heic');
    expect(R2StorageService.contentTypeFor('invoices', 'x'), 'application/pdf');
  });

  test('presign sends op, kind, branch, name, contentType', () async {
    final h = _Harness();
    final p = await h.service().presign(
      R2Op.put,
      kind: 'branch',
      branchId: 'b1',
      name: 'a.jpg',
      contentType: 'image/jpeg',
    );
    expect(h.presignBodies.single, {
      'op': 'put',
      'kind': 'branch',
      'branchId': 'b1',
      'name': 'a.jpg',
      'contentType': 'image/jpeg',
    });
    expect(
      h.presignCalls.single.url.toString(),
      'https://connector.test/api/files/presign',
    );
    expect(p.headers['Content-Type'], 'image/jpeg');
    expect(p.expiresInSecs, 900);
  });

  group('offline contract', () {
    test('Local mode makes zero network calls and reads as offline', () async {
      final h = _Harness();
      final f = File('${dir.path}/a.jpg')..writeAsBytesSync([1, 2, 3]);
      await expectLater(
        h
            .service(disabled: true)
            .uploadFile(kind: 'branch', branchId: 'b1', name: 'a.jpg', file: f),
        throwsA(isA<R2NetworkException>()),
      );
      expect(h.presignCount, 0);
      expect(h.storageCalls, isEmpty);
    });

    test('a presign that hangs times out as offline, not a hang', () async {
      final h = _Harness(presign: (_) => Completer<http.Response>().future);
      await expectLater(
        h.service().presign(
          R2Op.get,
          kind: 'branch',
          branchId: 'b1',
          name: 'a',
        ),
        throwsA(isA<R2NetworkException>()),
      );
    });

    test('socket error and presign 5xx are retryable', () async {
      final h = _Harness(
        presign: (_) async => throw const SocketException('x'),
      );
      await expectLater(
        h.service().presign(
          R2Op.get,
          kind: 'branch',
          branchId: 'b1',
          name: 'a',
        ),
        throwsA(predicate<Object>((e) => R2StorageService.isRetryable(e))),
      );
      final h5 = _Harness(presign: (_) async => http.Response('boom', 503));
      await expectLater(
        h5.service().presign(
          R2Op.get,
          kind: 'branch',
          branchId: 'b1',
          name: 'a',
        ),
        throwsA(isA<R2NetworkException>()),
      );
    });

    test('a 4xx from the connector is a rejection, not retryable', () async {
      final h = _Harness(
        presign: (_) async =>
            http.Response(jsonEncode({'error': 'branch not found'}), 404),
      );
      try {
        await h.service().presign(
          R2Op.put,
          kind: 'branch',
          branchId: 'x',
          name: 'a',
        );
        fail('should throw');
      } on R2RejectedException catch (e) {
        expect(e.statusCode, 404);
        expect(e.message, 'branch not found');
        expect(R2StorageService.isRetryable(e), isFalse);
      }
    });

    test('a stalled storage PUT is treated as offline', () async {
      final h = _Harness(
        storage: (_) => Completer<http.StreamedResponse>().future,
      );
      final f = File('${dir.path}/a.jpg')..writeAsBytesSync([1, 2, 3]);
      await expectLater(
        h.service().uploadFile(
          kind: 'branch',
          branchId: 'b1',
          name: 'a.jpg',
          file: f,
        ),
        throwsA(isA<R2NetworkException>()),
      );
    });
  });

  group('upload', () {
    test(
      'PUTs the bytes to the presigned URL with its headers and reports progress',
      () async {
        final h = _Harness();
        final f = File('${dir.path}/a.jpg')
          ..writeAsBytesSync(List.filled(10, 7));
        final seen = <double>[];
        await h.service().uploadFile(
          kind: 'branch',
          branchId: 'b1',
          name: 'a.jpg',
          file: f,
          contentType: 'image/jpeg',
          onProgress: seen.add,
        );
        final req = h.storageCalls.single;
        expect(req.method, 'PUT');
        expect(req.url.host, 'acct.r2.test');
        expect(req.headers['Content-Type'], 'image/jpeg');
        expect(seen.last, 1.0);
      },
    );

    test('uploadBytes works for a receipt PDF', () async {
      final h = _Harness();
      await h.service().uploadBytes(
        kind: 'invoices',
        branchId: 'b1',
        name: 'R-1.pdf',
        bytes: Uint8List.fromList([1, 2, 3]),
        contentType: 'application/pdf',
      );
      expect(h.presignBodies.single['kind'], 'invoices');
      expect(h.storageCalls.single.method, 'PUT');
    });

    test(
      'an expired URL (403) is re-presigned once and then succeeds',
      () async {
        var n = 0;
        final h = _Harness(storage: (_) async => _resp(n++ == 0 ? 403 : 200));
        final f = File('${dir.path}/a.jpg')..writeAsBytesSync([1]);
        await h.service().uploadFile(
          kind: 'branch',
          branchId: 'b1',
          name: 'a.jpg',
          file: f,
        );
        expect(h.presignCount, 2);
        expect(h.storageCalls.length, 2);
      },
    );

    test(
      '403 twice is a rejection; 5xx is retryable; 400 is a rejection',
      () async {
        final f = File('${dir.path}/a.jpg')..writeAsBytesSync([1]);
        final h403 = _Harness(storage: (_) async => _resp(403));
        await expectLater(
          h403.service().uploadFile(
            kind: 'branch',
            branchId: 'b1',
            name: 'a',
            file: f,
          ),
          throwsA(isA<R2RejectedException>()),
        );
        expect(h403.presignCount, 2);
        final h500 = _Harness(storage: (_) async => _resp(500));
        await expectLater(
          h500.service().uploadFile(
            kind: 'branch',
            branchId: 'b1',
            name: 'a',
            file: f,
          ),
          throwsA(isA<R2NetworkException>()),
        );
        final h400 = _Harness(storage: (_) async => _resp(400));
        await expectLater(
          h400.service().uploadFile(
            kind: 'branch',
            branchId: 'b1',
            name: 'a',
            file: f,
          ),
          throwsA(isA<R2RejectedException>()),
        );
      },
    );
  });

  group('download', () {
    test(
      'writes the file, reports 0→1 progress, leaves no .part behind',
      () async {
        final h = _Harness(storage: (_) async => _resp(200, List.filled(8, 9)));
        final dest = File('${dir.path}/sub/a.jpg');
        final seen = <double>[];
        await h.service().downloadToFile(
          kind: 'branch',
          branchId: 'b1',
          name: 'a.jpg',
          dest: dest,
          onProgress: seen.add,
        );
        expect(dest.readAsBytesSync(), List.filled(8, 9));
        expect(File('${dest.path}.part').existsSync(), isFalse);
        expect(seen.last, 1.0);
        expect(h.storageCalls.single.method, 'GET');
      },
    );

    test('a miss while offline leaves nothing on disk', () async {
      final h = _Harness(
        presign: (_) async => throw const SocketException('x'),
      );
      final dest = File('${dir.path}/a.jpg');
      await expectLater(
        h.service().downloadToFile(
          kind: 'branch',
          branchId: 'b1',
          name: 'a.jpg',
          dest: dest,
        ),
        throwsA(isA<R2NetworkException>()),
      );
      expect(dest.existsSync(), isFalse);
    });

    test('a 404 is a rejection', () async {
      final h = _Harness(storage: (_) async => _resp(404));
      await expectLater(
        h.service().downloadToFile(
          kind: 'branch',
          branchId: 'b1',
          name: 'a.jpg',
          dest: File('${dir.path}/a.jpg'),
        ),
        throwsA(isA<R2RejectedException>()),
      );
    });
  });

  group('delete and getUrl', () {
    test('delete treats 204 and 404 as done, 5xx as retryable', () async {
      for (final code in [204, 200, 404]) {
        final h = _Harness(storage: (_) async => _resp(code));
        await h.service().delete(kind: 'branch', branchId: 'b1', name: 'a.jpg');
        expect(h.storageCalls.single.method, 'DELETE');
      }
      final h = _Harness(storage: (_) async => _resp(503));
      await expectLater(
        h.service().delete(kind: 'branch', branchId: 'b1', name: 'a.jpg'),
        throwsA(isA<R2NetworkException>()),
      );
    });

    test('getUrl returns the presigned GET URL', () async {
      final h = _Harness();
      final u = await h.service().getUrl(
        kind: 'branch',
        branchId: 'b1',
        name: 'a.jpg',
      );
      expect(u.host, 'acct.r2.test');
      expect(h.presignBodies.single['op'], 'get');
    });
  });

  group('background download (off the calling isolate)', () {
    test('fetches into the file via an isolate and leaves no .part', () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      server.listen((r) {
        r.response
          ..statusCode = r.uri.path.endsWith('missing') ? 404 : 200
          ..add(List.filled(5, 3));
        r.response.close();
      });
      final base = 'http://127.0.0.1:${server.port}';
      final h = _Harness(
        presign: (_) async => http.Response(
          jsonEncode({
            'url': '$base/obj',
            'method': 'GET',
            'headers': {},
            'expiresInSecs': 1800,
            'key': 'k',
          }),
          200,
        ),
      );
      final dest = File('${dir.path}/bg/a.jpg');
      await h
          .service(stall: const Duration(seconds: 10))
          .downloadToFileInBackground(
            kind: 'branch',
            branchId: 'b1',
            name: 'a.jpg',
            dest: dest,
          );
      expect(dest.readAsBytesSync(), List.filled(5, 3));
      expect(File('${dest.path}.part').existsSync(), isFalse);
      expect(
        h.storageCalls,
        isEmpty,
        reason: 'the bytes bypass the main-isolate client',
      );
    });

    test(
      '404 is a rejection and offline presign is retryable; nothing written',
      () async {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        addTearDown(() => server.close(force: true));
        server.listen((r) {
          r.response.statusCode = 404;
          r.response.close();
        });
        final h = _Harness(
          presign: (_) async => http.Response(
            jsonEncode({
              'url': 'http://127.0.0.1:${server.port}/x',
              'method': 'GET',
              'headers': {},
              'expiresInSecs': 1,
              'key': 'k',
            }),
            200,
          ),
        );
        final dest = File('${dir.path}/c.jpg');
        await expectLater(
          h
              .service(stall: const Duration(seconds: 10))
              .downloadToFileInBackground(
                kind: 'branch',
                branchId: 'b1',
                name: 'c',
                dest: dest,
              ),
          throwsA(isA<R2RejectedException>()),
        );
        expect(dest.existsSync(), isFalse);
        final off = _Harness(
          presign: (_) async => throw const SocketException('x'),
        );
        await expectLater(
          off.service().downloadToFileInBackground(
            kind: 'branch',
            branchId: 'b1',
            name: 'c',
            dest: dest,
          ),
          throwsA(isA<R2NetworkException>()),
        );
      },
    );
  });
}
