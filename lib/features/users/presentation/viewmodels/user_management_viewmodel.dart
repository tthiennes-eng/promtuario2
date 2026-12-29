import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';

/// Gerencia o cadastro e administração de usuários preservando filtros e ordem de busca (MED-12).
class UserManagementViewModel extends StateNotifier<AsyncValue<List<User>>> {
  UserManagementViewModel(this.ref) : super(const AsyncValue.loading()) {
    _init();
  }

  final Ref ref;
  UserRole? _activeRole;
  String? _activeQuery;
  int _requestSeq = 0;

  UserRole? get activeRole => _activeRole;
  String? get activeQuery => _activeQuery;

  Future<void> _init() async {
    await _loadCurrentFilters(showLoading: false);
  }

  Future<void> _loadCurrentFilters({bool showLoading = false}) async {
    if (!mounted) return;
    // Evita disparo de requisição HTTP não autenticada após logout (MED-12).
    if (ref.read(authViewModelProvider).user == null) {
      state = const AsyncValue.data(<User>[]);
      return;
    }

    final seq = ++_requestSeq;
    if (showLoading) {
      state = const AsyncValue.loading();
    }

    final role = _activeRole;
    final query = _activeQuery;
    final result = await AsyncValue.guard(() async {
      final repository = ref.read(userManagementRepositoryProvider);
      return await repository.getUsers(role: role, query: query);
    });

    if (!mounted || seq != _requestSeq) return;
    state = result;
  }

  Future<void> refresh() async {
    await _loadCurrentFilters(showLoading: true);
  }

  Future<void> search(String query) async {
    final trimmed = query.trim();
    _activeQuery = trimmed.isEmpty ? null : trimmed;
    await _loadCurrentFilters(showLoading: false);
  }

  Future<void> filterByRole(UserRole? role) async {
    _activeRole = role;
    await _loadCurrentFilters(showLoading: true);
  }

  Future<void> clearFilters() async {
    _activeRole = null;
    _activeQuery = null;
    await _loadCurrentFilters(showLoading: true);
  }

  Future<void> createUser(User user, String password) async {
    await ref.read(userManagementRepositoryProvider).createUser(user, password);
    ref.invalidate(activeUsersLookupProvider);
    if (!mounted) return;
    await _loadCurrentFilters(showLoading: false);
  }

  Future<void> toggleStatus(String userId, bool active) async {
    await ref.read(userManagementRepositoryProvider).toggleUserStatus(userId, active);
    ref.invalidate(activeUsersLookupProvider);
    if (!mounted) return;
    await _loadCurrentFilters(showLoading: false);
  }

  Future<void> updateRole(String userId, UserRole role) async {
    await ref.read(userManagementRepositoryProvider).updateUserRole(userId, role);
    ref.invalidate(activeUsersLookupProvider);
    if (!mounted) return;
    await _loadCurrentFilters(showLoading: false);
  }

  Future<String> resetPassword(String userId) async {
    final temporaryPassword =
        await ref.read(userManagementRepositoryProvider).resetPassword(userId);
    if (mounted) {
      await _loadCurrentFilters(showLoading: false);
    }
    return temporaryPassword;
  }

  Future<void> deleteUser(String userId) async {
    await ref.read(userManagementRepositoryProvider).deleteUser(userId);
    ref.invalidate(activeUsersLookupProvider);
    if (!mounted) return;
    await _loadCurrentFilters(showLoading: false);
  }
}

final userManagementViewModelProvider = StateNotifierProvider<UserManagementViewModel, AsyncValue<List<User>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  return UserManagementViewModel(ref);
});

/// Lista completa e sem filtros de usuários para seletores clínicos (Supervisor/Aluno),
/// isolada dos filtros da tela de Gestão de Usuários.
final activeUsersLookupProvider = FutureProvider.autoDispose<List<User>>((ref) async {
  ref.watch(serverIpProvider);
  final userId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  if (userId == null || userId.isEmpty) {
    return const <User>[];
  }
  final repository = ref.watch(userManagementRepositoryProvider);
  return repository.getUsers();
});
