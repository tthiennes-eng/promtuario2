// Entidades de domínio da Gestão Acadêmica (Semestres Letivos, Duplas/Turmas e Metas de Produção).
import 'package:promt/core/utils/date_utils.dart';

class AcademicSemester {
  final String id;
  final String name;
  final DateTime startDate;
  final DateTime endDate;
  final bool isActive;

  const AcademicSemester({
    required this.id,
    required this.name,
    required this.startDate,
    required this.endDate,
    required this.isActive,
  });

  factory AcademicSemester.fromJson(Map<String, dynamic> json) {
    return AcademicSemester(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      name: (json['name'] ?? json['Name'] ?? '').toString(),
      startDate: SafeDateParser.parseDateOnly(json['startDate'] ?? json['StartDate']),
      endDate: SafeDateParser.parseDateOnly(json['endDate'] ?? json['EndDate']),
      isActive: (json['isActive'] ?? json['IsActive']) == true,
    );
  }
}

class StudentPair {
  final String id;
  final String semesterId;
  final String semesterName;
  final String clinicId;
  final String clinicName;
  final String classGroup;
  final String studentAId;
  final String studentAName;
  final String? studentBId;
  final String? studentBName;
  final String displayName;
  final bool isActive;

  const StudentPair({
    required this.id,
    required this.semesterId,
    required this.semesterName,
    required this.clinicId,
    required this.clinicName,
    required this.classGroup,
    required this.studentAId,
    required this.studentAName,
    this.studentBId,
    this.studentBName,
    required this.displayName,
    this.isActive = true,
  });

  factory StudentPair.fromJson(Map<String, dynamic> json) {
    return StudentPair(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      semesterId: (json['semesterId'] ?? json['SemesterId'] ?? '').toString(),
      semesterName: (json['semesterName'] ?? json['SemesterName'] ?? '').toString(),
      clinicId: (json['clinicId'] ?? json['ClinicId'] ?? '').toString(),
      clinicName: (json['clinicName'] ?? json['ClinicName'] ?? '').toString(),
      classGroup: (json['classGroup'] ?? json['ClassGroup'] ?? 'Turma Única').toString(),
      studentAId: (json['studentAId'] ?? json['StudentAId'] ?? '').toString(),
      studentAName: (json['studentAName'] ?? json['StudentAName'] ?? '').toString(),
      studentBId: (json['studentBId'] ?? json['StudentBId'])?.toString(),
      studentBName: (json['studentBName'] ?? json['StudentBName'])?.toString(),
      displayName: (json['displayName'] ?? json['DisplayName'] ?? '').toString(),
      isActive: (json['isActive'] ?? json['IsActive']) != false,
    );
  }

  bool get isFormalPair => studentBId != null && studentBId!.isNotEmpty;
}

class AcademicGoal {
  final String id;
  final String semesterId;
  final String semesterName;
  final String clinicId;
  final String clinicName;
  final String? studentId;
  final String? studentName;
  final String procedureName;
  final int requiredCount;
  final String? description;

  const AcademicGoal({
    required this.id,
    required this.semesterId,
    required this.semesterName,
    required this.clinicId,
    required this.clinicName,
    this.studentId,
    this.studentName,
    required this.procedureName,
    required this.requiredCount,
    this.description,
  });

  factory AcademicGoal.fromJson(Map<String, dynamic> json) {
    final rawReq = json['requiredCount'] ?? json['RequiredCount'] ?? 1;
    final rawStudentId = (json['studentId'] ?? json['StudentId'])?.toString();
    final rawStudentName = (json['studentName'] ?? json['StudentName'])?.toString();
    return AcademicGoal(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      semesterId: (json['semesterId'] ?? json['SemesterId'] ?? '').toString(),
      semesterName: (json['semesterName'] ?? json['SemesterName'] ?? '').toString(),
      clinicId: (json['clinicId'] ?? json['ClinicId'] ?? '').toString(),
      clinicName: (json['clinicName'] ?? json['ClinicName'] ?? '').toString(),
      studentId: (rawStudentId != null && rawStudentId.isNotEmpty) ? rawStudentId : null,
      studentName: (rawStudentName != null && rawStudentName.isNotEmpty) ? rawStudentName : null,
      procedureName: (json['procedureName'] ?? json['ProcedureName'] ?? '').toString(),
      requiredCount: rawReq is int ? rawReq : int.tryParse(rawReq.toString()) ?? 1,
      description: (json['description'] ?? json['Description'])?.toString(),
    );
  }
}

