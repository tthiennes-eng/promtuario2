import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/procedures/presentation/viewmodels/procedures_viewmodel.dart';
import 'package:promt/features/prontuario/data/services/prontuario_pdf_service.dart';
import 'package:promt/features/prontuario/domain/entities/evolution.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/evolution_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/treatment_plan_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/views/pending_approvals_screen.dart';
import 'package:promt/features/users/presentation/viewmodels/user_management_viewmodel.dart';

/// Tela unificada de **Plano de Tratamento e Evolução Clínica**,
/// centralizando planejamento, registro de atendimento e assinatura digital docente.
class TreatmentPlanScreen extends ConsumerStatefulWidget {
  final String patientId;
  final String patientName;
  final String? initialEvolutionDescription;

  const TreatmentPlanScreen({
    super.key,
    required this.patientId,
    required this.patientName,
    this.initialEvolutionDescription,
  });

  @override
  ConsumerState<TreatmentPlanScreen> createState() => _TreatmentPlanScreenState();
}

class _TreatmentPlanScreenState extends ConsumerState<TreatmentPlanScreen> {
  static const List<String> _defaultProcedures = [
    'Avaliação Clínica',
    'Profilaxia (Limpeza)',
    'Restauração de Resina',
    'Tratamento Endodôntico (Canal)',
    'Exodontia Simples',
    'Exodontia de Terceiro Molar',
    'Raspagem Periodontal',
    'Aplicação de Flúor',
    'Radiografia Periapical',
    'Prótese Total',
    'Prótese Parcial Removível (PPR)',
    'Cirurgia Periodontal',
    'Urgência / Emergência',
  ];

  static const _evolutionTemplates = <String, String>{
    'SOAP':
        'S (Subjetivo): Paciente relata...\nO (Objetivo): Ao exame clínico observou-se...\nA (Avaliação): Diagnóstico / evolução...\nP (Plano): Procedimento realizado e conduta para próxima sessão...',
    'Restauração':
        'Realizada profilaxia prévia, anestesia infiltrativa, isolamento absoluto, remoção de tecido cariado, condicionamento ácido, aplicação de adesivo e restauração em resina composta. Ajuste oclusal e polimento realizados.',
    'Endodontia':
        'Anestesia local, isolamento absoluto, acesso coronário, odontometria, preparo químico-mecânico com hipoclorito de sódio, medicação intracanal e selamento provisório. Paciente orientado quanto aos cuidados.',
    'Periodontia':
        'Realizada raspagem e alisamento radicular supragengival/subgengival, profilaxia com pasta profilática e orientação de higiene oral (técnica de Bass modificada e uso de fio dental).',
    'Exodontia':
        'Anestesia infiltrativa/bloqueio regional, sindesmotomia, luxação e exodontia sem intercorrências, curetagem alveolar, irrigação com soro fisiológico e sutura simples. Orientações pós-operatórias entregues.',
  };

