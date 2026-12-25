import 'package:flipper_dashboard/widgets/device_name_saves.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, kDebugMode, kIsWeb, visibleForTesting;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flipper_dashboard/providers/navigation_providers.dart';
import 'package:flipper_dashboard/theme/pos_tokens.dart';
import 'package:flipper_design_system/flipper_design_system.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_models/providers/device_provider.dart';
import 'package:flipper_services/proxy.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:supabase_models/brick/models/device.model.dart';

const _desktopOperatingSystems = {'windows', 'macos', 'linux'};

bool _isDesktopDeviceRecord(Device device) {
  final platform = device.deviceName?.trim().toLowerCase();
  if (platform == null || platform.isEmpty) return false;
  return _desktopOperatingSystems.contains(platform);
}

String _emptyTargetDevicesMessage({
  required List<Device> devices,
  required String? thisDeviceId,
  required FlipperAppLocalizations l10n,
}) {
  final active = devices.where((d) => d.deletedAt == null).toList();
  if (active.isEmpty) {
    return l10n.printDelegationNoDevicesLoaded;
  }

  final otherActive = active
      .where((device) => device.id != thisDeviceId)
      .toList();
  if (otherActive.isEmpty) {
    return l10n.printDelegationOnlyThisDesktop;
  }

  final nonDesktop = otherActive
      .where((d) => !_isDesktopDeviceRecord(d))
      .length;
  if (nonDesktop == otherActive.length) {
    return l10n.printDelegationNoDesktops;
  }

  return l10n.printDelegationNoOtherDesktops;
}

