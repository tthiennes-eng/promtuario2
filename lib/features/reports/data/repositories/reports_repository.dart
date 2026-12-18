import '../../../../core/database/local_database.dart';
import '../../../../core/demo/offline_demo_seeder.dart';
import '../../../../core/network/api_client.dart';
import '../../domain/entities/report_data.dart';
import '../../domain/repositories/i_reports_repository.dart';

/// Implementação do repositório de relatórios com suporte a filtros por clínica e fallback local.
class ReportsRepository implements IReportsRepository {
  final ApiClient _apiClient;
  final AppDatabase? _localDb;

  ReportsRepository(this._apiClient, [this._localDb]);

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
          if (clinicId != null) 'clinicId': clinicId,
        });

        final List<dynamic> data = response.data;
        return data.map((json) => SpecialtyProduction.fromJson(json)).toList();
      } catch (_) {
        if (_localDb == null) rethrow;
      }
    }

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
          if (clinicId != null) 'clinicId': clinicId,
        });

        return ClinicPerformanceMetrics.fromJson(response.data);
      } catch (_) {
        if (_localDb == null) rethrow;
      }
    }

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

    final endInclusive = DateTime(end.year, end.month, end.day, 23, 59, 59);
    final clinics = await db.select(db.clinicsLocal).get();
    final clinicNames = <String, String>{for (final c in clinics) c.id: c.name};
    final allAppointments = await db.select(db.appointmentsLocal).get();
    final appointments = OfflineDemoSession.isActive
        ? allAppointments.where((a) => OfflineDemoSession.isDemoId(a.id)).toList()
        : allAppointments;

    final filtered = appointments.where((a) {
      if (a.startTime.isBefore(start) || a.startTime.isAfter(endInclusive)) {
        return false;
      }
      if (clinicId != null && clinicId.isNotEmpty && a.clinicId != clinicId) {
        return false;
      }
      return true;
    }).toList();

    final absences = filtered.where((a) {
      final st = a.status.toLowerCase();
      return st == 'noshow' || st == 'missed';
    }).length;
    final completed = filtered.where((a) => a.status.toLowerCase() == 'completed').length;

    final byClinic = <String, List<AppointmentsLocalData>>{};
    for (final a in filtered) {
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

    final total = filtered.length;
    final absenceRate = total == 0 ? 0.0 : (absences / total) * 100.0;
    final occupancyRate = total == 0 ? 0.0 : (completed / total) * 100.0;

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
      } catch (_) {
        if (_localDb == null) rethrow;
      }
    }

    return _buildLocalAcademicProduction(start: start, end: effectiveEnd, clinicId: clinicId);
  }

  Future<List<AcademicProductionItem>> _buildLocalAcademicProduction({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    final db = _localDb;
    if (db == null) return const [];

    final endInclusive = DateTime(end.year, end.month, end.day, 23, 59, 59);
    final clinics = await db.select(db.clinicsLocal).get();
    final clinicNameFilter = (clinicId != null && clinicId.isNotEmpty)
        ? clinics.where((c) => c.id == clinicId).firstOrNull?.name.toLowerCase()
        : null;

    final allAppts = await db.select(db.appointmentsLocal).get();
    final appts = (OfflineDemoSession.isActive
            ? allAppts.where((a) => OfflineDemoSession.isDemoId(a.id))
            : allAppts)
        .where((a) {
      if (a.startTime.isBefore(start) || a.startTime.isAfter(endInclusive)) return false;
      if (clinicId != null && clinicId.isNotEmpty && a.clinicId != clinicId) return false;
      return true;
    }).toList();

    final allEvos = await db.select(db.evolutionsLocal).get();
    final evos = (OfflineDemoSession.isActive
            ? allEvos.where((e) => OfflineDemoSession.isDemoId(e.patientId))
            : allEvos)
        .where((e) {
      if (e.createdAt.isBefore(start) || e.createdAt.isAfter(endInclusive)) return false;
      if (clinicNameFilter != null &&
          clinicNameFilter.isNotEmpty &&
          (e.clinicName ?? '').toLowerCase() != clinicNameFilter) {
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
