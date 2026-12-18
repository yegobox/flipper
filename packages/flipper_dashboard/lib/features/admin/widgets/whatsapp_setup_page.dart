import 'package:flipper_dashboard/features/admin/mobile/settings_list.dart'
    show settingsPageAppBar;
import 'package:flipper_dashboard/theme/mpos_tokens.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_dashboard/features/online_shop/online_shop_providers.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/whatsapp_branch.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

/// Whether to offer WhatsApp Business setup at all: never in Local mode (no
/// cloud) or for a personal-mode business (no shop; `docs/personal_mode.md`).
/// Settings and Flo both read this, so the two never disagree.
final whatsAppSetupAvailableProvider = Provider.autoDispose<bool>(
  (ref) => !LocalMode.isOn && ref.watch(onlineShopAvailableProvider),
);

/// Translated text for a WhatsApp failure. The connector's own message is
/// English, so it is never shown; anything that is not a
/// [WhatsAppSetupError] reads as a connection problem.
String whatsAppErrorText(FlipperAppLocalizations l10n, Object error) {
  if (error is! WhatsAppSetupError) return l10n.waSetupNetworkError;
  return switch (error.code) {
    WhatsAppSetupErrorCode.needsCloud => l10n.waSetupErrorNeedsCloud,
    WhatsAppSetupErrorCode.noBranch => l10n.waSetupErrorNoBranch,
    WhatsAppSetupErrorCode.signIn => l10n.waSetupErrorSignIn,
    WhatsAppSetupErrorCode.forbidden => l10n.waSetupErrorForbidden,
    WhatsAppSetupErrorCode.unavailable => l10n.waSetupErrorUnavailable,
    WhatsAppSetupErrorCode.expired => l10n.waSetupErrorExpired,
    WhatsAppSetupErrorCode.alreadyLinked => l10n.waSetupErrorAlreadyLinked,
    WhatsAppSetupErrorCode.rejected => l10n.waSetupErrorRejected,
    WhatsAppSetupErrorCode.popupsBlocked => l10n.waSetupPopupsBlocked,
  };
}

/// Shared by Settings and Flo. A browser session never receives the device bearer.
///
/// Bound to [branchId], the branch it was opened for: switching branches
/// elsewhere never moves a setup in progress to another branch.
class WhatsAppSetupPage extends StatefulWidget {
  const WhatsAppSetupPage({
    super.key,
    required this.branchId,
    this.onChanged,
    this.openClient,
    this.launch,
    this.pollEvery = const Duration(seconds: 2),
    this.sessionLength = const Duration(minutes: 15),
  });
  final String branchId;
  final VoidCallback? onChanged;
  final Future<WhatsAppBranchClient> Function()? openClient;
  final Future<bool> Function(Uri)? launch;

  /// How often to ask the server whether the browser step has finished.
  final Duration pollEvery;

  /// How long the browser step may take; the server's session lasts as long.
  final Duration sessionLength;
  @override
  State<WhatsAppSetupPage> createState() => _WhatsAppSetupPageState();
}

class _WhatsAppSetupPageState extends State<WhatsAppSetupPage> {
  WhatsAppBranchClient? _client;
  final _pin = TextEditingController();

  /// Bumped on every reset so an old poll loop stops on its own.
  int _attempt = 0;
  Uri? _url;
  Map<String, dynamic>? _status, _preview;
  bool _busy = false;
  String? _error;
  String get _session => Uri.splitQueryString(_url!.fragment)['session']!;
  @override
  void initState() {
    super.initState();
    _reload();
  }

