import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/entities/registration_queue_item.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';

/// Snapshot leve de um item de plano de tratamento usado para calcular a fila
/// de Ordem de Cadastro offline/localmente sem acoplar a classes geradas do Drift.
class TreatmentItemSnapshot {
  final String patientId;
  final String procedureName;
  final String status;

  const TreatmentItemSnapshot({
    required this.patientId,
    required this.procedureName,
    required this.status,
  });
}

/// Calcula o mapa `patientId -> ordem de cadastro (1, 2, 3...)`.
/// Respeita o valor persistido em `patient.registrationOrder` (quando > 0) e usa
/// a ordem cronológica (`createdAt ASC, id ASC`) como desempate/fallback.
Map<String, int> computePatientRegistrationOrderMap(List<Patient> patients) {
  final sorted = [...patients]..sort((a, b) {
      final aHas = a.registrationOrder != null && a.registrationOrder! > 0;
      final bHas = b.registrationOrder != null && b.registrationOrder! > 0;
      if (aHas && bHas) {
        final cmp = a.registrationOrder!.compareTo(b.registrationOrder!);
        if (cmp != 0) return cmp;
      } else if (aHas != bHas) {
        return aHas ? -1 : 1;
      }
      final dateCmp = a.createdAt.compareTo(b.createdAt);
      if (dateCmp != 0) return dateCmp;
      return a.id.compareTo(b.id);
    });

  final map = <String, int>{};
  int nextSequential = 1;
  for (final p in sorted) {
    if (p.registrationOrder != null && p.registrationOrder! > 0) {
      map[p.id] = p.registrationOrder!;
      if (p.registrationOrder! >= nextSequential) {
        nextSequential = p.registrationOrder! + 1;
      }
    } else {
      map[p.id] = nextSequential++;
    }
  }
  return map;
}

