import 'package:flipper_dashboard/features/admin/sections/admin_style.dart';
import 'package:flipper_dashboard/features/settings_registry/settings_entry.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

// Navigation pieces of the desktop Management Dashboard (AdminControl): the
// category sidebar, the chip row for a narrow window, search result rows and
// the anchor search scrolls to.

/// Wraps an entry so search can scroll to it and flash it.
class SettingsEntryAnchor extends StatelessWidget {
  const SettingsEntryAnchor({
    super.key,
    required this.entry,
    required this.highlighted,
    required this.child,
  });

  final SettingsEntry entry;
  final bool highlighted;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return AnimatedContainer(
      key: GlobalObjectKey(entry),
      duration: const Duration(milliseconds: 250),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: highlighted ? kAdminBarBlue : Colors.transparent,
          width: 2,
        ),
      ),
      child: child,
    );
  }
}

/// The category list on the left, under the search field.
class SettingsSidebar extends StatelessWidget {
  const SettingsSidebar({
    super.key,
    required this.search,
    required this.categories,
    required this.selected,
    required this.onSelect,
  });

  final Widget search;
  final List<SettingsCategory> categories;

  /// Null while search results are showing.
  final SettingsCategory? selected;
  final ValueChanged<SettingsCategory> onSelect;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Container(
      width: 248,
      decoration: const BoxDecoration(
        color: Colors.white,
        border: Border(right: BorderSide(color: kAdminCardBorder)),
      ),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(12, 16, 12, 24),
        children: [
          search,
          const SizedBox(height: 14),
          for (final category in categories)
            _CategoryTile(
              key: ValueKey('admin-category-${category.name}'),
              icon: category.icon,
              label: category.label(l10n),
              selected: category == selected,
              danger: category == SettingsCategory.danger,
              onTap: () => onSelect(category),
            ),
        ],
      ),
    );
  }
}

class _CategoryTile extends StatelessWidget {
  const _CategoryTile({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.danger,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final bool selected;
  final bool danger;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final ink = danger
        ? kAdminBarRed
        : selected
        ? kAdminBarBlue
        : kAdminTitleText;
    return Padding(
      padding: const EdgeInsets.only(bottom: 2),
      child: Material(
        color: selected
            ? kAdminBarBlue.withValues(alpha: 0.08)
            : Colors.transparent,
        borderRadius: BorderRadius.circular(9),
        child: InkWell(
          borderRadius: BorderRadius.circular(9),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
            child: Row(
              children: [
                Icon(icon, size: 18, color: ink),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: GoogleFonts.outfit(
                      fontSize: 14,
                      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
                      color: ink,
                    ),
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

/// Categories as a scrolling chip row, for a narrow window.
class SettingsCategoryChips extends StatelessWidget {
  const SettingsCategoryChips({
    super.key,
    required this.categories,
    required this.selected,
    required this.onSelect,
  });

  final List<SettingsCategory> categories;
  final SettingsCategory? selected;
  final ValueChanged<SettingsCategory> onSelect;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return SizedBox(
      height: 44,
      child: ListView(
        scrollDirection: Axis.horizontal,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        children: [
          for (final category in categories)
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ChoiceChip(
                key: ValueKey('admin-category-${category.name}'),
                avatar: Icon(category.icon, size: 16),
                label: Text(category.label(l10n)),
                selected: category == selected,
                onSelected: (_) => onSelect(category),
              ),
            ),
        ],
      ),
    );
  }
}

/// One search hit: icon, title, where it lives.
class SettingsSearchResultRow extends StatelessWidget {
  const SettingsSearchResultRow({
    super.key,
    required this.entry,
    required this.onTap,
  });

  final SettingsEntry entry;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        key: ValueKey('admin-result-${entry.id}'),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          child: Row(
            children: [
              Icon(entry.icon, size: 20, color: kAdminSubtitleText),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            entry.title(l10n),
                            style: GoogleFonts.outfit(
                              fontWeight: FontWeight.w600,
                              fontSize: 14,
                              color: kAdminTitleText,
                            ),
                          ),
                        ),
                        if (entry.isDeprecated) ...[
                          const SizedBox(width: 8),
                          const SettingsDeprecatedTag(),
                        ],
                      ],
                    ),
                    const SizedBox(height: 2),
                    Text(
                      entry.breadcrumb(l10n),
                      style: GoogleFonts.outfit(
                        fontSize: 12,
                        color: kAdminSubtitleText,
                      ),
                    ),
                  ],
                ),
              ),
              const Icon(
                Icons.chevron_right,
                size: 18,
                color: kAdminSubtitleText,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// "Being removed": the setting is deprecated in the catalog and goes once
/// its removal date passes (`docs/settings_registry.md`).
class SettingsDeprecatedTag extends StatelessWidget {
  const SettingsDeprecatedTag({super.key});

  @override
  Widget build(BuildContext context) {
    return Container(
      key: const ValueKey('settings-deprecated-tag'),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: kAdminBarOrange.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
      ),
      child: Text(
        context.flipperL10n.settingsBeingRemoved,
        style: GoogleFonts.outfit(
          fontSize: 11,
          fontWeight: FontWeight.w600,
          color: kAdminBarOrange,
        ),
      ),
    );
  }
}
