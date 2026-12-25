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
    DioExceptionType.connectionError,
    DioExceptionType.badCertificate,
  ]) {
    test('${type.name}: it never got there', () async {
      expect(await failing(type), isA<RequestNotSentException>());
    });
  }

  for (final type in [
    DioExceptionType.sendTimeout,
    DioExceptionType.receiveTimeout,
    DioExceptionType.unknown,
  ]) {
    test('${type.name}: it may have', () async {
      expect(await failing(type), isA<RequestOutcomeUnknownException>());
    });
  }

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
