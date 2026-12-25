import 'package:flipper_localize/flipper_localize.dart';
import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperDateField;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flipper_models/helperModels/talker.dart';
import 'package:flipper_ui/snack_bar_utils.dart';
import 'package:flipper_models/db_model_export.dart';
import 'package:supabase_models/brick/models/work_order_material.dart';

import '../../../manual_purchase/amount_input.dart';
import '../../../theme/pos_tokens.dart';
import '../services/work_order_catalog.dart';
import 'production_dialogs.dart';
import 'production_ui.dart';
import 'production_variant_picker.dart';
import 'work_order_materials_field.dart';

/// Create (or edit) a work order: the product to make, the raw materials it
/// uses, planned quantity, target date, optional shift and notes.
///
/// Used by the desktop inline form, the phone bottom sheet and the incoming
/// orders "produce" flow; on phones it is drawn without its own card.
class WorkOrderForm extends ConsumerStatefulWidget {
  const WorkOrderForm({
    Key? key,
    this.workOrderId,
    this.onSubmit,
    this.onCancel,
    this.initialVariantId,
    this.initialVariantName,
    this.initialPlannedQuantity,
  }) : super(key: key);

  final String? workOrderId;
  final Future<void> Function(Map<String, dynamic>)? onSubmit;
  final VoidCallback? onCancel;
  final String? initialVariantId;
  final String? initialVariantName;
  final double? initialPlannedQuantity;

  /// Target dates the form accepts: a week back to a year ahead.
  static DateTime firstTargetDate(DateTime now) =>
      DateUtils.dateOnly(now).subtract(const Duration(days: 7));
  static DateTime lastTargetDate(DateTime now) =>
      DateUtils.dateOnly(now).add(const Duration(days: 365));

  @override
  ConsumerState<WorkOrderForm> createState() => _WorkOrderFormState();
}

class _WorkOrderFormState extends ConsumerState<WorkOrderForm> {
  final _formKey = GlobalKey<FormState>();
  final _plannedQtyController = TextEditingController();
  final _notesController = TextEditingController();
  final TextEditingController _typeAheadController = TextEditingController();

  String? _selectedVariantId;
  Variant? _selectedVariant;
  DateTime _targetDate = DateUtils.dateOnly(DateTime.now());
  String? _selectedShift;
  bool _isSubmitting = false;

  final _plannedFocus = FocusNode();
  final _materialSearchController = TextEditingController();
  final List<MaterialDraft> _materials = [];
  bool _loadingRecipe = false;

  /// Bumped whenever the product changes, so only the latest load counts,
  /// also when the same product is picked again.
  int _productLoad = 0;

  /// Submitting waits for the recipe, so a slow network must not hold it.
  static const _loadLimit = Duration(seconds: 8);

  @override
  void initState() {
    super.initState();
    _plannedFocus.addListener(_onPlannedFocusChange);
    if (widget.initialVariantId != null) {
      _selectedVariantId = widget.initialVariantId;
      _typeAheadController.text = widget.initialVariantName ?? '';
      // Create a temporary variant object for display if we have the name
      if (widget.initialVariantName != null) {
        _selectedVariant = Variant(
          id: widget.initialVariantId!,
          name: widget.initialVariantName!,
          sku: FlipperL10n.current.productionOutputLoadingSku,
          productId: 'temp',
          supplyPrice: 0,
          retailPrice: 0,
          branchId: 'temp',
        );
        // Attempt to fetch full variant details in background
        _fetchFullVariantDetails();
      }
    }
    if (widget.initialPlannedQuantity != null) {
      _plannedQtyController.text = formatAmountForEdit(
        widget.initialPlannedQuantity!,
      );
    }
  }

  Future<void> _fetchFullVariantDetails() async {
    final id = _selectedVariantId;
    if (id == null) return;
    final load = ++_productLoad;
    // Set before the first build: submitting now would leave the recipe out.
    _loadingRecipe = true;
    Variant? variant;
    try {
      variant = await ref
          .read(workOrderCatalogProvider)
          .variant(id)
          .timeout(_loadLimit);
    } catch (e, s) {
      talker.warning('WorkOrderForm: could not load variant details', e, s);
    }
    if (!mounted || load != _productLoad) return;
    if (variant == null) {
      setState(() => _loadingRecipe = false);
      return;
    }
    setState(() => _selectedVariant = variant);
    await _loadRecipe(variant);
  }

  /// The plan as typed, or null while it isn't a quantity.
  double? get _planned {
    final quantity = parseAmount(_plannedQtyController.text);
    return quantity > 0 ? quantity : null;
  }

