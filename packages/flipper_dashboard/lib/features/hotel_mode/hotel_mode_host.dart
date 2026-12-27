import 'dart:async';

import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone;
import 'package:flutter/material.dart';
import 'package:flipper_dashboard/features/hotel_mode/hotel_mode_settings.dart';
import 'package:flipper_dashboard/features/hotel_mode/services/hotel_quotation_actions.dart';
import 'package:flipper_dashboard/features/hotel_mode/providers/hotel_mode_providers.dart';
import 'package:flipper_dashboard/features/hotel_mode/screens/hotel_billing_screen.dart';
import 'package:flipper_dashboard/features/hotel_mode/screens/hotel_folio_screen.dart';
import 'package:flipper_dashboard/features/hotel_mode/screens/hotel_calendar_screen.dart';
import 'package:flipper_dashboard/features/hotel_mode/screens/hotel_dashboard_screen.dart';
import 'package:flipper_dashboard/features/hotel_mode/screens/hotel_lock_screen.dart';
import 'package:flipper_dashboard/features/hotel_mode/screens/hotel_quotations_screen.dart';
import 'package:flipper_dashboard/features/hotel_mode/screens/hotel_rooms_screen.dart';
import 'package:flipper_dashboard/features/hotel_mode/theme/hotel_layout_breakpoints.dart';
import 'package:flipper_dashboard/features/hotel_mode/theme/hotel_tokens.dart';
import 'package:flipper_dashboard/features/hotel_mode/widgets/hotel_manager_pin_modal.dart';
import 'package:flipper_dashboard/features/hotel_mode/widgets/hotel_shared_widgets.dart';
import 'package:flipper_dashboard/features/service_mode_access_gate.dart';
import 'package:flipper_dashboard/features/service_mode_hotkey.dart';
import 'package:flipper_dashboard/features/service_mode_shell.dart';
import 'package:flipper_dashboard/features/service_mode_switch.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/services/hotel_room_rra_service.dart';
import 'package:flipper_services/proxy.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:supabase_models/brick/models/tenant.model.dart';

/// Root Hotel Mode screen machine (rooms → folio).
///
/// Same shell as Bar Mode: the terminal is a shared register, so it opens on
/// a PIN lock, any staff member can sign in, and settling a folio can be
/// gated behind a manager PIN. A branch that runs a single signed-in
/// receptionist can switch the lock off ([HotelModeSettings.requirePin]).
class HotelModeHost extends ConsumerStatefulWidget {
  const HotelModeHost({super.key});

  @override
  ConsumerState<HotelModeHost> createState() => _HotelModeHostState();
}

