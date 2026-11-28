import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/notifications/domain/entities/notification_item.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/network/realtime_service.dart';

/// Gerencia as notificações em tempo real.
class NotificationViewModel extends StateNotifier<AsyncValue<List<NotificationItem>>> {
  NotificationViewModel(this.ref) : super(const AsyncValue.loading()) {
    _init();
  }

  final Ref ref;

  Future<void> _init() async {
    _setupRealtime();
    await refresh();
  }

  void _setupRealtime() {
    _attachRealtime(ref.read(realtimeServiceProvider));
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      _attachRealtime(next);
    });
  }

  void _attachRealtime(RealtimeService realtime) {
    realtime.on('ReceiveNotification', (_) => refresh());
  }

  Future<void> refresh() async {
    if (!mounted) return;
    final result = await AsyncValue.guard(() async {
      final repo = ref.read(notificationRepositoryProvider);
      return await repo.getNotifications();
    });
    if (!mounted) return;
    state = result;
  }

  Future<void> markAsRead(String id) async {
    await ref.read(notificationRepositoryProvider).markAsRead(id);
    await refresh();
  }

  Future<void> markAllAsRead() async {
    await ref.read(notificationRepositoryProvider).markAllAsRead();
    await refresh();
  }
}

final notificationViewModelProvider = StateNotifierProvider<NotificationViewModel, AsyncValue<List<NotificationItem>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return NotificationViewModel(ref);
});
