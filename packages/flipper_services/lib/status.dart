import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/internet_probe.dart';
import 'package:stacked/stacked.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_models/providers/ebm_provider.dart'
    show VatEnabledCache;
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:http/http.dart' as http;

/// Gateway errors: what nginx answers when the VSDC behind it is down.
const taxServerGatewayDownCodes = {502, 503, 504};

/// How long a tax server probe may take before the server counts as down.
const taxServerProbeTimeout = Duration(seconds: 8);

/// Whether the tax server at [url] answers.
///
/// Any HTTP response means it is up: a VSDC's base URL answers 302 or 404 by
/// design, so only 200 used to count and the banner cried wolf. Down means a
/// network error, a timeout, or a gateway error. On native, redirects are not
/// followed: the server answering is what counts, not wherever it points. On
/// the web ([web], default [isWeb]) the browser follows them itself, and
/// `BrowserClient` throws on a redirect when told not to, so it keeps the
/// default.
Future<bool> taxServerAnswers(
  String url, {
  http.Client? client,
  Duration timeout = taxServerProbeTimeout,
  bool? web,
}) async {
  final httpClient = client ?? http.Client();
  try {
    final request = http.Request('GET', Uri.parse(url))
      ..followRedirects = web ?? isWeb;
    final response = await httpClient.send(request).timeout(timeout);
    // Only the status matters: drop the body instead of downloading it.
    await response.stream.listen((_) {}).cancel();
    return !taxServerGatewayDownCodes.contains(response.statusCode);
  } catch (_) {
    return false;
  } finally {
    // Closing our own client also drops a request the timeout gave up on.
    if (client == null) httpClient.close();
  }
}

abstract class Status {
  Future<void> appBarColor(Color color);
  void updateStatusColor();
  ReactiveValue<Color?> get statusColor;
  ReactiveValue<String?> get statusText;
  Future<bool> isInternetAvailable();
}