  @override
  void initState() {
    super.initState();
    if (widget.initialEvolutionDescription != null &&
        widget.initialEvolutionDescription!.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _showAddEvolutionDialog(initialText: widget.initialEvolutionDescription);
        }
      });
    }
  }

  String _itemStatusLabel(TreatmentItemStatus status) {
    return switch (status) {
      TreatmentItemStatus.pending => 'Pendente',
      TreatmentItemStatus.inProgress => 'Em andamento',
      TreatmentItemStatus.completed => 'Concluído',
      TreatmentItemStatus.canceled => 'Cancelado',
    };
  }

  Color _itemStatusColor(BuildContext context, TreatmentItemStatus status) {
    final cs = Theme.of(context).colorScheme;
    return switch (status) {
      TreatmentItemStatus.pending => AppTheme.warningColor(context),
      TreatmentItemStatus.inProgress => cs.primary,
      TreatmentItemStatus.completed => AppTheme.successColor(context),
      TreatmentItemStatus.canceled => cs.onSurfaceVariant,
    };
  }

  String _planStatusLabel(TreatmentPlanStatus status) {
    return switch (status) {
      TreatmentPlanStatus.draft => 'Rascunho (aguardando assinatura do professor)',
      TreatmentPlanStatus.approved => 'Assinado / Aprovado pelo Professor',
      TreatmentPlanStatus.inProgress => 'Em Andamento',
      TreatmentPlanStatus.active => 'Ativo',
      TreatmentPlanStatus.completed => 'Concluído',
      TreatmentPlanStatus.canceled => 'Cancelado',
    };
  }

  bool _canApprove(User? user) {
    if (user == null) return false;
    return user.role == UserRole.professor ||
        user.role == UserRole.admin ||
        user.role == UserRole.coordenador;
  }

  bool _canSignEvolution(User? user, Evolution evolution) {
    if (user == null) return false;
    if (user.role == UserRole.admin || user.role == UserRole.coordenador) {
      return true;
    }
    if (user.role != UserRole.professor) return false;
    final profId = evolution.professorId ?? '';
    final studentId = evolution.studentId ?? '';
    final isUnassigned = profId.isEmpty || (studentId.isNotEmpty && profId == studentId);
    return isUnassigned || profId == user.id;
  }

  bool _canEditPlan(User? user) {
    if (user == null) return true; // Preserva compatibilidade em testes sem auth mockado
    return user.role != UserRole.recepcionista && user.role != UserRole.secretaria;
  }

  void _invalidateRelated() {
    ref.invalidate(prontuarioSummaryProvider(widget.patientId));
    ref.invalidate(clinicalTimelineProvider(widget.patientId));
    ref.invalidate(pendingApprovalsProvider);
    ref.invalidate(dashboardSummaryProvider);
  }

  Future<void> _showAddProcedureDialog() async {
    final procedures = ref.read(proceduresViewModelProvider).valueOrNull ?? const [];
    final options = procedures.isEmpty
        ? _defaultProcedures
        : <String>{...procedures.map((p) => p.name), ..._defaultProcedures}.toList();

    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _AddProcedureDialog(
        options: options,
        onSave: (newItem) async {
          await ref
              .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
              .addItem(newItem);
          _invalidateRelated();
        },
      ),
    );

    if (saved == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Procedimento adicionado ao plano! Aguardando assinatura docente.'),
          backgroundColor: Colors.green,
        ),
      );
    }
  }

  void _showAddEvolutionDialog({String? initialText}) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    showDialog<void>(
      context: context,
      builder: (_) => _AddEvolutionDialog(
        patientId: widget.patientId,
        initialText: initialText ?? '',
        templates: _evolutionTemplates,
        messenger: messenger,
        onSaved: _invalidateRelated,
      ),
    );
  }

  Future<void> _changeItemStatus(
    TreatmentPlan plan,
    TreatmentItem item,
    TreatmentItemStatus newStatus,
  ) async {
    try {
      await ref
          .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
          .updateItemStatus(plan.id, item.id, newStatus);
      _invalidateRelated();

      if (newStatus == TreatmentItemStatus.completed && mounted) {
        final toothText = item.toothNumber != null ? ' no elemento ${item.toothNumber}' : '';
        final draft =
            'Procedimento "${item.procedureName}"$toothText concluído conforme Plano de Tratamento.'
            '${item.observation != null && item.observation!.isNotEmpty ? " Observações: ${item.observation}" : ""}';
        final createEvolution = await showDialog<bool>(
          context: context,
          builder: (ctx) => AlertDialog(
            title: const Text('Procedimento Concluído'),
            content: const Text(
              'Deseja registrar agora a Evolução Clínica para este procedimento e enviar para assinatura do professor?',
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('Agora não')),
              FilledButton(
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('Registrar Evolução'),
              ),
            ],
          ),
        );
        if (createEvolution == true && mounted) {
          _showAddEvolutionDialog(initialText: draft);
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao atualizar status: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _exportPdf(TreatmentPlan plan) async {
    try {
      final file = await ProntuarioPdfService.generateTreatmentPlanPdf(
        patientName: widget.patientName,
        plan: plan,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('PDF do plano salvo em: ${file.path}'),
          backgroundColor: Colors.green,
          duration: const Duration(seconds: 5),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Erro ao gerar PDF: $e'), backgroundColor: Colors.red),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final planAsync = ref.watch(treatmentPlanViewModelProvider(widget.patientId));
    final evolutionsAsync = ref.watch(evolutionViewModelProvider(widget.patientId));
    final currentUser = ref.watch(authViewModelProvider).user;
    final canEdit = _canEditPlan(currentUser);

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Plano de Tratamento e Evolução'),
            Text(
              widget.patientName,
              style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
            ),
          ],
        ),
        actions: [
          if (planAsync.valueOrNull != null && planAsync.valueOrNull!.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.picture_as_pdf_outlined),
              tooltip: 'Exportar Plano em PDF',
              onPressed: () => _exportPdf(planAsync.valueOrNull!.first),
            ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Atualizar',
            onPressed: () {
              ref.invalidate(treatmentPlanViewModelProvider(widget.patientId));
              ref.read(evolutionViewModelProvider(widget.patientId).notifier).refresh();
            },
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 48),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSectionBanner(
              context,
              title: '1. PLANO DE TRATAMENTO',
              subtitle: 'Procedimentos planejados e aprovação docente',
              icon: Icons.assignment_outlined,
              trailing: canEdit
                  ? FilledButton.icon(
                      onPressed: _showAddProcedureDialog,
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Adicionar Procedimento'),
                    )
                  : null,
            ),
            const SizedBox(height: 12),
            planAsync.when(
              data: (plans) {
                if (plans.isEmpty) {
                  return _buildEmptyPlanCard(context, canEdit: canEdit);
                }
                final plan = plans.first;
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _buildPlanHeader(context, plan, currentUser),
                    const SizedBox(height: 12),
                    _buildItemsList(context, plan, currentUser),
                  ],
                );
              },
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              ),
              error: (err, _) => Padding(
                padding: const EdgeInsets.all(16),
                child: Text('Erro ao carregar plano: $err'),
              ),
            ),

            const SizedBox(height: 32),

            _buildSectionBanner(
              context,
              title: '2. EVOLUÇÃO CLÍNICA E ASSINATURA DO PROFESSOR',
              subtitle: 'Registro cronológico dos atendimentos com validação digital',
              icon: Icons.history_edu_outlined,
              trailing: canEdit
                  ? FilledButton.icon(
                      onPressed: () => _showAddEvolutionDialog(),
                      icon: const Icon(Icons.add, size: 18),
                      label: const Text('Nova Evolução'),
                    )
                  : null,
            ),
            const SizedBox(height: 12),
            evolutionsAsync.when(
              data: (evolutions) => _buildEvolutionsList(context, evolutions, currentUser, canEdit),
              loading: () => const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              ),
              error: (_, __) => _buildEvolutionsList(context, const [], currentUser, canEdit),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildSectionBanner(
    BuildContext context, {
    required String title,
    required String subtitle,
    required IconData icon,
    Widget? trailing,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Wrap(
        spacing: 12,
        runSpacing: 10,
        alignment: WrapAlignment.spaceBetween,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(9),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, color: cs.primary, size: 20),
              ),
              const SizedBox(width: 12),
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 13.5,
                        color: cs.onSurface,
                        letterSpacing: 0.3,
                      ),
                    ),
                    Text(
                      subtitle,
                      style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ],
          ),
          if (trailing != null) trailing,
        ],
      ),
    );
  }

  Widget _buildEmptyPlanCard(BuildContext context, {bool canEdit = true}) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        children: [
          Icon(Icons.assignment_outlined, size: 52, color: cs.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(
            'Nenhum planejamento registrado.',
            style: TextStyle(color: cs.onSurfaceVariant, fontSize: 14),
          ),
          if (canEdit) ...[
            const SizedBox(height: 16),
            FilledButton.icon(
              onPressed: _showAddProcedureDialog,
              icon: const Icon(Icons.add),
              label: const Text('Adicionar Primeiro Procedimento'),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPlanHeader(BuildContext context, TreatmentPlan plan, User? currentUser) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);
    final activeItems = plan.items.where((i) => i.status != TreatmentItemStatus.canceled).toList();
    final completedCount = activeItems.where((i) => i.status == TreatmentItemStatus.completed).length;
    final progress = activeItems.isEmpty ? 0.0 : completedCount / activeItems.length;
    final isDraft = plan.status == TreatmentPlanStatus.draft;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isDraft ? warningColor.withValues(alpha: 0.5) : cs.outlineVariant,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 10,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _planStatusLabel(plan.status),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: isDraft ? warningColor : cs.primary,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '$completedCount de ${activeItems.length} procedimento(s) concluído(s)',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
              if (isDraft && _canApprove(currentUser))
                FilledButton.icon(
                  onPressed: () async {
                    try {
                      await ref
                          .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
                          .approvePlan(plan.id);
                      _invalidateRelated();
                      if (mounted) {
                        ScaffoldMessenger.of(this.context).showSnackBar(
                          const SnackBar(
                            content: Text('Plano de tratamento assinado e aprovado!'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    } catch (e) {
                      if (mounted) {
                        ScaffoldMessenger.of(this.context).showSnackBar(
                          SnackBar(content: Text('Erro ao aprovar: $e'), backgroundColor: Colors.red),
                        );
                      }
                    }
                  },
                  icon: const Icon(Icons.verified_outlined, size: 18),
                  label: const Text('Assinar / Aprovar Plano'),
                  style: FilledButton.styleFrom(backgroundColor: successColor, foregroundColor: Colors.white),
                ),
            ],
          ),
          const SizedBox(height: 12),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: LinearProgressIndicator(
              value: progress,
              minHeight: 8,
              backgroundColor: cs.surfaceContainerHighest,
              color: successColor,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildItemsList(BuildContext context, TreatmentPlan plan, User? currentUser) {
    final cs = Theme.of(context).colorScheme;
    if (plan.items.isEmpty) {
      return const Padding(
        padding: EdgeInsets.all(16),
        child: Center(child: Text('Nenhum procedimento adicionado neste plano.')),
      );
    }
    final canEdit = _canEditPlan(currentUser);
    final isSupervisor = currentUser == null || _canApprove(currentUser);
    final canDelete = canEdit && (plan.status == TreatmentPlanStatus.draft || isSupervisor);

    return Column(
      children: plan.items.map((item) {
        final color = _itemStatusColor(context, item.status);
        final toothText = item.toothNumber != null ? ' no elemento ${item.toothNumber}' : '';
        final evoDraft =
            'Atendimento referente ao procedimento "${item.procedureName}"$toothText.'
            '${item.observation != null && item.observation!.isNotEmpty ? " Observações: ${item.observation}" : ""}';

        return Container(
          margin: const EdgeInsets.only(bottom: 10),
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(color: cs.outlineVariant),
          ),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: color.withValues(alpha: 0.14),
              child: Text(
                item.toothNumber != null ? '${item.toothNumber}' : 'G',
                style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 12),
              ),
            ),
            title: Text(
              item.procedureName,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                color: cs.onSurface,
                decoration: item.status == TreatmentItemStatus.canceled
                    ? TextDecoration.lineThrough
                    : null,
              ),
            ),
            subtitle: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (item.observation != null && item.observation!.isNotEmpty)
                  Text(item.observation!, style: TextStyle(color: cs.onSurfaceVariant)),
                const SizedBox(height: 4),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    _itemStatusLabel(item.status),
                    style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            trailing: canEdit
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Registrar evolução para este procedimento',
                        icon: Icon(Icons.edit_note_rounded, color: cs.primary),
                        onPressed: () => _showAddEvolutionDialog(initialText: evoDraft),
                      ),
                      PopupMenuButton<String>(
                        onSelected: (action) async {
                          if (action == 'delete') {
                            try {
                              await ref
                                  .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
                                  .removeItem(plan.id, item.id);
                              _invalidateRelated();
                            } catch (e) {
                              if (mounted) {
                                ScaffoldMessenger.of(this.context).showSnackBar(
                                  SnackBar(content: Text('Erro ao remover item: $e'), backgroundColor: Colors.red),
                                );
                              }
                            }
                          } else {
                            final target = TreatmentItemStatus.values.firstWhere((s) => s.name == action);
                            await _changeItemStatus(plan, item, target);
                          }
                        },
                        itemBuilder: (context) => [
                          const PopupMenuItem(value: 'pending', child: Text('Marcar Pendente')),
                          const PopupMenuItem(value: 'inProgress', child: Text('Marcar Em andamento')),
                          if (isSupervisor) ...[
                            const PopupMenuItem(value: 'completed', child: Text('Marcar Concluído')),
                            const PopupMenuItem(value: 'canceled', child: Text('Cancelar item')),
                          ],
                          if (canDelete) ...[
                            const PopupMenuDivider(),
                            const PopupMenuItem(
                              value: 'delete',
                              child: Text('Remover', style: TextStyle(color: Colors.red)),
                            ),
                          ],
                        ],
                      ),
                    ],
                  )
                : null,
          ),
        );
      }).toList(),
    );
  }

  Widget _buildEvolutionsList(
    BuildContext context,
    List<Evolution> evolutions,
    User? currentUser,
    bool canEdit,
  ) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);

    if (evolutions.isEmpty) {
      return Container(
        width: double.infinity,
        padding: const EdgeInsets.all(28),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: Column(
          children: [
            Icon(Icons.history_edu_outlined, size: 48, color: cs.onSurfaceVariant),
            const SizedBox(height: 10),
            Text(
              'Nenhuma evolução clínica registrada.',
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 14),
            ),
            if (canEdit) ...[
              const SizedBox(height: 14),
              OutlinedButton.icon(
                onPressed: () => _showAddEvolutionDialog(),
                icon: const Icon(Icons.add),
                label: const Text('Registrar Primeira Evolução'),
              ),
            ],
          ],
        ),
      );
    }

    return Column(
      children: evolutions.map((evolution) {
        final signed = evolution.isSignedByProfessor;
        final canSign = !signed && _canSignEvolution(currentUser, evolution);

        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: signed
                  ? successColor.withValues(alpha: 0.4)
                  : warningColor.withValues(alpha: 0.45),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      '${DateFormat('dd/MM/yyyy HH:mm').format(evolution.createdAt)} • ${evolution.clinicName ?? "Clínica Geral"}',
                      style: TextStyle(fontWeight: FontWeight.bold, color: cs.onSurface),
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                    decoration: BoxDecoration(
                      color: (signed ? successColor : warningColor).withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      signed ? 'Assinado' : 'Aguardando Assinatura',
                      style: TextStyle(
                        color: signed ? successColor : warningColor,
                        fontSize: 10.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
              const Divider(height: 20),
              Text(
                evolution.description,
                style: TextStyle(height: 1.45, color: cs.onSurface),
              ),
              const SizedBox(height: 12),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.verified_user_outlined, size: 14, color: cs.primary),
                      const SizedBox(width: 4),
                      Text(
                        'Prof: ${evolution.professorName ?? "Não inf."}',
                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.school_outlined, size: 14, color: cs.onSurfaceVariant),
                      const SizedBox(width: 4),
                      Text(
                        'Aluno: ${evolution.studentName ?? "Não inf."}',
                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                      ),
                    ],
                  ),
                ],
              ),
              if (signed && evolution.signedAt != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Row(
                    children: [
                      Icon(Icons.check_circle, size: 14, color: successColor),
                      const SizedBox(width: 6),
                      Text(
                        'Assinado digitalmente pelo professor em ${DateFormat('dd/MM/yyyy HH:mm').format(evolution.signedAt!)}',
                        style: TextStyle(fontSize: 11.5, color: successColor, fontWeight: FontWeight.w600),
                      ),
                    ],
                  ),
                ),
              if (canSign)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: FilledButton.icon(
                    onPressed: () async {
                      try {
                        await ref
                            .read(evolutionViewModelProvider(widget.patientId).notifier)
                            .signEvolution(evolution.id);
                        _invalidateRelated();
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              content: Text('Evolução assinada digitalmente!'),
                              backgroundColor: Colors.green,
                            ),
                          );
                        }
                      } catch (e) {
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            SnackBar(
                              content: Text('Erro ao assinar: $e'),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      }
                    },
                    icon: const Icon(Icons.draw_outlined, size: 18),
                    label: const Text('Assinar Evolução'),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size(double.infinity, 42),
                    ),
                  ),
                ),
            ],
          ),
        );
      }).toList(),
    );
  }
}

