import 'dart:async';
import 'dart:convert';
import 'dart:io';
// import 'package:flipper_services/proxy.dart';
import 'package:flipper_web/services/ditto_service.dart';
import 'package:path/path.dart' as path;
import 'package:supabase_models/brick/databasePath.dart';
import 'package:supabase_models/brick/repository/legacy_preferences_migration.dart';
import 'package:supabase_models/brick/repository/sent_job_zone.dart';
import 'package:supabase_models/brick/repository/session_prefs_keys.dart';
import 'package:supabase_models/brick/repository/storage.dart';
// ignore: depend_on_referenced_packages
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/foundation.dart' show kIsWeb, visibleForTesting;
import 'package:flipper_services/constants.dart';
import 'package:flipper_services/payment_methods.dart';

/// Local-only Ditto collection for app preferences. Do not register sync
/// subscriptions for this collection (device-local; may contain secrets).
const String _kDittoPrefsCollection = 'flipper_local_prefs';
const String _kDittoPrefsDocId = 'singleton';

/// Current version of the preferences file format
/// Increment this when making breaking changes to the preferences structure
const int _kPreferencesVersion = dbVersion;
const String _kPreferencesKey = 'flipper_preferences';
const String _kPreferencesBackupKey = 'flipper_preferences_backup';

/// [LocalStorage] backed by an in-memory map with durable persistence:
/// - **Native:** Ditto local collection `flipper_local_prefs` (after
///   [attachDittoPersistence]) plus JSON file fallback (bootstrap and when Ditto
///   is unavailable). Do not register Ditto sync subscriptions for that collection.
/// - **Web:** `SharedPreferences` JSON blob.
class SharedPreferenceStorage implements LocalStorage {
  // The in-memory cache of preferences
  Map<String, dynamic> _cache = {};

  /// Prevent concurrent `attachDittoPersistence()` calls from racing.
  ///
  /// `attachDittoPersistence()` reads/writes the Ditto-backed prefs doc.
  /// If multiple app flows (e.g. startup + drawer background sync) call this
  /// at the same time, Ditto's local persistence can surface SQLite
  /// "database is locked"/"busy" errors.
  static Future<void>? _attachDittoPersistenceInFlight;

  /// Coalesces background Ditto prefs upserts so a burst of writes (e.g. ~15
  /// during login) does not fire ~15 serial Ditto upserts that contend with
  /// catalog sync on the shared Ditto SQLite store. The local JSON file remains
  /// the synchronous durable store; the Ditto copy (used only for cross-device
  /// restore via [attachDittoPersistence]) is flushed in the background and
  /// always writes the latest `_cache`.
  Future<void>? _dittoFlushInFlight;
  bool _dittoFlushDirty = false;

  // The file path where preferences are stored
  late String _filePath;
  late String _backupFilePath;

