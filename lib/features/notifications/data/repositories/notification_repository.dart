import 'package:dio/dio.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/notifications/domain/entities/notification_item.dart';
import 'package:promt/features/notifications/domain/repositories/i_notification_repository.dart';

/// Implementação do repositório de notificações.
class NotificationRepository implements INotificationRepository {
  final ApiClient _apiClient;
  final List<NotificationItem> _demoItems = [
    NotificationItem(
      id: 'demo-notif-1',
      title: 'Modo Demo Offline',
      message: 'Você está navegando com dados locais de demonstração.',
      timestamp: DateTime.now(),
      isRead: false,
      type: NotificationType.info,
    ),
  ];

  NotificationRepository(this._apiClient);

  Future<T> _runApi<T>(Future<T> Function() action) async {
    try {
      return await action();
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
  }

  @override
  Future<List<NotificationItem>> getNotifications() async {
    if (OfflineDemoSession.isActive) {
      return List<NotificationItem>.from(_demoItems);
    }
    return _runApi(() async {
      final response = await _apiClient.instance.get('/notifications');
      final raw = response.data;
      final List<dynamic> data;
      if (raw is List) {
        data = raw;
      } else if (raw is Map) {
        final items = raw['items'] ?? raw['Items'];
        data = items is List ? items : const [];
      } else {
        data = const [];
      }
      return data
          .whereType<Map>()
          .map((json) => NotificationItem.fromJson(Map<String, dynamic>.from(json)))
          .toList();
    });
  }

  @override
  Future<void> markAsRead(String notificationId) async {
    if (OfflineDemoSession.isActive) {
      final idx = _demoItems.indexWhere((e) => e.id == notificationId);
      if (idx != -1) {
        final cur = _demoItems[idx];
        _demoItems[idx] = NotificationItem(
          id: cur.id,
          title: cur.title,
          message: cur.message,
          timestamp: cur.timestamp,
          isRead: true,
          type: cur.type,
        );
      }
      return;
    }
    await _runApi(() => _apiClient.instance.patch('/notifications/$notificationId/read'));
  }

  @override
  Future<void> markAllAsRead() async {
    if (OfflineDemoSession.isActive) {
      for (var i = 0; i < _demoItems.length; i++) {
        final cur = _demoItems[i];
        _demoItems[i] = NotificationItem(
          id: cur.id,
          title: cur.title,
          message: cur.message,
          timestamp: cur.timestamp,
          isRead: true,
          type: cur.type,
        );
      }
      return;
    }
    await _runApi(() => _apiClient.instance.post('/notifications/mark-all-read'));
  }

  @override
  Future<void> deleteNotification(String notificationId) async {
    if (OfflineDemoSession.isActive) {
      _demoItems.removeWhere((e) => e.id == notificationId);
      return;
    }
    await _runApi(() => _apiClient.instance.delete('/notifications/$notificationId'));
  }

  @override
  Future<void> deleteAllNotifications() async {
    if (OfflineDemoSession.isActive) {
      _demoItems.clear();
      return;
    }
    await _runApi(() => _apiClient.instance.delete('/notifications/all'));
  }
}
