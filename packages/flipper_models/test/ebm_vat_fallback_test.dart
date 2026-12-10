import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/providers/ebm_provider.dart';
import 'package:flipper_services/locator.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';
import 'package:supabase_models/brick/models/ebm.model.dart';
import 'package:supabase_models/brick/repository/storage.dart';

// flutter test test/ebm_vat_fallback_test.dart

class _MockCapella extends Mock implements DatabaseSyncInterface {}

class _MockBox extends Mock implements LocalStorage {}

class _MockSyncStrategy extends Mock implements SyncStrategy {}

Ebm _ebm({bool? vatEnabled}) => Ebm(
  bhfId: '00',
  tinNumber: 123456789,
  dvcSrlNo: 'dvc',
  businessId: 'biz',
  branchId: 'b1',
  mrc: 'mrc',
  vatEnabled: vatEnabled,
);

/// A missing or failed EBM lookup must never read as "VAT off": that flips a
/// VAT shop's POS to tax code D. The cached flag stands in, but only for the
/// branch it was read for: it is one global key, so another branch's value
/// must never decide this branch's tax codes. Only a real row changes it.
void main() {
  late _MockCapella capella;
  late _MockBox box;

  void ebmAnswers(Future<Ebm?> Function() answer) => when(
    () => capella.ebm(branchId: 'b1', fetchRemote: true),
  ).thenAnswer((_) => answer());

  setUp(() async {
    await getIt.reset();
    capella = _MockCapella();
    box = _MockBox();
    final strategy = _MockSyncStrategy();
    getIt.registerSingleton<LocalStorage>(box);
    getIt.registerSingleton<SyncStrategy>(strategy, instanceName: 'strategy');
    when(() => strategy.current).thenReturn(capella);

    when(() => box.getBranchId()).thenReturn('b1');
    when(() => box.getUserLoggingEnabled()).thenReturn(false);
    when(() => box.vatEnabled()).thenReturn(true);
    // The cached flag was read for this branch.
    when(() => box.readString(key: vatEnabledBranchIdKey)).thenReturn('b1');
    when(
      () => box.writeBool(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
    when(
      () => box.writeString(
        key: any(named: 'key'),
        value: any(named: 'value'),
      ),
    ).thenAnswer((_) async {});
  });

  group('cachedVatEnabledFor', () {
    test('trusts the flag only for the branch it was read for', () {
      expect(cachedVatEnabledFor('b1'), isTrue);
      expect(cachedVatEnabledFor('b2'), isFalse);
      expect(cachedVatEnabledFor(null), isFalse);
    });

    test('no recorded branch is no VAT', () {
      when(() => box.readString(key: vatEnabledBranchIdKey)).thenReturn(null);

      expect(cachedVatEnabledFor('b1'), isFalse);
    });

    test('a cached "off" stays off for its own branch', () {
      when(() => box.vatEnabled()).thenReturn(false);

      expect(cachedVatEnabledFor('b1'), isFalse);
    });
  });

  group('no EBM row', () {
    setUp(() => ebmAnswers(() async => null));

    test('keeps the cached flag and does not overwrite it', () async {
      expect(await tryVatEnabledFromEbm(), isTrue);
      expect(await getVatEnabledFromEbm(), isTrue);
      verifyNever(
        () => box.writeBool(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      );
      verifyNever(
        () => box.writeString(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      );
    });

    test('a flag cached for another branch is not used', () async {
      when(() => box.readString(key: vatEnabledBranchIdKey)).thenReturn('b0');

      expect(await tryVatEnabledFromEbm(), isFalse);
      expect(await getVatEnabledFromEbm(), isFalse);
    });

    test('a flag with no recorded branch is not used', () async {
      when(() => box.readString(key: vatEnabledBranchIdKey)).thenReturn(null);

      expect(await tryVatEnabledFromEbm(), isFalse);
    });

    test('a cached "off" stays off', () async {
      when(() => box.vatEnabled()).thenReturn(false);

      expect(await tryVatEnabledFromEbm(), isFalse);
      expect(await getVatEnabledFromEbm(), isFalse);
    });
  });

  group('a real row', () {
    test('VAT on is written with its branch and returned', () async {
      ebmAnswers(() async => _ebm(vatEnabled: true));

      expect(await tryVatEnabledFromEbm(), isTrue);
      verify(() => box.writeBool(key: 'vatEnabled', value: true)).called(1);
      verify(
        () => box.writeString(key: vatEnabledBranchIdKey, value: 'b1'),
      ).called(1);
    });

    test('VAT off (or unset) overrides a cached "on"', () async {
      ebmAnswers(() async => _ebm(vatEnabled: null));

      expect(await getVatEnabledFromEbm(), isFalse);
      verify(() => box.writeBool(key: 'vatEnabled', value: false)).called(1);
    });
  });

  group('cacheVatEnabled', () {
    test('writes the flag and the branch it belongs to', () async {
      await box.cacheVatEnabled(branchId: 'b2', value: true);

      verify(() => box.writeBool(key: 'vatEnabled', value: true)).called(1);
      verify(
        () => box.writeString(key: vatEnabledBranchIdKey, value: 'b2'),
      ).called(1);
    });

    test('a flag cached under an unknown branch is no VAT', () async {
      final store = <String, Object?>{};
      when(
        () => box.writeBool(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((i) async {
        store[i.namedArguments[#key] as String] = i.namedArguments[#value];
      });
      when(
        () => box.writeString(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      ).thenAnswer((i) async {
        store[i.namedArguments[#key] as String] = i.namedArguments[#value];
      });
      when(
        () => box.vatEnabled(),
      ).thenAnswer((_) => store['vatEnabled'] as bool? ?? false);
      when(
        () => box.readString(key: vatEnabledBranchIdKey),
      ).thenAnswer((_) => store[vatEnabledBranchIdKey] as String?);

      await box.cacheVatEnabled(branchId: '', value: true);

      expect(box.vatEnabled(), isTrue);
      expect(cachedVatEnabledFor('b1'), isFalse);
    });
  });

  group('a failed read', () {
    test('tryVatEnabledFromEbm reports unknown, not off', () async {
      ebmAnswers(() async => throw Exception('ditto unavailable'));

      expect(await tryVatEnabledFromEbm(), isNull);
      verifyNever(
        () => box.writeBool(
          key: any(named: 'key'),
          value: any(named: 'value'),
        ),
      );
    });

    test('getVatEnabledFromEbm falls back to this branch\'s flag', () async {
      ebmAnswers(() async => throw Exception('ditto unavailable'));

      expect(await getVatEnabledFromEbm(), isTrue);

      when(() => box.readString(key: vatEnabledBranchIdKey)).thenReturn('b0');
      expect(await getVatEnabledFromEbm(), isFalse);
    });

    test('no branch yet is unknown, then no VAT', () async {
      when(() => box.getBranchId()).thenReturn(null);

      expect(await tryVatEnabledFromEbm(), isNull);
      expect(await getVatEnabledFromEbm(), isFalse);
    });
  });
}
