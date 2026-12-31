import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/services/agenda_helpers.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/agenda/presentation/viewmodels/wait_list_viewmodel.dart';
import 'package:promt/features/agenda/presentation/widgets/appointment_student_dialogs.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

/// Encontra o agendamento mais relevante de um paciente da lista de espera.
/// Prioriza agendamentos ativos (não terminais) na mesma clínica da fila,
/// seguidos de agendamentos ativos em outras clínicas e, por fim, o mais recente.
Appointment? findBestAppointmentForWaitListEntry(
  WaitListEntry entry,
  Iterable<Appointment> appointments,
  List<Clinic> clinics, {
  DateTime? now,
}) {
  final patientAppts = appointments.where((a) => a.patientId == entry.patientId).toList();
  if (patientAppts.isEmpty) return null;

  final clinicIds = <String>{entry.clinicId};
  for (final c in clinics) {
    final detId = Clinic.deterministicId(c.name);
    if (c.id == entry.clinicId || detId == entry.clinicId) {
      clinicIds.add(c.id);
      clinicIds.add(detId);
    }
  }

  final refNow = now ?? DateTime.now();
  final startOfToday = DateTime(refNow.year, refNow.month, refNow.day);

  bool isTerminal(AppointmentStatus s) =>
      s == AppointmentStatus.completed ||
      s == AppointmentStatus.cancelled ||
      s == AppointmentStatus.noShow ||
      s == AppointmentStatus.missed;

  int statusRank(AppointmentStatus s) => switch (s) {
        AppointmentStatus.inProgress => 0,
        AppointmentStatus.arrived => 1,
        AppointmentStatus.confirmed => 2,
        AppointmentStatus.scheduled => 3,
        _ => 4,
      };

  int bucket(Appointment a) {
    final sameClinic = clinicIds.contains(a.clinicId);
    final terminal = isTerminal(a.status);
    if (!terminal && sameClinic) return 0;
    if (!terminal) return 1;
    if (sameClinic) return 2;
    return 3;
  }

  patientAppts.sort((a, b) {
    final bCmp = bucket(a).compareTo(bucket(b));
    if (bCmp != 0) return bCmp;

    final aTerminal = isTerminal(a.status);
    if (!aTerminal) {
      final sCmp = statusRank(a.status).compareTo(statusRank(b.status));
      if (sCmp != 0) return sCmp;

      final aStart = a.startTime.toLocal();
      final bStart = b.startTime.toLocal();
      final aUpcoming = !aStart.isBefore(startOfToday);
      final bUpcoming = !bStart.isBefore(startOfToday);
      if (aUpcoming != bUpcoming) return aUpcoming ? -1 : 1;
      if (aUpcoming) {
        return aStart.compareTo(bStart);
      }
      return bStart.compareTo(aStart);
    }

    return b.startTime.compareTo(a.startTime);
  });

  return patientAppts.first;
}

