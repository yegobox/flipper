import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/isolateHandelr.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:flipper_models/delegation/delegation_job.dart';
import 'package:flipper_models/delegation/delegation_job_store.dart';
import 'package:flipper_models/sync/utils/rra_resume_sweep.dart';
import 'package:flipper_services/desktop_device_registration.dart';
import 'package:flipper_services/delegated_receipt.dart';
import 'package:flipper_models/delegation/printer_station.dart';
import 'package:flipper_services/delegation_receiver.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/printer_station_announcer.dart';
import 'package:flipper_services/printers/unattended_receipt_printer.dart';
import 'package:flipper_services/drive_service.dart';
import 'package:flipper_services/log_service.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_web/core/local_mode/local_mode.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/firebase_messaging.dart';
import 'package:flipper_services/event_bus.dart';
import 'package:supabase_flutter/supabase_flutter.dart' hide LocalStorage;
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:flutter/foundation.dart' hide Category;
// ignore_for_file: invalid_use_of_visible_for_testing_member

import 'package:ditto_live/ditto_live.dart';
import 'package:permission_handler/permission_handler.dart';

/// A service class that manages scheduled tasks and periodic operations for the Flipper app.
///
/// This service handles data synchronization, device publishing, and other periodic operations
/// that need to run in the background to keep the app's data up-to-date.
class CronService {
  /// Google Drive service instance for file operations
  final GoogleDrive drive = GoogleDrive();

  /// Flag to track if initial data pull has been completed
  bool _doneInitializingDataPull = false;

  /// List to keep track of active timers for proper cleanup
  final List<Timer> _activeTimers = [];

  /// Whether an exclusive cron task is currently running.
  /// Only one DB-touching task can execute at a time; others are skipped.
  bool _cronTaskRunning = false;

  /// Branch and device whose delegated receipts are being received.
  String? _delegationMonitoring;

  /// The Ditto [_delegationMonitoring] listens on: a login opens another one.
  Object? _delegationDitto;
  bool _checkingDelegation = false;

  /// Taking another id. Nothing may be received under the old one meanwhile.
  bool _leavingId = false;

  /// Constants for timer durations
  static const int _isolateMessageSeconds = 40;

  /// Runs [task] only if no other exclusive cron task is active.
  /// If another task is running, this invocation is silently skipped
  /// so that periodic timers never queue up work.
  Future<void> _runExclusiveTask(
    String name,
    Future<void> Function() task,
  ) async {
    if (_cronTaskRunning) {
      talker.debug("Skipping '$name': another cron task is running");
      return;
    }
    _cronTaskRunning = true;
    try {
      await task();
    } catch (e, stackTrace) {
      talker.error("Cron task '$name' failed: $e", stackTrace);
    } finally {
      _cronTaskRunning = false;
    }
  }

  /// Schedules various tasks and timers to handle data synchronization, device publishing,
  /// and other periodic operations.
  ///
  /// This method sets up the following scheduled tasks:
  /// - Initializes Firebase messaging and subscribes to business notifications
  /// - Periodically pulls data from Realm
  /// - Periodically pushes data to the server
  /// - Periodically synchronizes Firestore data
  /// - Periodically pulls data from the server
  /// - Periodically attempts to publish the device to the server
  Future<void> schedule() async {
    try {
      await ProxyService.strategy.businesses(
        userId: ProxyService.box.getUserId() ?? "",
        fetchOnline: true,
      );
      await _initializeData();
      await _configureServices();
      await _setupConnectivity();
      await _setupFirebaseMessaging();

      // Start periodic timers only after every initialization step has
      // finished so that background timers never compete with init work.
      _setupPeriodicTasks();

      talker.info("CronService: All scheduled tasks initialized successfully");
    } catch (e, stackTrace) {
      talker.error("CronService initialization failed: $e", stackTrace);
      // Attempt recovery by at least setting up essential services
      _setupEssentialServices();
    }
  }

  bool get isMobileDevice {
    return Platform.isAndroid || Platform.isIOS;
  }

  /// A test has no open Ditto, and answers for it.
  @visibleForTesting
  bool get dittoReady => ProxyService.ditto.isReady();
  @visibleForTesting
  Object? get openDitto => ProxyService.ditto.dittoInstance;

