import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/agenda/presentation/views/wait_list_screen.dart';
import 'package:promt/features/agenda/presentation/widgets/appointment_student_dialogs.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

class InstitutionalAgendaScreen extends ConsumerStatefulWidget {
  const InstitutionalAgendaScreen({super.key});
  @override
  ConsumerState<InstitutionalAgendaScreen> createState() => _InstitutionalAgendaScreenState();
}

class _InstitutionalAgendaScreenState extends ConsumerState<InstitutionalAgendaScreen> {
  List<int> _computeWorkingHours(List<Clinic> clinics, List<Appointment> appointments) {
    var minHour = 7;
    var maxHour = 21;
    for (final c in clinics) {
      if (c.startHourSafe < minHour) minHour = c.startHourSafe;
      if (c.endHourSafe > maxHour) maxHour = c.endHourSafe;
    }
    for (final a in appointments) {
      final localHour = a.startTime.toLocal().hour;
      if (localHour < minHour) minHour = localHour;
      if (localHour > maxHour) maxHour = localHour;
    }
    minHour = minHour.clamp(0, 23);
    maxHour = maxHour.clamp(minHour, 23);
    return List.generate(maxHour - minHour + 1, (index) => minHour + index);
  }

  List<int> _workingHours = List.generate(15, (index) => index + 7);

