import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';

enum AbsenceAlertLevel { none, warning, critical }

/// Resumo de faltas (absenteísmo) de um paciente.
class PatientAbsenceSummary {
  final int totalAbsences;
  final int consecutiveAbsences;
  final DateTime? lastAbsenceDate;

  const PatientAbsenceSummary({
    required this.totalAbsences,
    required this.consecutiveAbsences,
    this.lastAbsenceDate,
  });

  static const empty = PatientAbsenceSummary(
    totalAbsences: 0,
    consecutiveAbsences: 0,
  );

  bool get hasAbsences => totalAbsences > 0;

  /// Vermelho (crítico) a partir de 2 faltas seguidas ou 3 faltas no total;
  /// Amarelo (atenção) para 1 ou 2 faltas esporádicas.
  AbsenceAlertLevel get level {
    if (consecutiveAbsences >= 2 || totalAbsences >= 3) {
      return AbsenceAlertLevel.critical;
    }
    if (totalAbsences >= 1) {
      return AbsenceAlertLevel.warning;
    }
    return AbsenceAlertLevel.none;
  }

  String get shortLabel {
    if (!hasAbsences) return '';
    if (consecutiveAbsences >= 2) {
      return '$consecutiveAbsences faltas seguidas';
    }
    return totalAbsences == 1 ? '1 falta' : '$totalAbsences faltas';
  }
}

/// Calcula o mapa de faltas (`patientId -> PatientAbsenceSummary`) a partir do histórico de agendamentos.
Map<String, PatientAbsenceSummary> computePatientAbsenceMap(
  List<Appointment> allAppointments,
) {
  final byPatient = <String, List<Appointment>>{};
  for (final appt in allAppointments) {
    if (appt.patientId.isEmpty) continue;
    byPatient.putIfAbsent(appt.patientId, () => []).add(appt);
  }

  final result = <String, PatientAbsenceSummary>{};
  for (final entry in byPatient.entries) {
    final sorted = List<Appointment>.from(entry.value)
      ..sort((a, b) => b.startTime.compareTo(a.startTime));

    int total = 0;
    int consecutive = 0;
    bool streakBroken = false;
    DateTime? lastAbsence;

    for (final appt in sorted) {
      final isAbsence = appt.status == AppointmentStatus.noShow ||
          appt.status == AppointmentStatus.missed;
      if (isAbsence) {
        total++;
        lastAbsence ??= appt.startTime;
        if (!streakBroken) {
          consecutive++;
        }
      } else if (appt.status == AppointmentStatus.completed ||
          appt.status == AppointmentStatus.inProgress ||
          appt.status == AppointmentStatus.arrived) {
        streakBroken = true;
      }
    }

    if (total > 0) {
      result[entry.key] = PatientAbsenceSummary(
        totalAbsences: total,
        consecutiveAbsences: consecutive,
        lastAbsenceDate: lastAbsence,
      );
    }
  }
  return result;
}

/// Provider reativo com o resumo de faltas por paciente.
final patientAbsenceMapProvider =
    Provider<Map<String, PatientAbsenceSummary>>((ref) {
  final allAppts = ref.watch(allAppointmentsProvider).valueOrNull ?? const <Appointment>[];
  return computePatientAbsenceMap(allAppts);
});

enum ScheduleConflictType { clinicCapacity, patient, student, professor }

/// Representa um conflito detectado ao agendar ou reagendar uma consulta.
class ScheduleConflict {
  final ScheduleConflictType type;
  final String message;
  final Appointment conflictingAppointment;

  const ScheduleConflict({
    required this.type,
    required this.message,
    required this.conflictingAppointment,
  });
}

String _normalizePerson(String? raw) {
  if (raw == null) return '';
  return raw
      .trim()
      .toLowerCase()
      .replaceAll(RegExp(r'[áàâãä]'), 'a')
      .replaceAll(RegExp(r'[éèêë]'), 'e')
      .replaceAll(RegExp(r'[íìîï]'), 'i')
      .replaceAll(RegExp(r'[óòôõö]'), 'o')
      .replaceAll(RegExp(r'[úùûü]'), 'u')
      .replaceAll('ç', 'c')
      .replaceAll(RegExp(r'\s+'), ' ');
}

bool _isBlockingAppointment(AppointmentStatus status) =>
    status != AppointmentStatus.cancelled &&
    status != AppointmentStatus.noShow &&
    status != AppointmentStatus.missed;

