import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/users/presentation/viewmodels/user_management_viewmodel.dart';
import '../../domain/entities/academic_models.dart';
import '../viewmodels/academic_viewmodel.dart';

enum _StudentBondFilter { individual, paired }

/// Painel de Gestão Acadêmica:
/// - Alunos & Produção (alunos vinculados às clínicas; clique para ver produção compartilhada do plano de tratamento)
/// - Duplas & Turmas (recrutamento de alunos individuais e formação/edição/separação de duplas)
/// - Semestres Letivos
class AcademicManagementScreen extends ConsumerStatefulWidget {
  const AcademicManagementScreen({super.key});

  @override
  ConsumerState<AcademicManagementScreen> createState() => _AcademicManagementScreenState();
}

class _AcademicManagementScreenState extends ConsumerState<AcademicManagementScreen>
    with SingleTickerProviderStateMixin {
  late final TabController _tabController;
  final _dateFormat = DateFormat('dd/MM/yyyy');
  bool _isRefreshing = false;
  _StudentBondFilter _bondFilter = _StudentBondFilter.individual;
  bool _hasSelectedBondFilter = false;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 3, vsync: this);
  }

  @override
  void dispose() {
    _tabController.dispose();
    super.dispose();
  }

  Future<void> _refreshAll({
    required bool isSupervisor,
    bool showFeedback = false,
  }) async {
    if (_isRefreshing || !mounted) return;
    setState(() => _isRefreshing = true);
    try {
      if (isSupervisor) {
        ref.invalidate(activeUsersLookupProvider);
      }
      await Future.wait<void>([
        ref.read(academicViewModelProvider.notifier).loadAll(),
        ref.read(clinicsViewModelProvider.notifier).refresh(),
      ]);
      if (!mounted) return;
      if (showFeedback) {
        final err = ref.read(academicViewModelProvider).error;
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(
                err != null
                    ? 'Erro ao atualizar dados acadêmicos: ${_extractErrorMessage(err)}'
                    : 'Dados acadêmicos atualizados.',
              ),
              backgroundColor: err != null ? Colors.red : Colors.green,
              duration: Duration(seconds: err != null ? 5 : 2),
            ),
          );
      }
    } finally {
      if (mounted) setState(() => _isRefreshing = false);
    }
  }

  String _extractErrorMessage(Object error) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map) {
        final msg = (data['message'] ?? data['Message'])?.toString().trim();
        if (msg != null && msg.isNotEmpty) return msg;
      } else if (data is String && data.trim().isNotEmpty) {
        return data.trim();
      }
    }
    return error.toString().replaceFirst('Exception: ', '');
  }

  Future<void> _runMutation(
    Future<void> Function() action, {
    required String successMessage,
  }) async {
    try {
      await action();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(successMessage), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(_extractErrorMessage(e)),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 5),
          ),
        );
      }
    }
  }

  Future<bool> _confirmAction(
    BuildContext context, {
    required String title,
    required String message,
    String confirmLabel = 'Remover',
    Color? confirmColor = Colors.red,
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            style: confirmColor != null ? FilledButton.styleFrom(backgroundColor: confirmColor) : null,
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(confirmLabel),
          ),
        ],
      ),
    );
    return result == true;
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(academicViewModelProvider);
    final notifier = ref.read(academicViewModelProvider.notifier);
    final user = ref.watch(authViewModelProvider).user;
    final role = user?.role;
    final isSupervisor = role == UserRole.admin || role == UserRole.coordenador || role == UserRole.professor;
    final clinics = ref.watch(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[];
    final usersLookup = isSupervisor
        ? (ref.watch(activeUsersLookupProvider).valueOrNull ?? const <User>[])
        : const <User>[];
    final students = usersLookup.where((u) => u.isActive && u.role == UserRole.aluno).toList();
    final isBusy = _isRefreshing || state.isLoading;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Gestão Acadêmica'),
        actions: [
          IconButton(
            icon: isBusy
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.refresh),
            tooltip: 'Atualizar dados acadêmicos',
            onPressed: isBusy ? null : () => _refreshAll(isSupervisor: isSupervisor, showFeedback: true),
          ),
        ],
        bottom: TabBar(
          controller: _tabController,
          tabs: const [
            Tab(icon: Icon(Icons.school_rounded), text: 'Alunos & Produção'),
            Tab(icon: Icon(Icons.groups_rounded), text: 'Duplas & Turmas'),
            Tab(icon: Icon(Icons.calendar_month_rounded), text: 'Semestres'),
          ],
        ),
      ),
      body: Column(
        children: [
          _buildFiltersBar(context, state, notifier, clinics),
          if (isBusy && state.semesters.isNotEmpty)
            const LinearProgressIndicator(minHeight: 2),
          if (state.error != null)
            MaterialBanner(
              content: Text('Erro ao carregar dados acadêmicos: ${state.error}'),
              actions: [
                TextButton(
                  onPressed: isBusy ? null : () => _refreshAll(isSupervisor: isSupervisor, showFeedback: true),
                  child: const Text('Tentar novamente'),
                ),
              ],
            ),
          Expanded(
            child: state.isLoading && state.semesters.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabController,
                    children: [
                      RefreshIndicator(
                        onRefresh: () => _refreshAll(isSupervisor: isSupervisor),
                        child: _buildStudentsProductionTab(
                          context,
                          state,
                          notifier,
                          clinics,
                          isSupervisor,
                        ),
                      ),
                      RefreshIndicator(
                        onRefresh: () => _refreshAll(isSupervisor: isSupervisor),
                        child: _buildPairsTab(context, state, notifier, clinics, students, isSupervisor),
                      ),
                      RefreshIndicator(
                        onRefresh: () => _refreshAll(isSupervisor: isSupervisor),
                        child: _buildSemestersTab(context, state, notifier, isSupervisor),
                      ),
                    ],
                  ),
          ),
        ],
      ),
    );
  }

  Widget _buildFiltersBar(
    BuildContext context,
    AcademicState state,
    AcademicViewModel notifier,
    List<Clinic> clinics,
  ) {
    final cs = Theme.of(context).colorScheme;
    final rawSemesterId = state.selectedSemester?.id;
    final safeSemesterId = rawSemesterId != null && state.semesters.any((s) => s.id == rawSemesterId)
        ? rawSemesterId
        : null;
    final rawClinicId = state.selectedClinicId;
    final safeClinicId = rawClinicId != null && clinics.any((c) => c.id == rawClinicId)
        ? rawClinicId
        : null;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(bottom: BorderSide(color: cs.outlineVariant)),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 10,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 240,
            child: DropdownButtonFormField<String>(
              key: ValueKey('acad_sem_$safeSemesterId'),
              initialValue: safeSemesterId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Semestre Letivo',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: state.semesters
                  .map((s) => DropdownMenuItem(
                        value: s.id,
                        child: Text(s.isActive ? '${s.name} (Ativo)' : s.name),
                      ))
                  .toList(),
              onChanged: (v) {
                if (v != null) notifier.selectSemester(v);
              },
            ),
          ),
          SizedBox(
            width: 260,
            child: DropdownButtonFormField<String?>(
              key: ValueKey('acad_cli_${safeClinicId ?? 'all'}'),
              initialValue: safeClinicId,
              isExpanded: true,
              decoration: const InputDecoration(
                labelText: 'Disciplina / Clínica',
                isDense: true,
                border: OutlineInputBorder(),
              ),
              items: [
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('Todas as Clínicas'),
                ),
                ...clinics.map((c) => DropdownMenuItem<String?>(
                      value: c.id,
                      child: Text(c.name, overflow: TextOverflow.ellipsis),
                    )),
              ],
              onChanged: (v) => notifier.selectClinic(v),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _confirmAndClearAllPairs(
    BuildContext context,
    AcademicState state,
    AcademicViewModel notifier,
    List<Clinic> clinics,
  ) async {
    final semester = state.selectedSemester;
    if (semester == null) return;
    final clinicId = state.selectedClinicId;
    final clinicName = clinicId != null
        ? clinics.where((c) => c.id == clinicId).map((c) => c.name).firstOrNull
        : null;
    final scopeDesc = clinicName != null
        ? 'da clínica "$clinicName" no semestre ${semester.name}'
        : 'de todas as clínicas no semestre ${semester.name}';

    final confirmed = await _confirmAction(
      context,
      title: 'Remover Todos os Vínculos',
      message:
          'Deseja remover todos os alunos e duplas vinculados $scopeDesc?\n\n'
          'Os prontuários e procedimentos já registrados dos pacientes não serão apagados.',
      confirmLabel: 'Remover Todos',
    );
    if (!confirmed || !mounted) return;
    await _runMutation(
      () async {
        await notifier.clearPairs(
          semesterId: semester.id,
          clinicId: clinicId,
        );
      },
      successMessage: 'Todos os vínculos removidos com sucesso.',
    );
  }

  List<StudentPairProgress> _resolveFormalPairRows(
    AcademicState state,
    List<StudentGoalProgress> allStudentRows,
  ) {
    final fromApi = (state.progress?.pairProgress ?? const <StudentPairProgress>[])
        .where((p) => p.isFormalPair)
        .toList();
    if (fromApi.isNotEmpty) return fromApi;

    // Fallback seguro caso o payload parcial contenha apenas studentProgress
    final grouped = <String, List<StudentGoalProgress>>{};
    for (final row in allStudentRows) {
      if (!row.isInPair) continue;
      final display = row.pairDisplayName!.trim();
      final key = '${row.clinicId}|${display.toLowerCase()}';
      grouped.putIfAbsent(key, () => []).add(row);
    }
    return grouped.entries.map((entry) {
      final members = entry.value;
      final first = members.first;
      final second = members.length > 1 ? members[1] : null;
      return StudentPairProgress(
        pairId: entry.key,
        displayName: first.pairDisplayName!.trim(),
        classGroup: first.classGroup,
        clinicId: first.clinicId,
        clinicName: first.clinicName,
        studentAId: first.studentId,
        studentAName: first.studentName,
        studentAAttendancesTotal: first.effectiveAttendancesTotal,
        studentBId: second?.studentId,
        studentBName: second?.studentName ?? first.partnerName,
        studentBAttendancesTotal: second?.effectiveAttendancesTotal,
        overallPercent: 0,
        goalsMet: 0,
        totalGoals: 0,
        validatedProceduresTotal: 0,
        items: const [],
      );
    }).toList();
  }

  List<StudentGoalProgress> _resolvePairMembers(
    StudentPairProgress pair,
    List<StudentGoalProgress> individualRows,
  ) {
    final members = <StudentGoalProgress>[];
    StudentGoalProgress? findById(String? id) {
      if (id == null || id.trim().isEmpty) return null;
      return individualRows
          .where((r) => r.studentId == id && r.clinicId == pair.clinicId)
          .firstOrNull;
    }

    final aRow = findById(pair.studentAId);
    if (aRow != null) {
      members.add(aRow);
    } else if (pair.studentAName.trim().isNotEmpty) {
      members.add(StudentGoalProgress(
        studentId: pair.studentAId,
        studentName: pair.studentAName.trim(),
        clinicId: pair.clinicId,
        clinicName: pair.clinicName,
        classGroup: pair.classGroup,
        pairDisplayName: pair.displayName,
        partnerName: pair.studentBName,
        overallPercent: 0,
        goalsMet: 0,
        totalGoals: 0,
        attendancesTotal: pair.studentAAttendancesTotal ?? 0,
        validatedProceduresTotal: 0,
        items: const [],
      ));
    }

    final bRow = findById(pair.studentBId);
    if (bRow != null && !members.any((m) => m.studentId == bRow.studentId)) {
      members.add(bRow);
    } else if (pair.studentBName != null &&
        pair.studentBName!.trim().isNotEmpty &&
        !members.any((m) => m.studentName.toLowerCase() == pair.studentBName!.trim().toLowerCase())) {
      members.add(StudentGoalProgress(
        studentId: pair.studentBId ?? '',
        studentName: pair.studentBName!.trim(),
        clinicId: pair.clinicId,
        clinicName: pair.clinicName,
        classGroup: pair.classGroup,
        pairDisplayName: pair.displayName,
        partnerName: pair.studentAName,
        overallPercent: 0,
        goalsMet: 0,
        totalGoals: 0,
        attendancesTotal: pair.studentBAttendancesTotal ?? 0,
        validatedProceduresTotal: 0,
        items: const [],
      ));
    }

    if (members.isEmpty) {
      final normDisplay = pair.displayName.trim().toLowerCase();
      members.addAll(
        individualRows.where((r) =>
            r.clinicId == pair.clinicId &&
            (r.pairDisplayName?.trim().toLowerCase() ?? '') == normDisplay),
      );
    }
    return members;
  }

  Widget _buildAttendanceBadge(BuildContext context, int attendanceCount) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
      decoration: BoxDecoration(
        color: attendanceCount > 0
            ? Colors.green.withValues(alpha: 0.14)
            : cs.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        '$attendanceCount atendimento(s)',
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
          color: attendanceCount > 0 ? Colors.green.shade800 : cs.onSurfaceVariant,
        ),
      ),
    );
  }

  Widget _buildStudentsProductionTab(
    BuildContext context,
    AcademicState state,
    AcademicViewModel notifier,
    List<Clinic> clinics,
    bool isSupervisor,
  ) {
    final individualRows = state.progress?.studentProgress ?? const <StudentGoalProgress>[];
    final formalPairRows = _resolveFormalPairRows(state, individualRows);

    final effectiveFilter = _hasSelectedBondFilter
        ? _bondFilter
        : (individualRows.isEmpty && formalPairRows.isNotEmpty
            ? _StudentBondFilter.paired
            : _StudentBondFilter.individual);

    final isPairMode = effectiveFilter == _StudentBondFilter.paired;
    final hasAnyLinks = individualRows.isNotEmpty || formalPairRows.isNotEmpty || state.pairs.isNotEmpty;
    final cs = Theme.of(context).colorScheme;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 480),
              child: Text(
                isPairMode
                    ? 'Duplas vinculadas às clínicas — somatório dos atendimentos da dupla e contagem individual por integrante.'
                    : 'Alunos vinculados às clínicas — cada paciente atendido pelo responsável em um dia conta como 1 atendimento.',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
            if (isSupervisor && state.selectedSemester != null && hasAnyLinks)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: Colors.red,
                  side: const BorderSide(color: Colors.red),
                ),
                onPressed: () => _confirmAndClearAllPairs(context, state, notifier, clinics),
                icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                label: const Text('Remover todos os vínculos'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            ChoiceChip(
              label: Text('Individual (${individualRows.length})'),
              selected: !isPairMode,
              onSelected: (_) => setState(() {
                _hasSelectedBondFilter = true;
                _bondFilter = _StudentBondFilter.individual;
              }),
            ),
            ChoiceChip(
              label: Text('Dupla (${formalPairRows.length})'),
              selected: isPairMode,
              onSelected: (_) => setState(() {
                _hasSelectedBondFilter = true;
                _bondFilter = _StudentBondFilter.paired;
              }),
            ),
          ],
        ),
        const SizedBox(height: 14),
        if (isPairMode) ...[
          if (formalPairRows.isEmpty)
            Card(
              child: Padding(
                padding: const EdgeInsets.all(20),
                child: Center(
                  child: Text(
                    individualRows.isEmpty
                        ? 'Nenhum aluno vinculado a este semestre/clínica. Use a aba "Duplas & Turmas" para vincular alunos ou formar duplas.'
                        : 'Nenhuma dupla formada para o filtro atual. Use a aba "Duplas & Turmas" para juntar dois alunos em dupla.',
                  ),
                ),
              ),
            )
          else
            ...formalPairRows.map((pair) {
              final members = _resolvePairMembers(pair, individualRows);
              final pairTotalAttendances = members.isNotEmpty
                  ? members.fold<int>(0, (sum, m) => sum + m.effectiveAttendancesTotal)
                  : (pair.attendancesTotal ??
                      ((pair.studentAAttendancesTotal ?? 0) + (pair.studentBAttendancesTotal ?? 0)));
              return Card(
                margin: const EdgeInsets.only(bottom: 12),
                clipBehavior: Clip.antiAlias,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
                      child: Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: cs.secondaryContainer,
                            child: Icon(
                              Icons.groups_outlined,
                              color: cs.onSecondaryContainer,
                            ),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  pair.displayName,
                                  style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                                ),
                                const SizedBox(height: 2),
                                Text(
                                  '${pair.clinicName} • ${pair.classGroup}',
                                  style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 4,
                                  children: [
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: cs.secondaryContainer.withValues(alpha: 0.65),
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        'Dupla',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w600,
                                          color: cs.onSecondaryContainer,
                                        ),
                                      ),
                                    ),
                                    Container(
                                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                      decoration: BoxDecoration(
                                        color: pairTotalAttendances > 0
                                            ? Colors.green.withValues(alpha: 0.14)
                                            : cs.surfaceContainerHighest,
                                        borderRadius: BorderRadius.circular(8),
                                      ),
                                      child: Text(
                                        'Total: $pairTotalAttendances atendimento(s)',
                                        style: TextStyle(
                                          fontSize: 11.5,
                                          fontWeight: FontWeight.w700,
                                          color: pairTotalAttendances > 0
                                              ? Colors.green.shade800
                                              : cs.onSurfaceVariant,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    const Divider(height: 1),
                    for (var i = 0; i < members.length; i++) ...[
                      if (i > 0) Divider(height: 1, indent: 14, endIndent: 14, color: cs.outlineVariant.withValues(alpha: 0.5)),
                      InkWell(
                        onTap: () => _showStudentProductionPopup(context, members[i]),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                          child: Row(
                            children: [
                              Icon(Icons.person_outline, size: 19, color: cs.primary),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Text(
                                  members[i].studentName,
                                  style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600),
                                ),
                              ),
                              _buildAttendanceBadge(context, members[i].effectiveAttendancesTotal),
                              const SizedBox(width: 4),
                              Icon(Icons.chevron_right_rounded, size: 20, color: cs.onSurfaceVariant),
                            ],
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              );
            }),
        ] else ...[
          if (individualRows.isEmpty)
            const Card(
              child: Padding(
                padding: EdgeInsets.all(20),
                child: Center(
                  child: Text(
                    'Nenhum aluno vinculado a este semestre/clínica. Use a aba "Duplas & Turmas" para vincular alunos ou formar duplas.',
                  ),
                ),
              ),
            )
          else
            ...individualRows.map((row) {
              final attendanceCount = row.effectiveAttendancesTotal;
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                clipBehavior: Clip.antiAlias,
                child: InkWell(
                  onTap: () => _showStudentProductionPopup(context, row),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    child: Row(
                      children: [
                        CircleAvatar(
                          backgroundColor: row.isInPair
                              ? cs.secondaryContainer
                              : cs.primaryContainer,
                          child: Icon(
                            row.isInPair ? Icons.groups_outlined : Icons.person_outline,
                            color: row.isInPair
                                ? cs.onSecondaryContainer
                                : cs.onPrimaryContainer,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                row.studentName,
                                style: const TextStyle(fontSize: 15.5, fontWeight: FontWeight.bold),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                '${row.clinicName} • ${row.classGroup}',
                                style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                              ),
                              const SizedBox(height: 4),
                              Wrap(
                                spacing: 6,
                                runSpacing: 4,
                                children: [
                                  Container(
                                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                    decoration: BoxDecoration(
                                      color: row.isInPair
                                          ? cs.secondaryContainer.withValues(alpha: 0.65)
                                          : cs.surfaceContainerHighest,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Text(
                                      row.isInPair
                                          ? 'Dupla: ${row.pairDisplayName}'
                                          : 'Individual',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w600,
                                        color: row.isInPair
                                            ? cs.onSecondaryContainer
                                            : cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                  _buildAttendanceBadge(context, attendanceCount),
                                ],
                              ),
                            ],
                          ),
                        ),
                        Icon(Icons.chevron_right_rounded, color: cs.onSurfaceVariant),
                      ],
                    ),
                  ),
                ),
              );
            }),
        ],
      ],
    );
  }

  List<({String patientName, String dateLabel, List<StudentCompletedProcedure> procedures})>
      _groupProceduresByAttendance(List<StudentCompletedProcedure> procedures) {
    final dateOnlyFormat = DateFormat('dd/MM/yyyy');
    final groups = <String, ({String patientName, String dateLabel, List<StudentCompletedProcedure> procedures})>{};
    for (final proc in procedures) {
      final patientName = (proc.patientName != null && proc.patientName!.trim().isNotEmpty)
          ? proc.patientName!.trim()
          : 'Paciente não informado';
      final patientKey = (proc.patientId != null && proc.patientId!.trim().isNotEmpty)
          ? proc.patientId!.trim().toLowerCase()
          : patientName.toLowerCase();
      final dt = proc.performedAt ?? proc.signedAt;
      final dayKey = dt != null
          ? '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}'
          : 'sem-data';
      final dateLabel = dt != null ? dateOnlyFormat.format(dt) : 'Sem data';
      final groupKey = '$patientKey|$dayKey';
      final existing = groups[groupKey];
      if (existing != null) {
        existing.procedures.add(proc);
      } else {
        groups[groupKey] = (
          patientName: patientName,
          dateLabel: dateLabel,
          procedures: [proc],
        );
      }
    }
    return groups.values.toList();
  }

  Future<void> _showStudentProductionPopup(BuildContext context, StudentGoalProgress row) async {
    final cs = Theme.of(context).colorScheme;
    final dateTimeFormat = DateFormat('dd/MM/yyyy HH:mm');
    final attendanceGroups = _groupProceduresByAttendance(row.completedProcedures);
    final totalAttendances = attendanceGroups.isNotEmpty
        ? attendanceGroups.length
        : row.effectiveAttendancesTotal;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            CircleAvatar(
              backgroundColor: row.isInPair ? cs.secondaryContainer : cs.primaryContainer,
              child: Icon(
                row.isInPair ? Icons.groups_outlined : Icons.person_outline,
                color: row.isInPair ? cs.onSecondaryContainer : cs.onPrimaryContainer,
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(row.studentName, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
                  Text(
                    '${row.clinicName} • ${row.classGroup}',
                    style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                  ),
                  if (row.isInPair)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text(
                        'Dupla: ${row.pairDisplayName}',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: cs.secondary,
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 540,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Produção Individual — Atendimentos Realizados ($totalAttendances)',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: cs.primary),
                ),
                if (row.completedProcedures.isNotEmpty)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '${row.completedProcedures.length} procedimento(s) assinado(s) • 1 atendimento por paciente/dia',
                      style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                    ),
                  ),
                const SizedBox(height: 10),
                if (attendanceGroups.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 18),
                    child: Text(
                      'Nenhum atendimento assinado pelo professor registrado neste semestre para este aluno.',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  )
                else
                  ...attendanceGroups.map((group) {
                    return Card(
                      margin: const EdgeInsets.only(bottom: 12),
                      elevation: 0,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(color: cs.outlineVariant),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(Icons.person_pin_outlined, size: 18, color: cs.primary),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    'Paciente: ${group.patientName}',
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
                                  ),
                                ),
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: Colors.green.withValues(alpha: 0.14),
                                    borderRadius: BorderRadius.circular(8),
                                  ),
                                  child: Text(
                                    group.dateLabel,
                                    style: TextStyle(
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                      color: Colors.green.shade800,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 8),
                            for (var i = 0; i < group.procedures.length; i++) ...[
                              if (i > 0) const Divider(height: 14),
                              Builder(
                                builder: (_) {
                                  final proc = group.procedures[i];
                                  final signedDate = proc.signedAt ?? proc.performedAt;
                                  final obsText = proc.effectiveObservation;
                                  final metaParts = <String>[
                                    if (proc.signedByProfessorName != null &&
                                        proc.signedByProfessorName!.isNotEmpty)
                                      'Assinado por: ${proc.signedByProfessorName}',
                                    if (signedDate != null) dateTimeFormat.format(signedDate),
                                  ];
                                  return Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        children: [
                                          const Icon(Icons.verified_outlined, size: 16, color: Colors.green),
                                          const SizedBox(width: 6),
                                          Expanded(
                                            child: Text(
                                              proc.procedureName,
                                              style: const TextStyle(fontWeight: FontWeight.w700, fontSize: 13.5),
                                            ),
                                          ),
                                          if (proc.toothNumber != null)
                                            Container(
                                              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                                              decoration: BoxDecoration(
                                                color: cs.primaryContainer,
                                                borderRadius: BorderRadius.circular(8),
                                              ),
                                              child: Text(
                                                'Dente ${proc.toothNumber}',
                                                style: TextStyle(
                                                  fontSize: 11,
                                                  fontWeight: FontWeight.bold,
                                                  color: cs.onPrimaryContainer,
                                                ),
                                              ),
                                            ),
                                        ],
                                      ),
                                      const SizedBox(height: 6),
                                      Container(
                                        width: double.infinity,
                                        padding: const EdgeInsets.all(9),
                                        decoration: BoxDecoration(
                                          color: cs.surfaceContainerLow,
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Observação do procedimento',
                                              style: TextStyle(
                                                fontSize: 11,
                                                fontWeight: FontWeight.w700,
                                                color: cs.onSurfaceVariant,
                                              ),
                                            ),
                                            const SizedBox(height: 3),
                                            Text(
                                              obsText.isNotEmpty
                                                  ? obsText
                                                  : 'Sem observação clínica adicional.',
                                              style: TextStyle(fontSize: 13, color: cs.onSurface, height: 1.35),
                                            ),
                                          ],
                                        ),
                                      ),
                                      if (metaParts.isNotEmpty) ...[
                                        const SizedBox(height: 5),
                                        Text(
                                          metaParts.join(' • '),
                                          style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                                        ),
                                      ],
                                    ],
                                  );
                                },
                              ),
                            ],
                          ],
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),
        ),
        actions: [
          FilledButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
  }

  Widget _buildPairsTab(
    BuildContext context,
    AcademicState state,
    AcademicViewModel notifier,
    List<Clinic> clinics,
    List<User> students,
    bool isSupervisor,
  ) {
    final cs = Theme.of(context).colorScheme;
    final studentProgressList = state.progress?.studentProgress ?? const <StudentGoalProgress>[];
    final formalPairs = state.pairs.where((p) => p.isFormalPair).toList();
    final individualEnrollments = state.pairs.where((p) => !p.isFormalPair).toList();

    StudentGoalProgress? findStudentProgress(String clinicId, String studentId) {
      return studentProgressList
          .where((s) => s.clinicId == clinicId && s.studentId == studentId)
          .firstOrNull;
    }

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        Wrap(
          spacing: 8,
          runSpacing: 8,
          alignment: WrapAlignment.spaceBetween,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 420),
              child: const Text(
                'Vincule alunos às clínicas individualmente ou forme duplas (2 alunos). A produção é contabilizada individualmente por responsável.',
                style: TextStyle(fontSize: 13),
              ),
            ),
            if (isSupervisor && state.selectedSemester != null)
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: () => _showEnrollStudentsDialog(
                      context,
                      state,
                      clinics,
                      students,
                      notifier,
                    ),
                    icon: const Icon(Icons.person_add_alt_1_rounded, size: 18),
                    label: const Text('Vincular Alunos'),
                  ),
                  FilledButton.icon(
                    onPressed: () => _showSavePairDialog(
                      context,
                      state: state,
                      clinics: clinics,
                      students: students,
                      notifier: notifier,
                      initialClinicId: state.selectedClinicId,
                      requireSecondStudent: true,
                    ),
                    icon: const Icon(Icons.group_add_rounded, size: 18),
                    label: const Text('Nova Dupla'),
                  ),
                  if (state.pairs.isNotEmpty)
                    OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Colors.red,
                        side: const BorderSide(color: Colors.red),
                      ),
                      onPressed: () => _confirmAndClearAllPairs(context, state, notifier, clinics),
                      icon: const Icon(Icons.delete_sweep_outlined, size: 18),
                      label: const Text('Remover todos os vínculos'),
                    ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (state.pairs.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: Text('Nenhum aluno ou dupla cadastrado para o filtro atual.')),
            ),
          )
        else ...[
          if (formalPairs.isNotEmpty) ...[
            Text(
              'Duplas Formadas (${formalPairs.length})',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: cs.primary),
            ),
            const SizedBox(height: 8),
            ...formalPairs.map((p) {
              final progA = findStudentProgress(p.clinicId, p.studentAId);
              final progB = p.studentBId != null ? findStudentProgress(p.clinicId, p.studentBId!) : null;
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          CircleAvatar(
                            backgroundColor: cs.secondaryContainer,
                            child: Icon(Icons.groups_outlined, color: cs.onSecondaryContainer),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(p.displayName, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15)),
                                Text(
                                  '${p.clinicName} • ${p.classGroup}',
                                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                          if (isSupervisor) ...[
                            IconButton(
                              icon: const Icon(Icons.edit_outlined),
                              tooltip: 'Editar dupla',
                              onPressed: () => _showSavePairDialog(
                                context,
                                state: state,
                                clinics: clinics,
                                students: students,
                                notifier: notifier,
                                editingPair: p,
                                requireSecondStudent: false,
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.link_off_rounded, color: Colors.orange),
                              tooltip: 'Separar dupla',
                              onPressed: () async {
                                final confirmed = await _confirmAction(
                                  context,
                                  title: 'Separar Dupla',
                                  message:
                                      'Deseja separar "${p.displayName}" em dois vínculos individuais na clínica ${p.clinicName}?',
                                  confirmLabel: 'Separar',
                                  confirmColor: Colors.orange.shade800,
                                );
                                if (!confirmed || !mounted) return;
                                await _runMutation(
                                  () => notifier.splitPair(p.id),
                                  successMessage: 'Dupla separada em vínculos individuais.',
                                );
                              },
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline, color: Colors.red),
                              tooltip: 'Remover dupla',
                              onPressed: () async {
                                final confirmed = await _confirmAction(
                                  context,
                                  title: 'Remover Dupla',
                                  message: 'Deseja remover a dupla "${p.displayName}" (${p.clinicName})?',
                                );
                                if (!confirmed || !mounted) return;
                                await _runMutation(
                                  () => notifier.deletePair(p.id),
                                  successMessage: 'Dupla removida com sucesso.',
                                );
                              },
                            ),
                          ],
                        ],
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          ActionChip(
                            avatar: const Icon(Icons.person_outline, size: 16),
                            label: Text('Ver produção: ${p.studentAName}'),
                            onPressed: progA != null ? () => _showStudentProductionPopup(context, progA) : null,
                          ),
                          if (p.studentBName != null && p.studentBName!.isNotEmpty)
                            ActionChip(
                              avatar: const Icon(Icons.person_outline, size: 16),
                              label: Text('Ver produção: ${p.studentBName}'),
                              onPressed: progB != null ? () => _showStudentProductionPopup(context, progB) : null,
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              );
            }),
            const SizedBox(height: 12),
          ],
          if (individualEnrollments.isNotEmpty) ...[
            Text(
              'Alunos Individuais (${individualEnrollments.length})',
              style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: cs.primary),
            ),
            const SizedBox(height: 8),
            ...individualEnrollments.map((p) {
              final matchingProgress = findStudentProgress(p.clinicId, p.studentAId);
              return Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  onTap: matchingProgress != null
                      ? () => _showStudentProductionPopup(context, matchingProgress)
                      : null,
                  leading: CircleAvatar(
                    backgroundColor: cs.primaryContainer,
                    child: Icon(Icons.person_outline, color: cs.onPrimaryContainer),
                  ),
                  title: Text(p.studentAName.isNotEmpty ? p.studentAName : p.displayName,
                      style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text('${p.clinicName} • ${p.classGroup} • Individual'),
                  trailing: isSupervisor
                      ? Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            IconButton(
                              icon: Icon(Icons.group_add_outlined, color: cs.primary),
                              tooltip: 'Juntar em dupla',
                              onPressed: () => _showSavePairDialog(
                                context,
                                state: state,
                                clinics: clinics,
                                students: students,
                                notifier: notifier,
                                initialClinicId: p.clinicId,
                                initialClassGroup: p.classGroup,
                                initialStudentAId: p.studentAId,
                                requireSecondStudent: true,
                              ),
                            ),
                            IconButton(
                              icon: const Icon(Icons.delete_outline, color: Colors.red),
                              tooltip: 'Remover aluno da clínica',
                              onPressed: () async {
                                final confirmed = await _confirmAction(
                                  context,
                                  title: 'Remover Vínculo',
                                  message: 'Deseja remover "${p.displayName}" da clínica ${p.clinicName}?',
                                );
                                if (!confirmed || !mounted) return;
                                await _runMutation(
                                  () => notifier.deletePair(p.id),
                                  successMessage: 'Vínculo acadêmico removido com sucesso.',
                                );
                              },
                            ),
                          ],
                        )
                      : null,
                ),
              );
            }),
          ],
        ],
      ],
    );
  }

  Widget _buildSemestersTab(
    BuildContext context,
    AcademicState state,
    AcademicViewModel notifier,
    bool isSupervisor,
  ) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        if (isSupervisor)
          Align(
            alignment: Alignment.centerRight,
            child: FilledButton.icon(
              onPressed: () => _showCreateSemesterDialog(context, notifier),
              icon: const Icon(Icons.add, size: 18),
              label: const Text('Novo Semestre Letivo'),
            ),
          ),
        const SizedBox(height: 12),
        if (state.semesters.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: Text('Nenhum semestre letivo cadastrado.')),
            ),
          )
        else
          ...state.semesters.map((s) => Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: Icon(
                    s.isActive ? Icons.check_circle : Icons.calendar_today_outlined,
                    color: s.isActive ? Colors.green : null,
                  ),
                  title: Text(s.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                  subtitle: Text('${_dateFormat.format(s.startDate)} até ${_dateFormat.format(s.endDate)}'),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (s.isActive)
                        const Chip(
                          label: Text('Ativo'),
                          backgroundColor: Color(0x2222C55E),
                        )
                      else if (isSupervisor)
                        OutlinedButton(
                          onPressed: () => _runMutation(
                            () => notifier.activateSemester(s.id),
                            successMessage: 'Semestre ${s.name} definido como ativo.',
                          ),
                          child: const Text('Ativar'),
                        ),
                      if (isSupervisor) ...[
                        const SizedBox(width: 4),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.red),
                          tooltip: 'Remover semestre',
                          onPressed: () async {
                            final confirmed = await _confirmAction(
                              context,
                              title: 'Remover Semestre Letivo',
                              message:
                                  'Deseja excluir o semestre "${s.name}"?\n\n'
                                  'Os vínculos de alunos/duplas deste semestre também serão removidos (prontuários e procedimentos dos pacientes serão preservados).',
                            );
                            if (!confirmed || !mounted) return;
                            await _runMutation(
                              () => notifier.deleteSemester(s.id),
                              successMessage: 'Semestre ${s.name} removido com sucesso.',
                            );
                          },
                        ),
                      ],
                    ],
                  ),
                ),
              )),
      ],
    );
  }

  Future<void> _showCreateSemesterDialog(BuildContext context, AcademicViewModel notifier) async {
    final nameCtrl = TextEditingController(text: '${DateTime.now().year}.${DateTime.now().month <= 6 ? 1 : 2}');
    DateTime start = DateTime(DateTime.now().year, DateTime.now().month <= 6 ? 2 : 8, 1);
    DateTime end = DateTime(DateTime.now().year, DateTime.now().month <= 6 ? 7 : 12, 20);
    bool setActive = true;
    String? validationError;

    await showDialog<void>(
      context: context,
      builder: (ctx) => _DialogControllerOwner(
        disposables: [nameCtrl],
        child: StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('Novo Semestre Letivo'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: nameCtrl,
                    decoration: const InputDecoration(labelText: 'Nome (ex.: 2026.2)'),
                  ),
                  const SizedBox(height: 12),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Data de Início'),
                    subtitle: Text(_dateFormat.format(start)),
                    trailing: const Icon(Icons.calendar_today),
                    onTap: () async {
                      final firstDate = DateTime(2020);
                      final lastDate = DateTime(2035);
                      final clampedStart = start.isBefore(firstDate)
                          ? firstDate
                          : (start.isAfter(lastDate) ? lastDate : start);
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: clampedStart,
                        firstDate: firstDate,
                        lastDate: lastDate,
                      );
                      if (picked != null && ctx.mounted) {
                        setDialogState(() {
                          start = picked;
                          validationError = null;
                        });
                      }
                    },
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Data de Término'),
                    subtitle: Text(_dateFormat.format(end)),
                    trailing: const Icon(Icons.calendar_today),
                    onTap: () async {
                      final firstDate = DateTime(2020);
                      final lastDate = DateTime(2035);
                      final clampedEnd = end.isBefore(firstDate)
                          ? firstDate
                          : (end.isAfter(lastDate) ? lastDate : end);
                      final picked = await showDatePicker(
                        context: ctx,
                        initialDate: clampedEnd,
                        firstDate: firstDate,
                        lastDate: lastDate,
                      );
                      if (picked != null && ctx.mounted) {
                        setDialogState(() {
                          end = picked;
                          validationError = null;
                        });
                      }
                    },
                  ),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    title: const Text('Definir como semestre ativo'),
                    value: setActive,
                    onChanged: (v) => setDialogState(() => setActive = v),
                  ),
                  if (validationError != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(
                        validationError!,
                        style: const TextStyle(color: Colors.red, fontSize: 12),
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
              FilledButton(
                onPressed: () async {
                  final name = nameCtrl.text.trim();
                  if (name.isEmpty) {
                    setDialogState(() => validationError = 'Informe o nome do semestre.');
                    return;
                  }
                  if (!end.isAfter(start)) {
                    setDialogState(() => validationError = 'A data de término deve ser posterior à data de início.');
                    return;
                  }
                  Navigator.pop(ctx);
                  await _runMutation(
                    () => notifier.createSemester(
                      name: name,
                      startDate: start,
                      endDate: end,
                      isActive: setActive,
                    ),
                    successMessage: 'Semestre $name cadastrado com sucesso.',
                  );
                },
                child: const Text('Salvar'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _showSavePairDialog(
    BuildContext context, {
    required AcademicState state,
    required List<Clinic> clinics,
    required List<User> students,
    required AcademicViewModel notifier,
    StudentPair? editingPair,
    String? initialClinicId,
    String? initialClassGroup,
    String? initialStudentAId,
    bool requireSecondStudent = true,
  }) async {
    final semesterId = editingPair?.semesterId ?? state.selectedSemester?.id;
    if (semesterId == null) return;

    final clinicOptions = clinics.where((c) => c.isActive).toList();
    if (editingPair != null &&
        editingPair.clinicId.isNotEmpty &&
        !clinicOptions.any((c) => c.id == editingPair.clinicId)) {
      final inactiveMatch = clinics.where((c) => c.id == editingPair.clinicId).firstOrNull;
      clinicOptions.add(
        inactiveMatch != null
            ? Clinic(
                id: inactiveMatch.id,
                name: '${inactiveMatch.name} (inativa)',
                description: inactiveMatch.description,
                isActive: inactiveMatch.isActive,
              )
            : Clinic(
                id: editingPair.clinicId,
                name: editingPair.clinicName.trim().isNotEmpty
                    ? '${editingPair.clinicName.trim()} (inativa)'
                    : 'Clínica (inativa)',
                description: '',
                isActive: false,
              ),
      );
    }

    String? clinicId = (editingPair != null &&
            clinicOptions.any((c) => c.id == editingPair.clinicId))
        ? editingPair.clinicId
        : ((initialClinicId != null && clinicOptions.any((c) => c.id == initialClinicId))
            ? initialClinicId
            : (clinicOptions.isNotEmpty ? clinicOptions.first.id : null));

    // Combina lista de alunos ativos com alunos já presentes em pairs (para não perder opções ao editar)
    final studentMap = <String, String>{
      for (final u in students) u.id: u.name,
    };
    for (final p in state.pairs) {
      if (p.studentAId.isNotEmpty && p.studentAName.isNotEmpty) {
        studentMap.putIfAbsent(p.studentAId, () => p.studentAName);
      }
      if (p.studentBId != null && p.studentBId!.isNotEmpty && p.studentBName != null && p.studentBName!.isNotEmpty) {
        studentMap.putIfAbsent(p.studentBId!, () => p.studentBName!);
      }
    }
    if (editingPair != null) {
      if (editingPair.studentAId.isNotEmpty) {
        studentMap.putIfAbsent(
          editingPair.studentAId,
          () => editingPair.studentAName.trim().isNotEmpty ? editingPair.studentAName.trim() : 'Aluno A',
        );
      }
      if (editingPair.studentBId != null && editingPair.studentBId!.isNotEmpty) {
        studentMap.putIfAbsent(
          editingPair.studentBId!,
          () => (editingPair.studentBName?.trim().isNotEmpty == true)
              ? editingPair.studentBName!.trim()
              : 'Aluno B',
        );
      }
    }

    final sortedStudents = studentMap.entries.toList()
      ..sort((a, b) => a.value.toLowerCase().compareTo(b.value.toLowerCase()));

    String? studentAId = (editingPair != null && studentMap.containsKey(editingPair.studentAId))
        ? editingPair.studentAId
        : (initialStudentAId != null && studentMap.containsKey(initialStudentAId)
            ? initialStudentAId
            : (sortedStudents.isNotEmpty ? sortedStudents.first.key : null));
    String? studentBId = (editingPair?.studentBId != null &&
            studentMap.containsKey(editingPair!.studentBId))
        ? editingPair.studentBId
        : null;
    if (studentBId == studentAId) studentBId = null;

    final classCtrl = TextEditingController(
      text: editingPair?.classGroup ?? initialClassGroup ?? 'Turma A',
    );
    final isEditing = editingPair != null;

    await showDialog<void>(
      context: context,
      builder: (ctx) => _DialogControllerOwner(
        disposables: [classCtrl],
        child: StatefulBuilder(
          builder: (ctx, setDialogState) {
            final individualIdsInClinic = state.pairs
                .where((p) => p.clinicId == clinicId && !p.isFormalPair)
                .map((p) => p.studentAId)
                .toSet();

            final studentBOptions = sortedStudents.where((e) => e.key != studentAId).toList()
              ..sort((a, b) {
                final aFree = individualIdsInClinic.contains(a.key);
                final bFree = individualIdsInClinic.contains(b.key);
                if (aFree != bFree) return aFree ? -1 : 1;
                return a.value.toLowerCase().compareTo(b.value.toLowerCase());
              });

            final safeClinicId = (clinicId != null && clinicOptions.any((c) => c.id == clinicId))
                ? clinicId
                : null;
            final safeStudentAId = (studentAId != null && studentMap.containsKey(studentAId))
                ? studentAId
                : null;
            final safeStudentBId = (studentBId != null && studentBOptions.any((e) => e.key == studentBId))
                ? studentBId
                : null;

            final canSubmit = safeClinicId != null &&
                safeStudentAId != null &&
                (!requireSecondStudent || (safeStudentBId != null && safeStudentBId.isNotEmpty));

            return AlertDialog(
              title: Text(isEditing ? 'Editar Dupla / Turma' : 'Formar Dupla de Alunos'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    DropdownButtonFormField<String>(
                      key: ValueKey('pair_cli_${safeClinicId ?? 'none'}'),
                      initialValue: safeClinicId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Disciplina / Clínica'),
                      items: clinicOptions
                          .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                          .toList(),
                      onChanged: isEditing ? null : (v) => setDialogState(() => clinicId = v),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: classCtrl,
                      decoration: const InputDecoration(labelText: 'Turma (ex.: Turma A - Manhã)'),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      key: ValueKey('pair_stuA_${safeStudentAId ?? 'none'}'),
                      initialValue: safeStudentAId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Aluno A (obrigatório)'),
                      items: sortedStudents
                          .map((e) => DropdownMenuItem(value: e.key, child: Text(e.value)))
                          .toList(),
                      onChanged: (v) => setDialogState(() {
                        studentAId = v;
                        if (studentBId == v) studentBId = null;
                      }),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      key: ValueKey('pair_stuB_${safeStudentBId ?? 'none'}_${safeStudentAId ?? 'none'}'),
                      initialValue: safeStudentBId,
                      isExpanded: true,
                      decoration: InputDecoration(
                        labelText: requireSecondStudent
                            ? 'Aluno B (obrigatório para dupla)'
                            : 'Aluno B (opcional)',
                      ),
                      items: [
                        if (!requireSecondStudent)
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('Atendimento Individual'),
                          ),
                        ...studentBOptions.map((e) => DropdownMenuItem<String?>(
                              value: e.key,
                              child: Text(
                                individualIdsInClinic.contains(e.key)
                                    ? '${e.value} (individual na clínica)'
                                    : e.value,
                                overflow: TextOverflow.ellipsis,
                              ),
                            )),
                      ],
                      onChanged: (v) => setDialogState(() => studentBId = v),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Se algum dos alunos já estiver vinculado individualmente nesta clínica, o sistema unirá automaticamente os dois na mesma dupla (mantendo a contagem de atendimentos individual por responsável).',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Theme.of(ctx).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
                FilledButton(
                  onPressed: canSubmit
                      ? () async {
                          final group = classCtrl.text.trim().isEmpty ? 'Turma Única' : classCtrl.text.trim();
                          Navigator.pop(ctx);
                          if (isEditing) {
                            await _runMutation(
                              () => notifier.updatePair(
                                id: editingPair.id,
                                semesterId: semesterId,
                                clinicId: clinicId!,
                                classGroup: group,
                                studentAId: studentAId!,
                                studentBId: studentBId,
                              ),
                              successMessage: 'Dupla atualizada com sucesso.',
                            );
                          } else {
                            await _runMutation(
                              () => notifier.createPair(
                                semesterId: semesterId,
                                clinicId: clinicId!,
                                classGroup: group,
                                studentAId: studentAId!,
                                studentBId: studentBId,
                              ),
                              successMessage: 'Dupla cadastrada com sucesso!',
                            );
                          }
                        }
                      : null,
                  child: Text(isEditing ? 'Salvar Alterações' : 'Cadastrar Dupla'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _showEnrollStudentsDialog(
    BuildContext context,
    AcademicState state,
    List<Clinic> clinics,
    List<User> students,
    AcademicViewModel notifier,
  ) async {
    final semesterId = state.selectedSemester?.id;
    if (semesterId == null) return;

    final activeClinics = clinics.where((c) => c.isActive).toList();
    String? clinicId = (state.selectedClinicId != null && activeClinics.any((c) => c.id == state.selectedClinicId))
        ? state.selectedClinicId
        : (activeClinics.isNotEmpty ? activeClinics.first.id : null);
    final classCtrl = TextEditingController(text: 'Turma Única');
    final searchCtrl = TextEditingController();
    final selectedStudentIds = <String>{};

    Set<String> enrolledInClinic(String? cId) {
      if (cId == null) return const {};
      final ids = <String>{};
      for (final p in state.pairs) {
        if (p.clinicId == cId && p.isActive) {
          ids.add(p.studentAId);
          if (p.studentBId != null && p.studentBId!.isNotEmpty) {
            ids.add(p.studentBId!);
          }
        }
      }
      return ids;
    }

    final messenger = ScaffoldMessenger.of(context);
    await showDialog<void>(
      context: context,
      builder: (ctx) => _DialogControllerOwner(
        disposables: [classCtrl, searchCtrl],
        child: StatefulBuilder(
          builder: (ctx, setDialogState) {
            final alreadyEnrolled = enrolledInClinic(clinicId);
            final query = searchCtrl.text.trim().toLowerCase();
            final filteredStudents = students
                .where((u) => query.isEmpty || u.name.toLowerCase().contains(query) || u.email.toLowerCase().contains(query))
                .toList()
              ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

            return AlertDialog(
              title: const Text('Vincular Alunos à Clínica'),
              content: SizedBox(
                width: 440,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      key: ValueKey('enroll_cli_${clinicId ?? 'none'}'),
                      initialValue: clinicId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Disciplina / Clínica'),
                      items: activeClinics
                          .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                          .toList(),
                      onChanged: (v) => setDialogState(() {
                        clinicId = v;
                        final enrolled = enrolledInClinic(v);
                        selectedStudentIds.removeWhere(enrolled.contains);
                      }),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: classCtrl,
                      decoration: const InputDecoration(labelText: 'Turma (ex.: Turma A - Manhã)'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: searchCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Filtrar alunos por nome ou e-mail',
                        prefixIcon: Icon(Icons.search, size: 18),
                        isDense: true,
                      ),
                      onChanged: (_) => setDialogState(() {}),
                    ),
                    const SizedBox(height: 10),
                    if (filteredStudents.isEmpty)
                      const Padding(
                        padding: EdgeInsets.symmetric(vertical: 16),
                        child: Text('Nenhum usuário com perfil de Aluno encontrado.'),
                      )
                    else
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 260),
                        child: ListView.builder(
                          shrinkWrap: true,
                          itemCount: filteredStudents.length,
                          itemBuilder: (_, index) {
                            final student = filteredStudents[index];
                            final isEnrolled = alreadyEnrolled.contains(student.id);
                            final isChecked = isEnrolled || selectedStudentIds.contains(student.id);
                            return CheckboxListTile(
                              dense: true,
                              contentPadding: EdgeInsets.zero,
                              value: isChecked,
                              title: Text(student.name),
                              subtitle: Text(
                                isEnrolled ? 'Já vinculado nesta clínica' : student.email,
                                style: TextStyle(
                                  fontSize: 12,
                                  color: isEnrolled ? Colors.green.shade700 : null,
                                ),
                              ),
                              onChanged: isEnrolled
                                  ? null
                                  : (checked) => setDialogState(() {
                                        if (checked == true) {
                                          selectedStudentIds.add(student.id);
                                        } else {
                                          selectedStudentIds.remove(student.id);
                                        }
                                      }),
                            );
                          },
                        ),
                      ),
                  ],
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
                FilledButton(
                  onPressed: (clinicId != null && selectedStudentIds.isNotEmpty)
                      ? () async {
                          final group = classCtrl.text.trim().isEmpty ? 'Turma Única' : classCtrl.text.trim();
                          final ids = selectedStudentIds.toList();
                          Navigator.pop(ctx);
                          try {
                            final res = await notifier.enrollClinicStudents(
                              semesterId: semesterId,
                              clinicId: clinicId!,
                              classGroup: group,
                              studentIds: ids,
                            );
                            if (mounted) {
                              final msg = res.skippedCount > 0
                                  ? '${res.enrolledCount} aluno(s) vinculado(s) (${res.skippedCount} já cadastrado(s)).'
                                  : '${res.enrolledCount} aluno(s) vinculado(s) à clínica com sucesso.';
                              messenger.showSnackBar(
                                SnackBar(content: Text(msg), backgroundColor: Colors.green),
                              );
                            }
                          } catch (e) {
                            if (mounted) {
                              messenger.showSnackBar(
                                SnackBar(
                                  content: Text(_extractErrorMessage(e)),
                                  backgroundColor: Colors.red,
                                  duration: const Duration(seconds: 5),
                                ),
                              );
                            }
                          }
                        }
                      : null,
                  child: Text('Vincular (${selectedStudentIds.length})'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Garante que TextEditingControllers de diálogos só sejam descartados no
/// dispose() do próprio diálogo (após a animação de fechamento da rota).
class _DialogControllerOwner extends StatefulWidget {
  final List<ChangeNotifier> disposables;
  final Widget child;

  const _DialogControllerOwner({
    required this.disposables,
    required this.child,
  });

  @override
  State<_DialogControllerOwner> createState() => _DialogControllerOwnerState();
}

class _DialogControllerOwnerState extends State<_DialogControllerOwner> {
  @override
  void dispose() {
    for (final d in widget.disposables) {
      d.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