/// Abre o diálogo de inclusão de paciente na Lista de Espera.
/// Quando [initialClinicId] for nulo ou vazio, permite escolher a clínica ativa no formulário.
/// Quando [initialPatientId] for informado, pré-seleciona o paciente automaticamente.
Future<void> showAddWaitListEntryDialog(
  BuildContext context,
  WidgetRef ref, {
  String? initialClinicId,
  String? initialPatientId,
  String? initialPatientName,
  String? initialObservation,
  String providerClinicScope = '',
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showDialog<void>(
    context: context,
    builder: (_) => _AddWaitListDialog(
      initialClinicId: initialClinicId?.trim().isNotEmpty == true ? initialClinicId!.trim() : null,
      initialPatientId: initialPatientId?.trim().isNotEmpty == true ? initialPatientId!.trim() : null,
      initialPatientName: initialPatientName?.trim().isNotEmpty == true ? initialPatientName!.trim() : null,
      initialObservation: initialObservation?.trim().isNotEmpty == true ? initialObservation!.trim() : null,
      providerClinicScope: providerClinicScope.trim(),
      messenger: messenger,
    ),
  );
}

class WaitListScreen extends ConsumerStatefulWidget {
  final String clinicId;
  final String clinicName;

  const WaitListScreen({
    super.key,
    required this.clinicId,
    required this.clinicName,
  });

  @override
  ConsumerState<WaitListScreen> createState() => _WaitListScreenState();
}

class _WaitListScreenState extends ConsumerState<WaitListScreen> {
  Timer? _waitClockTimer;

  @override
  void initState() {
    super.initState();
    _waitClockTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _waitClockTimer?.cancel();
    super.dispose();
  }

  Future<void> _openPatientProntuarioById(String patientId, {Patient? cachedPatient}) async {
    Patient? patient = cachedPatient;
    if (patient == null) {
      final patients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
      patient = patients.where((p) => p.id == patientId).firstOrNull;
    }
    if (patient == null) {
      try {
        patient = await ref.read(patientRepositoryProvider).getPatientById(patientId);
      } catch (_) {}
    }
    if (!mounted) return;
    if (patient == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Não foi possível carregar os dados cadastrais completos do paciente.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    context.push('/dashboard/patients/prontuario', extra: patient);
  }

  Future<void> _runAction(
    BuildContext sheetCtx,
    Future<void> Function() action,
    String successMsg,
  ) async {
    Navigator.pop(sheetCtx);
    try {
      await action();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(successMsg), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _openAppointmentForEntry(WaitListEntry entry, String providerClinicScope) async {
    final clinics = ref.read(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[];
    final apptState = ref.read(appointmentViewModelProvider);
    final byId = <String, Appointment>{};
    for (final a in apptState.appointments.valueOrNull ?? const <Appointment>[]) {
      byId[a.id] = a;
    }
    for (final a in apptState.institutionalAppointments.valueOrNull ?? const <Appointment>[]) {
      byId[a.id] = a;
    }
    final List<Appointment> allAppts;
    final cachedAll = ref.read(allAppointmentsProvider).valueOrNull;
    if (cachedAll != null) {
      allAppts = cachedAll;
    } else {
      List<Appointment> loaded;
      try {
        loaded = await ref.read(allAppointmentsProvider.future);
      } catch (_) {
        loaded = const <Appointment>[];
      }
      allAppts = loaded;
    }
    if (!mounted) return;
    for (final a in allAppts) {
      byId.putIfAbsent(a.id, () => a);
    }

    final matched = findBestAppointmentForWaitListEntry(entry, byId.values, clinics);
    if (matched != null) {
      _showAppointmentModal(matched, clinics);
      return;
    }
    _showFallbackModal(entry, clinics, providerClinicScope);
  }

  Widget _infoRow(IconData icon, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 18, color: cs.onSurfaceVariant),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant)),
                Text(value, style: const TextStyle(fontSize: 13.5, fontWeight: FontWeight.w600)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  void _showAppointmentModal(Appointment appt, List<Clinic> clinics) {
    final cs = Theme.of(context).colorScheme;
    final notifier = ref.read(appointmentViewModelProvider.notifier);
    final currentUser = ref.read(authViewModelProvider).user;
    final role = currentUser?.role;
    final canManageAgenda = role?.canManageAgenda ?? false;
    final canStartFinish = role?.canStartFinishAppointment ?? false;
    final isStudent = role == UserRole.aluno;
    final isUnassigned = appt.studentId == null || appt.studentId!.isEmpty;
    final isAssignedToMe = !isUnassigned && currentUser != null && appt.studentId == currentUser.id;
    final isTerminal = appt.status == AppointmentStatus.completed ||
        appt.status == AppointmentStatus.cancelled ||
        appt.status == AppointmentStatus.noShow ||
        appt.status == AppointmentStatus.missed;
    final canStudentClaim = isStudent && isUnassigned && appt.status == AppointmentStatus.arrived;
    final canActOnStartFinish = canManageAgenda || (canStartFinish && isAssignedToMe);
    final clinicLabel = Clinic.resolveDisplayName(
      clinicId: appt.clinicId,
      clinicName: appt.clinicName,
      clinics: clinics,
    );
    final timing = computePatientTimingMetrics(appt);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    appt.patientName.trim().isNotEmpty
                        ? appt.patientName.toUpperCase()
                        : 'PACIENTE NÃO INFORMADO',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: cs.primary),
                  ),
                ),
                Chip(
                  label: Text(
                    appt.status.displayName,
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            if (timing.isWaiting || timing.isPatientLate) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (timing.isWaiting)
                    Chip(
                      avatar: const Icon(Icons.hourglass_top_rounded, size: 14, color: Color(0xFF4F46E5)),
                      label: Text(
                        timing.waitingLabel!,
                        style: const TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Color(0xFF4F46E5)),
                      ),
                    ),
                  if (timing.isPatientLate)
                    Chip(
                      avatar: Icon(Icons.schedule_outlined, size: 14, color: Colors.red.shade700),
                      label: Text(
                        timing.delayLabel!,
                        style: TextStyle(fontSize: 11.5, fontWeight: FontWeight.w700, color: Colors.red.shade700),
                      ),
                    ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            if (appt.patientProntuarioCode != null && appt.patientProntuarioCode!.isNotEmpty)
              _infoRow(Icons.badge_outlined, 'Prontuário', appt.patientProntuarioCode!),
            _infoRow(Icons.local_hospital_outlined, 'Local (Clínica)', clinicLabel),
            _infoRow(
              Icons.access_time,
              'Horário',
              '${DateFormat('dd/MM/yyyy HH:mm').format(appt.startTime.toLocal())} às ${DateFormat('HH:mm').format(appt.endTime.toLocal())}',
            ),
            _infoRow(Icons.medical_services_outlined, 'Procedimento', appt.procedureName ?? 'Avaliação Geral'),
            _infoRow(Icons.school_outlined, 'Responsável (Dupla / Aluno)', appt.studentName ?? 'Aguardando aluno'),
            _infoRow(Icons.person_outline, 'Supervisor (Professor)', appt.professorName ?? 'Não atribuído'),
            if (appt.notes != null && appt.notes!.isNotEmpty) _infoRow(Icons.notes, 'Observações', appt.notes!),
            const SizedBox(height: 18),
            Text('Ações do Agendamento', style: TextStyle(fontWeight: FontWeight.bold, color: cs.onSurfaceVariant)),
            const SizedBox(height: 10),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(sheetCtx);
                    _openPatientProntuarioById(appt.patientId);
                  },
                  icon: const Icon(Icons.folder_shared_outlined, size: 18),
                  label: const Text('Abrir Prontuário'),
                ),
                if (canStudentClaim)
                  FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: Colors.teal.shade700),
                    onPressed: () async {
                      Navigator.pop(sheetCtx);
                      final claimed = await showClaimAppointmentDialog(
                        context: context,
                        ref: ref,
                        appointment: appt,
                      );
                      if (claimed && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Atendimento de ${appt.patientName} assumido! Prontuário liberado.'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.assignment_ind_outlined, size: 18),
                    label: const Text('Assumir Atendimento'),
                  ),
                if (canManageAgenda && !isTerminal)
                  OutlinedButton.icon(
                    onPressed: () async {
                      Navigator.pop(sheetCtx);
                      final assigned = await showAssignStudentDialog(
                        context: context,
                        ref: ref,
                        appointment: appt,
                      );
                      if (assigned && mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Aluno atribuído ao agendamento com sucesso.'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    },
                    icon: const Icon(Icons.school_outlined, size: 18),
                    label: Text(isUnassigned ? 'Atribuir Aluno' : 'Trocar Aluno'),
                  ),
                if (canManageAgenda && appt.arrivalTime == null && !isTerminal)
                  OutlinedButton.icon(
                    onPressed: () => _runAction(sheetCtx, () => notifier.registerArrival(appt.id), 'Chegada registrada com sucesso.'),
                    icon: const Icon(Icons.hail, size: 18),
                    label: const Text('Registrar Chegada'),
                  ),
                if (canActOnStartFinish &&
                    (appt.status == AppointmentStatus.scheduled ||
                        appt.status == AppointmentStatus.confirmed ||
                        appt.status == AppointmentStatus.arrived))
                  OutlinedButton.icon(
                    onPressed: () => _runAction(sheetCtx, () => notifier.registerStart(appt.id), 'Atendimento iniciado.'),
                    icon: const Icon(Icons.play_arrow, size: 18),
                    label: const Text('Iniciar Atendimento'),
                  ),
                if (canActOnStartFinish && appt.status == AppointmentStatus.inProgress)
                  OutlinedButton.icon(
                    onPressed: () => _runAction(sheetCtx, () => notifier.registerFinish(appt.id), 'Atendimento finalizado.'),
                    icon: const Icon(Icons.done_all, size: 18),
                    label: const Text('Finalizar Atendimento'),
                  ),
                if (canManageAgenda && appt.status == AppointmentStatus.scheduled)
                  OutlinedButton.icon(
                    onPressed: () => _runAction(sheetCtx, () => notifier.updateStatus(appt.id, AppointmentStatus.confirmed), 'Agendamento confirmado.'),
                    icon: const Icon(Icons.check_circle, size: 18),
                    label: const Text('Confirmar'),
                  ),
                if (canManageAgenda &&
                    appt.status != AppointmentStatus.noShow &&
                    appt.status != AppointmentStatus.missed &&
                    appt.status != AppointmentStatus.completed)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                    onPressed: () => _runAction(sheetCtx, () => notifier.updateStatus(appt.id, AppointmentStatus.noShow), 'Falta registrada com sucesso.'),
                    icon: const Icon(Icons.person_off, size: 18),
                    label: const Text('Falta'),
                  ),
                if (canManageAgenda &&
                    appt.status != AppointmentStatus.cancelled &&
                    appt.status != AppointmentStatus.completed)
                  OutlinedButton.icon(
                    onPressed: () => _runAction(sheetCtx, () => notifier.updateStatus(appt.id, AppointmentStatus.cancelled), 'Agendamento cancelado.'),
                    icon: const Icon(Icons.cancel, size: 18),
                    label: const Text('Cancelar'),
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  void _showFallbackModal(WaitListEntry entry, List<Clinic> clinics, String providerClinicScope) {
    final cs = Theme.of(context).colorScheme;
    final canManageAgenda = ref.read(authViewModelProvider).user?.role.canManageAgenda ?? false;
    final patients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    final matchedPatient = patients.where((p) => p.id == entry.patientId).firstOrNull;
    final clinicLabel = Clinic.resolveDisplayName(
      clinicId: entry.clinicId,
      clinicName: entry.clinicName,
      clinics: clinics,
    );

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    entry.patientName.trim().isNotEmpty
                        ? entry.patientName.toUpperCase()
                        : 'PACIENTE NÃO INFORMADO',
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: cs.primary),
                  ),
                ),
                Chip(
                  label: Text(
                    entry.formattedTicket ?? 'Lista de Espera',
                    style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (matchedPatient != null)
              _infoRow(Icons.badge_outlined, 'Prontuário', matchedPatient.displayProntuarioCode),
            _infoRow(Icons.local_hospital_outlined, 'Local (Clínica)', clinicLabel),
            _infoRow(Icons.medical_services_outlined, 'Especialidade', entry.displaySpecialty),
            _infoRow(Icons.flag_outlined, 'Prioridade', entry.priority),
            if (entry.observation != null && entry.observation!.trim().isNotEmpty)
              _infoRow(Icons.notes, 'Observações', entry.observation!.trim()),
            const SizedBox(height: 12),
            Text(
              'Este paciente ainda não possui agendamento vinculado na agenda.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                FilledButton.icon(
                  onPressed: () {
                    Navigator.pop(sheetCtx);
                    _openPatientProntuarioById(entry.patientId, cachedPatient: matchedPatient);
                  },
                  icon: const Icon(Icons.folder_shared_outlined, size: 18),
                  label: const Text('Abrir Prontuário'),
                ),
                if (canManageAgenda)
                  OutlinedButton.icon(
                    onPressed: () {
                      Navigator.pop(sheetCtx);
                      final matchedClinic = clinics.where((c) => c.id == entry.clinicId).firstOrNull;
                      context.push(
                        '/dashboard/agenda/add',
                        extra: {
                          if (matchedClinic != null) 'clinic': matchedClinic,
                          'patientId': entry.patientId,
                          'patientName': entry.patientName,
                        },
                      );
                    },
                    icon: const Icon(Icons.calendar_today_outlined, size: 18),
                    label: const Text('Agendar Agora'),
                  ),
                if (canManageAgenda)
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                    onPressed: () => _runAction(
                      sheetCtx,
                      () => ref
                          .read(waitListViewModelProvider(providerClinicScope).notifier)
                          .resolve(entry.id, entryClinicId: entry.clinicId),
                      'Paciente removido da fila de espera.',
                    ),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('Remover da Fila'),
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final normalizedClinicId = widget.clinicId.trim();
    final isAllClinics = normalizedClinicId.isEmpty;
    final waitListAsync = ref.watch(waitListViewModelProvider(normalizedClinicId));
    final canManageAgenda =
        ref.watch(authViewModelProvider).user?.role.canManageAgenda ?? false;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          isAllClinics ? 'Lista de Espera' : 'Lista de Espera: ${widget.clinicName}',
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Atualizar lista de espera',
            onPressed: () => ref.invalidate(waitListViewModelProvider(normalizedClinicId)),
          ),
        ],
      ),
      body: waitListAsync.when(
        data: (entries) => entries.isEmpty
            ? _buildEmptyState(isAllClinics: isAllClinics)
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final position = entry.queuePosition ?? (index + 1);
                  return WaitListEntryCard(
                    entry: entry,
                    position: position,
                    providerClinicScope: normalizedClinicId,
                    showClinicName: isAllClinics,
                    canManageAgenda: canManageAgenda,
                    onTap: () => _openAppointmentForEntry(entry, normalizedClinicId),
                  );
                },
              ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(
          error: err,
          onRetry: () => ref.invalidate(waitListViewModelProvider(normalizedClinicId)),
        ),
      ),
      floatingActionButton: canManageAgenda
          ? FloatingActionButton.extended(
              onPressed: () => showAddWaitListEntryDialog(
                context,
                ref,
                initialClinicId: isAllClinics ? null : normalizedClinicId,
                providerClinicScope: normalizedClinicId,
              ),
              label: const Text('Adicionar à Fila'),
              icon: const Icon(Icons.person_add_alt_1),
            )
          : null,
    );
  }

  Widget _buildEmptyState({required bool isAllClinics}) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.hourglass_empty, size: 64, color: Colors.grey),
          const SizedBox(height: 16),
          Text(
            isAllClinics
                ? 'Nenhum paciente aguardando na lista de espera.'
                : 'Nenhum paciente aguardando nesta clínica.',
            style: const TextStyle(color: Colors.grey),
          ),
        ],
      ),
    );
  }
}

