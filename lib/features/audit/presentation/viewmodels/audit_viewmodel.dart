import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/audit/domain/entities/audit_log.dart';
import 'package:promt/core/providers/providers.dart';

/// Gerencia os logs de auditoria (LGPD) com paginação real (MED-11).
class AuditViewModel extends StateNotifier<AsyncValue<List<AuditLog>>> {
  AuditViewModel(this.ref) : super(const AsyncValue.loading()) {
    _init();
  }

  final Ref ref;
  static const int _pageSize = 50;

  int _currentPage = 1;
  int _totalCount = 0;
  bool _isLoadingMore = false;
  String? _activeUserId;
  String? _activeAction;

  int get totalCount => _totalCount;
  bool get isLoadingMore => _isLoadingMore;
  bool get hasMore {
    final loaded = state.valueOrNull?.length ?? 0;
    return loaded < _totalCount;
  }

  bool _canAccessAudit() {
    final user = ref.read(authViewModelProvider).user;
    return user != null && user.role == UserRole.admin;
  }

  Future<void> _init() async {
    if (!_canAccessAudit()) {
      _totalCount = 0;
      state = const AsyncValue.data(<AuditLog>[]);
      return;
    }
    await _loadPage(page: 1, append: false);
  }

  Future<void> _loadPage({required int page, required bool append}) async {
    if (!mounted) return;
    if (!_canAccessAudit()) {
      _totalCount = 0;
      state = const AsyncValue.data(<AuditLog>[]);
      return;
    }
    if (!append) {
      state = const AsyncValue.loading();
    } else {
      if (_isLoadingMore || !hasMore) return;
      _isLoadingMore = true;
    }

    try {
      final repository = ref.read(auditRepositoryProvider);
      final result = await repository.getLogsPage(
        userId: _activeUserId,
        action: _activeAction,
        page: page,
        pageSize: _pageSize,
      );
      if (!mounted) return;
      _currentPage = result.page;
      _totalCount = result.total;
      if (append) {
        final existing = state.valueOrNull ?? const <AuditLog>[];
        final seen = existing.map((e) => e.id).toSet();
        final merged = [
          ...existing,
          ...result.items.where((item) => !seen.contains(item.id)),
        ];
        state = AsyncValue.data(merged);
      } else {
        state = AsyncValue.data(result.items);
      }
    } catch (e, st) {
      if (!mounted) return;
      if (!append) {
        state = AsyncValue.error(e, st);
      } else {
        rethrow;
      }
    } finally {
      _isLoadingMore = false;
    }
  }

  /// Recarrega os logs de auditoria preservando os filtros ativos.
  Future<void> refresh() async {
    await _loadPage(page: 1, append: false);
  }

  /// Carrega a próxima página de logs da API.
  Future<void> loadMore() async {
    await _loadPage(page: _currentPage + 1, append: true);
  }

  /// Filtra logs por usuário.
  Future<void> filterByUser(String? userId) async {
    _activeUserId = (userId != null && userId.trim().isNotEmpty) ? userId.trim() : null;
    await _loadPage(page: 1, append: false);
  }

  /// Filtra logs por ação.
  Future<void> filterByAction(String? action) async {
    _activeAction = (action != null && action.trim().isNotEmpty) ? action.trim() : null;
    await _loadPage(page: 1, append: false);
  }
}

/// Provider para criar a instância do AuditViewModel.
final auditViewModelProvider = StateNotifierProvider<AuditViewModel, AsyncValue<List<AuditLog>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  return AuditViewModel(ref);
});
