import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:logging/logging.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:drift/drift.dart';

/// Resultado de uma sincronização bidirecional (envio + recebimento) com o servidor.
class SyncResult {
  final bool success;
  final bool isOfflineDemo;
  final int patientsCount;
  final int appointmentsCount;
  final DateTime syncedAt;
  final String? errorMessage;

  const SyncResult({
    required this.success,
    this.isOfflineDemo = false,
    this.patientsCount = 0,
    this.appointmentsCount = 0,
    required this.syncedAt,
    this.errorMessage,
  });
}

class SyncService {
  SyncService(this._db, this._ref);

  final AppDatabase _db;
  final Ref _ref;
  final Logger _logger = Logger('SyncService');
  Timer? _syncTimer;
  Future<bool>? _inFlightSync;

  void startAutoSync() {
    _syncTimer?.cancel();
    unawaited(syncAll());
    _syncTimer = Timer.periodic(const Duration(seconds: 30), (_) => unawaited(syncAll()));
  }

  /// Sincronização completa bidirecional sob demanda:
  /// 1) valida conexão ativa com o servidor;
  /// 2) aguarda/executa envio de pendências locais (push) sem corrida paralela;
  /// 3) baixa pacientes, clínicas, agendamentos e usuários atualizados de outros computadores (pull);
  /// 4) garante a conexão SignalR em tempo real ativa.
  Future<SyncResult> syncNow() async {
    final now = DateTime.now();
    if (OfflineDemoSession.isActive) {
      return SyncResult(
        success: false,
        isOfflineDemo: true,
        syncedAt: now,
        errorMessage: 'Modo Demo Offline ativo — a sincronização com o servidor funciona apenas com login real.',
      );
    }

    final token = await _ref.read(storageServiceProvider).getAccessToken();
    if (token == null || token.isEmpty) {
      return SyncResult(
        success: false,
        syncedAt: now,
        errorMessage: 'Sessão não autenticada. Faça login novamente para sincronizar.',
      );
    }

    // 1. Verifica conectividade real com o servidor antes de reportar sucesso
    try {
      await _ref.read(apiClientProvider).instance.get('clinics');
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      final msg = status == 401
          ? 'Sessão expirada no servidor. Faça login novamente.'
          : 'Não foi possível conectar ao servidor. Verifique se o backend está ligado e na mesma rede.';
      _logger.warning('Falha de conexão ao sincronizar agora: $e');
      return SyncResult(success: false, syncedAt: now, errorMessage: msg);
    } catch (e) {
      _logger.warning('Erro inesperado ao verificar servidor: $e');
      return SyncResult(
        success: false,
        syncedAt: now,
        errorMessage: 'Erro ao conectar com o servidor: $e',
      );
    }

    // 2. Aguarda push em andamento ou inicia novo push antes do pull (evita corrida push/pull)
    final pushOk = await syncAll();

    // 3. Pull completo dos dados mais recentes do servidor para este computador
    int patientsCount = 0;
    int appointmentsCount = 0;
    final pullFailures = <String>[];

    try {
      await _ref.read(proceduresRepositoryProvider).getClinics(onlyActive: false);
    } catch (e) {
      _logger.warning('Aviso ao baixar clínicas na sincronização: $e');
      pullFailures.add('clínicas');
    }
    try {
      final patients = await _ref.read(patientRepositoryProvider).getPatients(page: 1);
      patientsCount = patients.length;
    } catch (e) {
      _logger.warning('Aviso ao baixar pacientes na sincronização: $e');
      pullFailures.add('pacientes');
    }
    try {
      final appointments = await _ref.read(appointmentRepositoryProvider).getAppointments(
            start: DateTime(2000),
            end: DateTime(2100),
          );
      appointmentsCount = appointments.length;
    } catch (e) {
      _logger.warning('Aviso ao baixar agendamentos na sincronização: $e');
      pullFailures.add('agendamentos');
    }
    try {
      await _ref.read(userManagementRepositoryProvider).getUsers();
    } on DioException catch (e) {
      if (e.response?.statusCode != 403) {
        _logger.warning('Aviso ao baixar usuários na sincronização: $e');
      }
    } catch (e) {
      _logger.warning('Aviso ao baixar usuários na sincronização: $e');
    }

    // 4. Garante/reconecta o canal SignalR para atualizações automáticas em tempo real
    unawaited(_ref.read(realtimeServiceProvider).init());

    if (!pushOk || pullFailures.isNotEmpty) {
      final details = <String>[];
      if (!pushOk) details.add('envio de pendências');
      if (pullFailures.isNotEmpty) details.add('atualização de ${pullFailures.join(', ')}');
      return SyncResult(
        success: false,
        patientsCount: patientsCount,
        appointmentsCount: appointmentsCount,
        syncedAt: DateTime.now(),
        errorMessage: 'Sincronização parcial — houve falha em: ${details.join(' e ')}. Tente novamente.',
      );
    }

    return SyncResult(
      success: true,
      patientsCount: patientsCount,
      appointmentsCount: appointmentsCount,
      syncedAt: DateTime.now(),
    );
  }

