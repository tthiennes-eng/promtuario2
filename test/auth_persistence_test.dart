import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/auth/data/repositories/auth_repository.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/main.dart';

class _InMemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> backing;
  _InMemorySecureStorage(this.backing);

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      backing.remove(key);
    } else {
      backing[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    return backing[key];
  }

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    backing.remove(key);
  }
}

class _FakeApiClient extends ApiClient {
  _FakeApiClient(StorageService storage, this._dio) : super(storage, '127.0.0.1');

  final Dio _dio;

  @override
  Dio get instance => _dio;
}

Dio _buildMockDio({
  required int meStatusCode,
  int refreshStatusCode = 200,
}) {
  final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:5000/api/'));
  dio.interceptors.add(
    InterceptorsWrapper(
      onRequest: (options, handler) {
        if (options.path.endsWith('auth/login')) {
          return handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'accessToken': 'access-123',
                'refreshToken': 'refresh-123',
                'user': {
                  'id': 'u-1',
                  'name': 'Administrador Inicial',
                  'email': 'admin@odontoclinica.edu.br',
                  'role': 'admin',
                },
              },
            ),
          );
        }
        if (options.path.endsWith('auth/me')) {
          if (meStatusCode == 200) {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'id': 'u-1',
                  'name': 'Administrador Inicial',
                  'email': 'admin@odontoclinica.edu.br',
                  'role': 'admin',
                },
              ),
            );
          }
          return handler.reject(
            DioException(
              requestOptions: options,
              response: Response(
                requestOptions: options,
                statusCode: meStatusCode,
              ),
              type: DioExceptionType.badResponse,
            ),
          );
        }
        if (options.path.endsWith('auth/refresh')) {
          if (refreshStatusCode == 200) {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'accessToken': 'access-456',
                  'refreshToken': 'refresh-456',
                  'user': {
                    'id': 'u-1',
                    'name': 'Administrador Inicial',
                    'email': 'admin@odontoclinica.edu.br',
                    'role': 'admin',
                  },
                },
              ),
            );
          }
          return handler.reject(
            DioException(
              requestOptions: options,
              response: Response(
                requestOptions: options,
                statusCode: refreshStatusCode,
              ),
              type: DioExceptionType.badResponse,
            ),
          );
        }
        if (options.path.endsWith('auth/logout')) {
          return handler.resolve(
            Response(requestOptions: options, statusCode: 204),
          );
        }
        return handler.next(options);
      },
    ),
  );
  return dio;
}

