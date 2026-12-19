import 'package:promt/core/utils/date_utils.dart';

enum AppointmentStatus {
  scheduled, confirmed, arrived, inProgress, completed, cancelled, noShow, missed;

  /// Valor inteiro correspondente ao enum `AppointmentStatus` no backend C# (1..8).
  int get apiValue => index + 1;

  String get displayName {
    switch (this) {
      case AppointmentStatus.scheduled: return 'Agendado';
      case AppointmentStatus.confirmed: return 'Confirmado';
      case AppointmentStatus.arrived: return 'Chegou';
      case AppointmentStatus.inProgress: return 'Em andamento';
      case AppointmentStatus.completed: return 'Concluído';
      case AppointmentStatus.cancelled: return 'Cancelado';
      case AppointmentStatus.noShow: return 'Falta';
      case AppointmentStatus.missed: return 'Ausente';
    }
  }
}

class Appointment {
  final String id;
  final String patientId;
  final String patientName;
  final int? patientRegistrationOrder;
  final String? patientProntuarioCode;
  final String doctorId;
  final String doctorName;
  final String? studentId;
  final String? studentName;
  final String? professorId;
  final String? professorName;
  final DateTime startTime;
  final DateTime endTime;
  final AppointmentStatus status;
  final String? procedureName;
  final String? notes;
  final String clinicId;
  final String? clinicName;
  final DateTime? arrivalTime;
  final DateTime? actualStartTime;
  final DateTime? actualEndTime;

  const Appointment({
    required this.id,
    required this.patientId,
    required this.patientName,
    this.patientRegistrationOrder,
    this.patientProntuarioCode,
    required this.doctorId,
    required this.doctorName,
    this.studentId,
    this.studentName,
    this.professorId,
    this.professorName,
    required this.startTime,
    required this.endTime,
    required this.status,
    this.procedureName,
    this.notes,
    required this.clinicId,
    this.clinicName,
    this.arrivalTime,
    this.actualStartTime,
    this.actualEndTime,
  });

  Appointment copyWith({
    String? id,
    String? patientId,
    String? patientName,
    int? patientRegistrationOrder,
    String? patientProntuarioCode,
    String? doctorId,
    String? doctorName,
    String? studentId,
    String? studentName,
    String? professorId,
    String? professorName,
    DateTime? startTime,
    DateTime? endTime,
    AppointmentStatus? status,
    String? procedureName,
    String? notes,
    String? clinicId,
    String? clinicName,
    DateTime? arrivalTime,
    DateTime? actualStartTime,
    DateTime? actualEndTime,
  }) {
    return Appointment(
      id: id ?? this.id,
      patientId: patientId ?? this.patientId,
      patientName: patientName ?? this.patientName,
      patientRegistrationOrder: patientRegistrationOrder ?? this.patientRegistrationOrder,
      patientProntuarioCode: patientProntuarioCode ?? this.patientProntuarioCode,
      doctorId: doctorId ?? this.doctorId,
      doctorName: doctorName ?? this.doctorName,
      studentId: studentId ?? this.studentId,
      studentName: studentName ?? this.studentName,
      professorId: professorId ?? this.professorId,
      professorName: professorName ?? this.professorName,
      startTime: startTime ?? this.startTime,
      endTime: endTime ?? this.endTime,
      status: status ?? this.status,
      procedureName: procedureName ?? this.procedureName,
      notes: notes ?? this.notes,
      clinicId: clinicId ?? this.clinicId,
      clinicName: clinicName ?? this.clinicName,
      arrivalTime: arrivalTime ?? this.arrivalTime,
      actualStartTime: actualStartTime ?? this.actualStartTime,
      actualEndTime: actualEndTime ?? this.actualEndTime,
    );
  }

