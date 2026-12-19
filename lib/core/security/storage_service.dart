import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Provedor para o serviço de armazenamento seguro.
final storageServiceProvider = Provider((ref) => StorageService());

/// Serviço responsável por persistir dados sensíveis (Tokens) de forma segura.
class StorageService {
  StorageService([FlutterSecureStorage? storage])
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const _accessTokenKey = 'access_token';
  static const _refreshTokenKey = 'refresh_token';
  static const _serverIpKey = 'server_ip';
  static const _rememberMeKey = 'remember_me';
  static const _savedEmailKey = 'saved_email';
  static const _savedPasswordKey = 'saved_password';
  static const _savedUserKey = 'saved_user';
  static const _pushNotificationsKey = 'push_notifications_enabled';
  static const _lastUserIdKey = 'last_user_id';
  static const _pendingQueueOwnerIdKey = 'pending_queue_owner_id';

  String? _memoryAccessToken;
  String? _memoryRefreshToken;
  String? _memoryUserJson;
  String? _memoryLastUserId;
  String? _memoryPendingQueueOwnerId;

  Future<String?> _safeRead(String key) async {
    try {
      return await _storage.read(key: key);
    } catch (_) {
      return null;
    }
  }

  Future<void> _safeWrite(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } catch (_) {}
  }

  Future<void> _safeDelete(String key) async {
    try {
      await _storage.delete(key: key);
    } catch (_) {}
  }

  /// Salva a preferência de lembrar o e-mail na tela de login.
  Future<void> saveRememberMe(bool value) async {
    await _safeWrite(_rememberMeKey, value ? 'true' : 'false');
  }

  /// Recupera a preferência de lembrar o e-mail na tela de login (padrão: true).
  Future<bool> getRememberMe() async {
    final raw = await _safeRead(_rememberMeKey);
    if (raw == null) return true;
    return raw == 'true';
  }

  /// Salva a preferência de notificações push.
  Future<void> savePushNotificationsEnabled(bool enabled) async {
    await _safeWrite(_pushNotificationsKey, enabled ? 'true' : 'false');
  }

  /// Recupera a preferência de notificações push (padrão: true).
  Future<bool> getPushNotificationsEnabled() async {
    final raw = await _safeRead(_pushNotificationsKey);
    if (raw == null) return true;
    return raw == 'true';
  }

  /// Salva apenas o e-mail para preenchimento automático (nunca persiste senha em texto puro).
  /// Remove eventual senha legada armazenada em versões anteriores.
  Future<void> saveSavedCredentials({
    required String email,
    required String password,
  }) async {
    await _safeWrite(_savedEmailKey, email);
    await _safeDelete(_savedPasswordKey);
  }

  /// Salva o e-mail para preenchimento automático na tela de login.
  Future<void> saveSavedEmail(String email) async {
    await _safeWrite(_savedEmailKey, email);
  }

  /// Recupera o último e-mail salvo.
  Future<String?> getSavedEmail() async => await _safeRead(_savedEmailKey);

  /// Por segurança, senhas não são mais persistidas em disco; retorna null.
  Future<String?> getSavedPassword() async {
    await _safeDelete(_savedPasswordKey);
    return null;
  }

  /// Remove o e-mail salvo.
  Future<void> clearSavedEmail() async {
    await _safeDelete(_savedEmailKey);
  }

  /// Remove e-mail e eventual senha legada salvos.
  Future<void> clearSavedCredentials() async {
    await _safeDelete(_savedEmailKey);
    await _safeDelete(_savedPasswordKey);
  }

  /// Mantém os dados serializados do usuário autenticado apenas em memória (nunca persiste sessão em disco).
  Future<void> saveUserJson(String userJson, {bool? persist}) async {
    _memoryUserJson = userJson;
    await _safeDelete(_savedUserKey);
  }

  /// Recupera os dados serializados do usuário da sessão atual em memória.
  Future<String?> getUserJson() async => _memoryUserJson;

  /// Mantém os tokens de autenticação apenas em memória para exigir login a cada abertura do app.
  Future<void> saveTokens({
    required String access,
    required String refresh,
    bool? persist,
  }) async {
    _memoryAccessToken = access;
    _memoryRefreshToken = refresh;
    await _safeDelete(_accessTokenKey);
    await _safeDelete(_refreshTokenKey);
  }

  /// Recupera o Access Token da sessão atual em memória.
  Future<String?> getAccessToken() async => _memoryAccessToken;

  /// Recupera o Refresh Token da sessão atual em memória.
  Future<String?> getRefreshToken() async => _memoryRefreshToken;

  /// Salva o IP do servidor.
  Future<void> saveServerIp(String ip) async {
    await _safeWrite(_serverIpKey, ip);
  }

  /// Recupera o IP do servidor.
  Future<String?> getServerIp() async => await _safeRead(_serverIpKey);

  /// Recupera o ID do último usuário real que utilizou este dispositivo.
  Future<String?> getLastUserId() async {
    final stored = await _safeRead(_lastUserIdKey);
    if (stored != null && stored.trim().isNotEmpty) {
      _memoryLastUserId = stored.trim();
      return _memoryLastUserId;
    }
    return _memoryLastUserId;
  }

  /// Salva ou limpa o ID do último usuário real autenticado neste dispositivo.
  Future<void> saveLastUserId(String? userId) async {
    final normalized = (userId == null || userId.trim().isEmpty) ? null : userId.trim();
    _memoryLastUserId = normalized;
    if (normalized == null) {
      await _safeDelete(_lastUserIdKey);
    } else {
      await _safeWrite(_lastUserIdKey, normalized);
    }
  }

  /// Recupera o ID do usuário proprietário da fila offline pendente no SQLite local.
  Future<String?> getPendingQueueOwnerId() async {
    final stored = await _safeRead(_pendingQueueOwnerIdKey);
    if (stored != null && stored.trim().isNotEmpty) {
      _memoryPendingQueueOwnerId = stored.trim();
      return _memoryPendingQueueOwnerId;
    }
    return _memoryPendingQueueOwnerId;
  }

  /// Salva ou limpa o ID do usuário proprietário da fila offline pendente.
  Future<void> savePendingQueueOwnerId(String? userId) async {
    final normalized = (userId == null || userId.trim().isEmpty) ? null : userId.trim();
    _memoryPendingQueueOwnerId = normalized;
    if (normalized == null) {
      await _safeDelete(_pendingQueueOwnerIdKey);
    } else {
      await _safeWrite(_pendingQueueOwnerIdKey, normalized);
    }
  }

  /// Remove todos os dados de sessão ativa.
  Future<void> clearSession() async {
    _memoryAccessToken = null;
    _memoryRefreshToken = null;
    _memoryUserJson = null;
    await _safeDelete(_accessTokenKey);
    await _safeDelete(_refreshTokenKey);
    await _safeDelete(_savedUserKey);
  }
}
