import 'dart:async';
import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../features/auth/data/models/user_model.dart';
import '../demo/offline_demo_seeder.dart';
import '../security/storage_service.dart';

/// Provider que gerencia o IP/URL do servidor.
final serverIpProvider = StateNotifierProvider<ServerIpNotifier, String>((ref) {
  final storage = ref.watch(storageServiceProvider);
  return ServerIpNotifier(storage);
});

/// Evento incrementado sempre que o refresh token expira e a sessão é invalidada.
final sessionExpiredSignalProvider = StateProvider<int>((ref) => 0);

class ServerIpNotifier extends StateNotifier<String> {
  final StorageService _storage;

  static const defaultIp = 'localhost';

  ServerIpNotifier(this._storage) : super(defaultIp) {
    _loadIp();
  }

  Future<void> _loadIp() async {
    final savedIp = await _storage.getServerIp();
    if (!mounted) return;
    if (savedIp != null && ApiClient.validateServerHost(savedIp) == null) {
      state = savedIp.trim();
    }
  }

  /// Valida e atualiza o IP/host do servidor. Retorna `false` se o endereço for inválido.
  Future<bool> updateIp(String newIp) async {
    final trimmed = newIp.trim();
    if (ApiClient.validateServerHost(trimmed) != null) {
      return false;
    }
    await _storage.saveServerIp(trimmed);
    if (!mounted) return true;
    state = trimmed;
    return true;
  }
}

final apiClientProvider = Provider((ref) {
  final storage = ref.watch(storageServiceProvider);
  final serverIp = ref.watch(serverIpProvider);
  var disposed = false;
  ref.onDispose(() => disposed = true);
  return ApiClient(
    storage,
    serverIp,
    onSessionExpired: () {
      if (disposed) return;
      ref.read(sessionExpiredSignalProvider.notifier).state++;
    },
  );
});

class ApiClient {
  final StorageService _storage;
  final String _serverIp;
  final VoidCallback? _onSessionExpired;
  late final Dio _dio;
  Completer<String?>? _refreshCompleter;

  static final RegExp _ipv4Regex = RegExp(
    r'^(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$',
  );

  /// Valida a entrada de IP/host/URL do servidor. Retorna mensagem de erro ou `null` se válido.
  static String? validateServerHost(String rawServerIp) {
    final cleaned = rawServerIp.trim().replaceAll(RegExp(r'/+$'), '');
    if (cleaned.isEmpty) {
      return 'Informe o endereço IP ou domínio do servidor.';
    }
    if (RegExp(r'\s').hasMatch(cleaned)) {
      return 'O endereço do servidor não pode conter espaços.';
    }

    final normalized = _normalizeCandidateForUri(cleaned);
    final uri = Uri.tryParse(normalized);
    if (uri == null ||
        (uri.scheme != 'http' && uri.scheme != 'https') ||
        uri.host.trim().isEmpty) {
      return 'Endereço de servidor inválido. Use ex.: localhost, 192.168.0.3 ou https://servidor.ufma.br';
    }
    if (uri.hasPort && (uri.port <= 0 || uri.port > 65535)) {
      return 'Porta do servidor inválida (deve estar entre 1 e 65535).';
    }
    // Verifica octetos de IPv4 caso pareça um IPv4
    final ipMatch = _ipv4Regex.firstMatch(uri.host);
    if (ipMatch != null) {
      for (int i = 1; i <= 4; i++) {
        final octet = int.tryParse(ipMatch.group(i) ?? '');
        if (octet == null || octet < 0 || octet > 255) {
          return 'Endereço IPv4 inválido.';
        }
      }
    }
    return null;
  }

