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
  RealtimeService? _attachedRealtime;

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

  void _onNotificationEvent(List<Object?>? _) {
    if (!mounted) return;
    if (ref.read(authViewModelProvider).user == null) return;
    refresh();
  }

  void _detachRealtime() {
    final rt = _attachedRealtime;
    if (rt == null) return;
    rt.off('ReceiveNotification', _onNotificationEvent);
    _attachedRealtime = null;
  }

  void _attachRealtime(RealtimeService realtime) {
    _detachRealtime();
    _attachedRealtime = realtime;
    realtime.on('ReceiveNotification', _onNotificationEvent);
  }

  @override
  void dispose() {
    _detachRealtime();
    super.dispose();
  }

  Future<void> refresh() async {
    if (!mounted) return;
    // Evita disparo de requisição HTTP não autenticada após logout (MED-12).
    if (ref.read(authViewModelProvider).user == null) {
      state = const AsyncValue.data(<NotificationItem>[]);
      return;
    }
    final result = await AsyncValue.guard(() async {
      final repo = ref.read(notificationRepositoryProvider);
      return await repo.getNotifications();
    });
    if (!mounted) return;
    state = result;
  }

  Future<void> markAsRead(String id) async {
    await ref.read(notificationRepositoryProvider).markAsRead(id);
    if (!mounted) return;
    await refresh();
  }

  Future<void> markAllAsRead() async {
    await ref.read(notificationRepositoryProvider).markAllAsRead();
    if (!mounted) return;
    await refresh();
  }

  Future<void> deleteNotification(String id) async {
    await ref.read(notificationRepositoryProvider).deleteNotification(id);
    if (!mounted) return;
    await refresh();
  }

  Future<void> clearAll() async {
    await ref.read(notificationRepositoryProvider).deleteAllNotifications();
    if (!mounted) return;
    await refresh();
  }
}

final notificationViewModelProvider = StateNotifierProvider<NotificationViewModel, AsyncValue<List<NotificationItem>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  return NotificationViewModel(ref);
});
