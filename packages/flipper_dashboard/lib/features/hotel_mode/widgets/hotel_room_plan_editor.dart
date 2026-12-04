import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flipper_dashboard/features/bar_mode/widgets/bar_admin_widgets.dart';
import 'package:flipper_dashboard/features/hotel_mode/providers/hotel_mode_providers.dart';
import 'package:flipper_dashboard/features/hotel_mode/theme/hotel_tokens.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_models/DatabaseSyncInterface.dart';
import 'package:flipper_models/SyncStrategy.dart';
import 'package:flipper_models/models/hotel_room.dart';
import 'package:flipper_models/models/hotel_stay.dart';
import 'package:flipper_models/services/hotel_room_rra_service.dart';
import 'package:flipper_models/sync/utils/hotel_mode_utils.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:uuid/uuid.dart';

class _Floor {
  const _Floor({required this.id, required this.name, required this.rooms});

  final String id;
  final String name;
  final List<HotelRoom> rooms;
}

/// Room inventory editor for [AdminControl] — the hotel counterpart of
/// [BarFloorPlanEditor].
///
/// Rooms are seeded from a default plan on first launch; this is where a
/// property replaces those with its own numbers, types, capacities and rates.
class HotelRoomPlanEditor extends ConsumerStatefulWidget {
  const HotelRoomPlanEditor({super.key});

  @override
  ConsumerState<HotelRoomPlanEditor> createState() =>
      _HotelRoomPlanEditorState();
}

class _HotelRoomPlanEditorState extends ConsumerState<HotelRoomPlanEditor> {
  bool _busy = false;

  /// Whether this branch files with RRA.
  ///
  /// A property that is not on EBM has no tourism-tax items to register, so
  /// the row shows no registration state and nothing is ever sent. Unknown
  /// reads as "no": better to omit the badge for a moment than to offer a
  /// registration that cannot happen.
  ///
  /// Two accessors because `ref.watch` is only legal during `build`; the
  /// action paths run from a callback and must read.
  bool get _rraSupported => ref.watch(hotelRraSupportedProvider).value ?? false;

  bool get _rraSupportedNow =>
      ref.read(hotelRraSupportedProvider).value ?? false;

  DatabaseSyncInterface get _sync => ProxyService.getStrategy(Strategy.capella);

  List<_Floor> _floors(List<HotelRoom> rooms) {
    final order = <String>[];
    final byFloor = <String, List<HotelRoom>>{};
    for (final room in rooms) {
      if (!byFloor.containsKey(room.floorId)) order.add(room.floorId);
      byFloor.putIfAbsent(room.floorId, () => <HotelRoom>[]).add(room);
    }
    return [
      for (final id in order)
        _Floor(id: id, name: byFloor[id]!.first.floorName, rooms: byFloor[id]!),
    ];
  }

  /// Serialises writes instead of dropping them.
  ///
  /// `_busy` disables the buttons, but the text fields stay editable, and
  /// their focus-loss callbacks fire whenever they like. Returning early on
  /// `_busy` discarded those edits while the row went on displaying them.
  Future<void> _queue = Future<void>.value();

  Future<void> _run(Future<void> Function() action) {
    final next = _queue.then((_) async {
      if (mounted) setState(() => _busy = true);
      try {
        await action();
      } catch (e) {
        if (mounted) {
          showCustomSnackBarUtil(
            context,
            '$e',
            backgroundColor: Colors.red.shade600,
          );
        }
      } finally {
        if (mounted) setState(() => _busy = false);
      }
    });
    // Keep the chain alive even if one link fails.
    _queue = next.catchError((_) {});
    return next;
  }

  Future<void> _save(HotelRoom room) => _run(() => _persist(room));

  /// The body of [_save], callable from inside an action that is already
  /// queued. Queueing it again from within [_run] would deadlock on [_queue].
  Future<void> _persist(HotelRoom room) async {
    await _sync.saveHotelRoom(room);
    // RRA holds the room's name and price, so an edit that stops there would
    // keep invoicing the old ones.
    if (room.isRegisteredWithRra) {
      // The room is already saved here, so a refusal is a warning, not a
      // failed save, and says so in the user's language (as [_register]).
      try {
        await HotelRoomRraService.syncRoomToRra(room);
      } catch (_) {
        if (mounted) {
          showCustomSnackBarUtil(
            context,
            context.flipperL10n.hotelRoomSavedNotUpdatedAtRra(room.name),
            backgroundColor: Colors.orange.shade800,
          );
        }
      }
    }
  }

