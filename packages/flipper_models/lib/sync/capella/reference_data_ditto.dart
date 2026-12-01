/// Ditto document mapping for the small per-branch reference collections
/// (`colors`, `units`).
///
/// These are the first models moved off Brick as part of the Ditto-only
/// migration. They are written to Ditto **and** mirrored to Brick, which is
/// what still carries them to Supabase — there is no `@DittoAdapter` on
/// [PColor] / [IUnit] and neither table is in data-connector's `SYNC_TABLES`.
///
/// Reads are Ditto-first with a one-time backfill: existing installs have
/// these rows only in SQLite, so an empty Ditto result falls back to Brick and
/// seeds Ditto from it rather than showing the user an empty list.
library;

import 'dart:async';

import 'package:ditto_live/ditto_live.dart';
import 'package:flipper_models/sync/dql_for_sync_subscription.dart';
import 'package:supabase_models/brick/models/all_models.dart';
import 'package:supabase_models/sync/shared_sync_subscriptions.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as sb show Supabase;

const String colorsCollection = 'colors';
const String unitsCollection = 'units';
const String countriesCollection = 'countries';
const String financeProvidersCollection = 'finance_providers';
const String configurationsCollection = 'configurations';

/// `dittoInstance|collection|branchId` triples already subscribed. Without this
/// guard every read would register another subscription and leak them until
/// sync stalls — the same failure `isTaxEnabled` hit during bulk import.
///
/// The Ditto instance is part of the key: subscriptions belong to the instance
/// that registered them, so a recreated singleton (logout/login, teardown) must
/// be able to register its own rather than being skipped as "already done".
final Set<String> _referenceSubscribed = <String>{};

Future<void> ensureReferenceSubscription(
  Ditto ditto,
  String collection,
  String branchId,
) async {
  final key = '${identityHashCode(ditto)}|$collection|$branchId';
  if (!_referenceSubscribed.add(key)) return;
  try {
    final prepared = prepareDqlSyncSubscription(
      'SELECT * FROM $collection WHERE branchId = :branchId',
      {'branchId': branchId},
    );
    SharedSyncSubscriptions.register(
      ditto,
      prepared.dql,
      arguments: prepared.arguments,
    );
  } catch (_) {
    // Let the caller fall back to the local read; retry on the next call.
    _referenceSubscribed.remove(key);
  }
}

DateTime? _dateOrNull(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  return DateTime.tryParse(value.toString());
}

bool _boolOrFalse(dynamic value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  if (value is String) return value.toLowerCase() == 'true';
  return false;
}

Map<String, dynamic> colorToDittoDoc(PColor color) => {
  '_id': color.id,
  'id': color.id,
  'name': color.name,
  'branchId': color.branchId,
  'active': color.active,
  'lastTouched': color.lastTouched?.toIso8601String(),
  'deletedAt': color.deletedAt?.toIso8601String(),
};

PColor colorFromDittoDoc(Map<String, dynamic> doc) => PColor(
  id: (doc['id'] ?? doc['_id'])?.toString(),
  name: doc['name']?.toString(),
  branchId: doc['branchId']?.toString(),
  active: _boolOrFalse(doc['active']),
  lastTouched: _dateOrNull(doc['lastTouched']),
  deletedAt: _dateOrNull(doc['deletedAt']),
);

Map<String, dynamic> unitToDittoDoc(IUnit unit) => {
  '_id': unit.id,
  'id': unit.id,
  'branchId': unit.branchId,
  'name': unit.name,
  'value': unit.value,
  'active': unit.active,
  'code': unit.code,
  'description': unit.description,
  'lastTouched': unit.lastTouched?.toIso8601String(),
  'createdAt': unit.createdAt,
};

IUnit unitFromDittoDoc(Map<String, dynamic> doc) => IUnit(
  id: (doc['id'] ?? doc['_id'])?.toString(),
  branchId: doc['branchId']?.toString(),
  name: doc['name']?.toString(),
  value: doc['value']?.toString(),
  active: doc['active'] == null ? null : _boolOrFalse(doc['active']),
  code: doc['code']?.toString(),
  description: doc['description']?.toString(),
  lastTouched: _dateOrNull(doc['lastTouched']),
  createdAt: doc['createdAt']?.toString(),
);

Future<void> upsertReferenceDoc(
  Ditto ditto,
  String collection,
  Map<String, dynamic> doc,
) async {
  await ditto.store.execute(
    'INSERT INTO $collection DOCUMENTS (:doc) ON ID CONFLICT DO UPDATE',
    arguments: {'doc': doc},
  );
}

