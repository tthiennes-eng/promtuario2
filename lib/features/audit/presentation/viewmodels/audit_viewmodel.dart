import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/audit/domain/entities/audit_log.dart';
import 'package:promt/core/providers/providers.dart';

/// Gerencia os logs de auditoria (LGPD).
class AuditViewModel extends StateNotifier<AsyncValue<List<AuditLog>>> {
  AuditViewModel(this.ref) : super(const AsyncValue.loading()) {
    _init();
  }

  final Ref ref;

  Future<void> _init() async {
    final result = await AsyncValue.guard(() => _fetchLogs());
    if (!mounted) return;
    state = result;
  }

  Future<List<AuditLog>> _fetchLogs({String? userId, String? action}) async {
    final repository = ref.read(auditRepositoryProvider);
    return await repository.getLogs(userId: userId, action: action);
  }

  /// Recarrega os logs de auditoria.
  Future<void> refresh() async {
    if (!mounted) return;
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() => _fetchLogs());
    if (!mounted) return;
    state = result;
  }

  /// Filtra logs por usuário.
  Future<void> filterByUser(String userId) async {
    if (!mounted) return;
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() => _fetchLogs(userId: userId));
    if (!mounted) return;
    state = result;
  }
}

/// Provider para criar a instância do AuditViewModel.
final auditViewModelProvider = StateNotifierProvider<AuditViewModel, AsyncValue<List<AuditLog>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return AuditViewModel(ref);
});
