import 'package:flipper_dashboard/AdminControl.dart';
import 'package:flipper_dashboard/features/admin/mobile/mobile_settings_hub.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_catalog.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_entry.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_search.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// The settings catalog is the one list of every setting. These checks keep
/// it honest: ids are stable and unique, every locale has its text, every
/// screen has a widget for its entries, and a deprecated setting cannot
/// outlive its removal date.
void main() {
  final locales = FlipperAppLocalizations.supportedLocales
      .where((l) => const {'en', 'fr', 'rw', 'sw'}.contains(l.languageCode))
      .toList();
  final en = lookupFlipperAppLocalizations(const Locale('en'));
  final fr = lookupFlipperAppLocalizations(const Locale('fr'));

  test('ids are unique and follow <category>.<name>', () {
    final ids = settingsCatalog.map((e) => e.id).toList();
    expect(ids.toSet().length, ids.length, reason: 'duplicate id');
    for (final id in ids) {
      expect(id, matches(RegExp(r'^[a-z]+\.[a-z_]+$')), reason: id);
    }
  });

  test('every entry has its text in en, fr, rw and sw', () {
    expect(locales.length, 4);
    for (final locale in locales) {
      final l10n = lookupFlipperAppLocalizations(locale);
      for (final category in SettingsCategory.values) {
        expect(category.label(l10n).trim(), isNotEmpty);
      }
      for (final entry in settingsCatalog) {
        final where = '${entry.id} [${locale.languageCode}]';
        expect(entry.title(l10n).trim(), isNotEmpty, reason: where);
        if (entry.subtitle != null) {
          expect(entry.subtitle!(l10n).trim(), isNotEmpty, reason: where);
        }
        if (entry.keywords != null) {
          expect(entry.keywords!(l10n).trim(), isNotEmpty, reason: where);
        }
        if (entry.group != null) {
          expect(entry.group!(l10n).trim(), isNotEmpty, reason: where);
        }
      }
    }
  });

  test('no deprecated setting is past its removal date', () {
    final now = DateTime.now();
    for (final entry in settingsCatalog.where((e) => e.isDeprecated)) {
      expect(
        now.isBefore(entry.deprecation!.removeAfter),
        isTrue,
        reason:
            '${entry.id} was due for removal on '
            '${entry.deprecation!.removeAfter}: ${entry.deprecation!.reason}. '
            'Delete it from the catalog and from each screen.',
      );
    }
  });

  test('the phone hub has a row for every phone entry, and no others', () {
    final phone = settingsCatalog
        .where((e) => e.platforms.contains(SettingsPlatform.phone))
        .map((e) => e.id)
        .toSet();
    expect(mobileSettingsHubIds, phone);
  });

  test('the desktop screen has a widget for every desktop entry', () {
    final desktop = settingsCatalog
        .where((e) => e.platforms.contains(SettingsPlatform.desktop))
        .map((e) => e.id)
        .toSet();
    expect(adminControlDesktopIds, desktop);
  });

  group('search', () {
    List<String> ids(String query, [FlipperAppLocalizations? l10n]) =>
        searchSettings(
          settingsCatalog,
          query,
          l10n ?? en,
          fallback: en,
        ).map((e) => e.id).toList();

    test('finds a toggle that sits on a group page', () {
      expect(ids('decimals'), contains('sales.decimals'));
    });

    test('a keyword finds what the title does not say', () {
      expect(ids('VAT').first, 'money.tax_settings');
      expect(ids('printer'), contains('devices.till_hardware'));
      expect(ids('staff'), contains('account.users'));
    });

    test('the title ranks above keywords and subtitles', () {
      expect(ids('pin').first, 'security.admin_pin');
      expect(ids('whatsapp').first, 'notifications.whatsapp_setup');
    });

    test('French, with or without accents, and English terms in French', () {
      expect(ids('imprimante', fr), contains('devices.till_hardware'));
      expect(ids('especes', fr), contains('money.payment_methods'));
      expect(ids('TVA', fr).first, 'money.tax_settings');
      expect(ids('printer', fr), contains('devices.till_hardware'));
    });

    test('every word must match', () {
      expect(ids('cash book clear'), ['danger.cash_reset']);
      expect(ids('zzz nothing'), isEmpty);
    });

    test('OpenWA is gone', () {
      expect(ids('openwa'), isEmpty);
    });

    test('an empty query keeps catalog order', () {
      expect(ids('  '), settingsCatalog.map((e) => e.id).toList());
    });

    test('folds accents', () {
      expect(foldForSearch('Paramètres Réçu'), 'parametres recu');
    });

    test('decomposed accents fold like precomposed ones', () {
      expect(foldForSearch('espe\u0300ces'), 'especes');
      expect(ids('espe\u0300ces', fr), contains('money.payment_methods'));
    });

    test('the printer word in the no-match hint finds a phone setting', () {
      final phone = settingsCatalog.where(
        (e) => e.platforms.contains(SettingsPlatform.phone),
      );
      const hint = {
        'en': 'printer',
        'fr': 'imprimante',
        'rw': 'icapiro',
        'sw': 'printa',
      };
      hint.forEach((code, word) {
        final l10n = lookupFlipperAppLocalizations(Locale(code));
        expect(l10n.settingsSearchNoMatch, contains(word), reason: code);
        expect(
          searchSettings(phone, word, l10n, fallback: en).map((e) => e.id),
          contains('devices.print_delegation'),
          reason: '$code "$word"',
        );
      });
    });
  });
}
