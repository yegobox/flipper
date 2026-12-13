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
    http.Client? transferClient,
  }) => R2StorageService(
    baseUrl: () async => 'https://connector.test/',
    connectorClient: connector,
    transferClient: transferClient ?? transfer,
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

/// Reports a size, then fails when read.
class _UnreadableFile implements File {
  @override
  Future<int> length() async => 4;
  @override
  Stream<List<int>> openRead([int? start, int? end]) =>
      Stream<List<int>>.error(const FileSystemException('gone'));
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _FnTransfer extends http.BaseClient {
  _FnTransfer(this.f);
  final Future<http.StreamedResponse> Function(http.BaseRequest) f;
  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) => f(request);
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

  group('upload stall detection', () {
    Future<void> put(R2StorageService svc, Uint8List bytes) => svc.uploadBytes(
      kind: 'branch',
      branchId: 'b1',
      name: 'a.jpg',
      bytes: bytes,
    );

    test('bytes go out in 64 KB chunks', () async {
      final sizes = <int>[];
      final h = _Harness();
      await put(
        h.service(
          transferClient: _FnTransfer((req) async {
            await for (final c in (req as http.StreamedRequest).finalize()) {
              sizes.add(c.length);
            }
            return _resp(200);
          }),
        ),
        Uint8List(64 * 1024 * 2 + 10),
      );
      expect(sizes, [64 * 1024, 64 * 1024, 10]);
    });

    test('a slow upload that keeps moving is not a stall', () async {
      final h = _Harness();
      // 5 chunks x 80 ms = 400 ms, twice the 200 ms stall window.
      await put(
        h.service(
          transferClient: _FnTransfer((req) async {
            await for (final _ in (req as http.StreamedRequest).finalize()) {
              await Future<void>.delayed(const Duration(milliseconds: 80));
            }
            return _resp(200);
          }),
        ),
        Uint8List(64 * 1024 * 5),
      );
    });

    test('no progress mid-body aborts the request as offline', () async {
      final h = _Harness();
      Future<void>? abort;
      await expectLater(
        put(
          h.service(
            transferClient: _FnTransfer((req) async {
              abort = (req as http.Abortable).abortTrigger;
              final it = StreamIterator(req.finalize());
              await it.moveNext(); // takes one chunk, then goes silent
              return Completer<http.StreamedResponse>().future;
            }),
          ),
          Uint8List(64 * 1024 * 3),
        ),
        throwsA(isA<R2NetworkException>()),
      );
      expect(abort, isNotNull);
      await abort!.timeout(const Duration(seconds: 1));
    });

    test('a response body that never ends is offline, not a hang', () async {
      final h = _Harness();
      await expectLater(
        put(
          h.service(
            transferClient: _FnTransfer((req) async {
              await (req as http.StreamedRequest).finalize().drain<void>();
              return http.StreamedResponse(
                StreamController<List<int>>().stream,
                200,
              );
            }),
          ),
          Uint8List(3),
        ),
        throwsA(isA<R2NetworkException>()),
      );
    });

    test('socket and client errors on the PUT are offline', () async {
      for (final err in <Object>[
        const SocketException('Failed host lookup'),
        http.ClientException('connection closed'),
      ]) {
        await expectLater(
          put(
            _Harness().service(
              transferClient: _FnTransfer((req) async => throw err),
            ),
            Uint8List(3),
          ),
          throwsA(isA<R2NetworkException>()),
        );
      }
    });
  });

  group('error mapping', () {
    Future<void> download(R2StorageService s) => s.downloadToFile(
      kind: 'branch',
      branchId: 'b1',
      name: 'a.jpg',
      dest: File('${dir.path}/a.jpg'),
    );

    test('a connector that errors or sends junk reads as offline', () async {
      for (final h in [
        _Harness(presign: (_) async => throw http.ClientException('closed')),
        _Harness(presign: (_) async => http.Response('not json', 200)),
      ]) {
        await expectLater(
          h.service().getUrl(kind: 'branch', branchId: 'b1', name: 'a.jpg'),
          throwsA(isA<R2NetworkException>()),
        );
      }
    });

    test(
      'a bare presign reply gets the method and key from the request',
      () async {
        final h = _Harness(
          presign: (_) async =>
              http.Response(jsonEncode({'url': 'https://x.test/o'}), 200),
        );
        for (final op in R2Op.values) {
          final p = await h.service().presign(
            op,
            kind: 'branch',
            branchId: 'b1',
            name: 'a.jpg',
          );
          expect(
            p.method,
            {'put': 'PUT', 'get': 'GET', 'delete': 'DELETE'}[op.name],
          );
          expect(p.key, 'public/branch-b1/a.jpg');
          expect(p.headers, isEmpty);
          expect(p.expiresInSecs, 0);
        }
      },
    );

    test(
      'a refusal shows the connector error, or a trimmed raw body',
      () async {
        Future<R2RejectedException> refused(String body) async {
          final h = _Harness(presign: (_) async => http.Response(body, 400));
          try {
            await h.service().getUrl(kind: 'branch', branchId: 'b1', name: 'a');
          } on R2RejectedException catch (e) {
            return e;
          }
          fail('expected a rejection');
        }

        expect((await refused('{"error":"bad name"}')).message, 'bad name');
        expect((await refused('x' * 300)).message, 'x' * 200);
        expect((await refused('short')).message, 'short');
      },
    );

    test('download send errors and stalls are offline', () async {
      for (final fail in <Future<http.StreamedResponse> Function()>[
        () async => throw const SocketException('down'),
        () async => throw http.ClientException('closed'),
        () => Completer<http.StreamedResponse>().future,
      ]) {
        await expectLater(
          download(
            _Harness().service(transferClient: _FnTransfer((_) => fail())),
          ),
          throwsA(isA<R2NetworkException>()),
        );
      }
    });

    test('a download that dies or stalls mid-body leaves no file', () async {
      for (final body in <Stream<List<int>>>[
        Stream<List<int>>.multi((c) {
          c.add([1, 2]);
          c.addError(const SocketException('reset'));
        }),
        Stream<List<int>>.multi((c) {
          c.add([1, 2]);
          c.addError(http.ClientException('closed'));
        }),
        StreamController<List<int>>().stream,
      ]) {
        await expectLater(
          download(
            _Harness().service(
              transferClient: _FnTransfer(
                (_) async => http.StreamedResponse(body, 200, contentLength: 4),
              ),
            ),
          ),
          throwsA(isA<R2NetworkException>()),
        );
        expect(File('${dir.path}/a.jpg').existsSync(), isFalse);
        expect(File('${dir.path}/a.jpg.part').existsSync(), isFalse);
      }
    });

    test('a download answered 5xx is offline; 4xx is a rejection', () async {
      await expectLater(
        download(_Harness(storage: (_) async => _resp(503)).service()),
        throwsA(isA<R2NetworkException>()),
      );
      await expectLater(
        download(_Harness(storage: (_) async => _resp(403)).service()),
        throwsA(isA<R2RejectedException>()),
      );
    });

    test(
      'a file that cannot be read fails the upload, never hangs it',
      () async {
        // The size is known up front, then the read fails. That is a local
        // problem, not "offline": it surfaces as is and the request ends.
        await expectLater(
          _Harness().service().uploadFile(
            kind: 'branch',
            branchId: 'b1',
            name: 'a.jpg',
            file: _UnreadableFile(),
          ),
          throwsA(isA<FileSystemException>()),
        );
      },
    );
  });

  group('r2FetchToFile (the background isolate body)', () {
    late HttpServer server;
    late String base;
    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      base = 'http://${server.address.host}:${server.port}';
    });
    tearDown(() => server.close(force: true));

    Future<void> serve(void Function(HttpRequest) on) async {
      server.listen(on);
    }

    Future<void> fetch(String path, {int stallMs = 300}) => r2FetchToFile(
      '$base/$path',
      const {'X-Test': '1'},
      '${dir.path}/out.bin',
      Duration(milliseconds: stallMs),
    );

    test('writes the file and sends the presigned headers', () async {
      String? header;
      await serve((r) {
        header = r.headers.value('X-Test');
        r.response
          ..add([1, 2, 3])
          ..close();
      });
      await fetch('ok');
      expect(File('${dir.path}/out.bin').readAsBytesSync(), [1, 2, 3]);
      expect(File('${dir.path}/out.bin.part').existsSync(), isFalse);
      expect(header, '1');
    });

    test('5xx, 408 and 429 are offline; other 4xx is a rejection', () async {
      await serve((r) {
        r.response
          ..statusCode = int.parse(r.uri.pathSegments.first)
          ..close();
      });
      for (final code in [500, 503, 408, 429]) {
        await expectLater(fetch('$code'), throwsA(isA<R2NetworkException>()));
      }
      await expectLater(fetch('404'), throwsA(isA<R2RejectedException>()));
    });

    test('a server that never answers or stalls mid-body is offline', () async {
      await serve((r) {
        if (r.uri.path == '/silent') return; // no response at all
        r.response.add([1]); // starts the body, then goes quiet
        r.response.flush();
      });
      await expectLater(fetch('silent'), throwsA(isA<R2NetworkException>()));
      await expectLater(fetch('half'), throwsA(isA<R2NetworkException>()));
      expect(File('${dir.path}/out.bin.part').existsSync(), isFalse);
    });

    test('a connection that drops is offline', () async {
      await serve((r) => r.response.detachSocket().then((s) => s.destroy()));
      await expectLater(fetch('x'), throwsA(isA<R2NetworkException>()));
    });

    test('an unrelated failure cleans up and is rethrown as is', () async {
      await serve((r) {
        r.response
          ..add([1])
          ..close();
      });
      // The destination is a directory, so the final rename fails.
      Directory('${dir.path}/out.bin').createSync();
      await expectLater(fetch('ok'), throwsA(isA<FileSystemException>()));
      expect(File('${dir.path}/out.bin.part').existsSync(), isFalse);
    });
  });

  test('exceptions read well in logs', () {
    expect(R2NetworkException('x').toString(), 'R2NetworkException: x');
    expect(
      R2RejectedException(400, 'y').toString(),
      'R2RejectedException(400): y',
    );
  });

  test('the defaults need no setup: real client, Local mode off', () async {
    final h = _Harness();
    final svc = R2StorageService(
      baseUrl: () async => 'https://connector.test/',
      connectorClient: h.connector,
    );
    final u = await svc.getUrl(kind: 'branch', branchId: 'b1', name: 'a.jpg');
    expect(u.host, 'acct.r2.test');
  });
}
