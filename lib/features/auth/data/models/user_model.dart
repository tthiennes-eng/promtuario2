import '../../domain/entities/user.dart';

class UserModel {
  final String id;
  final String name;
  final String email;
  final String role;
  final bool isActive;
  final bool mustChangePassword;

  UserModel({
    required this.id,
    required this.name,
    required this.email,
    required this.role,
    this.isActive = true,
    this.mustChangePassword = false,
  });

  factory UserModel.fromJson(Map<String, dynamic> json) {
    final rawRole = json['role'] ??
        json['Role'] ??
        (json['roles'] is List && (json['roles'] as List).isNotEmpty
            ? (json['roles'] as List).first
            : (json['Roles'] is List && (json['Roles'] as List).isNotEmpty
                ? (json['Roles'] as List).first
                : null));
    final rawActive = json['isActive'] ?? json['IsActive'];
    final isActive = rawActive is bool
        ? rawActive
        : rawActive is num
            ? rawActive != 0
            : rawActive == null
                ? true
                : rawActive.toString().trim().toLowerCase() != 'false';
    final rawMustChange = json['mustChangePassword'] ?? json['MustChangePassword'];
    final mustChangePassword = rawMustChange is bool
        ? rawMustChange
        : rawMustChange is num
            ? rawMustChange != 0
            : rawMustChange?.toString().trim().toLowerCase() == 'true';
    return UserModel(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      name: (json['name'] ?? json['Name'] ?? 'Usuário').toString(),
      email: (json['email'] ?? json['Email'] ?? '').toString(),
      role: (rawRole ?? 'aluno').toString(),
      isActive: isActive,
      mustChangePassword: mustChangePassword,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'email': email,
    'role': role,
    'isActive': isActive,
    'mustChangePassword': mustChangePassword,
  };
}

extension UserModelX on UserModel {
  User toEntity() {
    return User(
      id: id,
      name: name,
      email: email,
      role: UserRole.parse(role),
      isActive: isActive,
      mustChangePassword: mustChangePassword,
    );
  }
}