  /// Registers [room] with RRA as a tourism-tax service item.
  ///
  /// Best effort: the room is already saved, and a branch without EBM
  /// configured should still be able to lay out its floors. The row shows the
  /// unregistered state so nobody is surprised at checkout.
  ///
  /// A branch that is not on EBM never gets here — there is nothing to
  /// register with, so the desk should not be told a registration failed.
  Future<void> _register(HotelRoom room) async {
    if (!_rraSupportedNow) return;
    await _run(() async {
      try {
        await HotelRoomRraService.registerRoom(room);
      } catch (e) {
        if (mounted) {
          showCustomSnackBarUtil(
            context,
            context.flipperL10n.hotelRoomSavedNotRegistered(room.name, '$e'),
            backgroundColor: Colors.orange.shade800,
          );
        }
      }
    });
  }

  /// Rooms on [floorId] as the store has them right now.
  ///
  /// The `_Floor` handed to a callback is a snapshot from build time, and
  /// [saveHotelRoom] upserts the whole document. Writing from that snapshot
  /// inside a queued action would put back a rate, type or capacity that
  /// someone edited in the meantime — including on another device.
  Future<List<HotelRoom>> _currentRoomsOnFloor(String floorId) async {
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) return const [];
    final rooms = await _sync.hotelRooms(branchId: branchId);
    return rooms.where((room) => room.floorId == floorId).toList();
  }

  Future<void> _renameFloor(_Floor floor, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty || trimmed == floor.name) return;
    await _run(() async {
      for (final room in await _currentRoomsOnFloor(floor.id)) {
        if (room.floorName == trimmed) continue;
        await _sync.saveHotelRoom(room.copyWith(floorName: trimmed));
      }
    });
  }

  Future<void> _addRoom(_Floor floor) async {
    // Reading the roster, picking the number and writing the room are one
    // action: `_busy` only goes up once `_run` starts, so allocating outside
    // it lets two quick taps read the same roster and mint the same number.
    HotelRoom? created;
    await _run(() async {
      final branchId = ProxyService.box.getBranchId();
      if (branchId == null) return;

      final current = await _sync.hotelRooms(branchId: branchId);
      final onFloor = current.where((r) => r.floorId == floor.id).toList();

      final template = onFloor.isEmpty ? null : onFloor.last;
      var suggestion = hotelSuggestRoomNumber(onFloor);
      // Never mint a duplicate: walk forward until the number is free.
      var guard = 0;
      while (hotelRoomNumberIsTaken(rooms: current, name: suggestion) &&
          guard++ < 500) {
        final asNumber = int.tryParse(suggestion);
        suggestion = asNumber == null ? '$suggestion+' : '${asNumber + 1}';
      }

      final room = HotelRoom(
        id: const Uuid().v4(),
        branchId: branchId,
        floorId: floor.id,
        floorName: floor.name,
        name: suggestion,
        roomType: template?.roomType ?? 'Double',
        capacity: template?.capacity ?? 2,
        nightlyRate: template?.nightlyRate ?? 50000,
        ordinal: current.length,
      );
      await _persist(room);
      created = room;
    });

    if (created != null) await _register(created!);
  }

  Future<void> _addFloor() async {
    final name = await _promptName(
      context,
      title: context.flipperL10n.hotelNewFloorOrWing,
    );
    if (name == null || name.trim().isEmpty) return;

    // Same reason as _addRoom: number against the roster inside the queue.
    HotelRoom? created;
    await _run(() async {
      final branchId = ProxyService.box.getBranchId();
      if (branchId == null) return;

      final floorId = const Uuid().v4();
      final current = await _sync.hotelRooms(branchId: branchId);
      var suggestion = hotelSuggestRoomNumber(const []);
      var guard = 0;
      while (hotelRoomNumberIsTaken(rooms: current, name: suggestion) &&
          guard++ < 500) {
        suggestion = 'Room ${current.length + guard + 1}';
      }

      // A floor exists only through its rooms, so it starts with one.
      final room = HotelRoom(
        id: const Uuid().v4(),
        branchId: branchId,
        floorId: floorId,
        floorName: name.trim(),
        name: suggestion,
        roomType: 'Double',
        capacity: 2,
        nightlyRate: 50000,
        ordinal: current.length,
      );
      await _persist(room);
      created = room;
    });

    if (created != null) await _register(created!);
  }

  Future<void> _deleteRoom(HotelRoom room, List<HotelStay> stays) async {
    if (!hotelRoomCanBeDeleted(room: room, stays: stays)) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.hotelRoomHasGuest(room.name),
        backgroundColor: Colors.red.shade600,
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          dialogContext.flipperL10n.hotelDeleteRoomQuestion(room.name),
          style: GoogleFonts.outfit(fontWeight: FontWeight.w700),
        ),
        content: Text(
          dialogContext.flipperL10n.hotelDeleteRoomBody,
          style: GoogleFonts.outfit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.flipperL10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(dialogContext.flipperL10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await _run(
      () => _sync.deleteHotelRoom(id: room.id, branchId: room.branchId),
    );
  }

  Future<void> _deleteFloor(_Floor floor, List<HotelStay> stays) async {
    final blocked = floor.rooms
        .where((room) => !hotelRoomCanBeDeleted(room: room, stays: stays))
        .toList();
    if (blocked.isNotEmpty) {
      showCustomSnackBarUtil(
        context,
        context.flipperL10n.hotelRoomStillHasGuest(blocked.first.name),
        backgroundColor: Colors.red.shade600,
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          dialogContext.flipperL10n.hotelDeleteFloorQuestion(floor.name),
          style: GoogleFonts.outfit(fontWeight: FontWeight.w700),
        ),
        content: Text(
          dialogContext.flipperL10n.hotelDeleteFloorBody(floor.rooms.length),
          style: GoogleFonts.outfit(),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(dialogContext.flipperL10n.cancel),
          ),
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            style: TextButton.styleFrom(foregroundColor: Colors.red),
            child: Text(dialogContext.flipperL10n.delete),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    await _run(() async {
      // Re-read membership too: a room may have been added to this floor since
      // the card was built.
      for (final room in await _currentRoomsOnFloor(floor.id)) {
        await _sync.deleteHotelRoom(id: room.id, branchId: room.branchId);
      }
    });
  }

  Future<void> _seedDefaults() async {
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) return;
    await _run(() => _sync.seedDefaultRooms(branchId: branchId));
  }

  @override
  Widget build(BuildContext context) {
    final roomsAsync = ref.watch(hotelRoomsProvider);
    final stays = ref.watch(hotelStaysProvider).value ?? const <HotelStay>[];

    return roomsAsync.when(
      loading: () => const Padding(
        padding: EdgeInsets.symmetric(vertical: 30),
        child: Center(child: CircularProgressIndicator()),
      ),
      error: (e, _) => Text('$e'),
      data: (rooms) {
        final floors = _floors(rooms);

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (rooms.isEmpty)
              _emptyState()
            else
              for (final floor in floors) ...[
                _floorCard(floor, rooms, stays),
                const SizedBox(height: 12),
              ],
            _addFloorButton(rooms),
          ],
        );
      },
    );
  }

  Widget _emptyState() {
    return BarCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            context.flipperL10n.hotelNoRoomsYet,
            style: GoogleFonts.outfit(
              fontSize: 14.5,
              fontWeight: FontWeight.w700,
              color: HotelTokens.ink1,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            context.flipperL10n.hotelStarterPlanBody,
            style: GoogleFonts.outfit(
              fontSize: 12.5,
              height: 1.4,
              color: HotelTokens.ink3,
            ),
          ),
          const SizedBox(height: 12),
          Align(
            alignment: Alignment.centerLeft,
            child: BarPrimaryButton(
              label: context.flipperL10n.hotelCreateStarterPlan,
              onPressed: _busy ? null : _seedDefaults,
            ),
          ),
        ],
      ),
    );
  }

  Widget _floorCard(
    _Floor floor,
    List<HotelRoom> allRooms,
    List<HotelStay> stays,
  ) {
    return BarCard(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: _FloorNameField(
                  key: ValueKey('hotel-floor-name-${floor.id}'),
                  initialName: floor.name,
                  onCommit: (name) => _renameFloor(floor, name),
                ),
              ),
              const SizedBox(width: 10),
              Text(
                context.flipperL10n.hotelRoomsCount(floor.rooms.length),
                style: GoogleFonts.jetBrainsMono(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: HotelTokens.ink3,
                ),
              ),
              IconButton(
                tooltip: context.flipperL10n.hotelDeleteFloor,
                onPressed: _busy ? null : () => _deleteFloor(floor, stays),
                icon: const Icon(
                  Icons.delete_outline,
                  size: 18,
                  color: HotelTokens.ink3,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          for (final room in floor.rooms)
            _RoomRow(
              key: ValueKey('hotel-room-row-${room.id}'),
              room: room,
              allRooms: allRooms,
              locked: !hotelRoomCanBeDeleted(room: room, stays: stays),
              busy: _busy,
              rraSupported: _rraSupported,
              onSave: _save,
              onRegister: () => _register(room),
              onDelete: () => _deleteRoom(room, stays),
            ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              onPressed: _busy ? null : () => _addRoom(floor),
              icon: const Icon(Icons.add, size: 17),
              label: Text(
                context.flipperL10n.hotelAddRoom,
                style: GoogleFonts.outfit(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _addFloorButton(List<HotelRoom> rooms) {
    return Align(
      alignment: Alignment.centerLeft,
      child: TextButton.icon(
        onPressed: _busy ? null : () => _addFloor(),
        icon: const Icon(Icons.add_circle_outline, size: 18),
        label: Text(
          context.flipperL10n.hotelAddFloorOrWing,
          style: GoogleFonts.outfit(fontSize: 14, fontWeight: FontWeight.w700),
        ),
      ),
    );
  }
}

Future<String?> _promptName(BuildContext context, {required String title}) {
  final controller = TextEditingController();
  return showDialog<String>(
    context: context,
    builder: (dialogContext) => AlertDialog(
      title: Text(
        title,
        style: GoogleFonts.outfit(fontWeight: FontWeight.w700),
      ),
      content: TextField(
        controller: controller,
        autofocus: true,
        decoration: InputDecoration(
          hintText: dialogContext.flipperL10n.hotelFloorNameHint,
        ),
        onSubmitted: (v) => Navigator.of(dialogContext).pop(v),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(),
          child: Text(dialogContext.flipperL10n.cancel),
        ),
        TextButton(
          onPressed: () => Navigator.of(dialogContext).pop(controller.text),
          child: Text(dialogContext.flipperL10n.add),
        ),
      ],
    ),
  );
}

class _FloorNameField extends StatefulWidget {
  const _FloorNameField({
    super.key,
    required this.initialName,
    required this.onCommit,
  });

  final String initialName;
  final ValueChanged<String> onCommit;

  @override
  State<_FloorNameField> createState() => _FloorNameFieldState();
}

class _FloorNameFieldState extends State<_FloorNameField> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialName);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      onFocusChange: (hasFocus) {
        if (!hasFocus) widget.onCommit(_controller.text);
      },
      child: TextField(
        controller: _controller,
        onSubmitted: widget.onCommit,
        style: GoogleFonts.outfit(
          fontSize: 15,
          fontWeight: FontWeight.w800,
          color: HotelTokens.ink1,
        ),
        decoration: const InputDecoration(
          isDense: true,
          border: InputBorder.none,
          contentPadding: EdgeInsets.zero,
        ),
      ),
    );
  }
}