class AcademicGoalItemProgress {
  final String goalId;
  final String procedureName;
  final String? description;
  final String? studentId;
  final bool isIndividual;
  final int requiredCount;
  final int completedCount;
  final double percent;
  final bool isMet;

  const AcademicGoalItemProgress({
    required this.goalId,
    required this.procedureName,
    this.description,
    this.studentId,
    this.isIndividual = false,
    required this.requiredCount,
    required this.completedCount,
    required this.percent,
    required this.isMet,
  });

  factory AcademicGoalItemProgress.fromJson(Map<String, dynamic> json) {
    final rawReq = json['requiredCount'] ?? 1;
    final rawComp = json['completedCount'] ?? 0;
    final rawPct = json['percent'] ?? 0;
    final rawStudentId = (json['studentId'] ?? json['StudentId'])?.toString();
    return AcademicGoalItemProgress(
      goalId: (json['goalId'] ?? '').toString(),
      procedureName: (json['procedureName'] ?? '').toString(),
      description: json['description']?.toString(),
      studentId: (rawStudentId != null && rawStudentId.isNotEmpty) ? rawStudentId : null,
      isIndividual: json['isIndividual'] == true || (rawStudentId != null && rawStudentId.isNotEmpty),
      requiredCount: rawReq is int ? rawReq : int.tryParse(rawReq.toString()) ?? 1,
      completedCount: rawComp is int ? rawComp : int.tryParse(rawComp.toString()) ?? 0,
      percent: rawPct is num ? rawPct.toDouble() : double.tryParse(rawPct.toString()) ?? 0.0,
      isMet: json['isMet'] == true,
    );
  }
}

class StudentPairProgress {
  final String pairId;
  final String displayName;
  final String classGroup;
  final String clinicId;
  final String clinicName;
  final String studentAId;
  final String studentAName;
  final int? studentAAttendancesTotal;
  final String? studentBId;
  final String? studentBName;
  final int? studentBAttendancesTotal;
  final double overallPercent;
  final int goalsMet;
  final int totalGoals;
  final int? attendancesTotal;
  final int validatedProceduresTotal;
  final List<AcademicGoalItemProgress> items;
  final List<StudentCompletedProcedure> completedProcedures;

  const StudentPairProgress({
    required this.pairId,
    required this.displayName,
    required this.classGroup,
    required this.clinicId,
    required this.clinicName,
    this.studentAId = '',
    this.studentAName = '',
    this.studentAAttendancesTotal,
    this.studentBId,
    this.studentBName,
    this.studentBAttendancesTotal,
    required this.overallPercent,
    required this.goalsMet,
    required this.totalGoals,
    this.attendancesTotal,
    required this.validatedProceduresTotal,
    required this.items,
    this.completedProcedures = const [],
  });

  bool get isFormalPair =>
      (studentBId != null && studentBId!.trim().isNotEmpty) ||
      (studentAId.trim().isEmpty && displayName.contains('/'));

  factory StudentPairProgress.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] is List ? json['items'] as List : const [];
    final rawCompleted = json['completedProcedures'] is List ? json['completedProcedures'] as List : const [];
    final rawPct = json['overallPercent'] ?? 0;
    final rawBId = (json['studentBId'] ?? json['StudentBId'])?.toString().trim();
    final rawBName = (json['studentBName'] ?? json['StudentBName'])?.toString().trim();
    return StudentPairProgress(
      pairId: (json['pairId'] ?? '').toString(),
      displayName: (json['displayName'] ?? '').toString(),
      classGroup: (json['classGroup'] ?? '').toString(),
      clinicId: (json['clinicId'] ?? '').toString(),
      clinicName: (json['clinicName'] ?? '').toString(),
      studentAId: (json['studentAId'] ?? json['StudentAId'] ?? '').toString(),
      studentAName: (json['studentAName'] ?? json['StudentAName'] ?? '').toString(),
      studentAAttendancesTotal: (json['studentAAttendancesTotal'] as num?)?.toInt(),
      studentBId: (rawBId != null && rawBId.isNotEmpty) ? rawBId : null,
      studentBName: (rawBName != null && rawBName.isNotEmpty) ? rawBName : null,
      studentBAttendancesTotal: (json['studentBAttendancesTotal'] as num?)?.toInt(),
      overallPercent: rawPct is num ? rawPct.toDouble() : double.tryParse(rawPct.toString()) ?? 0.0,
      goalsMet: (json['goalsMet'] as num?)?.toInt() ?? 0,
      totalGoals: (json['totalGoals'] as num?)?.toInt() ?? 0,
      attendancesTotal: (json['attendancesTotal'] as num?)?.toInt(),
      validatedProceduresTotal: (json['validatedProceduresTotal'] as num?)?.toInt() ?? 0,
      items: rawItems
          .whereType<Map>()
          .map((m) => AcademicGoalItemProgress.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      completedProcedures: rawCompleted
          .whereType<Map>()
          .map((m) => StudentCompletedProcedure.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
    );
  }
}