class _HotelModeHostState extends ConsumerState<HotelModeHost> {
  @override
  void initState() {
    super.initState();
    final pickAtOpen = deviceServiceMode;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final branchId = ProxyService.box.getBranchId();
      // Letterhead + stamp ready before anyone taps Download.
      unawaited(HotelQuotationActions.warmUp());
      await HotelModeSettings.hydrateForActiveBranch();
      // Replaced while hydrating (a quick switch to Bar or POS): neither the
      // room sweep nor the pin belongs to this desk any more.
      if (!mounted) return;
      HotelModeSettings.startWatchingActiveBranch();
      // The room sweep and the pin act for the signed-in user, so decide with
      // settled grants: a first fetch still running reads as "nobody holds
      // Hotel Mode". The desk stays on its starting screen meanwhile.
      await serviceModeGrantsSettled(ref);
      if (!mounted) return;
      final mayRun = signedInUserMayRun(ref, ServiceMode.hotel, listen: false);
      if (branchId != null && mayRun) {
        // No room seeding here: this runs on every device that opens the
        // desk, usually before Ditto has synced the branch's rooms, and the
        // seed's fixed ids would bring back deleted rooms and reset renamed
        // ones everywhere. Rooms are seeded once, when the branch enables
        // Hotel Mode, or from the room plan editor.
        //
        // Seeded rooms are written straight to Ditto with no RRA item, so
        // without this the first guest in one pays for the registration at
        // the counter. Unawaited: it is fifteen round trips on a fresh
        // property and the desk must open now. Idempotent, and once every
        // room is registered it costs a cached read and a Ditto query.
        //
        // The purge first clears the price-0 "Regular" tiles older
        // registrations left on the POS grid (see
        // isHotelRoomPlaceholderVariant); also idempotent and never throws.
        unawaited(
          HotelRoomRraService.purgeRoomPlaceholderVariants(branchId).then(
            (_) => HotelRoomRraService.registerUnregisteredRooms(branchId),
          ),
        );
      }
      // Opening the desk on this terminal is what makes it the desk terminal:
      // the startup redirect and the sales pane both read the device pick, so
      // the screen it was left on is the screen it comes back to.
      // A phone is never pinned: it must keep opening on its own home.
      if (shouldPinOpenedServiceMode(
            hostMode: ServiceMode.hotel,
            pickAtOpen: pickAtOpen,
            pickNow: deviceServiceMode,
            stillOpen: mounted,
            serviceEnabled: HotelModeSettings.enabled,
            isPhone: isPhoneLayout,
          ) &&
          // Someone who may not run the hotel must not make it this
          // terminal's surface either.
          mayRun) {
        setDeviceServiceMode(ServiceMode.hotel);
      }
      await _resolveEntry();
    });
  }

  /// Decides the opening screen once branch settings are known.
  ///
  /// The desk stays on [HotelScreen.starting] until this resolves, so a branch
  /// that does not use a PIN never flashes a lock screen it will dismiss by
  /// itself, and a branch that does use one never shows the desk first.
  Future<void> _resolveEntry() async {
    final notifier = ref.read(hotelModeProvider.notifier);
    try {
      final clerk = ref.read(hotelModeProvider).activeClerk;
      if (clerk != null &&
          notifier.resumeRetainedClerk(
            mayRun: clerkMayRun(ref, ServiceMode.hotel, clerk),
            requirePin: HotelModeSettings.requirePin,
            isPhone: isPhoneLayout,
          )) {
        return;
      }

      if (HotelModeSettings.requirePin) {
        notifier.resolveEntry(requirePin: true);
        return;
      }

      // PIN entry off: the desk runs as whoever is signed into the app, so
      // charges are still attributed to a real tenant. A signed-in user who
      // matches no staff record gets the lock rather than someone else's
      // identity — and someone else's rights.
      final signedIn = await _signedInStaffMember();
      if (!mounted) return;

      notifier.resolveEntry(requirePin: false, signedInClerk: signedIn);
      if (signedIn == null) {
        notifier.showToast(
          context.flipperL10n.hotelSignInWithPinToOpenDesk,
          tone: FlipperMessageTone.warning,
        );
      }
    } catch (e) {
      // Never leave the desk on the starting screen, and never open it on a
      // failure: an unreadable setting is not permission to skip the lock.
      if (mounted) notifier.resolveEntry(requirePin: true);
    }
  }

  Future<Tenant?> _signedInStaffMember() async {
    final userId = ProxyService.box.getUserId()?.trim();
    if (userId == null || userId.isEmpty) return null;

    final staff = await ref.read(hotelStaffProvider.future);
    for (final tenant in staff) {
      if (tenant.userId?.trim() == userId) return tenant;
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final hotel = ref.watch(hotelModeProvider);
    // A clerk whose grant (or Admin type) went, at the desk or on a PIN pick
    // made before it went, hands the desk back to the lock straight away.
    signOutIneligibleClerk(
      ref,
      ServiceMode.hotel,
      clerk: hotelModeProvider.select((s) => s.activeClerk),
      signOut: ref.read(hotelModeProvider.notifier).logout,
    );

    final desk = Scaffold(
      backgroundColor: HotelTokens.stageBg,
      body: LayoutBuilder(
        builder: (context, constraints) {
          final isMobile = HotelLayoutBreakpoints.isHotelMobileLayout(
            constraints.maxWidth,
          );
          final shown = hotelVisibleScreen(hotel.screen, mobile: isMobile);

          final Widget screen = switch (shown) {
            HotelScreen.starting => const ColoredBox(
              color: HotelTokens.posBg,
              child: Center(child: CircularProgressIndicator()),
            ),
            HotelScreen.lock => const HotelLockScreen(),
            HotelScreen.dashboard => const HotelDashboardScreen(),
            HotelScreen.rooms => const HotelRoomsScreen(),
            HotelScreen.calendar => const HotelCalendarScreen(),
            HotelScreen.quotes => const HotelQuotationsScreen(),
            HotelScreen.folio => const HotelFolioScreen(),
            HotelScreen.billing => const HotelBillingScreen(),
          };

          final stack = HotelLayoutScope(
            mobile: isMobile,
            child: Stack(
              children: [
                AnimatedSwitcher(
                  duration: HotelTokens.fadeIn,
                  child: KeyedSubtree(key: ValueKey(shown), child: screen),
                ),
                if (hotel.showManagerModal) const HotelManagerPinModal(),
                if (hotel.toastMessage != null)
                  HotelToast(
                    message: hotel.toastMessage!,
                    tone: hotel.toastTone,
                    onDone: () =>
                        ref.read(hotelModeProvider.notifier).clearToast(),
                  ),
              ],
            ),
          );

          if (isMobile) return SafeArea(child: stack);

          // Uniform scale from the design canvas, extended to the window's
          // aspect ratio so the desk fills the screen instead of letterboxing
          // on the stage background — same trick as [BarModeHost].
          final s = [
            constraints.maxWidth / HotelTokens.canvasWidth,
            constraints.maxHeight / HotelTokens.canvasHeight,
          ].reduce((a, b) => a < b ? a : b);
          if (!s.isFinite || s <= 0) return const SizedBox.shrink();

          return SizedBox.expand(
            child: FittedBox(
              fit: BoxFit.fill,
              child: SizedBox(
                width: constraints.maxWidth / s,
                height: constraints.maxHeight / s,
                child: stack,
              ),
            ),
          );
        },
      ),
    );

    return ServiceModeHotkeyScope(
      child: ServiceModePhoneShellSync(
        child: ServiceModeAccessGate(
          mode: ServiceMode.hotel,
          child: ServiceModeClerkDesk(
            clerk: hotelModeProvider.select((s) => s.activeClerk),
            locked: hotelModeProvider.select(
              (s) =>
                  s.screen == HotelScreen.lock ||
                  s.screen == HotelScreen.starting,
            ),
            managerPrompt: hotelModeProvider.select((s) => s.showManagerModal),
            child: desk,
          ),
        ),
      ),
    );
  }
}
