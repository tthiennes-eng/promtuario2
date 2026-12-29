/// Entidades de domínio da Gestão Acadêmica (Semestres Letivos, Duplas/Turmas e Metas de Produção).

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
      startDate: DateTime.tryParse((json['startDate'] ?? json['StartDate'] ?? '').toString()) ?? DateTime.now(),
      endDate: DateTime.tryParse((json['endDate'] ?? json['EndDate'] ?? '').toString()) ?? DateTime.now(),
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
}

class AcademicGoal {
  final String id;
  final String semesterId;
  final String semesterName;
  final String clinicId;
  final String clinicName;
  final String procedureName;
  final int requiredCount;
  final String? description;

  const AcademicGoal({
    required this.id,
    required this.semesterId,
    required this.semesterName,
    required this.clinicId,
    required this.clinicName,
    required this.procedureName,
    required this.requiredCount,
    this.description,
  });

  factory AcademicGoal.fromJson(Map<String, dynamic> json) {
    final rawReq = json['requiredCount'] ?? json['RequiredCount'] ?? 1;
    return AcademicGoal(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      semesterId: (json['semesterId'] ?? json['SemesterId'] ?? '').toString(),
      semesterName: (json['semesterName'] ?? json['SemesterName'] ?? '').toString(),
      clinicId: (json['clinicId'] ?? json['ClinicId'] ?? '').toString(),
      clinicName: (json['clinicName'] ?? json['ClinicName'] ?? '').toString(),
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
  final int requiredCount;
  final int completedCount;
  final double percent;
  final bool isMet;

  const AcademicGoalItemProgress({
    required this.goalId,
    required this.procedureName,
    this.description,
    required this.requiredCount,
    required this.completedCount,
    required this.percent,
    required this.isMet,
  });

  factory AcademicGoalItemProgress.fromJson(Map<String, dynamic> json) {
    final rawReq = json['requiredCount'] ?? 1;
    final rawComp = json['completedCount'] ?? 0;
    final rawPct = json['percent'] ?? 0;
    return AcademicGoalItemProgress(
      goalId: (json['goalId'] ?? '').toString(),
      procedureName: (json['procedureName'] ?? '').toString(),
      description: json['description']?.toString(),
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
  final double overallPercent;
  final int goalsMet;
  final int totalGoals;
  final int validatedProceduresTotal;
  final List<AcademicGoalItemProgress> items;

  const StudentPairProgress({
    required this.pairId,
    required this.displayName,
    required this.classGroup,
    required this.clinicId,
    required this.clinicName,
    required this.overallPercent,
    required this.goalsMet,
    required this.totalGoals,
    required this.validatedProceduresTotal,
    required this.items,
  });

  factory StudentPairProgress.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] is List ? json['items'] as List : const [];
    final rawPct = json['overallPercent'] ?? 0;
    return StudentPairProgress(
      pairId: (json['pairId'] ?? '').toString(),
      displayName: (json['displayName'] ?? '').toString(),
      classGroup: (json['classGroup'] ?? '').toString(),
      clinicId: (json['clinicId'] ?? '').toString(),
      clinicName: (json['clinicName'] ?? '').toString(),
      overallPercent: rawPct is num ? rawPct.toDouble() : double.tryParse(rawPct.toString()) ?? 0.0,
      goalsMet: (json['goalsMet'] as num?)?.toInt() ?? 0,
      totalGoals: (json['totalGoals'] as num?)?.toInt() ?? 0,
      validatedProceduresTotal: (json['validatedProceduresTotal'] as num?)?.toInt() ?? 0,
      items: rawItems
          .whereType<Map>()
          .map((m) => AcademicGoalItemProgress.fromJson(Map<String, dynamic>.from(m)))
          .toList(),
    );
  }
}

class AcademicProgressSummary {
  final AcademicSemester? semester;
  final List<AcademicGoal> goals;
  final List<StudentPairProgress> pairProgress;

  const AcademicProgressSummary({
    required this.semester,
    required this.goals,
    required this.pairProgress,
  });

  factory AcademicProgressSummary.fromJson(Map<String, dynamic> json) {
    final rawSem = json['semester'];
    final rawGoals = json['goals'] is List ? json['goals'] as List : const [];
    final rawRows = json['pairProgress'] is List ? json['pairProgress'] as List : const [];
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
    );
  }
}
