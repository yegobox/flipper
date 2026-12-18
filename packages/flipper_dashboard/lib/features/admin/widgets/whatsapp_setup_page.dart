import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/whatsapp_branch_client.dart';
import 'package:flipper_services/whatsapp_branch.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

/// Shared by Settings and Flo. A browser session never receives the device bearer.
class WhatsAppSetupPage extends StatefulWidget {
  const WhatsAppSetupPage({
    super.key,
    this.onChanged,
    this.openClient,
    this.launch,
    this.pollEvery = const Duration(seconds: 2),
  });
  final VoidCallback? onChanged;
  final Future<WhatsAppBranchClient> Function()? openClient;
  final Future<bool> Function(Uri)? launch;

  /// How often to ask the server whether the browser step has finished.
  final Duration pollEvery;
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
      if (mounted) {
        _error = e is WhatsAppSetupError
            ? e.message
            : context.flipperL10n.waSetupNetworkError;
      }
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
    final client = await (widget.openClient ?? whatsappBranch)();
    if (!mounted) {
      client.close();
      return;
    }
    _client = client;
    _status = await client.status();
  });
  Future<void> _open() async {
    // Read before the await: the page may be gone when the browser returns.
    final blocked = context.flipperL10n.waSetupPopupsBlocked;
    final opened =
        await (widget.launch?.call(_url!) ??
            launchUrl(_url!, mode: LaunchMode.externalApplication));
    if (!opened) throw WhatsAppSetupError(blocked);
  }

  Future<void> _start(bool existing) async {
    await _run(() async {
      _url = await _client!.start(existing);
      if (mounted) await _open();
    });
    if (_url != null) unawaited(_waitForBrowser(_attempt));
  }

  /// Polls until the browser step finishes, so there is no code to type.
  /// Stops on reset, dispose or after the 15-minute session ends. A failed
  /// poll is retried; it never ends the wait.
  Future<void> _waitForBrowser(int attempt) async {
    final deadline = DateTime.now().add(const Duration(minutes: 15));
    while (mounted &&
        attempt == _attempt &&
        DateTime.now().isBefore(deadline)) {
      await Future<void>.delayed(widget.pollEvery);
      if (!mounted || attempt != _attempt || _client == null) return;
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
        // Only an ended session is worth showing; anything else is retried.
        if (!mounted || attempt != _attempt) return;
        if (e.message.contains('expired')) {
          setState(() => _error = e.message);
          return;
        }
      } catch (_) {
        // Offline for a moment: keep waiting.
      }
    }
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
  Widget _action(String label, VoidCallback? action) =>
      FilledButton(onPressed: _busy ? null : action, child: Text(label));
  Widget _secondary(String label, VoidCallback action) =>
      OutlinedButton(onPressed: _busy ? null : action, child: Text(label));
  @override
  Widget build(BuildContext context) {
    final connected = _status?['connected'] == true;
    final register = _preview?['register'] == true;
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: Text(context.flipperL10n.waSetupTitle)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 520),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                Align(
                  alignment: Alignment.centerLeft,
                  child: CircleAvatar(
                    radius: 26,
                    backgroundColor: const Color(0xffdcf8ec),
                    child: Icon(
                      connected
                          ? Icons.check_circle_outline
                          : Icons.chat_outlined,
                      color: const Color(0xff07634b),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                Text(
                  _preview != null
                      ? context.flipperL10n.waSetupHeadingConfirm
                      : _url != null
                      ? context.flipperL10n.waSetupHeadingBrowser
                      : connected
                      ? context.flipperL10n.waSetupHeadingConnected
                      : context.flipperL10n.waSetupHeadingConnect,
                  style: theme.textTheme.headlineSmall,
                ),
                if (_status?['branch_name'] != null)
                  Text(
                    _status!['branch_name'].toString(),
                    style: theme.textTheme.titleMedium,
                  ),
                if (_busy)
                  const Padding(
                    padding: EdgeInsets.only(top: 16),
                    child: LinearProgressIndicator(),
                  ),
                if (_error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: Semantics(
                      liveRegion: true,
                      child: Text(
                        _error!,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ),
                  ),
                ...<Widget>[
                  if (_status == null) ...[
                    if (!_busy)
                      _action(context.flipperL10n.waSetupTryAgain, _reload),
                  ] else if (_preview != null) ...[
                    SelectableText(
                      _preview!['display'].toString(),
                      style: theme.textTheme.titleLarge,
                    ),
                    Text(context.flipperL10n.waSetupConfirmBody),
                    if (register) ...[
                      Text(context.flipperL10n.waSetupPinBody),
                      _digits(
                        _pin,
                        context.flipperL10n.waSetupPinLabel,
                        secret: true,
                      ),
                    ],
                    _action(
                      context.flipperL10n.waSetupConnectNumber,
                      register && _pin.text.length != 6 ? null : _confirm,
                    ),
                    _secondary(context.flipperL10n.waSetupCancel, _reload),
                  ] else if (_url != null) ...[
                    Text(context.flipperL10n.waSetupBrowserBody),
                    Row(
                      children: [
                        const SizedBox.square(
                          dimension: 18,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                        const SizedBox(width: 12),
                        Text(context.flipperL10n.waSetupWaiting),
                      ],
                    ),
                    _secondary(
                      context.flipperL10n.waSetupOpenAgain,
                      () => _run(_open),
                    ),
                    TextButton(
                      onPressed: _busy ? null : _reload,
                      child: Text(context.flipperL10n.waSetupStartOver),
                    ),
                  ] else if (connected) ...[
                    SelectableText(
                      _status!['display'].toString(),
                      style: theme.textTheme.titleLarge,
                    ),
                    Text(context.flipperL10n.waSetupConnectedBody),
                    _action(context.flipperL10n.waSetupRefresh, _reload),
                    if (_status!['available'] == true)
                      _secondary(
                        context.flipperL10n.waSetupReconnect,
                        () => _start(_status!['existing'] == true),
                      ),
                    TextButton(
                      onPressed: _busy ? null : _disconnect,
                      child: Text(context.flipperL10n.waSetupDisconnect),
                    ),
                  ] else if (_status!['available'] != true) ...[
                    Text(context.flipperL10n.waSetupNotEnabled),
                    _secondary(context.flipperL10n.waSetupCheckAgain, _reload),
                  ] else ...[
                    Text(context.flipperL10n.waSetupChooseBody),
                    _action(
                      context.flipperL10n.waSetupUseApp,
                      () => _start(true),
                    ),
                    Text(context.flipperL10n.waSetupUseAppBody),
                    _secondary(
                      context.flipperL10n.waSetupNewNumber,
                      () => _start(false),
                    ),
                    Text(context.flipperL10n.waSetupNewNumberBody),
                  ],
                ].map(
                  (child) => Padding(
                    padding: const EdgeInsets.only(top: 16),
                    child: child,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
