import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flipper_models/NetworkHelper.dart';
import 'package:flipper_models/helpers/request_outcome.dart';
import 'package:flutter_test/flutter_test.dart';

// flutter test test/request_outcome_test.dart
//
// Whether a failed request may have reached the tax server decides whether a
// receipt can be sent again without RRA signing it twice.

class _Adapter implements HttpClientAdapter {
  _Adapter(this.answer);
  final Future<ResponseBody> Function(RequestOptions options) answer;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) => answer(options);

  @override
  void close({bool force = false}) {}
}

class _Client with NetworkHelper {
  _Client(Future<ResponseBody> Function(RequestOptions) answer)
    : dioInstance = Dio()..httpClientAdapter = _Adapter(answer);
  @override
  final Dio dioInstance;
  @override
  dynamic get talkerInstance => null;
}

class _RealClient with NetworkHelper {
  @override
  final Dio dioInstance = Dio();
  @override
  dynamic get talkerInstance => null;
}

void main() {
  Future<Object> failing(DioExceptionType type, {Object? error}) async {
    final client = _Client(
      (o) async =>
          throw DioException(requestOptions: o, type: type, error: error),
    );
    try {
      await client.sendPostRequest('http://vsdc/x', {});
    } catch (e) {
      return e;
    }
    fail('should have thrown');
  }

  Future<Object> answering(int status) async {
    final client = _Client((_) async => ResponseBody.fromString('no', status));
    try {
      await client.sendPostRequest('http://vsdc/x', {});
    } catch (e) {
      return e;
    }
    fail('should have thrown');
  }

  for (final type in [
    DioExceptionType.connectionTimeout,
    DioExceptionType.badCertificate,
  ]) {
    test('${type.name}: it never got there', () async {
      expect(await failing(type), isA<RequestNotSentException>());
    });
  }

  for (final type in [
    DioExceptionType.sendTimeout,
    DioExceptionType.receiveTimeout,
    DioExceptionType.connectionError,
    DioExceptionType.unknown,
  ]) {
    test('${type.name}: it may have', () async {
      expect(await failing(type), isA<RequestOutcomeUnknownException>());
    });
  }

  const sent = 'Connection reset by peer';
  for (final (message, code, neverGotThere) in [
    ('Connection refused', 61, true),
    ('Connection refused', 111, true),
    ('Connection refused', 10061, true),
    ('Network is unreachable', 101, true),
    ('No route to host', 65, true),
    ("Failed host lookup: 'vsdc'", 8, true),
    (sent, 54, false),
    (sent, 104, false),
    (sent, 10054, false),
    ('Broken pipe', 32, false),
    ('Software caused connection abort', 103, false),
  ]) {
    test(
      '$message ($code): ${neverGotThere ? 'not sent' : 'may be'}',
      () async {
        final error = SocketException(message, osError: OSError(message, code));
        expect(
          await failing(DioExceptionType.connectionError, error: error),
          neverGotThere
              ? isA<RequestNotSentException>()
              : isA<RequestOutcomeUnknownException>(),
        );
      },
    );
  }

  test('nothing listens there: it never got there', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = server.port;
    await server.close();
    await expectLater(
      _RealClient().sendPostRequest('http://127.0.0.1:$port/x', {'a': 1}),
      throwsA(isA<RequestNotSentException>()),
    );
  });

  test('reset by peer after the body was read: it may have', () async {
    final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(server.close);
    var gotBody = false;
    server.listen((socket) {
      // Closing with SO_LINGER 0 resets the connection.
      final linux = Platform.isLinux;
      socket.setRawOption(
        RawSocketOption(
          linux ? 1 : 0xffff,
          linux ? 13 : 0x80,
          // Windows takes two 16-bit numbers, the others two 32-bit ones.
          Platform.isWindows
              ? Uint8List.fromList([1, 0, 0, 0])
              : Uint8List.view(Int32List.fromList([1, 0]).buffer),
        ),
      );
      final received = StringBuffer();
      socket.listen((bytes) {
        received.write(String.fromCharCodes(bytes));
        if ('$received'.contains('{"a":1}')) {
          gotBody = true;
          socket.destroy();
        }
      }, onError: (_) {});
    });
    await expectLater(
      _RealClient().sendPostRequest('http://127.0.0.1:${server.port}/x', {
        'a': 1,
      }),
      throwsA(
        isA<RequestOutcomeUnknownException>().having(
          (e) => '$e',
          'cause',
          contains('reset by peer'),
        ),
      ),
    );
    expect(gotBody, isTrue);
  });

  test('the server hung up after it got the request: it may have', () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    server.listen((request) async {
      await request.drain<void>();
      (await request.response.detachSocket(writeHeaders: false)).destroy();
    });
    final client = _RealClient();
    await expectLater(
      client.sendPostRequest('http://127.0.0.1:${server.port}/x', {'a': 1}),
      throwsA(isA<RequestOutcomeUnknownException>()),
    );
    // How newer versions of dio report the same thing.
    expect(
      await failing(
        DioExceptionType.connectionError,
        error: const HttpException('Connection closed before full header'),
      ),
      isA<RequestOutcomeUnknownException>(),
    );
  });

  test(
    'a gateway error may hide a finished request; a refusal does not',
    () async {
      expect(await answering(504), isA<RequestOutcomeUnknownException>());
      final refused = await answering(400);
      expect(refused, isA<RequestRefusedException>());
      expect('$refused', 'Exception: Error sending POST request: no');
    },
  );

  test('the text people see is what it always was', () {
    expect('${RequestNotSentException('x')}', 'Exception: x');
    expect('${RequestOutcomeUnknownException('x')}', 'Exception: x');
  });
}
