import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/features/academic/presentation/viewmodels/academic_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/prontuario/domain/entities/evolution.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/evolution_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/treatment_plan_viewmodel.dart';

class PendingEvolutionItem {
  final String id;
  final String patientId;
  final String patientName;
  final String studentId;
  final String studentName;
  final String professorId;
  final String professorName;
  final String clinicName;
  final String description;
  final DateTime createdAt;

  String get displayDescription => Evolution.stripItemTag(description);

  const PendingEvolutionItem({
    required this.id,
    required this.patientId,
    required this.patientName,
    this.studentId = '',
    required this.studentName,
    this.professorId = '',
    required this.professorName,
    required this.clinicName,
    required this.description,
    required this.createdAt,
  });

  factory PendingEvolutionItem.fromJson(Map<String, dynamic> json) {
    return PendingEvolutionItem(
      id: (json['id'] ?? '').toString(),
      patientId: (json['patientId'] ?? '').toString(),
      patientName: (json['patientName'] ?? 'Paciente').toString(),
      studentId: (json['studentId'] ?? '').toString(),
      studentName: (json['studentName'] ?? 'Aluno').toString(),
      professorId: (json['professorId'] ?? '').toString(),
      professorName: (json['professorName'] ?? 'Professor').toString(),
      clinicName: (json['clinicName'] ?? 'Clínica Geral').toString(),
      description: (json['description'] ?? '').toString(),
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString())?.toLocal() ?? DateTime.now(),
    );
  }
}

class PendingTreatmentPlanItem {
  final String id;
  final String patientId;
  final String patientName;
  final String description;
  final String createdByName;
  final DateTime createdAt;
  final int itemsCount;
  final List<String> procedureSummaries;

  const PendingTreatmentPlanItem({
    required this.id,
    required this.patientId,
    required this.patientName,
    required this.description,
    required this.createdByName,
    required this.createdAt,
    required this.itemsCount,
    required this.procedureSummaries,
  });

  factory PendingTreatmentPlanItem.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] is List ? json['items'] as List : const [];
    final summaries = rawItems.whereType<Map>().map((item) {
      final name = (item['procedureName'] ?? item['ProcedureName'] ?? 'Procedimento').toString();
      final tooth = item['toothNumber'] ?? item['ToothNumber'];
      return tooth != null ? '$name (Dente $tooth)' : name;
    }).toList();

    final rawPair = (json['responsiblePair'] ?? json['ResponsiblePair'])?.toString().trim();
    final rawCreator = (json['createdByName'] ?? json['CreatedByName'] ?? 'Aluno').toString().trim();
    final effectiveAuthor = (rawPair != null && rawPair.isNotEmpty)
        ? rawPair
        : (rawCreator.isNotEmpty ? rawCreator : 'Aluno');

    return PendingTreatmentPlanItem(
      id: (json['id'] ?? '').toString(),
      patientId: (json['patientId'] ?? '').toString(),
      patientName: (json['patientName'] ?? 'Paciente').toString(),
      description: (json['description'] ?? 'Plano de tratamento').toString(),
      createdByName: effectiveAuthor,
      createdAt: DateTime.tryParse((json['createdAt'] ?? '').toString())?.toLocal() ?? DateTime.now(),
      itemsCount: (json['itemsCount'] as num?)?.toInt() ?? summaries.length,
      procedureSummaries: summaries,
    );
  }
}

class PendingApprovalsData {
  final List<PendingEvolutionItem> evolutions;
  final List<PendingTreatmentPlanItem> plans;

  const PendingApprovalsData({
    required this.evolutions,
    required this.plans,
  });

  int get totalPending => evolutions.length + plans.length;
}

