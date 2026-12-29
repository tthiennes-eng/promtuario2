import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/procedures/domain/constants/default_procedures.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/procedures/presentation/viewmodels/procedures_viewmodel.dart';
import 'package:promt/features/users/presentation/viewmodels/user_management_viewmodel.dart';
import '../../domain/entities/academic_models.dart';
import '../viewmodels/academic_viewmodel.dart';

/// Painel de Gestão Acadêmica:
/// - Metas & Progresso (procedimentos assinados/concluídos vinculados ao plano de tratamento)
/// - Duplas & Turmas (Aluno A + Aluno B ou matrícula individual por disciplina/clínica e semestre)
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
        ref.read(proceduresViewModelProvider.notifier).refresh(),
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

  Future<bool> _confirmDelete(BuildContext context, {required String title, required String message}) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Cancelar')),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remover'),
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
    final isAdminOrCoord = role == UserRole.admin || role == UserRole.coordenador;
    final isSupervisor = isAdminOrCoord || role == UserRole.professor;
    final clinics = ref.watch(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[];
    final catalogProcedures = ref.watch(proceduresViewModelProvider).valueOrNull ?? const <Procedure>[];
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
            Tab(icon: Icon(Icons.track_changes_rounded), text: 'Metas & Progresso'),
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
                        child: _buildGoalsProgressTab(
                          context,
                          state,
                          notifier,
                          clinics,
                          catalogProcedures,
                          students,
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
              value: safeSemesterId,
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
              value: safeClinicId,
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

  Widget _buildGoalsProgressTab(
    BuildContext context,
    AcademicState state,
    AcademicViewModel notifier,
    List<Clinic> clinics,
    List<Procedure> catalogProcedures,
    List<User> students,
    bool isSupervisor,
  ) {
    final summary = state.progress;
    final goals = summary?.goals ?? const <AcademicGoal>[];
    final studentRows = summary?.studentProgress ?? const <StudentGoalProgress>[];
    final pairRows = summary?.pairProgress ?? const <StudentPairProgress>[];
    final cs = Theme.of(context).colorScheme;

    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'Produção Mínima Validada por Aluno (contabilizada após assinatura do professor no plano de tratamento)',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
            if (isSupervisor && state.selectedSemester != null)
              FilledButton.icon(
                onPressed: () => _showCreateGoalDialog(
                  context,
                  state,
                  clinics,
                  catalogProcedures,
                  students,
                  notifier,
                  initialClinicId: state.selectedClinicId,
                ),
                icon: const Icon(Icons.add, size: 18),
                label: const Text('Nova Meta'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (goals.isNotEmpty) ...[
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: goals.map((g) {
              final hasStudent = g.studentName != null && g.studentName!.isNotEmpty;
              final procLabel = g.procedureName.trim() == '*' ? 'Qualquer procedimento' : g.procedureName;
              final labelText = hasStudent
                  ? '${g.clinicName} • ${g.studentName}: $procLabel (mín. ${g.requiredCount})'
                  : '${g.clinicName}: $procLabel (mín. ${g.requiredCount})';
              return Chip(
                avatar: Icon(hasStudent ? Icons.person_outline : Icons.flag_outlined, size: 16),
                label: Text(labelText),
                onDeleted: isSupervisor
                    ? () async {
                        final targetDesc = hasStudent ? 'do aluno ${g.studentName} na clínica ${g.clinicName}' : 'da clínica ${g.clinicName}';
                        final confirmed = await _confirmDelete(
                          context,
                          title: 'Remover Meta',
                          message: 'Deseja remover a meta "$procLabel" $targetDesc?',
                        );
                        if (!confirmed || !mounted) return;
                        await _runMutation(
                          () => notifier.deleteGoal(g.id),
                          successMessage: 'Meta removida com sucesso.',
                        );
                      }
                    : null,
              );
            }).toList(),
          ),
          const SizedBox(height: 16),
        ] else
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text(
                'Nenhuma meta mínima cadastrada para este semestre/clínica. '
                'Professores, coordenadores e administradores podem cadastrar metas clicando em "Nova Meta".',
              ),
            ),
          ),
        const SizedBox(height: 8),
        if (studentRows.isNotEmpty)
          ...studentRows.map((row) {
            final pctColor = row.overallPercent >= 100
                ? Colors.green
                : row.overallPercent >= 50
                    ? Colors.amber.shade700
                    : cs.primary;
            final pairSuffix = (row.pairDisplayName != null && row.pairDisplayName!.isNotEmpty)
                ? ' • Dupla: ${row.pairDisplayName}'
                : '';
            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              clipBehavior: Clip.antiAlias,
              child: InkWell(
                onTap: () => _showStudentProceduresPopup(context, row),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  children: [
                                    Flexible(
                                      child: Text(
                                        row.studentName,
                                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                                      ),
                                    ),
                                    const SizedBox(width: 6),
                                    Icon(Icons.open_in_new_rounded, size: 15, color: cs.primary),
                                  ],
                                ),
                                Text(
                                  '${row.clinicName} • ${row.classGroup}$pairSuffix • ${row.validatedProceduresTotal} procedimento(s) validado(s)',
                                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                ),
                              ],
                            ),
                          ),
                          if (isSupervisor && state.selectedSemester != null)
                            Padding(
                              padding: const EdgeInsets.only(right: 8),
                              child: OutlinedButton.icon(
                                onPressed: () => _showCreateGoalDialog(
                                  context,
                                  state,
                                  clinics,
                                  catalogProcedures,
                                  students,
                                  notifier,
                                  initialClinicId: row.clinicId,
                                  initialStudentId: row.studentId,
                                ),
                                icon: const Icon(Icons.add_task_rounded, size: 16),
                                label: const Text('+ Meta'),
                              ),
                            ),
                          Chip(
                            backgroundColor: pctColor.withValues(alpha: 0.14),
                            label: Text(
                              '${row.overallPercent.toStringAsFixed(0)}% (${row.goalsMet}/${row.totalGoals})',
                              style: TextStyle(color: pctColor, fontWeight: FontWeight.bold),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      LinearProgressIndicator(
                        value: (row.overallPercent / 100.0).clamp(0.0, 1.0),
                        minHeight: 8,
                        borderRadius: BorderRadius.circular(6),
                        color: pctColor,
                      ),
                      if (row.items.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        ...row.items.map((item) => Padding(
                              padding: const EdgeInsets.symmetric(vertical: 4),
                              child: Row(
                                children: [
                                  Icon(
                                    item.isMet ? Icons.check_circle : Icons.radio_button_unchecked,
                                    size: 18,
                                    color: item.isMet ? Colors.green : cs.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      item.isIndividual
                                          ? '${item.procedureName == '*' ? 'Qualquer procedimento' : item.procedureName} (Meta individual)'
                                          : (item.procedureName == '*' ? 'Qualquer procedimento' : item.procedureName),
                                    ),
                                  ),
                                  Text(
                                    '${item.completedCount} / ${item.requiredCount} (${item.percent.toStringAsFixed(0)}%)',
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      color: item.isMet ? Colors.green : cs.onSurface,
                                    ),
                                  ),
                                ],
                              ),
                            )),
                      ] else
                        Padding(
                          padding: const EdgeInsets.only(top: 10),
                          child: Text(
                            'Nenhuma meta atribuída a este aluno nesta clínica.',
                            style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                          ),
                        ),
                      const SizedBox(height: 8),
                      Text(
                        'Clique no aluno para ver os procedimentos realizados e suas descrições',
                        style: TextStyle(fontSize: 11.5, color: cs.primary),
                      ),
                    ],
                  ),
                ),
              ),
            );
          })
        else if (pairRows.isNotEmpty)
          ...pairRows.map((row) {
            final pctColor = row.overallPercent >= 100
                ? Colors.green
                : row.overallPercent >= 50
                    ? Colors.amber.shade700
                    : cs.primary;
            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                row.displayName,
                                style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                              ),
                              Text(
                                '${row.clinicName} • ${row.classGroup} • ${row.validatedProceduresTotal} procedimento(s) validado(s)',
                                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                              ),
                            ],
                          ),
                        ),
                        Chip(
                          backgroundColor: pctColor.withValues(alpha: 0.14),
                          label: Text(
                            '${row.overallPercent.toStringAsFixed(0)}% (${row.goalsMet}/${row.totalGoals})',
                            style: TextStyle(color: pctColor, fontWeight: FontWeight.bold),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    LinearProgressIndicator(
                      value: (row.overallPercent / 100.0).clamp(0.0, 1.0),
                      minHeight: 8,
                      borderRadius: BorderRadius.circular(6),
                      color: pctColor,
                    ),
                    if (row.items.isNotEmpty) ...[
                      const SizedBox(height: 12),
                      ...row.items.map((item) => Padding(
                            padding: const EdgeInsets.symmetric(vertical: 4),
                            child: Row(
                              children: [
                                Icon(
                                  item.isMet ? Icons.check_circle : Icons.radio_button_unchecked,
                                  size: 18,
                                  color: item.isMet ? Colors.green : cs.onSurfaceVariant,
                                ),
                                const SizedBox(width: 8),
                                Expanded(child: Text(item.procedureName)),
                                Text(
                                  '${item.completedCount} / ${item.requiredCount}',
                                  style: TextStyle(
                                    fontWeight: FontWeight.bold,
                                    color: item.isMet ? Colors.green : cs.onSurface,
                                  ),
                                ),
                              ],
                            ),
                          )),
                    ],
                  ],
                ),
              ),
            );
          })
        else
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(
                child: Text('Nenhum aluno ou dupla vinculado a este semestre/clínica para exibir progresso.'),
              ),
            ),
          ),
      ],
    );
  }

  Future<void> _showStudentProceduresPopup(BuildContext context, StudentGoalProgress row) async {
    final cs = Theme.of(context).colorScheme;
    final dateTimeFormat = DateFormat('dd/MM/yyyy HH:mm');
    final pctColor = row.overallPercent >= 100
        ? Colors.green
        : row.overallPercent >= 50
            ? Colors.amber.shade700
            : cs.primary;

    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: [
            const CircleAvatar(child: Icon(Icons.person_outline)),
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
                ],
              ),
            ),
            Chip(
              backgroundColor: pctColor.withValues(alpha: 0.14),
              label: Text(
                '${row.overallPercent.toStringAsFixed(0)}%',
                style: TextStyle(color: pctColor, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        content: SizedBox(
          width: 520,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (row.items.isNotEmpty) ...[
                  Text(
                    'Resumo das Metas',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: cs.primary),
                  ),
                  const SizedBox(height: 6),
                  ...row.items.map((item) => Padding(
                        padding: const EdgeInsets.symmetric(vertical: 3),
                        child: Row(
                          children: [
                            Icon(
                              item.isMet ? Icons.check_circle : Icons.radio_button_unchecked,
                              size: 16,
                              color: item.isMet ? Colors.green : cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                item.procedureName == '*' ? 'Qualquer procedimento' : item.procedureName,
                                style: const TextStyle(fontSize: 13),
                              ),
                            ),
                            Text(
                              '${item.completedCount}/${item.requiredCount} (${item.percent.toStringAsFixed(0)}%)',
                              style: TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.bold,
                                color: item.isMet ? Colors.green : cs.onSurface,
                              ),
                            ),
                          ],
                        ),
                      )),
                  const Divider(height: 22),
                ],
                Text(
                  'Procedimentos Realizados (${row.completedProcedures.length})',
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: cs.primary),
                ),
                const SizedBox(height: 8),
                if (row.completedProcedures.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Nenhum procedimento assinado pelo professor registrado neste semestre para este aluno.',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  )
                else
                  ...row.completedProcedures.map((proc) {
                    final date = proc.signedAt ?? proc.performedAt;
                    final metaParts = <String>[
                      if (proc.patientName != null && proc.patientName!.isNotEmpty) 'Paciente: ${proc.patientName}',
                      if (proc.signedByProfessorName != null && proc.signedByProfessorName!.isNotEmpty)
                        'Assinado por: ${proc.signedByProfessorName}',
                      if (date != null) dateTimeFormat.format(date),
                    ];
                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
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
                                const Icon(Icons.verified_outlined, size: 17, color: Colors.green),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    proc.procedureName,
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14),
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
                            Text(
                              proc.description.trim().isNotEmpty
                                  ? proc.description.trim()
                                  : 'Sem descrição clínica adicional.',
                              style: TextStyle(fontSize: 13, color: cs.onSurface),
                            ),
                            if (metaParts.isNotEmpty) ...[
                              const SizedBox(height: 6),
                              Text(
                                metaParts.join(' • '),
                                style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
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
    final studentProgressList = state.progress?.studentProgress ?? const <StudentGoalProgress>[];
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
            const SizedBox(
              width: 420,
              child: Text(
                'Recrute os alunos de cada clínica/disciplina individualmente ou em duplas formais para acompanhar metas e acesso clínico.',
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
                    onPressed: () => _showCreatePairDialog(
                      context,
                      state.selectedSemester!.id,
                      clinics,
                      students,
                      notifier,
                      initialClinicId: state.selectedClinicId,
                    ),
                    icon: const Icon(Icons.group_add_rounded, size: 18),
                    label: const Text('Nova Dupla'),
                  ),
                ],
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (state.pairs.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: Text('Nenhum aluno ou dupla cadastrado para o filtro atual.')),
            ),
          )
        else
          ...state.pairs.map((p) {
            final matchingProgress = studentProgressList
                .where((s) => s.clinicId == p.clinicId && s.studentId == p.studentAId)
                .firstOrNull;
            return Card(
              margin: const EdgeInsets.only(bottom: 10),
              child: ListTile(
                onTap: matchingProgress != null
                    ? () => _showStudentProceduresPopup(context, matchingProgress)
                    : null,
                leading: CircleAvatar(
                  child: Icon(
                    (p.studentBName != null && p.studentBName!.isNotEmpty)
                        ? Icons.groups_outlined
                        : Icons.person_outline,
                  ),
                ),
                title: Text(p.displayName, style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text(
                  '${p.clinicName} • ${p.classGroup}\n'
                  'Aluno A: ${p.studentAName}'
                  '${p.studentBName != null && p.studentBName!.isNotEmpty ? ' • Aluno B: ${p.studentBName}' : ' (Individual)'}',
                ),
                isThreeLine: true,
                trailing: isSupervisor
                    ? IconButton(
                        icon: const Icon(Icons.delete_outline, color: Colors.red),
                        tooltip: 'Remover dupla',
                        onPressed: () async {
                          final confirmed = await _confirmDelete(
                            context,
                            title: 'Remover Dupla',
                            message: 'Deseja remover o vínculo "${p.displayName}" (${p.clinicName})?',
                          );
                          if (!confirmed || !mounted) return;
                          await _runMutation(
                            () => notifier.deletePair(p.id),
                            successMessage: 'Vínculo acadêmico removido com sucesso.',
                          );
                        },
                      )
                    : null,
              ),
            );
          }),
      ],
    );
  }

  Widget _buildSemestersTab(
    BuildContext context,
    AcademicState state,
    AcademicViewModel notifier,
    bool isAdminOrCoord,
  ) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16),
      children: [
        if (isAdminOrCoord)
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
                      else if (isAdminOrCoord)
                        OutlinedButton(
                          onPressed: () => _runMutation(
                            () => notifier.activateSemester(s.id),
                            successMessage: 'Semestre ${s.name} definido como ativo.',
                          ),
                          child: const Text('Ativar'),
                        ),
                      if (isAdminOrCoord) ...[
                        const SizedBox(width: 4),
                        IconButton(
                          icon: const Icon(Icons.delete_outline, color: Colors.red),
                          tooltip: 'Remover semestre',
                          onPressed: () async {
                            final confirmed = await _confirmDelete(
                              context,
                              title: 'Remover Semestre Letivo',
                              message:
                                  'Deseja remover o semestre "${s.name}"? A exclusão só será permitida se não houver duplas/alunos ou metas vinculadas.',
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
    final nameCtrl = TextEditingController();
    final now = DateTime.now();
    DateTime start = DateTime(now.year, now.month, now.day);
    DateTime end = start.add(const Duration(days: 150));
    bool setActive = true;
    String? validationError;

    await showDialog<void>(
      context: context,
      builder: (ctx) => _DialogControllerOwner(
        disposables: [nameCtrl],
        child: StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('Novo Semestre Letivo'),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  decoration: const InputDecoration(labelText: 'Nome (ex.: 2026.2)'),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: start,
                            firstDate: DateTime(2020),
                            lastDate: DateTime(2040),
                          );
                          if (picked != null) {
                            setDialogState(() {
                              start = DateTime(picked.year, picked.month, picked.day);
                              validationError = null;
                            });
                          }
                        },
                        child: Text('Início: ${_dateFormat.format(start)}'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          final picked = await showDatePicker(
                            context: ctx,
                            initialDate: end,
                            firstDate: DateTime(2020),
                            lastDate: DateTime(2040),
                          );
                          if (picked != null) {
                            setDialogState(() {
                              end = DateTime(picked.year, picked.month, picked.day);
                              validationError = null;
                            });
                          }
                        },
                        child: Text('Fim: ${_dateFormat.format(end)}'),
                      ),
                    ),
                  ],
                ),
                if (validationError != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      validationError!,
                      style: TextStyle(color: Theme.of(ctx).colorScheme.error, fontSize: 12),
                    ),
                  ),
                CheckboxListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Definir como semestre ativo'),
                  value: setActive,
                  onChanged: (v) => setDialogState(() => setActive = v ?? true),
                ),
              ],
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

  Future<void> _showCreatePairDialog(
    BuildContext context,
    String semesterId,
    List<Clinic> clinics,
    List<User> students,
    AcademicViewModel notifier, {
    String? initialClinicId,
  }) async {
    final activeClinics = clinics.where((c) => c.isActive).toList();
    String? clinicId = (initialClinicId != null && activeClinics.any((c) => c.id == initialClinicId))
        ? initialClinicId
        : (activeClinics.isNotEmpty ? activeClinics.first.id : null);
    String? studentAId = students.isNotEmpty ? students.first.id : null;
    String? studentBId;
    final classCtrl = TextEditingController(text: 'Turma A');

    await showDialog<void>(
      context: context,
      builder: (ctx) => _DialogControllerOwner(
        disposables: [classCtrl],
        child: StatefulBuilder(
          builder: (ctx, setDialogState) => AlertDialog(
            title: const Text('Nova Dupla / Turma'),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  DropdownButtonFormField<String>(
                    value: clinicId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Disciplina / Clínica'),
                    items: activeClinics
                        .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                        .toList(),
                    onChanged: (v) => setDialogState(() => clinicId = v),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: classCtrl,
                    decoration: const InputDecoration(labelText: 'Turma (ex.: Turma A - Manhã)'),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: studentAId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Aluno A (obrigatório)'),
                    items: students
                        .map((u) => DropdownMenuItem(value: u.id, child: Text(u.name)))
                        .toList(),
                    onChanged: (v) => setDialogState(() {
                      studentAId = v;
                      if (studentBId == v) studentBId = null;
                    }),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String?>(
                    value: studentBId,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Aluno B (opcional)'),
                    items: [
                      const DropdownMenuItem<String?>(value: null, child: Text('Atendimento Individual')),
                      ...students
                          .where((u) => u.id != studentAId)
                          .map((u) => DropdownMenuItem<String?>(value: u.id, child: Text(u.name))),
                    ],
                    onChanged: (v) => setDialogState(() => studentBId = v),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
              FilledButton(
                onPressed: (clinicId != null && studentAId != null)
                    ? () async {
                        final group = classCtrl.text.trim().isEmpty ? 'Turma Única' : classCtrl.text.trim();
                        Navigator.pop(ctx);
                        await _runMutation(
                          () => notifier.createPair(
                            semesterId: semesterId,
                            clinicId: clinicId!,
                            classGroup: group,
                            studentAId: studentAId!,
                            studentBId: studentBId,
                          ),
                          successMessage: 'Dupla acadêmica cadastrada com sucesso.',
                        );
                      }
                    : null,
                child: const Text('Cadastrar Dupla'),
              ),
            ],
          ),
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
                      value: clinicId,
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
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text(msg), backgroundColor: Colors.green),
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

  Future<void> _showCreateGoalDialog(
    BuildContext context,
    AcademicState state,
    List<Clinic> clinics,
    List<Procedure> catalogProcedures,
    List<User> students,
    AcademicViewModel notifier, {
    String? initialClinicId,
    String? initialStudentId,
  }) async {
    final semesterId = state.selectedSemester?.id;
    if (semesterId == null) return;

    final activeClinics = clinics.where((c) => c.isActive).toList();
    String? clinicId = (initialClinicId != null && activeClinics.any((c) => c.id == initialClinicId))
        ? initialClinicId
        : (activeClinics.isNotEmpty ? activeClinics.first.id : null);

    // Monta mapa de alunos disponíveis combinando activeUsersLookupProvider e alunos já presentes em pairs/progress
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
    for (final s in state.progress?.studentProgress ?? const <StudentGoalProgress>[]) {
      if (s.studentId.isNotEmpty && s.studentName.isNotEmpty) {
        studentMap.putIfAbsent(s.studentId, () => s.studentName);
      }
    }

    String? selectedStudentId =
        (initialStudentId != null && studentMap.containsKey(initialStudentId)) ? initialStudentId : null;

    const customProcedureKey = '__custom_procedure__';
    List<String> buildProcedureOptions(String? cId) {
      final seenLower = <String>{};
      final options = <String>[];
      void addOption(String raw) {
        final trimmed = raw.trim();
        if (trimmed.isEmpty) return;
        if (seenLower.add(trimmed.toLowerCase())) {
          options.add(trimmed);
        }
      }

      // 1) Procedimentos do catálogo cuja categoria corresponde à clínica selecionada
      if (cId != null && cId.isNotEmpty) {
        final clinicNameLower = activeClinics
            .where((c) => c.id == cId)
            .map((c) => c.name.trim().toLowerCase())
            .firstOrNull;
        if (clinicNameLower != null && clinicNameLower.isNotEmpty) {
          for (final p in catalogProcedures) {
            final catLower = p.category.trim().toLowerCase();
            if (catLower.isNotEmpty &&
                (catLower.contains(clinicNameLower) || clinicNameLower.contains(catLower))) {
              addOption(p.name);
            }
          }
        }
      }
      // 2) Demais procedimentos do catálogo
      for (final p in catalogProcedures) {
        addOption(p.name);
      }
      // 3) Lista padrão compartilhada com o Plano de Tratamento
      for (final name in kDefaultClinicalProcedures) {
        addOption(name);
      }
      return options;
    }

    final initialOptions = buildProcedureOptions(clinicId);
    String selectedProcedureOption = initialOptions.isNotEmpty ? initialOptions.first : '*';
    final customProcCtrl = TextEditingController();
    final reqCtrl = TextEditingController(text: '3');
    final descCtrl = TextEditingController();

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

    await showDialog<void>(
      context: context,
      builder: (ctx) => _DialogControllerOwner(
        disposables: [customProcCtrl, reqCtrl, descCtrl],
        child: StatefulBuilder(
          builder: (ctx, setDialogState) {
            final enrolledIds = enrolledInClinic(clinicId);
            final orderedStudents = studentMap.entries.toList()
              ..sort((a, b) {
                final aEnrolled = enrolledIds.contains(a.key);
                final bEnrolled = enrolledIds.contains(b.key);
                if (aEnrolled != bEnrolled) return aEnrolled ? -1 : 1;
                return a.value.toLowerCase().compareTo(b.value.toLowerCase());
              });
            final procedureOptions = buildProcedureOptions(clinicId);
            final validDropdownValue = (selectedProcedureOption == '*' ||
                    selectedProcedureOption == customProcedureKey ||
                    procedureOptions.contains(selectedProcedureOption))
                ? selectedProcedureOption
                : (procedureOptions.isNotEmpty ? procedureOptions.first : '*');

            return AlertDialog(
              title: const Text('Nova Meta de Produção Mínima'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    DropdownButtonFormField<String>(
                      value: clinicId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Disciplina / Clínica'),
                      items: activeClinics
                          .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                          .toList(),
                      onChanged: (v) => setDialogState(() => clinicId = v),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String?>(
                      value: selectedStudentId,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Aluno (individual ou meta geral)'),
                      items: [
                        const DropdownMenuItem<String?>(
                          value: null,
                          child: Text('Todos os alunos da clínica (Meta geral)'),
                        ),
                        ...orderedStudents.map((e) => DropdownMenuItem<String?>(
                              value: e.key,
                              child: Text(
                                enrolledIds.contains(e.key) ? '${e.value} (vinculado)' : e.value,
                                overflow: TextOverflow.ellipsis,
                              ),
                            )),
                      ],
                      onChanged: (v) => setDialogState(() => selectedStudentId = v),
                    ),
                    const SizedBox(height: 10),
                    DropdownButtonFormField<String>(
                      value: validDropdownValue,
                      isExpanded: true,
                      decoration: const InputDecoration(
                        labelText: 'Procedimento do Plano de Tratamento',
                      ),
                      items: [
                        const DropdownMenuItem<String>(
                          value: '*',
                          child: Text('Qualquer procedimento (*)'),
                        ),
                        ...procedureOptions.map((name) => DropdownMenuItem<String>(
                              value: name,
                              child: Text(name, overflow: TextOverflow.ellipsis),
                            )),
                        const DropdownMenuItem<String>(
                          value: customProcedureKey,
                          child: Text('Outro procedimento (digitar nome)...'),
                        ),
                      ],
                      onChanged: (v) {
                        if (v != null) {
                          setDialogState(() => selectedProcedureOption = v);
                        }
                      },
                    ),
                    if (validDropdownValue == customProcedureKey) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: customProcCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Nome do procedimento',
                          hintText: 'Ex.: Restauração de Resina, Endodontia',
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    TextField(
                      controller: reqCtrl,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(labelText: 'Quantidade mínima no semestre'),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: descCtrl,
                      decoration: const InputDecoration(labelText: 'Observação (opcional)'),
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancelar')),
                FilledButton(
                  onPressed: (clinicId != null)
                      ? () async {
                          final proc = validDropdownValue == customProcedureKey
                              ? customProcCtrl.text.trim()
                              : validDropdownValue.trim();
                          final req = int.tryParse(reqCtrl.text.trim()) ?? 0;
                          if (proc.isEmpty || req <= 0) return;
                          final desc = descCtrl.text.trim();
                          Navigator.pop(ctx);
                          await _runMutation(
                            () => notifier.createGoal(
                              semesterId: semesterId,
                              clinicId: clinicId!,
                              procedureName: proc,
                              requiredCount: req,
                              description: desc.isEmpty ? null : desc,
                              studentId: selectedStudentId,
                            ),
                            successMessage: selectedStudentId != null
                                ? 'Meta individual cadastrada com sucesso.'
                                : 'Meta cadastrada com sucesso.',
                          );
                        }
                      : null,
                  child: const Text('Salvar Meta'),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Garante que TextEditingControllers criados para um diálogo sejam descartados
/// somente após o término da animação de fechamento da rota (evitando "used after disposed").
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
