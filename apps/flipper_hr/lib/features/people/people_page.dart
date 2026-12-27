import 'package:flipper_design_system/flipper_design_system.dart'
    show FlipperMessageTone, FlipperMessenger;
import 'package:flipper_hr/features/ui/hr_theme.dart';
import 'package:flipper_hr/features/invite/data/hr_invite.dart';
import 'package:flipper_hr/features/invite/widgets/invite_dialogs.dart';
import 'package:flipper_hr/features/people/data/access_diagnostics.dart';
import 'package:flipper_hr/features/people/data/employee.dart';
import 'package:flipper_hr/features/people/data/money_format.dart';
import 'package:flipper_hr/features/people/data/people_providers.dart';
import 'package:flipper_hr/features/people/data/people_query.dart';
import 'package:flipper_hr/features/people/data/reporting_line.dart';
import 'package:flipper_hr/features/people/widgets/employee_form.dart';
import 'package:flipper_hr/features/people/widgets/status_chip.dart';
import 'package:flipper_hr/features/branding/hr_tokens.dart';
import 'package:flipper_hr/features/ui/hr_ui.dart';
import 'package:flipper_localize/flipper_localize.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Width at which the roster switches from stacked cards to a table.
const _tableBreakpoint = 900.0;

/// HR's people directory: the roster for one branch, with search, status and
/// department filters, and add / edit / status changes.
///
/// Scope arrives as plain ids rather than through flipper_web's selection
/// providers, so this page (and its tests) never pull in the shared auth stack.
class PeoplePage extends ConsumerStatefulWidget {
  const PeoplePage({
    super.key,
    required this.businessId,
    required this.branchId,
    this.branchName,
  });

  final String businessId;
  final String branchId;
  final String? branchName;

  @override
  ConsumerState<PeoplePage> createState() => _PeoplePageState();
}

class _PeoplePageState extends ConsumerState<PeoplePage> {
  final _searchController = TextEditingController();

  /// Id of the person an invite is running for, so their row can show it. One at
  /// a time: the pipeline is three network hops and a second concurrent run
  /// against the same record would race on `user_id`.
  String? _invitingId;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  DateTime get _today => ref.read(hrClockProvider)();