/// Constrói a fila de Ordem de Cadastro a partir dos dados locais (usado no Modo Demo
/// Offline, quando sem rede, ou em testes unitários). Segue a mesma regra do backend:
/// - Ordena estritamente pela ordem de cadastro (`registrationOrder ASC`, `createdAt ASC`).
/// - Assim que o procedimento ou atendimento é concluído (sem atendimentos ativos ou
///   procedimentos pendentes restantes), `isProcedureCompleted` torna-se `true` e o
///   paciente sai da fila de pendentes para a lista de realizados.
List<RegistrationQueueItem> buildLocalRegistrationQueue({
  required List<Patient> patients,
  required List<Appointment> appointments,
  List<TreatmentItemSnapshot> treatmentItems = const [],
  List<Clinic> clinics = const [],
  String? clinicId,
}) {
  final orderMap = computePatientRegistrationOrderMap(patients);
  final clinicNames = <String, String>{for (final c in clinics) c.id: c.name};

  final sortedPatients = [...patients]..sort((a, b) {
      final oa = orderMap[a.id] ?? 0;
      final ob = orderMap[b.id] ?? 0;
      final cmp = oa.compareTo(ob);
      if (cmp != 0) return cmp;
      final dateCmp = a.createdAt.compareTo(b.createdAt);
      if (dateCmp != 0) return dateCmp;
      return a.id.compareTo(b.id);
    });

  final hasClinicFilter = clinicId != null && clinicId.isNotEmpty;
  final allApptsByPatient = <String, List<Appointment>>{};
  for (final a in appointments) {
    allApptsByPatient.putIfAbsent(a.patientId, () => []).add(a);
  }

  final itemsByPatient = <String, List<TreatmentItemSnapshot>>{};
  for (final it in treatmentItems) {
    final norm = it.status.toLowerCase();
    if (norm == 'canceled' || norm == 'cancelled') continue;
    itemsByPatient.putIfAbsent(it.patientId, () => []).add(it);
  }

  final result = <RegistrationQueueItem>[];
  for (var i = 0; i < sortedPatients.length; i++) {
    final p = sortedPatients[i];
    final regOrder = orderMap[p.id] ?? (i + 1);
    final allPatientAppts = allApptsByPatient[p.id] ?? const <Appointment>[];

    final List<Appointment> pAppts;
    if (hasClinicFilter) {
      pAppts = allPatientAppts.where((a) => a.clinicId == clinicId).toList();
      final hasAnyAppointmentElsewhere = allPatientAppts.any(
        (a) => a.clinicId != clinicId && a.status != AppointmentStatus.cancelled,
      );
      if (pAppts.isEmpty && hasAnyAppointmentElsewhere) {
        continue;
      }
    } else {
      pAppts = allPatientAppts;
    }

    final activeAppts = pAppts
        .where((a) =>
            a.status == AppointmentStatus.scheduled ||
            a.status == AppointmentStatus.confirmed ||
            a.status == AppointmentStatus.arrived ||
            a.status == AppointmentStatus.inProgress)
        .toList()
      ..sort((a, b) {
        int rank(AppointmentStatus s) {
          if (s == AppointmentStatus.inProgress) return 0;
          if (s == AppointmentStatus.arrived) return 1;
          return 2;
        }

        final r = rank(a.status).compareTo(rank(b.status));
        if (r != 0) return r;
        return a.startTime.compareTo(b.startTime);
      });

    final completedAppts = pAppts
        .where((a) => a.status == AppointmentStatus.completed)
        .toList()
      ..sort((a, b) =>
          (b.actualEndTime ?? b.endTime).compareTo(a.actualEndTime ?? a.endTime));

    final nextAppt = activeAppts.isNotEmpty ? activeAppts.first : null;
    final lastCompleted = completedAppts.isNotEmpty ? completedAppts.first : null;

    final pItems = itemsByPatient[p.id] ?? const <TreatmentItemSnapshot>[];
    final pendingProcs = pItems
        .where((it) {
          final s = it.status.toLowerCase();
          return s == 'pending' || s == 'inprogress' || s == 'in_progress';
        })
        .length;
    final completedProcs =
        pItems.where((it) => it.status.toLowerCase() == 'completed').length;

    final hasActiveAppointment = nextAppt != null;
    final hasCompletedProcedure = hasClinicFilter
        ? (completedAppts.isNotEmpty || (pAppts.isNotEmpty && completedProcs > 0))
        : (completedAppts.isNotEmpty || completedProcs > 0);
    final isProcedureCompleted =
        hasCompletedProcedure && !hasActiveAppointment && pendingProcs == 0;

    final lastCompletedAt = lastCompleted?.actualEndTime ?? lastCompleted?.endTime;
    String? lastCompletedProc = lastCompleted?.procedureName;
    if ((lastCompletedProc == null || lastCompletedProc.trim().isEmpty) &&
        hasCompletedProcedure &&
        completedProcs > 0) {
      final doneItem = pItems.lastWhere(
        (it) => it.status.toLowerCase() == 'completed',
        orElse: () => pItems.first,
      );
      lastCompletedProc = doneItem.procedureName;
    }

    final resolvedNextClinicName = nextAppt == null
        ? null
        : (nextAppt.clinicName != null && nextAppt.clinicName!.isNotEmpty
            ? nextAppt.clinicName
            : clinicNames[nextAppt.clinicId]);

    result.add(
      RegistrationQueueItem(
        patientId: p.id,
        patientName: p.fullName,
        prontuarioCode: p.displayProntuarioCode,
        registrationOrder: regOrder,
        registeredAt: p.createdAt,
        isProcedureCompleted: isProcedureCompleted,
        pendingProceduresCount: pendingProcs,
        completedProceduresCount: completedProcs,
        totalProceduresCount: pItems.length,
        hasActiveAppointment: hasActiveAppointment,
        nextAppointmentId: nextAppt?.id,
        nextAppointmentStart: nextAppt?.startTime,
        nextAppointmentClinicId: nextAppt?.clinicId,
        nextAppointmentClinicName: resolvedNextClinicName,
        nextAppointmentStatus: nextAppt?.status,
        nextAppointmentProcedure: nextAppt?.procedureName,
        nextAppointmentStudentId: nextAppt?.studentId,
        nextAppointmentStudentName: nextAppt?.studentName,
        nextAppointmentProfessorName: nextAppt?.professorName,
        lastCompletedAt: lastCompletedAt,
        lastCompletedProcedure: lastCompletedProc,
      ),
    );
  }

  return result;
}