/// Detecta conflitos de horário para capacidade da clínica, paciente, dupla/aluno e professor.
List<ScheduleConflict> detectScheduleConflicts({
  required DateTime start,
  required DateTime end,
  required String clinicId,
  String? clinicName,
  int clinicCapacity = 1,
  required List<Appointment> existingAppointments,
  String? patientId,
  String? studentId,
  String? studentName,
  String? professorId,
  String? professorName,
  String? ignoreAppointmentId,
}) {
  final localStart = start.isUtc ? start.toLocal() : start;
  final localEnd = end.isUtc ? end.toLocal() : end;
  final targetClinicKey = Clinic.normalizeName(clinicName ?? '');
  final normStudent = _normalizePerson(studentName);
  final normProfessor = _normalizePerson(professorName);

  bool sameClinic(Appointment a) {
    if (clinicId.isNotEmpty && a.clinicId == clinicId) return true;
    if (targetClinicKey.isNotEmpty &&
        a.clinicName != null &&
        Clinic.normalizeName(a.clinicName!) == targetClinicKey) {
      return true;
    }
    return false;
  }

  final overlapping = existingAppointments.where((a) {
    if (ignoreAppointmentId != null && a.id == ignoreAppointmentId) return false;
    if (!_isBlockingAppointment(a.status)) return false;
    final aStart = a.startTime.isUtc ? a.startTime.toLocal() : a.startTime;
    final aEnd = a.endTime.isUtc ? a.endTime.toLocal() : a.endTime;
    return aStart.isBefore(localEnd) && aEnd.isAfter(localStart);
  }).toList();

  final conflicts = <ScheduleConflict>[];

  final sameClinicList = overlapping.where(sameClinic).toList();
  final safeCapacity = clinicCapacity < 1 ? 1 : clinicCapacity;
  if (sameClinicList.length >= safeCapacity) {
    conflicts.add(
      ScheduleConflict(
        type: ScheduleConflictType.clinicCapacity,
        message:
            'Capacidade da clínica atingida neste horário (${sameClinicList.length}/$safeCapacity cadeira(s) ocupada(s)).',
        conflictingAppointment: sameClinicList.first,
      ),
    );
  }

  if (patientId != null && patientId.isNotEmpty) {
    final patientMatch = overlapping.where((a) => a.patientId == patientId).firstOrNull;
    if (patientMatch != null) {
      conflicts.add(
        ScheduleConflict(
          type: ScheduleConflictType.patient,
          message:
              'Este paciente já possui atendimento agendado neste horário (${patientMatch.clinicName ?? "outra clínica"}).',
          conflictingAppointment: patientMatch,
        ),
      );
    }
  }

  final hasStudentId = studentId != null && studentId.trim().isNotEmpty;
  final hasValidStudentName = normStudent.isNotEmpty &&
      normStudent != 'nao informado' &&
      normStudent != 'nao atribuido';

  if (hasStudentId || hasValidStudentName) {
    final studentMatch = overlapping.where((a) {
      if (hasStudentId && a.studentId != null && a.studentId == studentId) {
        return true;
      }
      if (hasValidStudentName && _normalizePerson(a.studentName) == normStudent) {
        return true;
      }
      return false;
    }).firstOrNull;
    if (studentMatch != null) {
      final displayStudent = (studentName != null && studentName.trim().isNotEmpty)
          ? studentName.trim()
          : (studentMatch.studentName?.trim().isNotEmpty == true
              ? studentMatch.studentName!.trim()
              : 'Aluno selecionado');
      conflicts.add(
        ScheduleConflict(
          type: ScheduleConflictType.student,
          message:
              'A dupla/aluno "$displayStudent" já está agendada neste horário com ${studentMatch.patientName}.',
          conflictingAppointment: studentMatch,
        ),
      );
    }
  }

  final hasProfessorId = professorId != null && professorId.trim().isNotEmpty;
  final hasValidProfessorName = normProfessor.isNotEmpty &&
      normProfessor != 'nao informado' &&
      normProfessor != 'nao atribuido';

  if (hasProfessorId || hasValidProfessorName) {
    final professorMatch = overlapping.where((a) {
      if (sameClinic(a)) return false; // Professor pode supervisionar múltiplas cadeiras na mesma clínica
      if (hasProfessorId && a.professorId != null && a.professorId == professorId) {
        return true;
      }
      if (hasValidProfessorName && _normalizePerson(a.professorName) == normProfessor) {
        return true;
      }
      return false;
    }).firstOrNull;
    if (professorMatch != null) {
      final displayProf = (professorName != null && professorName.trim().isNotEmpty)
          ? professorName.trim()
          : (professorMatch.professorName?.trim().isNotEmpty == true
              ? professorMatch.professorName!.trim()
              : 'Professor selecionado');
      conflicts.add(
        ScheduleConflict(
          type: ScheduleConflictType.professor,
          message:
              'O professor "$displayProf" já está alocado em ${professorMatch.clinicName ?? "outra clínica"} neste horário.',
          conflictingAppointment: professorMatch,
        ),
      );
    }
  }

  return conflicts;
}