/// One editable room: number, type, capacity, nightly rate.
class _RoomRow extends StatefulWidget {
  const _RoomRow({
    super.key,
    required this.room,
    required this.allRooms,
    required this.locked,
    required this.busy,
    required this.rraSupported,
    required this.onSave,
    required this.onRegister,
    required this.onDelete,
  });

  final HotelRoom room;
  final List<HotelRoom> allRooms;

  /// A room with a guest or a booking can be re-priced but not removed.
  final bool locked;
  final bool busy;

  /// False on a branch that is not on EBM, where the room has no RRA state to
  /// show and no registration to offer.
  final bool rraSupported;
  final Future<void> Function(HotelRoom) onSave;
  final VoidCallback onRegister;
  final VoidCallback onDelete;

  @override
  State<_RoomRow> createState() => _RoomRowState();
}

class _RoomRowState extends State<_RoomRow> {
  late final TextEditingController _nameController;
  late final TextEditingController _typeController;
  late final TextEditingController _rateController;
  final _nameFocus = FocusNode();
  final _typeFocus = FocusNode();
  final _rateFocus = FocusNode();
  String? _nameError;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.room.name);
    _typeController = TextEditingController(text: widget.room.roomType);
    _rateController = TextEditingController(
      text: widget.room.nightlyRate.round().toString(),
    );
  }

  /// The parent keys rows by room id, so this State survives while the room
  /// stream pushes new values into [widget.room]. Without this the fields keep
  /// stale text, and the next focus change commits it back over whatever
  /// another device just wrote. Fields the clerk is typing in are left alone.
  @override
  void didUpdateWidget(_RoomRow oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_nameFocus.hasFocus && widget.room.name != oldWidget.room.name) {
      _nameController.text = widget.room.name;
    }
    if (!_typeFocus.hasFocus &&
        widget.room.roomType != oldWidget.room.roomType) {
      _typeController.text = widget.room.roomType;
    }
    if (!_rateFocus.hasFocus &&
        widget.room.nightlyRate != oldWidget.room.nightlyRate) {
      _rateController.text = widget.room.nightlyRate.round().toString();
    }
  }

  @override
  void dispose() {
    _nameController.dispose();
    _typeController.dispose();
    _rateController.dispose();
    _nameFocus.dispose();
    _typeFocus.dispose();
    _rateFocus.dispose();
    super.dispose();
  }

  void _commitName() {
    final name = _nameController.text.trim();
    if (name.isEmpty) {
      setState(() => _nameError = context.flipperL10n.hotelRequired);
      _nameController.text = widget.room.name;
      return;
    }
    if (hotelRoomNumberIsTaken(
      rooms: widget.allRooms,
      name: name,
      excludeRoomId: widget.room.id,
    )) {
      setState(() => _nameError = context.flipperL10n.hotelInUse);
      _nameController.text = widget.room.name;
      return;
    }
    setState(() => _nameError = null);
    if (name != widget.room.name) {
      widget.onSave(widget.room.copyWith(name: name));
    }
  }

  void _commitType() {
    final type = _typeController.text.trim();
    if (type.isEmpty || type == widget.room.roomType) {
      _typeController.text = widget.room.roomType;
      return;
    }
    widget.onSave(widget.room.copyWith(roomType: type));
  }

  void _commitRate() {
    final rate = double.tryParse(_rateController.text.replaceAll(',', ''));
    if (rate == null || rate == widget.room.nightlyRate) {
      _rateController.text = widget.room.nightlyRate.round().toString();
      return;
    }
    widget.onSave(widget.room.copyWith(nightlyRate: rate));
  }

  void _setCapacity(int capacity) {
    if (capacity < 1 || capacity > 12) return;
    widget.onSave(widget.room.copyWith(capacity: capacity));
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 8),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: HotelTokens.line)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final stacked = constraints.maxWidth < 640;
          final number = SizedBox(
            width: stacked ? null : 96,
            child: _field(
              controller: _nameController,
              focusNode: _nameFocus,
              hint: context.flipperL10n.hotelRoomNoHint,
              errorText: _nameError,
              onCommit: _commitName,
              bold: true,
            ),
          );
          final type = _field(
            controller: _typeController,
            focusNode: _typeFocus,
            hint: context.flipperL10n.hotelRoomTypeHint,
            onCommit: _commitType,
          );
          final rate = SizedBox(
            width: stacked ? null : 130,
            child: _field(
              controller: _rateController,
              focusNode: _rateFocus,
              hint: context.flipperL10n.hotelRate,
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              onCommit: _commitRate,
              prefix: 'RWF ',
            ),
          );
          final capacity = _CapacityStepper(
            value: widget.room.capacity,
            onChanged: widget.busy ? null : _setCapacity,
          );
          // A room RRA does not know about cannot have its nights invoiced as
          // accommodation, so the state is on the row rather than buried. A
          // branch that is not on EBM has no such state — showing "not
          // registered" there would nag about something it cannot do.
          final Widget rraBadge = !widget.rraSupported
              ? const SizedBox.shrink()
              : widget.room.isRegisteredWithRra
              ? Tooltip(
                  message: context.flipperL10n.hotelRegisteredWithRra,
                  child: const Icon(
                    Icons.verified_outlined,
                    size: 17,
                    color: HotelTokens.vacantInk,
                  ),
                )
              : IconButton(
                  tooltip: context.flipperL10n.hotelNotRegisteredTapToRegister,
                  onPressed: widget.busy ? null : widget.onRegister,
                  icon: const Icon(
                    Icons.gpp_maybe_outlined,
                    size: 17,
                    color: HotelTokens.dirtyInk,
                  ),
                );

          final delete = IconButton(
            tooltip: widget.locked
                ? context.flipperL10n.hotelCannotDeleteOccupied
                : context.flipperL10n.hotelDeleteRoom,
            onPressed: (widget.busy || widget.locked) ? null : widget.onDelete,
            icon: Icon(
              widget.locked ? Icons.lock_outline : Icons.delete_outline,
              size: 17,
              color: widget.locked ? HotelTokens.ink4 : HotelTokens.ink3,
            ),
          );

          if (stacked) {
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Expanded(child: number),
                    const SizedBox(width: 8),
                    capacity,
                    rraBadge,
                    delete,
                  ],
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    Expanded(child: type),
                    const SizedBox(width: 8),
                    Expanded(child: rate),
                  ],
                ),
              ],
            );
          }

          return Row(
            children: [
              number,
              const SizedBox(width: 10),
              Expanded(child: type),
              const SizedBox(width: 10),
              capacity,
              const SizedBox(width: 10),
              rate,
              rraBadge,
              delete,
            ],
          );
        },
      ),
    );
  }

  Widget _field({
    required TextEditingController controller,
    required FocusNode focusNode,
    required String hint,
    required VoidCallback onCommit,
    String? errorText,
    String? prefix,
    bool bold = false,
    TextInputType? keyboardType,
    List<TextInputFormatter>? inputFormatters,
  }) {
    return Focus(
      focusNode: focusNode,
      onFocusChange: (hasFocus) {
        if (!hasFocus) onCommit();
      },
      child: TextField(
        controller: controller,
        keyboardType: keyboardType,
        inputFormatters: inputFormatters,
        onSubmitted: (_) => onCommit(),
        style: GoogleFonts.outfit(
          fontSize: 14,
          fontWeight: bold ? FontWeight.w800 : FontWeight.w600,
          color: HotelTokens.ink1,
        ),
        decoration: InputDecoration(
          hintText: hint,
          prefixText: prefix,
          errorText: errorText,
          isDense: true,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 10,
            vertical: 10,
          ),
          filled: true,
          fillColor: HotelTokens.surface2,
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(HotelTokens.radiusMd),
            borderSide: const BorderSide(color: HotelTokens.line),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(HotelTokens.radiusMd),
            borderSide: const BorderSide(color: HotelTokens.line),
          ),
        ),
      ),
    );
  }
}

