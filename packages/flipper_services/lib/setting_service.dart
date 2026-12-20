import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flutter/material.dart';

import 'package:stacked/stacked.dart';

class SettingsService with ListenableServiceMixin {
  //  bool sendDailReport = false;
  final _enablePrinter = ReactiveValue<bool>(false);

  final ReactiveValue<ThemeMode> themeMode = ReactiveValue<ThemeMode>(
    ThemeMode.system,
  );
  bool get enablePrinter => _enablePrinter.value;

  void setThemeMode(ThemeMode mode) {
    themeMode.value = mode;
    notifyListeners();
  }

  final _sendDailReport = ReactiveValue<bool>(false);

  bool get sendDailReport => _sendDailReport.value;

  final _isAttendanceEnabled = ReactiveValue<bool>(false);

  bool get isAttendanceEnabled => _isAttendanceEnabled.value;

  final _isAdminPinEnabled = ReactiveValue<bool>(false);
  bool get isAdminPinEnabled => _isAdminPinEnabled.value;

  final _enablePriceQuantityAdjustment = ReactiveValue<bool>(false);
  bool get enablePriceQuantityAdjustment =>
      _enablePriceQuantityAdjustment.value;

  final _isCurrencyDecimal = ReactiveValue<bool>(false);
  bool get isCurrencyDecimal => _isCurrencyDecimal.value;

  final _enableTicketReviewWorkflow = ReactiveValue<bool>(false);
  bool get enableTicketReviewWorkflow => _enableTicketReviewWorkflow.value;

  final _showOnlyOwnBranches = ReactiveValue<bool>(true);

  /// Ordering lists only this business's own branches. Default on.
  bool get showOnlyOwnBranches => _showOnlyOwnBranches.value;

  final _enableSaleExchange = ReactiveValue<bool>(false);

  /// Item exchange on completed sales (opt-in, default off).
  bool get enableSaleExchange => _enableSaleExchange.value;

  Future<bool> updateSettings({required Map map}) async {
    String? userId = ProxyService.box.getUserId();
    String? businessId = map['businessId'] ?? ProxyService.box.getBusinessId();

    if (userId == null || businessId == null) return false;

    Setting? setting = await ProxyService.getStrategy(
      Strategy.capella,
    ).getSetting(businessId: businessId);
    if (setting != null) {
      if (map.containsKey('email')) setting.email = map['email'];
      if (map.containsKey('hasPin')) setting.hasPin = map['hasPin'];
      if (map.containsKey('adminPin')) setting.adminPin = map['adminPin'];
      if (map.containsKey('isAdminPinEnabled')) {
        setting.isAdminPinEnabled = map['isAdminPinEnabled'];
      }
      if (map.containsKey('type')) setting.type = map['type'];
      if (map.containsKey('attendnaceDocCreated')) {
        setting.attendnaceDocCreated = map['attendnaceDocCreated'];
      }
      if (map.containsKey('sendDailyReport')) {
        setting.sendDailyReport = map['sendDailyReport'];
      }
      if (map.containsKey('openReceiptFileOSaleComplete')) {
        setting.openReceiptFileOSaleComplete =
            map['openReceiptFileOSaleComplete'];
      }
      if (map.containsKey('autoPrint')) setting.autoPrint = map['autoPrint'];
      if (map.containsKey('isAttendanceEnabled')) {
        setting.isAttendanceEnabled = map['isAttendanceEnabled'];
      }
      if (map.containsKey('enablePriceQuantityAdjustment')) {
        setting.enablePriceQuantityAdjustment =
            map['enablePriceQuantityAdjustment'];
        _enablePriceQuantityAdjustment.value =
            map['enablePriceQuantityAdjustment'];
      }
      if (map.containsKey('isCurrencyDecimal')) {
        setting.isCurrencyDecimal = map['isCurrencyDecimal'];
        _isCurrencyDecimal.value = map['isCurrencyDecimal'];
      }
      if (map.containsKey('allowSellingBelowStock')) {
        setting.allowSellingBelowStock = map['allowSellingBelowStock'];
      }
      if (map.containsKey('enableTicketReviewWorkflow')) {
        setting.enableTicketReviewWorkflow = map['enableTicketReviewWorkflow'];
        _enableTicketReviewWorkflow.value = map['enableTicketReviewWorkflow'];
        await ProxyService.box.writeBool(
          key: 'ticketReviewWorkflowEnabled',
          value: map['enableTicketReviewWorkflow'] as bool,
        );
      }
      if (map.containsKey('enableSaleExchange')) {
        setting.enableSaleExchange = map['enableSaleExchange'];
        _enableSaleExchange.value = map['enableSaleExchange'];
      }
      if (map.containsKey('showOnlyOwnBranches')) {
        setting.showOnlyOwnBranches = map['showOnlyOwnBranches'];
        _showOnlyOwnBranches.value = map['showOnlyOwnBranches'];
      }
      setting.lastTouched = DateTime.now().toUtc();

      await ProxyService.getStrategy(
        Strategy.capella,
      ).patchSettings(setting: setting);
      return true;
    } else {
      Setting newSetting = Setting(
        email: map['email'] ?? '',
        userId: userId,
        hasPin: map['hasPin'] ?? false,
        adminPin: map['adminPin'],
        isAdminPinEnabled: map['isAdminPinEnabled'] ?? false,
        type: map['type'] ?? '',
        businessId: businessId,
        attendnaceDocCreated: map['attendnaceDocCreated'] ?? false,
        sendDailyReport: map['sendDailyReport'] ?? false,
        openReceiptFileOSaleComplete:
            map['openReceiptFileOSaleComplete'] ?? false,
        autoPrint: map['autoPrint'] ?? false,
        isAttendanceEnabled: map['isAttendanceEnabled'] ?? false,
        enablePriceQuantityAdjustment:
            map['enablePriceQuantityAdjustment'] ?? false,
        isCurrencyDecimal: map['isCurrencyDecimal'] ?? false,
        allowSellingBelowStock: map['allowSellingBelowStock'] ?? false,
        enableTicketReviewWorkflow: map['enableTicketReviewWorkflow'] ?? false,
        enableSaleExchange: map['enableSaleExchange'] ?? false,
        showOnlyOwnBranches: map['showOnlyOwnBranches'],
        lastTouched: DateTime.now().toUtc(),
      );
      if (map.containsKey('enableSaleExchange')) {
        _enableSaleExchange.value = map['enableSaleExchange'] as bool;
      }
      if (map.containsKey('showOnlyOwnBranches')) {
        _showOnlyOwnBranches.value = map['showOnlyOwnBranches'] as bool;
      }

      if (map.containsKey('enableTicketReviewWorkflow')) {
        _enableTicketReviewWorkflow.value =
            map['enableTicketReviewWorkflow'] as bool;
        await ProxyService.box.writeBool(
          key: 'ticketReviewWorkflowEnabled',
          value: map['enableTicketReviewWorkflow'] as bool,
        );
      }

      await ProxyService.getStrategy(
        Strategy.capella,
      ).patchSettings(setting: newSetting);
      return true;
    }
  }

