import 'dart:convert';
import 'package:flipper_models/data_connector_client.dart';
import 'package:http/http.dart' as http;

class WhatsAppSetupError implements Exception {
  const WhatsAppSetupError(this.message);
  final String message;
  @override
  String toString() => message;
}

/// Last known sender per branch, from status checks and send results.
/// `true` means the branch sends from its own number: Meta bills the shop and
/// Flipper charges no credits. Unknown counts as the shared number.
class WhatsAppSenderCache {
  static final Map<String, bool> _own = {};
  static bool ownNumber(String branch) => _own[branch] ?? false;
  static void remember(String branch, bool own) => _own[branch] = own;
}

/// Only the connector exchanges the Meta code and holds sender credentials.
class WhatsAppBranchClient {
  WhatsAppBranchClient({
    required this.branch,
    required this.base,
    http.Client? client,
  }) : _client = client ?? DataConnectorClient(baseUrl: base) {
    final origin = Uri.parse(base);
    if (branch.isEmpty ||
        origin.scheme != 'https' ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty) {
      throw const WhatsAppSetupError(
        'Select a branch with a secure connector first.',
      );
    }
  }
  final String branch, base;
  final http.Client _client;
  void close() => _client.close();

  Future<Map<String, dynamic>> request(
    String path, {
    String? expectedPhone,
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    final url = Uri.parse(
      base,
    ).resolve('/api/whatsapp/$path').replace(queryParameters: query);
    final headers = {
      'X-Flipper-Branch': branch,
      if (expectedPhone != null) 'X-WhatsApp-Number': expectedPhone,
      'Content-Type': 'application/json',
    };
    final response =
        await (body == null
                ? _client.get(url, headers: headers)
                : _client.post(url, headers: headers, body: jsonEncode(body)))
            .timeout(const Duration(seconds: 45));
    if (response.statusCode == 401)
      throw const WhatsAppSetupError('Sign in to Flipper again.');
    if (response.statusCode == 403)
      throw const WhatsAppSetupError(
        'Ask a branch owner or administrator to connect WhatsApp.',
      );
    if (response.statusCode == 404 || response.statusCode >= 500)
      throw const WhatsAppSetupError(
        'WhatsApp setup is unavailable on this server. Try again later.',
      );
    final data =
        jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    if (response.statusCode == 409 && data['queued'] == true) return data;
    if (response.statusCode >= 400) {
      final message = data['error'] ?? data['message'];
      throw WhatsAppSetupError(
        message is String && message.length < 200
            ? message
            : 'Check the details and try again.',
      );
    }
    return data;
  }

  Future<bool> reply(String phoneId, String to, String text) async {
    final result = await request(
      'send-text',
      expectedPhone: phoneId,
      body: {'phone': to, 'text': text, 'provider': 'meta'},
    );
    return result['queued'] == true;
  }

  Future<Map<String, dynamic>> status() async {
    final result = await request('branch');
    WhatsAppSenderCache.remember(branch, result['connected'] == true);
    return result;
  }

  Future<Uri> start(bool existing) async {
    final result = await request('branch/start', body: {'existing': existing});
    // The fragment is discarded by the signup page before loading Meta.
    final fragment = Uri(
      queryParameters: {'session': result['session'] as String},
    ).query;
    return Uri.parse(
      base,
    ).resolve('/api/whatsapp/signup').replace(fragment: fragment);
  }

  /// `{pending: true}` until the browser step finishes, then `{display, register}`.
  Future<Map<String, dynamic>> check(String session) =>
      request('branch/check', body: {'session': session});
  Future<Map<String, dynamic>> confirm(String session, String? pin) => request(
    'branch/confirm',
    body: {'session': session, if (pin != null) 'pin': pin},
  );
  Future<void> disconnect(String phone) async {
    await request('branch/disconnect', body: {'phone_number_id': phone});
  }
}