  @override
  void dispose() {
    _attempt++;
    _client?.close();
    _pin.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() work) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await work();
    } catch (e) {
      // The page may have closed while the request ran.
      if (mounted) _error = whatsAppErrorText(context.flipperL10n, e);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _reset() {
    _attempt++;
    _url = null;
    _preview = null;
    _error = null;
    _pin.clear();
  }

  Future<void> _reload() => _run(() async {
    _reset();
    _client?.close();
    final client =
        await (widget.openClient ??
            () => whatsappBranch(branchId: widget.branchId))();
    if (!mounted) {
      client.close();
      return;
    }
    _client = client;
    _status = await client.status();
  });
  Future<void> _open() async {
    final opened =
        await (widget.launch?.call(_url!) ??
            launchUrl(_url!, mode: LaunchMode.externalApplication));
    if (!opened) {
      throw const WhatsAppSetupError(WhatsAppSetupErrorCode.popupsBlocked);
    }
  }

  Future<void> _start(bool existing) async {
    await _run(() async {
      _url = await _client!.start(existing);
      if (mounted) await _open();
    });
    if (_url != null) unawaited(_waitForBrowser(_attempt));
  }

  /// Polls until the browser step finishes, so there is no code to type.
  /// Stops on reset or dispose. A busy server or a dropped connection is
  /// retried; an ended session, a lost sign-in or a refused permission is
  /// shown and ends the wait, as does the session running out. Either way the
  /// page goes back to the start, so a fresh session is one tap away.
  Future<void> _waitForBrowser(int attempt) async {
    final deadline = DateTime.now().add(widget.sessionLength);
    while (true) {
      await Future<void>.delayed(widget.pollEvery);
      if (!mounted || attempt != _attempt || _client == null) return;
      if (!DateTime.now().isBefore(deadline)) {
        _stopWaiting(const WhatsAppSetupError(WhatsAppSetupErrorCode.expired));
        return;
      }
      try {
        final result = await _client!.check(_session);
        if (!mounted || attempt != _attempt) return;
        if (result['pending'] != true) {
          setState(() {
            _preview = result;
            _error = null;
          });
          return;
        }
      } on WhatsAppSetupError catch (e) {
        if (!mounted || attempt != _attempt) return;
        if (e.terminal) {
          _stopWaiting(e);
          return;
        }
      } catch (_) {
        // Offline for a moment: keep waiting.
      }
    }
  }

  void _stopWaiting(WhatsAppSetupError error) {
    setState(() {
      _reset();
      _error = whatsAppErrorText(context.flipperL10n, error);
    });
  }

  Future<void> _confirm() => _run(() async {
    final pin = _preview!['register'] == true ? _pin.text : null;
    _pin.clear();
    _status = await _client!.confirm(_session, pin);
    if (!mounted) return;
    _reset();
    widget.onChanged?.call();
  });
  Future<void> _disconnect() async {
    final yes = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.flipperL10n.waSetupDisconnectTitle),
        content: Text(
          context.flipperL10n.waSetupDisconnectBody(
            _status!['display'].toString(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: Text(context.flipperL10n.waSetupKeepConnected),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(context.flipperL10n.waSetupDisconnect),
          ),
        ],
      ),
    );
    if (yes == true && mounted)
      await _run(() async {
        await _client!.disconnect(_status!['phone_number_id'] as String);
        if (!mounted) return;
        _status = {'connected': false, 'available': _status!['available']};
        widget.onChanged?.call();
      });
  }

  Widget _digits(
    TextEditingController controller,
    String label, {
    bool secret = false,
  }) => TextField(
    controller: controller,
    keyboardType: TextInputType.number,
    obscureText: secret,
    enabled: !_busy,
    enableSuggestions: false,
    autocorrect: false,
    inputFormatters: [
      FilteringTextInputFormatter.digitsOnly,
      LengthLimitingTextInputFormatter(6),
    ],
    decoration: InputDecoration(
      labelText: label,
      border: const OutlineInputBorder(),
    ),
    onChanged: (_) => setState(() {}),
  );
  static const _bodyStyle = TextStyle(
    fontSize: 14,
    height: 1.45,
    color: PosTokens.ink2,
  );
  static const _numberStyle = TextStyle(
    fontSize: 22,
    height: 1.2,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.2,
    color: PosTokens.ink1,
  );

  static final _buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(10),
  );

  Widget _action(String label, VoidCallback? action) => FilledButton(
    style: FilledButton.styleFrom(
      backgroundColor: PosTokens.blue,
      minimumSize: const Size.fromHeight(46),
      shape: _buttonShape,
      textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
    ),
    onPressed: _busy ? null : action,
    child: Text(label),
  );

  Widget _secondary(String label, VoidCallback action) => OutlinedButton(
    style: OutlinedButton.styleFrom(
      foregroundColor: PosTokens.ink1,
      side: const BorderSide(color: PosTokens.lineStrong),
      minimumSize: const Size.fromHeight(46),
      shape: _buttonShape,
      textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
    ),
    onPressed: _busy ? null : action,
    child: Text(label),
  );

  Widget _quiet(String label, VoidCallback action, {bool danger = false}) =>
      TextButton(
        style: TextButton.styleFrom(
          foregroundColor: danger ? PosTokens.lossInk : PosTokens.blue,
          minimumSize: const Size.fromHeight(42),
          textStyle: const TextStyle(fontWeight: FontWeight.w600),
        ),
        onPressed: _busy ? null : action,
        child: Text(label),
      );

  /// The card's contents for the current step; empty when the status could
  /// not be read (the error and Try again sit outside the card then).
  List<Widget> _stepBody(FlipperAppLocalizations l10n, bool connected) {
    final status = _status;
    if (status == null) return const [];
    if (_preview case final preview?) {
      final register = preview['register'] == true;
      return [
        SelectableText(preview['display'].toString(), style: _numberStyle),
        Text(l10n.waSetupConfirmBody),
        if (register) ...[
          Text(l10n.waSetupPinBody),
          _digits(_pin, l10n.waSetupPinLabel, secret: true),
        ],
        _action(
          l10n.waSetupConnectNumber,
          register && _pin.text.length != 6 ? null : _confirm,
        ),
        _quiet(l10n.waSetupCancel, _reload),
      ];
    }
    if (_url != null) {
      return [
        Text(l10n.waSetupBrowserBody),
        Row(
          children: [
            const SizedBox.square(
              dimension: 18,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: PosTokens.blue,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                l10n.waSetupWaiting,
                style: const TextStyle(color: PosTokens.ink1),
              ),
            ),
          ],
        ),
        _secondary(l10n.waSetupOpenAgain, () => _run(_open)),
        _quiet(l10n.waSetupStartOver, _reload),
      ];
    }
    if (connected) {
      return [
        SelectableText(status['display'].toString(), style: _numberStyle),
        Text(l10n.waSetupConnectedBody),
        _action(l10n.waSetupRefresh, _reload),
        if (status['available'] == true)
          _secondary(
            l10n.waSetupReconnect,
            () => _start(status['existing'] == true),
          ),
        _quiet(l10n.waSetupDisconnect, _disconnect, danger: true),
      ];
    }
    if (status['available'] != true) {
      return [
        Text(l10n.waSetupNotEnabled),
        _secondary(l10n.waSetupCheckAgain, _reload),
      ];
    }
    return [
      Text(l10n.waSetupChooseBody),
      _SetupChoice(
        icon: Icons.phone_iphone_outlined,
        title: l10n.waSetupUseApp,
        description: l10n.waSetupUseAppBody,
        onTap: _busy ? null : () => _start(true),
      ),
      _SetupChoice(
        icon: Icons.add_call,
        title: l10n.waSetupNewNumber,
        description: l10n.waSetupNewNumberBody,
        onTap: _busy ? null : () => _start(false),
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    final connected = _status?['connected'] == true;
    final heading = _preview != null
        ? l10n.waSetupHeadingConfirm
        : _url != null
        ? l10n.waSetupHeadingBrowser
        : connected
        ? l10n.waSetupHeadingConnected
        : l10n.waSetupHeadingConnect;
    final branchName = _status?['branch_name'];
    final body = _stepBody(l10n, connected);
    return Scaffold(
      backgroundColor: MposTokens.bg,
      appBar: settingsPageAppBar(context, l10n.waSetupTitle),
      body: SafeArea(
        top: false,
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 680),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 40),
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      width: 44,
                      height: 44,
                      decoration: BoxDecoration(
                        color: connected
                            ? MposTokens.gainTint
                            : PosTokens.blueTint,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        connected
                            ? Icons.check_circle_outline
                            : Icons.chat_outlined,
                        size: 22,
                        color: connected ? PosTokens.gainInk : PosTokens.blue,
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            heading,
                            style: const TextStyle(
                              fontSize: 22,
                              height: 1.25,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -0.3,
                              color: PosTokens.ink1,
                            ),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            branchName is String
                                ? branchName
                                : l10n.waSetupSubtitle,
                            style: _bodyStyle,
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 20),
                if (_error case final String message) ...[
                  _SetupErrorNotice(message: message),
                  const SizedBox(height: 12),
                ],
                if (body.isNotEmpty)
                  _SetupCard(
                    busy: _busy,
                    child: DefaultTextStyle.merge(
                      style: _bodyStyle,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (i, child) in body.indexed) ...[
                            if (i > 0) const SizedBox(height: 14),
                            child,
                          ],
                        ],
                      ),
                    ),
                  )
                else if (_busy)
                  const _SetupCard(busy: true, child: SizedBox(height: 48))
                else
                  _action(l10n.waSetupTryAgain, _reload),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// The white card the current step sits in; a thin bar runs along its top