class _AddWaitListDialog extends ConsumerStatefulWidget {
  final String? initialClinicId;
  final String? initialPatientId;
  final String? initialPatientName;
  final String? initialObservation;
  final String providerClinicScope;
  final ScaffoldMessengerState? messenger;

  const _AddWaitListDialog({
    required this.initialClinicId,
    this.initialPatientId,
    this.initialPatientName,
    this.initialObservation,
    required this.providerClinicScope,
    required this.messenger,
  });

  @override
  ConsumerState<_AddWaitListDialog> createState() => _AddWaitListDialogState();
}

class _AddWaitListDialogState extends ConsumerState<_AddWaitListDialog> {
  final _obsController = TextEditingController();
  final _patientSearchController = TextEditingController();
  Timer? _searchDebounce;
  String? _selectedClinicId;
  Patient? _selectedPatient;
  String? _fallbackPatientId;
  String? _fallbackPatientName;
  String _selectedPriority = 'Normal';
  String _specialty = 'Clínica Integrada';
  bool _isSubmitting = false;
  bool _isSearchingRemote = false;
  List<Patient> _remoteMatches = const [];

  @override
  void initState() {
    super.initState();
    _selectedClinicId = widget.initialClinicId;
    if (widget.initialObservation != null && widget.initialObservation!.isNotEmpty) {
      _obsController.text = widget.initialObservation!;
    }
    final prePatientId = widget.initialPatientId;
    if (prePatientId != null && prePatientId.isNotEmpty) {
      final cached = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
      final matched = cached.where((p) => p.id == prePatientId).firstOrNull;
      if (matched != null) {
        _selectedPatient = matched;
        _patientSearchController.text = matched.fullName;
      } else {
        _fallbackPatientId = prePatientId;
        _fallbackPatientName = widget.initialPatientName?.trim().isNotEmpty == true
            ? widget.initialPatientName!.trim()
            : 'Paciente';
        _patientSearchController.text = _fallbackPatientName!;
        Future.microtask(() async {
          try {
            final fetched = await ref.read(patientRepositoryProvider).getPatientById(prePatientId);
            if (!mounted) return;
            if (_fallbackPatientId == prePatientId && _selectedPatient == null) {
              setState(() {
                _selectedPatient = fetched;
                _fallbackPatientId = null;
                _fallbackPatientName = null;
                _patientSearchController.text = fetched.fullName;
              });
            }
          } catch (_) {}
        });
      }
    }
    Future.microtask(() {
      if (!mounted) return;
      ref.read(patientViewModelProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _patientSearchController.dispose();
    _obsController.dispose();
    super.dispose();
  }

  static String _normalizeSearch(String value) {
    return value
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[áàâãä]'), 'a')
        .replaceAll(RegExp(r'[éèêë]'), 'e')
        .replaceAll(RegExp(r'[íìîï]'), 'i')
        .replaceAll(RegExp(r'[óòôõö]'), 'o')
        .replaceAll(RegExp(r'[úùûü]'), 'u')
        .replaceAll('ç', 'c');
  }

  static bool _matchesPatient(Patient p, String rawQuery) {
    final raw = rawQuery.trim();
    if (raw.isEmpty) return true;

    final normalizedQuery = _normalizeSearch(raw);
    final hasLetters = RegExp(r'[a-zA-ZÀ-ÿ]').hasMatch(raw);
    final queryDigits = hasLetters ? '' : raw.replaceAll(RegExp(r'\D'), '');
    final queryAlnum = normalizedQuery.replaceAll(RegExp(r'[^a-z0-9]'), '');

    final nameMatch = _normalizeSearch(p.fullName).contains(normalizedQuery);
    final socialMatch = p.socialName != null &&
        p.socialName!.isNotEmpty &&
        _normalizeSearch(p.socialName!).contains(normalizedQuery);

    final cpfDigits = p.cpf.replaceAll(RegExp(r'\D'), '');
    final cpfMatch = p.cpf.toLowerCase().contains(raw.toLowerCase()) ||
        (queryDigits.isNotEmpty && cpfDigits.contains(queryDigits));

    final codeNorm = _normalizeSearch(p.displayProntuarioCode);
    final codeAlnum = codeNorm.replaceAll(RegExp(r'[^a-z0-9]'), '');
    final rawCodeNorm = p.prontuarioCode != null ? _normalizeSearch(p.prontuarioCode!) : '';
    final prontuarioMatch = codeNorm.contains(normalizedQuery) ||
        (rawCodeNorm.isNotEmpty && rawCodeNorm.contains(normalizedQuery)) ||
        (queryAlnum.isNotEmpty && codeAlnum.contains(queryAlnum));

    return nameMatch || socialMatch || cpfMatch || prontuarioMatch;
  }

  void _onSearchChanged(String value) {
    _searchDebounce?.cancel();
    final query = value.trim();
    setState(() {
      if (_selectedPatient != null &&
          _normalizeSearch(_selectedPatient!.fullName) != _normalizeSearch(value)) {
        _selectedPatient = null;
      }
      if (query.length < 2) {
        _remoteMatches = const [];
        _isSearchingRemote = false;
      }
    });

    if (query.length < 2) return;

    _searchDebounce = Timer(const Duration(milliseconds: 300), () async {
      if (!mounted) return;
      setState(() => _isSearchingRemote = true);
      try {
        final results = await ref.read(patientRepositoryProvider).getPatients(query: query);
        if (!mounted || _patientSearchController.text.trim() != query) return;
        setState(() {
          _remoteMatches = results;
          _isSearchingRemote = false;
        });
      } catch (_) {
        if (!mounted) return;
        setState(() => _isSearchingRemote = false);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final livePatientsAsync = ref.watch(patientViewModelProvider);
    final clinics = (ref.watch(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[])
        .where((c) => c.isActive)
        .toList();
    final needsClinicPicker = widget.initialClinicId == null;
    final effectiveClinicId = needsClinicPicker
        ? (clinics.any((c) => c.id == _selectedClinicId)
            ? _selectedClinicId
            : (clinics.isNotEmpty ? clinics.first.id : null))
        : widget.initialClinicId;
    final effectiveClinicName = clinics
        .where((c) => c.id == effectiveClinicId)
        .firstOrNull
        ?.name;

    final loadedPatients = livePatientsAsync.valueOrNull ?? const <Patient>[];
    final combinedById = <String, Patient>{
      for (final p in loadedPatients) p.id: p,
      for (final p in _remoteMatches) p.id: p,
    };
    final query = _patientSearchController.text.trim();
    final filteredPatients = combinedById.values
        .where((p) => _matchesPatient(p, query))
        .toList()
      ..sort((a, b) => a.fullName.toLowerCase().compareTo(b.fullName.toLowerCase()));

    return AlertDialog(
      title: const Text('Adicionar à Lista de Espera'),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (needsClinicPicker) ...[
                DropdownButtonFormField<String>(
                  key: ValueKey('waitlist_clinic_${effectiveClinicId ?? 'none'}'),
                  initialValue: effectiveClinicId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Clínica / Disciplina'),
                  items: clinics
                      .map(
                        (c) => DropdownMenuItem(
                          value: c.id,
                          child: Text(c.name, overflow: TextOverflow.ellipsis),
                        ),
                      )
                      .toList(),
                  onChanged: (val) => setState(() => _selectedClinicId = val),
                ),
                const SizedBox(height: 14),
              ],
              if (livePatientsAsync.hasError && loadedPatients.isEmpty)
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Erro ao carregar pacientes: ${livePatientsAsync.error}',
                        style: const TextStyle(color: Colors.red),
                      ),
                    ),
                    TextButton(
                      onPressed: () => ref.read(patientViewModelProvider.notifier).refresh(),
                      child: const Text('Tentar novamente'),
                    ),
                  ],
                )
              else if (_selectedPatient != null || _fallbackPatientId != null) ...[
                Builder(
                  builder: (context) {
                    final resolved = _selectedPatient ??
                        combinedById[_fallbackPatientId];
                    final displayName = resolved?.fullName ??
                        _fallbackPatientName ??
                        'Paciente';
                    final subtitleParts = <String>[
                      if (resolved != null)
                        'Prontuário: ${resolved.displayProntuarioCode}',
                      if (resolved != null && resolved.cpf.trim().isNotEmpty)
                        'CPF: ${resolved.cpf}',
                    ];
                    return Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.08),
                        borderRadius: BorderRadius.circular(10),
                        border: Border.all(color: cs.primary.withValues(alpha: 0.35)),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.check_circle, color: cs.primary, size: 20),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  displayName,
                                  style: TextStyle(
                                    fontWeight: FontWeight.w700,
                                    fontSize: 13.5,
                                    color: cs.onSurface,
                                  ),
                                ),
                                if (subtitleParts.isNotEmpty)
                                  Text(
                                    subtitleParts.join(' • '),
                                    style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                                  ),
                              ],
                            ),
                          ),
                          IconButton(
                            tooltip: 'Trocar paciente',
                            icon: const Icon(Icons.close, size: 18),
                            onPressed: _isSubmitting
                                ? null
                                : () => setState(() {
                                      _selectedPatient = null;
                                      _fallbackPatientId = null;
                                      _fallbackPatientName = null;
                                      _patientSearchController.clear();
                                      _remoteMatches = const [];
                                    }),
                          ),
                        ],
                      ),
                    );
                  },
                ),
              ] else ...[
                TextField(
                  controller: _patientSearchController,
                  onChanged: _onSearchChanged,
                  decoration: InputDecoration(
                    labelText: 'Pesquisar Paciente (Nome, CPF ou Prontuário)',
                    hintText: 'Digite nome, CPF ou nº do prontuário...',
                    border: const OutlineInputBorder(),
                    prefixIcon: const Icon(Icons.person_search),
                    suffixIcon: _isSearchingRemote || (livePatientsAsync.isLoading && loadedPatients.isEmpty)
                        ? const Padding(
                            padding: EdgeInsets.all(12),
                            child: SizedBox(
                              width: 16,
                              height: 16,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : query.isNotEmpty
                            ? IconButton(
                                tooltip: 'Limpar busca',
                                icon: const Icon(Icons.clear, size: 18),
                                onPressed: () {
                                  _patientSearchController.clear();
                                  _onSearchChanged('');
                                },
                              )
                            : IconButton(
                                tooltip: 'Recarregar pacientes',
                                icon: const Icon(Icons.refresh, size: 18),
                                onPressed: () => ref.read(patientViewModelProvider.notifier).refresh(),
                              ),
                  ),
                ),
                const SizedBox(height: 8),
                Container(
                  constraints: const BoxConstraints(maxHeight: 190),
                  decoration: BoxDecoration(
                    border: Border.all(color: cs.outlineVariant),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: filteredPatients.isEmpty
                      ? Padding(
                          padding: const EdgeInsets.all(14),
                          child: Text(
                            livePatientsAsync.isLoading || _isSearchingRemote
                                ? 'Buscando pacientes...'
                                : query.isEmpty
                                    ? 'Nenhum paciente cadastrado.'
                                    : 'Nenhum paciente encontrado para "$query".',
                            textAlign: TextAlign.center,
                            style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                          ),
                        )
                      : ListView.separated(
                          shrinkWrap: true,
                          itemCount: filteredPatients.length > 30 ? 30 : filteredPatients.length,
                          separatorBuilder: (_, __) => const Divider(height: 1),
                          itemBuilder: (_, idx) {
                            final p = filteredPatients[idx];
                            final subtitleParts = <String>[
                              'Prontuário: ${p.displayProntuarioCode}',
                              if (p.socialName != null && p.socialName!.trim().isNotEmpty)
                                'Nome social: ${p.socialName!.trim()}',
                              if (p.cpf.trim().isNotEmpty) 'CPF: ${p.cpf}',
                            ];
                            return ListTile(
                              dense: true,
                              leading: Icon(Icons.person_outline, size: 20, color: cs.primary),
                              title: Text(
                                p.fullName,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13),
                              ),
                              subtitle: Text(
                                subtitleParts.join(' • '),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 11.5),
                              ),
                              onTap: () => setState(() {
                                _selectedPatient = p;
                                _patientSearchController.text = p.fullName;
                              }),
                            );
                          },
                        ),
                ),
              ],
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: _selectedPriority,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Prioridade'),
                items: ['Normal', 'Prioritário', 'Urgente']
                    .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                    .toList(),
                onChanged: (val) => setState(() => _selectedPriority = val ?? 'Normal'),
              ),
              const SizedBox(height: 14),
              DropdownButtonFormField<String>(
                initialValue: WaitListEntry.specialtyOptionsPtBr.contains(_specialty)
                    ? _specialty
                    : 'Clínica Integrada',
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Especialidade Necessária'),
                items: WaitListEntry.specialtyOptionsPtBr
                    .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                    .toList(),
                onChanged: (val) => setState(() => _specialty = val ?? 'Clínica Integrada'),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _obsController,
                decoration: const InputDecoration(labelText: 'Observações'),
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
          onPressed: _isSubmitting ||
                  (_selectedPatient == null && _fallbackPatientId == null) ||
                  effectiveClinicId == null
              ? null
              : () async {
                  final resolvedPatient = _selectedPatient ??
                      (_fallbackPatientId != null ? combinedById[_fallbackPatientId] : null);
                  final targetPatientId = resolvedPatient?.id ?? _fallbackPatientId!;
                  final rawName = resolvedPatient?.fullName ?? _fallbackPatientName ?? '';
                  final targetPatientName = rawName.trim().isNotEmpty ? rawName.trim() : 'Paciente';
                  setState(() => _isSubmitting = true);
                  final entry = WaitListEntry(
                    id: const Uuid().v4(),
                    patientId: targetPatientId,
                    patientName: targetPatientName,
                    clinicId: effectiveClinicId,
                    clinicName: effectiveClinicName,
                    specialty: _specialty.trim().isEmpty ? 'Clínica Integrada' : _specialty.trim(),
                    priority: _selectedPriority,
                    observation: _obsController.text.trim(),
                    createdAt: DateTime.now(),
                  );
                  try {
                    await ref
                        .read(waitListViewModelProvider(widget.providerClinicScope).notifier)
                        .addEntry(entry);
                    if (context.mounted) Navigator.pop(context);
                    widget.messenger?.showSnackBar(
                      const SnackBar(
                        content: Text('Paciente adicionado à lista de espera!'),
                        backgroundColor: Colors.green,
                      ),
                    );
                  } catch (e) {
                    if (mounted) {
                      setState(() => _isSubmitting = false);
                    }
                    widget.messenger?.showSnackBar(
                      SnackBar(
                        content: Text('Erro ao adicionar à fila: $e'),
                        backgroundColor: Colors.red,
                      ),
                    );
                  }
                },
          child: _isSubmitting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Text('Confirmar'),
        ),
      ],
    );
  }
}