  /// Executa (ou aguarda) o ciclo de push das pendências locais.
  /// Retorna `true` quando todos os passos foram concluídos sem erro inesperado.
  Future<bool> syncAll() async {
    if (OfflineDemoSession.isActive) return true;
    final inFlight = _inFlightSync;
    if (inFlight != null) {
      return await inFlight;
    }

    final token = await _ref.read(storageServiceProvider).getAccessToken();
    if (token == null || token.isEmpty) return false;

    final future = _runSyncAll();
    _inFlightSync = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlightSync, future)) {
        _inFlightSync = null;
      }
    }
  }

  Future<bool> _runSyncAll() async {
    var allOk = true;
    try {
      _logger.info('Iniciando sincronização completa...');
      allOk &= await _syncClinics();
      allOk &= await _syncPatients();
      allOk &= await _syncAppointments();
      allOk &= await _syncWaitList();
      allOk &= await _syncProntuario();
      allOk &= await _syncAttachments();
      allOk &= await _syncAuditLogs();
      _logger.info('Sincronização concluída (allOk=$allOk).');
    } catch (e) {
      allOk = false;
      _logger.severe('Erro crítico durante a sincronização: $e');
    }
    return allOk;
  }

  Future<bool> _syncClinics() => _run('clínicas', () => _ref.read(proceduresRepositoryProvider).syncClinics());
  Future<bool> _syncPatients() => _run('pacientes', () => _ref.read(patientRepositoryProvider).syncPatients());
  Future<bool> _syncAppointments() => _run('agendamentos', () => _ref.read(appointmentRepositoryProvider).syncAppointments());
  Future<bool> _syncWaitList() => _run('lista de espera', () => _ref.read(waitListRepositoryProvider).syncWaitList());
  Future<bool> _syncProntuario() => _run('prontuário', () => _ref.read(prontuarioRepositoryProvider).syncPendingData());

  Future<bool> _syncAttachments() async {
    try {
      final query = _db.select(_db.attachmentsLocal)
        ..where((t) => t.isSynced.equals(false) | t.pendingDeletion.equals(true));
      final pending = await query.get();

      final repository = _ref.read(attachmentRepositoryProvider);
      var allOk = true;
      for (final attachment in pending) {
        final sent = await repository.syncPendingAttachment(attachment.id);
        if (!sent) {
          allOk = false;
        }
      }
      return allOk;
    } catch (e) {
      _logger.warning('Erro ao sincronizar anexos: $e');
      return false;
    }
  }

  Future<bool> _syncAuditLogs() async {
    try {
      final query = _db.select(_db.auditLocal)
        ..where((t) => t.isSynced.equals(false));
      final pending = await query.get();

      final repository = _ref.read(auditRepositoryProvider);
      var allOk = true;
      for (final log in pending) {
        final sent = await repository.syncPendingAccess(log.resourceId, log.action);
        if (sent) {
          await (_db.delete(_db.auditLocal)..where((t) => t.id.equals(log.id))).go();
        } else {
          allOk = false;
        }
      }
      return allOk;
    } catch (e) {
      _logger.warning('Erro na auditoria: $e');
      return false;
    }
  }

  Future<bool> _run(String scope, Future<void> Function() action) async {
    try {
      await action();
      return true;
    } catch (e) {
      _logger.warning('Falha em $scope: $e');
      return false;
    }
  }

  void stop() => _syncTimer?.cancel();
}

final syncServiceProvider = Provider((ref) {
  final service = SyncService(ref.watch(databaseProvider), ref);
  ref.onDispose(service.stop);
  return service;
});