/// Formata uma duração em minutos de forma compacta (ex.: `12min`, `1h 15min`, `2d 3h`).
String formatCompactDurationMinutes(int totalMinutes) {
  final safe = totalMinutes < 0 ? 0 : totalMinutes;
  if (safe < 60) return '${safe}min';
  final hours = safe ~/ 60;
  final mins = safe % 60;
  if (hours < 24) {
    return mins == 0 ? '${hours}h' : '${hours}h ${mins}min';
  }
  final days = hours ~/ 24;
  final remHours = hours % 24;
  return remHours == 0 ? '${days}d' : '${days}d ${remHours}h';
}

/// Métricas de tempo de espera e tempo de atraso do paciente em relação ao horário agendado.
class PatientTimingMetrics {
  /// Minutos que o paciente está aguardando após a chegada.
  final int? waitingMinutes;

  /// Minutos de atraso do paciente em relação ao horário agendado (`> 0` somente quando atrasado).
  final int? patientDelayMinutes;

  const PatientTimingMetrics({
    this.waitingMinutes,
    this.patientDelayMinutes,
  });

  bool get isWaiting => waitingMinutes != null;
  bool get isPatientLate => patientDelayMinutes != null && patientDelayMinutes! > 0;

  String? get waitingLabel =>
      waitingMinutes != null ? '${formatCompactDurationMinutes(waitingMinutes!)} de espera' : null;

  String? get delayLabel =>
      isPatientLate ? '${formatCompactDurationMinutes(patientDelayMinutes!)} de atraso' : null;
}

/// Calcula o tempo de espera na recepção e o atraso do paciente para um agendamento.
///
/// Regras:
/// - **Tempo de espera**: exibido enquanto o paciente está com status `arrived` (desde `arrivalTime` ou `startTime`).
/// - **Atraso do paciente**:
///   - Se o paciente já chegou (`arrivalTime != null`): diferença positiva entre `arrivalTime` e `startTime`.
///   - Se o paciente ainda não chegou (`scheduled` ou `confirmed`): diferença positiva entre `now` e `startTime`.
///   - Se `arrived` sem `arrivalTime` (legado): diferença positiva entre `now` e `startTime`.
///   - Se já iniciado/concluído sem `arrivalTime`: diferença positiva entre `actualStartTime` e `startTime`.
///   - Em status cancelado/falta/ausente: não calcula atraso ao vivo.
PatientTimingMetrics computePatientTimingMetrics(
  Appointment appt, {
  DateTime? now,
}) {
  final refNow = (now ?? DateTime.now()).toLocal();
  final scheduledStart = appt.startTime.toLocal();
  final arrival = appt.arrivalTime?.toLocal();
  final actualStart = appt.actualStartTime?.toLocal();

  int? waitingMinutes;
  if (appt.status == AppointmentStatus.arrived) {
    final waitStart = arrival ?? scheduledStart;
    final diff = refNow.difference(waitStart).inMinutes;
    waitingMinutes = diff < 0 ? 0 : diff;
  }

  int? delayMinutes;
  final isCancelledOrAbsent = appt.status == AppointmentStatus.cancelled ||
      appt.status == AppointmentStatus.noShow ||
      appt.status == AppointmentStatus.missed;

  if (!isCancelledOrAbsent) {
    if (arrival != null) {
      final diff = arrival.difference(scheduledStart).inMinutes;
      if (diff > 0) delayMinutes = diff;
    } else if (appt.status == AppointmentStatus.scheduled ||
        appt.status == AppointmentStatus.confirmed ||
        appt.status == AppointmentStatus.arrived) {
      final diff = refNow.difference(scheduledStart).inMinutes;
      if (diff > 0) delayMinutes = diff;
    } else if (actualStart != null) {
      final diff = actualStart.difference(scheduledStart).inMinutes;
      if (diff > 0) delayMinutes = diff;
    }
  }

  return PatientTimingMetrics(
    waitingMinutes: waitingMinutes,
    patientDelayMinutes: delayMinutes,
  );
}