/// Card padronizado da Lista de Espera exibindo posição na fila, quantos pacientes
/// estão na frente e a senha sequencial de cadastro do paciente na fila.
class WaitListEntryCard extends ConsumerWidget {
  final WaitListEntry entry;
  final int position;
  final String providerClinicScope;
  final bool showClinicName;
  final bool canManageAgenda;
  final VoidCallback? onTap;

  const WaitListEntryCard({
    super.key,
    required this.entry,
    required this.position,
    required this.providerClinicScope,
    this.showClinicName = false,
    this.canManageAgenda = true,
    this.onTap,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final now = DateTime.now();
    final patients = ref.watch(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    final clinics = ref.watch(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[];
    final allAppts = ref.watch(allAppointmentsProvider).valueOrNull ?? const <Appointment>[];
    final matchedPatient = patients.where((p) => p.id == entry.patientId).firstOrNull;
    final matchedAppt = findBestAppointmentForWaitListEntry(entry, allAppts, clinics, now: now);
    final isMatchedApptActive = matchedAppt != null &&
        matchedAppt.status != AppointmentStatus.completed &&
        matchedAppt.status != AppointmentStatus.cancelled &&
        matchedAppt.status != AppointmentStatus.noShow &&
        matchedAppt.status != AppointmentStatus.missed;
    final apptTiming =
        isMatchedApptActive ? computePatientTimingMetrics(matchedAppt, now: now) : null;
    final waitStart = (isMatchedApptActive &&
            matchedAppt.status == AppointmentStatus.arrived &&
            matchedAppt.arrivalTime != null)
        ? matchedAppt.arrivalTime!.toLocal()
        : entry.createdAt.toLocal();
    final waitMins = now.difference(waitStart).inMinutes;
    final waitDurationLabel = '${formatCompactDurationMinutes(waitMins)} de espera';
    final code = matchedPatient?.displayProntuarioCode;
    final priorityColor = _getPriorityColor(entry.priority);
    final resolvedClinicName = Clinic.resolveDisplayName(
      clinicId: entry.clinicId,
      clinicName: entry.clinicName,
      clinics: clinics,
    );
    final effectivePosition = entry.queuePosition ?? position;
    final ahead = entry.patientsAhead ?? (effectivePosition > 0 ? effectivePosition - 1 : 0);
    final aheadLabel = ahead == 0
        ? 'Próximo a ser chamado'
        : ahead == 1
            ? '1 paciente na frente'
            : '$ahead pacientes na frente';
    final ticketLabel = entry.formattedTicket;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: priorityColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: priorityColor.withValues(alpha: 0.4)),
              ),
              alignment: Alignment.center,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '$effectivePositionº',
                    style: TextStyle(
                      color: priorityColor,
                      fontWeight: FontWeight.w900,
                      fontSize: 16,
                      height: 1.05,
                    ),
                  ),
                  Text(
                    'FILA',
                    style: TextStyle(
                      color: priorityColor.withValues(alpha: 0.85),
                      fontWeight: FontWeight.w700,
                      fontSize: 8.5,
                      letterSpacing: 0.4,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        entry.patientName.trim().isNotEmpty ? entry.patientName : 'Paciente',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: cs.onSurface,
                        ),
                      ),
                      if (code != null)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            code,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w700,
                              color: cs.primary,
                            ),
                          ),
                        ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: priorityColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          entry.priority.trim().isNotEmpty ? entry.priority : 'Normal',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: priorityColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (ticketLabel != null)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: cs.secondaryContainer.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.confirmation_number_outlined,
                                size: 13,
                                color: cs.onSecondaryContainer,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                ticketLabel,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: cs.onSecondaryContainer,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: ahead == 0
                              ? Colors.green.withValues(alpha: 0.14)
                              : cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              ahead == 0 ? Icons.notifications_active_outlined : Icons.people_outline,
                              size: 13,
                              color: ahead == 0 ? Colors.green.shade700 : cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'Posição $effectivePositionº • $aheadLabel',
                                softWrap: true,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: ahead == 0 ? Colors.green.shade700 : cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (showClinicName)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.local_hospital_outlined, size: 12, color: cs.primary),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  resolvedClinicName,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Especialidade: ${entry.displaySpecialty}',
                    style: TextStyle(fontSize: 12.5, color: cs.onSurface),
                  ),
                  if (entry.observation != null && entry.observation!.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        'Obs.: ${entry.observation!.trim()}',
                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 5),
                    child: Wrap(
                      spacing: 6,
                      runSpacing: 4,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                          decoration: BoxDecoration(
                            color: const Color(0xFF818CF8).withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.hourglass_top_rounded,
                                size: 12,
                                color: Color(0xFF4F46E5),
                              ),
                              const SizedBox(width: 4),
                              Text(
                                waitDurationLabel,
                                style: const TextStyle(
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  color: Color(0xFF4F46E5),
                                ),
                              ),
                            ],
                          ),
                        ),
                        if (apptTiming != null && apptTiming.isPatientLate)
                          Container(
                            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                            decoration: BoxDecoration(
                              color: Colors.red.withValues(alpha: 0.13),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.schedule_outlined,
                                  size: 12,
                                  color: Colors.red.shade700,
                                ),
                                const SizedBox(width: 4),
                                Text(
                                  apptTiming.delayLabel!,
                                  style: TextStyle(
                                    fontSize: 10.5,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.red.shade700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        Text(
                          'Aguardando desde: ${DateFormat('dd/MM/yyyy HH:mm').format(entry.createdAt.toLocal())}',
                          style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (canManageAgenda)
              PopupMenuButton<String>(
                onSelected: (val) async {
                  if (val == 'schedule') {
                    final matchedClinic = clinics.where((c) => c.id == entry.clinicId).firstOrNull;
                    context.push(
                      '/dashboard/agenda/add',
                      extra: {
                        if (matchedClinic != null) 'clinic': matchedClinic,
                        'patientId': entry.patientId,
                        'patientName': entry.patientName,
                      },
                    );
                  } else if (val == 'resolve' || val == 'remove') {
                    try {
                      await ref
                          .read(waitListViewModelProvider(providerClinicScope).notifier)
                          .resolve(entry.id, entryClinicId: entry.clinicId);
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Erro ao atualizar fila: $e'),
                            backgroundColor: Colors.red,
                          ),
                        );
                      }
                    }
                  }
                },
                itemBuilder: (context) => [
                  const PopupMenuItem(value: 'schedule', child: Text('Agendar Agora')),
                  const PopupMenuItem(value: 'resolve', child: Text('Marcar como Resolvido')),
                  const PopupMenuItem(
                    value: 'remove',
                    child: Text('Remover da Fila', style: TextStyle(color: Colors.red)),
                  ),
                ],
              ),
          ],
        ),
        ),
      ),
    );
  }

  static Color _getPriorityColor(String priority) {
    final norm = priority.trim().toLowerCase();
    return switch (norm) {
      'urgente' || 'emergência' || 'emergencia' || 'crítica' || 'critica' => Colors.red,
      'prioritário' || 'prioritario' || 'prioritária' || 'prioritaria' || 'alta' || 'preferencial' =>
        Colors.orange,
      _ => Colors.blue,
    };
  }
}