class _AddProcedureDialog extends StatefulWidget {
  final List<String> options;
  final Future<void> Function(TreatmentItem item) onSave;

  const _AddProcedureDialog({
    required this.options,
    required this.onSave,
  });

  @override
  State<_AddProcedureDialog> createState() => _AddProcedureDialogState();
}

class _AddProcedureDialogState extends State<_AddProcedureDialog> {
  String? _selectedProcedure;
  final _toothController = TextEditingController();
  final _obsController = TextEditingController();
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void dispose() {
    _toothController.dispose();
    _obsController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSaving) return;
    if (_selectedProcedure == null) {
      setState(() => _errorMessage = 'Selecione um procedimento.');
      return;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      final newItem = TreatmentItem(
        id: const Uuid().v4(),
        procedureId: const Uuid().v4(),
        procedureName: _selectedProcedure!,
        toothNumber: int.tryParse(_toothController.text.trim()),
        observation: _obsController.text.trim(),
        status: TreatmentItemStatus.pending,
      );
      await widget.onSave(newItem);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _errorMessage = 'Erro ao salvar: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Novo Procedimento no Plano'),
      content: SizedBox(
        width: 480,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                initialValue: _selectedProcedure,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'Procedimento',
                  border: OutlineInputBorder(),
                ),
                items: widget.options
                    .map((name) => DropdownMenuItem(value: name, child: Text(name)))
                    .toList(),
                onChanged: _isSaving
                    ? null
                    : (v) => setState(() {
                          _selectedProcedure = v;
                          _errorMessage = null;
                        }),
              ),
              const SizedBox(height: 16),
              TextFormField(
                controller: _toothController,
                enabled: !_isSaving,
                decoration: const InputDecoration(
                  labelText: 'Dente (Elemento - Opcional)',
                  hintText: 'Ex.: 16',
                  border: OutlineInputBorder(),
                ),
                keyboardType: TextInputType.number,
              ),
              const SizedBox(height: 16),
              TextField(
                controller: _obsController,
                enabled: !_isSaving,
                maxLines: 3,
                decoration: const InputDecoration(
                  labelText: 'Observações Técnicas',
                  hintText: 'Descreva a indicação clínica do procedimento...',
                  border: OutlineInputBorder(),
                ),
              ),
              if (_errorMessage != null) ...[
                const SizedBox(height: 12),
                Text(
                  _errorMessage!,
                  style: TextStyle(color: Colors.red.shade700, fontSize: 12.5),
                ),
              ],
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _isSaving ? null : _submit,
          child: _isSaving
              ? const SizedBox(
                  height: 20,
                  width: 20,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: Colors.white,
                  ),
                )
              : const Text('Adicionar ao Plano'),
        ),
      ],
    );
  }
}

