import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/providers/sync_status_provider.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/network/notification_handler.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/statistical_studies_viewmodel.dart';

/// Estado da autenticação.
class AuthState {
  final User? user;
  final bool isLoading;
  final bool isLoggingOut;
  final String? errorMessage;
  final bool isInitialized;

  AuthState({
    this.user,
    this.isLoading = false,
    this.isLoggingOut = false,
    this.errorMessage,
    this.isInitialized = false,
  });

  AuthState copyWith({
    User? user,
    bool? isLoading,
    bool? isLoggingOut,
    String? errorMessage,
    bool clearError = false,
    bool? isInitialized,
  }) {
    return AuthState(
      user: user ?? this.user,
      isLoading: isLoading ?? this.isLoading,
      isLoggingOut: isLoggingOut ?? this.isLoggingOut,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      isInitialized: isInitialized ?? this.isInitialized,
    );
  }
}

/// Provider notifier responsável pela autenticação.
class AuthViewModel extends StateNotifier<AuthState> {
  AuthViewModel(this.ref) : super(AuthState()) {
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      final currentUser = state.user;
      if (currentUser != null && !currentUser.mustChangePassword && !OfflineDemoSession.isActive) {
        ref.read(notificationHandlerProvider).init();
        next.init();
      }
    });
  }

  final Ref ref;
  bool _isLoggingOut = false;

  void _resetSessionUiState() {
    ref.read(lastSyncTimeProvider.notifier).state = null;
    ref.read(statisticalFilterProvider.notifier).state = const StatisticalFilter();
    // Incrementar sessionEpochProvider reconstrói todos os ViewModels/providers de sessão
    // sem gerar CircularDependencyError (pois eles observam authViewModelProvider).
    ref.read(sessionEpochProvider.notifier).state++;
  }

  /// Verifica se existe uma sessão ativa (Token salvo).
  Future<void> checkAuth() async {
    final repository = ref.read(authRepositoryProvider);
    final user = await repository.getCurrentUser();
    if (!mounted) return;

    if (user != null) {
      state = state.copyWith(user: user, isInitialized: true, clearError: true);
      // Inicializa serviços de fundo somente quando o usuário não precisa trocar senha temporária
      if (!user.mustChangePassword) {
        ref.read(realtimeServiceProvider).init();
        ref.read(notificationHandlerProvider).init();
      }
    } else {
      state = state.copyWith(isInitialized: true);
    }
  }

  /// Entra em Modo Demo Offline para avaliação das funcionalidades sem necessidade de servidor.
  Future<void> loginOfflineDemo({UserRole role = UserRole.admin}) async {
    if (!OfflinePolicy.isOfflineModeEnabled) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'O Modo Demo Offline está disponível apenas nos computadores da clínica.',
      );
      return;
    }
    const allowDemo =
        kDebugMode || bool.fromEnvironment('ENABLE_OFFLINE_DEMO', defaultValue: false);
    if (!allowDemo) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'O Modo Demo Offline está desabilitado em builds de produção.',
      );
      return;
    }

    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await ref.read(realtimeServiceProvider).stop();
      OfflineDemoSession.isActive = true;
      final db = ref.read(databaseProvider);
      await OfflineDemoSeeder.seed(db, forRole: role);
      if (!mounted) return;
      ref.read(sessionEpochProvider.notifier).state++;
      state = AuthState(
        user: role == UserRole.aluno
            ? OfflineDemoSession.createDemoStudentUser()
            : OfflineDemoSession.createDemoUser(),
        isLoading: false,
        isInitialized: true,
      );
    } catch (e) {
      OfflineDemoSession.isActive = false;
      if (!mounted) return;
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'Não foi possível iniciar o Modo Demo Offline: $e',
      );
    }
  }

  /// Realiza o login, isola o cache local em PCs compartilhados e registra o evento na auditoria.
  Future<void> login(
    String email,
    String password, {
    bool rememberMe = true,
  }) async {
    state = state.copyWith(isLoading: true, clearError: true);

    // Garante que qualquer dado fictício de uma sessão Demo anterior seja limpo antes do login real
    if (OfflineDemoSession.isActive) {
      OfflineDemoSession.isActive = false;
    }
    final db = ref.read(databaseProvider);
    try {
      await OfflineDemoSeeder.cleanup(db);
    } catch (_) {}

    try {
      final repository = ref.read(authRepositoryProvider);
      final user = await repository.login(
        email,
        password,
        rememberMe: rememberMe,
      );

      // CRIT-07: Isola cache local e fila offline entre usuários diferentes em PCs compartilhados.
      final storage = ref.read(storageServiceProvider);
      if (!OfflinePolicy.isOfflineModeEnabled) {
        // Celulares operam somente online: garante zero dados residuais no aparelho.
        await db.clearSyncedUserCache(clearAll: true);
        await storage.savePendingQueueOwnerId(null);
        await OfflinePolicy.purgeMobileLocalArtifacts();
        ref.read(lastSyncTimeProvider.notifier).state = null;
        ref.read(statisticalFilterProvider.notifier).state = const StatisticalFilter();
      } else {
        final lastUserId = await storage.getLastUserId();
        final existingQueueOwner = await storage.getPendingQueueOwnerId();
        final hasPendingOffline = await db.hasUnsyncedLocalData();
        final switchedUser = lastUserId != null && lastUserId != user.id;

        if (switchedUser) {
          await db.clearSyncedUserCache(clearAll: false);
          if (hasPendingOffline) {
            // Mantém o proprietário original da fila pendente para que o Usuário B nunca
            // envie registros offline do Usuário A sob o JWT do Usuário B.
            if (existingQueueOwner == null || existingQueueOwner.isEmpty) {
              await storage.savePendingQueueOwnerId(lastUserId);
            }
          } else {
            await storage.savePendingQueueOwnerId(user.id);
          }
          ref.read(lastSyncTimeProvider.notifier).state = null;
          ref.read(statisticalFilterProvider.notifier).state = const StatisticalFilter();
        } else {
          if (!hasPendingOffline || existingQueueOwner == null || existingQueueOwner == user.id) {
            await storage.savePendingQueueOwnerId(user.id);
          }
        }
      }
      await storage.saveLastUserId(user.id);

      // Incrementa sessionEpochProvider para forçar recarga limpa dos providers .autoDispose
      ref.read(sessionEpochProvider.notifier).state++;

      // Define o usuário no estado IMEDIATAMENTE para liberar a tela
      state = state.copyWith(user: user, isLoading: false, clearError: true);

      // Dispara inicializações em segundo plano somente quando o usuário já tem senha definitiva,
      // de forma isolada para nunca contaminar um login já concluído com erro falso na UI.
      if (!user.mustChangePassword) {
        _startPostAuthBackgroundServices(user.id);
      }
    } on DioException catch (e) {
      String message = 'Falha na autenticação. Verifique suas credenciais.';
      final statusCode = e.response?.statusCode;
      final serverMsg = e.response?.data is Map
          ? (e.response!.data['message'] ?? e.response!.data['Message'])?.toString()
          : null;

      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.receiveTimeout) {
        message =
            'Não foi possível conectar ao servidor. Verifique se o backend está ativo e o IP configurado.';
      } else if (statusCode == 401) {
        message = (serverMsg != null && serverMsg.isNotEmpty)
            ? serverMsg
            : 'E-mail ou senha inválidos.';
      } else if (statusCode != null && statusCode >= 500) {
        message = (serverMsg != null && serverMsg.isNotEmpty)
            ? 'Erro no servidor ($statusCode): $serverMsg'
            : 'Erro interno no servidor ($statusCode). Verifique a conexão com o banco de dados PostgreSQL.';
      } else if (serverMsg != null && serverMsg.isNotEmpty) {
        message = serverMsg;
      }

      state = state.copyWith(
        isLoading: false,
        errorMessage: message,
      );
    } catch (e) {
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'Ocorreu um erro inesperado. Tente novamente mais tarde.',
      );
    }
  }

  void _startPostAuthBackgroundServices(String userId) {
    try {
      unawaited(ref.read(realtimeServiceProvider).init().catchError((_) {}));
    } catch (_) {}
    try {
      ref.read(notificationHandlerProvider).init();
    } catch (_) {}
    try {
      unawaited(ref.read(auditRepositoryProvider).registerAccess(userId, 'ACCESS').catchError((_) {}));
    } catch (_) {}
  }

  /// Realiza o logout, limpa o cache PHI sincronizado/e-mails locais e encerra serviços de fundo.
  Future<void> logout() async {
    if (_isLoggingOut) return;
    _isLoggingOut = true;

    final user = state.user;
    final wasDemo = OfflineDemoSession.isActive || OfflineDemoSession.isDemoUserId(user?.id);

    state = state.copyWith(isLoggingOut: true);

    try {
      if (wasDemo) {
        OfflineDemoSession.isActive = false;
        try {
          await OfflineDemoSeeder.cleanup(ref.read(databaseProvider));
        } catch (_) {}
        try {
          await ref
              .read(realtimeServiceProvider)
              .stop()
              .timeout(const Duration(seconds: 2));
        } catch (_) {}
        if (!mounted) return;
        state = AuthState(isInitialized: true);
        _resetSessionUiState();
        return;
      }

      // Dispara log de saída e encerramento de sessão com timeout estrito (<= 3s offline)
      final networkTeardown = <Future<void>>[
        if (user != null)
          ref
              .read(auditRepositoryProvider)
              .registerAccess(user.id, 'LOGOUT')
              .timeout(const Duration(milliseconds: 1500))
              .catchError((_) {}),
        ref
            .read(realtimeServiceProvider)
            .stop()
            .timeout(const Duration(milliseconds: 1500))
            .catchError((_) {}),
      ];
      await Future.wait(networkTeardown);

      try {
        await ref
            .read(authRepositoryProvider)
            .logout()
            .timeout(const Duration(milliseconds: 1500));
      } catch (_) {
        // Garante limpeza de tokens em memória mesmo se o timeout estourar antes do finally interno
        await ref.read(storageServiceProvider).clearSession();
      }

      // CRIT-07: Remove usersLocal e todos os registros PHI já sincronizados no PC compartilhado,
      // preservando eventual fila offline sob o pendingQueueOwnerId do usuário que está saindo.
      // Em celulares (modo offline desativado), limpa tudo incluindo artefatos temporários.
      try {
        final db = ref.read(databaseProvider);
        final storage = ref.read(storageServiceProvider);
        if (!OfflinePolicy.isOfflineModeEnabled) {
          await db.clearSyncedUserCache(clearAll: true);
          await storage.savePendingQueueOwnerId(null);
          await OfflinePolicy.purgeMobileLocalArtifacts();
        } else {
          await db.clearSyncedUserCache(clearAll: false);
          final hasPending = await db.hasUnsyncedLocalData();
          if (hasPending) {
            final currentOwner = await storage.getPendingQueueOwnerId();
            if ((currentOwner == null || currentOwner.isEmpty) && user != null) {
              await storage.savePendingQueueOwnerId(user.id);
            }
          } else {
            await storage.savePendingQueueOwnerId(null);
          }
        }
      } catch (_) {}

      if (!mounted) return;
      state = AuthState(isInitialized: true);
      _resetSessionUiState();
    } finally {
      _isLoggingOut = false;
      if (mounted && state.isLoggingOut) {
        state = AuthState(isInitialized: true);
      }
    }
  }

  /// Solicita redefinição de senha via backend.
  Future<String> requestPasswordReset(String email) async {
    final api = ref.read(apiClientProvider);
    final response = await api.instance.post('auth/forgot-password', data: {'email': email.trim()});
    if (response.data is Map && response.data['message'] != null) {
      return response.data['message'].toString();
    }
    return 'Solicitação registrada com sucesso.';
  }

  /// Altera a senha do usuário autenticado, renovando os tokens e reconectando serviços em tempo real.
  Future<void> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    if (OfflineDemoSession.isActive) {
      throw Exception('Alteração de senha indisponível no Modo Demo Offline.');
    }
    final repository = ref.read(authRepositoryProvider);
    final updatedUser = await repository.changePassword(
      currentPassword: currentPassword,
      newPassword: newPassword,
    );
    if (!mounted) return;
    state = state.copyWith(user: updatedUser, clearError: true);
    if (!updatedUser.mustChangePassword) {
      try {
        ref.read(notificationHandlerProvider).init();
      } catch (_) {}
      try {
        unawaited(ref.read(auditRepositoryProvider).registerAccess(updatedUser.id, 'ACCESS').catchError((_) {}));
      } catch (_) {}
      // Reconecta SignalR com o novo token de sessão após revogação das conexões anteriores
      try {
        unawaited(ref.read(realtimeServiceProvider).stop().then((_) {
          if (mounted && state.user != null && !state.user!.mustChangePassword) {
            ref.read(realtimeServiceProvider).init();
          }
        }).catchError((_) {}));
      } catch (_) {}
    }
  }

  /// Marca a inicialização como concluída em caso de falha na restauração da sessão.
  void markInitialized() {
    state = state.copyWith(isInitialized: true);
  }

  /// Encerra o estado autenticado quando o refresh token expira.
  void handleSessionExpired() {
    if (OfflineDemoSession.isActive || OfflineDemoSession.isDemoUserId(state.user?.id)) {
      return;
    }
    final expiringUser = state.user;
    unawaited(ref.read(realtimeServiceProvider).stop().catchError((_) {}));
    if (!OfflinePolicy.isOfflineModeEnabled) {
      unawaited(
        ref.read(databaseProvider).clearSyncedUserCache(clearAll: true).catchError((_) {}),
      );
      unawaited(
        ref.read(storageServiceProvider).savePendingQueueOwnerId(null).catchError((_) {}),
      );
      unawaited(OfflinePolicy.purgeMobileLocalArtifacts().catchError((_) {}));
    } else {
      unawaited(_cleanupDesktopOnSessionExpired(expiringUser));
    }
    if (expiringUser != null) {
      state = AuthState(
        isInitialized: true,
        errorMessage: 'Sua sessão expirou. Faça login novamente.',
      );
      _resetSessionUiState();
    }
  }

  Future<void> _cleanupDesktopOnSessionExpired(User? expiringUser) async {
    try {
      final db = ref.read(databaseProvider);
      final storage = ref.read(storageServiceProvider);
      await db.clearSyncedUserCache(clearAll: false);
      if (expiringUser != null && await db.hasUnsyncedLocalData()) {
        final currentOwner = await storage.getPendingQueueOwnerId();
        if (currentOwner == null || currentOwner.isEmpty) {
          await storage.savePendingQueueOwnerId(expiringUser.id);
        }
      }
    } catch (_) {}
  }
}

/// Provider para criar a instância do AuthViewModel.
final authViewModelProvider = StateNotifierProvider<AuthViewModel, AuthState>((ref) {
  final vm = AuthViewModel(ref);
  ref.listen<int>(sessionExpiredSignalProvider, (prev, next) {
    if (prev != null && next > prev) {
      vm.handleSessionExpired();
    }
  });
  return vm;
});