  Future<Setting?> settings() async {
    return ProxyService.getStrategy(
      Strategy.capella,
    ).getSetting(businessId: ProxyService.box.getBusinessId() ?? "");
  }

  Future<bool> isAllowSellingBelowStock() async {
    final s = await settings();
    return s?.allowSellingBelowStock == true;
  }

  Future<bool> isDailyReportEnabled() async {
    Setting? setting = await settings();
    if (setting != null) {
      return Future.value(setting.sendDailyReport == true);
    } else {
      return Future.value(false);
    }
  }

  Future<bool> enabledPrint() async {
    Setting? setting = await settings();
    if (setting != null) {
      return Future.value(setting.autoPrint == true);
    } else {
      return Future.value(false);
    }
  }

  void enablePrint({required bool bool}) async {
    await updateSettings(map: {'autoPrint': bool});
  }

  void getEnableReportToggleState() async {
    Setting? setting = await settings();
    if (setting != null) {
      _sendDailReport.value = setting.sendDailyReport == null
          ? false
          : setting.sendDailyReport!;
    }
  }

  void getEnableAttendanceToggleState() async {
    Setting? setting = await settings();
    if (setting != null) {
      _isAttendanceEnabled.value = setting.isAttendanceEnabled == null
          ? false
          : setting.isAttendanceEnabled!;
    }
  }

  void toggleAttendanceSetting() async {
    Setting? setting = await settings();
    if (setting != null) {
      _isAttendanceEnabled.value = !(setting.isAttendanceEnabled ?? false);

      await updateSettings(
        map: {
          'isAttendanceEnabled': _isAttendanceEnabled.value,
          'businessId': setting.businessId,
        },
      );
      notifyListeners();
    }
  }

  void toggleDailyReportSetting() async {
    Setting? setting = await settings();
    if (setting != null) {
      _sendDailReport.value = !(setting.sendDailyReport ?? false);

      await updateSettings(
        map: {
          'sendDailyReport': _sendDailReport.value,
          'businessId': setting.businessId,
        },
      );
      notifyListeners();
    }
  }

  Future<Function?> enableAttendance({
    required bool bool,
    required Function callback,
  }) async {
    Setting? setting = await settings();
    if (setting != null) {
      // String businessId = ProxyService.box.getBusinessId()!;
      // await ProxyService.strategy
      //     .enableAttendance(businessId: businessId, email: setting.email!);
      return callback(true);
    } else {
      return callback(false);
    }
  }

  void getAdminPinToggleState() async {
    Setting? setting = await settings();
    if (setting != null) {
      _isAdminPinEnabled.value = setting.isAdminPinEnabled ?? false;
    }
  }

