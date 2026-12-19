import '../entities/audit_log.dart';

/// Resultado paginado da consulta de logs de auditoria.
class AuditLogsPage {
  final List<AuditLog> items;
  final int total;
  final int page;
  final int pageSize;

  const AuditLogsPage({
    required this.items,
    required this.total,
    this.page = 1,
    this.pageSize = 50,
  });

  bool get hasMore => items.length < total;
}

/// Contrato para o Repositório de Auditoria.
abstract class IAuditRepository {
  /// Recupera logs de auditoria (compatível com chamadas existentes).
  Future<List<AuditLog>> getLogs({String? userId, String? action});

  /// Recupera uma página de logs de auditoria com total real informado pela API.
  Future<AuditLogsPage> getLogsPage({
    String? userId,
    String? action,
    String? resourceId,
    int page = 1,
    int pageSize = 50,
  });

  /// Registra uma ação sensível para conformidade LGPD.
  Future<void> registerAccess(String resourceId, String action);

  /// Reenvia um evento pendente preservando o timestamp original sem criar nova cópia na fila offline.
  Future<bool> syncPendingAccess(
    String resourceId,
    String action, {
    DateTime? occurredAt,
  });
}
