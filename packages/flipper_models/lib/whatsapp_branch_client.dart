import 'dart:convert';
import 'dart:typed_data';

import 'package:flipper_models/data_connector_client.dart';
import 'package:http/http.dart' as http;

/// Why a WhatsApp setup or inbox call failed. The UI maps each code to
/// translated text (`whatsAppErrorText` in flipper_dashboard); the server's
/// own wording is kept in [WhatsAppSetupError.detail] for logs only.
enum WhatsAppSetupErrorCode {
  /// Local mode: there is no cloud to reach.
  needsCloud,

  /// No branch, or the connector URL is not a plain https origin.
  noBranch,

  /// 401: the Flipper session is gone.
  signIn,

  /// 403: the user may not manage WhatsApp for this branch.
  forbidden,

  /// 404 or 5xx (an older or busy connector), or a reply that is not JSON.
  /// The only code worth retrying on its own.
  unavailable,

  /// The browser setup session ended (15 minutes, or cancelled).
  expired,

  /// The branch or the WhatsApp account is linked elsewhere already.
  alreadyLinked,

  /// Any other 4xx: the request itself was refused.
  rejected,

  /// The browser could not be opened.
  popupsBlocked,
}

class WhatsAppSetupError implements Exception {
  const WhatsAppSetupError(this.code, [this.detail]);
  final WhatsAppSetupErrorCode code;

  /// The server's message, English only. Never show it to the user.
  final String? detail;

  /// Retrying cannot help: the user has to act (sign in, ask an owner, start
  /// again, turn on sync).
  bool get terminal => code != WhatsAppSetupErrorCode.unavailable;

  @override
  String toString() =>
      'WhatsAppSetupError(${code.name}${detail == null ? '' : ': $detail'})';

  /// Reads the connector's error body: a `code` field (or `expired: true`)
  /// when the connector sends one, else the older English message.
  static WhatsAppSetupErrorCode codeFor(Map<String, dynamic> body) {
    final code = body['code'];
    switch (code is String ? code.toLowerCase() : null) {
      case 'expired':
      case 'session_expired':
        return WhatsAppSetupErrorCode.expired;
      case 'already_linked':
        return WhatsAppSetupErrorCode.alreadyLinked;
    }
    if (body['expired'] == true) return WhatsAppSetupErrorCode.expired;
    final text = '${body['error'] ?? body['message'] ?? ''}'.toLowerCase();
    if (text.contains('expired')) return WhatsAppSetupErrorCode.expired;
    if (text.contains('already linked')) {
      return WhatsAppSetupErrorCode.alreadyLinked;
    }
    return WhatsAppSetupErrorCode.rejected;
  }
}

/// Last known sender per branch, from status checks and send results.
/// `true` means the branch sends from its own number: Meta bills the shop and
/// Flipper charges no credits. Unknown counts as the shared number.
class WhatsAppSenderCache {
  static final Map<String, bool> _own = {};
  static bool ownNumber(String branch) => _own[branch] ?? false;
  static void remember(String branch, bool own) => _own[branch] = own;
}

/// The web host can supply an authentication client for a branch. Native
/// apps use their existing device session.
http.Client? Function(String base, String branch)? whatsappWebTransport;

/// Only the connector exchanges the Meta code and holds sender credentials.
class WhatsAppBranchClient {
  WhatsAppBranchClient({
    required this.branch,
    required this.base,
    http.Client? client,
  }) : _client =
           client ??
           whatsappWebTransport?.call(base, branch) ??
           DataConnectorClient(baseUrl: base) {
    final origin = Uri.parse(base);
    if (branch.isEmpty ||
        origin.scheme != 'https' ||
        origin.host.isEmpty ||
        origin.userInfo.isNotEmpty) {
      throw const WhatsAppSetupError(WhatsAppSetupErrorCode.noBranch);
    }
  }
  final String branch, base;
  final http.Client _client;
  static const timeout = Duration(seconds: 45);
  void close() => _client.close();

  Map<String, String> _headers(String? expectedPhone) => {
    'X-Flipper-Branch': branch,
    if (expectedPhone != null && expectedPhone.isNotEmpty)
      'X-WhatsApp-Number': expectedPhone,
    'Content-Type': 'application/json',
  };

