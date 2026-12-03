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

  @override
  Future<List<SpecialtyProduction>> getProductionBySpecialty({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('/reports/production', queryParameters: {
          'startDate': start.toUtc().toIso8601String(),
          'endDate': end.toUtc().toIso8601String(),
          if (clinicId != null) 'clinicId': clinicId,
        });

        final List<dynamic> data = response.data;
        return data.map((json) => SpecialtyProduction.fromJson(json)).toList();
      } catch (_) {
        if (_localDb == null) rethrow;
      }
    }

    final metrics = await _buildLocalMetrics(start: start, end: end, clinicId: clinicId);
    return metrics.specialtyProduction;
  }

  @override
  Future<ClinicPerformanceMetrics> getClinicMetrics({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('/reports/metrics', queryParameters: {
          'startDate': start.toUtc().toIso8601String(),
          'endDate': end.toUtc().toIso8601String(),
          if (clinicId != null) 'clinicId': clinicId,
        });

        return ClinicPerformanceMetrics.fromJson(response.data);
      } catch (_) {
        if (_localDb == null) rethrow;
      }
    }

    return _buildLocalMetrics(start: start, end: end, clinicId: clinicId);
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

    final total = filtered.length;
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
      final groupDone = group.where((a) {
        final st = a.status.toLowerCase();
        return st == 'completed' || st == 'inprogress' || st == 'confirmed';
      }).length;
      final eff = group.isEmpty ? 0.0 : (groupDone / group.length) * 100.0;
      return SpecialtyProduction(
        specialty: entry.key,
        appointmentCount: group.length,
        efficiencyRate: eff,
      );
    }).toList()
      ..sort((a, b) => b.appointmentCount.compareTo(a.appointmentCount));

    final absenceRate = total == 0 ? 0.0 : (absences / total) * 100.0;
    final occupancyRate = total == 0 ? 0.0 : ((total - absences) / total) * 100.0;

    return ClinicPerformanceMetrics(
      totalProceduresThisMonth: completed > 0 ? completed : total,
      occupancyRate: occupancyRate,
      absenceRate: absenceRate,
      specialtyProduction: specialtyProduction,
    );
  }
}
