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

/// Painel de Gestão Acadêmica:
/// - Metas & Progresso (apenas itens concluídos com evolução assinada por professor)
/// - Duplas & Turmas (Aluno A + Aluno B por disciplina/clínica e semestre)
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
    final usersLookup = isSupervisor
        ? (ref.watch(activeUsersLookupProvider).valueOrNull ?? const <User>[])
        : const <User>[];
    final students = usersLookup.where((u) => u.isActive && u.role == UserRole.aluno).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Gestão Acadêmica'),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Atualizar dados acadêmicos',
            onPressed: () => notifier.loadAll(),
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
          if (state.error != null)
            MaterialBanner(
              content: Text('Erro ao carregar dados acadêmicos: ${state.error}'),
              actions: [
                TextButton(onPressed: () => notifier.loadAll(), child: const Text('Tentar novamente')),
              ],
            ),
          Expanded(
            child: state.isLoading && state.semesters.isEmpty
                ? const Center(child: CircularProgressIndicator())
                : TabBarView(
                    controller: _tabController,
                    children: [
                      _buildGoalsProgressTab(context, state, notifier, clinics, isSupervisor),
                      _buildPairsTab(context, state, notifier, clinics, students, isSupervisor),
                      _buildSemestersTab(context, state, notifier, isAdminOrCoord),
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
    bool isSupervisor,
  ) {
    final summary = state.progress;
    final goals = summary?.goals ?? const <AcademicGoal>[];
    final rows = summary?.pairProgress ?? const <StudentPairProgress>[];
    final cs = Theme.of(context).colorScheme;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(
                'Produção Mínima Validada (itens concluídos com evolução assinada pelo professor)',
                style: Theme.of(context).textTheme.titleSmall?.copyWith(color: cs.onSurfaceVariant),
              ),
            ),
            if (isSupervisor && state.selectedSemester != null)
              FilledButton.icon(
                onPressed: () => _showCreateGoalDialog(context, state.selectedSemester!.id, clinics, notifier),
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
              return Chip(
                avatar: const Icon(Icons.flag_outlined, size: 16),
                label: Text('${g.clinicName}: ${g.procedureName} (mín. ${g.requiredCount})'),
                onDeleted: isSupervisor
                    ? () async {
                        final confirmed = await _confirmDelete(
                          context,
                          title: 'Remover Meta',
                          message: 'Deseja remover a meta "${g.procedureName}" da clínica ${g.clinicName}?',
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
                'Coordenadores e professores podem cadastrar metas clicando em "Nova Meta".',
              ),
            ),
          ),
        const SizedBox(height: 8),
        if (rows.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(
                child: Text('Nenhuma dupla vinculada a este semestre/clínica para exibir progresso.'),
              ),
            ),
          )
        else
          ...rows.map((row) {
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
          }),
      ],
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
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            const Expanded(
              child: Text(
                'Duplas formais sincronizam o nome canônico nos relatórios e compartilham acesso clínico aos pacientes da dupla.',
                style: TextStyle(fontSize: 13),
              ),
            ),
            if (isSupervisor && state.selectedSemester != null)
              FilledButton.icon(
                onPressed: () => _showCreatePairDialog(
                  context,
                  state.selectedSemester!.id,
                  clinics,
                  students,
                  notifier,
                ),
                icon: const Icon(Icons.group_add_rounded, size: 18),
                label: const Text('Nova Dupla'),
              ),
          ],
        ),
        const SizedBox(height: 12),
        if (state.pairs.isEmpty)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(20),
              child: Center(child: Text('Nenhuma dupla cadastrada para o filtro atual.')),
            ),
          )
        else
          ...state.pairs.map((p) => Card(
                margin: const EdgeInsets.only(bottom: 10),
                child: ListTile(
                  leading: const CircleAvatar(child: Icon(Icons.groups_outlined)),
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
                              message: 'Deseja remover a dupla "${p.displayName}" (${p.clinicName})?',
                            );
                            if (!confirmed || !mounted) return;
                            await _runMutation(
                              () => notifier.deletePair(p.id),
                              successMessage: 'Dupla removida com sucesso.',
                            );
                          },
                        )
                      : null,
                ),
              )),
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
                  trailing: s.isActive
                      ? const Chip(
                          label: Text('Ativo'),
                          backgroundColor: Color(0x2222C55E),
                        )
                      : (isAdminOrCoord
                          ? OutlinedButton(
                              onPressed: () => _runMutation(
                                () => notifier.activateSemester(s.id),
                                successMessage: 'Semestre ${s.name} definido como ativo.',
                              ),
                              child: const Text('Ativar'),
                            )
                          : null),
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
      builder: (ctx) => StatefulBuilder(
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
    );
    nameCtrl.dispose();
  }

  Future<void> _showCreatePairDialog(
    BuildContext context,
    String semesterId,
    List<Clinic> clinics,
    List<User> students,
    AcademicViewModel notifier,
  ) async {
    final activeClinics = clinics.where((c) => c.isActive).toList();
    String? clinicId = activeClinics.isNotEmpty ? activeClinics.first.id : null;
    String? studentAId = students.isNotEmpty ? students.first.id : null;
    String? studentBId;
    final classCtrl = TextEditingController(text: 'Turma A');

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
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
    );
    classCtrl.dispose();
  }

  Future<void> _showCreateGoalDialog(
    BuildContext context,
    String semesterId,
    List<Clinic> clinics,
    AcademicViewModel notifier,
  ) async {
    final activeClinics = clinics.where((c) => c.isActive).toList();
    String? clinicId = activeClinics.isNotEmpty ? activeClinics.first.id : null;
    final procCtrl = TextEditingController();
    final reqCtrl = TextEditingController(text: '3');
    final descCtrl = TextEditingController();

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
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
                TextField(
                  controller: procCtrl,
                  decoration: const InputDecoration(
                    labelText: 'Procedimento (ou * para qualquer procedimento)',
                    hintText: 'Ex.: Restauração, Endodontia, Exodontia',
                  ),
                ),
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
                      final proc = procCtrl.text.trim();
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
                        ),
                        successMessage: 'Meta cadastrada com sucesso.',
                      );
                    }
                  : null,
              child: const Text('Salvar Meta'),
            ),
          ],
        ),
      ),
    );
    procCtrl.dispose();
    reqCtrl.dispose();
    descCtrl.dispose();
  }
}
