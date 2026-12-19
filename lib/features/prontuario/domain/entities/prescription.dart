import 'package:promt/core/utils/date_utils.dart';

String _safeStr(dynamic v, [String fallback = '']) {
  if (v == null) return fallback;
  return v.toString();
}

String? _safeNullableStr(dynamic v) {
  if (v == null) return null;
  final s = v.toString();
  return s.isEmpty ? null : s;
}

int _safeInt(dynamic v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  if (v != null) return int.tryParse(v.toString().trim()) ?? fallback;
  return fallback;
}

class PrescriptionItem {
  final String medicineName;
  final String dosage;
  final String instructions;

  const PrescriptionItem({
    required this.medicineName,
    required this.dosage,
    required this.instructions,
  });

  factory PrescriptionItem.fromJson(Map<String, dynamic> json) {
    return PrescriptionItem(
      medicineName: _safeStr(json['medicineName'] ?? json['MedicineName']),
      dosage: _safeStr(json['dosage'] ?? json['Dosage']),
      instructions: _safeStr(json['instructions'] ?? json['Instructions']),
    );
  }

  Map<String, dynamic> toJson() => {
        'medicineName': medicineName,
        'dosage': dosage,
        'instructions': instructions,
      };
}

class Prescription {
  final String id;
  final String patientId;
  final String clinicId;
  final List<PrescriptionItem> items;
  final String doctorId;
  final String doctorName;
  final String? observations;
  final DateTime createdAt;

  Prescription({
    required this.id,
    required this.patientId,
    required this.clinicId,
    required this.items,
    required this.doctorId,
    required this.doctorName,
    this.observations,
    DateTime? date,
  }) : createdAt = date ?? DateTime.now();

  factory Prescription.fromJson(Map<String, dynamic> json) {
    final rawItems = json['items'] ?? json['Items'];
    final parsedItems = rawItems is List
        ? rawItems
            .whereType<Map>()
            .map((e) => PrescriptionItem.fromJson(Map<String, dynamic>.from(e)))
            .toList()
        : const <PrescriptionItem>[];
    return Prescription(
      id: _safeStr(json['id'] ?? json['Id']),
      patientId: _safeStr(json['patientId'] ?? json['PatientId']),
      clinicId: _safeStr(json['clinicId'] ?? json['ClinicId']),
      items: parsedItems,
      doctorId: _safeStr(json['doctorId'] ?? json['DoctorId']),
      doctorName: _safeStr(json['doctorName'] ?? json['DoctorName']),
      observations: _safeNullableStr(json['observations'] ?? json['Observations']),
      date: SafeDateParser.parse(
        json['date'] ?? json['Date'] ?? json['createdAt'] ?? json['CreatedAt'],
      ).toLocal(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'patientId': patientId,
        'clinicId': clinicId,
        'items': items.map((e) => e.toJson()).toList(),
        'doctorId': doctorId,
        'doctorName': doctorName,
        'observations': observations,
        'date': createdAt.toIso8601String(),
      };
}

class MedicalCertificate {
  final String id;
  final String patientId;
  final String content;
  final int daysOfRest;
  final String doctorId;
  final String doctorName;
  final String? cid;
  final DateTime createdAt;

  MedicalCertificate({
    required this.id,
    required this.patientId,
    required this.content,
    required this.daysOfRest,
    required this.doctorId,
    required this.doctorName,
    this.cid,
    DateTime? date,
  }) : createdAt = date ?? DateTime.now();

  factory MedicalCertificate.fromJson(Map<String, dynamic> json) {
    return MedicalCertificate(
      id: _safeStr(json['id'] ?? json['Id']),
      patientId: _safeStr(json['patientId'] ?? json['PatientId']),
      content: _safeStr(json['content'] ?? json['Content']),
      daysOfRest: _safeInt(json['daysOfRest'] ?? json['DaysOfRest']),
      doctorId: _safeStr(json['doctorId'] ?? json['DoctorId']),
      doctorName: _safeStr(json['doctorName'] ?? json['DoctorName']),
      cid: _safeNullableStr(json['cid'] ?? json['CID'] ?? json['Cid']),
      date: SafeDateParser.parse(
        json['date'] ?? json['Date'] ?? json['createdAt'] ?? json['CreatedAt'],
      ).toLocal(),
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'patientId': patientId,
        'content': content,
        'daysOfRest': daysOfRest,
        'doctorId': doctorId,
        'doctorName': doctorName,
        'cid': cid,
        'date': createdAt.toIso8601String(),
      };
}
