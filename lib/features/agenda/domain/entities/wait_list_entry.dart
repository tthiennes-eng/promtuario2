import 'package:promt/core/utils/date_utils.dart';

class WaitListEntry {
  final String id;
  final String patientId;
  final String patientName;
  final String clinicId;
  final String? clinicName;
  final String priority;
  final String specialty;
  final String? observation;
  final DateTime createdAt;
  final int? queueNumber;
  final int? queuePosition;
  final int? patientsAhead;

  const WaitListEntry({
    required this.id,
    required this.patientId,
    required this.patientName,
    required this.clinicId,
    this.clinicName,
    required this.priority,
    required this.specialty,
    this.observation,
    required this.createdAt,
    this.queueNumber,
    this.queuePosition,
    this.patientsAhead,
  });

  /// Lista oficial de especialidades em português exibida nos seletores da fila de espera.
  static const List<String> specialtyOptionsPtBr = [
    'Clínica Integrada',
    'Dentística',
    'Endodontia',
    'Periodontia',
    'Prótese',
    'Cirurgia',
    'Ortodontia',
    'Odontopediatria',
    'Implantodontia',
  ];

  /// Converte nomes de enum em inglês ou códigos numéricos do backend para português.
  static String formatSpecialtyPtBr(String? raw) {
    final trimmed = raw?.trim() ?? '';
    if (trimmed.isEmpty) return 'Clínica Integrada';

    final normalized = trimmed.toLowerCase().replaceAll(RegExp(r'[\s_\-]+'), '');
    return switch (normalized) {
      '1' || 'endodontics' || 'endodontia' => 'Endodontia',
      '2' || 'periodontics' || 'periodontia' => 'Periodontia',
      '3' || 'prosthodontics' || 'protese' || 'prótese' => 'Prótese',
      '4' || 'surgery' || 'cirurgia' => 'Cirurgia',
      '5' || 'orthodontics' || 'ortodontia' => 'Ortodontia',
      '6' || 'pediatricdentistry' || 'odontopediatria' => 'Odontopediatria',
      '7' || 'implantology' || 'implantodontia' => 'Implantodontia',
      '8' || 'integratedclinic' || 'clinicaintegrada' || 'clínicaintegrada' => 'Clínica Integrada',
      '9' || 'restorativedentistry' || 'dentistica' || 'dentística' => 'Dentística',
      'clinicageral' || 'clínicageral' => 'Clínica Geral',
      _ => trimmed,
    };
  }

  /// Especialidade sempre formatada em português para exibição na interface.
  String get displaySpecialty => formatSpecialtyPtBr(specialty);

  /// Formata a senha sequencial de cadastro na lista de espera (ex.: `Senha #001`).
  String? get formattedTicket {
    final n = queueNumber;
    if (n == null || n <= 0) return null;
    return 'Senha #${n.toString().padLeft(3, '0')}';
  }

  /// Quantidade de pacientes na frente na fila da clínica.
  int get effectivePatientsAhead {
    if (patientsAhead != null && patientsAhead! >= 0) return patientsAhead!;
    if (queuePosition != null && queuePosition! > 0) return queuePosition! - 1;
    return 0;
  }

  WaitListEntry copyWith({
    String? id,
    String? patientId,
    String? patientName,
    String? clinicId,
    String? clinicName,
    String? priority,
    String? specialty,
    String? observation,
    DateTime? createdAt,
    int? queueNumber,
    int? queuePosition,
    int? patientsAhead,
  }) {
    return WaitListEntry(
      id: id ?? this.id,
      patientId: patientId ?? this.patientId,
      patientName: patientName ?? this.patientName,
      clinicId: clinicId ?? this.clinicId,
      clinicName: clinicName ?? this.clinicName,
      priority: priority ?? this.priority,
      specialty: specialty ?? this.specialty,
      observation: observation ?? this.observation,
      createdAt: createdAt ?? this.createdAt,
      queueNumber: queueNumber ?? this.queueNumber,
      queuePosition: queuePosition ?? this.queuePosition,
      patientsAhead: patientsAhead ?? this.patientsAhead,
    );
  }