class StatusAppBarForWindowsAndWeb
    with ListenableServiceMixin
    implements Status {
  static const _taxServerDownMsg = "Tax Server is down";
  static const _internetDownMsg = "Flipper could not connect to the internet";

  ReactiveValue<Color?> _statusColor = ReactiveValue<Color?>(Colors.black);
  ReactiveValue<String?> _statusText = ReactiveValue<String?>(null);
  bool _connectivityListening = false;
  bool _taxServerCheckStarted = false;
  bool _taxServerCheckInFlight = false;
  final http.Client? _httpClient;
  final Duration _taxServerTimeout;
  final bool? _web;

  @override
  ReactiveValue<Color?> get statusColor => _statusColor;
  @override
  ReactiveValue<String?> get statusText => _statusText;

  @override
  Future<void> appBarColor(color) async {
    _statusColor.value = color;
    notifyListeners();
  }

  @override
  void updateStatusColor() {
    _statusText.value = "";
    // Check initial connectivity and tax server status
    _checkConnectivity();
    // Start listening for periodic tax server checks
    _startTaxServerCheck();
  }

  // Add this method to check initial connectivity
  Future<void> _checkConnectivity() async {
    if (_connectivityListening) return;
    _connectivityListening = true;
    // Listen to connectivity changes
    Connectivity().onConnectivityChanged.listen((connectivityResult) {
      if (connectivityResult.any(
        (result) => result != ConnectivityResult.none,
      )) {
        // If connected to the internet, clear only the internet-related error message
        if (_statusText.value == _internetDownMsg) {
          _statusText.value = "";
          _statusColor.value = Colors.black;
          notifyListeners();
        }
      } else if (!LocalMode.isOn) {
        // If there's no internet connection. Local mode never needs it, so
        // being offline there is not a problem to report.
        _statusColor.value = Colors.red;
        _statusText.value = _internetDownMsg;
        notifyListeners();
      }
    });
  }

  // Start periodic check for the tax server
  void _startTaxServerCheck() {
    if (_taxServerCheckStarted) return;
    _taxServerCheckStarted = true;
    // Run once immediately, then every 5s
    _checkTaxServerStatus();
    Stream.periodic(const Duration(seconds: 5)).listen((_) async {
      await _checkTaxServerStatus();
    });
  }

  void _clearTaxServerDownBanner() {
    if (_statusText.value == _taxServerDownMsg) {
      _statusText.value = "";
      _statusColor.value = Colors.black;
      notifyListeners();
    }
  }

  @visibleForTesting
  Future<void> checkTaxServerStatus() => _checkTaxServerStatus();

  /// The periodic tick does not wait for a slow probe, so a check that is
  /// still running makes the next one a no-op instead of piling requests up.
  Future<void> _checkTaxServerStatus() async {
    if (_taxServerCheckInFlight) return;
    _taxServerCheckInFlight = true;
    try {
      await _runTaxServerCheck();
    } finally {
      _taxServerCheckInFlight = false;
    }
  }

  /// Tax health banner is only for VAT/EBM-enabled branches with a tax URL.
  Future<void> _runTaxServerCheck() async {
    // Don't overwrite a clearer offline message with tax-server noise.
    if (_statusText.value == _internetDownMsg) return;

    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) {
      _clearTaxServerDownBanner();
      return;
    }

    // No EBM in local mode, so there is no tax server to be down.
    if (LocalMode.isOn || (ProxyService.box.stopTaxService() ?? false)) {
      _clearTaxServerDownBanner();
      return;
    }

    // Resolve EBM-on from local EBM (source of truth). Do not fall back to
    // turbo.yegobox.com — that falsely flags non-EBM devices as "down".
    // Without a local row the cached VAT flag stands in, as before.
    bool ebmOn = ProxyService.box.vatEnabled();
    String? taxServerUrl = await ProxyService.box.getServerUrl();
    try {
      final ebm = await ProxyService.strategy.ebm(
        branchId: branchId,
        fetchRemote: false,
      );
      // No local row: keep the cached flag and URL rather than reading the
      // missing row as "EBM off" (and writing that back to the box).
      if (ebm != null) {
        // EBM on and VAT-registered differ for an EBM taxpayer without VAT.
        ebmOn = ebm.isEbmOn;
        await ProxyService.box.cacheVatEnabled(
          branchId: branchId,
          value: ebm.vatEnabled == true,
        );
        // Probe the server this device actually signs against.
        final ebmUrl = pickTaxServerUrl(
          ebm.taxServerUrl,
          ebm.remoteServerUrl,
          useRemote: isWeb,
        );
        if (ebmUrl != null && ebmUrl.isNotEmpty) {
          taxServerUrl = ebmUrl;
        }
      }
    } catch (_) {
      // Keep box/cache values if local EBM read fails.
    }

    if (!ebmOn) {
      _clearTaxServerDownBanner();
      return;
    }

    if (taxServerUrl == null || taxServerUrl.isEmpty) {
      _clearTaxServerDownBanner();
      return;
    }

    final answers = await taxServerAnswers(
      taxServerUrl,
      client: _httpClient,
      timeout: _taxServerTimeout,
      web: _web,
    );
    if (answers) {
      _clearTaxServerDownBanner();
    } else {
      _statusText.value = _taxServerDownMsg;
      _statusColor.value = Colors.red;
      notifyListeners();
    }
  }

  @override
  Future<bool> isInternetAvailable() => InternetProbe.isOnline();

  StatusAppBarForWindowsAndWeb({
    http.Client? httpClient,
    Duration taxServerTimeout = taxServerProbeTimeout,
    bool? web,
  }) : _httpClient = httpClient,
       _taxServerTimeout = taxServerTimeout,
       _web = web {
    listenToReactiveValues([_statusColor, _statusText]);
  }
}

class StatusAppBarForAndroidAndIos
    with ListenableServiceMixin
    implements Status {
  ReactiveValue<Color?> _statusColor = ReactiveValue<Color?>(null);
  ReactiveValue<String?> _statusText = ReactiveValue<String?>(null);

  @override
  ReactiveValue<Color?> get statusColor => _statusColor;
  @override
  ReactiveValue<String?> get statusText => _statusText;

  @override
  Future<void> appBarColor(Color color) async {
    SystemChrome.setSystemUIOverlayStyle(
      SystemUiOverlayStyle(
        statusBarColor: color, // Android physical status bar
        statusBarIconBrightness: color.computeLuminance() > 0.5
            ? Brightness.dark
            : Brightness.light,
      ),
    );

    _statusColor.value = color;
  }

  @override
  void updateStatusColor() {
    _statusText.value = "";

    Connectivity().onConnectivityChanged.listen((connectivityResult) {
      if (connectivityResult.any(
        (result) => result != ConnectivityResult.none,
      )) {
        if (_statusText.value == "flipper could not connect to internet") {
          _statusText.value = "";
          _statusColor.value = Colors.black;
          appBarColor(Colors.black);
        }
      } else {
        _statusColor.value = Color(0xFF8B0000);
        _statusText.value = "flipper could not connect to internet";
        appBarColor(Color(0xFF8B0000));
      }
      notifyListeners();
    });
  }

  StatusAppBarForAndroidAndIos() {
    listenToReactiveValues([_statusColor, _statusText]);
  }
  @override
  Future<bool> isInternetAvailable() => InternetProbe.isOnline();
}
