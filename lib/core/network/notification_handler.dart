import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'realtime_service.dart';
import '../router/app_router.dart';
import '../security/storage_service.dart';
import '../../features/auth/domain/entities/user.dart';
import '../../features/auth/presentation/viewmodels/auth_viewmodel.dart';
import '../../features/notifications/domain/entities/notification_item.dart';

/// Serviço global para gerenciar notificações recebidas via SignalR.
/// Permite exibir alertas visuais em qualquer tela do aplicativo.
class NotificationHandler {
  final Ref _ref;
  final RealtimeService _realtime;
  bool _initialized = false;

  NotificationHandler(this._ref, this._realtime);

  void init() {
    if (_initialized) return;
    _initialized = true;
    _realtime.on('ReceiveNotification', _onNotification);
  }

  void _onNotification(List<Object?>? args) {
    _handleNotification(args);
  }

  Future<void> _handleNotification(List<Object?>? args) async {
    if (!_initialized || args == null || args.isEmpty) return;

    final first = args[0];
    String title = '';
    String message;
    if (first is String) {
      message = first;
    } else if (first is Map) {
      title = (first['title'] ?? first['Title'] ?? '').toString();
      message = (first['message'] ?? first['Message'] ?? title).toString();
    } else {
      message = first?.toString() ?? '';
    }

    final isPasswordReset = NotificationItem.isPasswordResetTitle(title) ||
        NotificationItem.isPasswordResetTitle(message);
    final currentRole = _ref.read(authViewModelProvider).user?.role;
    if (isPasswordReset && currentRole != UserRole.admin) {
      return;
    }

    final pushEnabled = await _ref.read(storageServiceProvider).getPushNotificationsEnabled();
    if (!_initialized || !pushEnabled) return;

    if (message.trim().isNotEmpty) {
      _showTopSnackBar(
        message.trim(),
        isPasswordReset: isPasswordReset,
      );
    }
  }

  void dispose() {
    if (_initialized) {
      _realtime.off('ReceiveNotification', _onNotification);
      _initialized = false;
    }
  }

  void _showTopSnackBar(String message, {bool isPasswordReset = false}) {
    if (!_initialized) return;
    final router = _ref.read(routerProvider);
    final context = router.configuration.navigatorKey.currentContext;
    if (context == null || !context.mounted) return;

    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(
              isPasswordReset ? Icons.lock_reset_rounded : Icons.notifications_active_outlined,
              color: Colors.white,
              size: 20,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                message,
                style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w500),
              ),
            ),
          ],
        ),
        behavior: SnackBarBehavior.floating,
        duration: Duration(seconds: isPasswordReset ? 8 : 5),
        backgroundColor: isPasswordReset ? const Color(0xFFB45309) : const Color(0xFF006494),
        action: SnackBarAction(
          label: isPasswordReset ? 'Usuários' : 'Ver',
          textColor: Colors.white,
          onPressed: () {
            router.push(isPasswordReset ? '/dashboard/users' : '/dashboard/notifications');
          },
        ),
      ),
    );
  }
}

final notificationHandlerProvider = Provider((ref) {
  final realtime = ref.watch(realtimeServiceProvider);
  final handler = NotificationHandler(ref, realtime);
  ref.onDispose(handler.dispose);
  return handler;
});
