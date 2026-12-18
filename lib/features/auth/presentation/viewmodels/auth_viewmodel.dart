import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/network/notification_handler.dart';
import 'package:promt/core/network/realtime_service.dart';

/// Estado da autenticação.
class AuthState {
  final User? user;
  final bool isLoading;
  final String? errorMessage;
  final bool isInitialized;

  AuthState({
    this.user, 
    this.isLoading = false, 
    this.errorMessage,
    this.isInitialized = false,
  });

  AuthState copyWith({
    User? user, 
    bool? isLoading, 
    String? errorMessage,
    bool clearError = false,
    bool? isInitialized,
  }) {
    return AuthState(
      user: user ?? this.user,
      isLoading: isLoading ?? this.isLoading,
      errorMessage: clearError ? null : (errorMessage ?? this.errorMessage),
      isInitialized: isInitialized ?? this.isInitialized,
    );
  }
}

/// Provider notifier responsável pela autenticação.
class AuthViewModel extends StateNotifier<AuthState> {
  AuthViewModel(this.ref) : super(AuthState()) {
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      if (state.user != null && !OfflineDemoSession.isActive) {
        ref.read(notificationHandlerProvider).init();
        next.init();
      }
    });
  }

  final Ref ref;

  /// Verifica se existe uma sessão ativa (Token salvo).
  Future<void> checkAuth() async {
    final repository = ref.read(authRepositoryProvider);
    final user = await repository.getCurrentUser();
    
    if (user != null) {
      state = state.copyWith(user: user, isInitialized: true, clearError: true);
      // Inicializa serviços de fundo sem bloquear a entrada do usuário
      ref.read(realtimeServiceProvider).init();
      ref.read(notificationHandlerProvider).init();
    } else {
      state = state.copyWith(isInitialized: true);
    }
  }

  /// Entra em Modo Demo Offline para avaliação das funcionalidades sem necessidade de servidor.
  Future<void> loginOfflineDemo({UserRole role = UserRole.admin}) async {
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      await ref.read(realtimeServiceProvider).stop();
      OfflineDemoSession.isActive = true;
      final db = ref.read(databaseProvider);
      await OfflineDemoSeeder.seed(db, forRole: role);
      state = AuthState(
        user: role == UserRole.aluno
            ? OfflineDemoSession.createDemoStudentUser()
            : OfflineDemoSession.createDemoUser(),
        isLoading: false,
        isInitialized: true,
      );
    } catch (e) {
      OfflineDemoSession.isActive = false;
      state = state.copyWith(
        isLoading: false,
        errorMessage: 'Não foi possível iniciar o Modo Demo Offline: $e',
      );
    }
  }

  /// Realiza o login e registra o evento na auditoria.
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
    try {
      await OfflineDemoSeeder.cleanup(ref.read(databaseProvider));
    } catch (_) {}
    
    try {
      final repository = ref.read(authRepositoryProvider);
      final user = await repository.login(
        email,
        password,
        rememberMe: rememberMe,
      );
      
      // Define o usuário no estado IMEDIATAMENTE para liberar a tela
      state = state.copyWith(user: user, isLoading: false, clearError: true);

      // Dispara inicializações em segundo plano (Background)
      // Não usamos 'await' aqui para não travar o carregamento do login
      ref.read(realtimeServiceProvider).init();
      ref.read(notificationHandlerProvider).init();
      ref.read(auditRepositoryProvider).registerAccess(user.id, 'USER_LOGIN');
      
    } on DioException catch (e) {
      String message = 'Falha na autenticação. Verifique suas credenciais.';
      final statusCode = e.response?.statusCode;
      final serverMsg = e.response?.data is Map
          ? (e.response!.data['message'] ?? e.response!.data['Message'])?.toString()
          : null;

      if (e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.receiveTimeout) {
        message = 'Não foi possível conectar ao servidor. Verifique se o backend está ativo e o IP configurado.';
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
        errorMessage: 'Ocorreu um erro inesperado. Tente novamente mais tarde.'
      );
    }
  }

  /// Realiza o logout e encerra os serviços de fundo.
  Future<void> logout() async {
    final user = state.user;
    final wasDemo = OfflineDemoSession.isActive || OfflineDemoSession.isDemoUserId(user?.id);

    if (wasDemo) {
      OfflineDemoSession.isActive = false;
      try {
        await OfflineDemoSeeder.cleanup(ref.read(databaseProvider));
      } catch (_) {}
      await ref.read(realtimeServiceProvider).stop();
      state = AuthState(isInitialized: true);
      return;
    }

    try {
      if (user != null) {
        try {
          await ref.read(auditRepositoryProvider).registerAccess(user.id, 'USER_LOGOUT');
        } catch (_) {}
      }

      try {
        await ref.read(realtimeServiceProvider).stop();
      } catch (_) {}

      try {
        await ref.read(authRepositoryProvider).logout();
      } catch (_) {}
    } finally {
      state = AuthState(isInitialized: true);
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

  /// Marca a inicialização como concluída em caso de falha na restauração da sessão.
  void markInitialized() {
    state = state.copyWith(isInitialized: true);
  }

  /// Encerra o estado autenticado quando o refresh token expira.
  void handleSessionExpired() {
    if (OfflineDemoSession.isActive || OfflineDemoSession.isDemoUserId(state.user?.id)) {
      return;
    }
    unawaited(ref.read(realtimeServiceProvider).stop().catchError((_) {}));
    if (state.user != null) {
      state = AuthState(
        isInitialized: true,
        errorMessage: 'Sua sessão expirou. Faça login novamente.',
      );
    }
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
