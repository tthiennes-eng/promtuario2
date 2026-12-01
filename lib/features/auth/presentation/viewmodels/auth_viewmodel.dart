import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:dio/dio.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/network/notification_handler.dart';
import 'package:promt/core/network/realtime_service.dart';

/// Habilita o botão de entrada offline sem backend apenas em builds geradas com
/// `--dart-define=DEMO_OFFLINE=true`. Em builds normais permanece sempre `false`.
const bool kDemoOfflineMode = bool.fromEnvironment(
  'DEMO_OFFLINE',
  defaultValue: false,
);

/// Identificador fixo do usuário temporário usado em modo teste offline.
const String kDemoOfflineUserId = '00000000-0000-4000-8000-000000000001';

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
      if (state.user != null) {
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

  /// Realiza o login e registra o evento na auditoria.
  Future<void> login(
    String email,
    String password, {
    bool rememberMe = true,
  }) async {
    state = state.copyWith(isLoading: true, clearError: true);
    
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

  /// Entra em modo demonstração/teste offline (habilitado apenas quando compilado com --dart-define=DEMO_OFFLINE=true).
  void loginOfflineDemo() {
    if (!kDemoOfflineMode) return;
    state = state.copyWith(
      user: User(
        id: kDemoOfflineUserId,
        name: 'Usuário Teste (Offline)',
        email: 'teste.offline@sigodonto.ufma.br',
        role: UserRole.admin,
      ),
      isLoading: false,
      isInitialized: true,
      clearError: true,
    );
  }

  /// Realiza o logout e encerra os serviços de fundo.
  Future<void> logout() async {
    final user = state.user;
    final isOfflineDemo = user?.id == kDemoOfflineUserId;
    if (user != null && !isOfflineDemo) {
      await ref.read(auditRepositoryProvider).registerAccess(user.id, 'USER_LOGOUT');
    }

    if (!isOfflineDemo) {
      final repository = ref.read(authRepositoryProvider);
      await ref.read(realtimeServiceProvider).stop();
      await repository.logout();
    }

    state = AuthState(isInitialized: true);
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
    if (state.user != null && state.user!.id != kDemoOfflineUserId) {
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