/// Widget to manage Print Delegation settings
/// Allows users to enable/disable the feature where mobile devices
/// delegate transaction completion to desktop machines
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
  bool _isEnabled = false;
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
      final branchId = ProxyService.box.getBranchId();
      if (branchId == null) return;

      ref.invalidate(devicesForBranchProvider(branchId: branchId));

      // Desktop self-registration sets thisDeviceId after post-login setup;
      // wait briefly (same race as delegation cron) then reload the list.
      for (var attempt = 0; attempt < 10; attempt++) {
        if (!mounted) return;
        if (ProxyService.box.getThisDeviceId() != null) break;
        await Future<void>.delayed(const Duration(milliseconds: 500));
      }
      if (!mounted) return;
      ref.invalidate(devicesForBranchProvider(branchId: branchId));
      setState(() {});
    });
  }

  Future<void> _loadFriendlyName() async {
    final branchId = ProxyService.box.getBranchId();
    final thisDeviceId = ProxyService.box.getThisDeviceId();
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

  Future<void> _loadSettings() async {
    final enabled = ProxyService.box.readBool(
      key: 'enableTransactionDelegation',
    );

    final selectedDeviceId = ProxyService.box.readString(
      key: 'selectedDelegationDeviceId',
    );

    final isEnabled = enabled ?? false;
    ref.read(transactionDelegationEnabledProvider.notifier).state = isEnabled;
    setState(() {
      _isEnabled = isEnabled;
      _selectedDeviceId = selectedDeviceId;
      _isLoading = false;
    });
  }

  Future<void> _saveFriendlyName() async {
    final branchId = ProxyService.box.getBranchId();
    final thisDeviceId = ProxyService.box.getThisDeviceId();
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

  Future<void> _selectDevice(String deviceId) async {
    try {
      await ProxyService.box.writeString(
        key: 'selectedDelegationDeviceId',
        value: deviceId,
      );
      if (!mounted) return;

      setState(() {
        _selectedDeviceId = deviceId;
      });

      if (mounted) {
        showSuccessNotification(
          context,
          context.flipperL10n.printDelegationDeviceSelected,
          duration: const Duration(seconds: 2),
        );
      }
    } catch (e) {
      if (mounted) {
        showErrorNotification(
          context,
          context.flipperL10n.printDelegationSelectDeviceError(e.toString()),
        );
      }
    }
  }

  Future<void> _toggleDelegation(bool value) async {
    setState(() {
      _isLoading = true;
    });

    // Read before the await: the side menu must follow the saved value even
    // if the panel is gone by then.
    final enabled = ref.read(transactionDelegationEnabledProvider.notifier);
    try {
      await ProxyService.box.writeBool(
        key: 'enableTransactionDelegation',
        value: value,
      );

      enabled.state = value;
      if (!mounted) return;
      setState(() {
        _isEnabled = value;
        _isLoading = false;
      });

      if (mounted) {
        showSuccessNotification(
          context,
          value
              ? context.flipperL10n.printDelegationEnabled
              : context.flipperL10n.printDelegationDisabled,
          duration: const Duration(seconds: 2),
        );
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoading = false;
      });
      showErrorNotification(
        context,
        context.flipperL10n.errorMessage(e.toString()),
      );
    }
  }

  bool _isDesktopPlatform() {
    return !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.macOS ||
            defaultTargetPlatform == TargetPlatform.linux);
  }

  bool _isMobilePlatform() {
    return !kIsWeb &&
        (defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS);
  }

  bool _showDebugDeviceActions() {
    return kDebugMode || (ProxyService.box.enableDebug() ?? false);
  }

  Future<void> _deleteDevice(Device device) async {
    final branchId = ProxyService.box.getBranchId();
    if (branchId == null) return;

    showDeletionConfirmationSnackBar(
      context,
      [device],
      (d) => d.displayLabel,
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
          ref.invalidate(devicesForBranchProvider(branchId: branchId));

          if (_selectedDeviceId == device.id) {
            await ProxyService.box.remove(key: 'selectedDelegationDeviceId');
            setState(() => _selectedDeviceId = null);
          }

          if (mounted) {
            showSuccessNotification(context, 'Device deleted');
          }
        } catch (e) {
          if (mounted) {
            showErrorNotification(context, 'Failed to delete device: $e');
          }
        }
      },
      customTitle: 'Delete device?',
      customWarning: 'Removes this device record from the branch (debug only)',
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
                      _getPlatformDescription(),
                      style: PosTokens.body.copyWith(
                        height: 1.4,
                        color: PosTokens.ink3,
                      ),
                    ),
                  ],
                ),
              ),
              Switch(
                value: _isEnabled,
                onChanged: _toggleDelegation,
                activeTrackColor: PosTokens.blue,
                inactiveTrackColor: PosTokens.lineStrong,
                inactiveThumbColor: Colors.white,
                activeThumbColor: Colors.white,
              ),
            ],
          ),
          const SizedBox(height: 14),
          _buildInfoSection(context),
          if (_isDesktopPlatform() && _isEnabled) ...[
            const SizedBox(height: 16),
            _buildThisDeviceSection(context),
            const SizedBox(height: 12),
            _buildDeviceSelectionSection(context),
          ],
          if (_isMobilePlatform() && _isEnabled) ...[
            const SizedBox(height: 16),
            _buildMobileTargetHintSection(context),
          ],
        ],
      ),
    );
  }

  String _getPlatformDescription() {
    final l10n = context.flipperL10n;
    if (_isMobilePlatform()) {
      return l10n.printDelegationMobileDescription;
    } else if (_isDesktopPlatform()) {
      return l10n.printDelegationDesktopDescription;
    }
    return l10n.printDelegationGenericDescription;
  }

  Widget _buildThisDeviceSection(BuildContext context) {
    final thisDeviceId = ProxyService.box.getThisDeviceId();
    final dittoName =
        widget.debugDittoName ?? ProxyService.ditto.dittoInstance?.deviceName;
    final branchId = ProxyService.box.getBranchId();

    talker.info(
      '[delegation-settings] thisDeviceId=$thisDeviceId '
      'dittoDeviceName=$dittoName branchId=$branchId '
      'selectedDelegationDeviceId=${ProxyService.box.selectedDelegationDeviceId()}',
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
                    context.flipperL10n.printDelegationThisDevice,
                    style: PosTokens.sectionTitle,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Text(
              context.flipperL10n.printDelegationThisDeviceHint,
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
              if (dittoName != null) ...[
                Text(
                  context.flipperL10n.printDelegationDeviceName(dittoName),
                  style: PosTokens.body.copyWith(color: PosTokens.ink3),
                ),
                const SizedBox(height: 6),
              ],
              Text(
                context.flipperL10n.printDelegationFriendlyName,
                style: PosTokens.bodyStrong.copyWith(color: PosTokens.ink2),
              ),
              const SizedBox(height: 6),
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
              const SizedBox(height: 12),
              _DeviceIdRow(deviceId: thisDeviceId),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildMobileTargetHintSection(BuildContext context) {
    return Material(
      color: PosTokens.surface2,
      borderRadius: BorderRadius.circular(PosTokens.radiusMd),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          context.flipperL10n.printDelegationMobileTargetHint,
          style: PosTokens.body.copyWith(height: 1.4, color: PosTokens.ink2),
        ),
      ),
    );
  }

  Widget _buildDeviceSelectionSection(BuildContext context) {
    final branchId = ProxyService.box.getBranchId();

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
                  context.flipperL10n.printDelegationDelegateToDesktop,
                  style: PosTokens.sectionTitle,
                ),
              ],
            ),
            const SizedBox(height: 12),
            devicesAsync.when(
              data: (devices) {
                final thisDeviceId = ProxyService.box.getThisDeviceId();
                final targetDevices = devices
                    .where(
                      (device) =>
                          device.deletedAt == null &&
                          device.id != thisDeviceId &&
                          _isDesktopDeviceRecord(device),
                    )
                    .toList();

                talker.info(
                  '[delegation-settings] branch devices=${devices.length} '
                  'targetDesktops=${targetDevices.length} thisDeviceId=$thisDeviceId',
                );

                if (targetDevices.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.all(8.0),
                    child: Text(
                      _emptyTargetDevicesMessage(
                        devices: devices,
                        thisDeviceId: thisDeviceId,
                        l10n: context.flipperL10n,
                      ),
                      style: PosTokens.body.copyWith(color: PosTokens.ink3),
                    ),
                  );
                }

                return RadioGroup<String>(
                  groupValue: _selectedDeviceId,
                  onChanged: (value) {
                    if (value != null) {
                      _selectDevice(value);
                    }
                  },
                  child: Column(
                    children: targetDevices.map((device) {
                      return RadioListTile<String>(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: Row(
                          children: [
                            Expanded(
                              child: Text(
                                device.displayLabel,
                                style: PosTokens.body,
                              ),
                            ),
                            if (_showDebugDeviceActions())
                              IconButton(
                                visualDensity: VisualDensity.compact,
                                padding: EdgeInsets.zero,
                                constraints: const BoxConstraints(
                                  minWidth: 32,
                                  minHeight: 32,
                                ),
                                tooltip: 'Delete device (debug)',
                                icon: Icon(
                                  Icons.delete_outline,
                                  size: 18,
                                  color: PosTokens.lossInk,
                                ),
                                onPressed: () => _deleteDevice(device),
                              ),
                          ],
                        ),
                        subtitle: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (device.friendlyName != null &&
                                device.friendlyName!.trim().isNotEmpty)
                              Text(
                                context.flipperL10n.printDelegationPlatform(
                                  device.deviceName ?? '—',
                                ),
                              ),
                            if (device.phone != null)
                              Text(
                                context.flipperL10n.printDelegationPhone(
                                  '${device.phone}',
                                ),
                              ),
                            _DeviceIdRow(deviceId: device.id, compact: true),
                          ],
                        ),
                        value: device.id,
                        activeColor: PosTokens.blue,
                      );
                    }).toList(),
                  ),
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

  Widget _buildInfoSection(BuildContext context) {
    final l10n = context.flipperL10n;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: PosTokens.blueTint,
        borderRadius: BorderRadius.circular(PosTokens.radiusMd),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(
                Icons.info_outline_rounded,
                size: PosTokens.iconSm,
                color: PosTokens.blue,
              ),
              const SizedBox(width: 8),
              Text(
                l10n.printDelegationHowItWorks,
                style: PosTokens.sectionTitle.copyWith(color: PosTokens.blue),
              ),
            ],
          ),
          const SizedBox(height: 8),
          if (_isMobilePlatform()) ...[
            _buildInfoItem('• ${l10n.printDelegationMobileStep1}'),
            _buildInfoItem('• ${l10n.printDelegationMobileStep2}'),
            _buildInfoItem('• ${l10n.printDelegationMobileStep3}'),
            _buildInfoItem('• ${l10n.printDelegationMobileStep4}'),
          ] else if (_isDesktopPlatform()) ...[
            _buildInfoItem('• ${l10n.printDelegationDesktopStep1}'),
            _buildInfoItem('• ${l10n.printDelegationDesktopStep2}'),
            _buildInfoItem('• ${l10n.printDelegationDesktopStep3}'),
            _buildInfoItem('• ${l10n.printDelegationDesktopStep4}'),
            _buildInfoItem('• ${l10n.printDelegationDesktopStep5}'),
          ],
        ],
      ),
    );
  }

  Widget _buildInfoItem(String text) {
    return Padding(
      padding: const EdgeInsets.only(top: 4),
      child: Text(
        text,
        style: PosTokens.body.copyWith(height: 1.4, color: PosTokens.ink2),
      ),
    );
  }
}

class _DeviceIdRow extends StatelessWidget {
  final String deviceId;
  final bool compact;

  const _DeviceIdRow({required this.deviceId, this.compact = false});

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
    final idStyle = FlipperFonts.mono(
      fontSize: compact ? 11 : 12,
      color: PosTokens.ink1,
    );

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: SelectableText(deviceId, style: idStyle)),
        IconButton(
          visualDensity: VisualDensity.compact,
          padding: EdgeInsets.zero,
          constraints: const BoxConstraints(minWidth: 32, minHeight: 32),
          tooltip: context.flipperL10n.printDelegationCopyDeviceId,
          icon: Icon(
            Icons.copy,
            size: compact ? 16 : 18,
            color: PosTokens.ink2,
          ),
          onPressed: () => _copy(context),
        ),
      ],
    );
  }
}