// ---------------------------------------------------------------------------
// Global catalogues: `countries`, `finance_providers`.
//
// These originate in Supabase rather than on a device, so they have no branch
// to scope by and no client write path. Brick reached them with a remote-backed
// `repository.get`; without Brick the client reads Supabase directly and keeps
// a Ditto copy so the list still works offline (country pickers appear during
// signup, which can happen on a bad connection).
//
// Supabase columns are snake_case — verified against `.snaplet/dataModel.json`:
//   countries         -> id, code, sort_order, name, description
//   finance_providers -> id, name, interest_rate,
//                        suppliers_that_accept_this_finance_facility
// ---------------------------------------------------------------------------

/// `dittoInstance|collection` pairs already subscribed. Keyed by instance for
/// the same reason as [_referenceSubscribed].
final Set<String> _globalReferenceSubscribed = <String>{};

Future<void> ensureGlobalReferenceSubscription(
  Ditto ditto,
  String collection,
) async {
  final key = '${identityHashCode(ditto)}|$collection';
  if (!_globalReferenceSubscribed.add(key)) return;
  try {
    final prepared = prepareDqlSyncSubscription(
      'SELECT * FROM $collection',
      null,
    );
    SharedSyncSubscriptions.register(
      ditto,
      prepared.dql,
      arguments: prepared.arguments,
    );
  } catch (_) {
    _globalReferenceSubscribed.remove(key);
  }
}

int _intOrZero(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '') ?? 0;
}

num _numOrZero(dynamic value) {
  if (value is num) return value;
  return num.tryParse(value?.toString() ?? '') ?? 0;
}

Country countryFromSupabaseRow(Map<String, dynamic> row) => Country(
  id: row['id']?.toString(),
  name: row['name']?.toString() ?? '',
  sortOrder: _intOrZero(row['sort_order']),
  description: row['description']?.toString() ?? '',
  code: row['code']?.toString() ?? '',
);

Map<String, dynamic> countryToDittoDoc(Country country) => {
  '_id': country.id,
  'id': country.id,
  'name': country.name,
  'sortOrder': country.sortOrder,
  'description': country.description,
  'code': country.code,
};

Country countryFromDittoDoc(Map<String, dynamic> doc) => Country(
  id: (doc['id'] ?? doc['_id'])?.toString(),
  name: doc['name']?.toString() ?? '',
  sortOrder: _intOrZero(doc['sortOrder']),
  description: doc['description']?.toString() ?? '',
  code: doc['code']?.toString() ?? '',
);

FinanceProvider financeProviderFromSupabaseRow(Map<String, dynamic> row) =>
    FinanceProvider(
      id: row['id']?.toString(),
      name: row['name']?.toString() ?? '',
      interestRate: _numOrZero(row['interest_rate']),
      suppliersThatAcceptThisFinanceFacility:
          row['suppliers_that_accept_this_finance_facility']?.toString() ?? '',
    );

Map<String, dynamic> financeProviderToDittoDoc(FinanceProvider provider) => {
  '_id': provider.id,
  'id': provider.id,
  'name': provider.name,
  'interestRate': provider.interestRate,
  'suppliersThatAcceptThisFinanceFacility':
      provider.suppliersThatAcceptThisFinanceFacility,
};

FinanceProvider financeProviderFromDittoDoc(Map<String, dynamic> doc) =>
    FinanceProvider(
      id: (doc['id'] ?? doc['_id'])?.toString(),
      name: doc['name']?.toString() ?? '',
      interestRate: _numOrZero(doc['interestRate']),
      suppliersThatAcceptThisFinanceFacility:
          doc['suppliersThatAcceptThisFinanceFacility']?.toString() ?? '',
    );

// ---------------------------------------------------------------------------
// Tax configuration (`configurations`).
//
// Server-owned like the catalogues: rows originate in Supabase, the client only
// reads them. Cached in Ditto so tax lookups work offline — `getByTaxType` runs
// on the sale path and must not need a round trip.
// ---------------------------------------------------------------------------

double? _doubleOrNull(dynamic value) {
  if (value == null) return null;
  if (value is num) return value.toDouble();
  return double.tryParse(value.toString());
}

Configurations configurationFromSupabaseRow(Map<String, dynamic> row) =>
    Configurations(
      id: row['id']?.toString(),
      taxType: row['tax_type']?.toString(),
      taxPercentage: _doubleOrNull(row['tax_percentage']),
      businessId: row['business_id']?.toString(),
      branchId: row['branch_id']?.toString(),
    );

