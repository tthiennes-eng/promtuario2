import 'package:promt/core/utils/date_utils.dart';

class Evolution {
  static final RegExp _itemTagRegex = RegExp(r'\s*\[item:([0-9a-fA-F\-]{8,36})\]\s*$');

  /// Anexa uma referência explícita ao [itemId] do Plano de Tratamento sem exigir migração de banco.
  static String tagWithItemId(String description, String itemId) {
    final clean = stripItemTag(description);
    if (itemId.trim().isEmpty) return clean;
    return '$clean [item:${itemId.trim()}]';
  }

  /// Extrai o `TreatmentItem.id` vinculado à descrição da evolução, se houver.
  static String? extractItemId(String description) =>
      _itemTagRegex.firstMatch(description)?.group(1);

  /// Remove a tag técnica `[item:...]` para exibição limpa na interface e PDFs.
  static String stripItemTag(String description) =>
      description.replaceFirst(_itemTagRegex, '').trim();

  final String id;
  final String patientId;
  final String? studentId;
  final String? studentName;
  final String? professorId;
  final String? professorName;
  final String description;
  final bool isSignedByProfessor;
  final DateTime? signedAt;
  final DateTime createdAt;
  final String? clinicId;
  final String? clinicName;
  final String? responsiblePair;

  String? get linkedTreatmentItemId => extractItemId(description);
  String get displayDescription => stripItemTag(description);

  const Evolution({
    required this.id,
    required this.patientId,
    this.studentId,
    this.studentName,
    this.professorId,
    this.professorName,
    required this.description,
    this.isSignedByProfessor = false,
    this.signedAt,
    required this.createdAt,
    this.clinicId,
    this.clinicName,
    this.responsiblePair,
  });

  Evolution copyWith({
    String? id,
    String? patientId,
    String? studentId,
    String? studentName,
    String? professorId,
    String? professorName,
    String? description,
    bool? isSignedByProfessor,
    DateTime? signedAt,
    DateTime? createdAt,
    String? clinicId,
    String? clinicName,
    String? responsiblePair,
  }) {
    return Evolution(
      id: id ?? this.id,
      patientId: patientId ?? this.patientId,
      studentId: studentId ?? this.studentId,
      studentName: studentName ?? this.studentName,
      professorId: professorId ?? this.professorId,
      professorName: professorName ?? this.professorName,
      description: description ?? this.description,
      isSignedByProfessor: isSignedByProfessor ?? this.isSignedByProfessor,
      signedAt: signedAt ?? this.signedAt,
      createdAt: createdAt ?? this.createdAt,
      clinicId: clinicId ?? this.clinicId,
      clinicName: clinicName ?? this.clinicName,
      responsiblePair: responsiblePair ?? this.responsiblePair,
    );
  }

  factory Evolution.fromJson(Map<String, dynamic> json) {
    String getString(List<String> keys) {
      for (final k in keys) {
        final val = json[k];
        if (val != null && val.toString().isNotEmpty) return val.toString();
      }
      return '';
    }

    final rawPair = (json['responsiblePair'] ?? json['ResponsiblePair'])?.toString();
    return Evolution(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      patientId: getString(['patientId', 'PatientId']),
      studentId: (json['studentId'] ?? json['StudentId'])?.toString(),
      studentName: (json['studentName'] ?? json['StudentName'])?.toString(),
      professorId: (json['professorId'] ?? json['ProfessorId'])?.toString(),
      professorName: (json['professorName'] ?? json['ProfessorName'])?.toString(),
      description: (json['description'] ?? json['Description'] ?? '') as String,
      isSignedByProfessor: (json['isSignedByProfessor'] ?? json['IsSignedByProfessor'] ?? false) as bool,
      signedAt: SafeDateParser.parseNullable(json['signedAt'] ?? json['SignedAt']),
      createdAt: SafeDateParser.parse(json['createdAt'] ?? json['CreatedAt']),
      clinicId: (json['clinicId'] ?? json['ClinicId'])?.toString(),
      clinicName: (json['clinicName'] ?? json['ClinicName']) as String?,
      responsiblePair: (rawPair != null && rawPair.trim().isNotEmpty) ? rawPair.trim() : null,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'patientId': patientId,
        'studentId': studentId,
        'studentName': studentName,
        'professorId': professorId,
        'professorName': professorName,
        'description': description,
        'isSignedByProfessor': isSignedByProfessor,
        'signedAt': signedAt?.toIso8601String(),
        'createdAt': createdAt.toIso8601String(),
        'clinicId': clinicId,
        'clinicName': clinicName,
        if (responsiblePair != null) 'responsiblePair': responsiblePair,
      };
}
