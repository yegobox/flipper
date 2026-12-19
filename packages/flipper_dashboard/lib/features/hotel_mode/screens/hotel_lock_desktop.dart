import 'package:flutter/material.dart';
import 'package:flipper_dashboard/widgets/host_chrome.dart';
import 'package:flipper_dashboard/features/bar_mode/providers/bar_mode_providers.dart'
    show barStaffProvider, serviceModeGrantsProvider;
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_admin_widgets.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_keypad.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_mobile_people_strip.dart'
    show barPickInRoster;
import 'package:flipper_dashboard/features/hotel_mode/providers/hotel_mode_providers.dart';
import 'package:flipper_dashboard/features/hotel_mode/theme/hotel_tokens.dart';
import 'package:flipper_dashboard/features/hotel_mode/widgets/hotel_shared_widgets.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/sync/utils/bar_mode_utils.dart';
import 'package:flipper_models/sync/utils/hotel_mode_utils.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:supabase_models/brick/models/tenant.model.dart';

/// Shared-register lock for the front desk: pick your name, enter your PIN.
///
/// Reuses [BarKeypad] and the staff PIN verification path so a hotel and a bar
/// on the same business behave identically at the register.
class HotelLockDesktopScreen extends ConsumerStatefulWidget {
  const HotelLockDesktopScreen({super.key});

  @override
  ConsumerState<HotelLockDesktopScreen> createState() =>
      _HotelLockDesktopScreenState();
}

class _HotelLockDesktopScreenState
    extends ConsumerState<HotelLockDesktopScreen> {
  Tenant? _selected;

  /// The tenant whose PIN actually verified.
  Tenant? _verified;

  @override
  Widget build(BuildContext context) {
    final staffAsync = ref.watch(hotelStaffProvider);
    final l10n = context.flipperL10n;
    // Dropped once a refresh removes them from the roster.
    final selected = barPickInRoster(_selected, staffAsync.value);

    return Container(
      color: HotelTokens.bg,
      padding: const EdgeInsets.symmetric(horizontal: 40, vertical: 34),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              // "← Books" when Books on the web hosts the POS: a locked
              // register still needs a way out before a clerk signs in.
              const Row(
                mainAxisSize: MainAxisSize.min,
                children: [HostExitButton(), HotelDeskBrand()],
              ),
              Text(
                l10n.hotelFrontDeskSharedRegister,
                style: GoogleFonts.outfit(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: HotelTokens.ink3,
                ),
              ),
            ],
          ),
          Expanded(
            child: Center(
              child: Container(
                width: 860,
                decoration: BoxDecoration(
                  color: HotelTokens.surface,
                  borderRadius: BorderRadius.circular(HotelTokens.radiusXl),
                  border: Border.all(color: HotelTokens.line),
                  boxShadow: HotelTokens.shadow2,
                ),
                clipBehavior: Clip.antiAlias,
                child: Row(
                  children: [
                    SizedBox(
                      width: 320,
                      child: Container(
                        color: HotelTokens.surface2,
                        padding: const EdgeInsets.fromLTRB(22, 26, 22, 26),
                        child: staffAsync.when(
                          loading: () =>
                              const Center(child: CircularProgressIndicator()),
                          error: (_, __) => Text(l10n.barCouldNotLoadStaff),
                          data: _peoplePane,
                        ),
                      ),
                    ),
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.all(30),
                        child: BarKeypad(
                          enabled: selected != null,
                          title: selected?.name ?? '—',
                          hint: selected == null
                              ? l10n.barLockHintTapLeft
                              : l10n.hotelLockHintEnterPin,
                          avatarLabel: selected == null
                              ? null
                              : hotelClerkInitials(selected.name),
                          avatarColor: selected == null
                              ? null
                              : HotelTokens.occupiedInk,
                          // Checked against the roster as it is now (a refresh
                          // may have removed them or changed their PIN), and
                          // signed in from that capture: the people list stays
                          // tappable while the PIN check awaits, so re-reading
                          // _selected later could sign in someone else on a
                          // valid PIN.
                          verifyPin: (pin) async {
                            final current = barPickInRoster(
                              _selected,
                              ref.read(hotelStaffProvider).value,
                            );
                            _verified = null;
                            if (current == null) return false;
                            final ok = await barVerifyStaffPin(current, pin);
                            _verified = ok ? current : null;
                            return ok;
                          },
                          onSubmit: (_) {
                            // Still on the roster: it may have refreshed
                            // while the PIN check awaited.
                            final verified = barPickInRoster(
                              _verified,
                              ref.read(hotelStaffProvider).value,
                            );
                            if (verified != null) {
                              ref
                                  .read(hotelModeProvider.notifier)
                                  .login(verified);
                            }
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _peoplePane(List<Tenant> staff) {
    final l10n = context.flipperL10n;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          l10n.hotelWhosOnDeskEyebrow,
          style: GoogleFonts.outfit(
            fontSize: 11,
            fontWeight: FontWeight.w800,
            letterSpacing: 1,
            color: HotelTokens.ink4,
          ),
        ),
        const SizedBox(height: 4),
        Text(
          l10n.hotelSignInToReception,
          style: GoogleFonts.outfit(
            fontSize: 22,
            fontWeight: FontWeight.w800,
            color: HotelTokens.ink1,
          ),
        ),
        const SizedBox(height: 18),
        Expanded(
          child: staff.isEmpty
              ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.hotelNoStaffToShow,
                      style: GoogleFonts.outfit(
                        fontSize: 13,
                        color: HotelTokens.ink3,
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextButton(
                      onPressed: () {
                        // Grants too: a desk that started offline fell back
                        // to "open to all" and should pick up the real ones.
                        ref.invalidate(serviceModeGrantsProvider);
                        ref.invalidate(barStaffProvider);
                        ref.invalidate(hotelStaffProvider);
                      },
                      child: Text(l10n.retry),
                    ),
                  ],
                )
              : ListView.separated(
                  itemCount: staff.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 9),
                  itemBuilder: (context, i) => _personTile(staff[i]),
                ),
        ),
      ],
    );
  }

  Widget _personTile(Tenant person) {
    final selected = _selected?.id == person.id;

    return Material(
      color: selected ? HotelTokens.blueTint : HotelTokens.surface,
      borderRadius: BorderRadius.circular(HotelTokens.radiusMd),
      child: InkWell(
        onTap: () => setState(() {
          _selected = person;
          _verified = null;
        }),
        borderRadius: BorderRadius.circular(HotelTokens.radiusMd),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(HotelTokens.radiusMd),
            border: Border.all(
              color: selected ? HotelTokens.blue : HotelTokens.line,
              width: 1.5,
            ),
            boxShadow: selected
                ? [
                    BoxShadow(
                      color: HotelTokens.blue.withValues(alpha: 0.1),
                      spreadRadius: 3,
                    ),
                  ]
                : null,
          ),
          child: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: HotelTokens.occupiedInk,
                  borderRadius: BorderRadius.circular(13),
                ),
                child: Text(
                  hotelClerkInitials(person.name),
                  style: GoogleFonts.outfit(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 13),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      person.name ?? context.flipperL10n.barStaffFallback,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.outfit(
                        fontWeight: FontWeight.w700,
                        fontSize: 15,
                      ),
                    ),
                    Row(
                      children: [
                        Text(
                          BarStaffRow.roleLabel(person),
                          style: GoogleFonts.outfit(
                            fontSize: 12,
                            color: HotelTokens.ink3,
                          ),
                        ),
                        if (hotelTenantIsManager(person)) ...[
                          const SizedBox(width: 5),
                          const BarManagerTag(),
                        ],
                      ],
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