  Future<void> _openForm({Employee? employee}) async {
    final today = _today;
    final initial =
        employee ??
        Employee.blank(
          businessId: widget.businessId,
          branchId: widget.branchId,
          hireDate: today,
        );

    // The roster is already loaded — the form is opened from it — so the manager
    // choices are computed here rather than fetched again. Read, not watched: a
    // dropdown whose options shifted under the person choosing would be worse
    // than one that is a few seconds stale.
    final managerOptions = managerCandidatesFor(
      roster: ref.read(rosterProvider(widget.branchId)).value ?? const [],
      employee: initial,
    );

    final isNarrow = MediaQuery.sizeOf(context).width < 720;
    final saved = await showHrDialog<Employee>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        final form = EmployeeForm(
          initial: initial,
          today: today,
          managerOptions: managerOptions,
          onCancel: () => Navigator.of(dialogContext).pop(),
          onDiagnose: _showAccessDiagnostic,
          onSubmit: (draft) async {
            final result = await ref.read(peopleActionsProvider).save(draft);
            if (dialogContext.mounted) {
              Navigator.of(dialogContext).pop(result);
            }
          },
        );
        if (isNarrow) return Dialog.fullscreen(child: form);
        return Dialog(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 720, maxHeight: 720),
            child: form,
          ),
        );
      },
    );

    if (saved != null && mounted) {
      _toast(
        employee == null
            ? context.flipperL10n.hrPersonAddedToRoster(saved.fullName)
            : context.flipperL10n.hrSavedChangesTo(saved.fullName),
      );
    }
  }

  /// Invites someone into HR: pick the role, run the pipeline, show the PIN.
  ///
  /// The PIN dialog is not skippable on success — it is the only time the
  /// credential exists in a readable form, and losing it means re-inviting.
  Future<void> _invite(Employee employee) async {
    // The role dialog says what Staff means for this person, and for a supervisor
    // that depends on how many people report to them.
    final directReports = directReportsOf(
      ref.read(rosterProvider(widget.branchId)).value ?? const [],
      employee.id,
    ).length;
    final role = await showInviteRoleDialog(
      context,
      employee: employee,
      directReports: directReports,
    );
    if (role == null || !mounted) return;

    setState(() => _invitingId = employee.id);
    try {
      final HrInvite invite;
      try {
        invite = await ref
            .read(peopleActionsProvider)
            .invite(employee: employee, role: role);
      } finally {
        // Cleared before the PIN dialog opens, not after it closes: the spinner
        // belongs to the network work, and leaving it spinning behind a modal
        // says the invite is still running when it has already finished.
        if (mounted) setState(() => _invitingId = null);
      }
      if (!mounted) return;
      await showInvitePinDialog(
        context,
        invite: invite,
        name: employee.fullName,
      );
    } on HrInviteException catch (e) {
      // The step is worth showing: 'linkEmployee' in particular means the invite
      // itself worked, so the reader should not try to send it again.
      if (mounted) {
        _toast(
          e.step == HrInviteStep.linkEmployee
              ? context.flipperL10n.hrInviteSentNotLinked(e.message)
              : e.message,
          isError: true,
        );
      }
    } catch (e) {
      if (mounted) _toast(_messageOf(e), isError: true);
    }
  }

  Future<void> _changeStatus(Employee employee, EmploymentStatus status) async {
    if (status == EmploymentStatus.terminated) {
      final confirmed = await _confirmTermination(employee);
      if (confirmed != true) return;
    }
    try {
      await ref
          .read(peopleActionsProvider)
          .setStatus(
            employee: employee,
            status: status,
            // The last day is today for a termination and cleared otherwise, so a
            // reactivated person has no stale end date.
            endDate: status == EmploymentStatus.terminated ? _today : null,
          );
      if (mounted) {
        _toast(
          context.flipperL10n.hrPersonIsNowStatus(
            employee.fullName,
            status.label.toLowerCase(),
          ),
        );
      }
    } catch (e) {
      if (mounted) _toast(_messageOf(e), isError: true);
    }
  }

  Future<bool?> _confirmTermination(Employee employee) {
    return showHrDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          context.flipperL10n.hrTerminatePersonTitle(employee.fullName),
        ),
        content: Text(
          context.flipperL10n.hrTerminatePersonBody(formatShortDate(_today)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: Text(context.flipperL10n.cancel),
          ),
          FilledButton(
            key: const Key('confirm-terminate'),
            onPressed: () => Navigator.of(context).pop(true),
            child: Text(context.flipperL10n.hrTerminate),
          ),
        ],
      ),
    );
  }

  /// Shows what the browser is sending and what the server resolves for it.
  /// The only way to tell an RLS predicate that excludes the row from a request
  /// that never carried a session at all.
  Future<void> _showAccessDiagnostic() async {
    final future = ref.read(accessDiagnosticsProvider).load();
    if (!mounted) return;
    await showHrDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(context.flipperL10n.hrAccessDiagnostic),
        content: SizedBox(
          width: 520,
          child: FutureBuilder<AccessReport>(
            future: future,
            builder: (context, snapshot) {
              if (snapshot.connectionState != ConnectionState.done) {
                return const Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: CircularProgressIndicator()),
                );
              }
              final text = snapshot.hasError
                  ? context.flipperL10n.hrDiagnosticFailed('${snapshot.error}')
                  : snapshot.data!.toReport();
              return SingleChildScrollView(
                child: SelectableText(
                  text,
                  key: const Key('access-diagnostic-report'),
                  style: const TextStyle(fontFamily: 'monospace', height: 1.5),
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: Text(context.flipperL10n.close),
          ),
        ],
      ),
    );
  }

  void _toast(String message, {bool isError = false}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    messenger?.showFlipperMessage(
      message,
      tone: isError ? FlipperMessageTone.error : FlipperMessageTone.info,
    );
  }

  String _messageOf(Object error) => error
      .toString()
      .replaceFirst('EmployeeRepositoryException: ', '')
      .replaceFirst('Exception: ', '');

  @override
  Widget build(BuildContext context) {
    final roster = ref.watch(rosterProvider(widget.branchId));
    final query = ref.watch(peopleQueryProvider);
    final now = ref.watch(hrClockProvider)();

    // One scroll view for the whole page: the tiles and toolbar scroll away
    // with the roster, so a narrow window never has to fit them all at once.
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 1200),
        child: CustomScrollView(
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(
                hrGutter(context),
                hrGutter(context),
                hrGutter(context),
                20,
              ),
              sliver: SliverToBoxAdapter(
                child: _Header(
                  branchName: widget.branchName,
                  onAdd: () => _openForm(),
                ),
              ),
            ),
            ...roster.when(
              loading: () => const [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
              error: (error, _) => [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: _RosterError(
                    message: _messageOf(error),
                    onRetry: () =>
                        ref.invalidate(rosterProvider(widget.branchId)),
                    onDiagnose: _showAccessDiagnostic,
                  ),
                ),
              ],
              data: (people) =>
                  _rosterSlivers(people: people, query: query, now: now),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _rosterSlivers({
    required List<Employee> people,
    required PeopleQuery query,
    required DateTime now,
  }) {
    if (people.isEmpty) {
      return [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _EmptyRoster(onAdd: () => _openForm()),
        ),
      ];
    }

    final visible = applyPeopleQuery(people, query);
    final isTable = MediaQuery.sizeOf(context).width >= _tableBreakpoint;

    return [
      SliverPadding(
        padding: EdgeInsets.symmetric(horizontal: hrGutter(context)),
        sliver: SliverToBoxAdapter(
          child: _SummaryTiles(summary: PeopleSummary.from(people, asOf: now)),
        ),
      ),
      SliverPadding(
        padding: EdgeInsets.fromLTRB(
          hrGutter(context),
          20,
          hrGutter(context),
          16,
        ),
        sliver: SliverToBoxAdapter(
          child: _Toolbar(
            searchController: _searchController,
            query: query,
            departments: departmentsOf(people),
          ),
        ),
      ),
      if (visible.isEmpty)
        SliverFillRemaining(
          hasScrollBody: false,
          child: _NoMatches(
            onClear: () {
              _searchController.clear();
              ref.read(peopleQueryProvider.notifier).clear();
            },
          ),
        )
      else ...[
        SliverPadding(
          padding: EdgeInsets.fromLTRB(
            hrGutter(context),
            0,
            hrGutter(context),
            24,
          ),
          // The table is one panel: header and rows share a border and a
          // corner radius, so a long roster reads as a single object rather
          // than a stack of loose rows. DecoratedSliver keeps the list lazy,
          // which a Card wrapped around a Column would not.
          sliver: _maybePanel(
            enabled: isTable,
            sliver: SliverMainAxisGroup(
              slivers: [
                if (isTable) const SliverToBoxAdapter(child: _TableHeader()),
                SliverList.separated(
                  itemCount: visible.length,
                  separatorBuilder: (_, __) => isTable
                      ? const Divider(height: 1, color: HrTokens.line)
                      : const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final person = visible[index];
                    return _RosterRow(
                      key: Key('employee-row-${person.id}'),
                      employee: person,
                      // Resolved against the whole roster, not the filtered list: a
                      // department filter must not blank out someone's manager.
                      manager: approverFor(roster: people, employee: person),
                      asOf: now,
                      isTable: isTable,
                      onEdit: () => _openForm(employee: person),
                      onChangeStatus: (status) => _changeStatus(person, status),
                      onInvite: _invitingId == null
                          ? () => _invite(person)
                          : null,
                      isInviting: _invitingId == person.id,
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ],
    ];
  }

  /// Wraps the table in a panel; leaves the stacked card layout alone, where
  /// each row is already its own surface.
  Widget _maybePanel({required bool enabled, required Widget sliver}) {
    if (!enabled) return sliver;
    return DecoratedSliver(decoration: HrTokens.panel(), sliver: sliver);
  }
}

class _Header extends StatelessWidget {
  const _Header({required this.branchName, required this.onAdd});

  final String? branchName;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return HrHeaderRow(
      title: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(l10n.hrPeople, style: HrType.display),
          const SizedBox(height: 4),
          Text(
            branchName == null
                ? l10n.hrEveryoneOnThisBranch
                : l10n.hrEveryoneAtBranch(branchName!),
            style: HrType.caption,
          ),
        ],
      ),
      actions: [
        FilledButton.icon(
          key: const Key('people-add'),
          onPressed: onAdd,
          style: hrPrimaryButtonStyle(),
          icon: const Icon(Icons.person_add_alt_1, size: 17),
          label: Text(l10n.hrAddPerson),
        ),
      ],
    );
  }
}

class _SummaryTiles extends StatelessWidget {
  const _SummaryTiles({required this.summary});

  final PeopleSummary summary;

  @override
  Widget build(BuildContext context) {
    final l10n = context.flipperL10n;
    return HrStatGrid(
      tiles: [
        (w) => HrStatTile(
          width: w,
          label: l10n.hrHeadcount,
          value: '${summary.headcount}',
          icon: Icons.groups_outlined,
        ),
        (w) => HrStatTile(
          width: w,
          label: l10n.hrStatusActive,
          value: '${summary.active}',
          icon: Icons.check_circle_outline,
          tone: HrTone.positive,
        ),
        (w) => HrStatTile(
          width: w,
          label: l10n.hrOnLeave,
          value: '${summary.onLeave}',
          icon: Icons.beach_access_outlined,
          tone: summary.onLeave > 0 ? HrTone.warning : HrTone.neutral,
        ),
        (w) => HrStatTile(
          width: w,
          label: l10n.hrNewThisMonth,
          value: '${summary.newThisMonth}',
          icon: Icons.auto_awesome_outlined,
        ),
        (w) => HrStatTile(
          width: w,
          label: l10n.hrMonthlyPayroll,
          value: formatCompactMoney(summary.monthlyPayroll, summary.currency),
          icon: Icons.payments_outlined,
          hint: l10n.hrEstimated,
        ),
      ],
    );
  }
}

class _Toolbar extends ConsumerWidget {
  const _Toolbar({
    required this.searchController,
    required this.query,
    required this.departments,
  });

  final TextEditingController searchController;
  final PeopleQuery query;
  final List<String> departments;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final controller = ref.read(peopleQueryProvider.notifier);
    final l10n = context.flipperL10n;
    final narrow = MediaQuery.sizeOf(context).width < hrPhoneBreakpoint;
    final search = TextField(
      key: const Key('people-search'),
      controller: searchController,
      onChanged: controller.setSearch,
      style: const TextStyle(fontSize: 13.5, color: HrTokens.ink1),
      decoration: _fieldDecoration(hintText: l10n.hrSearchPeopleHint).copyWith(
        prefixIcon: const Icon(Icons.search, size: 18, color: HrTokens.ink3),
        prefixIconConstraints: const BoxConstraints(minWidth: 36),
        suffixIcon: query.search.isEmpty
            ? null
            : IconButton(
                tooltip: l10n.clearSearch,
                icon: const Icon(Icons.clear, size: 16, color: HrTokens.ink3),
                onPressed: () {
                  searchController.clear();
                  controller.setSearch('');
                },
              ),
      ),
    );

    // A phone gets the search on its own line and the filters as a row of
    // chips that open menus — the shape every phone app filters a list with —
    // instead of three desktop selects stacked down the screen.
    if (narrow) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          search,
          const SizedBox(height: 10),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _FilterChip<EmploymentStatus?>(
                  key: const Key('people-status-chip'),
                  icon: Icons.filter_list,
                  label: query.status?.label ?? l10n.hrEmployed,
                  active: query.status != null,
                  options: [
                    (null, l10n.hrEmployed),
                    for (final s in EmploymentStatus.values) (s, s.label),
                  ],
                  onSelected: controller.setStatus,
                ),
                if (departments.isNotEmpty) ...[
                  const SizedBox(width: 8),
                  _FilterChip<String?>(
                    key: const Key('people-department-chip'),
                    icon: Icons.apartment_outlined,
                    label: query.department ?? l10n.hrAllDepartments,
                    active: query.department != null,
                    options: [
                      (null, l10n.hrAllDepartments),
                      for (final d in departments) (d, d),
                    ],
                    onSelected: controller.setDepartment,
                  ),
                ],
                const SizedBox(width: 8),
                _FilterChip<PeopleSort>(
                  key: const Key('people-sort-chip'),
                  icon: Icons.swap_vert,
                  label: query.sort.label,
                  active: false,
                  options: [for (final s in PeopleSort.values) (s, s.label)],
                  onSelected: controller.setSort,
                ),
              ],
            ),
          ),
        ],
      );
    }

    return Wrap(
      spacing: 10,
      runSpacing: 10,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        SizedBox(width: 280, child: search),
        SizedBox(
          width: 180,
          child: DropdownButtonFormField<EmploymentStatus?>(
            key: const Key('people-status-filter'),
            initialValue: query.status,
            isDense: true,
            // Without this the button takes the width of its longest item and
            // overflows the fixed-width box it sits in.
            isExpanded: true,
            decoration: _fieldDecoration(labelText: l10n.hrStatus),
            items: [
              DropdownMenuItem(value: null, child: Text(l10n.hrEmployed)),
              for (final s in EmploymentStatus.values)
                DropdownMenuItem(value: s, child: Text(s.label)),
            ],
            onChanged: controller.setStatus,
          ),
        ),
        if (departments.isNotEmpty)
          SizedBox(
            width: 180,
            child: DropdownButtonFormField<String?>(
              key: const Key('people-department-filter'),
              initialValue: query.department,
              isDense: true,
              isExpanded: true,
              decoration: _fieldDecoration(labelText: l10n.hrDepartment),
              items: [
                DropdownMenuItem(
                  value: null,
                  child: Text(l10n.hrAllDepartments),
                ),
                for (final d in departments)
                  DropdownMenuItem(value: d, child: Text(d)),
              ],
              onChanged: controller.setDepartment,
            ),
          ),
        SizedBox(
          width: 200,
          child: DropdownButtonFormField<PeopleSort>(
            key: const Key('people-sort'),
            initialValue: query.sort,
            isDense: true,
            isExpanded: true,
            decoration: _fieldDecoration(labelText: l10n.hrSortBy),
            items: [
              for (final s in PeopleSort.values)
                DropdownMenuItem(value: s, child: Text(s.label)),
            ],
            onChanged: (v) => v == null ? null : controller.setSort(v),
          ),
        ),
      ],
    );
  }
}