  factory WaitListEntry.fromJson(Map<String, dynamic> json) {
    String getString(List<String> keys) {
      for (final k in keys) {
        final val = json[k];
        if (val != null && val.toString().isNotEmpty) return val.toString();
      }
      return '';
    }

    int? getInt(List<String> keys) {
      for (final k in keys) {
        final val = json[k];
        if (val is num) return val.toInt();
        if (val != null) {
          final parsed = int.tryParse(val.toString());
          if (parsed != null) return parsed;
        }
      }
      return null;
    }

    String patientName = getString(['patientName', 'PatientName', 'fullName', 'FullName']);
    if (patientName.isEmpty && json['patient'] is Map) {
      final p = Map<String, dynamic>.from(json['patient'] as Map);
      patientName = (p['fullName'] ?? p['FullName'] ?? p['name'] ?? '').toString();
    }

    final rawClinicName = getString(['clinicName', 'ClinicName']);
    final rawQueueNumber = getInt(['queueNumber', 'QueueNumber', 'senhaNumero', 'senha_numero']);
    final rawQueuePosition = getInt(['queuePosition', 'QueuePosition', 'position', 'Position']);
    final rawPatientsAhead = getInt(['patientsAhead', 'PatientsAhead']);

    return WaitListEntry(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      patientId: getString(['patientId', 'PatientId', 'patient_id']),
      patientName: patientName.isNotEmpty ? patientName : 'Paciente',
      clinicId: getString(['clinicId', 'ClinicId', 'clinic_id']),
      clinicName: rawClinicName.isNotEmpty ? rawClinicName : null,
      priority: getString(['priority', 'Priority']),
      specialty: getString(['specialty', 'Specialty']),
      observation: (json['observation'] ?? json['Observation'])?.toString(),
      createdAt: SafeDateParser.parse(json['createdAt'] ?? json['CreatedAt']),
      queueNumber: (rawQueueNumber != null && rawQueueNumber > 0) ? rawQueueNumber : null,
      queuePosition: (rawQueuePosition != null && rawQueuePosition > 0) ? rawQueuePosition : null,
      patientsAhead: (rawPatientsAhead != null && rawPatientsAhead >= 0) ? rawPatientsAhead : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'patientId': patientId,
    'patientName': patientName,
    'clinicId': clinicId,
    if (clinicName != null && clinicName!.isNotEmpty) 'clinicName': clinicName,
    'priority': priority,
    'specialty': specialty,
    'observation': observation,
    'createdAt': createdAt.toIso8601String(),
    if (queueNumber != null && queueNumber! > 0) 'queueNumber': queueNumber,
  };
}

/// Sugestão ranqueada da fila de espera para encaixe automático após cancelamento ou falta.
class WaitListSuggestion {
  final String id;
  final String patientId;
  final String patientName;
  final String? patientPhone;
  final String clinicId;
  final String specialty;
  final String priority;
  final String? observation;
  final DateTime createdAt;
  final int waitDays;
  final int compatibilityScore;
  final String compatibilityReason;

  String get displaySpecialty => WaitListEntry.formatSpecialtyPtBr(specialty);

  const WaitListSuggestion({
    required this.id,
    required this.patientId,
    required this.patientName,
    this.patientPhone,
    required this.clinicId,
    required this.specialty,
    required this.priority,
    this.observation,
    required this.createdAt,
    required this.waitDays,
    required this.compatibilityScore,
    required this.compatibilityReason,
  });

  factory WaitListSuggestion.fromJson(Map<String, dynamic> json) {
    return WaitListSuggestion(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      patientId: (json['patientId'] ?? json['PatientId'] ?? '').toString(),
      patientName: (json['patientName'] ?? json['PatientName'] ?? 'Paciente').toString(),
      patientPhone: (json['patientPhone'] ?? json['PatientPhone'])?.toString(),
      clinicId: (json['clinicId'] ?? json['ClinicId'] ?? '').toString(),
      specialty: (json['specialty'] ?? json['Specialty'] ?? '').toString(),
      priority: (json['priority'] ?? json['Priority'] ?? 'Normal').toString(),
      observation: (json['observation'] ?? json['Observation'])?.toString(),
      createdAt: SafeDateParser.parse(json['createdAt'] ?? json['CreatedAt']),
      waitDays: (json['waitDays'] as num?)?.toInt() ?? 0,
      compatibilityScore: (json['compatibilityScore'] as num?)?.toInt() ?? 0,
      compatibilityReason: (json['compatibilityReason'] ?? '').toString(),
    );
  }
}