/// [pendingSince] marks a rate saved offline whose server write is still
/// queued; a refresh keeps it over Supabase's older value (see
/// [loadTaxConfigurations]). Writing without it clears the mark.
Map<String, dynamic> configurationToDittoDoc(
  Configurations config, {
  DateTime? pendingSince,
}) => {
  '_id': config.id,
  'id': config.id,
  'taxType': config.taxType,
  'taxPercentage': config.taxPercentage,
  'businessId': config.businessId,
  'branchId': config.branchId,
  'pendingSyncAt': pendingSince?.toUtc().toIso8601String(),
};

/// Tax rates by branch and tax type for the sale path (`RWTax`), shared so
/// every write of a branch's configurations can drop its entries: without
/// that a refreshed or saved rate reached sales only after a restart.
class TaxConfigCache {
  TaxConfigCache._();

  static final Map<String, Configurations> _byKey = {};
  static int _generation = 0;

  /// Bumped by every [forgetBranch]. A reader takes it before reading Ditto
  /// and passes it to [putIfCurrent], so a read that started before a save
  /// can't refill the cache with the rate the save replaced.
  static int get generation => _generation;

  static String _key(String branchId, String taxType) => '$branchId|$taxType';

  static Configurations? get(String branchId, String taxType) =>
      _byKey[_key(branchId, taxType)];

  static void put(String branchId, String taxType, Configurations config) =>
      _byKey[_key(branchId, taxType)] = config;

  /// Caches [config] only when nothing was forgotten since [readGeneration]
  /// (taken from [generation] before the read). Returns whether it cached.
  static bool putIfCurrent(
    String branchId,
    String taxType,
    Configurations config,
    int readGeneration,
  ) {
    if (readGeneration != _generation) return false;
    put(branchId, taxType, config);
    return true;
  }

  /// Drops [branchId]'s entries, or every entry when it is null.
  static void forgetBranch(String? branchId) {
    _generation++;
    if (branchId == null) {
      _byKey.clear();
    } else {
      _byKey.removeWhere((key, _) => key.startsWith('$branchId|'));
    }
  }
}

/// Writes [config] to Ditto and drops its branch from [TaxConfigCache].
Future<void> writeTaxConfigurationToDitto(
  Ditto ditto,
  Configurations config, {
  DateTime? pendingSince,
}) async {
  await upsertReferenceDoc(
    ditto,
    configurationsCollection,
    configurationToDittoDoc(config, pendingSince: pendingSince),
  );
  TaxConfigCache.forgetBranch(config.branchId);
}

/// A rate saved offline whose server write has not landed yet.
class PendingTaxRate {
  const PendingTaxRate(this.config, this.since);

  final Configurations config;
  final DateTime since;
}

/// [branchId]'s rates saved offline and still waiting for the server, by id.
Future<Map<String, PendingTaxRate>> readPendingTaxRatesFromDitto(
  Ditto ditto,
  String branchId,
) async {
  final result = await ditto.store.execute(
    'SELECT * FROM $configurationsCollection '
    'WHERE branchId = :branchId AND pendingSyncAt IS NOT NULL',
    arguments: {'branchId': branchId},
  );
  final pending = <String, PendingTaxRate>{};
  for (final item in result.items) {
    final doc = Map<String, dynamic>.from(item.value);
    final since = DateTime.tryParse('${doc['pendingSyncAt']}');
    final config = configurationFromDittoDoc(doc);
    if (since == null || config.id == null) continue;
    pending[config.id!] = PendingTaxRate(config, since);
  }
  return pending;
}

Configurations configurationFromDittoDoc(Map<String, dynamic> doc) =>
    Configurations(
      id: (doc['id'] ?? doc['_id'])?.toString(),
      taxType: doc['taxType']?.toString(),
      taxPercentage: _doubleOrNull(doc['taxPercentage']),
      businessId: doc['businessId']?.toString(),
      branchId: doc['branchId']?.toString(),
    );

/// How long [loadTaxConfigurations] waits for Supabase before it falls back to
/// the Ditto copy. Short: Tax Settings is waiting on it.
/// Every Supabase `configurations` row for [branchId].
Future<List<Map<String, dynamic>>> fetchTaxConfigurationRows(
  String branchId,
) async {
  final rows = await sb.Supabase.instance.client
      .from(configurationsCollection)
      .select()
      .eq('branch_id', branchId);
  return (rows as List)
      .map((r) => Map<String, dynamic>.from(r as Map))
      .toList();
}

