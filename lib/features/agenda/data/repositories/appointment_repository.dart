import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/repositories/i_appointment_repository.dart';

class AppointmentRepository implements IAppointmentRepository {
  final ApiClient _apiClient;
  final AppDatabase _localDb;
  final _logger = Logger('AppointmentRepository');

  AppointmentRepository(this._apiClient, this._localDb);

  @override
  Future<List<Appointment>> getAppointments({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    final remoteClinicNames = <String, String>{};
    try {
      final response = await _apiClient.instance.get(
        '/appointments',
        queryParameters: {
          'start': start.toUtc().toIso8601String(),
          'end': end.toUtc().toIso8601String(),
          if (clinicId != null) 'clinicId': clinicId,
        },
      );

      final rawData = response.data;
      List<dynamic> data = [];
      if (rawData is List) {
        data = rawData;
      } else if (rawData is Map) {
        data = rawData['items'] ?? rawData['data'] ?? [];
      }

      final remoteAppointments = data.map((item) => _appointmentFromJson(Map<String, dynamic>.from(item))).toList();
      for (final app in remoteAppointments) {
        if (app.clinicName != null && app.clinicName!.isNotEmpty) {
          remoteClinicNames[app.clinicId] = app.clinicName!;
        }
      }
      await _updateLocalCache(
        remoteAppointments,
        start: start,
        end: end,
        clinicId: clinicId,
      );
    } catch (e) {
      _logger.warning('Erro na busca remota: $e');
    }

    final localClinics = await _localDb.select(_localDb.clinicsLocal).get();
    final clinicNamesById = <String, String>{
      for (final c in localClinics) c.id: c.name,
      ...remoteClinicNames,
    };

    final results = await (_localDb.select(_localDb.appointmentsLocal)
          ..where((t) {
            var expr = t.startTime.isBetweenValues(start, end);
            if (clinicId != null) expr = expr & t.clinicId.equals(clinicId);
            if (OfflineDemoSession.isActive) {
              expr = expr & t.id.like('$kDemoOfflineIdPrefix%');
            }
            return expr;
          }))
        .get();

    return results
        .map((row) => _mapSchemaToEntity(row, clinicName: clinicNamesById[row.clinicId]))
        .toList();
  }

  @override
  Future<Appointment> scheduleAppointment(Appointment appointment) async {
    if (OfflineDemoSession.isActive) {
      final demoApp = OfflineDemoSession.isDemoId(appointment.id)
          ? appointment
          : appointment.copyWith(id: OfflineDemoSession.newDemoUuid());
      await _saveLocal(demoApp, true);
      return demoApp;
    }

    await _saveLocal(appointment, false);
    try {
      final response = await _apiClient.instance.post(
        '/appointments',
        data: _mapEntityToApiJson(appointment),
      );
      if (response.statusCode == 200 || response.statusCode == 201) {
        Appointment saved = appointment;
        if (response.data is Map) {
          final parsed = _appointmentFromJson(Map<String, dynamic>.from(response.data as Map));
          saved = parsed.copyWith(
            patientName: parsed.patientName.isNotEmpty ? parsed.patientName : appointment.patientName,
            clinicName: (parsed.clinicName != null && parsed.clinicName!.isNotEmpty)
                ? parsed.clinicName
                : appointment.clinicName,
          );
        }
        if (saved.id != appointment.id) {
          await (_localDb.delete(_localDb.appointmentsLocal)
                ..where((t) => t.id.equals(appointment.id)))
              .go();
        }
        await _saveLocal(saved, true);
        return saved;
      }
    } on DioException catch (e) {
      if (e.response != null) {
        await (_localDb.delete(_localDb.appointmentsLocal)
              ..where((t) => t.id.equals(appointment.id)))
            .go();
        final data = e.response?.data;
        String? message;
        if (data is String && data.trim().isNotEmpty) {
          message = data.trim();
        } else if (data is Map) {
          message = data['message']?.toString() ??
              data['title']?.toString() ??
              data['error']?.toString();
        }
        throw Exception(message ?? 'Erro ao salvar agendamento no servidor (HTTP ${e.response?.statusCode})');
      }
      _logger.warning('Sem conexão ao salvar agendamento; mantido localmente: $e');
    } catch (e) {
      _logger.warning('Erro inesperado ao sincronizar agendamento: $e');
    }
    return appointment;
  }

  @override
  Future<void> syncAppointments() async {
    final unsynced = await (_localDb.select(_localDb.appointmentsLocal)..where((t) => t.isSynced.equals(false))).get();
    for (final row in unsynced) {
      final entity = _mapSchemaToEntity(row);
      try {
        // Primeiro tenta atualizar agendamento já existente no servidor (status + horário)
        await _apiClient.instance.patch(
          '/appointments/${entity.id}/status',
          data: {'status': entity.status.apiValue},
        );
        try {
          await _apiClient.instance.put(
            '/appointments/${entity.id}/reschedule',
            data: {
              'startTime': entity.startTime.toUtc().toIso8601String(),
              'endTime': entity.endTime.toUtc().toIso8601String(),
            },
          );
        } on DioException catch (rescheduleErr) {
          if (rescheduleErr.response?.statusCode != 409) rethrow;
        }
        await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(entity.id))).write(
          const AppointmentsLocalCompanion(isSynced: Value(true)),
        );
      } on DioException catch (e) {
        if (e.response?.statusCode == 404) {
          // Agendamento foi criado offline e ainda não existe no servidor -> cria via POST
          try {
            await scheduleAppointment(entity);
          } catch (postErr) {
            _logger.warning('Falha ao criar agendamento offline ${entity.id} no servidor: $postErr');
          }
        } else {
          _logger.warning('Falha ao sincronizar agendamento ${entity.id}: $e');
        }
      } catch (e) {
        _logger.warning('Erro inesperado ao sincronizar agendamento ${entity.id}: $e');
      }
    }
  }

  @override
  Future<void> updateAppointmentStatus(String id, AppointmentStatus status) async {
    if (OfflineDemoSession.isActive) {
      await _updateLocalStatus(id, status, true);
      return;
    }
    try {
      await _apiClient.instance.patch(
        '/appointments/$id/status',
        data: {'status': status.apiValue},
      );
      await _updateLocalStatus(id, status, true);
    } on DioException catch (e) {
      if (e.response != null) {
        final data = e.response?.data;
        String? message;
        if (data is String && data.trim().isNotEmpty) {
          message = data.trim();
        } else if (data is Map) {
          message = data['message']?.toString() ??
              data['title']?.toString() ??
              data['error']?.toString();
        }
        throw Exception(
          message ?? 'Erro ao atualizar status no servidor (HTTP ${e.response?.statusCode})',
        );
      }
      await _updateLocalStatus(id, status, false);
      _logger.warning('Sem conexão ao atualizar status; mantido localmente: $e');
    }
  }

  @override
  Future<void> registerArrival(String id) async {
    final now = DateTime.now();
    if (OfflineDemoSession.isActive) {
      await _updateLocalStatus(id, AppointmentStatus.arrived, true, arrivalTime: now);
      return;
    }
    await _apiClient.instance.patch('/appointments/$id/arrival');
    await _updateLocalStatus(id, AppointmentStatus.arrived, true, arrivalTime: now);
  }

  @override
  Future<void> registerStart(String id) async {
    final now = DateTime.now();
    if (OfflineDemoSession.isActive) {
      await _updateLocalStatus(id, AppointmentStatus.inProgress, true, actualStartTime: now);
      return;
    }
    await _apiClient.instance.patch('/appointments/$id/start');
    await _updateLocalStatus(id, AppointmentStatus.inProgress, true, actualStartTime: now);
  }

  @override
  Future<void> registerFinish(String id) async {
    final now = DateTime.now();
    if (OfflineDemoSession.isActive) {
      await _updateLocalStatus(id, AppointmentStatus.completed, true, actualEndTime: now);
      return;
    }
    await _apiClient.instance.patch('/appointments/$id/finish');
    await _updateLocalStatus(id, AppointmentStatus.completed, true, actualEndTime: now);
  }

  @override
  Future<void> rescheduleAppointment(String id, DateTime newStart, DateTime newEnd) async {
    if (OfflineDemoSession.isActive) {
      await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
        AppointmentsLocalCompanion(
          startTime: Value(newStart),
          endTime: Value(newEnd),
          isSynced: const Value(true),
        ),
      );
      return;
    }
    try {
      await _apiClient.instance.put(
        '/appointments/$id/reschedule',
        data: {
          'startTime': newStart.toUtc().toIso8601String(),
          'endTime': newEnd.toUtc().toIso8601String(),
        },
      );
      await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
        AppointmentsLocalCompanion(
          startTime: Value(newStart),
          endTime: Value(newEnd),
          isSynced: const Value(true),
        ),
      );
    } on DioException catch (e) {
      if (e.response != null) {
        final data = e.response?.data;
        String? message;
        if (data is String && data.trim().isNotEmpty) {
          message = data.trim();
        } else if (data is Map) {
          message = data['message']?.toString() ?? data['title']?.toString();
        }
        throw Exception(message ?? 'Erro ao reagendar consulta (HTTP ${e.response?.statusCode})');
      }
      await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
        AppointmentsLocalCompanion(
          startTime: Value(newStart),
          endTime: Value(newEnd),
          isSynced: const Value(false),
        ),
      );
      _logger.warning('Sem conexão ao reagendar; salvo localmente: $e');
    }
  }

  Future<void> _updateLocalStatus(
    String id,
    AppointmentStatus status,
    bool isSynced, {
    DateTime? arrivalTime,
    DateTime? actualStartTime,
    DateTime? actualEndTime,
  }) async {
    await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
      AppointmentsLocalCompanion(
        status: Value(status.name),
        isSynced: Value(isSynced),
        arrivalTime: arrivalTime != null ? Value(arrivalTime) : const Value.absent(),
        actualStartTime: actualStartTime != null ? Value(actualStartTime) : const Value.absent(),
        actualEndTime: actualEndTime != null ? Value(actualEndTime) : const Value.absent(),
      ),
    );
  }

  Future<void> _saveLocal(Appointment app, bool isSynced) async {
    await _localDb.into(_localDb.appointmentsLocal).insertOnConflictUpdate(
      AppointmentsLocalCompanion(
        id: Value(app.id),
        patientId: Value(app.patientId),
        patientName: Value(app.patientName),
        doctorId: Value(app.doctorId),
        doctorName: Value(app.doctorName),
        studentId: Value(app.studentId),
        studentName: Value(app.studentName),
        professorId: Value(app.professorId),
        professorName: Value(app.professorName),
        startTime: Value(app.startTime),
        endTime: Value(app.endTime),
        arrivalTime: Value(app.arrivalTime),
        actualStartTime: Value(app.actualStartTime),
        actualEndTime: Value(app.actualEndTime),
        status: Value(app.status.name),
        procedureName: Value(app.procedureName),
        notes: Value(app.notes),
        clinicId: Value(app.clinicId),
        isSynced: Value(isSynced),
      ),
    );
  }

  Future<void> _updateLocalCache(
    List<Appointment> appointments, {
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    final remoteIds = appointments.map((a) => a.id).toSet();
    final existingRows = await (_localDb.select(_localDb.appointmentsLocal)
          ..where((t) {
            var expr = t.startTime.isBetweenValues(start, end);
            if (clinicId != null) {
              expr = expr & t.clinicId.equals(clinicId);
            }
            return expr;
          }))
        .get();

    final unsyncedIds = existingRows.where((r) => !r.isSynced).map((r) => r.id).toSet();

    for (final row in existingRows) {
      if (row.isSynced && !remoteIds.contains(row.id)) {
        await (_localDb.delete(_localDb.appointmentsLocal)
              ..where((t) => t.id.equals(row.id)))
            .go();
      }
    }

    // Remove eventuais cópias locais antigas (ex.: salvas com clinicId legado)
    // do mesmo paciente e horário quando o registro oficial chega do servidor.
    for (final app in appointments) {
      if (unsyncedIds.contains(app.id)) continue;
      await (_localDb.delete(_localDb.appointmentsLocal)
            ..where(
              (t) =>
                  t.id.isNotValue(app.id) &
                  t.patientId.equals(app.patientId) &
                  t.startTime.equals(app.startTime),
            ))
          .go();
      await _saveLocal(app, true);
    }
  }

  Appointment _appointmentFromJson(Map<String, dynamic> json) {
    return Appointment.fromJson(json);
  }

  Appointment _mapSchemaToEntity(AppointmentsLocalData row, {String? clinicName}) {
    return Appointment(
      id: row.id,
      patientId: row.patientId,
      patientName: row.patientName,
      doctorId: row.doctorId,
      doctorName: row.doctorName,
      studentId: row.studentId,
      studentName: row.studentName,
      professorId: row.professorId,
      professorName: row.professorName,
      startTime: row.startTime,
      endTime: row.endTime,
      arrivalTime: row.arrivalTime,
      actualStartTime: row.actualStartTime,
      actualEndTime: row.actualEndTime,
      status: AppointmentStatus.values.firstWhere((e) => e.name == row.status, orElse: () => AppointmentStatus.scheduled),
      procedureName: row.procedureName,
      notes: row.notes,
      clinicId: row.clinicId,
      clinicName: clinicName,
    );
  }

  Map<String, dynamic> _mapEntityToApiJson(Appointment app) => {
    'id': app.id,
    'patientId': app.patientId,
    'doctorId': app.doctorId,
    'clinicId': app.clinicId,
    'clinicName': app.clinicName,
    'startTime': app.startTime.toUtc().toIso8601String(),
    'endTime': app.endTime.toUtc().toIso8601String(),
    'procedureName': app.procedureName,
    'notes': app.notes,
    'studentId': app.studentId,
    'studentName': app.studentName,
    'professorId': app.professorId,
    'professorName': app.professorName,
  };
}