class _CapacityStepper extends StatelessWidget {
  const _CapacityStepper({required this.value, required this.onChanged});

  final int value;
  final ValueChanged<int>? onChanged;

  @override
  Widget build(BuildContext context) {
    return Container(
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      decoration: BoxDecoration(
        color: HotelTokens.surface2,
        borderRadius: BorderRadius.circular(HotelTokens.radiusMd),
        border: Border.all(color: HotelTokens.line),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          _btn(
            Icons.remove,
            value > 1 ? () => onChanged?.call(value - 1) : null,
          ),
          SizedBox(
            width: 42,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                const Icon(
                  Icons.person_outline,
                  size: 13,
                  color: HotelTokens.ink3,
                ),
                const SizedBox(width: 3),
                Text(
                  '$value',
                  style: GoogleFonts.jetBrainsMono(
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                    color: HotelTokens.ink1,
                  ),
                ),
              ],
            ),
          ),
          _btn(Icons.add, value < 12 ? () => onChanged?.call(value + 1) : null),
        ],
      ),
    );
  }

  Widget _btn(IconData icon, VoidCallback? onTap) {
    return SizedBox(
      width: 28,
      height: 40,
      child: IconButton(
        padding: EdgeInsets.zero,
        onPressed: onChanged == null ? null : onTap,
        icon: Icon(
          icon,
          size: 15,
          color: onTap == null ? HotelTokens.ink4 : HotelTokens.ink2,
        ),
      ),
    );
  }
}