  @override
  void initState() {
    super.initState();
    Future.microtask(() => ref.read(appointmentViewModelProvider.notifier).fetchInstitutionalData());
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(appointmentViewModelProvider);
    final notifier = ref.read(appointmentViewModelProvider.notifier);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Quadro Geral de Clínicas'),
        actions: [
          IconButton(icon: const Icon(Icons.refresh), onPressed: () => notifier.fetchInstitutionalData()),
        ],
      ),
      body: Column(
        children: [
          _buildDateHeader(state.selectedDate, notifier),
          Expanded(
            child: state.institutionalAppointments.when(
              data: (appointments) {
                if (state.clinics.isEmpty) {
                  return const Center(child: Text('Nenhuma clínica cadastrada'));
                }
                _workingHours = _computeWorkingHours(state.clinics, appointments);
                return _buildGrid(state.clinics, appointments);
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => ClinicalSheetErrorView(
                error: err,
                onRetry: () => notifier.fetchInstitutionalData(),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildDateHeader(DateTime selectedDate, AppointmentViewModel notifier) {
    final dayOfWeek = DateFormat('EEEE', 'pt_BR').format(selectedDate);
    final monthName = DateFormat('MMMM', 'pt_BR').format(selectedDate);
    final formattedDate =
        "${dayOfWeek[0].toUpperCase()}${dayOfWeek.substring(1)}, ${selectedDate.day} de ${monthName[0].toUpperCase()}${monthName.substring(1)}";

    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 16),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(bottom: BorderSide(color: cs.outlineVariant)),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          IconButton.filledTonal(
            icon: const Icon(Icons.arrow_back_ios_new, size: 18),
            onPressed: () {
              final newDate = selectedDate.subtract(const Duration(days: 1));
              notifier.selectDate(newDate);
              notifier.fetchInstitutionalData();
            },
          ),
          Flexible(
            child: InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () async {
                final firstDate = DateTime(2000);
                final lastDate = DateTime(2100);
                final clampedInitial = selectedDate.isBefore(firstDate)
                    ? firstDate
                    : (selectedDate.isAfter(lastDate) ? lastDate : selectedDate);
                final picked = await showDatePicker(
                  context: context,
                  initialDate: clampedInitial,
                  firstDate: firstDate,
                  lastDate: lastDate,
                );
                if (picked != null && mounted) {
                  notifier.selectDate(picked);
                  notifier.fetchInstitutionalData();
                }
              },
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
                child: Column(
                  children: [
                    Text(
                      formattedDate,
                      textAlign: TextAlign.center,
                      style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18, color: cs.primary),
                    ),
                    Text(
                      'Clique para alterar a data',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
              ),
            ),
          ),
          IconButton.filledTonal(
            icon: const Icon(Icons.arrow_forward_ios, size: 18),
            onPressed: () {
              final newDate = selectedDate.add(const Duration(days: 1));
              notifier.selectDate(newDate);
              notifier.fetchInstitutionalData();
            },
          ),
        ],
      ),
    );
  }

  Widget _buildGrid(List<Clinic> clinics, List<Appointment> appointments) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: SingleChildScrollView(
        scrollDirection: Axis.vertical,
        child: DataTable(
          columnSpacing: 20,
          headingRowHeight: 68,
          dataRowMinHeight: 76,
          dataRowMaxHeight: 84,
          headingRowColor: WidgetStateProperty.all(
            Theme.of(context).colorScheme.primary.withValues(alpha: 0.08),
          ),
          border: TableBorder.all(color: Theme.of(context).colorScheme.outlineVariant),
          columns: [
            const DataColumn(label: Text('Horário', style: TextStyle(fontWeight: FontWeight.bold))),
            ...clinics.map(
              (c) => DataColumn(
                label: SizedBox(
                  width: 160,
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      Text(
                        c.name,
                        textAlign: TextAlign.center,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 12),
                      ),
                      if (c.location.isNotEmpty)
                        Text(
                          c.location,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontSize: 10, fontWeight: FontWeight.normal, color: Colors.grey),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ],
          rows: _workingHours.map((hour) {
            return DataRow(
              cells: [
                DataCell(Text(DateFormat('HH:00').format(DateTime(2024, 1, 1, hour)), style: const TextStyle(fontWeight: FontWeight.bold))),
                ...clinics.map((clinic) {
                  final appts = appointments
                      .where((a) => a.clinicId == clinic.id && a.startTime.toLocal().hour == hour)
                      .toList();
                  return DataCell(
                    InkWell(
                      onTap: (appts.isEmpty && !(ref.read(authViewModelProvider).user?.role.canManageAgenda ?? false))
                          ? null
                          : () {
                              if (appts.isEmpty) {
                                final sel = ref.read(appointmentViewModelProvider).selectedDate;
                                final targetTime = DateTime(sel.year, sel.month, sel.day, hour, 0);
                                context.push('/dashboard/agenda/add', extra: {'clinic': clinic, 'time': targetTime});
                              } else if (appts.length == 1) {
                                _showAppointmentDetails(appts.first);
                              } else {
                                showModalBottomSheet(
                                  context: context,
                                  builder: (sheetCtx) => SafeArea(
                                    child: ListView(
                                      shrinkWrap: true,
                                      children: [
                                        Padding(
                                          padding: const EdgeInsets.all(16),
                                          child: Text(
                                            '${clinic.name} — ${hour.toString().padLeft(2, '0')}:00 (${appts.length} agendamentos)',
                                            style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                                          ),
                                        ),
                                        ...appts.map((a) => ListTile(
                                              leading: const Icon(Icons.event),
                                              title: Text(a.patientName),
                                              subtitle: Text(
                                                '${DateFormat('HH:mm').format(a.startTime.toLocal())}'
                                                '${a.patientProntuarioCode != null ? " • ${a.patientProntuarioCode}" : ""}'
                                                ' • ${a.procedureName ?? 'Consulta'}',
                                              ),
                                              onTap: () {
                                                Navigator.pop(sheetCtx);
                                                _showAppointmentDetails(a);
                                              },
                                            )),
                                      ],
                                    ),
                                  ),
                                );
                              }
                            },
                      child: _buildCellContent(appts),
                    ),
                  );
                }),
              ],
            );
          }).toList(),
        ),
      ),
    );
  }

  Widget _buildCellContent(List<Appointment> appts) {
    final canManageAgenda =
        ref.watch(authViewModelProvider).user?.role.canManageAgenda ?? false;
    if (appts.isEmpty) {
      return Container(
        width: 160,
        alignment: Alignment.center,
        child: canManageAgenda
            ? Icon(Icons.add_circle_outline, color: Colors.grey.shade300, size: 20)
            : Text('—', style: TextStyle(color: Colors.grey.shade400)),
      );
    }
    final appt = appts.first;
    final Color color = switch (appt.status) {
      AppointmentStatus.scheduled => Colors.blue,
      AppointmentStatus.confirmed => Colors.teal,
      AppointmentStatus.arrived => Colors.indigo,
      AppointmentStatus.inProgress => Colors.orange,
      AppointmentStatus.completed => Colors.green,
      AppointmentStatus.cancelled => Colors.grey,
      AppointmentStatus.noShow || AppointmentStatus.missed => Colors.red,
    };
    return Container(
      width: 160,
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(color: color.withValues(alpha: 0.1), borderRadius: BorderRadius.circular(8)),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (appts.length > 1)
            Text(
              '+${appts.length - 1} no horário',
              style: TextStyle(fontSize: 9, fontWeight: FontWeight.bold, color: color),
            ),
          Text(appt.patientName, style: TextStyle(fontSize: 10.5, fontWeight: FontWeight.bold, color: color), overflow: TextOverflow.ellipsis),
          const SizedBox(height: 2),
          Text('${appt.procedureName ?? 'Avaliação'} • ${appt.status.displayName}',
              style: TextStyle(fontSize: 8.5, color: color.withValues(alpha: 0.85)), overflow: TextOverflow.ellipsis),
        ],
      ),
    );
  }