  Uri _url(String path, [Map<String, String>? query]) => Uri.parse(
    base,
  ).resolve('/api/whatsapp/$path').replace(queryParameters: query);

  Future<Map<String, dynamic>> request(
    String path, {
    String? expectedPhone,
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    final url = _url(path, query);
    final headers = _headers(expectedPhone);
    final response =
        await (body == null
                ? _client.get(url, headers: headers)
                : _client.post(url, headers: headers, body: jsonEncode(body)))
            .timeout(timeout);
    final status = response.statusCode;
    if (status == 401) {
      throw const WhatsAppSetupError(WhatsAppSetupErrorCode.signIn);
    }
    if (status == 403) {
      throw const WhatsAppSetupError(WhatsAppSetupErrorCode.forbidden);
    }
    if (status == 404 || status >= 500) {
      throw WhatsAppSetupError(WhatsAppSetupErrorCode.unavailable, '$status');
    }
    Map<String, dynamic> data;
    try {
      data =
          jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, dynamic>;
    } catch (_) {
      // A proxy's HTML error page, or an empty body.
      throw WhatsAppSetupError(WhatsAppSetupErrorCode.unavailable, '$status');
    }
    if (status == 409 && data['queued'] == true) return data;
    if (status >= 400) {
      final message = data['error'] ?? data['message'];
      throw WhatsAppSetupError(
        WhatsAppSetupError.codeFor(data),
        message is String ? message : null,
      );
    }
    return data;
  }

  /// Sends [text] to [to]. [phoneId] is the branch's own number; pass null
  /// for a shop still on the shared number (the connector refuses the number
  /// header for a branch it has no link for). [replyTo] quotes that message
  /// where the connector supports it. Returns true when the connector queued
  /// the message until the customer writes first.
  Future<bool> reply(
    String? phoneId,
    String to,
    String text, {
    String? replyTo,
  }) async {
    final result = await request(
      'send-text',
      expectedPhone: phoneId,
      body: {
        'phone': to,
        'text': text,
        'provider': 'meta',
        if (replyTo != null && replyTo.isNotEmpty)
          'reply_to_message_id': replyTo,
      },
    );
    return result['queued'] == true;
  }

  /// The newest [limit] messages of [phone]'s inbox, oldest first. Rows of any
  /// other number are dropped, whichever key the connector uses for it.
  Future<List<Map<String, dynamic>>> inbox(
    String phone, {
    int limit = 1000,
    String? after,
    void Function(String?)? onRevision,
  }) async {
    final result = await request(
      'messages',
      query: {
        'phone_number_id': phone,
        'limit': '$limit',
        if (after != null) 'after': after,
      },
    );
    onRevision?.call(result['revision'] as String?);
    return (result['messages'] as List? ?? const [])
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .where(
          (row) =>
              '${row['phoneNumberId'] ?? row['phone_number_id'] ?? ''}' ==
              phone,
        )
        .toList();
  }

  /// A received attachment's bytes, or null when it cannot be fetched
  /// (offline, older connector, timeout). Never throws.
  Future<Uint8List?> inboundMedia({
    String? phone,
    String? messageId,
    String? mediaId,
  }) async {
    try {
      final response = await _client
          .get(
            _url('inbound-media', {
              if (messageId != null && messageId.isNotEmpty)
                'message_id': messageId,
              if (mediaId != null && mediaId.isNotEmpty) 'media_id': mediaId,
            }),
            headers: _headers(phone),
          )
          .timeout(timeout);
      if (response.statusCode != 200 || response.bodyBytes.isEmpty) {
        return null;
      }
      return response.bodyBytes;
    } catch (_) {
      return null;
    }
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

  /// Receipts sent right after connecting must not charge credits, so the
  /// sender cache follows the result at once.
  Future<Map<String, dynamic>> confirm(String session, String? pin) async {
    final result = await request(
      'branch/confirm',
      body: {'session': session, if (pin != null) 'pin': pin},
    );
    WhatsAppSenderCache.remember(branch, result['connected'] == true);
    return result;
  }

  Future<void> disconnect(String phone) async {
    await request('branch/disconnect', body: {'phone_number_id': phone});
    WhatsAppSenderCache.remember(branch, false);
  }
}
