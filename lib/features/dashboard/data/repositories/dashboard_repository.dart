import 'dart:async';
import 'package:dio/dio.dart';
import 'package:logging/logging.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/features/dashboard/domain/models/dashboard_summary.dart';
import 'package:promt/features/dashboard/domain/repositories/i_dashboard_repository.dart';

class DashboardRepository implements IDashboardRepository {
  DashboardRepository(this._localDb, [this._apiClient, this._canUseUnsyncedLocalFn]);

  final AppDatabase _localDb;
  final ApiClient? _apiClient;
  final Future<bool> Function()? _canUseUnsyncedLocalFn;
  final _logger = Logger('DashboardRepository');

  Future<bool> _canUseUnsyncedLocal() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return false;
    if (OfflineDemoSession.isActive) return true;
    final fn = _canUseUnsyncedLocalFn;
    if (fn == null) return true;
    return await fn();
  }

  /// Converte dinamicamente qualquer valor para DateTime usando o parser seguro (LOW-03).
  DateTime _safeParse(dynamic v) => SafeDateParser.parse(v).toLocal();

  @override
  Stream<DashboardSummary> watchSummary() {
    late StreamController<DashboardSummary> controller;
    final subscriptions = <StreamSubscription<dynamic>>[];
    Timer? debounceTimer;
    bool isEmitting = false;
    bool pendingEmit = false;

    Future<void> emitSummary() async {
      if (controller.isClosed) return;
      if (isEmitting) {
        pendingEmit = true;
        return;
      }
      isEmitting = true;
      try {
        final summary = await _readSummary();
        if (!controller.isClosed) controller.add(summary);
      } on OfflineDisabledException catch (error, stackTrace) {
        if (!controller.isClosed) controller.addError(error, stackTrace);
      } on DioException catch (error, stackTrace) {
        final status = error.response?.statusCode;
        if (status == 401 || status == 403 || !OfflinePolicy.isOfflineModeEnabled) {
          if (!controller.isClosed) controller.addError(error, stackTrace);
        } else {
          _logger.severe('Erro no dashboard: $error');
        }
      } catch (error, stackTrace) {
        _logger.severe('Erro no dashboard: $error');
        if (!controller.isClosed) controller.addError(error, stackTrace);
      } finally {
        isEmitting = false;
        if (pendingEmit && !controller.isClosed) {
          pendingEmit = false;
          debounceTimer?.cancel();
          debounceTimer = Timer(const Duration(milliseconds: 350), emitSummary);
        }
      }
    }

    // Coalesce alterações em lote do SQLite (sync linha a linha) para evitar tempestade HTTP (HIGH-26).
    void scheduleEmit() {
      if (controller.isClosed) return;
      debounceTimer?.cancel();
      debounceTimer = Timer(const Duration(milliseconds: 350), emitSummary);
    }

    controller = StreamController<DashboardSummary>(
      onListen: () {
        // Primeira emissão imediata; alterações subsequentes das tabelas são debounced (apenas em computadores).
        unawaited(emitSummary());
        if (OfflinePolicy.isOfflineModeEnabled) {
          subscriptions.add(_localDb.select(_localDb.patientsLocal).watch().skip(1).listen((_) => scheduleEmit()));
          subscriptions.add(_localDb.select(_localDb.appointmentsLocal).watch().skip(1).listen((_) => scheduleEmit()));
          subscriptions.add(_localDb.select(_localDb.evolutionsLocal).watch().skip(1).listen((_) => scheduleEmit()));
          subscriptions.add(_localDb.select(_localDb.treatmentItemsLocal).watch().skip(1).listen((_) => scheduleEmit()));
        }
      },
      onCancel: () async {
        debounceTimer?.cancel();
        for (final s in subscriptions) {
          await s.cancel();
        }
        await controller.close();
      },
    );

    return controller.stream;
  }

  Future<DashboardSummary?> _fetchRemoteSummary() async {
    final api = _apiClient;
    if (api == null || OfflineDemoSession.isActive) return null;
    try {
      final response = await api.instance.get('Dashboard/stats');
      if (response.data is Map) {
        return DashboardSummary.fromJson(
          Map<String, dynamic>.from(response.data as Map),
        );
      }
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) rethrow;
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      _logger.fine('Usando resumo local do dashboard (falha ao consultar servidor): $e');
    } catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      _logger.fine('Usando resumo local do dashboard (falha ao consultar servidor): $e');
    }
    return null;
  }

  Future<DashboardSummary> _readSummary() async {
    final remote = await _fetchRemoteSummary();
    if (remote != null) return remote;

    OfflinePolicy.ensureOfflineAllowed();

    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));
    final isDemo = OfflineDemoSession.isActive;
    final canUseUnsynced = await _canUseUnsyncedLocal();

    final allPatients = await _localDb.select(_localDb.patientsLocal).get();
    final patients = (isDemo
            ? allPatients.where((p) => OfflineDemoSession.isDemoId(p.id))
            : allPatients.where((p) => !OfflineDemoSession.isDemoId(p.id)))
        .where((p) => p.isSynced || canUseUnsynced)
        .toList();
    final allAppointments = await _localDb.select(_localDb.appointmentsLocal).get();
    final appointmentRows = (isDemo
            ? allAppointments.where((a) => OfflineDemoSession.isDemoId(a.id))
            : allAppointments.where((a) => !OfflineDemoSession.isDemoId(a.id)))
        .where((a) => a.isSynced || canUseUnsynced)
        .toList();

    int agendamentosHoje = 0;
    final startOfMonth = DateTime(now.year, now.month);
    final startOfNextMonth =
        (now.month < 12) ? DateTime(now.year, now.month + 1) : DateTime(now.year + 1, 1);
    int completedAppointmentsThisMonth = 0;

    for (final row in appointmentRows) {
      final startTime = _safeParse(row.startTime);
      final status = row.status.toLowerCase();
      final bool isToday = !startTime.isBefore(startOfDay) && startTime.isBefore(endOfDay);

      if (isToday) {
        final bool isCancelled = status == 'cancelled' || status == 'noshow' || status == 'missed';
        if (!isCancelled) {
          agendamentosHoje++;
        }
      }
      if (status == 'completed' &&
          !startTime.isBefore(startOfMonth) &&
          startTime.isBefore(startOfNextMonth)) {
        completedAppointmentsThisMonth++;
      }
    }

    // Alinha o contador local de atendimentos/procedimentos no mês (MED-09):
    // contabiliza evoluções registradas no mês e, na ausência delas, agendamentos concluídos no mês.
    final allEvolutions = await _localDb.select(_localDb.evolutionsLocal).get();
    final evolutionRows = (isDemo
            ? allEvolutions.where((e) => OfflineDemoSession.isDemoId(e.id))
            : allEvolutions.where((e) => !OfflineDemoSession.isDemoId(e.id)))
        .where((e) => e.isSynced || canUseUnsynced)
        .toList();
    int attendanceThisMonth = 0;
    for (final row in evolutionRows) {
      final createdAt = _safeParse(row.createdAt);
      if (!createdAt.isBefore(startOfMonth) && createdAt.isBefore(startOfNextMonth)) {
        attendanceThisMonth++;
      }
    }
    if (attendanceThisMonth == 0) {
      attendanceThisMonth = completedAppointmentsThisMonth;
    }

    return DashboardSummary(
      totalPacientes: patients.length,
      agendamentosHoje: agendamentosHoje,
      atendimentos: attendanceThisMonth,
    );
  }
}