  // Set of allowed keys (same as the original implementation)
  static const Set<String> _allowedKeys = {
    // System keys
    '_preferencesVersion',
    'enableTransactionDelegation',
    'delegationMode',
    'branchId',
    'pmtTyCd',
    'businessId',
    'userId',
    'userIdString',
    'userPhone',
    'commissionOnlySession',
    'getCashReceived',
    'getReceiptFileName',
    'needLinkPhoneNumber',
    'getServerUrl',
    'currentOrderId',
    'isProformaMode',
    'isTrainingMode',
    'ticketReviewWorkflowEnabled',
    'isAutoPrintEnabled',
    'isAutoBackupEnabled',
    'transactionId',
    'hasSignedInForAutoBackup',
    'gdID',
    'isAnonymous',
    'bearerToken',
    'getIsTokenRegistered',
    'defaultApp',
    'whatsAppToken',
    'createdAt',
    'id',
    'encryptionKey',
    'authComplete',
    'uid',
    'bhfId',
    'tin',
    'currentSaleCustomerPhoneNumber',
    'getRefundReason',
    'mrc',
    'isPosDefault',
    'isOrdersDefault',
    'version',
    'UToken',
    'itemPerPage',
    'isOrdering',
    'couponCode',
    'discountRate',
    'paymentType',
    'yegoboxLoggedInUserPermission',
    'doneDownloadingAsset',
    'doneMigrateToLocal',
    'forceUPSERT',
    'dbVersion',
    'performBackup',
    'pinLogin',
    'customerName',
    'stopTaxService',
    'enableDebug',
    'switchToCloudSync',
    'useInHouseSyncGateway',
    'customPhoneNumberForPayment',
    'purchaseCode',
    'A4',
    'numberOfPayments',
    'exportAsPdf',
    'getBusinessServerId',
    'getBranchServerId',
    'referralCode',
    'transactionInProgress',
    'stockInOutType',
    'defaultCurrency',
    'userName',
    'lockPatching',
    'last_internet_connection_timestamp',
    'databaseFilename',
    'queueFilename',
    'forceLogout',
    'branchIdString',
    'customerTin',
    'vatEnabled',
    // The branch `vatEnabled` was read for (flipper_models ebm_provider).
    'vatEnabledBranchId',
    'lastZReportDate',
    'receiptLogoBase64',
    'freshSignup',
    'selectedDelegationDeviceId',
    'selectedDelegationDeviceName',
    'thisDeviceId',
    // data-connector API auth. Writes to keys missing from this set are
    // silently dropped, so a token would never persist and every request
    // would re-enrol.
    'dataConnectorDeviceId',
    'dataConnectorInstallId',
    'dataConnectorAccessToken',
    'dataConnectorAccessExpiresAt',
    'dataConnectorRefreshToken',
    'enableAutoAddSearch',
    'whatsAppPhoneNumberId',
    'userLoggingEnabled',
    'defaultLanguage',
    'active_branch_id',
    'currentBranchId',
    'currentBusinessId',
    'branch_switched',
    'last_branch_switch_timestamp',
    'transactionCompleting',
    'from_login',
    'branch_switching',
    'otp',
    'token',
    'pendingCustomerName',
    'pendingCustomerTin',
    'getDefaultApp',
    'sessionClearedAt',
    'background_sync_enabled',
    'pending_digital_receipt_',
    // Bar Mode (branch-synced via Ditto; local cache for sync reads)
    'barModeEnabled',
    'barModeLaunchOnStart',
    'barRequirePin',
    'barFloorFirst',
    'barManagerSettle',
    'barAutoLogout',
    // Hotel Mode (branch-synced via Ditto; local cache for sync reads)
    'hotelModeEnabled',
    'hotelModeLaunchOnStart',
    'hotelAutoPostRoomCharge',
    'hotelManagerCheckout',
    'hotelRequirePin',
    'hotelAutoLogout',
    'hotelCheckOutHour',
    'hotelRoomChargeVariantId',
    'hotelNotifyGuestSms',
    'hotelNotifyGuestEmail',
    'hotelNotifyOnReserve',
    'hotelNotifyOnCheckIn',
    // Branch document branding (stamp on quotations and proformas)
    'docStampEnabled',
    'docStampImageBase64',
    'docStampPlacement',
    'docStampWidthMm',
    'docStampAspectRatio',
    'docStampBranchId',
    'docReceiptPhone',
    'docReceiptEmail',
    'docReceiptMessage',
    // Which service surface THIS device runs. Deliberately never synced: a
    // property runs the front desk on one terminal and the bar on another.
    'deviceServiceMode',
    // Receipt printer and customer (pole) display wired to THIS till. Device
    // hardware, so never synced. Without 'defaultPrinter' here the picked
    // printer was silently dropped and the picker came back on every sale.
    'defaultPrinter',
    'customerDisplayType',
    'customerDisplayPort',
    'customerDisplayBaud',
    // Built-in receipt printer driven with raw ESC/POS (no Windows driver).
    'builtinPrinterTransport',
    'builtinPrinterPath',
    'builtinPrinterBaud',
    'builtinPrinterQrMode',
    // Cash book form defaults: last category per direction + last method.
    'cashbookLastCategoryIn',
    'cashbookLastCategoryOut',
    'cashbookLastPaymentMethod',
    // JSON map branchId → ISO time until which the Android "where is this
    // branch?" prompt stays quiet.
    'branchLocationPromptSnooze',
    // JSON map exchangeId → unfinished item-exchange intent (flipper_dashboard
    // sale_exchange_intent.dart): lets an exchange whose return RRA signed be
    // finished after a restart.
    'saleExchangeIntents',
    // Personal mode (flipper_models/lib/account_mode): modes seen per
    // business, and a personal signup the server has not confirmed yet.
    'accountModes',
    'pendingAccountMode',
    // SKU numbers reserved for this device, per business
    // (flipper_models/lib/sku/sku_service.dart `kSkuBlocksKey`).
    'skuBlocks',
    // Add new preference keys above this line
  };

  static const String _pendingDigitalReceiptPrefix = 'pending_digital_receipt_';
  static const String _mfaTotpSecretPrefix = 'mfa_totp_secret_';

  /// Offline staff roster per business (see flipper_models staff_roster_cache.dart).
  static const String _staffRosterPrefix = 'staff_roster_';

  SharedPreferences? _webPrefs;

  bool get _isFlutterTestEnv =>
      const bool.fromEnvironment('FLUTTER_TEST_ENV', defaultValue: false);

  bool get _dittoPrefsAvailable =>
      !kIsWeb && !_isFlutterTestEnv && DittoService.instance.isReady();

  /// Called after [DittoService] is ready to merge Ditto-backed prefs with
  /// JSON bootstrap and enable Ditto writes. Safe to call multiple times.
  ///
  /// [readDitto] stands in for the Ditto read in tests.
  Future<void> attachDittoPersistence({
    @visibleForTesting Future<Map<String, dynamic>?> Function()? readDitto,
  }) async {
    if (readDitto == null && !_dittoPrefsAvailable) return;

    final inFlight = _attachDittoPersistenceInFlight;
    if (inFlight != null) {
      await inFlight;
      return;
    }

    final operation = () async {
      final dittoMap = await (readDitto ?? _readDittoPayloadMap)();
      // The local side is read after the Ditto read: a write that landed
      // while it was pending (an exchange intent saved just before RRA
      // signs, say) must be merged, not dropped with a stale snapshot.
      final legacy = Map<String, dynamic>.from(_cache);

      if (dittoMap == null || dittoMap.isEmpty) {
        await _writeDittoPayload();
        await _savePreferences();
        return;
      }

      _cache = mergeDittoPreferences(legacy: legacy, dittoMap: dittoMap);

      await _writeDittoPayload();
      await _savePreferences();
    }();

    _attachDittoPersistenceInFlight = operation;
    try {
      await operation;
    } finally {
      // Always clear even if attach fails so later retries are possible.
      if (identical(_attachDittoPersistenceInFlight, operation)) {
        _attachDittoPersistenceInFlight = null;
      }
    }
  }

