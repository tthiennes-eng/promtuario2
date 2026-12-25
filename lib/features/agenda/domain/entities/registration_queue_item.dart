import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';

/// Representa um paciente na fila de Ordem de Cadastro exibida na Agenda,
/// com atualização automática assim que o procedimento/atendimento é realizado.
class RegistrationQueueItem {
  final String patientId;
  final String patientName;
  final String prontuarioCode;
  final int registrationOrder;
  final DateTime registeredAt;
  final bool isProcedureCompleted;
  final int pendingProceduresCount;
  final int completedProceduresCount;
  final int totalProceduresCount;
  final bool hasActiveAppointment;
  final String? nextAppointmentId;
  final DateTime? nextAppointmentStart;
  final String? nextAppointmentClinicId;
  final String? nextAppointmentClinicName;
  final AppointmentStatus? nextAppointmentStatus;
  final String? nextAppointmentProcedure;
  final String? nextAppointmentStudentId;
  final String? nextAppointmentStudentName;
  final String? nextAppointmentProfessorName;
  final DateTime? lastCompletedAt;
  final String? lastCompletedProcedure;

  const RegistrationQueueItem({
    required this.patientId,
    required this.patientName,
    required this.prontuarioCode,
    required this.registrationOrder,
    required this.registeredAt,
    required this.isProcedureCompleted,
    this.pendingProceduresCount = 0,
    this.completedProceduresCount = 0,
    this.totalProceduresCount = 0,
    this.hasActiveAppointment = false,
    this.nextAppointmentId,
    this.nextAppointmentStart,
    this.nextAppointmentClinicId,
    this.nextAppointmentClinicName,
    this.nextAppointmentStatus,
    this.nextAppointmentProcedure,
    this.nextAppointmentStudentId,
    this.nextAppointmentStudentName,
    this.nextAppointmentProfessorName,
    this.lastCompletedAt,
    this.lastCompletedProcedure,
  });

  static AppointmentStatus? _parseStatus(dynamic raw) {
    if (raw == null) return null;
    final str = raw.toString().trim().toLowerCase();
    if (str.isEmpty) return null;
    if (raw is num) {
      final idx = raw.toInt() >= 1 ? raw.toInt() - 1 : raw.toInt();
      if (idx >= 0 && idx < AppointmentStatus.values.length) {
        return AppointmentStatus.values[idx];
      }
    }
    final numVal = int.tryParse(str);
    if (numVal != null) {
      final idx = numVal >= 1 ? numVal - 1 : numVal;
      if (idx >= 0 && idx < AppointmentStatus.values.length) {
        return AppointmentStatus.values[idx];
      }
    }
    for (final s in AppointmentStatus.values) {
      if (s.name.toLowerCase() == str) return s;
    }
    return null;
  }

  factory RegistrationQueueItem.fromJson(Map<String, dynamic> json) {
    String? optStr(List<String> keys) {
      for (final k in keys) {
        final v = json[k];
        if (v != null && v.toString().trim().isNotEmpty) {
          return v.toString().trim();
        }
      }
      return null;
    }

    int parseInt(List<String> keys, [int fallback = 0]) {
      for (final k in keys) {
        final v = json[k];
        if (v is num) return v.toInt();
        final parsed = int.tryParse((v ?? '').toString());
        if (parsed != null) return parsed;
      }
      return fallback;
    }

    return RegistrationQueueItem(
      patientId: optStr(['patientId', 'PatientId']) ?? '',
      patientName: optStr(['patientName', 'PatientName']) ?? 'Paciente',
      prontuarioCode: optStr(['prontuarioCode', 'ProntuarioCode']) ?? '',
      registrationOrder: parseInt(['registrationOrder', 'RegistrationOrder'], 1),
      registeredAt: SafeDateParser.parse(json['registeredAt'] ?? json['RegisteredAt']),
      isProcedureCompleted:
          (json['isProcedureCompleted'] ?? json['IsProcedureCompleted'] ?? false) == true,
      pendingProceduresCount:
          parseInt(['pendingProceduresCount', 'PendingProceduresCount']),
      completedProceduresCount:
          parseInt(['completedProceduresCount', 'CompletedProceduresCount']),
      totalProceduresCount:
          parseInt(['totalProceduresCount', 'TotalProceduresCount']),
      hasActiveAppointment:
          (json['hasActiveAppointment'] ?? json['HasActiveAppointment'] ?? false) == true,
      nextAppointmentId: optStr(['nextAppointmentId', 'NextAppointmentId']),
      nextAppointmentStart: SafeDateParser.parseNullable(
        json['nextAppointmentStart'] ?? json['NextAppointmentStart'],
      ),
      nextAppointmentClinicId:
          optStr(['nextAppointmentClinicId', 'NextAppointmentClinicId']),
      nextAppointmentClinicName:
          optStr(['nextAppointmentClinicName', 'NextAppointmentClinicName']),
      nextAppointmentStatus:
          _parseStatus(json['nextAppointmentStatus'] ?? json['NextAppointmentStatus']),
      nextAppointmentProcedure:
          optStr(['nextAppointmentProcedure', 'NextAppointmentProcedure']),
      nextAppointmentStudentId:
          optStr(['nextAppointmentStudentId', 'NextAppointmentStudentId']),
      nextAppointmentStudentName:
          optStr(['nextAppointmentStudentName', 'NextAppointmentStudentName']),
      nextAppointmentProfessorName:
          optStr(['nextAppointmentProfessorName', 'NextAppointmentProfessorName']),
      lastCompletedAt: SafeDateParser.parseNullable(
        json['lastCompletedAt'] ?? json['LastCompletedAt'],
      ),
      lastCompletedProcedure:
          optStr(['lastCompletedProcedure', 'LastCompletedProcedure']),
    );
  }
}
