import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/core/utils/prontuario_code_generator.dart';

class Patient {
  final String id;
  final String fullName;
  final String? socialName;
  final String cpf;
  final String? susNumber;
  final String? prontuarioCode;
  final int? registrationOrder;
  final DateTime birthDate;
  final String? email;
  final String? phone;
  final String? gender;
  final PatientAddress? address;
  final DateTime createdAt;
  final DateTime? updatedAt;
  final bool lgpdConsent;
  final bool isActive;
  final bool isSynced;

  const Patient({
    required this.id,
    required this.fullName,
    this.socialName,
    required this.cpf,
    this.susNumber,
    this.prontuarioCode,
    this.registrationOrder,
    required this.birthDate,
    this.email,
    this.phone,
    this.gender,
    this.address,
    required this.createdAt,
    this.updatedAt,
    this.lgpdConsent = false,
    this.isActive = true,
    this.isSynced = true,
  });

  /// Retorna sempre um código alfanumérico único (letras + números) para o prontuário.
  String get displayProntuarioCode {
    if (ProntuarioCodeGenerator.isValid(prontuarioCode)) {
      return ProntuarioCodeGenerator.normalize(prontuarioCode!);
    }
    return ProntuarioCodeGenerator.fromPatientId(id);
  }

  /// Indica se os dados pessoais sensíveis (CPF, nascimento, sexo) foram ocultados
  /// pela proteção LGPD para aluno sem vínculo clínico com o paciente.
  bool get isPiiRedacted {
    final isPlaceholderLocal = birthDate.year < 1900 ||
        (birthDate.year == 1900 && birthDate.month == 1 && birthDate.day == 1);
    final utcBirth = birthDate.toUtc();
    final isPlaceholderUtc = utcBirth.year < 1900 ||
        (utcBirth.year == 1900 && utcBirth.month == 1 && utcBirth.day == 1);
    return cpf.trim().isEmpty &&
        (gender == null || gender!.trim().isEmpty) &&
        (isPlaceholderLocal || isPlaceholderUtc);
  }

  Patient copyWith({
    String? id,
    String? fullName,
    String? socialName,
    String? cpf,
    String? susNumber,
    String? prontuarioCode,
    int? registrationOrder,
    DateTime? birthDate,
    String? email,
    String? phone,
    String? gender,
    PatientAddress? address,
    bool clearAddress = false,
    DateTime? createdAt,
    DateTime? updatedAt,
    bool? lgpdConsent,
    bool? isActive,
    bool? isSynced,
  }) {
    return Patient(
      id: id ?? this.id,
      fullName: fullName ?? this.fullName,
      socialName: socialName ?? this.socialName,
      cpf: cpf ?? this.cpf,
      susNumber: susNumber ?? this.susNumber,
      prontuarioCode: prontuarioCode ?? this.prontuarioCode,
      registrationOrder: registrationOrder ?? this.registrationOrder,
      birthDate: birthDate ?? this.birthDate,
      email: email ?? this.email,
      phone: phone ?? this.phone,
      gender: gender ?? this.gender,
      address: clearAddress ? null : (address ?? this.address),
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      lgpdConsent: lgpdConsent ?? this.lgpdConsent,
      isActive: isActive ?? this.isActive,
      isSynced: isSynced ?? this.isSynced,
    );
  }

  static bool _parseBool(dynamic value, bool fallback) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final s = value.trim().toLowerCase();
      if (s == 'true' || s == '1') return true;
      if (s == 'false' || s == '0') return false;
    }
    return fallback;
  }

  factory Patient.fromJson(Map<String, dynamic> json) {
    final rawOrder = json['registrationOrder'] ?? json['RegistrationOrder'];
    final parsedOrder = rawOrder is num
        ? rawOrder.toInt()
        : int.tryParse((rawOrder ?? '').toString());
    final rawCode = (json['prontuarioCode'] ?? json['ProntuarioCode'])?.toString();
    final rawAddr = json['address'] ?? json['Address'];

    return Patient(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      fullName: (json['fullName'] ?? json['FullName'] ?? 'Sem Nome').toString(),
      socialName: (json['socialName'] ?? json['SocialName'])?.toString(),
      cpf: (json['cpf'] ?? json['CPF'] ?? '').toString(),
      susNumber: (json['susNumber'] ?? json['SusNumber'])?.toString(),
      prontuarioCode: ProntuarioCodeGenerator.isValid(rawCode)
          ? ProntuarioCodeGenerator.normalize(rawCode!)
          : null,
      registrationOrder: (parsedOrder != null && parsedOrder > 0) ? parsedOrder : null,
      birthDate: SafeDateParser.parseDateOnly(json['birthDate'] ?? json['BirthDate']),
      email: (json['email'] ?? json['Email'])?.toString(),
      phone: (json['phone'] ?? json['Phone'])?.toString(),
      gender: (json['gender'] ?? json['Gender'])?.toString(),
      address: rawAddr is Map
          ? PatientAddress.fromJson(Map<String, dynamic>.from(rawAddr))
          : null,
      createdAt: SafeDateParser.parse(json['createdAt'] ?? json['CreatedAt']),
      updatedAt: (json['updatedAt'] ?? json['UpdatedAt']) != null
          ? SafeDateParser.parse(json['updatedAt'] ?? json['UpdatedAt'])
          : null,
      lgpdConsent: _parseBool(json['lgpdConsent'] ?? json['LgpdConsent'], false),
      isActive: _parseBool(json['isActive'] ?? json['IsActive'], true),
      isSynced: _parseBool(json['isSynced'], true),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'fullName': fullName,
    'socialName': socialName,
    'cpf': cpf,
    'susNumber': susNumber,
    'prontuarioCode': displayProntuarioCode,
    'registrationOrder': registrationOrder,
    'birthDate': birthDate.toIso8601String(),
    'email': email,
    'phone': phone,
    'gender': gender,
    'address': address?.toJson(),
    'createdAt': createdAt.toIso8601String(),
    'updatedAt': updatedAt?.toIso8601String(),
    'lgpdConsent': lgpdConsent,
    'isActive': isActive,
    'isSynced': isSynced,
  };
}

class PatientAddress {
  final String street;
  final String number;
  final String? complement;
  final String neighborhood;
  final String city;
  final String state;
  final String zipCode;

  const PatientAddress({
    required this.street,
    required this.number,
    this.complement,
    required this.neighborhood,
    required this.city,
    required this.state,
    required this.zipCode,
  });

  factory PatientAddress.fromJson(Map<String, dynamic> json) {
    return PatientAddress(
      street: (json['street'] ?? json['Street'] ?? '').toString(),
      number: (json['number'] ?? json['Number'] ?? '').toString(),
      complement: (json['complement'] ?? json['Complement'])?.toString(),
      neighborhood: (json['neighborhood'] ?? json['Neighborhood'] ?? '').toString(),
      city: (json['city'] ?? json['City'] ?? '').toString(),
      state: (json['state'] ?? json['State'] ?? '').toString(),
      zipCode: (json['zipCode'] ?? json['ZipCode'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toJson() => {
    'street': street,
    'number': number,
    'complement': complement,
    'neighborhood': neighborhood,
    'city': city,
    'state': state,
    'zipCode': zipCode,
  };
}