/// A phone filter: a pill showing the current choice, opening a menu of the
/// others.
class _FilterChip<T> extends StatelessWidget {
  const _FilterChip({
    super.key,
    required this.icon,
    required this.label,
    required this.active,
    required this.options,
    required this.onSelected,
  });

  final IconData icon;
  final String label;

  /// Narrowing the list, rather than showing its default.
  final bool active;
  final List<(T, String)> options;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<int>(
      tooltip: '',
      position: PopupMenuPosition.under,
      onSelected: (i) => onSelected(options[i].$1),
      itemBuilder: (_) => [
        for (var i = 0; i < options.length; i++)
          PopupMenuItem(value: i, child: Text(options[i].$2)),
      ],
      child: Container(
        height: 36,
        padding: const EdgeInsets.symmetric(horizontal: 12),
        decoration: BoxDecoration(
          color: active ? HrTokens.accentTint : HrTokens.surface,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: active ? HrTokens.accent : HrTokens.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              icon,
              size: 16,
              color: active ? HrTokens.accent : HrTokens.ink2,
            ),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: active ? HrTokens.accent : HrTokens.ink1,
              ),
            ),
            const SizedBox(width: 2),
            Icon(
              Icons.arrow_drop_down,
              size: 18,
              color: active ? HrTokens.accent : HrTokens.ink3,
            ),
          ],
        ),
      ),
    );
  }
}

