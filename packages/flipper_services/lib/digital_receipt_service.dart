import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flipper_models/SyncStrategy.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/order_form_whatsapp_client.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/data_connector_url.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_services/sms/sms_notification_service.dart';
import 'package:flipper_services/supabase_session_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:supabase_models/brick/models/branch_sms_config.model.dart';

/// Meta 24h opt-in prompt for POS (QR / wa.me) when a receipt is queued.
class WhatsAppOptInPrompt {
  const WhatsAppOptInPrompt({
    required this.phone,
    this.chatUrl,
    this.qrPngBase64,
    this.queueId,
  });

  final String phone;
  final String? chatUrl;
  final String? qrPngBase64;
  final String? queueId;
}

/// Queues and delivers digital receipts after a receipt PDF is in S3.
///
/// SMS goes through [generateReceiptUrl] + [sendSms]. WhatsApp sends the PDF
/// via data-connector `send-document` (Meta Cloud API) and audits a `messages` row.
class DigitalReceiptService {
  DigitalReceiptService._();

  static const _functionName = 'generateReceiptUrl';
  static const _sendSmsFunctionName = 'sendSms';

  /// In-memory queue — [LocalStorage] only allows fixed keys, so per-transaction
  /// `pending_digital_receipt_*` box writes were silently dropped.
  static final Map<String, bool> _pendingSmsByTransactionId = {};
  static final Set<String> _whatsAppSentTransactionIds = {};

  static final StreamController<WhatsAppOptInPrompt> _optInPromptController =
      StreamController<WhatsAppOptInPrompt>.broadcast();

  /// Fired when Meta queues a receipt outside the 24h window (show QR on POS).
  static Stream<WhatsAppOptInPrompt> get optInPromptStream =>
      _optInPromptController.stream;

  static Future<void> queueSmsAfterReceiptUpload(String transactionId) async {
    if (transactionId.isEmpty) return;
    _pendingSmsByTransactionId[transactionId] = true;
    talker.info('digital receipt: queued for transaction $transactionId');
  }

  static bool isQueuedForSms(String transactionId) {
    if (transactionId.isEmpty) return false;
    return _pendingSmsByTransactionId[transactionId] == true;
  }

  static bool _isQueuedForSms(String transactionId) =>
      isQueuedForSms(transactionId);

  static void _clearQueuedForSms(String transactionId) {
    if (transactionId.isEmpty) return;
    _pendingSmsByTransactionId.remove(transactionId);
  }

  /// Sends WhatsApp PDF immediately when bytes are ready (does **not** need S3).
  ///
  /// Amplify upload often fails locally (`IdentityPool not found`); WhatsApp
  /// must not wait on that. SMS short-link still runs from [maybeSendAfterUpload]
  /// after a successful upload.
  static Future<void> sendWhatsAppWhenPdfReady({
    required String transactionId,
    required String branchId,
    required String receiptFileName,
    required Uint8List pdfData,
    String? customerPhone,
    String? alternatePhone,
  }) async {
    talker.info(
      'digital receipt: sendWhatsAppWhenPdfReady tx=$transactionId '
      'file=$receiptFileName bytes=${pdfData.length}',
    );
    if (!_isQueuedForSms(transactionId)) {
      talker.debug(
        'digital receipt: WhatsApp early-send skipped — not queued for $transactionId',
      );
      return;
    }
    if (_whatsAppSentTransactionIds.contains(transactionId)) {
      talker.info('digital receipt: WhatsApp already sent for $transactionId');
      return;
    }

    try {
      final config = await SmsNotificationService.getBranchSmsConfig(
        branchId,
        forceRemote: true,
      );
      if (config?.enableWhatsapp != true) {
        talker.info(
          'digital receipt: WhatsApp early-send skipped — enableWhatsapp=false',
        );
        return;
      }

      final smsBranchId = await _resolveSmsBranchId(branchId);
      if (smsBranchId == null) {
        talker.warning(
          'digital receipt: WhatsApp early-send skipped — no smsBranchId',
        );
        return;
      }

      final phoneSource =
          _firstNonEmpty(customerPhone, alternatePhone) ??
          config?.smsPhoneNumber;
      if (phoneSource == null || phoneSource.trim().isEmpty) {
        talker.warning(
          'digital receipt: WhatsApp early-send skipped — no phone',
        );
        return;
      }
      final phone = _normalizePhoneForSms(phoneSource);
      if (phone == null) {
        talker.warning(
          'digital receipt: WhatsApp early-send skipped — invalid phone "$phoneSource"',
        );
        return;
      }

      final ok = await _sendWhatsAppReceiptPdf(
        branchId: branchId,
        phone: phone,
        receiptFileName: receiptFileName,
        pdfData: pdfData,
        whatsappProvider: config?.whatsappProvider,
      );
      if (ok) {
        _whatsAppSentTransactionIds.add(transactionId);
        talker.info(
          'digital receipt: WhatsApp early-send ok for $transactionId',
        );
      }
    } catch (e, s) {
      talker.error(
        'digital receipt: sendWhatsAppWhenPdfReady failed: $e',
        e,
        s,
      );
    }
  }