  static const Set<String> _sessionContextKeys = {
    'branchId',
    'businessId',
    'userId',
    'userIdString',
  };

  /// Millis timestamp of the last [clearSessionKeys]. Used to stop a stale copy
  /// of the preferences — the Ditto payload (see [attachDittoPersistence]) or a
  /// pre-rename `_v<N>.json` file (see [migrateLegacyPreferencesFileIfNeeded]) —
  /// from resurrecting a session that was logged out.
  static const String _kSessionClearedAtKey = kSessionClearedAtKey;

  /// Session-scoped preferences dropped on logout. Defined in
  /// `session_prefs_keys.dart` because the legacy-file migration has to know
  /// the same set to avoid merging a signed-out session back in.
  static const Set<String> _sessionKeys = kSessionPrefKeys;

  @override
  Future<void> clearSessionKeys() async {
    for (final key in _sessionKeys) {
      _cache.remove(key);
    }
    _cache[_kSessionClearedAtKey] = DateTime.now().millisecondsSinceEpoch;

    if (kIsWeb) {
      if (_webPrefs != null) {
        await _webPrefs!.setString(_kPreferencesKey, jsonEncode(_cache));
      }
      _emitModeResets();
      return;
    }

    await _savePreferences();
    // Logout must durably wipe the Ditto prefs copy. The coalesced background
    // flush (see [_scheduleDittoFlush]) can be lost when the app is killed
    // right after signing out, which then resurrects the previous session on
    // the next [attachDittoPersistence] merge — so write it synchronously.
    if (!_isFlutterTestEnv && DittoService.instance.isReady()) {
      try {
        await _writeDittoPayload();
      } catch (e) {
        // dart format off
        print(
            'SharedPreferenceStorage: Ditto session clear failed, JSON cleared: $e');
        // dart format on
      }
    }
    _emitModeResets();
  }

  void _emitModeResets() {
    if (!_proformaModeController.isClosed) _proformaModeController.add(false);
    if (!_trainingModeController.isClosed) _trainingModeController.add(false);
  }

