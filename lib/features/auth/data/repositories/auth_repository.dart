import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/domain/repositories/i_auth_repository.dart';
import 'package:promt/features/auth/data/models/user_model.dart';

/// Implementação concreta do repositório de autenticação.
class AuthRepository implements IAuthRepository {
  final ApiClient _apiClient;
  final StorageService _storage;

  AuthRepository(this._apiClient, this._storage);

  @override
  Future<User> login(
    String email,
    String password, {
    bool rememberMe = true,
  }) async {
    try {
      final response = await _apiClient.instance.post('auth/login', data: {
        'email': email,
        'password': password,
      });

      final rawBody = response.data;
      if (rawBody is! Map) {
        throw const FormatException('Resposta inesperada do servidor ao autenticar.');
      }
      final body = Map<String, dynamic>.from(rawBody);
      final accessToken = body['accessToken']?.toString() ?? '';
      final refreshToken = body['refreshToken']?.toString() ?? '';
      final rawUser = body['user'];
      if (accessToken.isEmpty || refreshToken.isEmpty || rawUser is! Map) {
        throw const FormatException('Dados de autenticação incompletos na resposta do servidor.');
      }
      final userModel = UserModel.fromJson(
        Map<String, dynamic>.from(rawUser),
      );
      final user = userModel.toEntity();

      await _storage.saveRememberMe(rememberMe);
      await _storage.saveTokens(
        access: accessToken,
        refresh: refreshToken,
        persist: false,
      );
      await _storage.saveUserJson(
        jsonEncode(user.toJson()),
        persist: false,
      );
      if (rememberMe) {
        await _storage.saveSavedCredentials(email: email, password: password);
      } else {
        await _storage.clearSavedCredentials();
      }

      return user;
    } catch (e) {
      rethrow;
    }
  }

  @override
  Future<void> logout() async {
    try {
      await _apiClient.instance
          .post(
            'auth/logout',
            options: Options(
              sendTimeout: const Duration(seconds: 3),
              receiveTimeout: const Duration(seconds: 3),
              extra: const {'_skipAuthRefresh': true},
            ),
          )
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      // Mesmo offline ou com token expirado, garante limpeza da sessão local.
    } finally {
      await _storage.clearSession();
    }
  }

  @override
  Future<User?> getCurrentUser() async {
    final token = await _storage.getAccessToken();
    final savedRefresh = await _storage.getRefreshToken();
    if ((token == null || token.isEmpty) &&
        (savedRefresh == null || savedRefresh.isEmpty)) {
      return null;
    }

    try {
      final response = await _apiClient.instance.get(
        'auth/me',
        options: Options(
          sendTimeout: const Duration(seconds: 4),
          receiveTimeout: const Duration(seconds: 4),
        ),
      );
      if (response.data is! Map) {
        return await _readSavedUser();
      }
      final user = UserModel.fromJson(
        Map<String, dynamic>.from(response.data as Map),
      ).toEntity();
      await _storage.saveUserJson(jsonEncode(user.toJson()), persist: false);
      return user;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      // Se o servidor retornou 401 ou 403 mesmo após tentativa de refresh pelo interceptor,
      // a sessão foi invalidada e não deve ser restaurada.
      if (status == 401 || status == 403) {
        await _storage.clearSession();
        return null;
      }

      // Se falhou por rede/timeout, evita esperar um segundo timeout e usa o cache local (apenas em computadores).
      if (e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout) {
        return OfflinePolicy.isOfflineModeEnabled ? _readSavedUser() : null;
      }

      // Em caso de backend sem /auth/me atualizado (ex: 404), tenta renovar via refresh token.
      final refreshed = await _tryRefreshAndReadUser();
      if (refreshed != null) return refreshed;
      return OfflinePolicy.isOfflineModeEnabled ? _readSavedUser() : null;
    } catch (_) {
      return OfflinePolicy.isOfflineModeEnabled ? _readSavedUser() : null;
    }
  }

  Future<User?> _tryRefreshAndReadUser() async {
    final newAccess = await _apiClient.refreshAccessToken(notifyOnExpired: false);
    if (newAccess == null || newAccess.isEmpty) return null;
    return _readSavedUser();
  }

  Future<User?> _readSavedUser() async {
    final currentToken = await _storage.getAccessToken();
    if (currentToken == null || currentToken.isEmpty) return null;

    final rawUser = await _storage.getUserJson();
    if (rawUser == null || rawUser.isEmpty) return null;
    try {
      final decoded = jsonDecode(rawUser);
      if (decoded is Map) {
        return User.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<String?> refreshToken() async {
    return _apiClient.refreshAccessToken(notifyOnExpired: false);
  }

  @override
  Future<User> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    final response = await _apiClient.instance.post(
      'auth/change-password',
      data: {
        'currentPassword': currentPassword,
        'newPassword': newPassword,
      },
    );

    final rawBody = response.data;
    if (rawBody is! Map) {
      throw const FormatException('Resposta inesperada do servidor ao alterar a senha.');
    }
    final body = Map<String, dynamic>.from(rawBody);
    final accessToken = body['accessToken']?.toString() ?? '';
    final refreshToken = body['refreshToken']?.toString() ?? '';
    final rawUser = body['user'];
    if (accessToken.isEmpty || refreshToken.isEmpty || rawUser is! Map) {
      throw const FormatException('Dados de sessão incompletos após alteração de senha.');
    }

    final user = UserModel.fromJson(Map<String, dynamic>.from(rawUser)).toEntity();
    await _storage.saveTokens(
      access: accessToken,
      refresh: refreshToken,
      persist: false,
    );
    await _storage.saveUserJson(
      jsonEncode(user.toJson()),
      persist: false,
    );

    final rememberMe = await _storage.getRememberMe();
    if (rememberMe && user.email.isNotEmpty) {
      await _storage.saveSavedCredentials(email: user.email, password: newPassword);
    }

    return user;
  }
}
