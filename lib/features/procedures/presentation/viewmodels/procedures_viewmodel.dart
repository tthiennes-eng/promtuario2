import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/core/providers/providers.dart';

/// Gerencia os procedimentos disponíveis.
class ProceduresViewModel extends StateNotifier<AsyncValue<List<Procedure>>> {
  ProceduresViewModel(this.ref) : super(const AsyncValue.loading()) {
    _init();
  }

  final Ref ref;

  bool _isConfirmedLoggedOut() {
    final auth = ref.read(authViewModelProvider);
    return (auth.isLoggingOut || (auth.isInitialized && auth.user == null)) &&
        !OfflineDemoSession.isActive;
  }

  Future<void> _init() async {
    if (_isConfirmedLoggedOut()) {
      state = const AsyncValue.data([]);
      return;
    }
    final result = await AsyncValue.guard(() => _fetchProcedures());
    if (!mounted) return;
    state = result;
  }

  Future<List<Procedure>> _fetchProcedures() async {
    final repository = ref.read(proceduresRepositoryProvider);
    return await repository.getAllProcedures();
  }

  /// Recarrega a lista de procedimentos.
  Future<void> refresh() async {
    if (!mounted) return;
    if (_isConfirmedLoggedOut()) {
      state = const AsyncValue.data([]);
      return;
    }
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() => _fetchProcedures());
    if (!mounted) return;
    state = result;
  }
}

/// Provider para criar a instância do ProceduresViewModel.
final proceduresViewModelProvider = StateNotifierProvider<ProceduresViewModel, AsyncValue<List<Procedure>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  return ProceduresViewModel(ref);
});