  static Future<void> maybeSendAfterUpload({
    required String transactionId,
    required String branchId,
    required String receiptFileName,
    String? customerPhone,
    String? alternatePhone,
    bool? alreadySent,
    Uint8List? pdfData,
  }) async {
    talker.info(
      'digital receipt: maybeSendAfterUpload tx=$transactionId file=$receiptFileName',
    );

    if (!_isQueuedForSms(transactionId)) {
      talker.debug('digital receipt: skipped — not queued for $transactionId');
      return;
    }

    try {
      if (alreadySent == true) {
        talker.warning(
          'digital receipt: skipped — already sent for $transactionId',
        );
        return;
      }

      final rawPhone = _firstNonEmpty(customerPhone, alternatePhone);
      final config = await SmsNotificationService.getBranchSmsConfig(
        branchId,
        forceRemote: true,
      );
      // Prefer customer phone; fall back to branch notification phone from settings.
      final phoneSource = rawPhone ?? config?.smsPhoneNumber;
      if (phoneSource == null || phoneSource.trim().isEmpty) {
        talker.warning(
          'digital receipt: skipped — no customerPhone and no branch '
          'smsPhoneNumber for transaction $transactionId',
        );
        return;
      }
      if (rawPhone == null) {
        talker.info(
          'digital receipt: using branch smsPhoneNumber $phoneSource '
          '(no customer phone on transaction)',
        );
      }

      final phone = _normalizePhoneForSms(phoneSource);
      if (phone == null) {
        talker.warning(
          'digital receipt: skipped — invalid phone "$phoneSource" on $transactionId',
        );
        return;
      }
      if (phone != phoneSource.replaceAll(RegExp(r'\D'), '')) {
        talker.info('digital receipt: normalized phone $phoneSource → $phone');
      }

      talker.info(
        'digital receipt: resolving SMS branch id for branchId=$branchId',
      );
      final smsBranchId = await _resolveSmsBranchId(branchId);
      if (smsBranchId == null) {
        talker.warning(
          'digital receipt: skipped — branch $branchId has no serverId for SMS credits',
        );
        return;
      }
      talker.info('digital receipt: smsBranchId=$smsBranchId');

      final enableSms = config?.enableSms ?? false;
      final enableWhatsapp = config?.enableWhatsapp ?? false;
      talker.info(
        'digital receipt: channels enableSms=$enableSms enableWhatsapp=$enableWhatsapp',
      );
      if (!enableSms && !enableWhatsapp) {
        talker.warning(
          'digital receipt: skipped — no channel enabled for branch $branchId',
        );
        return;
      }

      var anySuccess = false;

      if (enableSms) {
        talker.info(
          'digital receipt: SMS path for $transactionId '
          'file=$receiptFileName phone=$phone',
        );
        final result = await requestReceiptLink(
          branchId: branchId,
          receiptFileName: receiptFileName,
          phoneNumber: phone,
          transactionId: transactionId,
          smsBranchId: smsBranchId,
          sendSms: true,
        );
        if (result != null) {
          talker.info(
            'digital receipt: short link ${result.shortUrlId} queued — '
            'message_id=${result.messageId ?? "n/a"}',
          );
          await _invokeSendSms();
          anySuccess = true;
        } else {
          talker.warning(
            'digital receipt: generateReceiptUrl returned no link for $transactionId',
          );
        }
      }

      if (enableWhatsapp &&
          !_whatsAppSentTransactionIds.contains(transactionId)) {
        final waOk = await _sendWhatsAppReceiptPdf(
          branchId: branchId,
          phone: phone,
          receiptFileName: receiptFileName,
          pdfData: pdfData,
          whatsappProvider: config?.whatsappProvider,
        );
        if (waOk) {
          _whatsAppSentTransactionIds.add(transactionId);
          anySuccess = true;
        }
      } else if (enableWhatsapp) {
        anySuccess = true;
        talker.info(
          'digital receipt: WhatsApp already sent earlier for $transactionId',
        );
      }

      if (!anySuccess) {
        talker.warning(
          'digital receipt: no channel succeeded for $transactionId',
        );
        return;
      }

      try {
        final strategy = ProxyService.getStrategy(Strategy.capella);
        final tx = await strategy.getTransaction(
          id: transactionId,
          branchId: branchId,
        );
        if (tx == null) return;
        tx.isDigitalReceiptGenerated = true;
        await strategy.updateTransaction(
          transaction: tx,
          transactionId: transactionId,
        );
      } catch (e, s) {
        talker.warning('digital receipt: Ditto flag update failed: $e\n$s');
      }
    } catch (e, s) {
      talker.error(
        'digital receipt: maybeSendAfterUpload failed for $transactionId: $e',
        e,
        s,
      );
    } finally {
      _clearQueuedForSms(transactionId);
      _whatsAppSentTransactionIds.remove(transactionId);
    }
  }

