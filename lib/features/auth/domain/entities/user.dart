import 'package:freezed_annotation/freezed_annotation.dart';

// REUPERAÇÃO DE EMERGÊNCIA: Convertido para classe normal para destravar o compilador Dart 3.5
// O crash InvalidType ocorre porque o compilador não encontra o _$User e trava o FFI.

class User {
  final String id;
  final String name;
  final String email;
  final UserRole role;
  final bool isActive;
  final bool mustChangePassword;

  const User({
    required this.id,
    required this.name,
    required this.email,
    required this.role,
    this.isActive = true,
    this.mustChangePassword = false,
  });

  User copyWith({
    String? id,
    String? name,
    String? email,
    UserRole? role,
    bool? isActive,
    bool? mustChangePassword,
  }) {
    return User(
      id: id ?? this.id,
      name: name ?? this.name,
      email: email ?? this.email,
      role: role ?? this.role,
      isActive: isActive ?? this.isActive,
      mustChangePassword: mustChangePassword ?? this.mustChangePassword,
    );
  }

  factory User.fromJson(Map<String, dynamic> json) {
    final rawActive = json['isActive'];
    final isActive = rawActive is bool
        ? rawActive
        : rawActive == null
            ? true
            : rawActive.toString().trim().toLowerCase() != 'false';
    final rawMustChange = json['mustChangePassword'] ?? json['MustChangePassword'];
    final mustChangePassword = rawMustChange is bool
        ? rawMustChange
        : rawMustChange is num
            ? rawMustChange != 0
            : rawMustChange?.toString().trim().toLowerCase() == 'true';
    return User(
      id: json['id']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      email: json['email']?.toString() ?? '',
      role: UserRole.parse(json['role']?.toString()),
      isActive: isActive,
      mustChangePassword: mustChangePassword,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'email': email,
    'role': role.name,
    'isActive': isActive,
    'mustChangePassword': mustChangePassword,
  };
}

enum UserRole {
  @JsonValue('admin') admin,
  @JsonValue('coordenador') coordenador,
  @JsonValue('professor') professor,
  @JsonValue('aluno') aluno,
  @JsonValue('recepcionista') recepcionista,
  @JsonValue('secretaria') secretaria;

  static UserRole parse(String? value) {
    final normalized = value?.trim().toLowerCase();
    return switch (normalized) {
      'admin' || 'administrator' || 'administrador' => UserRole.admin,
      'coordenador' || 'coordinator' => UserRole.coordenador,
      'professor' => UserRole.professor,
      'aluno' || 'student' => UserRole.aluno,
      'recepcionista' || 'receptionist' => UserRole.recepcionista,
      'secretaria' || 'secretary' => UserRole.secretaria,
      _ => UserRole.aluno,
    };
  }

  String get displayName {
    return switch (this) {
      admin => 'Administrador',
      coordenador => 'Coordenador',
      professor => 'Professor',
      aluno => 'Aluno',
      recepcionista => 'Recepcionista',
      secretaria => 'Secretaria',
    };
  }

  /// Indica se o usuário pertence ao perfil Aluno (somente preenchimento de fichas clínicas).
  bool get isStudent => this == UserRole.aluno;

  /// Cadastro/edição de pacientes na lista e no prontuário.
  bool get canManagePatients => this != UserRole.aluno;

  /// Criação/alteração/cancelamento de agendamentos e fila de espera.
  bool get canManageAgenda => this != UserRole.aluno;

  /// Marcação de início e fim do atendimento clínico na agenda (permitido também para Aluno).
  bool get canStartFinishAppointment => true;

  /// Edição de TCLE, upload de exames/fotos e encaminhamentos internos.
  bool get canManageProntuarioDocuments => this != UserRole.aluno;

  /// Perfis exclusivamente administrativos (Recepcionista e Secretaria),
  /// restritos a documentos administrativos (TCLE, Encaminhamento, Documento Administrativo).
  bool get isAdministrativeOnly =>
      this == UserRole.recepcionista || this == UserRole.secretaria;

  /// Preenchimento e edição de fichas clínicas do prontuário (anamnese, odontograma, periograma, etc.).
  bool get canEditClinicalSheets =>
      this == UserRole.admin ||
      this == UserRole.coordenador ||
      this == UserRole.professor ||
      this == UserRole.aluno;

  /// Emissão de documentos clínicos privativos (receituários e atestados odontológicos).
  bool get canIssueClinicalDocuments =>
      this == UserRole.admin ||
      this == UserRole.coordenador ||
      this == UserRole.professor;

  /// Exportação em PDF do prontuário completo e fichas clínicas (restrita à Coordenação e Administração).
  bool get canExportProntuario =>
      this == UserRole.admin ||
      this == UserRole.coordenador;
}
