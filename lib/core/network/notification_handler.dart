import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'realtime_service.dart';
import '../router/app_router.dart';
import '../security/storage_service.dart';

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
    final pushEnabled = await _ref.read(storageServiceProvider).getPushNotificationsEnabled();
    if (!_initialized || !pushEnabled) return;

    final first = args[0];
    String message;
    if (first is String) {
      message = first;
    } else if (first is Map) {
      message = (first['message'] ?? first['Message'] ?? first['title'] ?? first['Title'] ?? first.toString()).toString();
    } else {
      message = first?.toString() ?? '';
    }
    if (message.trim().isNotEmpty) {
      _showTopSnackBar(message.trim());
    }
  }

  void dispose() {
    if (_initialized) {
      _realtime.off('ReceiveNotification', _onNotification);
      _initialized = false;
    }
  }

  void _showTopSnackBar(String message) {
    if (!_initialized) return;
    final router = _ref.read(routerProvider);
    final context = router.configuration.navigatorKey.currentContext;
    if (context == null || !context.mounted) return;

    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(message),
        behavior: SnackBarBehavior.floating,
        backgroundColor: const Color(0xFF006494),
        action: SnackBarAction(
          label: 'Ver',
          textColor: Colors.white,
          onPressed: () {
            router.push('/dashboard/notifications');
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