/// Sets `tax_percentage` on one Supabase row and returns the row, or null when
/// there is no row [configId]. Only the rate is written.
Future<Map<String, dynamic>?> updateTaxPercentageRow(
  String configId,
  double taxPercentage,
) async {
  final row = await sb.Supabase.instance.client
      .from(configurationsCollection)
      .update({'tax_percentage': taxPercentage})
      .eq('id', configId)
      .select()
      .maybeSingle();
  return row == null ? null : Map<String, dynamic>.from(row);
}

/// The Ditto copy of [branchId]'s tax rates.
Future<List<Configurations>> readTaxConfigurationsFromDitto(
  Ditto ditto,
  String branchId,
) async {
  final result = await ditto.store.execute(
    'SELECT * FROM $configurationsCollection WHERE branchId = :branchId',
    arguments: {'branchId': branchId},
  );
  return result.items
      .map(
        (item) =>
            configurationFromDittoDoc(Map<String, dynamic>.from(item.value)),
      )
      .toList();
}

/// The Ditto copy of one tax rate, or null.
Future<Configurations?> readTaxConfigurationFromDitto(
  Ditto ditto,
  String configId,
) async {
  final result = await ditto.store.execute(
    'SELECT * FROM $configurationsCollection WHERE _id = :id LIMIT 1',
    arguments: {'id': configId},
  );
  if (result.items.isEmpty) return null;
  return configurationFromDittoDoc(
    Map<String, dynamic>.from(result.items.first.value),
  );
}

const Duration taxConfigsRemoteTimeout = Duration(seconds: 4);

/// How long [saveTaxRate] waits for the Supabase update before it saves the
/// rate locally and queues the server write instead.
const Duration taxRateSaveRemoteTimeout = Duration(seconds: 12);

List<Configurations> _sortedByTaxType(List<Configurations> configs) =>
    configs..sort((a, b) => (a.taxType ?? '').compareTo(b.taxType ?? ''));

/// The branch's tax rates, sorted by tax type.
///
/// Supabase first: `configurations` has no Ditto subscription, so the Ditto
/// copy only changes when this device fetches, and a rate edited on another
/// device would stay stale if Ditto were read first. Every row Supabase
/// returns is written back through [writeLocal], so the sale path
/// (`getByTaxType`, which reads Ditto) sees it too.
///
/// [readLocal] (the Ditto copy) is the fallback when Supabase fails or takes
/// longer than [remoteTimeout]. With no [readLocal] the remote error is
/// rethrown; the boot hydration wants that. When the local copy is empty too,
/// the remote error is rethrown, so the caller can tell "offline" from "no
/// rates".
///
/// In [localMode] Supabase is never called: the device keeps its data in
/// Ditto only.
Future<List<Configurations>> loadTaxConfigurations({
  required bool localMode,
  required Future<List<Map<String, dynamic>>> Function() fetchRemote,
  required Future<void> Function(Configurations config) writeLocal,
  Future<List<Configurations>> Function()? readLocal,
  Future<Map<String, PendingTaxRate>> Function()? readPending,
  bool throwOnCacheWriteFailure = false,
  Duration remoteTimeout = taxConfigsRemoteTimeout,
  Duration pendingTtl = pendingTaxRateTtl,
  DateTime Function()? now,
  void Function(String message)? log,
}) async {
  if (localMode) {
    return _sortedByTaxType(readLocal == null ? [] : await readLocal());
  }

  final List<Map<String, dynamic>> rows;
  try {
    rows = await fetchRemote().timeout(remoteTimeout);
  } catch (remoteError, remoteStack) {
    if (readLocal == null) rethrow;
    log?.call('Supabase tax configs read failed, using Ditto: $remoteError');
    final List<Configurations> local;
    try {
      local = await readLocal();
    } catch (e) {
      log?.call('Ditto tax configs read failed: $e');
      Error.throwWithStackTrace(remoteError, remoteStack);
    }
    if (local.isEmpty) Error.throwWithStackTrace(remoteError, remoteStack);
    return _sortedByTaxType(local);
  }

  final clock = now ?? DateTime.now;

  final configs = <Configurations>[];
  for (final remote in rows.map(configurationFromSupabaseRow)) {
    // Read per row, right before it is written: an offline save made while
    // this refresh runs must not be overwritten by the older server value.
    PendingTaxRate? local;
    if (readPending != null && remote.id != null) {
      try {
        local = (await readPending())[remote.id];
      } catch (e) {
        // Unknown whether this rate was saved offline: show the server's
        // value but keep the Ditto copy, which may be that unsent save.
        if (throwOnCacheWriteFailure) rethrow;
        log?.call('Reading offline-saved tax rates failed, kept Ditto: $e');
        configs.add(remote);
        continue;
      }
    }
    // A rate saved offline is still queued for Supabase: keep it until the
    // server shows it, or until it is too old to trust (the write failed).
    if (local != null &&
        local.config.taxPercentage != remote.taxPercentage &&
        clock().difference(local.since) < pendingTtl) {
      configs.add(local.config);
      continue;
    }
    configs.add(remote);
    try {
      await writeLocal(remote);
    } catch (e) {
      // Boot hydration must know the cache is not warm; Tax Settings must
      // still show the rates it read.
      if (throwOnCacheWriteFailure) rethrow;
      log?.call('Seeding tax config ${remote.id} into Ditto failed: $e');
    }
  }
  return _sortedByTaxType(configs);
}

