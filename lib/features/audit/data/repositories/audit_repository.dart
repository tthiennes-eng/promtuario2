import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/audit/domain/entities/audit_log.dart';
import 'package:promt/features/audit/domain/repositories/i_audit_repository.dart';

class AuditRepository implements IAuditRepository {
  final ApiClient _apiClient;
  final AppDatabase _localDb;
  final Future<bool> Function()? _canUseUnsyncedLocalFn;

  AuditRepository(
    this._apiClient,
    this._localDb, [
    this._canUseUnsyncedLocalFn,
  ]);

  Future<bool> _canUseUnsyncedLocal() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return false;
    if (OfflineDemoSession.isActive) return true;
    final fn = _canUseUnsyncedLocalFn;
    if (fn == null) return true;
    return await fn();
  }

  @override
  Future<void> registerAccess(String resourceId, String action) async {
    if (OfflineDemoSession.isActive) return;

    final occurredAtUtc = DateTime.now().toUtc();
    try {
      await _apiClient.instance.post('Logs/access', data: {
        'resourceId': resourceId,
        'action': action,
        'occurredAt': occurredAtUtc.toIso8601String(),
      });
      return;
    } on DioException catch (e) {
      final isConnectivityError =
          e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout;
      if (!isConnectivityError) {
        // Erros HTTP (401/403/404/400) não devem ficar presos como pendência eterna no SQLite.
        return;
      }
    } catch (_) {
      return;
    }

    if (!OfflinePolicy.isOfflineModeEnabled) return;
    if (!await _canUseUnsyncedLocal()) return;

    // Somente enfileira localmente se houve falha real de rede/offline e a fila pertence ao usuário atual.
    try {
      await _localDb.into(_localDb.auditLocal).insert(
        AuditLocalCompanion(
          resourceId: Value(resourceId),
          action: Value(action),
          timestamp: Value(occurredAtUtc),
          isSynced: const Value(false),
        ),
      );
    } catch (_) {}
  }

  List<AuditLog> _parseLogsPayload(dynamic raw) {
    final List<dynamic> list;
    if (raw is List) {
      list = raw;
    } else if (raw is Map) {
      final items = raw['items'] ?? raw['Items'];
      list = items is List ? items : const [];
    } else {
      list = const [];
    }
    return list
        .whereType<Map>()
        .map((json) => AuditLog.fromJson(Map<String, dynamic>.from(json)))
        .toList();
  }

  int _parseTotal(dynamic raw, int fallback) {
    if (raw is Map) {
      final t = raw['total'] ?? raw['Total'];
      if (t is int) return t;
      if (t is num) return t.toInt();
      if (t != null) {
        final parsed = int.tryParse(t.toString());
        if (parsed != null) return parsed;
      }
    }
    return fallback;
  }

  @override
  Future<List<AuditLog>> getLogs({String? userId, String? action}) async {
    final page = await getLogsPage(userId: userId, action: action);
    return page.items;
  }

  @override
  Future<AuditLogsPage> getLogsPage({
    String? userId,
    String? action,
    String? resourceId,
    int page = 1,
    int pageSize = 50,
  }) async {
    final safePage = page < 1 ? 1 : page;
    final safePageSize = pageSize < 1 ? 50 : pageSize;

    // Modo Demo Offline não dispara requisições HTTP que gerariam DioException bruta (MED-11).
    if (OfflineDemoSession.isActive) {
      final demoItems = <AuditLog>[
        AuditLog(
          id: 'demo-audit-1',
          usuarioId: kDemoOfflineUserId,
          acao: 'LOGIN',
          detalhes: 'Sessão de demonstração offline iniciada',
          ipAddress: '127.0.0.1',
          dataHora: DateTime.now(),
        ),
      ].where((item) {
        if (action != null &&
            action.trim().isNotEmpty &&
            !item.acao.toLowerCase().contains(action.trim().toLowerCase())) {
          return false;
        }
        if (resourceId != null &&
            resourceId.trim().isNotEmpty &&
            !item.detalhes
                .toLowerCase()
                .contains(resourceId.trim().toLowerCase())) {
          return false;
        }
        return true;
      }).toList();

      return AuditLogsPage(
        items: demoItems,
        total: demoItems.length,
        page: 1,
        pageSize: safePageSize,
      );
    }

    try {
      final response = await _apiClient.instance.get('Logs', queryParameters: {
        'page': safePage,
        'pageSize': safePageSize,
        if (userId != null && userId.trim().isNotEmpty) 'userId': userId.trim(),
        if (action != null && action.trim().isNotEmpty) 'action': action.trim(),
        if (resourceId != null && resourceId.trim().isNotEmpty)
          'resourceId': resourceId.trim(),
      });
      final items = _parseLogsPayload(response.data);
      final total = _parseTotal(response.data, items.length);
      return AuditLogsPage(
        items: items,
        total: total,
        page: safePage,
        pageSize: safePageSize,
      );
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
  }

  Future<List<AuditLog>> getAuditLogs({String? resourceId, String? userId}) async {
    final page = await getLogsPage(resourceId: resourceId, userId: userId);
    return page.items;
  }

  @override
  Future<bool> syncPendingAccess(
    String resourceId,
    String action, {
    DateTime? occurredAt,
  }) async {
    if (OfflineDemoSession.isActive) return false;
    try {
      final response = await _apiClient.instance.post('Logs/access', data: {
        'resourceId': resourceId,
        'action': action,
        if (occurredAt != null) 'occurredAt': occurredAt.toUtc().toIso8601String(),
      });
      return response.statusCode == 200 ||
          response.statusCode == 201 ||
          response.statusCode == 204;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      // Descarta logs antigos irrecuperáveis (400/404/405) para não travar o contador de pendências.
      if (status == 400 || status == 404 || status == 405) {
        return true;
      }
      return false;
    } catch (_) {
      return false;
    }
  }
}