  /// Charges a receipt that went out from the shared number although the
  /// branch was thought to use its own. Retries with [backoff] and logs an
  /// error when every try fails; never throws and never blocks the sale.
  @visibleForTesting
  static Future<bool> chargeSharedFallback(
    String branchId,
    String receipt, {
    Future<bool> Function(String branchId)? charge,
    List<Duration> backoff = const [
      Duration.zero,
      Duration(seconds: 30),
      Duration(minutes: 5),
    ],
  }) async {
    final debit =
        charge ??
        (branch) => SmsNotificationService.deductSmsCredits(branchId: branch);
    for (final wait in backoff) {
      await Future<void>.delayed(wait);
      try {
        if (await debit(branchId)) return true;
      } catch (_) {}
    }
    talker.error(
      'digital receipt: $receipt went out from the shared WhatsApp number '
      'but its credits could not be charged to $branchId '
      'after ${backoff.length} tries',
    );
    return false;
  }

  static Future<bool> _sendWhatsAppReceiptPdf({
    required String branchId,
    required String phone,
    required String receiptFileName,
    Uint8List? pdfData,
    int? whatsappProvider,
  }) async {
    if (pdfData == null || pdfData.isEmpty) {
      talker.warning(
        'digital receipt: WhatsApp skipped — no PDF bytes for $receiptFileName',
      );
      return false;
    }

    // A branch on its own number is billed by Meta, so Flipper charges no
    // credits. The shared Yegobox number still costs credits up front.
    final ownNumber = WhatsAppSenderCache.ownNumber(branchId);
    if (!ownNumber) {
      final charged = await SmsNotificationService.deductSmsCredits(
        branchId: branchId,
      );
      if (!charged) {
        talker.warning(
          'digital receipt: WhatsApp skipped — insufficient credits for $branchId',
        );
        return false;
      }
    }

    try {
      final dataConnectorUrl = await resolveEbmDataConnectorUrl();
      if (dataConnectorUrl == null || dataConnectorUrl.isEmpty) {
        talker.warning(
          'digital receipt: WhatsApp skipped — Ebm.dataConnectorUrl is not set '
          '(taxServerUrl is not used)',
        );
        return false;
      }
      final provider = WhatsAppChannel.toApiProvider(whatsappProvider);
      final client = await createOrderFormWhatsAppClient(
        branchId: branchId,
        dataConnectorUrl: dataConnectorUrl,
        defaultProvider: provider,
      );
      talker.info(
        'digital receipt: POST ${client.baseUrl}api/whatsapp/send-document '
        'provider=$provider phone=$phone file=$receiptFileName',
      );
      final result = await client.sendDocument(
        phone: phone,
        pdfBytes: pdfData,
        filename: receiptFileName,
        caption: 'Your digital receipt',
        provider: provider,
      );
      if (ownNumber && result.sender == 'shared') {
        // Sent from the shared number after all (disconnected, or the shop's
        // template is not approved yet), so it costs credits. The receipt is
        // already delivered, so a failed charge is retried on its own rather
        // than failing the send (which would deliver it twice).
        unawaited(chargeSharedFallback(branchId, receiptFileName));
      }

      if (result.needsOptIn) {
        talker.info(
          'digital receipt: Meta opt-in required (queued=${result.queued} '
          'queue_id=${result.queueId})',
        );
        if (!_optInPromptController.isClosed) {
          _optInPromptController.add(
            WhatsAppOptInPrompt(
              phone: phone,
              chatUrl: result.chatUrl,
              qrPngBase64: result.qrPngBase64,
              queueId: result.queueId,
            ),
          );
        }
        await SmsNotificationService.createMessage(
          text:
              'Digital receipt PDF queued (awaiting WhatsApp opt-in): $receiptFileName',
          phoneNumber: phone,
          branchId: branchId,
          messageSource: 'whatsapp',
          messageType: 'document',
          delivered: false,
          whatsappMessageId: result.queueId,
        );
        // Queued server-side — treat as handled so we do not re-send.
        return true;
      }

      await SmsNotificationService.createMessage(
        text: 'Digital receipt PDF: $receiptFileName',
        phoneNumber: phone,
        branchId: branchId,
        messageSource: 'whatsapp',
        messageType: 'document',
        delivered: true,
        whatsappMessageId: result.messageId,
      );
      talker.info(
        'digital receipt: WhatsApp PDF sent message_id=${result.messageId}',
      );
      return result.ok;
    } catch (e, s) {
      talker.error('digital receipt: WhatsApp PDF send failed: $e', e, s);
      await SmsNotificationService.createMessage(
        text: 'Digital receipt PDF: $receiptFileName',
        phoneNumber: phone,
        branchId: branchId,
        messageSource: 'whatsapp',
        messageType: 'document',
        delivered: false,
      );
      return false;
    }
  }