  static bool _isLocalOrPrivateHost(String host) {
    final h = host.toLowerCase().replaceAll('[', '').replaceAll(']', '');
    if (h == 'localhost' ||
        h == '127.0.0.1' ||
        h == '::1' ||
        h == '0.0.0.0' ||
        h == '10.0.2.2' ||
        h.endsWith('.local') ||
        h.endsWith('.lan') ||
        h.endsWith('.internal')) {
      return true;
    }
    // IPv6 ULA / link-local
    if (h.contains(':')) {
      return h == '::1' ||
          h.startsWith('fc') ||
          h.startsWith('fd') ||
          h.startsWith('fe80');
    }
    final match = _ipv4Regex.firstMatch(h);
    if (match != null) {
      final a = int.tryParse(match.group(1) ?? '') ?? -1;
      final b = int.tryParse(match.group(2) ?? '') ?? -1;
      if (a == 10 || a == 127) return true;
      if (a == 192 && b == 168) return true;
      if (a == 172 && b >= 16 && b <= 31) return true;
      if (a == 169 && b == 254) return true;
    }
    return false;
  }

  static String _bracketBareIpv6(String input) {
    // Se há mais de um ':' e não está entre colchetes, trata-se de IPv6 literal sem porta.
    final colonCount = ':'.allMatches(input).length;
    if (colonCount >= 2 && !input.startsWith('[')) {
      return '[$input]';
    }
    return input;
  }

  static String _normalizeCandidateForUri(String cleaned) {
    final lower = cleaned.toLowerCase();
    if (lower.startsWith('http://') || lower.startsWith('https://')) {
      final schemeEnd = cleaned.indexOf('://') + 3;
      final scheme = cleaned.substring(0, schemeEnd);
      final rest = cleaned.substring(schemeEnd);
      final slashIdx = rest.indexOf('/');
      final authority = slashIdx == -1 ? rest : rest.substring(0, slashIdx);
      final path = slashIdx == -1 ? '' : rest.substring(slashIdx);
      return '$scheme${_bracketBareIpv6(authority)}$path';
    }

    final slashIdx = cleaned.indexOf('/');
    final authorityRaw = slashIdx == -1 ? cleaned : cleaned.substring(0, slashIdx);
    final path = slashIdx == -1 ? '' : cleaned.substring(slashIdx);
    final authority = _bracketBareIpv6(authorityRaw);

    // Extrai host sem porta para decidir esquema padrão
    String hostOnly;
    bool hasExplicitPort = false;
    if (authority.startsWith('[')) {
      final closeIdx = authority.indexOf(']');
      hostOnly = closeIdx == -1 ? authority : authority.substring(0, closeIdx + 1);
      hasExplicitPort = closeIdx != -1 &&
          closeIdx + 1 < authority.length &&
          authority[closeIdx + 1] == ':';
    } else if (authority.contains(':')) {
      final idx = authority.lastIndexOf(':');
      hostOnly = authority.substring(0, idx);
      hasExplicitPort = true;
    } else {
      hostOnly = authority;
    }

    final isLocal = _isLocalOrPrivateHost(hostOnly);
    if (isLocal) {
      if (!kIsWeb &&
          defaultTargetPlatform == TargetPlatform.android &&
          (hostOnly.toLowerCase() == 'localhost' || hostOnly == '127.0.0.1') &&
          !hasExplicitPort &&
          path.isEmpty) {
        return 'http://10.0.2.2:5000';
      }
      return hasExplicitPort ? 'http://$authority$path' : 'http://$authority:5000$path';
    }

    // Domínios públicos sem esquema explícito usam HTTPS por padrão
    return 'https://$authority$path';
  }

  static String resolveOrigin(String rawServerIp) {
    final cleaned = rawServerIp.trim().replaceAll(RegExp(r'/+$'), '');
    if (cleaned.isEmpty || validateServerHost(cleaned) != null) {
      if (!kIsWeb && defaultTargetPlatform == TargetPlatform.android) {
        return 'http://10.0.2.2:5000';
      }
      return 'http://localhost:5000';
    }
    return _normalizeCandidateForUri(cleaned).replaceAll(RegExp(r'/+$'), '');
  }