  void _selectProduct(Variant variant) {
    _typeAheadController.text = variant.name;
    setState(() {
      _selectedVariantId = variant.id;
      _selectedVariant = variant;
      _dropMaterials((m) => m.fromRecipe || m.variant.id == variant.id);
    });
    _loadRecipe(variant);
  }

  void _clearProduct() => setState(() {
    _selectedVariant = null;
    _selectedVariantId = null;
    _productLoad++;
    _loadingRecipe = false;
    _dropMaterials((m) => m.fromRecipe);
  });

  /// Fills in the components of a product made in production. Materials the
  /// user already added stay as they are.
  Future<void> _loadRecipe(Variant product) async {
    final catalog = ref.read(workOrderCatalogProvider);
    final load = ++_productLoad;
    bool current() => mounted && load == _productLoad;
    setState(() => _loadingRecipe = true);
    final added = <MaterialDraft>[];
    try {
      final lines = await catalog.recipe(product).timeout(_loadLimit);
      if (!current()) return;
      setState(() {
        for (final line in lines) {
          if (_materials.any((m) => m.variant.id == line.variant.id)) continue;
          added.add(
            MaterialDraft(
              variant: line.variant,
              perUnit: line.qtyPerUnit,
              fromRecipe: true,
            )..rescale(_planned),
          );
        }
        _materials.addAll(added);
      });
    } catch (e, s) {
      // The materials can still be added by hand.
      talker.warning('WorkOrderForm: could not load the recipe', e, s);
    } finally {
      if (current()) setState(() => _loadingRecipe = false);
    }
    // Stock on hand only informs, so submitting doesn't wait for it.
    await _loadOnHand(added);
  }

  Future<void> _loadOnHand(List<MaterialDraft> drafts) async {
    if (drafts.isEmpty) return;
    try {
      final onHand = await ref
          .read(workOrderCatalogProvider)
          .onHand(drafts.map((d) => d.variant));
      if (!mounted) return;
      setState(() {
        for (final draft in drafts) {
          draft.onHand = onHand[draft.variant.id];
        }
      });
    } catch (e, s) {
      talker.warning('WorkOrderForm: could not read material stock', e, s);
    }
  }

  Future<List<Variant>> _searchMaterials(String search) async {
    final found = await ref
        .read(workOrderCatalogProvider)
        .searchMaterials(search);
    final taken = {
      _selectedVariantId,
      for (final m in _materials) m.variant.id,
    };
    return found.where((v) => !taken.contains(v.id)).toList();
  }

  void _addMaterial(Variant variant) {
    _materialSearchController.clear();
    // A list opened before the last pick can still offer it.
    if (_materials.any((m) => m.variant.id == variant.id)) return;
    final draft = MaterialDraft(variant: variant);
    setState(() => _materials.add(draft));
    _loadOnHand([draft]);
  }