  /// Polls for this device's own stable id. Desktop self-registration
  /// (which sets it) runs later in the login flow than this cron setup, so
  /// give it a bounded window to finish before giving up for this session.
  Future<String?> _waitForThisDeviceId({
    int maxAttempts = 10,
    Duration retryDelay = const Duration(seconds: 3),
  }) async {
    for (var attempt = 0; attempt < maxAttempts; attempt++) {
      final deviceId = ProxyService.box.getThisDeviceId();
      if (deviceId != null) return deviceId;
      await Future.delayed(retryDelay);
    }
    return ProxyService.box.getThisDeviceId();
  }

  /// Registers Ditto subscriptions and starts processing delegated receipts.
  ///
  /// Safe to call multiple times (e.g. after [AppService.appInit] or desktop
  /// device self-registration). Idempotent when already monitoring the same
  /// device on the current branch.
  Future<void> setupDelegationMonitoringIfNeeded() async {
    if (isMobileDevice) return;

    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) {
      talker.warning('Skipping delegation monitoring: Branch ID is null.');
      return;
    }

    if (!dittoReady) {
      talker.warning('Skipping delegation monitoring: Ditto is not ready yet.');
      return;
    }

    if (_leavingId) {
      // [leaveSharedId] starts it, under the new id. Noted before the wait
      // below, or this could undo a [dispose] that comes during it.
      _delegationMonitoring ??= '';
      return;
    }

    final deviceId = await _waitForThisDeviceId(
      maxAttempts: 5,
      retryDelay: const Duration(seconds: 1),
    );
    if (deviceId == null) {
      talker.warning(
        'Skipping delegation monitoring: this device did not finish '
        'registering for branch $branchId.',
      );
      return;
    }

    if (_leavingId) return;

    // Per branch too: after a branch switch the jobs to watch are others.
    final monitoring = '$branchId/$deviceId';
    final ditto = openDitto;
    if (_delegationMonitoring == monitoring &&
        identical(_delegationDitto, ditto)) {
      return;
    }

