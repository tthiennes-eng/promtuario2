import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/notifications/presentation/viewmodels/notification_viewmodel.dart';
import 'package:promt/features/notifications/domain/entities/notification_item.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

/// Tela de notificações e alertas do sistema.
class NotificationListScreen extends ConsumerWidget {
  const NotificationListScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final notificationsAsync = ref.watch(notificationViewModelProvider);
    final isAdmin = ref.watch(authViewModelProvider).user?.role == UserRole.admin;

    final isCompact = MediaQuery.sizeOf(context).width < 460;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Notificações'),
        actions: [
          if (isCompact) ...[
            IconButton(
              icon: const Icon(Icons.done_all_rounded),
              tooltip: 'Marcar todas como lidas',
              onPressed: () async {
                try {
                  await ref.read(notificationViewModelProvider.notifier).markAllAsRead();
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Erro ao marcar notificações: $e'), backgroundColor: Colors.red),
                    );
                  }
                }
              },
            ),
            IconButton(
              icon: const Icon(Icons.delete_sweep_outlined),
              tooltip: 'Limpar tudo',
              onPressed: () async {
                try {
                  await ref.read(notificationViewModelProvider.notifier).clearAll();
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Erro ao limpar notificações: $e'), backgroundColor: Colors.red),
                    );
                  }
                }
              },
            ),
          ] else ...[
            TextButton(
              onPressed: () async {
                try {
                  await ref.read(notificationViewModelProvider.notifier).markAllAsRead();
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Erro ao marcar notificações: $e'), backgroundColor: Colors.red),
                    );
                  }
                }
              },
              child: const Text('Marcar lidas'),
            ),
            TextButton(
              onPressed: () async {
                try {
                  await ref.read(notificationViewModelProvider.notifier).clearAll();
                } catch (e) {
                  if (context.mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text('Erro ao limpar notificações: $e'), backgroundColor: Colors.red),
                    );
                  }
                }
              },
              child: const Text('Limpar tudo'),
            ),
            const SizedBox(width: 8),
          ],
        ],
      ),
      body: notificationsAsync.when(
        data: (notifications) {
          final visible = isAdmin
              ? notifications
              : notifications.where((n) => !n.isPasswordResetRequest).toList();
          if (visible.isEmpty) {
            return _buildEmptyState();
          }
          return ListView.separated(
            itemCount: visible.length,
            padding: const EdgeInsets.all(16),
            separatorBuilder: (_, __) => const SizedBox(height: 12),
            itemBuilder: (context, index) {
              final item = visible[index];
              return _NotificationCard(item: item, isAdmin: isAdmin);
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(
          error: err,
          onRetry: () => ref.read(notificationViewModelProvider.notifier).refresh(),
        ),
      ),
    );
  }

  Widget _buildEmptyState() {
    return const Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.notifications_none_outlined, size: 64, color: Colors.grey),
          SizedBox(height: 16),
          Text('Você não possui novas notificações.', style: TextStyle(color: Colors.grey)),
        ],
      ),
    );
  }
}

class _NotificationCard extends ConsumerWidget {
  final NotificationItem item;
  final bool isAdmin;
  const _NotificationCard({required this.item, required this.isAdmin});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isPasswordReset = item.isPasswordResetRequest;
    final iconColor = isPasswordReset ? Colors.amber.shade800 : _getTypeColor(item.type);
    final iconData = isPasswordReset ? Icons.lock_reset_rounded : _getTypeIcon(item.type);

    return Card(
      elevation: item.isRead ? 0 : 2,
      color: item.isRead ? Colors.transparent : null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: item.isRead
            ? BorderSide(color: Colors.grey.shade300)
            : (isPasswordReset ? BorderSide(color: Colors.amber.shade700, width: 1.2) : BorderSide.none),
      ),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: iconColor.withValues(alpha: 0.14),
          child: Icon(iconData, color: iconColor, size: 20),
        ),
        title: Text(
          item.title,
          style: TextStyle(fontWeight: item.isRead ? FontWeight.normal : FontWeight.bold),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(item.message),
            const SizedBox(height: 4),
            Wrap(
              spacing: 12,
              runSpacing: 4,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  DateFormat('dd/MM HH:mm').format(item.timestamp.toLocal()),
                  style: const TextStyle(fontSize: 10, color: Colors.grey),
                ),
                if (isAdmin && isPasswordReset)
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () async {
                      if (!item.isRead) {
                        try {
                          await ref.read(notificationViewModelProvider.notifier).markAsRead(item.id);
                        } catch (_) {}
                      }
                      if (context.mounted) {
                        context.go('/dashboard/users');
                      }
                    },
                    icon: const Icon(Icons.manage_accounts_outlined, size: 15),
                    label: const Text('Gerenciar Usuários', style: TextStyle(fontSize: 12)),
                  ),
              ],
            ),
          ],
        ),
        trailing: IconButton(
          icon: const Icon(Icons.close, size: 18),
          tooltip: 'Remover',
          onPressed: () async {
            try {
              await ref.read(notificationViewModelProvider.notifier).deleteNotification(item.id);
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Erro ao remover notificação: $e'), backgroundColor: Colors.red),
                );
              }
            }
          },
        ),
        onTap: () async {
          if (!item.isRead) {
            try {
              await ref.read(notificationViewModelProvider.notifier).markAsRead(item.id);
            } catch (e) {
              if (context.mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text('Erro ao marcar como lida: $e'), backgroundColor: Colors.red),
                );
              }
            }
          }
        },
      ),
    );
  }

  IconData _getTypeIcon(NotificationType type) {
    return switch (type) {
      NotificationType.appointmentReminder => Icons.calendar_today,
      NotificationType.pendingSignature => Icons.draw,
      NotificationType.treatmentApproved => Icons.check_circle_outline,
      NotificationType.systemAlert => Icons.warning_amber,
      NotificationType.info => Icons.info_outline,
    };
  }

  Color _getTypeColor(NotificationType type) {
    return switch (type) {
      NotificationType.appointmentReminder => Colors.blue,
      NotificationType.pendingSignature => Colors.orange,
      NotificationType.treatmentApproved => Colors.green,
      NotificationType.systemAlert => Colors.red,
      NotificationType.info => Colors.blueGrey,
    };
  }
}