class StudentCompletedProcedure {
  final String itemId;
  final String? patientId;
  final String procedureName;
  final int? toothNumber;
  final String observation;
  final String description;
  final String? patientName;
  final String? signedByProfessorName;
  final String? performedByStudentId;
  final String? performedByStudentName;
  final String? responsiblePair;
  final bool isSharedFromPair;
  final DateTime? signedAt;
  final DateTime? performedAt;

  const StudentCompletedProcedure({
    required this.itemId,
    this.patientId,
    required this.procedureName,
    this.toothNumber,
    this.observation = '',
    required this.description,
    this.patientName,
    this.signedByProfessorName,
    this.performedByStudentId,
    this.performedByStudentName,
    this.responsiblePair,
    this.isSharedFromPair = false,
    this.signedAt,
    this.performedAt,
  });

  String get effectiveObservation {
    final obs = observation.trim();
    if (obs.isNotEmpty) return obs;
    return description.trim();
  }

  factory StudentCompletedProcedure.fromJson(Map<String, dynamic> json) {
    final rawTooth = json['toothNumber'] ?? json['ToothNumber'];
    final parsedTooth = rawTooth is int ? rawTooth : int.tryParse(rawTooth?.toString() ?? '');
    final rawPatientId = (json['patientId'] ?? json['PatientId'])?.toString();
    final rawPatient = (json['patientName'] ?? json['PatientName'])?.toString();
    final rawProf = (json['signedByProfessorName'] ?? json['SignedByProfessorName'])?.toString();
    final rawById = (json['performedByStudentId'] ?? json['PerformedByStudentId'])?.toString();
    final rawByName = (json['performedByStudentName'] ?? json['PerformedByStudentName'])?.toString();
    final rawPair = (json['responsiblePair'] ?? json['ResponsiblePair'])?.toString();
    final rawSignedAt = (json['signedAt'] ?? json['SignedAt'])?.toString();
    final rawPerformedAt = (json['performedAt'] ?? json['PerformedAt'])?.toString();
    final rawDesc = (json['description'] ?? json['Description'] ?? '').toString();
    final rawObs = (json['observation'] ?? json['Observation'])?.toString() ?? '';
    return StudentCompletedProcedure(
      itemId: (json['itemId'] ?? json['ItemId'] ?? '').toString(),
      patientId: (rawPatientId != null && rawPatientId.trim().isNotEmpty) ? rawPatientId.trim() : null,
      procedureName: (json['procedureName'] ?? json['ProcedureName'] ?? '').toString(),
      toothNumber: parsedTooth,
      observation: rawObs.trim().isNotEmpty ? rawObs.trim() : rawDesc.trim(),
      description: rawDesc,
      patientName: (rawPatient != null && rawPatient.trim().isNotEmpty) ? rawPatient.trim() : null,
      signedByProfessorName: (rawProf != null && rawProf.trim().isNotEmpty) ? rawProf.trim() : null,
      performedByStudentId: (rawById != null && rawById.trim().isNotEmpty) ? rawById.trim() : null,
      performedByStudentName: (rawByName != null && rawByName.trim().isNotEmpty) ? rawByName.trim() : null,
      responsiblePair: (rawPair != null && rawPair.trim().isNotEmpty) ? rawPair.trim() : null,
      isSharedFromPair: (json['isSharedFromPair'] ?? json['IsSharedFromPair']) == true,
      signedAt: rawSignedAt != null ? DateTime.tryParse(rawSignedAt)?.toLocal() : null,
      performedAt: rawPerformedAt != null ? DateTime.tryParse(rawPerformedAt)?.toLocal() : null,
    );
  }
}

class StudentGoalProgress {
  final String studentId;
  final String studentName;
  final String clinicId;
  final String clinicName;
  final String classGroup;
  final String? pairDisplayName;
  final String? partnerName;
  final double overallPercent;
  final int goalsMet;
  final int totalGoals;
  final int? attendancesTotal;
  final int validatedProceduresTotal;
  final List<AcademicGoalItemProgress> items;
  final List<StudentCompletedProcedure> completedProcedures;