  static String? _nonEmptySessionString(dynamic value) {
    if (value is! String) return null;
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Merges the local JSON prefs ([legacy]) with the Ditto-backed copy
  /// ([dittoMap]) the way [attachDittoPersistence] does. Pure so the
  /// logout-resurrection rules are testable without a Ditto instance.
  static Map<String, dynamic> mergeDittoPreferences({
    required Map<String, dynamic> legacy,
    required Map<String, dynamic> dittoMap,
  }) {
    final lVer = (legacy['_preferencesVersion'] as num?)?.toInt() ?? 0;
    final dVer = (dittoMap['_preferencesVersion'] as num?)?.toInt() ?? 0;
    final lDb = (legacy['dbVersion'] as num?)?.toInt() ?? 0;
    final dDb = (dittoMap['dbVersion'] as num?)?.toInt() ?? 0;

    final legacyWins = lVer > dVer || (lVer == dVer && lDb > dDb);
    final merged = legacyWins
        ? (Map<String, dynamic>.from(dittoMap)..addAll(legacy))
        : (Map<String, dynamic>.from(legacy)..addAll(dittoMap));

    // Ditto merge can reintroduce a previous user's id from flipper_local_prefs.
    // Restore in-memory session identity (API user id + branch/business picks).
    _restoreSessionIdentity(merged, legacy, dittoMap);

    // A logout the Ditto copy never saw must still win: drop every session key
    // the local JSON no longer has, otherwise the signed-out user is silently
    // signed back in on the next launch.
    _dropResurrectedSession(merged, legacy, dittoMap);

    _keepLocalFileOnlyKeys(merged, legacy);

    return merged;
  }

  /// Keys the local JSON file alone decides. The Ditto copy is flushed in the
  /// background, so it can still hold a value the file already dropped; if
  /// the merge took it, a removed item-exchange intent would come back and
  /// keep blocking refunds of a finished exchange.
  ///
  /// The personal-mode keys are here for the same reason: the attach runs a
  /// while after startup, and an older copy of `accountModes` (from before a
  /// switch) used to win the merge and flip a personal account back to the
  /// business app on its own.
  static const Set<String> _localFileOnlyKeys = {
    'saleExchangeIntents',
    'accountModes',
    'pendingAccountMode',
    ..._deviceOnlyKeys,
  };

  /// Keys that belong to this device alone and are never mirrored to Ditto.
  /// `skuBlocks` holds the SKU numbers the server reserved for this device:
  /// a copy on a second device would hand out the same numbers twice.
  static const Set<String> _deviceOnlyKeys = {'skuBlocks'};

  /// Keys whose write must reach disk: a failed file write throws to the
  /// caller instead of being logged. The SKU allocator then hands out no
  /// number, since a cursor that is not on disk would repeat numbers after a
  /// restart.
  static const Set<String> _strictKeys = {'skuBlocks'};

  /// Where the preferences file lives (tests point it at an unwritable path).
  @visibleForTesting
  set debugFilePath(String value) => _filePath = value;

  static void _keepLocalFileOnlyKeys(
    Map<String, dynamic> merged,
    Map<String, dynamic> legacy,
  ) {
    for (final key in _localFileOnlyKeys) {
      if (legacy.containsKey(key)) {
        merged[key] = legacy[key];
      } else {
        merged.remove(key);
      }
    }
  }

  /// Keeps [userId] aligned with `/v2/api/user` `id` after Ditto pref merges.
  static void _restoreSessionIdentity(
    Map<String, dynamic> merged,
    Map<String, dynamic> legacy,
    Map<String, dynamic> dittoMap,
  ) {
    final apiUserId = _nonEmptySessionString(legacy['userIdString']) ??
        _nonEmptySessionString(legacy['userId']) ??
        _nonEmptySessionString(dittoMap['userIdString']) ??
        _nonEmptySessionString(dittoMap['userId']);

    if (apiUserId != null) {
      merged['userId'] = apiUserId;
      merged['userIdString'] = apiUserId;
    }

    for (final k in _sessionContextKeys) {
      if (k == 'userId' || k == 'userIdString') continue;
      final leg = _nonEmptySessionString(legacy[k]);
      if (leg != null) {
        merged[k] = leg;
      }
    }
  }

  /// Undoes session keys the Ditto payload put back after a [clearSessionKeys]
  /// that the Ditto copy is older than.
  static void _dropResurrectedSession(
    Map<String, dynamic> merged,
    Map<String, dynamic> legacy,
    Map<String, dynamic> dittoMap,
  ) {
    final localClearedAt =
        (legacy[_kSessionClearedAtKey] as num?)?.toInt() ?? 0;
    final dittoClearedAt =
        (dittoMap[_kSessionClearedAtKey] as num?)?.toInt() ?? 0;
    if (localClearedAt <= dittoClearedAt) return;

    for (final key in _sessionKeys) {
      if (!legacy.containsKey(key)) {
        merged.remove(key);
      }
    }
    merged[_kSessionClearedAtKey] = localClearedAt;
  }

  Future<Map<String, dynamic>?> _readDittoPayloadMap() async {
    final store = DittoService.instance.store;
    if (store == null) return null;
    try {
      final result = await store.execute(
        'SELECT * FROM $_kDittoPrefsCollection WHERE _id = :id',
        arguments: {'id': _kDittoPrefsDocId},
      );
      if (result.items.isEmpty) return null;
      final doc = Map<String, dynamic>.from(result.items.first.value);
      final payload = doc['payload'];
      if (payload is! String || payload.isEmpty) return null;
      final decoded = jsonDecode(payload);
      if (decoded is! Map) return null;
      return Map<String, dynamic>.from(decoded);
    } catch (e) {
      // Collection may not exist yet on first run.
      return null;
    }
  }

  /// The preferences copied to Ditto: everything except what belongs to
  /// this device alone. The staff roster (hashed PINs) and the SKU numbers
  /// reserved for this device ([_deviceOnlyKeys]) never leave it.
  static Map<String, dynamic> dittoMirrorPayload(Map<String, dynamic> prefs) =>
      {
        for (final e in prefs.entries)
          if (!e.key.startsWith(_staffRosterPrefix) &&
              !_deviceOnlyKeys.contains(e.key))
            e.key: e.value,
      };

  Future<void> _writeDittoPayload() async {
    final payload = jsonEncode(dittoMirrorPayload(_cache));
    final store = DittoService.instance.store;
    if (store == null) return;
    await store.execute(
      'INSERT INTO $_kDittoPrefsCollection DOCUMENTS (:data) ON ID CONFLICT DO UPDATE',
      // dart format off
      arguments: {
        'data': {
          '_id': _kDittoPrefsDocId,
          'payload': payload,
        },
      },
      // dart format on
    );
  }

  Future<void> _persist({bool strict = false}) async {
    if (kIsWeb) {
      if (_webPrefs != null) {
        await _webPrefs!.setString(_kPreferencesKey, jsonEncode(_cache));
      }
      return;
    }
    // Local JSON file is the synchronous durable store and is written on every
    // call. The Ditto upsert is only needed for cross-device restore, so it is
    // flushed in the background and coalesced — see [_scheduleDittoFlush]. This
    // keeps the hot write path (login fires ~15 writes serially) off the shared
    // Ditto store that catalog sync is busy with. (Tests skip the flush.)
    await _savePreferences(strict: strict);
    _scheduleDittoFlush();
  }

  /// Schedules a coalesced background flush of `_cache` to the Ditto prefs doc.
  /// Multiple rapid writes collapse into at most one in-flight upsert plus one
  /// trailing upsert that captures the latest cache.
  void _scheduleDittoFlush() {
    if (kIsWeb || _isFlutterTestEnv) return;
    if (!DittoService.instance.isReady()) return;

    _dittoFlushDirty = true;
    if (_dittoFlushInFlight != null) return;
    _dittoFlushInFlight = _runDittoFlush();
  }

  Future<void> _runDittoFlush() async {
    try {
      while (_dittoFlushDirty) {
        _dittoFlushDirty = false;
        try {
          await _writeDittoPayload();
        } catch (e) {
          // dart format off
          print(
              'SharedPreferenceStorage: Ditto write failed, using JSON only: $e');
          // dart format on
        }
      }
    } finally {
      _dittoFlushInFlight = null;
    }
  }

  /// Initialize the preferences by loading from the JSON file
  Future<LocalStorage> initializePreferences() async {
    if (kIsWeb) {
      // On web, use shared_preferences
      try {
        _webPrefs = await SharedPreferences.getInstance();
        final jsonString = _webPrefs!.getString(_kPreferencesKey);
        if (jsonString != null) {
          _cache = jsonDecode(jsonString);

          // Initialize version if not present
          _cache['_preferencesVersion'] ??= _kPreferencesVersion;
        } else {
          // dart format off
          _cache = {
            '_preferencesVersion': _kPreferencesVersion,
          };
          // dart format on
          await _webPrefs!.setString(_kPreferencesKey, jsonEncode(_cache));
        }
      } catch (e) {
        _cache = {};
      }
      return this;
    }

    // Check if we're in a test environment
    bool isTestEnv = const bool.fromEnvironment('FLUTTER_TEST_ENV') == true;

    try {
      // Get the document directory (same as used by repository.dart)
      final directory = await _getStorageDirectory();

      // Ensure the directory exists
      if (!await Directory(directory).exists()) {
        await Directory(directory).create(recursive: true);
      }

      // Stable file paths — NOT versioned by dbVersion. A versioned filename
      // here previously meant every unrelated dbVersion bump silently reset
      // all local preferences (session, tokens, encryptionKey) to empty; see
      // [migrateLegacyPreferencesFileIfNeeded].
      _filePath = path.join(directory, '$_kPreferencesKey.json');
      _backupFilePath = path.join(directory, '$_kPreferencesBackupKey.json');

      // Migration from the old `_v<dbVersion>.json` naming scheme. Both stable
      // files are passed as siblings so a logout recorded in either one blocks
      // the legacy snapshot from restoring the session (see that function).
      final stableFileNames = [
        path.basename(_filePath),
        path.basename(_backupFilePath),
      ];
      await migrateLegacyPreferencesFileIfNeeded(
        directory: directory,
        baseName: _kPreferencesKey,
        targetFileName: path.basename(_filePath),
        siblingFileNames: stableFileNames,
      );
      await migrateLegacyPreferencesFileIfNeeded(
        directory: directory,
        baseName: _kPreferencesBackupKey,
        targetFileName: path.basename(_backupFilePath),
        siblingFileNames: stableFileNames,
      );

      // Load preferences from file
      await _loadPreferences();

      // Ensure the file exists by saving the current cache (even if empty)
      // This is critical for fresh installs
      await _savePreferences();
    } catch (e) {
      // If there's an error, start with an empty cache
      _cache = {};

      // In test environments, set default paths to avoid LateInitializationError
      if (isTestEnv) {
        try {
          final tempDir = Directory.systemTemp;
          _filePath = path.join(tempDir.path, '${_kPreferencesKey}_test.json');
          // dart format off
          _backupFilePath =
              path.join(tempDir.path, '${_kPreferencesBackupKey}_test.json');
          // dart format on
        } catch (pathError) {
          // Fallback to hardcoded paths if even temp directory fails
          _filePath = '${_kPreferencesKey}_test.json';
          _backupFilePath = '${_kPreferencesBackupKey}_test.json';
        }
      }

      // Try to create the file anyway
      try {
        await _savePreferences();
      } catch (saveError) {
        // Ignore errors during recovery attempt
      }
    }

    return this;
  }

  /// Get the storage directory path
  Future<String> _getStorageDirectory() async {
    return await DatabasePath.getDatabaseDirectory();
  }

  /// Load preferences from the JSON file
  Future<void> _loadPreferences() async {
    try {
      final file = File(_filePath);

      // If the file doesn't exist, try to restore from backup
      if (!file.existsSync()) {
        final backupFile = File(_backupFilePath);
        if (backupFile.existsSync()) {
          await backupFile.copy(_filePath);
        }
      }

      // If the file exists after potential restore, read it
      if (file.existsSync()) {
        final jsonString = await file.readAsString();
        final Map<String, dynamic> data = jsonDecode(jsonString);
        _cache = data;
      }
    } catch (e) {
      // If there's an error reading the file, try the backup
      try {
        final backupFile = File(_backupFilePath);
        if (backupFile.existsSync()) {
          final jsonString = await backupFile.readAsString();
          final Map<String, dynamic> data = jsonDecode(jsonString);
          _cache = data;

          // Restore the main file from backup
          await backupFile.copy(_filePath);
        }
      } catch (backupError) {
        // If backup also fails, start with an empty cache
        _cache = {};
      }
    }
  }

  /// File writes run one at a time, in order. Two overlapping saves share
  /// the `.tmp` path, so an older save could otherwise rename its stale
  /// snapshot over a newer SKU cursor.
  Future<void> _saveQueue = Future<void>.value();

  /// Save preferences to the JSON file using a safe write pattern. A failed
  /// write is logged, or thrown when [strict] (see [_strictKeys]). Each save
  /// waits for the one before it and writes the cache as it is then.
  Future<void> _savePreferences({bool strict = false}) {
    final run = _saveQueue.then((_) => _writePreferencesFile(strict: strict));
    _saveQueue = run.catchError((Object _) {});
    return run;
  }

  Future<void> _writePreferencesFile({required bool strict}) async {
    try {
      final file = File(_filePath);
      final tempFile = File('$_filePath.tmp');

      // Write to a temporary file first
      await tempFile.writeAsString(jsonEncode(_cache), flush: true);

      // Rename the temporary file to the actual file (atomic operation)
      await tempFile.rename(_filePath);

      // Create a backup after successful write
      await file.copy(_backupFilePath);
    } catch (e) {
      // If the rename fails, try a direct write approach as fallback
      try {
        final file = File(_filePath);
        await file.writeAsString(jsonEncode(_cache), flush: true);
      } catch (directWriteError) {
        // Log the error but continue execution
        print('Error writing preferences file: $directWriteError');
        if (strict) rethrow;
      }
    }
  }

  /// Check if a key is allowed
  bool _isKeyAllowed(String key) {
    if (key.startsWith(_pendingDigitalReceiptPrefix)) return true;
    if (key.startsWith(_mfaTotpSecretPrefix)) return true;
    if (key.startsWith(_staffRosterPrefix)) return true;
    return _allowedKeys.contains(key);
  }

  @override
  int? readInt({required String key}) {
    if (!_isKeyAllowed(key)) return null;
    return _cache[key] as int?;
  }

  @override
  Future<void> writeInt({required dynamic key, required int value}) async {
    if (!_isKeyAllowed(key.toString())) return;
    _cache[key.toString()] = value;
    await _persist();
  }

  @override
  Future<void> remove({required String key}) async {
    if (!_isKeyAllowed(key)) return;
    _cache.remove(key);
    await _persist();
  }

  @override
  String? getBranchId() {
    return SentJobZone.current?.branchId ?? _cache['branchId'] as String?;
  }

  @override
  String? getBusinessId() {
    return SentJobZone.current?.businessId ?? _cache['businessId'] as String?;
  }

  @override
  String? getUserId() {
    // userIdString is written from /v2/api/user `id` and is not overwritten by
    // stale pin rows or Ditto merge as often as `userId`.
    final canonical = _nonEmptySessionString(_cache['userIdString']) ??
        _nonEmptySessionString(_cache['userId']);
    if (canonical != null) {
      return canonical;
    }
    final value = _cache['userId'];
    if (value is String) {
      return value;
    } else if (value is int) {
      // Handle the case where an integer was mistakenly stored (e.g., due to LoginData bug)
      return value.toString();
    }
    return null;
  }

  bool isNumeric(String? s) {
    if (s == null) {
      return false;
    }
    return int.tryParse(s) != null;
  }

  @override
  String? getUserPhone() {
    return _cache['userPhone'] as String?;
  }

  @override
  String? getUserName() {
    return _cache['userName'] as String?;
  }

  @override
  bool getNeedAccountLinkWithPhone() {
    return (_cache['needLinkPhoneNumber'] as bool?) ?? false;
  }

  @override
  Future<String?> getServerUrl() async {
    return _cache['getServerUrl'] as String?;
  }

  @override
  int? currentOrderId() {
    return _cache['currentOrderId'] as int?;
  }

  @override
  bool isProformaMode() {
    return (_cache['isProformaMode'] as bool?) ?? false;
  }

  @override
  bool isTrainingMode() {
    return (_cache['isTrainingMode'] as bool?) ?? false;
  }

  @override
  bool isAutoPrintEnabled() {
    return (_cache['isAutoPrintEnabled'] as bool?) ?? false;
  }

  @override
  bool isAutoBackupEnabled() {
    return (_cache['isAutoBackupEnabled'] as bool?) ?? false;
  }

  @override
  bool hasSignedInForAutoBackup() {
    return (_cache['hasSignedInForAutoBackup'] as bool?) ?? false;
  }

  @override
  String? gdID() {
    return _cache['gdID'] as String?;
  }

  @override
  bool isAnonymous() {
    return (_cache['isAnonymous'] as bool?) ?? false;
  }

  @override
  String? getBearerToken() {
    return _cache['bearerToken'] as String?;
  }

  @override
  bool? getIsTokenRegistered() {
    return (_cache['getIsTokenRegistered'] as bool?) ?? false;
  }

  @override
  String? getDefaultApp() {
    return _cache['defaultApp'] as String?;
  }

  @override
  String? whatsAppToken() {
    return _cache['whatsAppToken'] as String?;
  }

  @override
  String? paginationCreatedAt() {
    return _cache['createdAt'] as String?;
  }

  @override
  int? paginationId() {
    return _cache['id'] as int? ?? 0;
  }

  @override
  String? readString({required String key}) {
    if (!_isKeyAllowed(key)) return null;
    return _cache[key] as String?;
  }

  @override
  Future<void> writeString({required String key, required String value}) async {
    if (!_isKeyAllowed(key)) return;
    _cache[key] = value;
    await _persist(strict: _strictKeys.contains(key));
  }

  @override
  bool? readBool({required String key}) {
    if (!_isKeyAllowed(key)) return null;
    return _cache[key] as bool?;
  }

  final StreamController<bool> _proformaModeController =
      StreamController<bool>.broadcast();
  final StreamController<bool> _trainingModeController =
      StreamController<bool>.broadcast();

  @override
  Stream<bool> get onProformaModeChanged => _proformaModeController.stream;

  @override
  Stream<bool> get onTrainingModeChanged => _trainingModeController.stream;

  @override
  Future<void> writeBool({required String key, required bool value}) async {
    if (!_isKeyAllowed(key)) return;

    // Check if the value is actually changing before updating and emitting
    final bool? currentValue = _cache[key] as bool?;
    if (currentValue == value) {
      // Value is the same, no need to update or emit
      return;
    }

    _cache[key] = value;

    if (key == 'isProformaMode') {
      _proformaModeController.add(value);
    } else if (key == 'isTrainingMode') {
      _trainingModeController.add(value);
    }

    await _persist();
  }

  @override
  Future<void> clear() async {
    // The QR login and signup screens clear everything. Without its id this
    // computer came back as a new one in the list of devices.
    final deviceId = getThisDeviceId();
    _cache.clear();
    if (deviceId != null) _cache['thisDeviceId'] = deviceId;
    // A full clear wipes the session too, so it must leave the same tombstone
    // [clearSessionKeys] does. Without it, `sessionClearedAt` disappears and
    // both [mergeDittoPreferences] and [migrateLegacyPreferencesFileIfNeeded]
    // lose the only proof a logout happened — so the previous user's session is
    // merged back in on the next launch. The QR/PIN login and signup screens
    // both call clear() right after logout, which is exactly when that bites.
    _cache[_kSessionClearedAtKey] = DateTime.now().millisecondsSinceEpoch;
    await _savePreferences();
    // Logout must durably wipe the Ditto prefs copy. A backgrounded flush
    // (see [_scheduleDittoFlush]) could be lost on app-kill and then resurrect
    // the prior session's prefs on the next [attachDittoPersistence] merge, so
    // write the cleared payload synchronously here.
    if (!kIsWeb && !_isFlutterTestEnv && DittoService.instance.isReady()) {
      try {
        await _writeDittoPayload();
      } catch (e) {
        print('SharedPreferenceStorage: Ditto clear failed, JSON cleared: $e');
      }
    }
    // Also clear the stream controllers
    _proformaModeController.add(false);
    _trainingModeController.add(false);
  }

  void dispose() {
    _proformaModeController.close();
    _trainingModeController.close();
  }

  @override
  String encryptionKey() {
    return _cache['encryptionKey'] as String? ?? "";
  }

  @override
  Future<bool> authComplete() async {
    return (_cache['authComplete'] as bool?) ?? false;
  }

  @override
  String uid() {
    return (_cache['uid'] as String?) ?? "";
  }

  @override
  Future<String?> bhfId() async {
    return _cache['bhfId'] as String?;
  }

  @override
  int tin() {
    return (_cache['tin'] as int?) ?? 999909695;
  }

  @override
  String? currentSaleCustomerPhoneNumber() {
    return _cache['currentSaleCustomerPhoneNumber'] as String?;
  }

  @override
  String? getRefundReason() {
    return _cache['getRefundReason'] as String?;
  }

  @override
  String? mrc() {
    return _cache['mrc'] as String?;
  }

  @override
  bool? isPosDefault() {
    return (_cache['isPosDefault'] as bool?) ?? true;
  }

  @override
  bool? isOrdersDefault() {
    return (_cache['isOrdersDefault'] as bool?) ?? false;
  }

  @override
  int? itemPerPage() {
    return (_cache['itemPerPage'] as int?) ?? 1000;
  }

  @override
  bool? isOrdering() {
    return (_cache['isOrdering'] as bool?) ?? false;
  }

  @override
  String? couponCode() {
    return _cache['couponCode'] as String?;
  }

  @override
  double? discountRate() {
    final value = _cache['discountRate'];
    if (value is String) {
      return double.tryParse(value);
    } else if (value is double) {
      return value;
    }
    return null;
  }

  @override
  String? paymentType() {
    // Folds a method saved under an old spelling (`MTN MOMO`) into the one
    // the transaction should carry.
    final stored = _cache['paymentType'] as String?;
    return stored == null ? null : canonicalPaymentMethod(stored);
  }

  @override
  String? receiptLogoBase64() {
    return readString(key: 'receiptLogoBase64');
  }

  @override
  Future<void> setReceiptLogoBase64(String base64) async {
    await writeString(key: 'receiptLogoBase64', value: base64);
  }

  @override
  Future<void> clearReceiptLogo() async {
    await remove(key: 'receiptLogoBase64');
  }

  @override
  String? yegoboxLoggedInUserPermission() {
    return _cache['yegoboxLoggedInUserPermission'] as String?;
  }

  @override
  bool doneDownloadingAsset() {
    return (_cache['doneDownloadingAsset'] as bool?) ?? false;
  }

  @override
  bool doneMigrateToLocal() {
    return (_cache['doneMigrateToLocal'] as bool?) ?? false;
  }

  @override
  bool forceUPSERT() {
    return (_cache['forceUPSERT'] as bool?) ?? false;
  }

  @override
  int? dbVersion() {
    return _cache['dbVersion'] as int?;
  }

  @override
  bool? pinLogin() {
    return (_cache['pinLogin'] as bool?) ?? false;
  }

  @override
  String? customerName() {
    return _cache['customerName'] as String?;
  }

  @override
  bool? stopTaxService() {
    return (_cache['stopTaxService'] as bool?) ?? false;
  }

  @override
  bool? enableDebug() {
    return (_cache['enableDebug'] as bool?) ?? false;
  }

  @override
  bool? switchToCloudSync() {
    return (_cache['switchToCloudSync'] as bool?) ?? false;
  }

  @override
  bool? useInHouseSyncGateway() {
    return (_cache['useInHouseSyncGateway'] as bool?) ?? false;
  }

  @override
  String? customPhoneNumberForPayment() {
    return _cache['customPhoneNumberForPayment'] as String?;
  }

  @override
  String? purchaseCode() {
    return _cache['purchaseCode'] as String?;
  }

  @override
  bool A4() {
    return (_cache['A4'] as bool?) ?? false;
  }

  @override
  int? numberOfPayments() {
    return _cache['numberOfPayments'] as int?;
  }

  @override
  bool exportAsPdf() {
    return (_cache['exportAsPdf'] as bool?) ?? false;
  }

  @override
  String transactionId() {
    return (_cache['transactionId'] as String?) ?? "";
  }

  @override
  int? getBranchServerId() {
    return _cache['getBranchServerId'] as int?;
  }

  @override
  int? getBusinessServerId() {
    return _cache['getBusinessServerId'] as int?;
  }

  /// allow us to lock some part of cron operation while there is transaction hapening.
  @override
  bool transactionInProgress() {
    return (_cache['transactionInProgress'] as bool?) ?? false;
  }

  @override
  String stockInOutType() {
    return (_cache['stockInOutType'] as String?) ?? "";
  }

  @override
  String defaultCurrency() {
    return (_cache['defaultCurrency'] as String?) ?? "RWF";
  }

  @override
  bool lockPatching() {
    return (_cache['lockPatching'] as bool?) ?? false;
  }

  @override
  String getDatabaseFilename() {
    return (_cache['databaseFilename'] as String?) ?? 'flipper.sqlite';
  }

  @override
  Future<void> setDatabaseFilename(String filename) async {
    _cache['databaseFilename'] = filename;
    await _persist();
  }

  @override
  String getQueueFilename() {
    return (_cache['queueFilename'] as String?) ??
        'brick_offline_queue_v$_kPreferencesVersion.sqlite';
  }

  @override
  Future<void> setQueueFilename(String filename) async {
    _cache['queueFilename'] = filename;
    await _persist();
  }

  @override
  bool getForceLogout() {
    try {
      // Check if the key exists in the cache
      if (_cache.containsKey('forceLogout')) {
        // Try to get the value as a bool
        final value = _cache['forceLogout'];
        if (value is bool) {
          return value;
        } else {
          // If the value is not a bool, log the issue and reset it
          print('Warning: forceLogout value is not a bool: $value');
          _cache['forceLogout'] = false;
          unawaited(_persist()); // Save the corrected value
          return false;
        }
      }
      // If the key doesn't exist, return false
      return false;
    } catch (e) {
      // If any error occurs, log it and return false
      print('Error getting forceLogout value: $e');
      return false;
    }
  }

  @override
  Future<void> setForceLogout(bool value) async {
    try {
      print('Setting forceLogout to: $value');
      _cache['forceLogout'] = value;
      await _persist();
      print('Saved forceLogout: $value');
    } catch (e) {
      print('Error setting forceLogout value: $e');
    }
  }

  @override
  String? branchIdString() {
    return _cache['branchIdString'] as String?;
  }

  @override
  bool? getUserLoggingEnabled() {
    return (_cache['userLoggingEnabled'] as bool?) ?? false;
  }

  @override
  Future<void> setUserLoggingEnabled(bool value) async {
    await writeBool(key: 'userLoggingEnabled', value: value);
  }

  @override
  String paymentMethodCode(String paymentMethod) {
    return rraPaymentTypeCode(paymentMethod);
  }

  @override
  String pmtTyCd() {
    return _cache['pmtTyCd'] as String? ?? "01";
  }

  @override
  double? getCashReceived() {
    return _cache['getCashReceived'] as double? ?? 0.0;
  }

  @override
  Future<void> writeDouble({required String key, required double value}) async {
    if (!_isKeyAllowed(key.toString())) return;
    _cache[key.toString()] = value;
    await _persist();
  }

  @override
  String? getReceiptFileName() {
    return _cache['getReceiptFileName'] as String?;
  }

  @override
  String? customerTin() {
    return _cache['customerTin'] as String?;
  }

  @override
  bool vatEnabled() {
    // Default false — matches EBM/isVatEnabledForBranch when unset.
    // Only VAT-enabled branches should treat tax as on.
    return _cache['vatEnabled'] as bool? ?? false;
  }

  @override
  String? lastZReportDate() {
    return _cache['lastZReportDate'] as String?;
  }

  @override
  String? selectedDelegationDeviceId() {
    return _cache['selectedDelegationDeviceId'] as String?;
  }

  @override
  String? getThisDeviceId() {
    return _cache['thisDeviceId'] as String?;
  }

  @override
  String? whatsAppPhoneNumberId() {
    return _cache['whatsAppPhoneNumberId'] as String?;
  }
}
