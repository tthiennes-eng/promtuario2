import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/network/sync_service.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/core/widgets/sync_now_button.dart';
import 'package:promt/features/audit/data/repositories/audit_repository.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';

class _MemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> _store = {};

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
      _store.remove(key);
    } else {
      _store[key] = value;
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
  }) async =>
      _store[key];

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      _store.remove(key);
}

class _FakeApiClient extends ApiClient {
  _FakeApiClient(StorageService storage, this._dio) : super(storage, '127.0.0.1');
  final Dio _dio;

  @override
  Dio get instance => _dio;
}

class _NoopRealtimeService extends RealtimeService {
  _NoopRealtimeService(StorageService storage) : super(storage, '127.0.0.1');
  int initCalls = 0;

  @override
  Future<void> init() async {
    initCalls++;
  }

  @override
  Future<void> stop() async {}
}

class _StaticAuthViewModel extends AuthViewModel {
  _StaticAuthViewModel(super.ref, User? initialUser) {
    state = AuthState(user: initialUser, isInitialized: true);
  }
}

void main() {
  tearDown(() {
    OfflineDemoSession.isActive = false;
  });

  group('SyncService.syncNow()', () {
    test('pulls new patient added on another computer into local SQLite and reconnects SignalR', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final storage = StorageService(_MemorySecureStorage());
      await storage.saveTokens(access: 'token-abc', refresh: 'ref-abc', persist: false);

      final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:5000/api/'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final path = options.path.toLowerCase();
            if (path.contains('clinics')) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: [
                    {
                      'id': '11111111-1111-4111-8111-111111111111',
                      'name': 'Clinica I',
                      'isActive': true,
                    },
                  ],
                ),
              );
            }
            if (path.contains('patients')) {
              return handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 200,
                  data: {
                    'items': [
                      {
                        'id': '22222222-2222-4222-8222-222222222222',
                        'fullName': 'Paciente Adicionado no Outro PC',
                        'cpf': '12345678901',
                        'birthDate': '1992-05-10T00:00:00Z',
                        'createdAt': '2026-12-04T10:00:00Z',
                        'lgpdConsent': true,
                      },
                    ],
                  },
                ),
              );
            }
            if (path.contains('appointments') || path.contains('users')) {
              return handler.resolve(
                Response(requestOptions: options, statusCode: 200, data: const []),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: const []),
            );
          },
        ),
      );

      final realtime = _NoopRealtimeService(storage);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(storage),
          apiClientProvider.overrideWithValue(_FakeApiClient(storage, dio)),
          realtimeServiceProvider.overrideWithValue(realtime),
        ],
      );
      addTearDown(container.dispose);

      // Antes de clicar em sincronizar, o SQLite deste PC está vazio
      expect(await db.select(db.patientsLocal).get(), isEmpty);

      final result = await container.read(syncServiceProvider).syncNow();

      expect(result.success, isTrue);
      expect(result.patientsCount, 1);
      expect(realtime.initCalls, greaterThanOrEqualTo(1));

      // Depois de sincronizar, o paciente criado no outro PC já está salvo localmente
      final localPatients = await db.select(db.patientsLocal).get();
      expect(localPatients.length, 1);
      expect(localPatients.first.fullName, 'Paciente Adicionado no Outro PC');
      expect(localPatients.first.isSynced, isTrue);
    });

    test('returns failure with clear message when server is unreachable', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final storage = StorageService(_MemorySecureStorage());
      await storage.saveTokens(access: 'token-abc', refresh: 'ref-abc', persist: false);

      final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:5000/api/'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) => handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.connectionError,
              message: 'Connection refused',
            ),
          ),
        ),
      );

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(storage),
          apiClientProvider.overrideWithValue(_FakeApiClient(storage, dio)),
          realtimeServiceProvider.overrideWithValue(_NoopRealtimeService(storage)),
        ],
      );
      addTearDown(container.dispose);

      final result = await container.read(syncServiceProvider).syncNow();

      expect(result.success, isFalse);
      expect(result.errorMessage, contains('Não foi possível conectar ao servidor'));
    });

    test('does not hit network in Offline Demo mode', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final storage = StorageService(_MemorySecureStorage());
      OfflineDemoSession.isActive = true;

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(storage),
          realtimeServiceProvider.overrideWithValue(_NoopRealtimeService(storage)),
        ],
      );
      addTearDown(container.dispose);

      final result = await container.read(syncServiceProvider).syncNow();
      expect(result.success, isFalse);
      expect(result.isOfflineDemo, isTrue);
    });
  });

  group('SyncNowButton widget', () {
    testWidgets('renders Sincronizar button for authenticated user and hides in Offline Demo mode', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = StorageService(_MemorySecureStorage());
      const realUser = User(
        id: '33333333-3333-4333-8333-333333333333',
        name: 'Prof. Teste',
        email: 'prof@ufma.br',
        role: UserRole.professor,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            storageServiceProvider.overrideWithValue(storage),
            authViewModelProvider.overrideWith((ref) => _StaticAuthViewModel(ref, realUser)),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: Center(child: SyncNowButton()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sincronizar'), findsOneWidget);

      // Em Modo Demo Offline o botão fica oculto
      OfflineDemoSession.isActive = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            storageServiceProvider.overrideWithValue(storage),
            authViewModelProvider.overrideWith(
              (ref) => _StaticAuthViewModel(ref, OfflineDemoSession.createDemoUser()),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: Center(child: SyncNowButton()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Sincronizar'), findsNothing);
    });
  });

  group('AuditRepository pending sync fix', () {
    test('registerAccess sends directly when online without leaving a pending auditLocal row, and queues only on connectivity error', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = StorageService(_MemorySecureStorage());

      var shouldFailConnection = false;
      var return404 = false;
      final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:5000/api/'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (shouldFailConnection) {
              return handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.connectionError,
                ),
              );
            }
            if (return404) {
              return handler.reject(
                DioException(
                  requestOptions: options,
                  type: DioExceptionType.badResponse,
                  response: Response(requestOptions: options, statusCode: 404),
                ),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 201, data: const {}),
            );
          },
        ),
      );

      final repo = AuditRepository(_FakeApiClient(storage, dio), db);

      // Online: envia direto sem criar pendência local
      await repo.registerAccess('user-1', 'USER_LOGIN');
      expect(await db.select(db.auditLocal).get(), isEmpty);

      // Erro de conexão: enfileira localmente como pendente
      shouldFailConnection = true;
      await repo.registerAccess('user-1', 'USER_LOGIN');
      final queued = await db.select(db.auditLocal).get();
      expect(queued.length, 1);
      expect(queued.first.isSynced, isFalse);

      // Resposta 404 permanente no servidor: syncPendingAccess retorna true para descartar pendência presa
      shouldFailConnection = false;
      return404 = true;
      expect(await repo.syncPendingAccess('user-1', 'USER_LOGIN'), isTrue);
    });
  });
}