  Future<void> _openProntuarioFor(Appointment appt) async {
    final patients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    Patient? patient = patients.where((p) => p.id == appt.patientId).firstOrNull;
    if (patient == null) {
      try {
        patient = await ref.read(patientRepositoryProvider).getPatientById(appt.patientId);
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

  Future<void> _runAction(BuildContext sheetCtx, Future<void> Function() action, String msg) async {
    Navigator.pop(sheetCtx);
    try {
      await action();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg), backgroundColor: Colors.green));
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString().replaceFirst('Exception: ', '')), backgroundColor: Colors.red),
        );
      }
    }
  }

  void _showAppointmentDetails(Appointment appt) {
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
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (sheetCtx) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetCtx).size.height * 0.88,
          ),
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(appt.patientName.toUpperCase(), style: const TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: Color(0xFF006494))),
                    ),
                    Chip(label: Text(appt.status.displayName, style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold))),
                  ],
                ),
                const SizedBox(height: 18),
                if (appt.patientProntuarioCode != null && appt.patientProntuarioCode!.isNotEmpty)
                  _infoRow(
                    Icons.badge_outlined,
                    'Prontuário',
                    appt.patientProntuarioCode!,
                  ),
                _infoRow(Icons.access_time, 'Horário', '${DateFormat('dd/MM/yyyy HH:mm').format(appt.startTime.toLocal())} às ${DateFormat('HH:mm').format(appt.endTime.toLocal())}'),
                _infoRow(Icons.medical_services_outlined, 'Procedimento', appt.procedureName ?? 'Avaliação Geral'),
                _infoRow(Icons.school_outlined, 'Responsável (Dupla / Aluno)', appt.studentName ?? 'Aguardando aluno'),
                _infoRow(Icons.person_outline, 'Supervisor (Professor)', appt.professorName ?? 'Não atribuído'),
                if (appt.notes != null && appt.notes!.isNotEmpty) _infoRow(Icons.notes, 'Observações', appt.notes!),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: () {
                        Navigator.pop(sheetCtx);
                        _openProntuarioFor(appt);
                      },
                      style: FilledButton.styleFrom(backgroundColor: const Color(0xFF006494)),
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
                    if (canManageAgenda &&
                        appt.arrivalTime == null &&
                        !isTerminal)
                      OutlinedButton.icon(
                        onPressed: () => _runAction(sheetCtx, () => notifier.registerArrival(appt.id), 'Chegada registrada.'),
                        icon: const Icon(Icons.hail, size: 18),
                        label: const Text('Chegada'),
                      ),
                    if (canActOnStartFinish &&
                        (appt.status == AppointmentStatus.scheduled ||
                            appt.status == AppointmentStatus.confirmed ||
                            appt.status == AppointmentStatus.arrived))
                      OutlinedButton.icon(
                        onPressed: () => _runAction(sheetCtx, () => notifier.registerStart(appt.id), 'Atendimento iniciado.'),
                        icon: const Icon(Icons.play_arrow, size: 18),
                        label: const Text('Iniciar'),
                      ),
                    if (canActOnStartFinish && appt.status == AppointmentStatus.inProgress)
                      OutlinedButton.icon(
                        onPressed: () => _runAction(sheetCtx, () => notifier.registerFinish(appt.id), 'Atendimento finalizado.'),
                        icon: const Icon(Icons.done_all, size: 18),
                        label: const Text('Finalizar'),
                      ),
                    if (canManageAgenda &&
                        appt.status != AppointmentStatus.noShow &&
                        appt.status != AppointmentStatus.missed &&
                        appt.status != AppointmentStatus.cancelled &&
                        appt.status != AppointmentStatus.completed)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(foregroundColor: Colors.red),
                        onPressed: () => _runAction(sheetCtx, () => notifier.updateStatus(appt.id, AppointmentStatus.noShow), 'Falta registrada.'),
                        icon: const Icon(Icons.person_off, size: 18),
                        label: const Text('Falta'),
                      ),
                    if (canManageAgenda &&
                        appt.status != AppointmentStatus.inProgress &&
                        appt.status != AppointmentStatus.completed)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFD97706)),
                        onPressed: () {
                          Navigator.pop(sheetCtx);
                          showAddWaitListEntryDialog(
                            context,
                            ref,
                            initialClinicId: appt.clinicId,
                            initialPatientId: appt.patientId,
                            initialPatientName: appt.patientName,
                            providerClinicScope:
                                ref.read(appointmentViewModelProvider).selectedClinic?.id ?? '',
                          );
                        },
                        icon: const Icon(Icons.hourglass_top_rounded, size: 18),
                        label: const Text('Adicionar à Lista de Espera'),
                      ),
                    if (canManageAgenda && appt.status != AppointmentStatus.cancelled && appt.status != AppointmentStatus.completed)
                      OutlinedButton.icon(
                        style: OutlinedButton.styleFrom(foregroundColor: Colors.grey.shade700),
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
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: Colors.blueGrey),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: const TextStyle(fontSize: 11, color: Colors.grey, fontWeight: FontWeight.bold)),
                Text(value, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