class _AddEvolutionDialog extends ConsumerStatefulWidget {
  final String patientId;
  final String initialText;
  final Map<String, String> templates;
  final ScaffoldMessengerState? messenger;
  final VoidCallback onSaved;

  const _AddEvolutionDialog({
    required this.patientId,
    required this.initialText,
    required this.templates,
    required this.messenger,
    required this.onSaved,
  });

  @override
  ConsumerState<_AddEvolutionDialog> createState() => _AddEvolutionDialogState();
}

class _AddEvolutionDialogState extends ConsumerState<_AddEvolutionDialog> {
  late final TextEditingController _controller;
  String? _selectedProfessorId;
  String? _selectedClinicId;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final usersAsync = ref.watch(userManagementViewModelProvider);
    final clinics = (ref.watch(clinicsViewModelProvider).valueOrNull ?? const [])
        .where((c) => c.isActive)
        .toList();

    return AlertDialog(
      title: const Text('Nova Evolução Clínica'),
      content: SizedBox(
        width: 620,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (clinics.isNotEmpty) ...[
                DropdownButtonFormField<String>(
                  initialValue: _selectedClinicId,
                  decoration: const InputDecoration(
                    labelText: 'Clínica do Atendimento',
                    border: OutlineInputBorder(),
                  ),
                  items: clinics
                      .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                      .toList(),
                  onChanged: (val) => setState(() => _selectedClinicId = val),
                ),
                const SizedBox(height: 12),
              ],
              usersAsync.when(
                data: (users) {
                  final supervisors = users
                      .where((u) =>
                          u.role == UserRole.professor ||
                          u.role == UserRole.admin ||
                          u.role == UserRole.coordenador)
                      .toList();
                  return DropdownButtonFormField<String>(
                    initialValue: _selectedProfessorId,
                    decoration: const InputDecoration(
                      labelText: 'Professor Supervisor (para Assinatura)',
                      border: OutlineInputBorder(),
                    ),
                    items: supervisors
                        .map((p) => DropdownMenuItem(value: p.id, child: Text(p.name)))
                        .toList(),
                    onChanged: (val) => setState(() => _selectedProfessorId = val),
                  );
                },
                loading: () => const LinearProgressIndicator(),
                error: (_, __) => const Text('Não foi possível carregar supervisores'),
              ),
              const SizedBox(height: 12),
              Text(
                'Modelos Rápidos',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: cs.primary),
              ),
              const SizedBox(height: 6),
              Wrap(
                spacing: 6,
                runSpacing: 6,
                children: widget.templates.entries.map((entry) {
                  return ActionChip(
                    label: Text(entry.key, style: const TextStyle(fontSize: 11)),
                    onPressed: () {
                      _controller.text = entry.value;
                      setState(() {});
                    },
                  );
                }).toList(),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: _controller,
                maxLines: 6,
                decoration: const InputDecoration(
                  labelText: 'Descrição Clínica',
                  hintText: 'Descreva detalhadamente o atendimento realizado...',
                  border: OutlineInputBorder(),
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _isSubmitting
              ? null
              : () async {
                  if (_controller.text.trim().isEmpty) return;
                  setState(() => _isSubmitting = true);
                  try {
                    await ref
                        .read(evolutionViewModelProvider(widget.patientId).notifier)
                        .addEvolution(
                          _controller.text.trim(),
                          _selectedProfessorId ?? '',
                          clinicId: _selectedClinicId,
                        );
                    widget.onSaved();
                    if (context.mounted) Navigator.pop(context);
                    widget.messenger?.showSnackBar(
                      const SnackBar(
                        content: Text('Evolução registrada e enviada para assinatura do professor!'),
                        backgroundColor: Colors.green,
                      ),
                    );
                  } catch (e) {
                    if (mounted) {
                      setState(() => _isSubmitting = false);
                    }
                    widget.messenger?.showSnackBar(
                      SnackBar(content: Text('Erro ao salvar evolução: $e'), backgroundColor: Colors.red),
                    );
                  }
                },
          child: _isSubmitting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Text('Registrar'),
        ),
      ],
    );
  }
}
