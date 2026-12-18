import 'package:promt/core/utils/date_utils.dart';

class PatientChangeLog {
  final String id;
  final String patientId;
  final String userId;
  final String userName;
  final String? responsiblePair;
  final DateTime timestamp;
  final String changesJson;

  const PatientChangeLog({
    required this.id,
    required this.patientId,
    required this.userId,
    required this.userName,
    this.responsiblePair,
    required this.timestamp,
    required this.changesJson,
  });

  PatientChangeLog copyWith({
    String? id,
    String? patientId,
    String? userId,
    String? userName,
    String? responsiblePair,
    DateTime? timestamp,
    String? changesJson,
  }) {
    return PatientChangeLog(
      id: id ?? this.id,
      patientId: patientId ?? this.patientId,
      userId: userId ?? this.userId,
      userName: userName ?? this.userName,
      responsiblePair: responsiblePair ?? this.responsiblePair,
      timestamp: timestamp ?? this.timestamp,
      changesJson: changesJson ?? this.changesJson,
    );
  }

  factory PatientChangeLog.fromJson(Map<String, dynamic> json) {
    String getString(List<String> keys) {
      for (final k in keys) {
        final val = json[k];
        if (val != null && val.toString().isNotEmpty) return val.toString();
      }
      return '';
    }

    final rawPair = getString(['responsiblePair', 'ResponsiblePair', 'dupla_responsavel']);
    return PatientChangeLog(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      patientId: getString(['patientId', 'PatientId', 'patient_id']),
      userId: getString(['userId', 'UserId', 'user_id']),
      userName: getString(['userName', 'UserName', 'user_name']),
      responsiblePair: rawPair.isEmpty ? null : rawPair,
      timestamp: SafeDateParser.parse(json['timestamp'] ?? json['Timestamp']),
      changesJson: getString(['changesJson', 'ChangesJson', 'changes']),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'patientId': patientId,
    'userId': userId,
    'userName': userName,
    if (responsiblePair != null) 'responsiblePair': responsiblePair,
    'timestamp': timestamp.toIso8601String(),
    'changesJson': changesJson,
  };
}