final pendingApprovalsProvider = FutureProvider.autoDispose<PendingApprovalsData>((ref) async {
  ref.watch(sessionEpochProvider);
  final user = ref.watch(authViewModelProvider.select((s) => s.user));
  final isSupervisor = user != null &&
      (user.role == UserRole.admin ||
          user.role == UserRole.coordenador ||
          user.role == UserRole.professor);
  // HIGH-17: Nunca consulta API nem cai em SQLite local sem sessão autenticada de supervisor.
  if (!isSupervisor) {
    return const PendingApprovalsData(evolutions: [], plans: []);
  }

  final api = ref.watch(apiClientProvider);
  final db = ref.watch(databaseProvider);

  List<PendingEvolutionItem> evolutions = [];
  List<PendingTreatmentPlanItem> plans = [];

  if (!OfflineDemoSession.isActive) {
    try {
      final responses = await Future.wait([
        api.instance.get('/evolutions/pending'),
        api.instance.get('/treatmentplans/pending'),
      ]);
      final rawEvos = responses[0].data is List ? responses[0].data as List : const [];
      evolutions = rawEvos
          .whereType<Map>()
          .map((e) => PendingEvolutionItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();

      final rawPlans = responses[1].data is List ? responses[1].data as List : const [];
      plans = rawPlans
          .whereType<Map>()
          .map((e) => PendingTreatmentPlanItem.fromJson(Map<String, dynamic>.from(e)))
          .toList();

      return PendingApprovalsData(evolutions: evolutions, plans: plans);
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) {
        rethrow;
      }
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      // Fallback para cache local SQLite apenas em indisponibilidade de rede/servidor (computadores)
    } catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      // Fallback para cache local SQLite quando offline (computadores)
    }
  }

  OfflinePolicy.ensureOfflineAllowed();

  final isDemo = OfflineDemoSession.isActive;
  final storage = ref.read(storageServiceProvider);
  final pendingOwnerId = isDemo ? null : await storage.getPendingQueueOwnerId();
  final canUseUnsynced = isDemo ||
      (user.id.isNotEmpty &&
          (pendingOwnerId == null ||
              pendingOwnerId.isEmpty ||
              pendingOwnerId == user.id));

  final localPatients = await db.select(db.patientsLocal).get();
  final patientNames = <String, String>{
    for (final p in localPatients)
      if ((isDemo ? OfflineDemoSession.isDemoId(p.id) : !OfflineDemoSession.isDemoId(p.id)) &&
          (p.isSynced || canUseUnsynced))
        p.id: p.fullName,
  };

  final localEvos = await db.select(db.evolutionsLocal).get();
  evolutions = localEvos
      .where((e) =>
          !e.isSignedByProfessor &&
          (e.isSynced || canUseUnsynced) &&
          (isDemo ? OfflineDemoSession.isDemoId(e.patientId) : !OfflineDemoSession.isDemoId(e.patientId)))
      .map(
        (e) => PendingEvolutionItem(
          id: e.id,
          patientId: e.patientId,
          patientName: patientNames[e.patientId] ?? 'Paciente',
          studentId: e.studentId ?? '',
          studentName: e.studentName ?? 'Aluno',
          professorId: e.professorId ?? '',
          professorName: e.professorName ?? 'Professor',
          clinicName: e.clinicName ?? 'Clínica Geral',
          description: e.description,
          createdAt: e.createdAt.toLocal(),
        ),
      )
      .toList()
    ..sort((a, b) => b.createdAt.compareTo(a.createdAt));

  final localSheets = await db.select(db.odontogramLocal).get();
  for (final row in localSheets) {
    if (!row.patientId.startsWith('tp_')) continue;
    if (!row.isSynced && !canUseUnsynced) continue;
    final patId = row.patientId.substring(3);
    if (isDemo ? !OfflineDemoSession.isDemoId(patId) : OfflineDemoSession.isDemoId(patId)) continue;
    try {
      final decoded = jsonDecode(row.dataJson);
      if (decoded is Map) {
        final plan = TreatmentPlan.fromJson(Map<String, dynamic>.from(decoded));
        if (plan.status == TreatmentPlanStatus.draft && plan.items.isNotEmpty) {
          plans.add(
            PendingTreatmentPlanItem(
              id: plan.id,
              patientId: patId,
              patientName: patientNames[patId] ?? 'Paciente',
              description: plan.description.isEmpty ? 'Plano de tratamento' : plan.description,
              createdByName: 'Aluno',
              createdAt: row.lastUpdated.toLocal(),
              itemsCount: plan.items.length,
              procedureSummaries: plan.items
                  .map((i) => i.toothNumber != null
                      ? '${i.procedureName} (Dente ${i.toothNumber})'
                      : i.procedureName)
                  .toList(),
            ),
          );
        }
      }
    } catch (_) {}
  }
  plans.sort((a, b) => b.createdAt.compareTo(a.createdAt));

  return PendingApprovalsData(evolutions: evolutions, plans: plans);
});