  /// Syncs toggle fields from persisted [Setting] so they survive app restarts.
  /// In-memory getters (e.g. [isAdminPinEnabled]) default false until this runs.
  Future<void> hydrateToggleStatesFromSettings() async {
    final businessId = ProxyService.box.getBusinessId();
    if (businessId == null || businessId.isEmpty) return;

    final setting = await ProxyService.getStrategy(
      Strategy.capella,
    ).getSetting(businessId: businessId);
    if (setting == null) return;

    _isAdminPinEnabled.value = setting.isAdminPinEnabled ?? false;
    _sendDailReport.value = setting.sendDailyReport == null
        ? false
        : setting.sendDailyReport!;
    _isAttendanceEnabled.value = setting.isAttendanceEnabled == null
        ? false
        : setting.isAttendanceEnabled!;
    _enablePriceQuantityAdjustment.value =
        setting.enablePriceQuantityAdjustment ?? false;
    _isCurrencyDecimal.value = setting.isCurrencyDecimal ?? false;
    _enableTicketReviewWorkflow.value =
        setting.enableTicketReviewWorkflow ?? false;
    _enableSaleExchange.value = setting.enableSaleExchange ?? false;
    _showOnlyOwnBranches.value = setting.showOnlyOwnBranches ?? true;
    // Payment-finalization call sites (`_transaction.dart`,
    // `previewCart.dart`) read this synchronously mid-payment-flow via the
    // box cache rather than awaiting `settings()`.
    await ProxyService.box.writeBool(
      key: 'ticketReviewWorkflowEnabled',
      value: _enableTicketReviewWorkflow.value,
    );
    notifyListeners();
  }

  void getPriceQuantityAdjustmentToggleState() async {
    Setting? setting = await settings();
    if (setting != null) {
      _enablePriceQuantityAdjustment.value =
          setting.enablePriceQuantityAdjustment ?? false;
    }
  }

  void getCurrencyDecimalToggleState() async {
    Setting? setting = await settings();
    if (setting != null) {
      _isCurrencyDecimal.value = setting.isCurrencyDecimal ?? false;
    }
  }

  Future<void> togglePriceQuantityAdjustment({
    required bool enabled,
    required String businessId,
  }) async {
    await updateSettings(
      map: {'enablePriceQuantityAdjustment': enabled, 'businessId': businessId},
    );
    _enablePriceQuantityAdjustment.value = enabled;
    notifyListeners();
  }

  Future<void> toggleCurrencyDecimal({
    required bool enabled,
    required String businessId,
  }) async {
    await updateSettings(
      map: {'isCurrencyDecimal': enabled, 'businessId': businessId},
    );
    _isCurrencyDecimal.value = enabled;
    notifyListeners();
  }

  Future<void> toggleTicketReviewWorkflow({
    required bool enabled,
    required String businessId,
  }) async {
    // Apply locally first so Pay / Send-for-Review labels and payment paths
    // update immediately (they listen to / read SettingsService).
    _enableTicketReviewWorkflow.value = enabled;
    await ProxyService.box.writeBool(
      key: 'ticketReviewWorkflowEnabled',
      value: enabled,
    );
    notifyListeners();
    await updateSettings(
      map: {'enableTicketReviewWorkflow': enabled, 'businessId': businessId},
    );
  }

  Future<void> toggleSaleExchange({
    required bool enabled,
    required String businessId,
  }) async {
    _enableSaleExchange.value = enabled;
    notifyListeners();
    await updateSettings(
      map: {'enableSaleExchange': enabled, 'businessId': businessId},
    );
  }

  Future<void> toggleShowOnlyOwnBranches({
    required bool enabled,
    required String businessId,
  }) async {
    final previous = _showOnlyOwnBranches.value;
    _showOnlyOwnBranches.value = enabled;
    notifyListeners();
    var saved = false;
    try {
      saved = await updateSettings(
        map: {'showOnlyOwnBranches': enabled, 'businessId': businessId},
      );
    } catch (_) {
      saved = false;
    }
    if (!saved) {
      // Nothing was stored: put the switch back rather than let it lie until
      // the next hydrate resets it.
      _showOnlyOwnBranches.value = previous;
      notifyListeners();
      throw StateError('Could not save the branch visibility setting');
    }
  }

  Future<void> setAdminPin({
    required String pin,
    required String businessId,
  }) async {
    final saved = await updateSettings(
      map: {
        'adminPin': pin,
        'isAdminPinEnabled': true,
        'businessId': businessId,
      },
    );
    // No signed-in user or business: nothing was written, so say so.
    if (!saved) throw StateError('Admin PIN was not saved');
    _isAdminPinEnabled.value = true;
    notifyListeners();
  }

  Future<void> toggleAdminPin({
    required bool enabled,
    required String businessId,
  }) async {
    await updateSettings(
      map: {'isAdminPinEnabled': enabled, 'businessId': businessId},
    );
    _isAdminPinEnabled.value = enabled;
    notifyListeners();
  }

  SettingsService() {
    listenToReactiveValues([
      _sendDailReport,
      _enablePrinter,
      themeMode,
      _isAdminPinEnabled,
      _enablePriceQuantityAdjustment,
      _isCurrencyDecimal,
      _enableTicketReviewWorkflow,
      _enableSaleExchange,
      _showOnlyOwnBranches,
    ]);
  }
}