void main() {
  test('rememberMe=true saves only email on disk, keeps tokens in memory, and never auto-restores after restart', () async {
    final disk = <String, String>{};
    final storage1 = StorageService(_InMemorySecureStorage(disk));
    final repo1 = AuthRepository(_FakeApiClient(storage1, _buildMockDio(meStatusCode: 200)), storage1);

    final loggedIn = await repo1.login('admin@odontoclinica.edu.br', 'admin123', rememberMe: true);
    expect(loggedIn.email, 'admin@odontoclinica.edu.br');
    expect(await storage1.getAccessToken(), 'access-123');
    expect(await storage1.getRefreshToken(), 'refresh-123');
    expect(disk['access_token'], isNull);
    expect(disk['refresh_token'], isNull);
    expect(disk['saved_user'], isNull);
    expect(disk['saved_password'], isNull);
    expect(disk['remember_me'], 'true');
    expect(disk['saved_email'], 'admin@odontoclinica.edu.br');

    // Na mesma execução (memória ativa), getCurrentUser valida a sessão atual via /auth/me
    final activeUser = await repo1.getCurrentUser();
    expect(activeUser, isNotNull);
    expect(activeUser!.email, 'admin@odontoclinica.edu.br');
    expect(disk['saved_user'], isNull);

    // Simula reabrir o aplicativo (nova instância de StorageService com mesmo armazenamento em disco)
    final storage2 = StorageService(_InMemorySecureStorage(disk));
    final repo2 = AuthRepository(_FakeApiClient(storage2, _buildMockDio(meStatusCode: 200)), storage2);

    final restored = await repo2.getCurrentUser();
    expect(restored, isNull);
    expect(await storage2.getSavedEmail(), 'admin@odontoclinica.edu.br');
  });

  test('in-memory refresh updates tokens without writing them to disk', () async {
    final disk = <String, String>{};
    final storage = StorageService(_InMemorySecureStorage(disk));
    final repo = AuthRepository(_FakeApiClient(storage, _buildMockDio(meStatusCode: 404, refreshStatusCode: 200)), storage);

    await repo.login('admin@odontoclinica.edu.br', 'admin123', rememberMe: true);

    final activeUser = await repo.getCurrentUser();
    expect(activeUser, isNotNull);
    expect(activeUser!.email, 'admin@odontoclinica.edu.br');
    expect(await storage.getAccessToken(), 'access-456');
    expect(disk['access_token'], isNull);
    expect(disk['refresh_token'], isNull);
    expect(disk['saved_user'], isNull);
  });

  test('rememberMe=false keeps tokens in memory only, clears saved email, and does not restore after restart', () async {
    final disk = <String, String>{};
    final storage1 = StorageService(_InMemorySecureStorage(disk));
    final repo1 = AuthRepository(_FakeApiClient(storage1, _buildMockDio(meStatusCode: 200)), storage1);

    await repo1.login('admin@odontoclinica.edu.br', 'admin123', rememberMe: false);
    expect(await storage1.getAccessToken(), 'access-123');
    expect(disk['access_token'], isNull);
    expect(disk['refresh_token'], isNull);
    expect(disk['saved_email'], isNull);
    expect(disk['remember_me'], 'false');

    // Simula reabrir o aplicativo
    final storage2 = StorageService(_InMemorySecureStorage(disk));
    final repo2 = AuthRepository(_FakeApiClient(storage2, _buildMockDio(meStatusCode: 200)), storage2);

    final restored = await repo2.getCurrentUser();
    expect(restored, isNull);
  });

  test('401 on /auth/me clears active in-memory session and returns null', () async {
    final disk = <String, String>{};
    final storage = StorageService(_InMemorySecureStorage(disk));
    final repoLogin = AuthRepository(_FakeApiClient(storage, _buildMockDio(meStatusCode: 200)), storage);

    await repoLogin.login('admin@odontoclinica.edu.br', 'admin123', rememberMe: true);
    expect(await storage.getAccessToken(), 'access-123');

    final repoMe401 = AuthRepository(_FakeApiClient(storage, _buildMockDio(meStatusCode: 401)), storage);
    final restored = await repoMe401.getCurrentUser();
    expect(restored, isNull);
    expect(await storage.getAccessToken(), isNull);
    expect(disk['access_token'], isNull);
  });

  testWidgets('OdontoClinicaApp opens on LoginScreen, purges legacy persisted tokens, never auto-logs in, and pre-fills only email', (tester) async {
    tester.view.physicalSize = const Size(1280, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final disk = <String, String>{
      'remember_me': 'true',
      'saved_email': 'admin@odontoclinica.edu.br',
      'saved_password': 'admin123',
      'access_token': 'legacy-access-token',
      'refresh_token': 'legacy-refresh-token',
      'saved_user': '{"id":"u-1","name":"Admin","email":"admin@odontoclinica.edu.br","role":"admin"}',
    };
    final storage = StorageService(_InMemorySecureStorage(disk));

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storageServiceProvider.overrideWithValue(storage),
        ],
        child: const OdontoClinicaApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('SIGOdonto'), findsOneWidget);
    expect(find.text('Sistema Integrado de Gestão Odontológica — UFMA'), findsOneWidget);
    expect(find.text('Bem-vindo de volta'), findsOneWidget);
    expect(find.text('Entrar no Sistema'), findsOneWidget);
    expect(
      find.text('Entrar em Modo Teste (Offline)'),
      kDemoOfflineMode ? findsOneWidget : findsNothing,
    );
    expect(find.text('Lembrar e-mail'), findsOneWidget);
    expect(find.text('admin@odontoclinica.edu.br'), findsOneWidget);
    expect(find.text('admin123'), findsNothing);
    expect(disk['saved_password'], isNull);
    expect(disk['access_token'], isNull);
    expect(disk['refresh_token'], isNull);
    expect(disk['saved_user'], isNull);
  });

  test('offline demo session survives handleSessionExpired without returning to login', () {
    final container = ProviderContainer();
    addTearDown(container.dispose);

    final notifier = container.read(authViewModelProvider.notifier);
    notifier.loginOfflineDemo();

    if (kDemoOfflineMode) {
      expect(container.read(authViewModelProvider).user?.id, kDemoOfflineUserId);
      notifier.handleSessionExpired();
      expect(container.read(authViewModelProvider).user?.id, kDemoOfflineUserId);
    } else {
      expect(container.read(authViewModelProvider).user, isNull);
    }
  });
}