    try {
      talker.info(
        '[delegation-cron] setupDelegationMonitoringIfNeeded params: '
        'branchId=$branchId '
        'thisDeviceId(onDeviceId)=$deviceId '
        'selectedDelegationDeviceId(setting)=${ProxyService.box.selectedDelegationDeviceId()} '
        'dittoReady=$dittoReady '
        'dittoDeviceName=${ProxyService.ditto.dittoInstance?.deviceName} '
        'status=delegated '
        'compare SQL: SELECT * FROM transaction_delegations WHERE branchId = '
        "'$branchId' AND status = 'delegated' AND selectedDelegationDeviceId = '$deviceId'",
      );

      _delegationMonitoring = monitoring;
      _delegationDitto = ditto;
      await _delegationReceiver.listen(branchId: branchId, deviceId: deviceId);
      // Another branch, or a logout, may have come in between.
      if (_delegationMonitoring == monitoring &&
          identical(_delegationDitto, ditto) &&
          !_leavingId &&
          // Nobody else can hear it in local mode.
          !LocalMode.isOn) {
        _stationAnnouncer.start(branchId: branchId, deviceId: deviceId);
      }
    } catch (e, stackTrace) {
      // Not listening, but [followDelegationBranch] tries again.
      _delegationMonitoring = '';
      talker.error('Failed to setup delegation monitoring: $e', stackTrace);
    }
  }

  /// Follows a branch switch or a new login. Many places change the branch, so
  /// this looks for the change instead of being told.
  @visibleForTesting
  Future<void> followDelegationBranch() async {
    final monitoring = _delegationMonitoring;
    if (monitoring == null || _checkingDelegation || !dittoReady) return;
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) return;
    if (monitoring.startsWith('$branchId/') &&
        identical(_delegationDitto, openDitto)) {
      return;
    }
    _checkingDelegation = true;
    try {
      await setupDelegationMonitoringIfNeeded();
    } finally {
      _checkingDelegation = false;
    }
  }

  /// Lets the screen say how another till's receipt went, naming that till.
  Future<void> _tellDelegationFinished(
    DelegationJob job,
    DelegationStep step,
  ) async {
    String? from;
    try {
      final tills = await getIt<SyncStrategy>(instanceName: 'strategy')
          .getStrategy(Strategy.capella)
          .getDevicesByBranch(branchId: job.branchId!);
      from = tills
          .where((till) => till.id == job.doc['sentFrom'])
          .firstOrNull
          ?.displayLabel;
    } catch (e, s) {
      talker.warning('[delegation] ${job.key}: sender not looked up: $e', s);
    }
    EventBus().fire(
      DelegationFinishedEvent(
        jobId: job.id,
        step: step,
        from: from,
        reason: job.doc['errorMessage'] as String?,
      ),
    );
  }

  /// Signs and prints other tills' receipts, one at a time.
  late final DelegationReceiver _delegationReceiver = buildReceiver();

  /// Tells the other tills this computer can print for them.
  late final PrinterStationAnnouncer _stationAnnouncer = buildAnnouncer();

  /// Leaves this computer's id to the other one that uses it. Not in the middle
  /// of a receipt; the announcer asks again a minute later.
  @visibleForTesting
  Future<void> leaveSharedId() async {
    if (_leavingId || !_delegationReceiver.canLeave) return;
    // Before the switch, so no receipt starts under the id it is leaving. The
    // switch can wait behind another registration, while the branch changes.
    _leavingId = true;
    try {
      await _delegationReceiver.stop();
      await DesktopDeviceRegistration().takeNewId();
    } finally {
      _leavingId = false;
    }
    // Disposed meanwhile.
    if (_delegationMonitoring == null) return;
    _delegationMonitoring = '';
    await setupDelegationMonitoringIfNeeded();
  }

  @visibleForTesting
  PrinterStationAnnouncer buildAnnouncer() {
    final box = getIt<LocalStorage>();
    return PrinterStationAnnouncer(
      announce: PrinterStationStore(() => openDitto as Ditto?).announce,
      printer: UnattendedReceiptPrinter(
        defaultPrinterName: () => box.readString(key: 'defaultPrinter'),
      ).expectedPrinter,
      onSharedId: leaveSharedId,
    );
  }

  @visibleForTesting
  DelegationReceiver buildReceiver() => buildDelegationReceiver(
    box: ProxyService.box,
    capella: ProxyService.getStrategy(Strategy.capella),
    store: DittoDelegationJobStore(() => ProxyService.ditto.dittoInstance),
    notify: _tellDelegationFinished,
    // Supabase's copy. Ditto already has it, with its steps.
    mirror: (delegation) => repository.upsert<TransactionDelegation>(
      delegation,
      skipDittoSync: true,
    ),
  );

  /// Initializes data by hydrating from remote if queue is empty
  Future<void> _initializeData() async {
    final platform = Ditto.currentPlatform;
    if (platform case SupportedPlatform.android || SupportedPlatform.ios) {
      final logService = LogService();
      // Request all necessary permissions
      [
        Permission.bluetoothConnect,
        Permission.bluetoothAdvertise,
        Permission.nearbyWifiDevices,
        Permission.bluetoothScan,
      ].request().then((statuses) async {
        // Check if location permission was granted (especially important for Android)
        if (platform == SupportedPlatform.android) {
          // Check all requested permissions
          final allPermissions = [
            Permission.bluetoothConnect,
            Permission.bluetoothAdvertise,
            Permission.nearbyWifiDevices,
            Permission.bluetoothScan,
          ];

          bool allPermissionsGranted = true;
          List<String> deniedPermissions = [];

          for (var permission in allPermissions) {
            final status = await permission.status;
            if (status != PermissionStatus.granted) {
              allPermissionsGranted = false;
              deniedPermissions.add(permission.toString());
            }
          }

          if (!allPermissionsGranted) {
            debugPrint(
              '⚠️ Some permissions not granted. Ditto sync may not work properly on Android. Denied: ${deniedPermissions.join(", ")}',
            );
            debugPrint(
              'Please ensure all requested permissions are granted for proper sync functionality.',
            );

            if (ProxyService.box.getUserLoggingEnabled() ?? false) {
              await logService.logException(
                'Some permissions not granted: ${deniedPermissions.join(", ")}',
                type: 'cron_service',
                tags: {
                  'userId':
                      ProxyService.box.getUserId()?.toString() ?? 'unknown',
                  'method': 'cron_service',
                  'platform': platform.toString(),
                  'denied_permissions': deniedPermissions.join(", "),
                },
              );
            }
          } else {
            debugPrint(
              '✅ All required permissions granted for Ditto sync on Android.',
            );
            if (ProxyService.box.getUserLoggingEnabled() ?? false) {
              await logService.logException(
                'All permissions granted',
                type: 'cron_service',
                tags: {
                  'userId':
                      ProxyService.box.getUserId()?.toString() ?? 'unknown',
                  'method': 'cron_service',
                  'platform': platform.toString(),
                  'all_permissions_granted': 'true',
                },
              );
            }
          }
        }
      });
    }

    // Listen for delegated transactions from mobile devices
    /// the script should run on desktop apps only
    await setupDelegationMonitoringIfNeeded();
    // get counters touch them

    try {
      if (ProxyService.box.getBranchId() != null) {
        List<Counter> counters = await ProxyService.strategy.getCounters(
          branchId: ProxyService.box.getBranchId()!,
          fetchRemote: false,
        );
        // Batch update counters in a single transaction to avoid DB locks
        final now = DateTime.now();
        for (final counter in counters) {
          counter.lastTouched = now;
        }
        // Removing sqliteProvider.transaction wrapper to avoid deadlocks
        for (final counter in counters) {
          await repository.upsert(counter, skipDittoSync: true);
        }
      }
      final uri = await ProxyService.box.getServerUrl();
      if (LocalMode.isOn) {
        talker.info('Skipping getUniversalProducts: no EBM in local mode');
      } else if (uri != null && uri.isNotEmpty) {
        await ProxyService.http.getUniversalProducts(
          Uri.parse('${uri}itemClass/selectItemsClass'),
          headers: {"Content-Type": "application/json"},
          body: jsonEncode({
            "tin": "999909695",
            "bhfId": "00",
            "lastReqDt": "20190523000000",
          }),
        );
      } else {
        talker.warning(
          'Skipping getUniversalProducts: server URL is not configured',
        );
      }
      final branchId = ProxyService.box.getBranchId();
      if (branchId == null) {
        talker.error("Cannot hydrate data: Branch ID is null");
        return;
      }

      await ProxyService.strategy.ebm(branchId: branchId, fetchRemote: true);
      final queueLength = await ProxyService.strategy.queueLength();

      await ProxyService.tax.taxConfigs(branchId: branchId);

      final activeBranch = await ProxyService.strategy.activeBranch(
        branchId: ProxyService.box.getBranchId()!,
      );
      await ProxyService.strategy.hydrateDate(branchId: activeBranch.id);

      await ProxyService.strategy.access(
        userId: ProxyService.box.getUserId()!,
        fetchRemote: true,
      );

      try {
        await ProxyService.strategy.deleteTenantsWithNullPin(
          businessId: ProxyService.box.getBusinessId(),
        );
      } catch (e) {
        talker.error('Failed to delete tenants with null pin: $e');
      }

      await ProxyService.strategy.hydrateCodes(branchId: branchId);
      // Registers Ditto cloud pull for `sars` + hydrates SQLite mirror (Brick).
      await ProxyService.strategy.hydrateSars(branchId: branchId);
      // Clears duplicate `products` documents left by writes that predate
      // Product.toJson setting `_id`. No-op once the collection is canonical,
      // and it swallows its own errors — boot must not depend on it.
      await ProxyService.strategy.reconcileProductDocuments(branchId: branchId);
      if (queueLength == 0) {
        talker.warning("Empty queue detected, hydrating data from remote");
        final businessId = ProxyService.box.getBusinessId()!;
        talker.info("Hydrating data for businessId: $businessId");

        /// end of work around
        // Hydrate essential data
        try {
          // Skip fetchNotices when the server URL is unset, or on mobile with a
          // localhost URI. Force-unwrapping `uri` here crashed hydration when
          // the server URL was not yet configured.
          if (uri == null || uri.isEmpty) {
            talker.info("Skipping fetchNotices: server URL is not configured");
          } else if (isMobileDevice && uri.contains('localhost')) {
            talker.info(
              "Skipping fetchNotices on mobile device with localhost URI",
            );
          } else {
            await ProxyService.tax.fetchNotices(URI: uri);
          }
        } catch (e) {
          talker.error("Error hydrating initial data: $e");
        }
      }

      // Initialize isolate for background processing
      await ProxyService.strategy.spawnIsolate(IsolateHandler.handler);
    } catch (e, stackTrace) {
      talker.error("Data initialization failed: $e", stackTrace);
      rethrow;
    }
  }

  /// Sets up all periodic tasks with appropriate error handling.
  ///
  /// Periodic DB work: **legacy** MoMo auto-complete runs on a timer for rows
  /// still in [WAITING_MOMO_COMPLETE] from older app builds. New Cash Book
  /// MoMo/Airtel flows complete immediately in the UI; this timer is only a
  /// safety net. Other former crons (transaction refresh, analytics, sales sync,
  /// asset download) are disabled to avoid [_cronTaskRunning] contention and
  /// SQLite lock warnings.
  void _setupPeriodicTasks() {
    // Isolate heartbeat – lightweight send, no DB work, runs independently
    _activeTimers.add(
      Timer.periodic(Duration(seconds: _isolateMessageSeconds), (_) {
        if (ProxyService.strategy.sendPort != null) {
          try {
            ProxyService.strategy.sendMessageToIsolate();
          } catch (e, stackTrace) {
            talker.error("Failed to send message to isolate: $e", stackTrace);
          }
        }
      }),
    );

    _activeTimers.add(
      Timer.periodic(
        const Duration(seconds: 10),
        (_) => unawaited(followDelegationBranch()),
      ),
    );

    _activeTimers.add(
      Timer.periodic(const Duration(minutes: 5), (_) {
        _runExclusiveTask('momoAutoComplete', _autoCompleteMomoTransactions);
      }),
    );

    _startRraResumeSweep();
  }

  /// RRA registrations left half way: 30 s after first paint, then every
  /// 15 min. Not exclusive: a silent RRA must not starve MoMo. A second
  /// call does nothing.
  void _startRraResumeSweep() =>
      RraResumeSweepSchedule.start(keep: _activeTimers.add);

  @visibleForTesting
  void debugSetupPeriodicTasks() => _setupPeriodicTasks();

  /// Configures essential services for the app
  Future<void> _configureServices() async {
    try {
      // Clear any custom phone number for payment
      ProxyService.box.remove(key: "customPhoneNumberForPayment");

      // Start replicator
      ProxyService.strategy.startReplicator();

      // The app runs on Ditto/Capella only — there is no strategy to pick.
      ProxyService.strategy.whoAmI();

      // Get payment plan
      // Local mode has no plan. Offline this read throws, and the rethrow below
      // would abort the rest of [schedule].
      final businessId = ProxyService.box.getBusinessId();
      if (LocalMode.isOn) {
        talker.info('Skipping payment plan fetch: local mode');
      } else if (businessId != null) {
        await ProxyService.strategy.getPaymentPlan(businessId: businessId);
      } else {
        talker.warning("Skipping payment plan fetch: Business ID is null");
      }

      // Reset ordering state
      ProxyService.box.writeBool(key: 'isOrdering', value: false);

      // Handle force upsert if needed
      if (ProxyService.box.forceUPSERT()) {
        ProxyService.strategy.startReplicator();
      }
    } catch (e, stackTrace) {
      talker.error("Service configuration failed: $e", stackTrace);
      rethrow;
    }
  }

  /// Sets up connectivity-dependent operations
  Future<void> _setupConnectivity() async {
    try {
      List<ConnectivityResult> results = await Connectivity()
          .checkConnectivity();
      bool hasConnectivity = results.any(
        (result) => result != ConnectivityResult.none,
      );

      if (hasConnectivity) {
        // Handle Firebase login if needed
        if (!isTestEnvironment() && FirebaseAuth.instance.currentUser == null) {
          try {
            await ProxyService.strategy.firebaseLogin();
          } catch (e) {
            talker.error("Firebase login failed: $e");
          }
        }

        talker.info("Connectivity check completed: $_doneInitializingDataPull");

        if (!_doneInitializingDataPull) {
          talker.warning("Starting initial data pull");
          _doneInitializingDataPull = true;
        }
      } else {
        talker.warning("No connectivity detected, skipping online operations");
      }
    } catch (e, stackTrace) {
      talker.error("Connectivity setup failed: $e", stackTrace);
    }
  }

  /// Sets up essential services in case of initialization failure
  void _setupEssentialServices() {
    // It needs none of the failed init and checks EBM on each run, so it
    // finishes registrations once the till is back online.
    _startRraResumeSweep();
    try {
      ProxyService.box.writeBool(key: 'isOrdering', value: false);
      ProxyService.strategy.startReplicator();
      talker.warning("Essential services initialized in recovery mode");
    } catch (e) {
      talker.error("Essential services initialization failed: $e");
    }
  }

  /// Sets up Firebase messaging for notifications
  Future<void> _setupFirebaseMessaging() async {
    // Local mode: no push registration, and no device token on the server.
    if (LocalMode.isOn) return;
    try {
      Business? business = await ProxyService.strategy.getBusiness(
        businessId: ProxyService.box.getBusinessId()!,
      );
      if (business == null) {
        talker.warning("Skipping Firebase messaging setup: Business is null");
        return;
      }

      // Android + iOS (macOS/Windows skip FCM).
      if (!Platform.isWindows && !isMacOs) {
        try {
          final messaging = FirebaseMessagingService();
          await messaging
              .initializeFirebaseMessagingAndSubscribeToBusinessNotifications();

          final token = await FirebaseMessaging.instance.getToken();
          if (token != null) {
            business.deviceToken = token;
            final businessId = business.id;
            if (businessId.isNotEmpty) {
              await Supabase.instance.client
                  .from('businesses')
                  .update({'device_token': token})
                  .eq('id', businessId);
            }
            talker.info('Firebase messaging token registered');
          } else {
            talker.warning('Failed to get Firebase messaging token');
          }
        } catch (e) {
          talker.error('Firebase messaging setup failed: $e');
        }
      }
    } catch (e, stackTrace) {
      talker.error("Firebase messaging initialization failed: $e", stackTrace);
    }
  }

  /// Disposes all active timers and stream subscriptions
  void dispose() {
    // Cancel all timers
    for (final timer in _activeTimers) {
      timer.cancel();
    }
    _activeTimers.clear();

    // Cancel delegation stream subscription
    if (_delegationMonitoring != null) {
      unawaited(_delegationReceiver.stop());
      _stationAnnouncer.stop();
    }
    _delegationMonitoring = null;

    talker.info("CronService disposed");
  }

  /// Checks if running in a test environment
  bool isTestEnvironment() {
    return const bool.fromEnvironment('FLUTTER_TEST_ENV') == true;
  }

  /// Converts camelCase to snake_case
  static String camelToSnakeCase(String input) {
    if (input.isEmpty) {
      return input;
    }

    return input.replaceAllMapped(
      RegExp(r'([A-Z])'),
      (Match match) => '_${match.group(1)!.toLowerCase()}',
    );
  }

  /// Platform detection helpers
  bool get isMacOs => defaultTargetPlatform == TargetPlatform.macOS;
  bool get isIos => defaultTargetPlatform == TargetPlatform.iOS;

  /// Legacy: auto-completes MoMo transactions stuck in [WAITING_MOMO_COMPLETE]
  /// long enough. New saves use [COMPLETE] immediately; this clears backlog only.
  /// Concurrency is already guarded by [_runExclusiveTask].
  Future<void> _autoCompleteMomoTransactions() async {
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) {
      talker.warning("Skipping MoMo auto-complete: Branch ID is null");
      return;
    }

    final momoTransactions = await ProxyService.getStrategy(Strategy.capella)
        .transactions(
          branchId: branchId,
          status: WAITING_MOMO_COMPLETE,
          isExpense: null,
          skipOriginalTransactionCheck: true,
          includeZeroSubTotal: true,
        );

    if (momoTransactions.isEmpty) {
      talker.debug("No MoMo transactions waiting for completion");
      return;
    }

    final now = DateTime.now();
    final transactionsToComplete = momoTransactions
        .where((transaction) {
          if (transaction.createdAt == null) return false;
          return now.difference(transaction.createdAt!).inMinutes >= 1;
        })
        .take(2)
        .toList();

    if (transactionsToComplete.isEmpty) return;

    talker.info(
      "Auto-completing ${transactionsToComplete.length} MoMo transaction(s)",
    );

    for (final transaction in transactionsToComplete) {
      try {
        await ProxyService.getStrategy(Strategy.capella).updateTransaction(
          transaction: transaction,
          status: COMPLETE,
          subTotal: transaction.subTotal ?? transaction.cashReceived ?? 0,
        );
      } catch (e) {
        talker.error(
          "Failed to auto-complete transaction ${transaction.id}: $e",
        );
      }
    }
  }
}