  /// Removes matching drafts. Their controllers go after the frame, once the
  /// fields showing them are gone.
  void _dropMaterials(bool Function(MaterialDraft) test) {
    final dropped = _materials.where(test).toList();
    _materials.removeWhere(test);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      for (final draft in dropped) {
        draft.dispose();
      }
    });
  }

  /// Totals typed before the plan are tied to it once the plan is finished,
  /// not at its first digit ("1" on the way to "10").
  void _onPlannedFocusChange() {
    if (_plannedFocus.hasFocus) return;
    for (final draft in _materials) {
      draft.settle(_planned);
    }
  }

  @override
  void dispose() {
    _plannedQtyController.dispose();
    _notesController.dispose();
    _typeAheadController.dispose();
    _plannedFocus.dispose();
    _materialSearchController.dispose();
    for (final draft in _materials) {
      draft.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isEdit = widget.workOrderId != null;
    final isMobile = MediaQuery.sizeOf(context).width < 600;
    final l10n = context.flipperL10n;
    final now = DateTime.now();

    Widget field(double width, Widget child) =>
        SizedBox(width: isMobile ? double.infinity : width, child: child);

    final form = Form(
      key: _formKey,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Header (desktop only; the bottom sheet has its own)
          if (!isMobile) ...[
            Row(
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: PosTokens.blueTint,
                    borderRadius: BorderRadius.circular(PosTokens.radiusMd),
                  ),
                  child: Icon(
                    isEdit ? Icons.edit_outlined : Icons.add_task_rounded,
                    color: PosTokens.blue,
                    size: 20,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        isEdit
                            ? l10n.productionOutputEditWorkOrder
                            : l10n.productionOutputCreateWorkOrder,
                        style: PosTokens.sectionTitle.copyWith(fontSize: 16),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        l10n.productionOutputFormSubtitle,
                        style: PosTokens.meta,
                      ),
                    ],
                  ),
                ),
                if (widget.onCancel != null)
                  IconButton(
                    icon: const Icon(Icons.close, size: PosTokens.iconMd),
                    color: PosTokens.ink3,
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    onPressed: widget.onCancel,
                  ),
              ],
            ),
            const SizedBox(height: 18),
            const Divider(height: 1, color: PosTokens.line),
            const SizedBox(height: 18),
          ],
          Wrap(
            spacing: 12,
            runSpacing: 16,
            crossAxisAlignment: WrapCrossAlignment.start,
            children: [
              field(320, _buildProductField()),
              field(200, _buildQuantityField()),
              field(
                240,
                FlipperDateField(
                  key: const ValueKey('work-order-target-date'),
                  label: l10n.productionOutputTargetDateRequired,
                  value: _targetDate,
                  firstDate: WorkOrderForm.firstTargetDate(now),
                  lastDate: WorkOrderForm.lastTargetDate(now),
                  onChanged: (date) => setState(() => _targetDate = date),
                ),
              ),
            ],
          ),
          const SizedBox(height: 20),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 784),
            child: WorkOrderMaterialsField(
              materials: _materials,
              searchController: _materialSearchController,
              search: _searchMaterials,
              onAdd: _addMaterial,
              onRemove: (draft) =>
                  setState(() => _dropMaterials((m) => identical(m, draft))),
              onTotalChanged: (draft) =>
                  setState(() => draft.totalEdited(_planned)),
              isLoadingRecipe: _loadingRecipe,
            ),
          ),
          const SizedBox(height: 20),
          _buildShiftField(),
          const SizedBox(height: 16),
          _buildNotesField(),
          const SizedBox(height: 20),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              if (widget.onCancel != null && !isMobile) ...[
                TextButton(
                  style: productionGhostButtonStyle(),
                  onPressed: widget.onCancel,
                  child: Text(l10n.cancel),
                ),
                const SizedBox(width: 8),
              ],
              Expanded(
                flex: isMobile ? 1 : 0,
                child: ElevatedButton.icon(
                  key: const ValueKey('work-order-submit'),
                  // Submitting before the recipe is in would leave parts of it out.
                  onPressed: _isSubmitting || _loadingRecipe
                      ? null
                      : _handleSubmit,
                  style: productionPrimaryButtonStyle().copyWith(
                    minimumSize: const WidgetStatePropertyAll(
                      Size(0, PosTokens.controlHeight + 4),
                    ),
                  ),
                  icon: _isSubmitting
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Icon(isEdit ? Icons.check : Icons.add, size: 18),
                  label: Text(
                    isEdit
                        ? l10n.productionOutputUpdateWorkOrder
                        : l10n.productionOutputCreateWorkOrder,
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );

    if (isMobile) return form;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: productionCardDecoration(),
      child: form,
    );
  }

  Widget _buildProductField() {
    final l10n = context.flipperL10n;
    return ProductionVariantPicker(
      controller: _typeAheadController,
      search: ref.read(workOrderCatalogProvider).searchProducts,
      onSelected: _selectProduct,
      emptyTitle: l10n.productionOutputNoProductsFound,
      emptyHint: l10n.productionOutputNoProductsHint,
      builder: (context, controller, focusNode) {
        if (_selectedVariant != null) {
          // The pick, shown as a filled field with a clear button.
          return InputDecorator(
            decoration:
                productionInputDecoration(
                  label: l10n.productionOutputProductToMake,
                ).copyWith(
                  prefixIcon: const Icon(
                    Icons.check_circle,
                    size: 18,
                    color: PosTokens.blue,
                  ),
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    color: PosTokens.ink3,
                    tooltip: l10n.clear,
                    onPressed: () {
                      controller.clear();
                      _clearProduct();
                    },
                  ),
                ),
            child: Text(
              _selectedVariant!.name,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: PosTokens.bodyStrong.copyWith(fontSize: 14),
            ),
          );
        }

        return TextFormField(
          key: const ValueKey('work-order-product'),
          controller: controller,
          focusNode: focusNode,
          style: PosTokens.body.copyWith(fontSize: 14),
          decoration: productionInputDecoration(
            label: l10n.productionOutputProductToMake,
            hint: l10n.productionOutputSearchProduct,
            prefixIcon: Icons.search,
          ),
          validator: (value) {
            if (_selectedVariantId == null) {
              return l10n.productionOutputSelectProduct;
            }
            return null;
          },
        );
      },
    );
  }

  Widget _buildQuantityField() {
    final l10n = context.flipperL10n;
    return TextFormField(
      key: const ValueKey('work-order-planned'),
      controller: _plannedQtyController,
      focusNode: _plannedFocus,
      onChanged: (_) => setState(() {
        for (final draft in _materials) {
          draft.rescale(_planned);
        }
      }),
      keyboardType: const TextInputType.numberWithOptions(decimal: true),
      style: PosTokens.body.copyWith(fontSize: 14),
      decoration: productionInputDecoration(
        label: l10n.productionOutputPlannedQuantityRequired,
        hint: '0',
        suffixText: l10n.productionOutputUnits,
        prefixIcon: Icons.numbers,
      ),
      validator: (value) {
        if (value == null || value.isEmpty) {
          return l10n.productionOutputRequired;
        }
        return _planned == null ? l10n.invalidQuantity : null;
      },
    );
  }

  /// Morning / Afternoon / Night as one segmented control; tap the chosen
  /// shift again to clear it (the shift is optional).
  Widget _buildShiftField() {
    final l10n = context.flipperL10n;
    final shifts = <(String, String, IconData)>[
      ('morning', l10n.productionOutputShiftMorning, Icons.wb_twilight),
      (
        'afternoon',
        l10n.productionOutputShiftAfternoon,
        Icons.wb_sunny_outlined,
      ),
      ('night', l10n.productionOutputShiftNight, Icons.nightlight_outlined),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(l10n.productionOutputShiftOptional, style: PosTokens.meta),
        const SizedBox(height: 6),
        SegmentedButton<String>(
          key: const ValueKey('work-order-shift'),
          segments: [
            for (final (value, label, icon) in shifts)
              ButtonSegment<String>(
                value: value,
                label: Text(label),
                icon: Icon(icon, size: 16),
              ),
          ],
          selected: {?_selectedShift},
          emptySelectionAllowed: true,
          showSelectedIcon: false,
          onSelectionChanged: (selection) {
            setState(() {
              _selectedShift = selection.isEmpty ? null : selection.first;
            });
          },
          style: SegmentedButton.styleFrom(
            backgroundColor: PosTokens.surface,
            foregroundColor: PosTokens.ink2,
            selectedBackgroundColor: PosTokens.blueTint,
            selectedForegroundColor: PosTokens.blue,
            side: const BorderSide(color: PosTokens.lineStrong),
            visualDensity: VisualDensity.compact,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(PosTokens.radiusLg),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildNotesField() {
    final l10n = context.flipperL10n;
    return TextFormField(
      controller: _notesController,
      minLines: 2,
      maxLines: 4,
      style: PosTokens.body.copyWith(fontSize: 14),
      decoration: productionInputDecoration(
        label: l10n.productionOutputNotes,
        hint: l10n.productionOutputNotesHint,
      ),
    );
  }

  Future<void> _handleSubmit() async {
    if (_formKey.currentState!.validate() && _selectedVariantId != null) {
      final saveFailedMessage = context.flipperL10n.productionOutputSaveFailed;
      setState(() {
        _isSubmitting = true;
      });

      final planned = _planned!;
      // Submitted with Enter or a tap that never left the plan field.
      for (final draft in _materials) {
        draft.settle(planned);
      }

      final data = {
        'variantId': _selectedVariantId,
        'variantName': _selectedVariant?.name,
        'plannedQuantity': planned,
        'targetDate': _targetDate,
        'shiftId': _selectedShift,
        'notes': _notesController.text.isNotEmpty
            ? _notesController.text
            : null,
        'materials': [
          for (final m in _materials)
            WorkOrderMaterial(
              variantId: m.variant.id,
              name: m.variant.name,
              qtyPerUnit: m.perUnit!,
              unit: m.variant.unit,
            ),
        ],
      };

      try {
        await widget.onSubmit?.call(data);
      } catch (e, s) {
        // The form deliberately stays open on failure — this is the single
        // catch behind every create path (mobile sheet, desktop inline form,
        // and the incoming-orders "produce" flow), so the user has to be told
        // here or the tap looks like it did nothing.
        talker.error('Error submitting work order', e, s);
        if (mounted) {
          showCustomSnackBarUtil(
            context,
            saveFailedMessage,
            type: NotificationType.error,
          );
        }
      } finally {
        if (mounted) {
          setState(() {
            _isSubmitting = false;
          });
        }
      }
    }
  }
}