  static Future<int?> _resolveSmsBranchId(String branchId) async {
    try {
      final branch = await ProxyService.getStrategy(
        Strategy.capella,
      ).branch(serverId: branchId);
      final serverId = branch?.serverId;
      if (serverId != null && serverId > 0) return serverId;
    } catch (e, s) {
      talker.warning(
        'digital receipt: branch lookup failed for $branchId: $e',
        e,
        s,
      );
    }
    final parsed = int.tryParse(branchId);
    return parsed != null && parsed > 0 ? parsed : null;
  }

  static String? _firstNonEmpty(String? a, String? b) {
    if (a != null && a.trim().isNotEmpty) return a.trim();
    if (b != null && b.trim().isNotEmpty) return b.trim();
    return null;
  }

  /// MSISDN with Rwanda country code for `messages.phone_number` (e.g. 250783054874).
  /// this will not work when app is working internationally fix this ASAP.
  static String? _normalizePhoneForSms(String phone) {
    final digitsOnly = phone.replaceAll(RegExp(r'\D'), '');
    if (digitsOnly.isEmpty) return null;

    if (digitsOnly.startsWith('0')) {
      final normalized = '250${digitsOnly.substring(1)}';
      return normalized.length >= 12 ? normalized : null;
    }

    if (digitsOnly.length == 9) {
      return '250$digitsOnly';
    }

    if (digitsOnly.startsWith('250') && digitsOnly.length >= 12) {
      return digitsOnly;
    }

    return digitsOnly.length >= 10 ? digitsOnly : null;
  }

