import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/services/agenda_helpers.dart';
import 'package:promt/features/agenda/domain/services/registration_order_helper.dart';
import 'package:promt/features/agenda/presentation/widgets/absence_badge.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/core/widgets/sync_now_button.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

class PatientListScreen extends ConsumerStatefulWidget {
  const PatientListScreen({super.key});

  @override
  ConsumerState<PatientListScreen> createState() => _PatientListScreenState();
}

class _PatientListScreenState extends ConsumerState<PatientListScreen> {
  static const int _pageSize = 25;
  int _visibleCount = _pageSize;
  Timer? _searchDebounce;
  final TextEditingController _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    final activeQuery = ref.read(patientViewModelProvider.notifier).activeQuery;
    if (activeQuery.isNotEmpty) {
      _searchController.text = activeQuery;
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String val) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 350), () {
      if (!mounted) return;
      setState(() => _visibleCount = _pageSize);
      ref.read(patientViewModelProvider.notifier).searchPatients(val);
    });
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(patientListWithHistoryProvider);
    final clinics = ref.watch(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[];
    final authUser = ref.watch(authViewModelProvider).user;
    final canManagePatients = authUser?.role.canManagePatients ?? false;
    final canDeletePatients =
        authUser?.role == UserRole.admin || authUser?.role == UserRole.coordenador;
    final absenceMap = ref.watch(patientAbsenceMapProvider);
    final cs = Theme.of(context).colorScheme;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Gestão de Pacientes'),
        actions: [
          const SyncNowButton(compact: true),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Recarregar lista local',
            onPressed: () {
              _searchDebounce?.cancel();
              _searchController.clear();
              setState(() => _visibleCount = _pageSize);
              ref.read(patientViewModelProvider.notifier).refresh();
              ref.invalidate(allAppointmentsProvider);
            },
          ),
        ],
      ),
      body: Column(
        children: [
          _buildSummaryBar(context, state),
          _buildSearchBar(context),
          Expanded(
            child: state.patients.when(
              data: (patients) {
                if (patients.isEmpty) {
                  return _buildEmptyState(context, canManagePatients);
                }
                final fullOrderMap =
                    ref.read(patientViewModelProvider.notifier).fullRegistrationOrderMap;
                final fallbackOrderMap = computePatientRegistrationOrderMap(patients);
                final registrationOrderMap = <String, int>{
                  ...fallbackOrderMap,
                  ...fullOrderMap,
                };
                final showingCount = patients.length < _visibleCount ? patients.length : _visibleCount;
                final hasMore = patients.length > showingCount;
                final now = DateTime.now();

                return ListView.builder(
                  itemCount: showingCount + (hasMore ? 1 : 0),
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 88),
                  itemBuilder: (context, index) {
                    if (index == showingCount) {
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        child: Center(
                          child: OutlinedButton.icon(
                            onPressed: () => setState(() => _visibleCount += _pageSize),
                            icon: const Icon(Icons.expand_more),
                            label: Text('Carregar mais (${patients.length - showingCount} restante(s))'),
                          ),
                        ),
                      );
                    }
                    final patient = patients[index];
                    final history = (state.allHistory.valueOrNull ?? [])
                        .where((a) => a.patientId == patient.id)
                        .toList();

                    final past = history
                        .where(
                          (a) =>
                              a.startTime.toLocal().isBefore(now) &&
                              a.status != AppointmentStatus.cancelled &&
                              a.status != AppointmentStatus.noShow &&
                              a.status != AppointmentStatus.missed,
                        )
                        .toList()
                      ..sort((a, b) => b.startTime.toLocal().compareTo(a.startTime.toLocal()));
                    final lastApp = past.isNotEmpty ? past.first : null;

                    final future = history
                        .where(
                          (a) =>
                              a.startTime.toLocal().isAfter(now) &&
                              a.status != AppointmentStatus.cancelled &&
                              a.status != AppointmentStatus.noShow &&
                              a.status != AppointmentStatus.missed,
                        )
                        .toList()
                      ..sort((a, b) => a.startTime.toLocal().compareTo(b.startTime.toLocal()));
                    final nextApp = future.isNotEmpty ? future.first : null;

                    return _buildDetailedPatientCard(
                      context,
                      ref,
                      patient,
                      lastApp,
                      nextApp,
                      history.length,
                      clinics: clinics,
                      canDelete: canDeletePatients,
                      absence: absenceMap[patient.id],
                      registrationOrder:
                          patient.registrationOrder ?? registrationOrderMap[patient.id],
                    );
                  },
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => ClinicalSheetErrorView(
                error: err,
                onRetry: () {
                  final q = _searchController.text.trim();
                  if (q.isEmpty) {
                    ref.read(patientViewModelProvider.notifier).refresh();
                  } else {
                    ref.read(patientViewModelProvider.notifier).searchPatients(q);
                  }
                },
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: canManagePatients
          ? FloatingActionButton.extended(
              backgroundColor: cs.primary,
              foregroundColor: cs.onPrimary,
              onPressed: () => context.push('/dashboard/patients/add'),
              label: const Text(
                'ADMITIR PACIENTE',
                style: TextStyle(fontWeight: FontWeight.bold),
              ),
              icon: const Icon(Icons.add),
            )
          : null,
    );
  }

  Widget _buildSummaryBar(BuildContext context, PatientListState state) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final count = state.patients.valueOrNull?.length ?? 0;
    final now = DateTime.now();
    final todayCount = (state.allHistory.valueOrNull ?? []).where((a) {
      final localStart = a.startTime.toLocal();
      return localStart.year == now.year &&
          localStart.month == now.month &&
          localStart.day == now.day &&
          a.status != AppointmentStatus.cancelled &&
          a.status != AppointmentStatus.noShow &&
          a.status != AppointmentStatus.missed;
    }).length;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(bottom: BorderSide(color: cs.outlineVariant)),
      ),
      child: Row(
        children: [
          _StatChip(label: 'Total', value: '$count', color: cs.primary),
          const SizedBox(width: 8),
          _StatChip(
            label: 'Atendimentos Hoje',
            value: '$todayCount',
            color: successColor,
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: SearchBar(
        controller: _searchController,
        elevation: WidgetStateProperty.all(0),
        backgroundColor: WidgetStateProperty.all(cs.surface),
        side: WidgetStateProperty.all(BorderSide(color: cs.outlineVariant)),
        shape: WidgetStateProperty.all(
          RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        ),
        hintText: 'Pesquisar por nome, CPF ou código do prontuário...',
        hintStyle: WidgetStateProperty.all(TextStyle(color: cs.onSurfaceVariant)),
        leading: Icon(Icons.search, color: cs.primary),
        trailing: [
          if (_searchController.text.isNotEmpty)
            IconButton(
              icon: const Icon(Icons.close, size: 18),
              tooltip: 'Limpar busca',
              onPressed: () {
                _searchDebounce?.cancel();
                _searchController.clear();
                setState(() => _visibleCount = _pageSize);
                ref.read(patientViewModelProvider.notifier).refresh();
              },
            ),
        ],
        onChanged: (val) {
          setState(() {});
          _onSearchChanged(val);
        },
      ),
    );
  }

  Widget _buildDetailedPatientCard(
    BuildContext context,
    WidgetRef ref,
    Patient patient,
    Appointment? last,
    Appointment? next,
    int total, {
    required List<Clinic> clinics,
    required bool canDelete,
    PatientAbsenceSummary? absence,
    int? registrationOrder,
  }) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final age = SafeDateParser.calculateAge(patient.birthDate);
    final initial = patient.fullName.trim().isNotEmpty
        ? patient.fullName.trim().substring(0, 1).toUpperCase()
        : '?';

    String getClinic(Appointment app) {
      return Clinic.resolveDisplayName(
        clinicId: app.clinicId,
        clinicName: app.clinicName,
        clinics: clinics,
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(16),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () =>
              context.push('/dashboard/patients/prontuario', extra: patient),
          child: Column(
            children: [
              Padding(
                padding: const EdgeInsets.all(16),
                child: Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: cs.primary.withValues(alpha: 0.15),
                      child: Text(
                        initial,
                        style: TextStyle(
                          color: cs.primary,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Wrap(
                            spacing: 8,
                            runSpacing: 4,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                patient.fullName,
                                style: TextStyle(
                                  fontWeight: FontWeight.w700,
                                  fontSize: 15.5,
                                  color: cs.onSurface,
                                ),
                              ),
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                decoration: BoxDecoration(
                                  color: cs.primary.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(6),
                                  border: Border.all(color: cs.primary.withValues(alpha: 0.3)),
                                ),
                                child: Text(
                                  patient.displayProntuarioCode,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w800,
                                    fontFamily: 'monospace',
                                    color: cs.primary,
                                  ),
                                ),
                              ),
                              if (registrationOrder != null && registrationOrder > 0)
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                                  decoration: BoxDecoration(
                                    color: cs.surfaceContainerHighest,
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    'Cadastro #$registrationOrder',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.w700,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              if (absence != null && absence.hasAbsences)
                                AbsenceBadge(summary: absence),
                            ],
                          ),
                          const SizedBox(height: 2),
                          if (patient.isPiiRedacted)
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.lock_outline,
                                  size: 13,
                                  color: cs.onSurfaceVariant,
                                ),
                                const SizedBox(width: 4),
                                Flexible(
                                  child: Text(
                                    'Dados pessoais protegidos (sem vínculo clínico)',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontStyle: FontStyle.italic,
                                      color: cs.onSurfaceVariant,
                                    ),
                                  ),
                                ),
                              ],
                            )
                          else
                            Text(
                              'CPF: ${patient.cpf} • $age anos • ${patient.gender ?? "N/I"}',
                              style: TextStyle(
                                fontSize: 12,
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                        ],
                      ),
                    ),
                    if (canDelete)
                      IconButton(
                        icon: Icon(Icons.delete_outline, color: cs.error),
                        tooltip: 'Excluir paciente',
                        onPressed: () async {
                          final confirmed = await showDialog<bool>(
                            context: context,
                            builder: (dialogContext) => AlertDialog(
                              title: const Text('Excluir paciente'),
                              content: Text(
                                'Deseja realmente apagar "${patient.fullName}" e seus agendamentos vinculados?',
                              ),
                              actions: [
                                TextButton(
                                  onPressed: () => Navigator.pop(dialogContext, false),
                                  child: const Text('Cancelar'),
                                ),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                    backgroundColor: Colors.red.shade700,
                                    foregroundColor: Colors.white,
                                  ),
                                  onPressed: () => Navigator.pop(dialogContext, true),
                                  child: const Text('Excluir'),
                                ),
                              ],
                            ),
                          );
                          if (confirmed == true) {
                            try {
                              await ref
                                  .read(patientViewModelProvider.notifier)
                                  .deletePatient(patient.id);
                              if (context.mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Paciente "${patient.fullName}" excluído.'),
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                              }
                            } catch (e) {
                              if (context.mounted) {
                                final msg = e.toString().replaceFirst('Exception: ', '');
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Erro ao excluir paciente: $msg'),
                                    backgroundColor: Colors.red.shade700,
                                    behavior: SnackBarBehavior.floating,
                                  ),
                                );
                              }
                            }
                          }
                        },
                      ),
                    Icon(Icons.chevron_right, color: cs.onSurfaceVariant),
                  ],
                ),
              ),
              const Divider(height: 1),

              // GRID DE INFORMAÇÕES DETALHADAS (Solicitado)
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    _buildAppointmentBlock(
                      context,
                      'ÚLTIMO ATENDIMENTO',
                      last,
                      cs.onSurfaceVariant,
                      getClinic,
                    ),
                    const SizedBox(height: 16),
                    _buildAppointmentBlock(
                      context,
                      'PRÓXIMO AGENDAMENTO',
                      next,
                      successColor,
                      getClinic,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildAppointmentBlock(
    BuildContext context,
    String label,
    Appointment? app,
    Color themeColor,
    String Function(Appointment) getClinic,
  ) {
    final cs = Theme.of(context).colorScheme;
    final localStart = app?.startTime.toLocal();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 4,
              height: 14,
              decoration: BoxDecoration(
                color: themeColor,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 8),
            Text(
              label,
              style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.bold,
                color: themeColor,
                letterSpacing: 1,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        if (app != null && localStart != null)
          Row(
            children: [
              _infoItem(
                context,
                Icons.calendar_today,
                DateFormat('dd/MM/yyyy').format(localStart),
                themeColor,
              ),
              _infoItem(
                context,
                Icons.access_time,
                DateFormat('HH:mm').format(localStart),
                themeColor,
              ),
              _infoItem(
                context,
                Icons.local_hospital,
                getClinic(app),
                themeColor,
              ),
              _infoItem(
                context,
                Icons.medical_services,
                app.procedureName ?? 'Geral',
                themeColor,
              ),
            ],
          )
        else
          Padding(
            padding: const EdgeInsets.only(left: 12),
            child: Text(
              'Nenhum registro encontrado',
              style: TextStyle(
                fontSize: 12,
                color: cs.onSurfaceVariant,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
      ],
    );
  }

  Widget _infoItem(BuildContext context, IconData icon, String value, Color color) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 14, color: color.withValues(alpha: 0.8)),
          const SizedBox(height: 2),
          Text(
            value,
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w600,
              color: cs.onSurface,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, bool canManagePatients) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.person_search, size: 64, color: cs.outlineVariant),
          const SizedBox(height: 16),
          Text(
            canManagePatients
                ? 'Pesquise por um paciente ou cadastre um novo.'
                : 'Nenhum paciente encontrado. Selecione um paciente para abrir o prontuário.',
            style: TextStyle(color: cs.onSurfaceVariant),
          ),
        ],
      ),
    );
  }
}

class _StatChip extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  const _StatChip({
    required this.label,
    required this.value,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withValues(alpha: 0.25)),
      ),
      child: Row(
        children: [
          Text(
            '$label: ',
            style: TextStyle(
              fontSize: 11.5,
              color: color,
              fontWeight: FontWeight.w500,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 11.5,
              color: color,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
