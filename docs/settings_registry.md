# Settings registry

Every setting Flipper offers is listed once, in
`packages/flipper_dashboard/lib/features/settings_registry/settings_catalog.dart`.
The desktop Management Dashboard (`AdminControl`) and the phone settings hub
(`MobileSettingsHub`) are built from that list, so a setting can't sit on one
screen and be missing from the other, or go missing from search.

## What an entry holds

| Field | Meaning |
|-------|---------|
| `id` | Stable `<category>.<name>`, e.g. `sales.decimals`. Analytics and deep links use it, so never rename one. |
| `category` | Sidebar section (desktop) and group (phone). |
| `kind` | `toggle` (one switch), `link` (opens a page or dialog) or `panel` (a card with its own controls). |
| `title`, `subtitle`, `group` | l10n getters. `group` is a sub-heading such as "Sales & pricing". |
| `keywords` | l10n string of words people search with that the title doesn't contain ("VAT, RRA" for Tax settings). Write it in every ARB. |
| `platforms` | `desktop`, `phone` or both. |
| `adminOnly` | False only for what every user may open (users, language). |
| `visibleWhen` | Extra gate: local mode, a provider, a debug build. |
| `deprecation` | Set while a setting is on its way out (below). |

The entry holds no widget. Each screen maps an id to its widget:
- desktop: `_toggleItem` / `_entryWidget` in `AdminControl.dart`;
- phone: `_PhoneSettingRows.build` in `mobile_settings_hub.dart`.

## Adding a setting

1. Add the entry to `settingsCatalog`, in the category where people would look for it.
2. Add its strings, including `settingsKw…` keywords when the title alone won't be found, to all four ARBs beside related keys, not at the end.
3. Give it a widget on each platform it lists: desktop in `AdminControl._entryWidget` / `_toggleItem` (checked through `adminControlBuilds` in `admin_control_settings_test.dart`), phone in `_PhoneSettingRows.build`, with its id added to `mobileSettingsHubIds`.
4. Route its change or open through `SettingsTelemetry` (the screens' helpers already do this).

`settings_registry_test.dart` (and, for the desktop widgets, `admin_control_settings_test.dart`) fails if:
- an id is duplicated or badly formed;
- a locale is missing a string;
- a screen lacks a widget for one of its entries, or has a widget for an entry that isn't there.

## Finding settings nobody uses

Every applied switch change (a cancelled one, such as backing out of PIN verification, sends nothing) and every open sends `feature_used` with `module: settings`, `action: changed|opened` and `setting_id`. Panels (cards edited in place, such as Till hardware or SMS notifications) send `opened` once per screen when their category or a search shows them, so desktop-only panels don't look unused. Searches send `settings_search` with `surface`, `query_length` and `result_count`, never the text: a search that finds no setting is often a person's name, phone number or email.

Once a quarter, look at `feature_used` where `module = settings`, broken down by `setting_id`, over the last 90 days. For settings stored server-side, also count non-default rows in Supabase or Ditto. A setting that nobody changed in 90 days, where every business is still on the default, is a candidate to retire. A panel's `opened` only says people saw it, so check its stored values before retiring one.

## Retiring a setting

1. Set `deprecation: SettingsDeprecation(since: …, removeAfter: <+60 days>, reason: …)`.
   - Phones hide it at once.
   - Desktop shows it with a "Being removed" tag, so anyone still relying on it can say so.
2. Once `removeAfter` passes, the registry test fails. That is the reminder to delete the entry, its widgets, its strings and any code that only it reached.
3. If the setting was stored server-side, migrate stored values first (OpenWA → Meta was Flipper-Database #34 + data-connector #159).