/// while a request is out.
class _SetupCard extends StatelessWidget {
  const _SetupCard({required this.busy, required this.child});
  final bool busy;
  final Widget child;

  @override
  Widget build(BuildContext context) => Container(
    clipBehavior: Clip.antiAlias,
    decoration: BoxDecoration(
      color: PosTokens.surface,
      border: Border.all(color: PosTokens.line),
      borderRadius: PosTokens.cardRadius,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SizedBox(
          height: 2,
          child: busy
              ? const LinearProgressIndicator(
                  color: PosTokens.blue,
                  backgroundColor: PosTokens.blueTint,
                )
              : null,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 18, 20, 20),
          child: child,
        ),
      ],
    ),
  );
}

/// One way to connect: a tappable row with its icon and what it means.
class _SetupChoice extends StatelessWidget {
  const _SetupChoice({
    required this.icon,
    required this.title,
    required this.description,
    required this.onTap,
  });
  final IconData icon;
  final String title;
  final String description;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => Material(
    color: PosTokens.surface2,
    shape: RoundedRectangleBorder(
      side: const BorderSide(color: PosTokens.line),
      borderRadius: BorderRadius.circular(12),
    ),
    clipBehavior: Clip.antiAlias,
    child: InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 36,
              height: 36,
              decoration: BoxDecoration(
                color: PosTokens.blueTint,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Icon(icon, size: 20, color: PosTokens.blue),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                      color: PosTokens.ink1,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(description),
                ],
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(left: 8, top: 8),
              child: Icon(Icons.chevron_right, color: PosTokens.ink3),
            ),
          ],
        ),
      ),
    ),
  );
}

class _SetupErrorNotice extends StatelessWidget {
  const _SetupErrorNotice({required this.message});
  final String message;

  @override
  Widget build(BuildContext context) => Semantics(
    liveRegion: true,
    child: Container(
      decoration: BoxDecoration(
        color: PosTokens.lossTint,
        borderRadius: BorderRadius.circular(10),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.error_outline, size: 18, color: PosTokens.lossInk),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              style: const TextStyle(
                color: PosTokens.lossInk,
                fontSize: 14,
                height: 1.4,
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
