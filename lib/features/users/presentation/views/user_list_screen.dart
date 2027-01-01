import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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

  String _extractErrorMessage(Object error, String fallback) {
    if (error is DioException) {
      final data = error.response?.data;
      if (data is Map) {
        final msg = (data['message'] ?? data['Message'])?.toString().trim();
        if (msg != null && msg.isNotEmpty) return msg;
      } else if (data is String && data.trim().isNotEmpty) {
        return data.trim();
      }
    }
    return fallback;
  }

  Future<void> _confirmAndDeleteUser(BuildContext context, User user) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Row(
          children: [
            Icon(Icons.delete_forever_rounded, color: Colors.red),
            SizedBox(width: 8),
            Expanded(child: Text('Excluir Usuário')),
          ],
        ),
        content: Text(
          'Deseja excluir permanentemente o usuário ${user.name} (${user.email})?\n\n'
          'Esta ação não pode ser desfeita. Caso o usuário já possua registros clínicos ou acadêmicos '
          'vinculados, a exclusão será bloqueada automaticamente e você poderá apenas desativar a conta.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Colors.red),
            onPressed: () => Navigator.pop(dialogCtx, true),
            icon: const Icon(Icons.delete_outline, size: 18),
            label: const Text('Excluir'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      await ref.read(userManagementViewModelProvider.notifier).deleteUser(user.id);
      if (mounted) {
        ScaffoldMessenger.of(this.context).showSnackBar(
          SnackBar(
            content: Text('Usuário ${user.name} excluído com sucesso.'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        final msg = _extractErrorMessage(e, 'Erro ao excluir usuário: $e');
        ScaffoldMessenger.of(this.context).showSnackBar(
          SnackBar(
            content: Text(msg),
            backgroundColor: Colors.red,
            duration: const Duration(seconds: 6),
          ),
        );
      }
    }
  }

  Future<void> _confirmAndResetPassword(BuildContext context, User user) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogCtx) => AlertDialog(
        title: const Text('Gerar Senha Temporária'),
        content: Text(
          'Deseja redefinir a senha de ${user.name}?\n\n'
          'Uma senha temporária segura será gerada, todas as sessões ativas desse usuário serão encerradas '
          'e ele será obrigado a cadastrar uma nova senha no próximo login.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogCtx, false),
            child: const Text('Cancelar'),
          ),
          FilledButton.icon(
            onPressed: () => Navigator.pop(dialogCtx, true),
            icon: const Icon(Icons.lock_reset_rounded, size: 18),
            label: const Text('Gerar Senha'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    try {
      final tempPassword =
          await ref.read(userManagementViewModelProvider.notifier).resetPassword(user.id);
      if (!mounted) return;
      await showDialog<void>(
        context: this.context,
        barrierDismissible: false,
        builder: (dialogCtx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.vpn_key_rounded, color: Colors.amber),
              SizedBox(width: 8),
              Expanded(child: Text('Senha Temporária Gerada')),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Entregue esta senha temporária ao usuário ${user.name}:'),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                decoration: BoxDecoration(
                  color: Theme.of(dialogCtx).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: Theme.of(dialogCtx).colorScheme.outlineVariant),
                ),
                child: SelectableText(
                  tempPassword,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontFamily: 'monospace',
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.4,
                  ),
                ),
              ),
              const SizedBox(height: 12),
              const Text(
                'Por segurança, esta senha não será exibida novamente. No primeiro acesso, o sistema exigirá a troca obrigatória.',
                style: TextStyle(fontSize: 12, color: Colors.grey),
              ),
            ],
          ),
          actions: [
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: tempPassword));
                if (mounted) {
                  ScaffoldMessenger.of(this.context).showSnackBar(
                    const SnackBar(
                      content: Text('Senha temporária copiada para a área de transferência.'),
                      backgroundColor: Colors.green,
                    ),
                  );
                }
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Copiar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('Concluir'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(this.context).showSnackBar(
          SnackBar(
            content: Text(_extractErrorMessage(e, 'Erro ao redefinir senha: $e')),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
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
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 10),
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
          SizedBox(
            height: 44,
            child: ListView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              children: [
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    avatar: Icon(
                      Icons.groups_outlined,
                      size: 16,
                      color: activeRole == null
                          ? Theme.of(context).colorScheme.onSecondaryContainer
                          : Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                    label: const Text('Todos'),
                    selected: activeRole == null,
                    onSelected: (_) {
                      notifier.filterByRole(null);
                      setState(() {});
                    },
                  ),
                ),
                ...UserRole.values.map((role) {
                  final selected = activeRole == role;
                  return Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      avatar: Icon(
                        _iconForRole(role),
                        size: 16,
                        color: selected
                            ? Theme.of(context).colorScheme.onSecondaryContainer
                            : Theme.of(context).colorScheme.onSurfaceVariant,
                      ),
                      label: Text(role.displayName),
                      selected: selected,
                      onSelected: (isSelected) {
                        notifier.filterByRole(isSelected ? role : null);
                        setState(() {});
                      },
                    ),
                  );
                }),
              ],
            ),
          ),
          if (activeQuery != null && activeQuery.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 6, 16, 4),
              child: Align(
                alignment: Alignment.centerLeft,
                child: InputChip(
                  label: Text('Busca: "$activeQuery"'),
                  onDeleted: () {
                    _searchDebounce?.cancel();
                    _searchController.clear();
                    notifier.search('');
                    setState(() {});
                  },
                ),
              ),
            ),
          const SizedBox(height: 6),
          Expanded(
            child: usersAsync.when(
              data: (users) => users.isEmpty
                  ? Center(
                      child: Text(
                        activeRole != null
                            ? 'Nenhum usuário encontrado para o perfil ${activeRole.displayName}.'
                            : 'Nenhum usuário encontrado.',
                      ),
                    )
                  : ListView.separated(
                      itemCount: users.length,
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      separatorBuilder: (_, __) => const Divider(),
                      itemBuilder: (context, index) {
                        final user = users[index];
                        final isSelf = currentUser?.id == user.id;
                        final canModifyUser = isCurrentAdmin || user.role != UserRole.admin;
                        final subtitleBase = user.email.trim().isNotEmpty
                            ? '${user.email} • ${user.role.displayName}'
                            : user.role.displayName;
                        final subtitleText = user.mustChangePassword
                            ? '$subtitleBase • Troca de senha pendente'
                            : subtitleBase;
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
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              if (canModifyUser && !isSelf) ...[
                                IconButton(
                                  icon: const Icon(Icons.lock_reset_rounded),
                                  tooltip: 'Redefinir Senha (gerar temporária)',
                                  onPressed: () => _confirmAndResetPassword(context, user),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline, color: Colors.red),
                                  tooltip: 'Excluir Usuário',
                                  onPressed: () => _confirmAndDeleteUser(context, user),
                                ),
                              ],
                              Switch(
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
                            ],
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

  IconData _iconForRole(UserRole role) {
    return switch (role) {
      UserRole.admin => Icons.admin_panel_settings_outlined,
      UserRole.coordenador => Icons.supervisor_account_outlined,
      UserRole.professor => Icons.school_outlined,
      UserRole.aluno => Icons.person_outline,
      UserRole.recepcionista => Icons.support_agent_outlined,
      UserRole.secretaria => Icons.assignment_ind_outlined,
    };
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
              leading: const Icon(Icons.groups_outlined),
              title: const Text('Todos'),
              trailing: currentRole == null ? const Icon(Icons.check, color: Colors.green) : null,
              onTap: () {
                ref.read(userManagementViewModelProvider.notifier).filterByRole(null);
                setState(() {});
                Navigator.pop(dialogCtx);
              },
            ),
            ...UserRole.values.map((role) {
              return ListTile(
                leading: Icon(_iconForRole(role)),
                title: Text(role.displayName),
                trailing: currentRole == role ? const Icon(Icons.check, color: Colors.green) : null,
                onTap: () {
                  ref.read(userManagementViewModelProvider.notifier).filterByRole(role);
                  setState(() {});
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
