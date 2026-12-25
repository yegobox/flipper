import 'dart:convert';
import 'dart:io' show HttpException;

import 'package:dio/dio.dart';
import 'package:flipper_models/helpers/request_outcome.dart';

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
          // Newer versions of dio also call it a connection error when the
          // server hangs up after it got the request.
          (e.type == DioExceptionType.connectionError &&
              e.error is! HttpException)) {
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
