import 'dart:convert';
import 'dart:io' show SocketException;

import 'package:dio/dio.dart';
import 'package:flipper_models/helpers/request_outcome.dart';

/// Whether [error] says that no connection was ever made. Any other connection
/// error (reset by peer, broken pipe, the server hanging up) can come after the
/// server got the request, so it must not count as "not sent".
bool _neverConnected(Object? error) {
  if (error is! SocketException) return false;
  // Dart's own wording; the code under it differs on every system.
  if (error.message.startsWith('Failed host lookup')) return true;
  return const {
    61, 111, 10061, // connection refused: macOS, Linux/Android, Windows
    51, 101, 10051, // network unreachable
    65, 113, 10065, // no route to host: that computer is off
  }.contains(error.osError?.errorCode);
}

mixin NetworkHelper {
  Dio? get dioInstance;
  dynamic get talkerInstance;

  /// [sendTimeout] / [receiveTimeout] default to the historical 120s. Interactive
  /// calls that a cashier waits on (receipt signing) pass a much tighter bound —
  /// see `generateReceiptSignature`.
  Future<Response> sendPostRequest(
    String baseUrl,
    Map<String, dynamic>? data, {
    Duration sendTimeout = const Duration(seconds: 120),
    Duration receiveTimeout = const Duration(seconds: 120),
  }) async {
    final headers = {'Content-Type': 'application/json'};

    try {
      // Set timeout configurations
      final response = await dioInstance!.post(
        baseUrl,
        data: json.encode(data),
        options: Options(
          // connectTimeout is a connection-level setting and only exists on
          // BaseOptions (Dio instance), not per-request Options. Set it on
          // dioInstance's BaseOptions if a connect timeout is needed.
          headers: headers,
          sendTimeout: sendTimeout,
          receiveTimeout: receiveTimeout,
        ),
      );
      print('Response received: ${response.statusCode}');
      return response;
    } on DioException catch (e, s) {
      final detail = [
        if (e.message != null && e.message!.isNotEmpty) e.message,
        'type=${e.type.name}',
        if (e.error != null) 'error=$e.error',
        'url=$baseUrl',
      ].join(', ');
      print('DioException caught: $detail');

      if (e.type == DioExceptionType.connectionTimeout) {
        throw RequestNotSentException('Connection timeout occurred ($detail).');
      } else if (e.type == DioExceptionType.sendTimeout) {
        throw RequestOutcomeUnknownException(
          'Send timeout occurred ($detail).',
        );
      } else if (e.type == DioExceptionType.receiveTimeout) {
        throw RequestOutcomeUnknownException(
          'Received timeout occurred from the server ($detail).',
        );
      } else if (e.type == DioExceptionType.badResponse) {
        // This handles server response errors
        final errorMessage = e.response?.data;
        final message =
            'Error sending POST request: ${errorMessage ?? 'Bad Request'}';
        // A gateway can give up while the tax server is still working.
        if ((e.response?.statusCode ?? 0) >= 500) {
          throw RequestOutcomeUnknownException(message);
        }
        throw RequestRefusedException(message);
      } else if (e.type == DioExceptionType.badCertificate ||
          (e.type == DioExceptionType.connectionError &&
              _neverConnected(e.error))) {
        talkerInstance?.error(s);
        throw RequestNotSentException('Unexpected error occurred: $detail');
      } else {
        talkerInstance?.error(s);
        throw RequestOutcomeUnknownException(
          'Unexpected error occurred: $detail',
        );
      }
    } catch (e, s) {
      print('General exception caught: $e');
      talkerInstance?.info(e);
      talkerInstance?.error(s);
      rethrow;
    }
  }
}
