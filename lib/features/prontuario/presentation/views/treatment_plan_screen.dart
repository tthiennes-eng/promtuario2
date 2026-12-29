import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/features/academic/domain/entities/academic_models.dart';
import 'package:promt/features/academic/presentation/viewmodels/academic_viewmodel.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/constants/default_procedures.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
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

/// Tela unificada de **Plano de Tratamento e Evolução**:
/// Cada procedimento adicionado pelo aluno já gera automaticamente a pendência
/// de assinatura docente (visível aqui e no menu Assinaturas).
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
  static const List<String> _defaultProcedures = kDefaultClinicalProcedures;

  final Set<String> _signingIds = {};

  @override
  void initState() {
    super.initState();
    if (widget.initialEvolutionDescription != null &&
        widget.initialEvolutionDescription!.trim().isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _showAddProcedureDialog(initialObservation: widget.initialEvolutionDescription);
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
      TreatmentPlanStatus.draft => 'Aguardando assinatura do professor',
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
    if (user == null) return false;
    return user.role.canEditClinicalSheets;
  }

  void _invalidateRelated() {
    if (!mounted) return;
    ref.invalidate(prontuarioSummaryProvider(widget.patientId));
    ref.invalidate(clinicalTimelineProvider(widget.patientId));
    ref.invalidate(pendingApprovalsProvider);
    ref.invalidate(dashboardSummaryProvider);
    ref.invalidate(academicViewModelProvider);
    ref.invalidate(allAppointmentsProvider);
    ref.invalidate(agendaRegistrationQueueProvider);
    try {
      ref.read(appointmentViewModelProvider.notifier).refresh();
    } catch (_) {}
  }

  String _buildEvolutionTextForItem(TreatmentItem item) {
    final parts = <String>[item.procedureName];
    if (item.toothNumber != null) {
      parts.add('Dente ${item.toothNumber}');
    }
    final header = parts.join(' • ');
    final obs = item.observation?.trim() ?? '';
    final baseText = obs.isNotEmpty ? '$header — $obs' : header;
    return Evolution.tagWithItemId(baseText, item.id);
  }

  /// Associa cada procedimento do plano à sua evolução/assinatura correspondente
  /// (priorizando vínculo explícito `[item:<id>]` e mantendo fallback legado seguro
  /// que jamais rouba evolução explicitamente vinculada a outro dente) e retorna
  /// também evoluções legadas não vinculadas.
  ({Map<String, Evolution> linkedByItemId, List<Evolution> standaloneEvolutions})
      _matchEvolutionsToItems(List<TreatmentItem> items, List<Evolution> evolutions) {
    final linked = <String, Evolution>{};
    final usedEvoIds = <String>{};
    final currentItemIds = items.map((i) => i.id).toSet();
    final toothMentionRegex = RegExp(r'\bdente\s+(\d+)\b');

    // Passagem 1: vínculo explícito por TreatmentItem.id (imune a procedimentos repetidos)
    for (final item in items) {
      for (final evo in evolutions) {
        if (usedEvoIds.contains(evo.id)) continue;
        if (evo.linkedTreatmentItemId == item.id) {
          linked[item.id] = evo;
          usedEvoIds.add(evo.id);
          break;
        }
      }
    }

    // Passagem 2: fallback para evoluções antigas sem tag ou geradas com ID cliente antes do servidor
    bool isReservedForAnotherItem(Evolution evo) {
      final tagId = evo.linkedTreatmentItemId;
      return tagId != null && currentItemIds.contains(tagId);
    }

    for (final item in items) {
      if (linked.containsKey(item.id)) continue;
      final procLower = item.procedureName.trim().toLowerCase();
      final toothToken = item.toothNumber != null ? 'dente ${item.toothNumber}' : null;

      Evolution? best;
      for (final evo in evolutions) {
        if (usedEvoIds.contains(evo.id) || isReservedForAnotherItem(evo)) continue;
        final descLower = evo.displayDescription.toLowerCase();
        if (!descLower.contains(procLower)) continue;
        if (toothToken != null && !descLower.contains(toothToken)) continue;
        best = evo;
        break;
      }
      if (best == null) {
        for (final evo in evolutions) {
          if (usedEvoIds.contains(evo.id) || isReservedForAnotherItem(evo)) continue;
          final descLower = evo.displayDescription.toLowerCase();
          if (!descLower.contains(procLower)) continue;
          // HIGH-29: Nunca vincula evolução que menciona outro dente diferente do item
          final mentionedTooth = toothMentionRegex.firstMatch(descLower)?.group(1);
          if (mentionedTooth != null) {
            if (item.toothNumber == null || mentionedTooth != '${item.toothNumber}') {
              continue;
            }
          }
          best = evo;
          break;
        }
      }
      if (best != null) {
        linked[item.id] = best;
        usedEvoIds.add(best.id);
      }
    }

    final standalone = evolutions.where((e) => !usedEvoIds.contains(e.id)).toList();
    return (linkedByItemId: linked, standaloneEvolutions: standalone);
  }

  Future<void> _showAddProcedureDialog({String? initialObservation}) async {
    final procedures = ref.read(proceduresViewModelProvider).valueOrNull ?? const <Procedure>[];
    final options = procedures.isEmpty
        ? _defaultProcedures
        : <String>{...procedures.map((p) => p.name), ..._defaultProcedures}.toList();

    String? evolutionError;
    final saved = await showDialog<bool>(
      context: context,
      builder: (_) => _AddProcedureDialog(
        patientId: widget.patientId,
        options: options,
        catalogProcedures: procedures,
        initialObservation: initialObservation,
        onSave: (newItem, professorId, clinicId, studentId) async {
          final savedItem = await ref
              .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
              .addItem(newItem, studentId: studentId);

          // Registra automaticamente a evolução/pendência de assinatura docente
          // vinculada ao ID persistido do procedimento assim que o aluno adiciona o item.
          try {
            final description = _buildEvolutionTextForItem(savedItem);
            await ref
                .read(evolutionViewModelProvider(widget.patientId).notifier)
                .addEvolution(
                  description,
                  professorId ?? '',
                  clinicId: clinicId,
                  studentId: studentId,
                );
          } catch (e) {
            evolutionError = e.toString();
          }

          _invalidateRelated();
        },
      ),
    );

    if (saved == true && mounted) {
      if (evolutionError != null) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Procedimento salvo no plano, mas houve falha ao gerar a pendência de assinatura: $evolutionError',
            ),
            backgroundColor: Colors.orange.shade800,
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Procedimento registrado e enviado para assinatura do professor!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    }
  }

  Future<void> _signProcedure({
    required TreatmentPlan? plan,
    required Evolution? evolution,
    required String busyKey,
    required Map<String, Evolution> linkedByItemId,
  }) async {
    setState(() => _signingIds.add(busyKey));
    try {
      if (evolution != null && !evolution.isSignedByProfessor) {
        await ref
            .read(evolutionViewModelProvider(widget.patientId).notifier)
            .signEvolution(evolution.id);
      }
      if (!mounted) return;
      // HIGH-29: Só aprova automaticamente o plano inteiro quando não restarem outros itens
      // pendentes de assinatura docente neste plano (preserva aprovação direta em planos de 1 item).
      if (plan != null && plan.status == TreatmentPlanStatus.draft) {
        final hasOtherUnsigned = plan.items.any((it) {
          final linked = linkedByItemId[it.id];
          if (linked == null) return false;
          if (evolution != null && linked.id == evolution.id) return false;
          return !linked.isSignedByProfessor;
        });
        if (!hasOtherUnsigned) {
          await ref
              .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
              .approvePlan(plan.id);
        } else {
          await ref
              .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
              .refresh();
        }
      } else {
        await ref
            .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
            .refresh();
      }
      _invalidateRelated();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Assinatura do professor registrada e procedimento concluído!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao assinar: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _signingIds.remove(busyKey));
    }
  }

  Future<void> _signAllPending(
    TreatmentPlan? plan,
    List<Evolution> pendingEvolutions,
  ) async {
    setState(() => _signingIds.add('__all__'));
    try {
      for (final evo in pendingEvolutions) {
        if (!mounted) return;
        await ref
            .read(evolutionViewModelProvider(widget.patientId).notifier)
            .signEvolution(evo.id);
      }
      if (!mounted) return;
      if (plan != null && plan.status == TreatmentPlanStatus.draft) {
        await ref
            .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
            .approvePlan(plan.id);
      } else {
        await ref
            .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
            .refresh();
      }
      _invalidateRelated();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Plano de tratamento assinado e concluído com sucesso!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao assinar pendências: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _signingIds.remove('__all__'));
    }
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
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao atualizar status: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _exportPdf(List<TreatmentPlan> plans) async {
    if (kIsWeb || !OfflinePolicy.isOfflineModeEnabled) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'A exportação local de arquivos PDF está disponível apenas nos computadores da clínica.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }
    try {
      final file = await ProntuarioPdfService.generateTreatmentPlansPdf(
        patientName: widget.patientName,
        plans: plans,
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

    final evolutions = evolutionsAsync.valueOrNull ?? const <Evolution>[];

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
              tooltip: 'Exportar Plano(s) em PDF',
              onPressed: () => _exportPdf(planAsync.valueOrNull!),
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
      floatingActionButton: canEdit && !planAsync.hasError
          ? FloatingActionButton.extended(
              backgroundColor: cs.primary,
              foregroundColor: cs.onPrimary,
              onPressed: () => _showAddProcedureDialog(),
              icon: const Icon(Icons.add),
              label: const Text('Adicionar Procedimento', style: TextStyle(fontWeight: FontWeight.bold)),
            )
          : null,
      body: planAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(error: err, onRetry: () => ref.invalidate(treatmentPlanViewModelProvider(widget.patientId))),
        data: (plans) {
          // Prioriza plano aberto (Draft/Approved/InProgress) como principal; demais ficam no histórico abaixo
          TreatmentPlan? activePlan;
          for (final p in plans) {
            if (p.status != TreatmentPlanStatus.completed &&
                p.status != TreatmentPlanStatus.canceled) {
              activePlan = p;
              break;
            }
          }
          activePlan ??= plans.isNotEmpty ? plans.first : null;
          final historicalPlans = plans.where((p) => p.id != activePlan?.id).toList();

          final allItems = plans.expand((p) => p.items).toList();
          final matched = _matchEvolutionsToItems(allItems, evolutions);
          final linkedByItemId = matched.linkedByItemId;
          final standaloneEvolutions = matched.standaloneEvolutions;

          final activeItems = activePlan?.items ?? const <TreatmentItem>[];

          if (allItems.isEmpty && standaloneEvolutions.isEmpty) {
            return _buildEmptyState(context, canEdit: canEdit);
          }

          final signablePendingEvos = evolutions
              .where((e) => !e.isSignedByProfessor && _canSignEvolution(currentUser, e))
              .toList();
          final totalPendingSignatures = evolutions.where((e) => !e.isSignedByProfessor).length +
              (activePlan != null && activePlan.status == TreatmentPlanStatus.draft && evolutions.isEmpty ? 1 : 0);

          return ListView(
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 96),
            children: [
              _buildUnifiedHeader(
                context,
                plan: activePlan,
                currentUser: currentUser,
                totalPendingSignatures: totalPendingSignatures,
                signablePendingEvos: signablePendingEvos,
              ),
              const SizedBox(height: 16),
              if (activePlan != null)
                ...activeItems.map((item) {
                  final evo = linkedByItemId[item.id];
                  return _buildProcedureEvolutionCard(
                    context,
                    plan: activePlan!,
                    item: item,
                    evolution: evo,
                    currentUser: currentUser,
                    linkedByItemId: linkedByItemId,
                  );
                }),
              ...standaloneEvolutions.map(
                (evo) => _buildStandaloneEvolutionCard(
                  context,
                  plan: activePlan,
                  evolution: evo,
                  currentUser: currentUser,
                  linkedByItemId: linkedByItemId,
                ),
              ),
              if (historicalPlans.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text(
                  'PLANOS ANTERIORES (${historicalPlans.length})',
                  style: TextStyle(
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                    letterSpacing: 0.6,
                    color: cs.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 10),
                for (final oldPlan in historicalPlans) ...[
                  Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                    decoration: BoxDecoration(
                      color: cs.surfaceContainerLow,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: cs.outlineVariant),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.history, size: 18, color: cs.onSurfaceVariant),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            '${oldPlan.description} • ${_planStatusLabel(oldPlan.status)} • ${DateFormat('dd/MM/yyyy').format(oldPlan.createdAt.toLocal())}',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w700,
                              color: cs.onSurface,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  ...oldPlan.items.map((item) {
                    final evo = linkedByItemId[item.id];
                    return _buildProcedureEvolutionCard(
                      context,
                      plan: oldPlan,
                      item: item,
                      evolution: evo,
                      currentUser: currentUser,
                      linkedByItemId: linkedByItemId,
                    );
                  }),
                ],
              ],
            ],
          );
        },
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, {bool canEdit = true}) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.assignment_outlined, size: 72, color: cs.onSurfaceVariant),
            const SizedBox(height: 16),
            Text(
              'Nenhum procedimento registrado.',
              style: TextStyle(color: cs.onSurface, fontSize: 15, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 6),
            Text(
              'Ao adicionar um procedimento, ele já entra automaticamente na fila de assinatura do professor.',
              textAlign: TextAlign.center,
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12.5),
            ),
            if (canEdit) ...[
              const SizedBox(height: 24),
              FilledButton.icon(
                onPressed: () => _showAddProcedureDialog(),
                icon: const Icon(Icons.add),
                label: const Text('Adicionar Primeiro Procedimento'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildUnifiedHeader(
    BuildContext context, {
    required TreatmentPlan? plan,
    required User? currentUser,
    required int totalPendingSignatures,
    required List<Evolution> signablePendingEvos,
  }) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);

    final activeItems = (plan?.items ?? const <TreatmentItem>[])
        .where((i) => i.status != TreatmentItemStatus.canceled)
        .toList();
    final completedCount = activeItems.where((i) => i.status == TreatmentItemStatus.completed).length;
    final progress = activeItems.isEmpty ? 0.0 : completedCount / activeItems.length;
    final isDraft = plan != null && plan.status == TreatmentPlanStatus.draft;
    final canBulkSign = _canApprove(currentUser) && (isDraft || signablePendingEvos.isNotEmpty);
    final isBusyAll = _signingIds.contains('__all__');

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (isDraft || totalPendingSignatures > 0)
              ? warningColor.withValues(alpha: 0.5)
              : cs.outlineVariant,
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
                    plan != null
                        ? _planStatusLabel(plan.status)
                        : 'Evoluções e Assinaturas Clínicas',
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: (isDraft || totalPendingSignatures > 0) ? warningColor : cs.primary,
                      fontSize: 15,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '$completedCount de ${activeItems.length} procedimento(s) concluído(s)'
                    '${totalPendingSignatures > 0 ? " • $totalPendingSignatures aguardando assinatura" : " • Todas assinaturas em dia"}',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
              if (canBulkSign)
                FilledButton.icon(
                  onPressed: isBusyAll ? null : () => _signAllPending(plan, signablePendingEvos),
                  icon: isBusyAll
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Icon(Icons.verified_outlined, size: 18),
                  label: const Text('Assinar / Aprovar Plano'),
                  style: FilledButton.styleFrom(
                    backgroundColor: successColor,
                    foregroundColor: Colors.white,
                  ),
                ),
            ],
          ),
          if (activeItems.isNotEmpty) ...[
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
        ],
      ),
    );
  }

  Widget _buildProcedureEvolutionCard(
    BuildContext context, {
    required TreatmentPlan plan,
    required TreatmentItem item,
    required Evolution? evolution,
    required User? currentUser,
    required Map<String, Evolution> linkedByItemId,
  }) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);
    final statusColor = _itemStatusColor(context, item.status);

    final canEdit = _canEditPlan(currentUser);
    final isSupervisor = _canApprove(currentUser);
    final isPlanClosed = plan.status == TreatmentPlanStatus.completed ||
        plan.status == TreatmentPlanStatus.canceled;
    final canDelete = canEdit &&
        ((plan.status == TreatmentPlanStatus.draft) || (isSupervisor && !isPlanClosed));

    // HIGH-18: Aluno só altera status (Pending/InProgress) em planos aprovados/em andamento
    // e nunca em itens já concluídos ou cancelados.
    final canStudentChangeStatus = !isSupervisor &&
        canEdit &&
        (plan.status == TreatmentPlanStatus.approved ||
            plan.status == TreatmentPlanStatus.inProgress ||
            plan.status == TreatmentPlanStatus.active) &&
        item.status != TreatmentItemStatus.completed &&
        item.status != TreatmentItemStatus.canceled;
    final canSupervisorChangeStatus =
        isSupervisor && plan.status != TreatmentPlanStatus.canceled;
    final canChangeStatus = canSupervisorChangeStatus || canStudentChangeStatus;

    // HIGH-29: Nunca exibe "Assinado pelo Professor" se não houver evolução assinada
    final bool isSigned = evolution != null && evolution.isSignedByProfessor;
    final bool isApprovedWithoutEvolution =
        evolution == null && plan.status != TreatmentPlanStatus.draft && plan.status != TreatmentPlanStatus.canceled;
    final bool canSignNow = !isSigned &&
        (evolution != null
            ? _canSignEvolution(currentUser, evolution)
            : (plan.status == TreatmentPlanStatus.draft && _canApprove(currentUser)));
    final bool isSigning = _signingIds.contains(item.id);

    final badgeColor = isSigned
        ? successColor
        : (isApprovedWithoutEvolution ? cs.primary : warningColor);
    final badgeIcon = isSigned
        ? Icons.verified_outlined
        : (isApprovedWithoutEvolution ? Icons.check_circle_outline : Icons.draw_outlined);
    final badgeText = isSigned
        ? 'Assinado pelo Professor'
        : (isApprovedWithoutEvolution ? 'Plano Aprovado (sem evolução)' : 'Aguardando Assinatura');

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: (isSigned || isApprovedWithoutEvolution)
              ? cs.outlineVariant
              : warningColor.withValues(alpha: 0.45),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              CircleAvatar(
                backgroundColor: statusColor.withValues(alpha: 0.14),
                child: Text(
                  item.toothNumber != null ? '${item.toothNumber}' : 'G',
                  style: TextStyle(color: statusColor, fontWeight: FontWeight.bold, fontSize: 12),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      item.procedureName,
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 15,
                        color: cs.onSurface,
                        decoration: item.status == TreatmentItemStatus.canceled
                            ? TextDecoration.lineThrough
                            : null,
                      ),
                    ),
                    if (item.observation != null && item.observation!.trim().isNotEmpty) ...[
                      const SizedBox(height: 4),
                      Text(
                        item.observation!,
                        style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant, height: 1.35),
                      ),
                    ],
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 6,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: statusColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            _itemStatusLabel(item.status),
                            style: TextStyle(color: statusColor, fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: badgeColor.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                badgeIcon,
                                size: 12,
                                color: badgeColor,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                badgeText,
                                style: TextStyle(
                                  color: badgeColor,
                                  fontSize: 11,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
              if (canChangeStatus || canDelete)
                PopupMenuButton<String>(
                  onSelected: (action) async {
                    if (action == 'delete') {
                      try {
                        await ref
                            .read(treatmentPlanViewModelProvider(widget.patientId).notifier)
                            .removeItem(plan.id, item.id);
                        if (mounted && evolution != null && !evolution.isSignedByProfessor) {
                          try {
                            await ref
                                .read(evolutionViewModelProvider(widget.patientId).notifier)
                                .deleteEvolution(evolution.id);
                          } catch (_) {
                            // Não bloqueia a remoção do item caso o usuário não possa apagar evolução de terceiro
                          }
                        }
                        _invalidateRelated();
                      } catch (e) {
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            SnackBar(content: Text('Erro ao remover item: $e'), backgroundColor: Colors.red),
                          );
                        }
                      }
                    } else {
                      final target = TreatmentItemStatus.values
                          .cast<TreatmentItemStatus?>()
                          .firstWhere((s) => s?.name == action, orElse: () => null);
                      if (target != null) {
                        await _changeItemStatus(plan, item, target);
                      }
                    }
                  },
                  itemBuilder: (context) => [
                    if (canChangeStatus) ...[
                      const PopupMenuItem(value: 'pending', child: Text('Marcar Pendente')),
                      const PopupMenuItem(value: 'inProgress', child: Text('Marcar Em andamento')),
                      if (isSupervisor) ...[
                        const PopupMenuItem(value: 'completed', child: Text('Marcar Concluído')),
                        const PopupMenuItem(value: 'canceled', child: Text('Cancelar item')),
                      ],
                    ],
                    if (canDelete) ...[
                      if (canChangeStatus) const PopupMenuDivider(),
                      const PopupMenuItem(
                        value: 'delete',
                        child: Text('Remover', style: TextStyle(color: Colors.red)),
                      ),
                    ],
                  ],
                ),
            ],
          ),
          if (evolution != null || (plan.responsiblePair != null && plan.responsiblePair!.isNotEmpty)) ...[
            const SizedBox(height: 10),
            Builder(
              builder: (_) {
                final rawPair = (evolution?.responsiblePair?.trim().isNotEmpty ?? false)
                    ? evolution!.responsiblePair!.trim()
                    : (plan.responsiblePair?.trim().isNotEmpty ?? false)
                        ? plan.responsiblePair!.trim()
                        : null;
                final studentLabel = (evolution?.studentName?.trim().isNotEmpty ?? false)
                    ? evolution!.studentName!.trim()
                    : null;
                final effectiveActor = rawPair ?? studentLabel;
                final isPairLabel = effectiveActor != null && effectiveActor.contains('/');
                return Wrap(
                  spacing: 14,
                  runSpacing: 4,
                  children: [
                    if (evolution != null)
                      Text(
                        '${DateFormat('dd/MM/yyyy HH:mm').format(evolution.createdAt.toLocal())} • ${evolution.clinicName ?? "Clínica"}',
                        style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                      ),
                    if (effectiveActor != null && effectiveActor.isNotEmpty)
                      Text(
                        isPairLabel ? 'Dupla: $effectiveActor' : 'Aluno: $effectiveActor',
                        style: TextStyle(
                          fontSize: 11.5,
                          color: isPairLabel ? cs.secondary : cs.onSurfaceVariant,
                          fontWeight: isPairLabel ? FontWeight.w600 : FontWeight.normal,
                        ),
                      ),
                    if (evolution?.professorName != null && evolution!.professorName!.isNotEmpty)
                      Text(
                        'Prof: ${evolution.professorName}',
                        style: TextStyle(fontSize: 11.5, color: cs.primary, fontWeight: FontWeight.w600),
                      ),
                  ],
                );
              },
            ),
            if (isSigned && evolution.signedAt != null) ...[
              const SizedBox(height: 6),
              Text(
                'Assinado digitalmente em ${DateFormat('dd/MM/yyyy HH:mm').format(evolution.signedAt!.toLocal())}',
                style: TextStyle(fontSize: 11.5, color: successColor, fontWeight: FontWeight.w600),
              ),
            ],
          ],
          if (canSignNow) ...[
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: isSigning
                  ? null
                  : () => _signProcedure(
                        plan: plan,
                        evolution: evolution,
                        busyKey: item.id,
                        linkedByItemId: linkedByItemId,
                      ),
              icon: isSigning
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.draw_outlined, size: 17),
              label: const Text('Assinar Procedimento'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(double.infinity, 40),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildStandaloneEvolutionCard(
    BuildContext context, {
    required TreatmentPlan? plan,
    required Evolution evolution,
    required User? currentUser,
    required Map<String, Evolution> linkedByItemId,
  }) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);
    final signed = evolution.isSignedByProfessor;
    final canSign = !signed && _canSignEvolution(currentUser, evolution);
    final isSigning = _signingIds.contains(evolution.id);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: signed ? cs.outlineVariant : warningColor.withValues(alpha: 0.45),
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
                  '${DateFormat('dd/MM/yyyy HH:mm').format(evolution.createdAt.toLocal())} • ${evolution.clinicName ?? "Clínica Geral"}',
                  style: TextStyle(fontWeight: FontWeight.bold, color: cs.onSurface, fontSize: 13.5),
                ),
              ),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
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
          const SizedBox(height: 8),
          Text(evolution.displayDescription, style: TextStyle(height: 1.4, color: cs.onSurface)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              Text('Prof: ${evolution.professorName ?? "Não inf."}', style: TextStyle(fontSize: 12, color: cs.primary)),
              Text('Aluno: ${evolution.studentName ?? "Não inf."}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
            ],
          ),
          if (signed && evolution.signedAt != null) ...[
            const SizedBox(height: 6),
            Text(
              'Assinado digitalmente em ${DateFormat('dd/MM/yyyy HH:mm').format(evolution.signedAt!.toLocal())}',
              style: TextStyle(fontSize: 11.5, color: successColor, fontWeight: FontWeight.w600),
            ),
          ],
          if (canSign) ...[
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: isSigning
                  ? null
                  : () => _signProcedure(
                        plan: plan,
                        evolution: evolution,
                        busyKey: evolution.id,
                        linkedByItemId: linkedByItemId,
                      ),
              icon: isSigning
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.draw_outlined, size: 17),
              label: const Text('Assinar Evolução'),
              style: FilledButton.styleFrom(
                minimumSize: const Size(double.infinity, 40),
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _AddProcedureDialog extends ConsumerStatefulWidget {
  final String patientId;
  final List<String> options;
  final List<Procedure> catalogProcedures;
  final String? initialObservation;
  final Future<void> Function(
    TreatmentItem item,
    String? professorId,
    String? clinicId,
    String? studentId,
  ) onSave;

  const _AddProcedureDialog({
    required this.patientId,
    required this.options,
    this.catalogProcedures = const [],
    this.initialObservation,
    required this.onSave,
  });

  @override
  ConsumerState<_AddProcedureDialog> createState() => _AddProcedureDialogState();
}

class _AddProcedureDialogState extends ConsumerState<_AddProcedureDialog> {
  String? _selectedProcedure;
  String? _selectedClinicId;
  bool _clinicManuallySelected = false;
  String? _selectedProfessorId;
  String? _selectedStudentId;
  bool _defaultsApplied = false;
  final _toothController = TextEditingController();
  late final TextEditingController _obsController;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _obsController = TextEditingController(text: widget.initialObservation ?? '');
  }

  @override
  void dispose() {
    _toothController.dispose();
    _obsController.dispose();
    super.dispose();
  }

  String _formatSaveError(Object e) {
    if (e is DioException) {
      final data = e.response?.data;
      if (data is Map) {
        final msg = (data['message'] ?? data['Message'] ?? data['title'] ?? data['error'])?.toString().trim();
        if (msg != null && msg.isNotEmpty) return msg;
      } else if (data is String && data.trim().isNotEmpty) {
        return data.trim();
      }
      final status = e.response?.statusCode;
      if (status != null) return 'Falha na comunicação com o servidor (HTTP $status).';
    }
    return e.toString().replaceFirst('Exception: ', '');
  }

  Future<void> _submit({
    required String? effectiveProfessorId,
    required String? effectiveClinicId,
    required String? effectiveStudentId,
  }) async {
    if (_isSaving) return;
    if (_selectedProcedure == null) {
      setState(() => _errorMessage = 'Selecione um procedimento.');
      return;
    }

    final toothText = _toothController.text.trim();
    int? parsedTooth;
    List<int> multipleTeeth = const [];
    if (toothText.isNotEmpty) {
      final rawTokens = toothText
          .split(RegExp(r'[,;\s/]+'))
          .where((t) => t.isNotEmpty)
          .toList();
      final parsedList = <int>[];
      for (final token in rawTokens) {
        final value = int.tryParse(token);
        if (value == null || value < 1 || value > 99) {
          setState(() => _errorMessage =
              'Número do dente inválido: "$token" (informe entre 1 e 99, ex.: 16 ou 11, 22, 23).');
          return;
        }
        if (!parsedList.contains(value)) {
          parsedList.add(value);
        }
      }
      if (parsedList.length == 1) {
        parsedTooth = parsedList.first;
      } else if (parsedList.length > 1) {
        multipleTeeth = parsedList;
      }
    }

    final rawObsText = _obsController.text.trim();
    final obsText = multipleTeeth.isNotEmpty
        ? (rawObsText.isNotEmpty
            ? 'Dentes: ${multipleTeeth.join(', ')} — $rawObsText'
            : 'Dentes: ${multipleTeeth.join(', ')}')
        : rawObsText;
    if (obsText.length > 1000) {
      setState(() => _errorMessage = 'Observações devem ter no máximo 1000 caracteres.');
      return;
    }

    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });

    try {
      final isDemo = OfflineDemoSession.isActive;
      final selectedNameLower = _selectedProcedure!.trim().toLowerCase();
      Procedure? matchedCatalog;
      for (final p in widget.catalogProcedures) {
        if (p.name.trim().toLowerCase() == selectedNameLower) {
          matchedCatalog = p;
          break;
        }
      }
      final resolvedProcedureId = (matchedCatalog != null && matchedCatalog.id.isNotEmpty)
          ? matchedCatalog.id
          : (isDemo ? OfflineDemoSession.newDemoUuid() : const Uuid().v4());

      final newItem = TreatmentItem(
        id: isDemo ? OfflineDemoSession.newDemoUuid() : const Uuid().v4(),
        procedureId: resolvedProcedureId,
        procedureName: _selectedProcedure!,
        toothNumber: parsedTooth,
        observation: obsText,
        status: TreatmentItemStatus.pending,
      );
      await widget.onSave(newItem, effectiveProfessorId, effectiveClinicId, effectiveStudentId);
      if (mounted) {
        Navigator.of(context).pop(true);
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isSaving = false;
          _errorMessage = 'Erro ao salvar: ${_formatSaveError(e)}';
        });
      }
    }
  }

  List<({String id, String name})> _resolveClinicLinkedStudents({
    required String? clinicId,
    required List<Clinic> clinics,
    required List<StudentPair> activePairs,
    required List<User> allUsers,
    required List<User> activeStudentUsers,
  }) {
    if (clinics.isEmpty) {
      return activeStudentUsers.map((u) => (id: u.id, name: u.name)).toList();
    }
    if (clinicId == null || clinicId.isEmpty) {
      return const [];
    }

    final activeUserById = <String, User>{
      for (final u in allUsers)
        if (u.isActive) u.id: u,
    };
    final inactiveUserIds = <String>{
      for (final u in allUsers)
        if (!u.isActive) u.id,
    };

    final byId = <String, String>{};
    void addLinked(String? rawId, String? fallbackName) {
      final id = rawId?.trim() ?? '';
      if (id.isEmpty || inactiveUserIds.contains(id)) return;
      final activeUser = activeUserById[id];
      final resolvedName = (activeUser?.name.trim().isNotEmpty == true)
          ? activeUser!.name.trim()
          : (fallbackName?.trim() ?? '');
      if (resolvedName.isEmpty) return;
      byId.putIfAbsent(id, () => resolvedName);
    }

    for (final pair in activePairs) {
      if (!pair.isActive || pair.clinicId != clinicId) continue;
      addLinked(pair.studentAId, pair.studentAName);
      addLinked(pair.studentBId, pair.studentBName);
    }

    final result = byId.entries.map((e) => (id: e.key, name: e.value)).toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    return result;
  }

  @override
  Widget build(BuildContext context) {
    final currentUser = ref.watch(authViewModelProvider).user;
    final isSupervisor = currentUser != null &&
        (currentUser.role == UserRole.admin ||
            currentUser.role == UserRole.coordenador ||
            currentUser.role == UserRole.professor);
    final clinics = (ref.watch(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[])
        .where((c) => c.isActive)
        .toList();
    final users = ref.watch(activeUsersLookupProvider).valueOrNull ?? const <User>[];
    final supervisors = users
        .where((u) =>
            u.isActive &&
            (u.role == UserRole.professor ||
                u.role == UserRole.admin ||
                u.role == UserRole.coordenador))
        .toList();
    final studentUsers = users
        .where((u) => u.isActive && u.role == UserRole.aluno)
        .toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    final semesterPairsAsync = ref.watch(activeSemesterPairsProvider);
    final fallbackPairs = ref.watch(academicViewModelProvider.select((s) => s.pairs));
    final allActivePairs = (semesterPairsAsync.valueOrNull ?? fallbackPairs)
        .where((p) => p.isActive)
        .toList();
    final isPairsLoading = semesterPairsAsync.isLoading && allActivePairs.isEmpty;

    if (!_defaultsApplied) {
      final appts = ref.watch(allAppointmentsProvider).valueOrNull;
      if (appts != null) {
        final patientAppts = appts
            .where((a) => a.patientId == widget.patientId && a.status.name != 'cancelled')
            .toList()
          ..sort((a, b) => b.startTime.compareTo(a.startTime));
        if (patientAppts.isNotEmpty) {
          final latest = patientAppts.first;
          if (!_clinicManuallySelected &&
              _selectedClinicId == null &&
              latest.clinicId.isNotEmpty &&
              clinics.any((c) => c.id == latest.clinicId)) {
            _selectedClinicId = latest.clinicId;
          }
          if (isSupervisor &&
              _selectedStudentId == null &&
              latest.studentId != null &&
              latest.studentId!.isNotEmpty) {
            _selectedStudentId = latest.studentId;
          }
        }
        _defaultsApplied = true;
      } else if (!_clinicManuallySelected && _selectedClinicId == null && clinics.length == 1) {
        _selectedClinicId = clinics.first.id;
      }
    }

    final safeProcedure =
        (_selectedProcedure != null && widget.options.contains(_selectedProcedure))
            ? _selectedProcedure
            : null;
    final safeClinicId =
        (_selectedClinicId != null && clinics.any((c) => c.id == _selectedClinicId))
            ? _selectedClinicId
            : null;
    final safeProfessorId =
        (_selectedProfessorId != null && supervisors.any((p) => p.id == _selectedProfessorId))
            ? _selectedProfessorId
            : null;

    final eligibleStudents = _resolveClinicLinkedStudents(
      clinicId: safeClinicId,
      clinics: clinics,
      activePairs: allActivePairs,
      allUsers: users,
      activeStudentUsers: studentUsers,
    );
    final safeStudentId =
        (_selectedStudentId != null && eligibleStudents.any((u) => u.id == _selectedStudentId))
            ? _selectedStudentId
            : null;
    final formalPairsForClinic = allActivePairs
        .where((p) => p.isFormalPair && (safeClinicId == null || p.clinicId == safeClinicId))
        .toList();

    String studentDisplayLabel(({String id, String name}) s) {
      final clinicPair = formalPairsForClinic
          .where((p) => p.studentAId == s.id || p.studentBId == s.id)
          .firstOrNull;
      if (clinicPair != null && clinicPair.displayName.isNotEmpty) {
        return '${s.name} (Dupla: ${clinicPair.displayName})';
      }
      return s.name;
    }

    String? studentHelperText;
    if (clinics.isNotEmpty && safeClinicId == null) {
      studentHelperText = 'Selecione a clínica do atendimento para listar os alunos vinculados.';
    } else if (isPairsLoading) {
      studentHelperText = 'Carregando alunos vinculados à clínica...';
    } else if (clinics.isNotEmpty && safeClinicId != null && eligibleStudents.isEmpty) {
      studentHelperText = 'Nenhum aluno vinculado a esta clínica na Gestão Acadêmica.';
    }

    return AlertDialog(
      title: const Text('Novo Procedimento / Evolução'),
      content: SizedBox(
        width: 500,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.only(top: 6),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    DropdownButtonFormField<String>(
                      key: ValueKey('tp_proc_${safeProcedure ?? ''}'),
                      initialValue: safeProcedure,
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
                                if (!_clinicManuallySelected && v != null) {
                                  final lower = v.trim().toLowerCase();
                                  for (final p in widget.catalogProcedures) {
                                    if (p.name.trim().toLowerCase() == lower) {
                                      final catLower = p.category.trim().toLowerCase();
                                      if (catLower.isNotEmpty) {
                                        final matchedClinic = clinics.where((c) {
                                          final cn = c.name.trim().toLowerCase();
                                          return cn.isNotEmpty &&
                                              (cn.contains(catLower) || catLower.contains(cn));
                                        }).firstOrNull;
                                        if (matchedClinic != null &&
                                            matchedClinic.id != _selectedClinicId) {
                                          _selectedClinicId = matchedClinic.id;
                                          _selectedStudentId = null;
                                        }
                                      }
                                      break;
                                    }
                                  }
                                }
                              }),
                    ),
                    const SizedBox(height: 14),
                    TextFormField(
                      controller: _toothController,
                      enabled: !_isSaving,
                      decoration: const InputDecoration(
                        labelText: 'Dente (Elemento - Opcional)',
                        hintText: 'Ex.: 16 ou 11, 22, 23',
                        border: OutlineInputBorder(),
                      ),
                      keyboardType: TextInputType.text,
                      onChanged: (_) {
                        if (_errorMessage != null) setState(() => _errorMessage = null);
                      },
                    ),
                    if (clinics.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      DropdownButtonFormField<String>(
                        key: ValueKey('tp_clinic_${safeClinicId ?? ''}'),
                        initialValue: safeClinicId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Clínica do Atendimento',
                          border: OutlineInputBorder(),
                        ),
                        items: clinics
                            .map((c) => DropdownMenuItem(value: c.id, child: Text(c.name)))
                            .toList(),
                        onChanged: _isSaving
                            ? null
                            : (v) => setState(() {
                                  if (v != _selectedClinicId) {
                                    _selectedStudentId = null;
                                  }
                                  _selectedClinicId = v;
                                  _clinicManuallySelected = true;
                                }),
                      ),
                    ],
                    if (isSupervisor && (clinics.isNotEmpty || eligibleStudents.isNotEmpty)) ...[
                      const SizedBox(height: 14),
                      DropdownButtonFormField<String?>(
                        key: ValueKey('tp_student_${safeClinicId ?? ''}_${safeStudentId ?? ''}'),
                        initialValue: safeStudentId,
                        isExpanded: true,
                        decoration: InputDecoration(
                          labelText: 'Aluno / Dupla Responsável (Produção Acadêmica)',
                          helperText: studentHelperText,
                          helperMaxLines: 2,
                          border: const OutlineInputBorder(),
                        ),
                        items: [
                          const DropdownMenuItem<String?>(
                            value: null,
                            child: Text('Automático (pelo agendamento / usuário atual)'),
                          ),
                          ...eligibleStudents.map((s) => DropdownMenuItem<String?>(
                                value: s.id,
                                child: Text(studentDisplayLabel(s), overflow: TextOverflow.ellipsis),
                              )),
                        ],
                        onChanged: _isSaving ? null : (v) => setState(() => _selectedStudentId = v),
                      ),
                    ] else if (currentUser != null && currentUser.role == UserRole.aluno) ...[
                      Builder(
                        builder: (ctx) {
                          final myPair = formalPairsForClinic
                                  .where((p) =>
                                      p.studentAId == currentUser.id ||
                                      p.studentBId == currentUser.id)
                                  .firstOrNull ??
                              allActivePairs
                                  .where((p) =>
                                      p.isFormalPair &&
                                      (p.studentAId == currentUser.id ||
                                          p.studentBId == currentUser.id))
                                  .firstOrNull;
                          if (myPair == null || myPair.displayName.isEmpty) {
                            return const SizedBox.shrink();
                          }
                          final cs = Theme.of(ctx).colorScheme;
                          return Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Container(
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: cs.secondaryContainer.withValues(alpha: 0.45),
                                borderRadius: BorderRadius.circular(10),
                              ),
                              child: Row(
                                children: [
                                  Icon(Icons.groups_outlined, size: 18, color: cs.onSecondaryContainer),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Text(
                                      'Dupla: ${myPair.displayName} (produção compartilhada)',
                                      style: TextStyle(
                                        fontSize: 12,
                                        fontWeight: FontWeight.w600,
                                        color: cs.onSecondaryContainer,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
                    ],
                    if (supervisors.isNotEmpty) ...[
                      const SizedBox(height: 14),
                      DropdownButtonFormField<String>(
                        key: ValueKey('tp_prof_${safeProfessorId ?? ''}'),
                        initialValue: safeProfessorId,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Professor Supervisor para Assinatura (Opcional)',
                          border: OutlineInputBorder(),
                        ),
                        items: supervisors
                            .map((p) => DropdownMenuItem(value: p.id, child: Text(p.name)))
                            .toList(),
                        onChanged: _isSaving ? null : (v) => setState(() => _selectedProfessorId = v),
                      ),
                    ],
                    const SizedBox(height: 14),
                    TextField(
                      controller: _obsController,
                      enabled: !_isSaving,
                      maxLines: 3,
                      maxLength: 1000,
                      decoration: const InputDecoration(
                        labelText: 'Observações Técnicas',
                        hintText: 'Descreva a indicação clínica ou evolução do procedimento...',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Text(
                      'Ao salvar, o procedimento já ficará pendente para assinatura do professor.',
                      style: TextStyle(
                        fontSize: 11.5,
                        color: Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (_errorMessage != null) ...[
              const SizedBox(height: 10),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.error.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: Theme.of(context).colorScheme.error),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.error_outline, size: 16, color: Theme.of(context).colorScheme.error),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _errorMessage!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                          fontSize: 12.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.of(context).pop(false),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _isSaving
              ? null
              : () => _submit(
                    effectiveProfessorId: safeProfessorId,
                    effectiveClinicId: safeClinicId,
                    effectiveStudentId: safeStudentId,
                  ),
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