  ApiClient(
    this._storage,
    this._serverIp, {
    VoidCallback? onSessionExpired,
  }) : _onSessionExpired = onSessionExpired {
    final origin = resolveOrigin(_serverIp);
    final baseUrl = '$origin/api/';

    _dio = Dio(
      BaseOptions(
        baseUrl: baseUrl,
        connectTimeout: const Duration(seconds: 15),
        receiveTimeout: const Duration(seconds: 15),
        contentType: 'application/json',
      ),
    );

    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (options, handler) async {
          if (OfflineDemoSession.isActive) {
            return handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.connectionError,
                message: 'Modo Demo Offline ativo — operando apenas no banco local.',
              ),
            );
          }
          if (options.extra['_skipAuthHeader'] == true) {
            return handler.next(options);
          }
          final token = await _storage.getAccessToken();
          if (token != null && token.isNotEmpty) {
            options.headers['Authorization'] = 'Bearer $token';
          }
          return handler.next(options);
        },
        onError: (DioException e, handler) async {
          if (OfflineDemoSession.isActive) {
            return handler.next(e);
          }
          final isRefreshRequest =
              e.requestOptions.extra['_skipAuthRefresh'] == true ||
              e.requestOptions.path.contains('auth/refresh') ||
              e.requestOptions.path.contains('auth/login');
          final alreadyRetried = e.requestOptions.extra['_retried'] == true;
          final rawAuthHeader = e.requestOptions.headers['Authorization']?.toString();
          final hadAuthHeader = rawAuthHeader != null && rawAuthHeader.isNotEmpty;

          if (e.response?.statusCode == 401 &&
              !isRefreshRequest &&
              !alreadyRetried &&
              hadAuthHeader) {
            final sentToken = rawAuthHeader.startsWith('Bearer ')
                ? rawAuthHeader.substring(7).trim()
                : rawAuthHeader.trim();

            final newAccess = await refreshAccessToken(
              failedAccessToken: sentToken,
              notifyOnExpired: true,
            );
            if (newAccess != null && newAccess.isNotEmpty) {
              // Trata FormData finalizado com segurança (clona quando possível ou retorna erro tratável).
              if (e.requestOptions.data is FormData) {
                final existingForm = e.requestOptions.data as FormData;
                try {
                  e.requestOptions.data = existingForm.clone();
                } catch (_) {
                  return handler.next(
                    DioException(
                      requestOptions: e.requestOptions,
                      response: e.response,
                      type: DioExceptionType.unknown,
                      message:
                          'Sessão renovada durante o envio do arquivo. Por favor, reenvie o anexo.',
                    ),
                  );
                }
              }

              try {
                e.requestOptions.extra['_retried'] = true;
                e.requestOptions.headers['Authorization'] = 'Bearer $newAccess';
                final response = await _dio.fetch(e.requestOptions);
                return handler.resolve(response);
              } catch (retryErr) {
                if (retryErr is DioException) {
                  return handler.next(retryErr);
                }
                return handler.next(
                  DioException(
                    requestOptions: e.requestOptions,
                    error: retryErr,
                    type: DioExceptionType.unknown,
                    message: retryErr.toString(),
                  ),
                );
              }
            }
          }
          return handler.next(e);
        },
      ),
    );

    if (kDebugMode) {
      _dio.interceptors.add(LogInterceptor(requestBody: false, responseBody: false));
    }
  }

  /// Serializa todas as tentativas concorrentes de renovação de token (interceptor 401,
  /// `AuthRepository` e SignalR) em uma única chamada `POST auth/refresh`.
  ///
  /// Se `failedAccessToken` for informado e o token atual em [_storage] já tiver sido
  /// renovado por outra requisição concorrente, reutiliza imediatamente o novo token
  /// sem disparar um segundo `POST auth/refresh` com refresh token já rotacionado.
  Future<String?> refreshAccessToken({
    String? failedAccessToken,
    bool notifyOnExpired = true,
  }) async {
    if (OfflineDemoSession.isActive) return null;

    if (failedAccessToken != null && failedAccessToken.isNotEmpty) {
      final currentAccess = await _storage.getAccessToken();
      if (currentAccess != null &&
          currentAccess.isNotEmpty &&
          currentAccess != failedAccessToken) {
        return currentAccess;
      }
    }

    if (_refreshCompleter != null) {
      return _refreshCompleter!.future;
    }

    final completer = Completer<String?>();
    _refreshCompleter = completer;

    String? sentRefreshToken;
    try {
      // Revalida após adquirir o lock caso outro fluxo tenha finalizado no intervalo.
      if (OfflineDemoSession.isActive) {
        completer.complete(null);
        return null;
      }

      if (failedAccessToken != null && failedAccessToken.isNotEmpty) {
        final currentAccess = await _storage.getAccessToken();
        if (currentAccess != null &&
            currentAccess.isNotEmpty &&
            currentAccess != failedAccessToken) {
          completer.complete(currentAccess);
          return currentAccess;
        }
      }

      final refreshToken = await _storage.getRefreshToken();
      sentRefreshToken = refreshToken;
      if (refreshToken == null || refreshToken.isEmpty) {
        await _storage.clearSession();
        if (notifyOnExpired) _onSessionExpired?.call();
        completer.complete(null);
        return null;
      }

      final refreshResponse = await instance.post(
        'auth/refresh',
        data: {'refreshToken': refreshToken},
        options: Options(
          sendTimeout: const Duration(seconds: 8),
          receiveTimeout: const Duration(seconds: 8),
          extra: const {
            '_skipAuthHeader': true,
            '_skipAuthRefresh': true,
          },
        ),
      );

      // Protege contra corrida com logout, entrada no Modo Demo ou login de outro usuário em PC compartilhado.
      Future<bool> isSameActiveSession() async {
        if (OfflineDemoSession.isActive) return false;
        final currentRefresh = await _storage.getRefreshToken();
        return currentRefresh != null && currentRefresh == sentRefreshToken;
      }

      if (refreshResponse.statusCode == 200 && refreshResponse.data is Map) {
        final body = Map<String, dynamic>.from(refreshResponse.data as Map);
        final newAccess = body['accessToken']?.toString();
        final newRefresh = body['refreshToken']?.toString();
        if (newAccess != null &&
            newAccess.isNotEmpty &&
            newRefresh != null &&
            newRefresh.isNotEmpty) {
          if (!await isSameActiveSession()) {
            completer.complete(null);
            return null;
          }
          await _storage.saveTokens(
            access: newAccess,
            refresh: newRefresh,
            persist: false,
          );
          if (body['user'] is Map) {
            final user = UserModel.fromJson(
              Map<String, dynamic>.from(body['user'] as Map),
            ).toEntity();
            await _storage.saveUserJson(
              jsonEncode(user.toJson()),
              persist: false,
            );
          }
          completer.complete(newAccess);
          return newAccess;
        }
      }

      final status = refreshResponse.statusCode ?? 0;
      if ((status == 400 || status == 401 || status == 403) &&
          await isSameActiveSession()) {
        await _storage.clearSession();
        if (notifyOnExpired) _onSessionExpired?.call();
      }
      completer.complete(null);
      return null;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      // Só encerra a sessão se o servidor explicitamente rejeitou o refresh token da MESMA sessão ativa;
      // quedas temporárias de rede/timeout ou troca de usuário não devem deslogar o novo usuário.
      if (status == 400 || status == 401 || status == 403) {
        final currentRefresh = await _storage.getRefreshToken();
        if (!OfflineDemoSession.isActive &&
            sentRefreshToken != null &&
            currentRefresh != null &&
            currentRefresh == sentRefreshToken) {
          await _storage.clearSession();
          if (notifyOnExpired) _onSessionExpired?.call();
        }
      }
      completer.complete(null);
      return null;
    } catch (_) {
      completer.complete(null);
      return null;
    } finally {
      _refreshCompleter = null;
    }
  }

  Dio get instance => _dio;
}
