import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';

/// Gerencia o cadastro e administração de usuários.
class UserManagementViewModel extends StateNotifier<AsyncValue<List<User>>> {
  UserManagementViewModel(this.ref) : super(const AsyncValue.loading()) {
    _init();
  }

  final Ref ref;

  Future<void> _init() async {
    final result = await AsyncValue.guard(() => _fetchUsers());
    if (!mounted) return;
    state = result;
  }

  Future<List<User>> _fetchUsers({UserRole? role, String? query}) async {
    final repository = ref.read(userManagementRepositoryProvider);
    return await repository.getUsers(role: role, query: query);
  }

  Future<void> refresh() async {
    if (!mounted) return;
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() => _fetchUsers());
    if (!mounted) return;
    state = result;
  }

  Future<void> search(String query) async {
    final result = await AsyncValue.guard(() => _fetchUsers(query: query));
    if (!mounted) return;
    state = result;
  }

  Future<void> filterByRole(UserRole? role) async {
    final result = await AsyncValue.guard(() => _fetchUsers(role: role));
    if (!mounted) return;
    state = result;
  }

  Future<void> createUser(User user, String password) async {
    await ref.read(userManagementRepositoryProvider).createUser(user, password);
    final result = await AsyncValue.guard(() => _fetchUsers());
    if (!mounted) return;
    state = result;
  }

  Future<void> toggleStatus(String userId, bool active) async {
    await ref.read(userManagementRepositoryProvider).toggleUserStatus(userId, active);
    final result = await AsyncValue.guard(() => _fetchUsers());
    if (!mounted) return;
    state = result;
  }

  Future<void> updateRole(String userId, UserRole role) async {
    await ref.read(userManagementRepositoryProvider).updateUserRole(userId, role);
    final result = await AsyncValue.guard(() => _fetchUsers());
    if (!mounted) return;
    state = result;
  }
}

final userManagementViewModelProvider = StateNotifierProvider<UserManagementViewModel, AsyncValue<List<User>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return UserManagementViewModel(ref);
});