  factory Appointment.fromJson(Map<String, dynamic> json) {
    String getString(List<String> keys) {
      for (final k in keys) {
        final val = json[k];
        if (val != null && val.toString().isNotEmpty) return val.toString();
      }
      return '';
    }

    String nestedString(String parentKey, List<String> childKeys) {
      final parent = json[parentKey];
      if (parent is Map) {
        for (final k in childKeys) {
          final val = parent[k];
          if (val != null && val.toString().isNotEmpty) return val.toString();
        }
      }
      return '';
    }

    AppointmentStatus parseStatus(dynamic v) {
      if (v is num) {
        final idx = v.toInt() >= 1 ? v.toInt() - 1 : v.toInt();
        if (idx >= 0 && idx < AppointmentStatus.values.length) return AppointmentStatus.values[idx];
      }
      final str = v?.toString().trim().toLowerCase() ?? '';
      final parsedInt = int.tryParse(str);
      if (parsedInt != null) {
        final idx = parsedInt >= 1 ? parsedInt - 1 : parsedInt;
        if (idx >= 0 && idx < AppointmentStatus.values.length) return AppointmentStatus.values[idx];
      }
      if (str == 'falta' || str == 'no_show') return AppointmentStatus.noShow;
      if (str == 'ausente') return AppointmentStatus.missed;
      return AppointmentStatus.values.firstWhere(
        (e) => e.name.toLowerCase() == str,
        orElse: () => AppointmentStatus.scheduled,
      );
    }

    var parsedPatientName = getString(['patientName', 'PatientName', 'fullName', 'FullName', 'patient_name']);
    if (parsedPatientName.isEmpty) {
      parsedPatientName = nestedString('patient', ['fullName', 'FullName', 'name', 'Name']);
      if (parsedPatientName.isEmpty) {
        parsedPatientName = nestedString('Patient', ['fullName', 'FullName', 'name', 'Name']);
      }
    }

    var parsedDoctorName = getString(['doctorName', 'DoctorName', 'doctor_name']);
    if (parsedDoctorName.isEmpty) {
      parsedDoctorName = nestedString('doctor', ['name', 'Name']);
      if (parsedDoctorName.isEmpty) {
        parsedDoctorName = nestedString('Doctor', ['name', 'Name']);
      }
    }

    var parsedClinicName = getString(['clinicName', 'ClinicName', 'clinic_name']);
    if (parsedClinicName.isEmpty) {
      parsedClinicName = nestedString('clinic', ['name', 'Name']);
      if (parsedClinicName.isEmpty) {
        parsedClinicName = nestedString('Clinic', ['name', 'Name']);
      }
    }

    final rawOrder = json['patientRegistrationOrder'] ?? json['PatientRegistrationOrder'];
    final parsedOrder = rawOrder is num
        ? rawOrder.toInt()
        : int.tryParse((rawOrder ?? '').toString());
    final parsedCode = getString(['patientProntuarioCode', 'PatientProntuarioCode']);

    final parsedProcedureName = getString(['procedureName', 'ProcedureName']);
    final parsedNotes = getString(['notes', 'Notes', 'observation']);

    return Appointment(
      id: (json['id'] ?? json['Id'])?.toString() ?? '',
      patientId: getString(['patientId', 'PatientId', 'patient_id']),
      patientName: parsedPatientName,
      patientRegistrationOrder: (parsedOrder != null && parsedOrder > 0) ? parsedOrder : null,
      patientProntuarioCode: parsedCode.isEmpty ? null : parsedCode,
      doctorId: getString(['doctorId', 'DoctorId', 'doctor_id']),
      doctorName: parsedDoctorName,
      studentId: (json['studentId'] ?? json['StudentId'])?.toString(),
      studentName: (json['studentName'] ?? json['StudentName'])?.toString(),
      professorId: (json['professorId'] ?? json['ProfessorId'])?.toString(),
      professorName: (json['professorName'] ?? json['ProfessorName'])?.toString(),
      startTime: SafeDateParser.parse(json['startTime'] ?? json['StartTime'] ?? json['start']),
      endTime: SafeDateParser.parse(json['endTime'] ?? json['EndTime'] ?? json['end']),
      status: parseStatus(json['status'] ?? json['Status']),
      procedureName: parsedProcedureName.isEmpty ? null : parsedProcedureName,
      notes: parsedNotes.isEmpty ? null : parsedNotes,
      clinicId: getString(['clinicId', 'ClinicId', 'clinic_id']),
      clinicName: parsedClinicName.isEmpty ? null : parsedClinicName,
      arrivalTime: SafeDateParser.parseNullable(json['arrivalTime'] ?? json['ArrivalTime']),
      actualStartTime: SafeDateParser.parseNullable(json['actualStartTime'] ?? json['ActualStartTime']),
      actualEndTime: SafeDateParser.parseNullable(json['actualEndTime'] ?? json['ActualEndTime']),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'patientId': patientId,
    'patientName': patientName,
    if (patientRegistrationOrder != null) 'patientRegistrationOrder': patientRegistrationOrder,
    if (patientProntuarioCode != null) 'patientProntuarioCode': patientProntuarioCode,
    'doctorId': doctorId,
    'doctorName': doctorName,
    'studentId': studentId,
    'studentName': studentName,
    'professorId': professorId,
    'professorName': professorName,
    'startTime': startTime.toIso8601String(),
    'endTime': endTime.toIso8601String(),
    'status': status.name,
    'procedureName': procedureName,
    'notes': notes,
    'clinicId': clinicId,
    'clinicName': clinicName,
    'arrivalTime': arrivalTime?.toIso8601String(),
    'actualStartTime': actualStartTime?.toIso8601String(),
    'actualEndTime': actualEndTime?.toIso8601String(),
  };
}