  static Map<String, dynamic>? _parseResponseData(dynamic data) {
    if (data is Map<String, dynamic>) return data;
    if (data is Map) return Map<String, dynamic>.from(data);
    if (data is String && data.isNotEmpty) {
      try {
        final decoded = jsonDecode(data);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    return null;
  }

  static String _describeFunctionResponse({
    required String functionName,
    required int status,
    required dynamic rawData,
  }) {
    final data = _parseResponseData(rawData);
    final error = data?['error'] ?? data?['message'] ?? data?['msg'];
    final details = data?['details'] ?? data?['hint'];
    final parts = <String>[
      'function=$functionName',
      'status=$status',
      if (error != null) 'error=$error',
      if (details != null) 'details=$details',
      if (data != null && error == null) 'body=$data',
      if (data == null && rawData != null) 'raw=$rawData',
    ];
    return parts.join(' ');
  }

  /// Delivers pending rows in `messages` via the [sendSms] edge function.
  static Future<void> _invokeSendSms() async {
    talker.info('digital receipt: invoking sendSms');
    try {
      final response = await Supabase.instance.client.functions.invoke(
        _sendSmsFunctionName,
        body: <String, dynamic>{},
        headers: await SupabaseSessionService.edgeFunctionAuthHeaders(),
      );
      final data = _parseResponseData(response.data);
      if (response.status == 200) {
        talker.info(
          'digital receipt: sendSms ok status=${response.status} stats=$data',
        );
        return;
      }
      talker.warning(
        'digital receipt: sendSms failed — '
        '${_describeFunctionResponse(functionName: _sendSmsFunctionName, status: response.status, rawData: response.data)}',
      );
    } catch (e, s) {
      talker.error('digital receipt: sendSms invoke error: $e', e, s);
    }
  }

  /// When the deployed edge build omits [message_id], resolve the row we just queued.
  static Future<String?> _lookupQueuedMessageId({
    required String phoneNumber,
    required String shortUrlId,
  }) async {
    try {
      final rows = await Supabase.instance.client
          .from('messages')
          .select('id')
          .eq('phone_number', phoneNumber)
          .eq('delivered', false)
          .like('text', '%$shortUrlId%')
          .order('created_at', ascending: false)
          .limit(1);
      if (rows.isNotEmpty) {
        final id = rows.first['id']?.toString();
        if (id != null && id.isNotEmpty) return id;
      }
    } catch (e) {
      talker.debug('digital receipt: message id lookup failed: $e');
    }
    return null;
  }

  static Future<({String shortUrlId, String? messageId})?> requestReceiptLink({
    required String branchId,
    required String receiptFileName,
    required String phoneNumber,
    String? transactionId,
    int? smsBranchId,
    bool sendSms = true,
  }) async {
    if (branchId.isEmpty || receiptFileName.isEmpty) return null;

    final normalizedPhone = _normalizePhoneForSms(phoneNumber);
    if (normalizedPhone == null) {
      talker.warning('digital receipt: invalid phone "$phoneNumber"');
      return null;
    }
    if (normalizedPhone != phoneNumber.replaceAll(RegExp(r'\D'), '')) {
      talker.info(
        'digital receipt: normalized phone $phoneNumber → $normalizedPhone',
      );
    }

    talker.info(
      'digital receipt: ensuring Supabase session for edge functions',
    );
    final token = await SupabaseSessionService.ensureAccessToken();
    if (token == null) {
      final userPhone = ProxyService.box.getUserPhone();
      talker.warning(
        'digital receipt: no Supabase session '
        '(expected ${userPhone != null ? SupabaseSessionService.emailFromPhone(userPhone) : "phone@flipper.rw"})',
      );
      return null;
    }

    try {
      final body = <String, dynamic>{
        'branchId': branchId,
        'imageInS3': receiptFileName,
        'phone': normalizedPhone,
        'sendSms': sendSms,
        if (smsBranchId != null) 'smsBranchId': smsBranchId,
        if (transactionId != null && transactionId.isNotEmpty)
          'transactionId': transactionId,
      };
      talker.info('digital receipt: POST $_functionName body=$body');

      final response = await Supabase.instance.client.functions.invoke(
        _functionName,
        body: body,
        headers: await SupabaseSessionService.edgeFunctionAuthHeaders(),
      );

      final data = _parseResponseData(response.data);
      if (response.status == 200 && data != null) {
        talker.info('digital receipt: generateReceiptUrl ok data=$data');
      } else {
        talker.warning(
          'digital receipt: generateReceiptUrl failed — '
          '${_describeFunctionResponse(functionName: _functionName, status: response.status, rawData: response.data)}',
        );
      }

      if (response.status == 401) {
        talker.warning(
          'digital receipt: 401 — Supabase JWT rejected. '
          'Confirm edge function has verify_jwt enabled and user exists as '
          '{phoneDigits}@flipper.rw',
        );
        return null;
      }

      if (response.status != 200 || data == null) return null;

      if (data['sms_queued'] != true && data['sms_skip_reason'] != null) {
        talker.warning(
          'digital receipt: SMS not queued: ${data['sms_skip_reason']}',
        );
      }

      final url = data['url']?.toString();
      if (url == null || url.isEmpty) {
        talker.warning(
          'digital receipt: generateReceiptUrl 200 but missing url in response: $data',
        );
        return null;
      }

      var messageId = data['message_id']?.toString();
      if ((messageId == null || messageId.isEmpty) &&
          data['sms_queued'] == true) {
        messageId = await _lookupQueuedMessageId(
          phoneNumber: normalizedPhone,
          shortUrlId: url,
        );
        if (messageId != null) {
          talker.info(
            'digital receipt: resolved message_id=$messageId via Supabase query '
            '(redeploy generateReceiptUrl to return message_id in response)',
          );
        } else {
          talker.warning(
            'digital receipt: sms_queued but no message_id — '
            'check messages where text contains short link $url',
          );
        }
      } else if (messageId != null && messageId.isNotEmpty) {
        talker.info(
          'digital receipt: queued message_id=$messageId '
          'short_url=$url transaction=${transactionId ?? "n/a"}',
        );
      }

      return (shortUrlId: url, messageId: messageId);
    } catch (e, s) {
      talker.error(
        'digital receipt: generateReceiptUrl invoke error: $e',
        e,
        s,
      );
      return null;
    }
  }
}
