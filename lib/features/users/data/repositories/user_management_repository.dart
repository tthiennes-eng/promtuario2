import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/auth/data/models/user_model.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/users/domain/repositories/i_user_management_repository.dart';

/// Implementação do Repositório de Gestão de Usuários com suporte a Cache Offline.
class UserManagementRepository implements IUserManagementRepository {
  final ApiClient _apiClient;
  final AppDatabase _localDb;

  UserManagementRepository(this._apiClient, this._localDb);

  @override
  Future<List<User>> getUsers({UserRole? role, String? query}) async {
    if (OfflineDemoSession.isActive) {
      return _readLocalUsers(role: role, query: query, demoOnly: true);
    }

    try {
      final trimmedQuery = query?.trim();
      final response = await _apiClient.instance.get('/users', queryParameters: {
        if (role != null) 'role': role.name,
        if (trimmedQuery != null && trimmedQuery.isNotEmpty) 'search': trimmedQuery,
      });

      final raw = response.data;
      final List<dynamic> data;
      if (raw is List) {
        data = raw;
      } else if (raw is Map) {
        final items = raw['items'] ?? raw['Items'];
        data = items is List ? items : const [];
      } else {
        throw const FormatException('Resposta inválida ao listar usuários.');
      }

      final users = data
          .whereType<Map>()
          .map((json) => UserModel.fromJson(Map<String, dynamic>.from(json)).toEntity())
          .toList();

      await _updateLocalCache(
        users,
        replaceAll: role == null && (trimmedQuery == null || trimmedQuery.isEmpty),
      );
      return users;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) {
        rethrow;
      }
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      return _readLocalUsers(role: role, query: query, demoOnly: false);
    } catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      return _readLocalUsers(role: role, query: query, demoOnly: false);
    }
  }

  Future<List<User>> _readLocalUsers({
    UserRole? role,
    String? query,
    required bool demoOnly,
  }) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return const [];
    final allResults = await _localDb.select(_localDb.usersLocal).get();
    final results = demoOnly
        ? allResults.where((row) => OfflineDemoSession.isDemoId(row.id)).toList()
        : allResults.where((row) => !OfflineDemoSession.isDemoId(row.id)).toList();
    final trimmedQuery = query?.trim().toLowerCase() ?? '';

    return results
        .map((row) => User(
              id: row.id,
              name: row.name,
              email: row.email,
              role: UserRole.values.firstWhere(
                (e) => e.name == row.role,
                orElse: () => UserRole.aluno,
              ),
              isActive: row.isActive,
            ))
        .where((u) {
          if (role != null && u.role != role) return false;
          if (trimmedQuery.isNotEmpty &&
              !u.name.toLowerCase().contains(trimmedQuery) &&
              !(u.email.isNotEmpty && u.email.toLowerCase().contains(trimmedQuery))) {
            return false;
          }
          return true;
        })
        .toList();
  }

  @override
  Future<void> createUser(User user, String password) async {
    final normalizedEmail = user.email.trim().toLowerCase();
    if (OfflineDemoSession.isActive) {
      final existing = await _localDb.select(_localDb.usersLocal).get();
      final duplicate = existing.any(
        (row) =>
            OfflineDemoSession.isDemoId(row.id) &&
            row.email.trim().toLowerCase() == normalizedEmail,
      );
      if (duplicate) {
        throw Exception('Já existe um usuário cadastrado com este e-mail.');
      }

      final demoId = OfflineDemoSession.isDemoId(user.id)
          ? user.id
          : OfflineDemoSession.newDemoUuid();
      await _localDb.into(_localDb.usersLocal).insertOnConflictUpdate(
        UsersLocalCompanion.insert(
          id: demoId,
          name: user.name.trim(),
          email: normalizedEmail,
          role: user.role.name,
          isActive: Value(user.isActive),
        ),
      );
      return;
    }
    try {
      await _apiClient.instance.post('/users', data: {
        'name': user.name.trim(),
        'email': normalizedEmail,
        'password': password,
        'role': user.role.name,
      });
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
  }

  @override
  Future<void> toggleUserStatus(String userId, bool active) async {
    if (OfflineDemoSession.isActive) {
      await (_localDb.update(_localDb.usersLocal)..where((t) => t.id.equals(userId))).write(
        UsersLocalCompanion(isActive: Value(active)),
      );
      return;
    }
    try {
      await _apiClient.instance.patch('/users/$userId/status', data: {'active': active});
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
  }

  @override
  Future<void> updateUserRole(String userId, UserRole role) async {
    if (OfflineDemoSession.isActive) {
      await (_localDb.update(_localDb.usersLocal)..where((t) => t.id.equals(userId))).write(
        UsersLocalCompanion(role: Value(role.name)),
      );
      return;
    }
    try {
      await _apiClient.instance.patch('/users/$userId/role', data: {'role': role.name});
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
  }

  @override
  Future<String> resetPassword(String userId) async {
    if (OfflineDemoSession.isActive) {
      throw Exception('Redefinição de senha temporária indisponível no Modo Demo Offline.');
    }
    try {
      final response = await _apiClient.instance.post('/users/$userId/reset-password');
      final raw = response.data;
      if (raw is Map) {
        final temp = (raw['temporaryPassword'] ?? raw['TemporaryPassword'])?.toString() ?? '';
        if (temp.isNotEmpty) return temp;
      }
      throw const FormatException('Resposta inesperada ao gerar senha temporária.');
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
  }

  @override
  Future<void> deleteUser(String userId) async {
    if (OfflineDemoSession.isActive) {
      await (_localDb.delete(_localDb.usersLocal)..where((t) => t.id.equals(userId))).go();
      return;
    }
    try {
      await _apiClient.instance.delete('/users/$userId');
      if (OfflinePolicy.isOfflineModeEnabled) {
        await (_localDb.delete(_localDb.usersLocal)..where((t) => t.id.equals(userId))).go();
      }
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
  }

  Future<void> _updateLocalCache(List<User> users, {bool replaceAll = false}) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    await _localDb.transaction(() async {
      if (replaceAll) {
        final remoteIds = users.map((u) => u.id).toSet();
        final existing = await _localDb.select(_localDb.usersLocal).get();
        for (final row in existing) {
          if (!OfflineDemoSession.isDemoId(row.id) && !remoteIds.contains(row.id)) {
            await (_localDb.delete(_localDb.usersLocal)..where((t) => t.id.equals(row.id))).go();
          }
        }
      }
      for (final user in users) {
        await _localDb.into(_localDb.usersLocal).insertOnConflictUpdate(
          UsersLocalCompanion.insert(
            id: user.id,
            name: user.name,
            email: user.email,
            role: user.role.name,
            isActive: Value(user.isActive),
          ),
        );
      }
    });
  }
}
