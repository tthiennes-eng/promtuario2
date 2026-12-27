import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import '../viewmodels/user_management_viewmodel.dart';
import '../../../auth/domain/entities/user.dart';
import '../../../auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

/// Tela de gestão de usuários do sistema.
/// Apenas acessível por Administradores e Coordenadores.
class UserListScreen extends ConsumerStatefulWidget {
  const UserListScreen({super.key});

  @override
  ConsumerState<UserListScreen> createState() => _UserListScreenState();
}

class _UserListScreenState extends ConsumerState<UserListScreen> {
  Timer? _searchDebounce;
  final _searchController = TextEditingController();

  @override
  void initState() {
    super.initState();
    final activeQuery = ref.read(userManagementViewModelProvider.notifier).activeQuery;
    if (activeQuery != null && activeQuery.isNotEmpty) {
      _searchController.text = activeQuery;
    }
  }

  @override
  void dispose() {
    _searchDebounce?.cancel();
    _searchController.dispose();
    super.dispose();
  }

  void _onSearchChanged(String value) {
    setState(() {});
    _searchDebounce?.cancel();
    _searchDebounce = Timer(const Duration(milliseconds: 300), () {
      if (mounted) {
        ref.read(userManagementViewModelProvider.notifier).search(value);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final usersAsync = ref.watch(userManagementViewModelProvider);
    final currentUser = ref.watch(authViewModelProvider).user;
    final isCurrentAdmin = currentUser?.role == UserRole.admin;
    final notifier = ref.read(userManagementViewModelProvider.notifier);
    final activeRole = notifier.activeRole;
    final activeQuery = notifier.activeQuery;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Gestão de Usuários'),
        actions: [
          IconButton(
            icon: Icon(
              activeRole != null ? Icons.filter_alt : Icons.filter_list,
              color: activeRole != null ? Theme.of(context).colorScheme.primary : null,
            ),
            tooltip: activeRole != null ? 'Filtro: ${activeRole.displayName}' : 'Filtrar por perfil',
            onPressed: () => _showFilterDialog(context),
          ),
        ],
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: SearchBar(
              controller: _searchController,
              hintText: 'Buscar por nome ou e-mail...',
              leading: const Icon(Icons.search),
              trailing: [
                if (_searchController.text.isNotEmpty || (activeQuery != null && activeQuery.isNotEmpty))
                  IconButton(
                    icon: const Icon(Icons.close, size: 18),
                    tooltip: 'Limpar busca',
                    onPressed: () {
                      _searchDebounce?.cancel();
                      _searchController.clear();
                      setState(() {});
                      notifier.search('');
                    },
                  ),
              ],
              onChanged: _onSearchChanged,
            ),
          ),
          if (activeRole != null || (activeQuery != null && activeQuery.isNotEmpty))
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    if (activeRole != null)
                      InputChip(
                        label: Text('Perfil: ${activeRole.displayName}'),
                        onDeleted: () {
                          notifier.filterByRole(null);
                          setState(() {});
                        },
                      ),
                    if (activeQuery != null && activeQuery.isNotEmpty)
                      InputChip(
                        label: Text('Busca: "$activeQuery"'),
                        onDeleted: () {
                          _searchDebounce?.cancel();
                          _searchController.clear();
                          notifier.search('');
                          setState(() {});
                        },
                      ),
                  ],
                ),
              ),
            ),
          Expanded(
            child: usersAsync.when(
              data: (users) => users.isEmpty
                  ? const Center(child: Text('Nenhum usuário encontrado.'))
                  : ListView.separated(
                      itemCount: users.length,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      separatorBuilder: (_, __) => const Divider(),
                      itemBuilder: (context, index) {
                        final user = users[index];
                        final isSelf = currentUser?.id == user.id;
                        final canModifyUser = isCurrentAdmin || user.role != UserRole.admin;
                        final subtitleText = user.email.trim().isNotEmpty
                            ? '${user.email} • ${user.role.displayName}'
                            : user.role.displayName;
                        return ListTile(
                          leading: CircleAvatar(
                            child: Text(
                              user.name.trim().isNotEmpty
                                  ? user.name.trim().substring(0, 1).toUpperCase()
                                  : '?',
                            ),
                          ),
                          title: Text(user.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(subtitleText),
                          trailing: Switch(
                            value: user.isActive,
                            onChanged: (canModifyUser && !isSelf)
                                ? (val) async {
                                    try {
                                      await ref
                                          .read(userManagementViewModelProvider.notifier)
                                          .toggleStatus(user.id, val);
                                    } catch (e) {
                                      if (context.mounted) {
                                        ScaffoldMessenger.of(context).showSnackBar(
                                          SnackBar(
                                            content: Text('Erro ao alterar status: $e'),
                                            backgroundColor: Colors.red,
                                          ),
                                        );
                                      }
                                    }
                                  }
                                : null,
                          ),
                          onTap: (canModifyUser && !isSelf)
                              ? () => _showEditRoleDialog(context, user, isCurrentAdmin)
                              : null,
                        );
                      },
                    ),
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => ClinicalSheetErrorView(
                error: err,
                onRetry: () => ref.read(userManagementViewModelProvider.notifier).refresh(),
              ),
            ),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => context.push('/dashboard/users/add'),
        label: const Text('Novo Usuário'),
        icon: const Icon(Icons.person_add_alt_1),
      ),
    );
  }

  void _showEditRoleDialog(BuildContext context, User user, bool isCurrentAdmin) {
    final allowedRoles = UserRole.values
        .where((role) => isCurrentAdmin || role != UserRole.admin)
        .toList();
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: Text('Alterar Perfil: ${user.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: allowedRoles.map((role) {
            final isSelected = role == user.role;
            return ListTile(
              title: Text(role.displayName),
              trailing: isSelected ? const Icon(Icons.check, color: Colors.green) : null,
              onTap: () async {
                Navigator.pop(dialogCtx);
                if (role == user.role) return;
                try {
                  await ref.read(userManagementViewModelProvider.notifier).updateRole(user.id, role);
                  if (mounted) {
                    ScaffoldMessenger.of(this.context).showSnackBar(
                      SnackBar(
                        content: Text('Perfil de ${user.name} atualizado para ${role.displayName}.'),
                        backgroundColor: Colors.green,
                      ),
                    );
                  }
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(this.context).showSnackBar(
                      SnackBar(
                        content: Text('Erro ao alterar perfil: $e'),
                        backgroundColor: Colors.red,
                      ),
                    );
                  }
                }
              },
            );
          }).toList(),
        ),
      ),
    );
  }

  void _showFilterDialog(BuildContext context) {
    final currentRole = ref.read(userManagementViewModelProvider.notifier).activeRole;
    showDialog(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Filtrar por Perfil'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              title: const Text('Todos'),
              trailing: currentRole == null ? const Icon(Icons.check, color: Colors.green) : null,
              onTap: () {
                ref.read(userManagementViewModelProvider.notifier).filterByRole(null);
                Navigator.pop(dialogCtx);
              },
            ),
            ...UserRole.values.map((role) {
              return ListTile(
                title: Text(role.displayName),
                trailing: currentRole == role ? const Icon(Icons.check, color: Colors.green) : null,
                onTap: () {
                  ref.read(userManagementViewModelProvider.notifier).filterByRole(role);
                  Navigator.pop(dialogCtx);
                },
              );
            }),
          ],
        ),
      ),
    );
  }
}
