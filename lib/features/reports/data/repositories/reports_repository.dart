import 'package:dio/dio.dart';
import '../../../../core/database/local_database.dart';
import '../../../../core/demo/offline_demo_seeder.dart';
import '../../../../core/network/api_client.dart';
import '../../../../core/security/offline_policy.dart';
import '../../domain/entities/report_data.dart';
import '../../domain/repositories/i_reports_repository.dart';

/// Implementação do repositório de relatórios com suporte a filtros por clínica e fallback local.
class ReportsRepository implements IReportsRepository {
  final ApiClient _apiClient;
  final AppDatabase? _localDb;
  final Future<bool> Function()? _canUseUnsyncedLocalFn;

  ReportsRepository(this._apiClient, [this._localDb, this._canUseUnsyncedLocalFn]);

  Future<bool> _canUseUnsyncedLocal() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return false;
    if (OfflineDemoSession.isActive) return true;
    final fn = _canUseUnsyncedLocalFn;
    if (fn == null) return true;
    return await fn();
  }

  DateTime _endOfDayIfMidnight(DateTime end) {
    if (end.hour == 0 && end.minute == 0 && end.second == 0 && end.millisecond == 0) {
      return DateTime(end.year, end.month, end.day, 23, 59, 59);
    }
    return end;
  }

  @override
  Future<List<SpecialtyProduction>> getProductionBySpecialty({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    final effectiveEnd = _endOfDayIfMidnight(end);
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('/reports/production', queryParameters: {
          'startDate': start.toUtc().toIso8601String(),
          'endDate': effectiveEnd.toUtc().toIso8601String(),
          if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
        });

        final raw = response.data;
        if (raw is! List) {
          throw const FormatException('Resposta inválida de produção por especialidade.');
        }
        return raw
            .whereType<Map>()
            .map((json) => SpecialtyProduction.fromJson(Map<String, dynamic>.from(json)))
            .toList();
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403 || _localDb == null) rethrow;
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
      } catch (e) {
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        if (_localDb == null) rethrow;
      }
    }

    OfflinePolicy.ensureOfflineAllowed();
    final metrics = await _buildLocalMetrics(start: start, end: effectiveEnd, clinicId: clinicId);
    return metrics.specialtyProduction;
  }

  @override
  Future<ClinicPerformanceMetrics> getClinicMetrics({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    final effectiveEnd = _endOfDayIfMidnight(end);
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('/reports/metrics', queryParameters: {
          'startDate': start.toUtc().toIso8601String(),
          'endDate': effectiveEnd.toUtc().toIso8601String(),
          if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
        });

        final raw = response.data;
        if (raw is! Map) {
          throw const FormatException('Resposta inválida de métricas da clínica.');
        }
        return ClinicPerformanceMetrics.fromJson(Map<String, dynamic>.from(raw));
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403 || _localDb == null) rethrow;
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
      } catch (e) {
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        if (_localDb == null) rethrow;
      }
    }

    OfflinePolicy.ensureOfflineAllowed();
    return _buildLocalMetrics(start: start, end: effectiveEnd, clinicId: clinicId);
  }

  Future<ClinicPerformanceMetrics> _buildLocalMetrics({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    final db = _localDb;
    if (db == null) {
      return const ClinicPerformanceMetrics(
        totalProceduresThisMonth: 0,
        occupancyRate: 0,
        absenceRate: 0,
        specialtyProduction: [],
      );
    }

    final canUseUnsynced = await _canUseUnsyncedLocal();
    final endInclusive = DateTime(end.year, end.month, end.day, 23, 59, 59);
    final clinics = await db.select(db.clinicsLocal).get();
    final clinicNames = <String, String>{for (final c in clinics) c.id: c.name};
    final allAppointments = await db.select(db.appointmentsLocal).get();
    final appointments = (OfflineDemoSession.isActive
            ? allAppointments.where((a) => OfflineDemoSession.isDemoId(a.id))
            : allAppointments.where((a) => !OfflineDemoSession.isDemoId(a.id)))
        .where((a) => a.isSynced || canUseUnsynced)
        .toList();

    final filtered = appointments.where((a) {
      final localStart = a.startTime.toLocal();
      if (localStart.isBefore(start) || localStart.isAfter(endInclusive)) {
        return false;
      }
      if (clinicId != null && clinicId.isNotEmpty && a.clinicId != clinicId) {
        return false;
      }
      return true;
    }).toList();

    final nonCancelled = filtered.where((a) => a.status.toLowerCase() != 'cancelled').toList();
    final absences = nonCancelled.where((a) {
      final st = a.status.toLowerCase();
      return st == 'noshow' || st == 'missed';
    }).length;
    final completed = nonCancelled.where((a) => a.status.toLowerCase() == 'completed').length;

    final byClinic = <String, List<AppointmentsLocalData>>{};
    for (final a in nonCancelled) {
      final label = clinicNames[a.clinicId] ?? 'Clínica Geral';
      byClinic.putIfAbsent(label, () => []).add(a);
    }

    final specialtyProduction = byClinic.entries.map((entry) {
      final group = entry.value;
      final groupDone = group.where((a) => a.status.toLowerCase() == 'completed').length;
      final eff = group.isEmpty ? 0.0 : (groupDone / group.length) * 100.0;
      return SpecialtyProduction(
        specialty: entry.key,
        appointmentCount: group.length,
        efficiencyRate: eff,
      );
    }).toList()
      ..sort((a, b) => b.appointmentCount.compareTo(a.appointmentCount));

    final denominator = nonCancelled.length;
    final absenceRate = denominator == 0 ? 0.0 : (absences / denominator) * 100.0;
    final occupancyRate = denominator == 0 ? 0.0 : (completed / denominator) * 100.0;

    return ClinicPerformanceMetrics(
      totalProceduresThisMonth: completed,
      occupancyRate: occupancyRate,
      absenceRate: absenceRate,
      specialtyProduction: specialtyProduction,
    );
  }

  @override
  Future<List<AcademicProductionItem>> getAcademicProduction({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    final effectiveEnd = _endOfDayIfMidnight(end);
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get(
          '/reports/academic-production',
          queryParameters: {
            'startDate': start.toUtc().toIso8601String(),
            'endDate': effectiveEnd.toUtc().toIso8601String(),
            if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
          },
        );
        final list = response.data is List ? response.data as List : const [];
        return list
            .whereType<Map>()
            .map((e) => AcademicProductionItem.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403 || _localDb == null) rethrow;
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
      } catch (e) {
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        if (_localDb == null) rethrow;
      }
    }

    OfflinePolicy.ensureOfflineAllowed();
    return _buildLocalAcademicProduction(start: start, end: effectiveEnd, clinicId: clinicId);
  }

  Future<List<AcademicProductionItem>> _buildLocalAcademicProduction({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    final db = _localDb;
    if (db == null) return const [];

    final canUseUnsynced = await _canUseUnsyncedLocal();
    final endInclusive = DateTime(end.year, end.month, end.day, 23, 59, 59);
    final clinics = await db.select(db.clinicsLocal).get();
    final clinicNameFilter = (clinicId != null && clinicId.isNotEmpty)
        ? clinics.where((c) => c.id == clinicId).firstOrNull?.name.trim().toLowerCase()
        : null;

    final allAppts = await db.select(db.appointmentsLocal).get();
    final appts = (OfflineDemoSession.isActive
            ? allAppts.where((a) => OfflineDemoSession.isDemoId(a.id))
            : allAppts.where((a) => !OfflineDemoSession.isDemoId(a.id)))
        .where((a) => a.isSynced || canUseUnsynced)
        .where((a) {
      final localStart = a.startTime.toLocal();
      if (localStart.isBefore(start) || localStart.isAfter(endInclusive)) return false;
      if (clinicId != null && clinicId.isNotEmpty && a.clinicId != clinicId) return false;
      return true;
    }).toList();

    final allEvos = await db.select(db.evolutionsLocal).get();
    final evos = (OfflineDemoSession.isActive
            ? allEvos.where((e) => OfflineDemoSession.isDemoId(e.patientId))
            : allEvos.where((e) => !OfflineDemoSession.isDemoId(e.patientId)))
        .where((e) => e.isSynced || canUseUnsynced)
        .where((e) {
      final localCreated = e.createdAt.toLocal();
      if (localCreated.isBefore(start) || localCreated.isAfter(endInclusive)) return false;
      if (clinicNameFilter != null &&
          clinicNameFilter.isNotEmpty &&
          (e.clinicName ?? '').trim().toLowerCase() != clinicNameFilter) {
        return false;
      }
      return true;
    }).toList();

    final buckets = <String, _AcademicBucket>{};
    void addEntry(
      String? rawName,
      String role, {
      int totalAppt = 0,
      int doneAppt = 0,
      int signedEvo = 0,
      int pendingEvo = 0,
      int doneProc = 0,
    }) {
      final name = rawName?.trim() ?? '';
      final lower = name.toLowerCase();
      if (name.isEmpty ||
          lower == 'não informado' ||
          lower == 'nao informado' ||
          lower == 'não atribuído' ||
          lower == 'nao atribuido') {
        return;
      }
      final key = '${role.toLowerCase()}:$lower';
      final cur = buckets.putIfAbsent(key, () => _AcademicBucket(name, role));
      cur.totalAppts += totalAppt;
      cur.doneAppts += doneAppt;
      cur.signedEvos += signedEvo;
      cur.pendingEvos += pendingEvo;
      cur.doneProcs += doneProc;
    }

    for (final a in appts) {
      final isDone = a.status.toLowerCase() == 'completed';
      final proc = isDone && (a.procedureName?.trim().isNotEmpty ?? false) ? 1 : 0;
      addEntry(a.studentName, 'Aluno', totalAppt: 1, doneAppt: isDone ? 1 : 0, doneProc: proc);
      addEntry(a.professorName, 'Professor', totalAppt: 1, doneAppt: isDone ? 1 : 0, doneProc: proc);
    }

    for (final e in evos) {
      addEntry(
        e.studentName,
        'Aluno',
        signedEvo: e.isSignedByProfessor ? 1 : 0,
        pendingEvo: e.isSignedByProfessor ? 0 : 1,
      );
      if (e.professorName != null && e.professorName != e.studentName) {
        addEntry(
          e.professorName,
          'Professor',
          signedEvo: e.isSignedByProfessor ? 1 : 0,
          pendingEvo: e.isSignedByProfessor ? 0 : 1,
        );
      }
    }

    final result = buckets.values
        .map(
          (b) => AcademicProductionItem(
            personName: b.name,
            role: b.role,
            totalAppointments: b.totalAppts,
            completedAppointments: b.doneAppts,
            signedEvolutions: b.signedEvos,
            pendingEvolutions: b.pendingEvos,
            completedProcedures: b.doneProcs > 0 ? b.doneProcs : b.signedEvos,
          ),
        )
        .toList()
      ..sort((a, b) => (b.completedAppointments + b.signedEvolutions)
          .compareTo(a.completedAppointments + a.signedEvolutions));
    return result;
  }
}

class _AcademicBucket {
  final String name;
  final String role;
  int totalAppts = 0;
  int doneAppts = 0;
  int signedEvos = 0;
  int pendingEvos = 0;
  int doneProcs = 0;

  _AcademicBucket(this.name, this.role);
}
