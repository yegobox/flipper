import 'package:flipper_dashboard/widgets/device_name_saves.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flipper_dashboard/features/delegations/delegation_computer_picker.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_dashboard/features/delegations/delegation_offline_note.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_models/delegation/delegation_mode.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/providers/device_provider.dart';
import 'package:supabase_models/brick/repository/storage.dart';
import 'package:flipper_services/locator.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:supabase_models/brick/models/device.model.dart';

/// Where this device's receipts are signed and printed, and on which computer.
class TransactionDelegationSettings extends ConsumerStatefulWidget {
  const TransactionDelegationSettings({
    super.key,
    @visibleForTesting this.debugDittoName,
  });

  /// Stands in for the open Ditto's device name, which a test cannot fake.
  final String? debugDittoName;

  @override
  ConsumerState<TransactionDelegationSettings> createState() =>
      _TransactionDelegationSettingsState();
}

class _TransactionDelegationSettingsState
    extends ConsumerState<TransactionDelegationSettings> {
  DelegationMode _mode = DelegationMode.printHere;
  bool _isLoading = true;
  String? _selectedDeviceId;
  final _friendlyNameController = TextEditingController();
  bool _isSavingFriendlyName = false;
  bool _friendlyNameLoaded = false;

  /// The name last loaded or saved; the field differs from it only while the
  /// user has unsaved edits.
  String _shownName = '';

  /// This till's device id, once [_loadFriendlyName] has read it.
  String? _deviceId;

  @override
  void dispose() {
    DeviceNameSaves.saved.removeListener(_onNameSaved);
    _friendlyNameController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    DeviceNameSaves.saved.addListener(_onNameSaved);
    _loadSettings();
    _loadFriendlyName();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      final branchId = getIt<LocalStorage>().getBranchId();
      if (branchId == null) return;

      ref.invalidate(devicesForBranchProvider(branchId: branchId));

      // Desktop self-registration sets thisDeviceId after post-login setup;
      // wait briefly (same race as delegation cron) then reload the list.
      for (var attempt = 0; attempt < 10; attempt++) {
        if (!mounted) return;
        if (getIt<LocalStorage>().getThisDeviceId() != null) break;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (!mounted) return;
      ref.invalidate(devicesForBranchProvider(branchId: branchId));
      setState(() {});
      // There was no id to look the name up with before.
      if (!_friendlyNameLoaded) await _loadFriendlyName();
    });
  }

  Future<void> _loadFriendlyName() async {
    final branchId = getIt<LocalStorage>().getBranchId();
    final thisDeviceId = getIt<LocalStorage>().getThisDeviceId();
    if (branchId == null || thisDeviceId == null) return;
    _deviceId = thisDeviceId;

    try {
      // A save from an earlier Settings screen may still be running.
      await DeviceNameSaves.settled(thisDeviceId);
      final devices = await ProxyService.legacyStrategy.getDevicesByBranch(
        branchId: branchId,
      );
      final current = devices
          .where((device) => device.id == thisDeviceId)
          .firstOrNull;
      if (!mounted) return;
      _showName(current?.friendlyName ?? '');
      setState(() => _friendlyNameLoaded = true);
    } catch (_) {
      if (mounted) setState(() => _friendlyNameLoaded = true);
    }
  }

  /// Shows [name] unless the user has typed something not yet saved.
  void _showName(String name) {
    final typed = _friendlyNameController.text.trim();
    if (typed == _shownName.trim() || typed == name) {
      _friendlyNameController.text = name;
    }
    _shownName = name;
  }

  void _onNameSaved() {
    final saved = DeviceNameSaves.saved.value;
    if (saved == null || !mounted) return;
    if (saved.deviceId != _deviceId) return;
    _showName(saved.name);
  }

  void _loadSettings() {
    _mode = DelegationMode.of(getIt<LocalStorage>());
    _selectedDeviceId = getIt<LocalStorage>().selectedDelegationDeviceId();
    _isLoading = false;
  }

  Future<void> _saveFriendlyName() async {
    final branchId = getIt<LocalStorage>().getBranchId();
    final thisDeviceId = getIt<LocalStorage>().getThisDeviceId();
    if (branchId == null || thisDeviceId == null) return;

    // Capture before the first await: the panel can close mid-save.
    final container = ProviderScope.containerOf(context, listen: false);
    final trimmed = _friendlyNameController.text.trim();
    setState(() => _isSavingFriendlyName = true);
    try {
      // One save at a time per device, so an older name never lands last.
      await DeviceNameSaves.run(
        thisDeviceId,
        trimmed,
        () => DeviceNameSaves.rename(
          friendlyName: trimmed.isEmpty ? null : trimmed,
          lookup: () async =>
              (await ProxyService.legacyStrategy.getDevicesByBranch(
                branchId: branchId,
              )).where((d) => d.id == thisDeviceId).firstOrNull,
          write: ProxyService.strategy.upsertDevice,
        ),
      );
      container.invalidate(devicesForBranchProvider(branchId: branchId));

      if (mounted) {
        showSuccessNotification(
          context,
          context.flipperL10n.printDelegationDeviceNameSaved,
          duration: const Duration(seconds: 2),
        );
      }
    } catch (e) {
      if (mounted) {
        showErrorNotification(
          context,
          context.flipperL10n.printDelegationDeviceNameSaveFailed(e.toString()),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isSavingFriendlyName = false);
      }
    }
  }

  Future<void> _selectDevice(Device device) async {
    final box = getIt<LocalStorage>();
    // Before the first await: the panel can close while this is saved.
    final container = ProviderScope.containerOf(context, listen: false);
    try {
      await box.writeString(
        key: 'selectedDelegationDeviceId',
        value: device.id,
      );
      // The till says where a receipt went without looking the device up.
      await box.writeString(
        key: 'selectedDelegationDeviceName',
        value: device.displayLabel,
      );
      container.invalidate(delegationTargetProvider);
      if (!mounted) return;
      setState(() => _selectedDeviceId = device.id);
    } catch (e) {
      if (!mounted) return;
      showErrorNotification(
        context,
        context.flipperL10n.printDelegationSelectDeviceError(e.toString()),
      );
    }
  }

  Future<void> _chooseMode(DelegationMode mode) async {
    setState(() => _isLoading = true);
    // Read before the await: the side menu must follow the saved value even
    // if the panel is gone by then.
    final container = ProviderScope.containerOf(context, listen: false);
    final menu = ref.read(transactionDelegationEnabledProvider.notifier);
    try {
      await mode.save(getIt<LocalStorage>());
      container.invalidate(signsElsewhereProvider);
      menu.state = mode != DelegationMode.printHere;
      if (mounted) setState(() => _mode = mode);
    } catch (e) {
      if (mounted) {
        showErrorNotification(
          context,
          context.flipperL10n.errorMessage(e.toString()),
        );
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  bool _isDesktopPlatform() {
    return !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.linux);
  }

  Future<void> _deleteDevice(Device device, String name) async {
    final branchId = getIt<LocalStorage>().getBranchId();
    if (branchId == null) return;
    final l10n = context.flipperL10n;
    // The panel can close before the computer is removed.
    final container = ProviderScope.containerOf(context, listen: false);

    showDeletionConfirmationSnackBar(
      context,
      [device],
      (_) => name,
      () async {
        try {
          final deleted = Device(
            id: device.id,
            linkingCode: device.linkingCode,
            deviceName: device.deviceName,
            friendlyName: device.friendlyName,
            deviceVersion: device.deviceVersion,
            pubNubPublished: device.pubNubPublished,
            phone: device.phone,
            branchId: device.branchId,
            businessId: device.businessId,
            userId: device.userId,
            defaultApp: device.defaultApp,
            deletedAt: DateTime.now().toUtc(),
          );
          await ProxyService.strategy.upsertDevice(deleted);
          container.invalidate(devicesForBranchProvider(branchId: branchId));

          // As saved, not as this panel shows it: it may be closed, and
          // another computer chosen since.
          final box = getIt<LocalStorage>();
          if (box.selectedDelegationDeviceId() == device.id) {
            await box.remove(key: 'selectedDelegationDeviceId');
            container.invalidate(delegationTargetProvider);
            if (mounted) setState(() => _selectedDeviceId = null);
          }

          if (mounted) {
            showSuccessNotification(
              context,
              l10n.delegationComputerRemoved(name),
            );
          }
        } catch (e) {
          if (mounted) {
            showErrorNotification(context, l10n.errorWithValue('$e'));
          }
        }
      },
      customTitle: l10n.delegationRemoveComputerTitle,
      customWarning: l10n.delegationRemoveComputerBody,
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return Container(
        decoration: BoxDecoration(
          color: PosTokens.surface,
          borderRadius: BorderRadius.circular(PosTokens.radiusLg),
          border: Border.all(color: PosTokens.line),
        ),
        padding: const EdgeInsets.all(20),
        child: const Center(child: CircularProgressIndicator()),
      );
    }

    return Container(
      decoration: BoxDecoration(
        color: PosTokens.surface,
        borderRadius: BorderRadius.circular(PosTokens.radiusLg),
        border: Border.all(color: PosTokens.line),
      ),
      padding: const EdgeInsets.all(18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: PosTokens.blueTint,
                  borderRadius: BorderRadius.circular(PosTokens.radiusMd),
                ),
                child: const Icon(
                  Icons.print_outlined,
                  size: 24,
                  color: PosTokens.blue,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      context.flipperL10n.printDelegationTitle,
                      style: PosTokens.sectionTitle,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      context.flipperL10n.delegationSettingsIntro,
                      style: PosTokens.body.copyWith(
                        height: 1.4,
                        color: PosTokens.ink3,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          _buildModes(context),
          if (_mode != DelegationMode.printHere) ...[
            const SizedBox(height: 12),
            _buildDeviceSelectionSection(context),
          ],
          // Every computer can print for the others, whatever it does itself.
          if (_isDesktopPlatform()) ...[
            const SizedBox(height: 12),
            _buildThisDeviceSection(context),
          ],
        ],
      ),
    );
  }

  Widget _buildModes(BuildContext context) {
    final l10n = context.flipperL10n;
    return RadioGroup<DelegationMode>(
      groupValue: _mode,
      onChanged: (mode) {
        if (mode != null && mode != _mode) _chooseMode(mode);
      },
      child: Material(
        type: MaterialType.transparency,
        child: Column(
          children: [
            for (final (mode, title, hint) in [
              (
                DelegationMode.printHere,
                l10n.delegationModeHere,
                l10n.delegationModeHereHint,
              ),
              (
                DelegationMode.signAndPrint,
                l10n.delegationModeSign,
                l10n.delegationModeSignHint,
              ),
              (
                DelegationMode.printOnly,
                l10n.delegationModePrint,
                l10n.delegationModePrintHint,
              ),
            ])
              RadioListTile<DelegationMode>(
                value: mode,
                contentPadding: EdgeInsets.zero,
                activeColor: PosTokens.blue,
                title: Text(title, style: PosTokens.bodyStrong),
                subtitle: Text(
                  hint,
                  style: PosTokens.body.copyWith(color: PosTokens.ink3),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildThisDeviceSection(BuildContext context) {
    final thisDeviceId = getIt<LocalStorage>().getThisDeviceId();
    final dittoName =
        widget.debugDittoName ?? ProxyService.ditto.dittoInstance?.deviceName;
    final branchId = getIt<LocalStorage>().getBranchId();

    talker.info(
      '[delegation-settings] thisDeviceId=$thisDeviceId '
      'dittoDeviceName=$dittoName branchId=$branchId '
      'selectedDelegationDeviceId=${getIt<LocalStorage>().selectedDelegationDeviceId()}',
    );

    return Material(
      color: PosTokens.surface2,
      borderRadius: BorderRadius.circular(PosTokens.radiusMd),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: PosTokens.surface,
                    borderRadius: BorderRadius.circular(PosTokens.radiusMd),
                  ),
                  child: const Icon(
                    Icons.computer_rounded,
                    color: PosTokens.blue,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    context.flipperL10n.delegationNameComputer,
                    style: PosTokens.sectionTitle,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              '${context.flipperL10n.delegationNameComputerHint} '
              '${context.flipperL10n.delegationReceivesHint}',
              style: PosTokens.body.copyWith(
                height: 1.4,
                color: PosTokens.ink2,
              ),
            ),
            const SizedBox(height: 12),
            if (thisDeviceId == null)
              Text(
                context.flipperL10n.printDelegationDeviceIdMissing,
                style: PosTokens.body.copyWith(color: PosTokens.warnInk),
              )
            else ...[
              FlowyTextField(
                controller: _friendlyNameController,
                autoFocus: false,
                readOnly: !_friendlyNameLoaded || _isSavingFriendlyName,
                hintText: context.flipperL10n.printDelegationFriendlyNameHint,
                keyboardType: TextInputType.text,
                textInputAction: TextInputAction.done,
                onSubmitted: (_) => _saveFriendlyName(),
                enableBorderColor: PosTokens.lineStrong,
                borderRadius: PosTokens.cardRadius,
                decoration: InputDecoration(
                  filled: true,
                  fillColor: PosTokens.surface,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 12,
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: PosTokens.cardRadius,
                    borderSide: const BorderSide(color: PosTokens.lineStrong),
                  ),
                  focusedBorder: OutlineInputBorder(
                    borderRadius: PosTokens.cardRadius,
                    borderSide: BorderSide(color: PosTokens.blue),
                  ),
                  hintStyle: PosTokens.body.copyWith(color: PosTokens.ink4),
                ),
              ),
              const SizedBox(height: 10),
              Align(
                alignment: Alignment.centerRight,
                child: FlipperButton(
                  text: context.flipperL10n.save,
                  width: 108,
                  height: 40,
                  radius: PosTokens.radiusMd,
                  color: PosTokens.blue,
                  isLoading: _isSavingFriendlyName,
                  onPressed: _friendlyNameLoaded && !_isSavingFriendlyName
                      ? _saveFriendlyName
                      : null,
                ),
              ),
              ExpansionTile(
                tilePadding: EdgeInsets.zero,
                shape: const Border(),
                title: Text(
                  context.flipperL10n.delegationDeviceDetails,
                  style: PosTokens.body.copyWith(color: PosTokens.ink2),
                ),
                expandedCrossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (dittoName != null)
                    Text(
                      context.flipperL10n.printDelegationDeviceName(dittoName),
                      style: PosTokens.body.copyWith(color: PosTokens.ink3),
                    ),
                  _DeviceIdRow(deviceId: thisDeviceId),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildDeviceSelectionSection(BuildContext context) {
    final branchId = getIt<LocalStorage>().getBranchId();

    if (branchId == null) {
      return const SizedBox.shrink();
    }

    final devicesAsync = ref.watch(
      devicesForBranchProvider(branchId: branchId),
    );

    return Material(
      color: PosTokens.surface2,
      borderRadius: BorderRadius.circular(PosTokens.radiusMd),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: PosTokens.surface,
                    borderRadius: BorderRadius.circular(PosTokens.radiusMd),
                  ),
                  child: const Icon(
                    Icons.devices_rounded,
                    color: PosTokens.blue,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  context.flipperL10n.delegationChooseComputer,
                  style: PosTokens.sectionTitle,
                ),
              ],
            ),
            const SizedBox(height: 12),
            devicesAsync.when(
              data: (devices) {
                final thisDeviceId = getIt<LocalStorage>().getThisDeviceId();
                final targetDevices = otherComputers(devices, thisDeviceId);

                talker.info(
                  '[delegation-settings] branch devices=${devices.length} '
                  'targetDesktops=${targetDevices.length} thisDeviceId=$thisDeviceId',
                );

                if (targetDevices.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: Text(
                      context.flipperL10n.delegationNoComputers,
                      style: PosTokens.body.copyWith(color: PosTokens.ink3),
                    ),
                  );
                }

                final chosen = targetDevices
                    .where((device) => device.id == _selectedDeviceId)
                    .firstOrNull;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DelegationComputerPicker(
                      branchId: branchId,
                      computers: targetDevices,
                      selectedId: _selectedDeviceId,
                      onSelected: _selectDevice,
                      actionFor: (device) => IconButton(
                        visualDensity: VisualDensity.compact,
                        tooltip: context.flipperL10n.delegationRemoveComputer,
                        icon: const Icon(
                          Icons.delete_outline,
                          size: 18,
                          color: PosTokens.lossInk,
                        ),
                        onPressed: () => _deleteDevice(
                          device,
                          computerLabel(device, targetDevices),
                        ),
                      ),
                    ),
                    if (chosen != null) ...[
                      const SizedBox(height: 8),
                      DelegationTestPrint(
                        key: ValueKey(chosen.id),
                        branchId: branchId,
                        computer: chosen,
                        from: _shownName.isEmpty ? 'Flipper' : _shownName,
                      ),
                    ],
                  ],
                );
              },
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(16.0),
                  child: CircularProgressIndicator(),
                ),
              ),
              error: (error, stack) => Padding(
                padding: const EdgeInsets.all(8.0),
                child: Text(
                  context.flipperL10n.printDelegationLoadDevicesError(
                    error.toString(),
                  ),
                  style: PosTokens.body.copyWith(color: PosTokens.lossInk),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _DeviceIdRow extends StatelessWidget {
  final String deviceId;

  const _DeviceIdRow({required this.deviceId});

  Future<void> _copy(BuildContext context) async {
    await Clipboard.setData(ClipboardData(text: deviceId));
    if (!context.mounted) return;
    showSuccessNotification(
      context,
      context.flipperL10n.printDelegationCopiedDeviceId(deviceId),
      duration: const Duration(seconds: 2),
    );
  }

  @override
  Widget build(BuildContext context) {
    final idStyle = FlipperFonts.mono(fontSize: 12, color: PosTokens.ink1);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: SelectableText(deviceId, style: idStyle)),
        IconButton(
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          tooltip: context.flipperL10n.printDelegationCopyDeviceId,
          icon: Icon(Icons.copy, size: 18, color: PosTokens.ink2),
          onPressed: () => _copy(context),
        ),
      ],
    );
  }
}