/// One shape for every control in the toolbar, so a search box and three
/// selects read as one row of controls rather than four separate widgets.
InputDecoration _fieldDecoration({String? labelText, String? hintText}) {
  OutlineInputBorder border(Color color, [double width = 1]) =>
      OutlineInputBorder(
        borderRadius: BorderRadius.circular(HrTokens.radiusSm),
        borderSide: BorderSide(color: color, width: width),
      );

  return InputDecoration(
    isDense: true,
    labelText: labelText,
    hintText: hintText,
    labelStyle: const TextStyle(fontSize: 13, color: HrTokens.ink3),
    hintStyle: const TextStyle(fontSize: 13.5, color: HrTokens.ink4),
    floatingLabelStyle: const TextStyle(fontSize: 13, color: HrTokens.accent),
    filled: true,
    fillColor: HrTokens.surface,
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
    border: border(HrTokens.border),
    enabledBorder: border(HrTokens.border),
    focusedBorder: border(HrTokens.accent, 1.5),
  );
}

class _TableHeader extends StatelessWidget {
  const _TableHeader();

  @override
  Widget build(BuildContext context) {
    const style = HrType.overline;
    final l10n = context.flipperL10n;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      decoration: const BoxDecoration(
        color: HrTokens.surface2,
        border: Border(bottom: BorderSide(color: HrTokens.line)),
        borderRadius: BorderRadius.vertical(
          top: Radius.circular(HrTokens.radiusLg),
        ),
      ),
      child: Row(
        children: [
          Expanded(flex: 4, child: Text(l10n.name.toUpperCase(), style: style)),
          Expanded(
            flex: 2,
            child: Text(l10n.hrDepartment.toUpperCase(), style: style),
          ),
          Expanded(
            flex: 3,
            child: Text(l10n.hrReportsTo.toUpperCase(), style: style),
          ),
          Expanded(
            flex: 3,
            child: Text(l10n.hrContact.toUpperCase(), style: style),
          ),
          Expanded(
            flex: 2,
            child: Text(l10n.hrTenure.toUpperCase(), style: style),
          ),
          Expanded(
            flex: 3,
            child: Text(l10n.hrBasePay.toUpperCase(), style: style),
          ),
          Expanded(
            flex: 2,
            child: Text(l10n.hrStatus.toUpperCase(), style: style),
          ),
          const SizedBox(width: 48),
        ],
      ),
    );
  }
}

