import 'package:freezed_annotation/freezed_annotation.dart';

// REUPERAÇÃO DE EMERGÊNCIA: Convertido para classe normal para destravar o compilador Dart 3.5
// O crash InvalidType ocorre porque o compilador não encontra o _$User e trava o FFI.

class User {
  final String id;
  final String name;
  final String email;
  final UserRole role;
  final bool isActive;

  const User({
    required this.id,
    required this.name,
    required this.email,
    required this.role,
    this.isActive = true,
  });

  factory User.fromJson(Map<String, dynamic> json) {
    return User(
      id: json['id'] as String? ?? '',
      name: json['name'] as String? ?? '',
      email: json['email'] as String? ?? '',
      role: UserRole.parse(json['role'] as String?),
      isActive: json['isActive'] as bool? ?? true,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'email': email,
    'role': role.name,
    'isActive': isActive,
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
}