  const StudentGoalProgress({
    required this.studentId,
    required this.studentName,
    required this.clinicId,
    required this.clinicName,
    required this.classGroup,
    this.pairDisplayName,
    this.partnerName,
    required this.overallPercent,
    required this.goalsMet,
    required this.totalGoals,
    this.attendancesTotal,
    required this.validatedProceduresTotal,
    required this.items,
    this.completedProcedures = const [],
  });

  bool get isInPair => pairDisplayName != null && pairDisplayName!.trim().isNotEmpty;

  /// Conta 1 atendimento por paciente por dia de atendimento (horário local).
  int get effectiveAttendancesTotal {
    if (attendancesTotal != null) return attendancesTotal!;
    if (completedProcedures.isEmpty) return validatedProceduresTotal;
    final seen = <String>{};
    for (final proc in completedProcedures) {
      final patientKey = (proc.patientId != null && proc.patientId!.trim().isNotEmpty)
          ? proc.patientId!.trim().toLowerCase()
          : (proc.patientName != null && proc.patientName!.trim().isNotEmpty)
              ? proc.patientName!.trim().toLowerCase()
              : proc.itemId;
      final dt = proc.performedAt ?? proc.signedAt;
      final dayKey = dt != null
          ? '${dt.year.toString().padLeft(4, '0')}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}'
          : 'sem-data';
      seen.add('$patientKey|$dayKey');
    }
    return seen.length;
  }

  factory StudentGoalProgress.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] is List ? json['items'] as List : const [];
    final rawCompleted = json['completedProcedures'] is List ? json['completedProcedures'] as List : const [];
    final rawPct = json['overallPercent'] ?? 0;
    final rawPair = (json['pairDisplayName'] ?? json['PairDisplayName'])?.toString();
    final rawPartner = (json['partnerName'] ?? json['PartnerName'])?.toString();
    return StudentGoalProgress(
      studentId: (json['studentId'] ?? '').toString(),
      studentName: (json['studentName'] ?? '').toString(),
      clinicId: (json['clinicId'] ?? '').toString(),
      clinicName: (json['clinicName'] ?? '').toString(),
      classGroup: (json['classGroup'] ?? '').toString(),
      pairDisplayName: (rawPair != null && rawPair.isNotEmpty) ? rawPair : null,
      partnerName: (rawPartner != null && rawPartner.isNotEmpty) ? rawPartner : null,
      overallPercent: rawPct is num ? rawPct.toDouble() : double.tryParse(rawPct.toString()) ?? 0.0,
      goalsMet: (json['goalsMet'] as num?)?.toInt() ?? 0,
      totalGoals: (json['totalGoals'] as num?)?.toInt() ?? 0,
      attendancesTotal: (json['attendancesTotal'] as num?)?.toInt(),
      validatedProceduresTotal: (json['validatedProceduresTotal'] as num?)?.toInt() ?? 0,
      items: rawItems
          .whereType<Map>()
          .map((m) => AcademicGoalItemProgress.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      completedProcedures: rawCompleted
          .whereType<Map>()
          .map((m) => StudentCompletedProcedure.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
    );
  }
}

class AcademicProgressSummary {
  final AcademicSemester? semester;
  final List<AcademicGoal> goals;
  final List<StudentPairProgress> pairProgress;
  final List<StudentGoalProgress> studentProgress;

  const AcademicProgressSummary({
    required this.semester,
    required this.goals,
    required this.pairProgress,
    this.studentProgress = const [],
  });

  factory AcademicProgressSummary.fromJson(Map<String, dynamic> json) {
    final rawSem = json['semester'];
    final rawGoals = json['goals'] is List ? json['goals'] as List : const [];
    final rawRows = json['pairProgress'] is List ? json['pairProgress'] as List : const [];
    final rawStudentRows = json['studentProgress'] is List ? json['studentProgress'] as List : const [];
    return AcademicProgressSummary(
      semester: rawSem is Map
          ? AcademicSemester.fromJson(Map<String, dynamic>.from(rawSem))
          : null,
      goals: rawGoals
          .whereType<Map>()
          .map((m) => AcademicGoal.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      pairProgress: rawRows
          .whereType<Map>()
          .map((m) => StudentPairProgress.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
      studentProgress: rawStudentRows
          .whereType<Map>()
          .map((m) => StudentGoalProgress.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
    );
  }
}