class _RosterRow extends StatelessWidget {
  const _RosterRow({
    super.key,
    required this.employee,
    required this.manager,
    required this.asOf,
    required this.isTable,
    required this.onEdit,
    required this.onChangeStatus,
    required this.onInvite,
    this.isInviting = false,
  });

  final Employee employee;

  /// Who this person reports to, when the line says and that person is on this
  /// branch's roster. Null shows as an em dash — no manager, so their leave falls
  /// to whoever manages the business.
  final Employee? manager;

  final DateTime asOf;
  final bool isTable;
  final VoidCallback onEdit;
  final ValueChanged<EmploymentStatus> onChangeStatus;

  /// Null while another invite is in flight — the pipeline is not safe to run
  /// twice at once, so the action is simply unavailable rather than queued.
  final VoidCallback? onInvite;

  /// True for the row whose invite is running.
  final bool isInviting;

  @override
  Widget build(BuildContext context) {
    final pay =
        '${formatMoney(employee.baseSalary, employee.currency)} '
        '· ${employee.payFrequency.label.toLowerCase()}';
    final tenure = formatTenure(hireDate: employee.hireDate, asOf: asOf);

    if (!isTable) {
      // A phone card: name on its own line, one line of what they do and earn,
      // then status and line manager. Nothing wraps into a paragraph.
      return HrPanel(
        onTap: onEdit,
        padding: const EdgeInsets.fromLTRB(14, 12, 4, 12),
        child: Row(
          children: [
            _Avatar(employee: employee),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    employee.fullName,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: HrType.bodyStrong,
                  ),
                  const SizedBox(height: 2),
                  Text(
                    [
                      if (employee.jobTitle.isNotEmpty) employee.jobTitle,
                      pay,
                    ].join(' · '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: HrType.caption,
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      StatusChip(status: employee.status),
                      if (manager case final manager?) ...[
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            context.flipperL10n.hrReportsToName(
                              manager.fullName,
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: HrType.caption,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            _RowMenu(
              employee: employee,
              onChangeStatus: onChangeStatus,
              onInvite: onInvite,
              isInviting: isInviting,
            ),
          ],
        ),
      );
    }

    return InkWell(
      onTap: onEdit,
      hoverColor: HrTokens.surface2,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          children: [
            Expanded(
              flex: 4,
              child: Row(
                children: [
                  _Avatar(employee: employee),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          employee.fullName,
                          overflow: TextOverflow.ellipsis,
                          style: HrType.bodyStrong,
                        ),
                        Text(
                          employee.jobTitle.isEmpty ? '—' : employee.jobTitle,
                          overflow: TextOverflow.ellipsis,
                          style: HrType.caption,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              flex: 2,
              child: Text(
                employee.department.isEmpty ? '—' : employee.department,
                overflow: TextOverflow.ellipsis,
                style: HrType.body,
              ),
            ),
            Expanded(
              flex: 3,
              child: Text(
                manager?.fullName ?? '—',
                key: Key('employee-manager-${employee.id}'),
                overflow: TextOverflow.ellipsis,
                style: HrType.body,
              ),
            ),
            Expanded(
              flex: 3,
              child: Text(
                employee.phone.isEmpty ? '—' : employee.phone,
                overflow: TextOverflow.ellipsis,
                style: HrType.body,
              ),
            ),
            Expanded(flex: 2, child: Text(tenure, style: HrType.body)),
            Expanded(
              flex: 3,
              child: Text(
                pay,
                overflow: TextOverflow.ellipsis,
                style: HrType.body,
              ),
            ),
            Expanded(
              flex: 2,
              child: Align(
                alignment: Alignment.centerLeft,
                child: StatusChip(status: employee.status),
              ),
            ),
            SizedBox(
              width: 48,
              child: _RowMenu(
                employee: employee,
                onChangeStatus: onChangeStatus,
                onInvite: onInvite,
                isInviting: isInviting,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Avatar extends StatelessWidget {
  const _Avatar({required this.employee});

  final Employee employee;

  @override
  Widget build(BuildContext context) {
    // Seeded on the id, so the same person keeps the same colour on the roster,
    // the approvals queue and the dashboard.
    return HrPersonAvatar(
      initials: employee.initials,
      seed: employee.id,
      radius: 17,
    );
  }
}

/// One row's actions: the status transitions that make sense for this person,
/// plus the HR invite.
///
/// Only sensible transitions are offered: no "mark on leave" for someone already
/// on leave, no "reactivate" for someone active, no "terminate" for someone
/// already terminated. Inviting is offered for anyone still employed — including
/// someone who already has an account, since re-inviting is how a lost PIN is
/// replaced.
class _RowMenu extends StatelessWidget {
  const _RowMenu({
    required this.employee,
    required this.onChangeStatus,
    required this.onInvite,
    this.isInviting = false,
  });

  final Employee employee;
  final ValueChanged<EmploymentStatus> onChangeStatus;
  final VoidCallback? onInvite;
  final bool isInviting;

  @override
  Widget build(BuildContext context) {
    if (isInviting) {
      // Replaces the button rather than sitting beside it: the row's actions are
      // all unavailable until the invite settles, and a spinner in the same slot
      // says so without a second affordance to explain.
      return const SizedBox(
        width: 48,
        height: 40,
        child: Center(
          child: SizedBox(
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
      );
    }
    final invite = onInvite;
    return PopupMenuButton<RosterRowAction>(
      key: Key('people-menu-${employee.id}'),
      tooltip: context.flipperL10n.actions,
      onSelected: (action) => switch (action) {
        RosterRowInvite() => invite?.call(),
        RosterRowStatus(:final status) => onChangeStatus(status),
      },
      itemBuilder: (context) => [
        if (employee.status.isEmployed)
          PopupMenuItem(
            key: const Key('people-menu-invite'),
            value: const RosterRowInvite(),
            enabled: invite != null,
            child: Text(
              employee.hasFlipperAccount
                  ? context.flipperL10n.hrResendHrInvite
                  : context.flipperL10n.hrInviteToHr,
            ),
          ),
        if (employee.status.isEmployed) const PopupMenuDivider(),
        if (employee.status != EmploymentStatus.active)
          PopupMenuItem(
            value: const RosterRowStatus(EmploymentStatus.active),
            child: Text(context.flipperL10n.hrMarkActive),
          ),
        if (employee.status != EmploymentStatus.onLeave &&
            employee.status.isEmployed)
          PopupMenuItem(
            value: const RosterRowStatus(EmploymentStatus.onLeave),
            child: Text(context.flipperL10n.hrMarkOnLeave),
          ),
        if (employee.status != EmploymentStatus.suspended &&
            employee.status.isEmployed)
          PopupMenuItem(
            value: const RosterRowStatus(EmploymentStatus.suspended),
            child: Text(context.flipperL10n.hrSuspend),
          ),
        if (employee.status.isEmployed)
          PopupMenuItem(
            value: const RosterRowStatus(EmploymentStatus.terminated),
            child: Text(context.flipperL10n.hrTerminate),
          ),
      ],
    );
  }
}

/// What a row's overflow menu can ask for. A sealed type rather than a second
/// enum so the status transitions keep carrying their [EmploymentStatus] and the
/// `switch` above stays exhaustive.
sealed class RosterRowAction {
  const RosterRowAction();
}

class RosterRowInvite extends RosterRowAction {
  const RosterRowInvite();

  @override
  bool operator ==(Object other) => other is RosterRowInvite;

  @override
  int get hashCode => (RosterRowInvite).hashCode;
}

class RosterRowStatus extends RosterRowAction {
  const RosterRowStatus(this.status);

  final EmploymentStatus status;

  @override
  bool operator ==(Object other) =>
      other is RosterRowStatus && other.status == status;

  @override
  int get hashCode => status.hashCode;
}

class _EmptyRoster extends StatelessWidget {
  const _EmptyRoster({required this.onAdd});

  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: HrPanel(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                HrEmptyState(
                  icon: Icons.groups_outlined,
                  title: context.flipperL10n.hrNoOneOnBranchYet,
                  message: context.flipperL10n.hrNoOneOnBranchYetMessage,
                ),
                FilledButton.icon(
                  key: const Key('people-empty-add'),
                  onPressed: onAdd,
                  style: hrPrimaryButtonStyle(),
                  icon: const Icon(Icons.person_add_alt_1, size: 17),
                  label: Text(context.flipperL10n.hrAddPerson),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _NoMatches extends StatelessWidget {
  const _NoMatches({required this.onClear});

  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: HrEmptyState(
        icon: Icons.search_off,
        message: context.flipperL10n.hrNoOneMatchesFilters,
        actionLabel: context.flipperL10n.hrClearFilters,
        actionKey: const Key('people-clear-filters'),
        onAction: onClear,
      ),
    );
  }
}

class _RosterError extends StatelessWidget {
  const _RosterError({
    required this.message,
    required this.onRetry,
    this.onDiagnose,
  });

  final String message;
  final VoidCallback onRetry;
  final VoidCallback? onDiagnose;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: HrPanel(
            padding: const EdgeInsets.fromLTRB(24, 8, 24, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                HrEmptyState(icon: Icons.cloud_off, message: message),
                FilledButton(
                  key: const Key('people-retry'),
                  onPressed: onRetry,
                  style: hrPrimaryButtonStyle(),
                  child: Text(context.flipperL10n.hrTryAgain),
                ),
                if (onDiagnose != null)
                  TextButton(
                    key: const Key('people-diagnose'),
                    onPressed: onDiagnose,
                    style: TextButton.styleFrom(foregroundColor: HrTokens.ink3),
                    child: Text(context.flipperL10n.hrWhyWasThisDenied),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