/// How long a rate saved offline wins over Supabase on refresh before the
/// server's value is trusted again (its queued write must have failed).
const Duration pendingTaxRateTtl = Duration(hours: 24);

/// How long [saveTaxRate] waits for Brick to accept the queued write. Past
/// that it is treated as queued: Brick keeps going in the background.
const Duration taxRateQueueTimeout = Duration(seconds: 10);

/// Changes one rate, keeping the row's tax type, branch and business.
///
/// Online: only `tax_percentage` is sent ([updateRemote], which returns the
/// updated row, or null when there is no such row), and the returned row
/// replaces the Ditto copy.
///
/// When that update fails or times out, the rate still saves: the full row
/// from Ditto ([readLocal]) with the new rate is queued for the server through
/// Brick ([queueRemote], which retries until it lands) and written to Ditto.
/// Every field is sent, so the queued upsert can't clobber the tax type the
/// way the old Brick path did (it wrote `taxType: 'vat'` with no branch).
///
/// In [localMode] Supabase is never called and nothing is queued: only the
/// Ditto doc changes.
Future<Configurations> saveTaxRate({
  required String configId,
  required double taxPercentage,
  required bool localMode,
  required Future<Configurations?> Function() readLocal,
  required Future<Map<String, dynamic>?> Function() updateRemote,
  required Future<void> Function(Configurations config) writeLocal,
  required Future<void> Function(Configurations config) queueRemote,
  Future<void> Function(Configurations config)? writeLocalPending,
  Duration remoteTimeout = taxRateSaveRemoteTimeout,
  Duration queueTimeout = taxRateQueueTimeout,
  void Function(String message)? log,
}) async {
  Future<Configurations> withNewRate() async {
    final existing = await readLocal();
    if (existing == null) {
      throw StateError('No tax configuration $configId');
    }
    return Configurations(
      id: existing.id,
      taxType: existing.taxType,
      taxPercentage: taxPercentage,
      businessId: existing.businessId,
      branchId: existing.branchId,
    );
  }

  if (localMode) {
    final config = await withNewRate();
    await writeLocal(config);
    return config;
  }

  Map<String, dynamic>? row;
  Object? remoteError;
  StackTrace? remoteStack;
  try {
    row = await updateRemote().timeout(remoteTimeout);
  } catch (e, st) {
    remoteError = e;
    remoteStack = st;
  }

  if (remoteError == null) {
    if (row == null) {
      // Supabase answered and has no such row: nothing to queue.
      throw StateError('No tax configuration $configId');
    }
    final config = configurationFromSupabaseRow(row);
    await writeLocal(config);
    return config;
  }

  log?.call('Supabase tax rate update failed, queueing it: $remoteError');
  final Configurations config;
  try {
    config = await withNewRate();
  } catch (_) {
    // Without the full row there is nothing safe to queue.
    Error.throwWithStackTrace(remoteError, remoteStack!);
  }
  // Queue first: if Brick refuses it, nothing changes locally. A queue that
  // is merely slow (Brick can wait behind a Turso Cloud pull) still lands.
  try {
    await queueRemote(config).timeout(queueTimeout);
  } on TimeoutException {
    log?.call(
      'Queueing tax rate ${config.id} is slow; it continues in the background',
    );
  }
  // Marked pending, so a refresh before the queue flushes keeps this rate.
  await (writeLocalPending ?? writeLocal)(config);
  return config;
}