/// Painel centralizado de Pendências para Assinatura e Aprovação Docente.
class PendingApprovalsScreen extends ConsumerStatefulWidget {
  const PendingApprovalsScreen({super.key});

  @override
  ConsumerState<PendingApprovalsScreen> createState() => _PendingApprovalsScreenState();
}

class _PendingApprovalsScreenState extends ConsumerState<PendingApprovalsScreen> {
  String _search = '';
  String _selectedClinic = 'Todas';
  final Set<String> _busyIds = {};
  RealtimeService? _attachedRealtime;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      _attachRealtime(ref.read(realtimeServiceProvider));
    });
  }

  @override
  void dispose() {
    _attachedRealtime?.off('ProntuarioUpdated', _onProntuarioUpdated);
    _attachedRealtime = null;
    super.dispose();
  }

  void _onProntuarioUpdated(List<Object?>? args) {
    if (!mounted) return;
    ref.invalidate(pendingApprovalsProvider);
  }

  void _attachRealtime(RealtimeService realtime) {
    if (identical(_attachedRealtime, realtime)) return;
    _attachedRealtime?.off('ProntuarioUpdated', _onProntuarioUpdated);
    _attachedRealtime = realtime;
    realtime.on('ProntuarioUpdated', _onProntuarioUpdated);
  }

  bool _canSignEvolution(User? user, PendingEvolutionItem item) {
    if (user == null) return false;
    if (user.role == UserRole.admin || user.role == UserRole.coordenador) {
      return true;
    }
    if (user.role != UserRole.professor) return false;
    final isUnassigned = item.professorId.isEmpty ||
        (item.studentId.isNotEmpty && item.professorId == item.studentId);
    return isUnassigned || item.professorId == user.id;
  }

  bool _matchesQuery(String text) {
    if (_search.trim().isEmpty) return true;
    return text.toLowerCase().contains(_search.trim().toLowerCase());
  }

  Future<void> _openProntuario(String patientId, String patientName) async {
    final patients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    Patient? patient = patients.where((p) => p.id == patientId).firstOrNull;
    if (patient == null) {
      try {
        patient = await ref.read(patientRepositoryProvider).getPatientById(patientId);
      } catch (_) {
        patient = null;
      }
    }
    if (!mounted) return;
    if (patient == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Não foi possível localizar o cadastro completo de $patientName.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    context.push('/dashboard/patients/prontuario', extra: patient);
  }

  Future<void> _signEvolution(PendingEvolutionItem item) async {
    setState(() => _busyIds.add(item.id));
    try {
      await ref.read(prontuarioRepositoryProvider).signEvolution(item.id);
      if (!mounted) return;
      ref.invalidate(pendingApprovalsProvider);
      ref.invalidate(dashboardSummaryProvider);
      ref.invalidate(academicViewModelProvider);
      ref.invalidate(prontuarioSummaryProvider(item.patientId));
      ref.invalidate(clinicalTimelineProvider(item.patientId));
      ref.invalidate(evolutionViewModelProvider(item.patientId));
      ref.invalidate(treatmentPlanViewModelProvider(item.patientId));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Evolução de ${item.patientName} assinada com sucesso!'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao assinar evolução: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(item.id));
    }
  }

  Future<void> _approvePlan(PendingTreatmentPlanItem item) async {
    setState(() => _busyIds.add(item.id));
    try {
      await ref.read(prontuarioRepositoryProvider).approveTreatmentPlan(item.id);
      if (!mounted) return;
      ref.invalidate(pendingApprovalsProvider);
      ref.invalidate(dashboardSummaryProvider);
      ref.invalidate(academicViewModelProvider);
      ref.invalidate(prontuarioSummaryProvider(item.patientId));
      ref.invalidate(clinicalTimelineProvider(item.patientId));
      ref.invalidate(evolutionViewModelProvider(item.patientId));
      ref.invalidate(treatmentPlanViewModelProvider(item.patientId));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Plano de tratamento de ${item.patientName} assinado e concluído!'),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao aprovar plano: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _busyIds.remove(item.id));
    }
  }

  @override
  Widget build(BuildContext context) {
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      _attachRealtime(next);
    });
    final cs = Theme.of(context).colorScheme;
    final asyncData = ref.watch(pendingApprovalsProvider);

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Pendências para Assinatura'),
          actions: [
            IconButton(
              icon: const Icon(Icons.refresh),
              tooltip: 'Atualizar pendências',
              onPressed: () => ref.invalidate(pendingApprovalsProvider),
            ),
          ],
          bottom: asyncData.whenOrNull(
                data: (data) => TabBar(
                  labelColor: cs.primary,
                  unselectedLabelColor: cs.onSurfaceVariant,
                  indicatorColor: cs.primary,
                  tabs: [
                    Tab(
                      icon: const Icon(Icons.draw_outlined, size: 18),
                      text: 'Evoluções (${data.evolutions.length})',
                    ),
                    Tab(
                      icon: const Icon(Icons.assignment_turned_in_outlined, size: 18),
                      text: 'Planos de Tratamento (${data.plans.length})',
                    ),
                  ],
                ),
              ) ??
              TabBar(
                labelColor: cs.primary,
                unselectedLabelColor: cs.onSurfaceVariant,
                indicatorColor: cs.primary,
                tabs: const [
                  Tab(icon: Icon(Icons.draw_outlined, size: 18), text: 'Evoluções'),
                  Tab(icon: Icon(Icons.assignment_turned_in_outlined, size: 18), text: 'Planos de Tratamento'),
                ],
              ),
        ),
        body: asyncData.when(
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (err, _) => ClinicalSheetErrorView(
            error: err,
            onRetry: () => ref.invalidate(pendingApprovalsProvider),
          ),
          data: (data) {
            final clinicOptions = <String>{
              'Todas',
              ...data.evolutions.map((e) => e.clinicName).where((c) => c.trim().isNotEmpty),
            }.toList();
            final effectiveClinic = clinicOptions.contains(_selectedClinic)
                ? _selectedClinic
                : 'Todas';

            final filteredEvos = data.evolutions.where((e) {
              if (effectiveClinic != 'Todas' && e.clinicName != effectiveClinic) return false;
              return _matchesQuery('${e.patientName} ${e.studentName} ${e.clinicName} ${e.description}');
            }).toList();

            final patientIdsInSelectedClinic = effectiveClinic == 'Todas'
                ? const <String>{}
                : data.evolutions
                    .where((e) => e.clinicName == effectiveClinic)
                    .map((e) => e.patientId)
                    .toSet();

            final filteredPlans = data.plans.where((p) {
              if (effectiveClinic != 'Todas') {
                final matchesClinic = patientIdsInSelectedClinic.contains(p.patientId) ||
                    p.description.toLowerCase().contains(effectiveClinic.toLowerCase());
                if (!matchesClinic) return false;
              }
              return _matchesQuery(
                '${p.patientName} ${p.createdByName} ${p.description} ${p.procedureSummaries.join(" ")}',
              );
            }).toList();

            return Column(
              children: [
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: cs.surface,
                    border: Border(bottom: BorderSide(color: cs.outlineVariant)),
                  ),
                  child: Row(
                    children: [
                      Expanded(
                        flex: 2,
                        child: TextField(
                          decoration: const InputDecoration(
                            hintText: 'Filtrar por paciente, aluno ou procedimento...',
                            prefixIcon: Icon(Icons.search),
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          onChanged: (v) => setState(() => _search = v),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        flex: 1,
                        child: DropdownButtonFormField<String>(
                          key: ValueKey('pending_clinic_$effectiveClinic'),
                          initialValue: effectiveClinic,
                          isExpanded: true,
                          decoration: const InputDecoration(
                            labelText: 'Clínica',
                            border: OutlineInputBorder(),
                            isDense: true,
                          ),
                          items: clinicOptions
                              .map((c) => DropdownMenuItem(value: c, child: Text(c, overflow: TextOverflow.ellipsis)))
                              .toList(),
                          onChanged: (v) => setState(() => _selectedClinic = v ?? 'Todas'),
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: TabBarView(
                    children: [
                      _buildEvolutionsList(context, filteredEvos),
                      _buildPlansList(context, filteredPlans),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildEvolutionsList(BuildContext context, List<PendingEvolutionItem> items) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);
    final currentUser = ref.watch(authViewModelProvider).user;

    if (items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.verified_outlined, size: 52, color: successColor),
            const SizedBox(height: 12),
            Text(
              'Nenhuma evolução pendente de assinatura!',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: cs.onSurface),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        final isBusy = _busyIds.contains(item.id);
        final canSign = _canSignEvolution(currentUser, item);
        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: cs.outlineVariant),
          ),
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
                          item.patientName,
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: cs.onSurface),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '${item.clinicName} • Aluno: ${item.studentName} • Prof: ${item.professorName} • ${DateFormat('dd/MM/yyyy HH:mm').format(item.createdAt)}',
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: warningColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'AGUARDANDO ASSINATURA',
                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: warningColor),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Text(
                  item.displayDescription,
                  style: TextStyle(fontSize: 13, color: cs.onSurface),
                ),
              ),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _openProntuario(item.patientId, item.patientName),
                      icon: const Icon(Icons.folder_shared_outlined, size: 17),
                      label: const Text('Prontuário'),
                    ),
                    if (canSign)
                      FilledButton.icon(
                        onPressed: isBusy ? null : () => _signEvolution(item),
                        icon: isBusy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.draw, size: 17),
                        label: const Text('Assinar Evolução'),
                      )
                    else
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.lock_outline, size: 15, color: cs.onSurfaceVariant),
                            const SizedBox(width: 6),
                            Flexible(
                              child: Text(
                                'Vinculada a ${item.professorName}',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant, fontWeight: FontWeight.w600),
                              ),
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildPlansList(BuildContext context, List<PendingTreatmentPlanItem> items) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);
    final currentUser = ref.watch(authViewModelProvider).user;
    final canApprovePlan = currentUser != null &&
        (currentUser.role == UserRole.admin ||
            currentUser.role == UserRole.coordenador ||
            currentUser.role == UserRole.professor);

    if (items.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.assignment_turned_in_outlined, size: 52, color: successColor),
            const SizedBox(height: 12),
            Text(
              'Nenhum plano de tratamento aguardando aprovação!',
              style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: cs.onSurface),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(16),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final item = items[index];
        final isBusy = _busyIds.contains(item.id);
        return Container(
          margin: const EdgeInsets.only(bottom: 12),
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: cs.surface,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: cs.outlineVariant),
          ),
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
                          item.patientName,
                          style: TextStyle(fontWeight: FontWeight.bold, fontSize: 15, color: cs.onSurface),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          'Criado por: ${item.createdByName} • ${item.itemsCount} procedimento(s) • ${DateFormat('dd/MM/yyyy').format(item.createdAt)}',
                          style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: warningColor.withValues(alpha: 0.14),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      'RASCUNHO',
                      style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: warningColor),
                    ),
                  ),
                ],
              ),
              if (item.procedureSummaries.isNotEmpty) ...[
                const SizedBox(height: 10),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: item.procedureSummaries
                      .map(
                        (s) => Chip(
                          label: Text(s, style: const TextStyle(fontSize: 11.5)),
                          visualDensity: VisualDensity.compact,
                        ),
                      )
                      .toList(),
                ),
              ],
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: Wrap(
                  alignment: WrapAlignment.end,
                  spacing: 10,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => _openProntuario(item.patientId, item.patientName),
                      icon: const Icon(Icons.folder_shared_outlined, size: 17),
                      label: const Text('Prontuário'),
                    ),
                    if (canApprovePlan)
                      FilledButton.icon(
                        onPressed: isBusy ? null : () => _approvePlan(item),
                        icon: isBusy
                            ? const SizedBox(
                                width: 16,
                                height: 16,
                                child: CircularProgressIndicator(strokeWidth: 2),
                              )
                            : const Icon(Icons.check_circle_outline, size: 17),
                        label: const Text('Aprovar Plano'),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
