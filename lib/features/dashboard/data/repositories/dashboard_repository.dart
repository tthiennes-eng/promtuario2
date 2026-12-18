import 'dart:async';
import 'package:logging/logging.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/dashboard/domain/models/dashboard_summary.dart';
import 'package:promt/features/dashboard/domain/repositories/i_dashboard_repository.dart';

class DashboardRepository implements IDashboardRepository {
  DashboardRepository(this._localDb, [this._apiClient]);

  final AppDatabase _localDb;
  final ApiClient? _apiClient;
  final _logger = Logger('DashboardRepository');

  /// Converte dinamicamente qualquer valor para DateTime de forma segura.
  DateTime _safeParse(dynamic v) {
    if (v == null || v.toString().trim().isEmpty || v.toString() == 'null') {
      return DateTime.now();
    }
    if (v is DateTime) return v.isUtc ? v.toLocal() : v;
    if (v is int) {
      if (v < 10000000000) return DateTime.fromMillisecondsSinceEpoch(v * 1000).toLocal();
      return DateTime.fromMillisecondsSinceEpoch(v).toLocal();
    }
    try {
      final s = v.toString();
      final dateStr = (s.contains('T') || s.contains(' ')) ? s : '${s}T00:00:00';
      final dt = DateTime.parse(dateStr);
      return dt.isUtc ? dt.toLocal() : dt;
    } catch (_) {
      return DateTime.now();
    }
  }

  @override
  Stream<DashboardSummary> watchSummary() {
    late StreamController<DashboardSummary> controller;
    final subscriptions = <StreamSubscription<dynamic>>[];

    Future<void> emitSummary() async {
      if (controller.isClosed) return;
      try {
        final summary = await _readSummary();
        if (!controller.isClosed) controller.add(summary);
      } catch (error) {
        _logger.severe('Erro no dashboard: $error');
      }
    }

    controller = StreamController<DashboardSummary>(
      onListen: () {
        emitSummary();
        subscriptions.add(_localDb.select(_localDb.patientsLocal).watch().listen((_) => emitSummary()));
        subscriptions.add(_localDb.select(_localDb.appointmentsLocal).watch().listen((_) => emitSummary()));
        subscriptions.add(_localDb.select(_localDb.evolutionsLocal).watch().listen((_) => emitSummary()));
      },
      onCancel: () async {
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
        final map = Map<String, dynamic>.from(response.data as Map);
        int parseInt(dynamic v) => v is num ? v.toInt() : int.tryParse((v ?? '').toString()) ?? 0;
        return DashboardSummary(
          totalPacientes: parseInt(map['totalPatients'] ?? map['TotalPatients']),
          agendamentosHoje: parseInt(map['appointmentsToday'] ?? map['AppointmentsToday']),
          atendimentos: parseInt(map['proceduresThisMonth'] ?? map['ProceduresThisMonth']),
        );
      }
    } catch (e) {
      _logger.fine('Usando resumo local do dashboard (falha ao consultar servidor): $e');
    }
    return null;
  }

  Future<DashboardSummary> _readSummary() async {
    final remote = await _fetchRemoteSummary();
    if (remote != null) return remote;

    final now = DateTime.now();
    final startOfDay = DateTime(now.year, now.month, now.day);
    final endOfDay = startOfDay.add(const Duration(days: 1));
    final isDemo = OfflineDemoSession.isActive;

    final allPatients = await _localDb.select(_localDb.patientsLocal).get();
    final patients = isDemo
        ? allPatients.where((p) => OfflineDemoSession.isDemoId(p.id)).toList()
        : allPatients;
    final allAppointments = await _localDb.select(_localDb.appointmentsLocal).get();
    final appointmentRows = isDemo
        ? allAppointments.where((a) => OfflineDemoSession.isDemoId(a.id)).toList()
        : allAppointments;

    int agendamentosHoje = 0;
    for (final row in appointmentRows) {
      final startTime = _safeParse(row.startTime);
      final bool isToday = !startTime.isBefore(startOfDay) && startTime.isBefore(endOfDay);

      if (isToday) {
        final status = row.status.toLowerCase();
        final bool isCancelled = status == 'cancelled' || status == 'noshow' || status == 'missed';
        if (!isCancelled) {
          agendamentosHoje++;
        }
      }
    }

    final allEvolutions = await _localDb.select(_localDb.evolutionsLocal).get();
    final evolutionRows = isDemo
        ? allEvolutions.where((e) => OfflineDemoSession.isDemoId(e.id)).toList()
        : allEvolutions;
    final startOfMonth = DateTime(now.year, now.month);
    final startOfNextMonth = (now.month < 12) ? DateTime(now.year, now.month + 1) : DateTime(now.year + 1, 1);

    int attendanceThisMonth = 0;
    for (final row in evolutionRows) {
      final createdAt = _safeParse(row.createdAt);
      if (!createdAt.isBefore(startOfMonth) && createdAt.isBefore(startOfNextMonth)) {
        attendanceThisMonth++;
      }
    }

    return DashboardSummary(
      totalPacientes: patients.length,
      agendamentosHoje: agendamentosHoje,
      atendimentos: attendanceThisMonth,
    );
  }
}
