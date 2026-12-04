import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/core/widgets/sync_now_button.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';

class PatientListScreen extends ConsumerStatefulWidget {
  const PatientListScreen({super.key});

  @override
  ConsumerState<PatientListScreen> createState() => _PatientListScreenState();
}

class _PatientListScreenState extends ConsumerState<PatientListScreen> {
  static const int _pageSize = 25;
  int _visibleCount = _pageSize;
  Timer? _searchDebounce;

  @override
  void dispose() {
    _searchDebounce?.cancel();
    super.dispose();
  }

  void _onSearchChanged(String val) {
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

    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        title: const Text('Gestão de Pacientes'),
        actions: [
          const SyncNowButton(compact: true),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Recarregar lista local',
            onPressed: () {
              setState(() => _visibleCount = _pageSize);
              ref.read(patientViewModelProvider.notifier).refresh();
              ref.invalidate(allAppointmentsProvider);
            },
          ),
        ],
      ),
      body: Column(
        children: [
          _buildSummaryBar(state),
          _buildSearchBar(),
          Expanded(
            child: state.patients.when(
              data: (patients) {
                if (patients.isEmpty) return _buildEmptyState(context, ref);
                final showingCount = patients.length < _visibleCount ? patients.length : _visibleCount;
                final hasMore = patients.length > showingCount;

                return ListView.builder(
                  itemCount: showingCount + (hasMore ? 1 : 0),
                  padding: const EdgeInsets.all(16),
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
                    final history = (state.allHistory.value ?? [])
                        .where((a) => a.patientId == patient.id)
                        .toList();

                    final past = history
                        .where((a) => a.startTime.isBefore(DateTime.now()))
                        .toList()
                      ..sort((a, b) => b.startTime.compareTo(a.startTime));
                    final lastApp = past.isNotEmpty ? past.first : null;

                    final future = history
                        .where(
                          (a) =>
                              a.startTime.isAfter(DateTime.now()) &&
                              a.status != AppointmentStatus.cancelled &&
                              a.status != AppointmentStatus.noShow &&
                              a.status != AppointmentStatus.missed,
                        )
                        .toList()
                      ..sort((a, b) => a.startTime.compareTo(b.startTime));
                    final nextApp = future.isNotEmpty ? future.first : null;

                    return _buildDetailedPatientCard(
                      context,
                      ref,
                      patient,
                      lastApp,
                      nextApp,
                      history.length,
                    );
                  },
                );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Center(child: Text('Erro: $err')),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        backgroundColor: const Color(0xFF006494),
        onPressed: () => context.push('/dashboard/patients/add'),
        label: const Text(
          'ADMITIR PACIENTE',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
        ),
        icon: const Icon(Icons.add, color: Colors.white),
      ),
    );
  }

  Widget _buildSummaryBar(PatientListState state) {
    final count = state.patients.value?.length ?? 0;
    final now = DateTime.now();
    final todayCount = (state.allHistory.value ?? []).where((a) {
      return a.startTime.year == now.year &&
          a.startTime.month == now.month &&
          a.startTime.day == now.day &&
          a.status != AppointmentStatus.cancelled &&
          a.status != AppointmentStatus.noShow &&
          a.status != AppointmentStatus.missed;
    }).length;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      color: Colors.white,
      child: Row(
        children: [
          _StatChip(label: 'Total', value: '$count', color: Colors.blueGrey),
          const SizedBox(width: 8),
          _StatChip(
            label: 'Atendimentos Hoje',
            value: '$todayCount',
            color: Colors.green,
          ),
        ],
      ),
    );
  }

  Widget _buildSearchBar() {
    return Padding(
      padding: const EdgeInsets.all(16.0),
      child: SearchBar(
        elevation: WidgetStateProperty.all(0),
        backgroundColor: WidgetStateProperty.all(Colors.white),
        hintText: 'Pesquisar por nome ou CPF...',
        leading: const Icon(Icons.search, color: Color(0xFF006494)),
        onChanged: _onSearchChanged,
      ),
    );
  }

  Widget _buildDetailedPatientCard(
    BuildContext context,
    WidgetRef ref,
    Patient patient,
    Appointment? last,
    Appointment? next,
    int total,
  ) {
    final age = SafeDateParser.calculateAge(patient.birthDate);
    final initial = patient.fullName.trim().isNotEmpty
        ? patient.fullName.trim().substring(0, 1).toUpperCase()
        : '?';

    String getClinic(Appointment app) {
      final clinics = ref.read(clinicsViewModelProvider).value ?? [];
      return Clinic.resolveDisplayName(
        clinicId: app.clinicId,
        clinicName: app.clinicName,
        clinics: clinics,
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.grey.shade300),
      ),
      child: InkWell(
        onTap: () =>
            context.push('/dashboard/patients/prontuario', extra: patient),
        borderRadius: BorderRadius.circular(16),
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  CircleAvatar(
                    backgroundColor: const Color(0xFF006494).withValues(alpha: 0.1),
                    child: Text(
                      initial,
                      style: const TextStyle(
                        color: Color(0xFF006494),
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          patient.fullName,
                          style: const TextStyle(
                            fontWeight: FontWeight.bold,
                            fontSize: 16,
                          ),
                        ),
                        Text(
                          'CPF: ${patient.cpf} • $age anos • ${patient.gender ?? "N/I"}',
                          style: const TextStyle(
                            fontSize: 12,
                            color: Colors.grey,
                          ),
                        ),
                      ],
                    ),
                  ),
                  if (ref.watch(authViewModelProvider).user?.role == UserRole.admin ||
                      ref.watch(authViewModelProvider).user?.role == UserRole.coordenador)
                    IconButton(
                      icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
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
                  const Icon(Icons.chevron_right, color: Colors.grey),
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
                    'ÚLTIMO ATENDIMENTO',
                    last,
                    Colors.blueGrey,
                    getClinic,
                  ),
                  const SizedBox(height: 16),
                  _buildAppointmentBlock(
                    'PRÓXIMO AGENDAMENTO',
                    next,
                    Colors.green.shade700,
                    getClinic,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildAppointmentBlock(
    String label,
    Appointment? app,
    Color themeColor,
    String Function(Appointment) getClinic,
  ) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(width: 4, height: 14, color: themeColor),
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
        if (app != null)
          Row(
            children: [
              _infoItem(
                Icons.calendar_today,
                DateFormat('dd/MM/yyyy').format(app.startTime),
                themeColor,
              ),
              _infoItem(
                Icons.access_time,
                DateFormat('HH:mm').format(app.startTime),
                themeColor,
              ),
              _infoItem(
                Icons.local_hospital,
                getClinic(app),
                themeColor,
              ),
              _infoItem(
                Icons.medical_services,
                app.procedureName ?? 'Geral',
                themeColor,
              ),
            ],
          )
        else
          const Padding(
            padding: EdgeInsets.only(left: 12),
            child: Text(
              'Nenhum registro encontrado',
              style: TextStyle(
                fontSize: 12,
                color: Colors.grey,
                fontStyle: FontStyle.italic,
              ),
            ),
          ),
      ],
    );
  }

  Widget _infoItem(IconData icon, String value, Color color) {
    return Expanded(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 14, color: color.withValues(alpha: 0.7)),
          const SizedBox(height: 2),
          Text(
            value,
            style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState(BuildContext context, WidgetRef ref) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.person_search, size: 64, color: Colors.grey.shade300),
          const SizedBox(height: 16),
          const Text(
            'Pesquise por um paciente ou cadastre um novo.',
            style: TextStyle(color: Colors.grey),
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
        color: color.withValues(alpha: 0.1),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Row(
        children: [
          Text(
            '$label: ',
            style: TextStyle(
              fontSize: 11,
              color: color,
              fontWeight: FontWeight.w500,
            ),
          ),
          Text(
            value,
            style: TextStyle(
              fontSize: 11,
              color: color,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }
}
