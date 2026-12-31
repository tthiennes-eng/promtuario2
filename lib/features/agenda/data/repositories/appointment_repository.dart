import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:logging/logging.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/utils/prontuario_code_generator.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/entities/registration_queue_item.dart';
import 'package:promt/features/agenda/domain/repositories/i_appointment_repository.dart';
import 'package:promt/features/agenda/domain/services/registration_order_helper.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';

class AppointmentRepository implements IAppointmentRepository {
  final ApiClient _apiClient;
  final AppDatabase _localDb;
  final Future<bool> Function()? _canUseUnsyncedLocalFn;
  final _logger = Logger('AppointmentRepository');

  AppointmentRepository(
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

  Future<({Map<String, int> orderByPatient, Map<String, String> codeByPatient})>
      _loadLocalPatientMeta() async {
    if (!OfflinePolicy.isOfflineModeEnabled) {
      return (orderByPatient: <String, int>{}, codeByPatient: <String, String>{});
    }
    final query = _localDb.select(_localDb.patientsLocal);
    if (OfflineDemoSession.isActive) {
      query.where((t) => t.id.like('$kDemoOfflineIdPrefix%'));
    }
    final rows = await query.get();
    final patients = rows
        .map((r) => Patient(
              id: r.id,
              fullName: r.fullName,
              cpf: r.cpf,
              prontuarioCode: r.prontuarioCode,
              registrationOrder: r.registrationOrder,
              birthDate: r.birthDate,
              createdAt: r.createdAt,
            ))
        .toList();
    final orderMap = computePatientRegistrationOrderMap(patients);
    final codeMap = <String, String>{
      for (final p in patients) p.id: p.displayProntuarioCode,
    };
    return (orderByPatient: orderMap, codeByPatient: codeMap);
  }

  Set<String> _expandClinicIds(String clinicId, List<ClinicLocalData> localClinics) {
    final ids = <String>{clinicId};
    for (final c in localClinics) {
      final detId = Clinic.deterministicId(c.name);
      if (c.id == clinicId || detId == clinicId) {
        ids.add(c.id);
        ids.add(detId);
      }
    }
    return ids;
  }

  @override
  Future<List<Appointment>> getAppointments({
    required DateTime start,
    required DateTime end,
    String? clinicId,
    bool throwOnRemoteError = false,
  }) async {
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final remoteClinicNames = <String, String>{};
    final remoteOrderByPatient = <String, int>{};
    final remoteCodeByPatient = <String, String>{};
    List<Appointment>? remoteAppointments;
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
        final nested = rawData['items'] ?? rawData['data'];
        if (nested is List) data = nested;
      }

      remoteAppointments = data
          .whereType<Map>()
          .map((item) => _appointmentFromJson(Map<String, dynamic>.from(item)))
          .toList();
      for (final app in remoteAppointments) {
        if (app.clinicName != null && app.clinicName!.isNotEmpty) {
          remoteClinicNames[app.clinicId] = app.clinicName!;
        }
        if (app.patientRegistrationOrder != null && app.patientRegistrationOrder! > 0) {
          remoteOrderByPatient[app.patientId] = app.patientRegistrationOrder!;
        }
        if (app.patientProntuarioCode != null && app.patientProntuarioCode!.isNotEmpty) {
          remoteCodeByPatient[app.patientId] = app.patientProntuarioCode!;
        }
      }
      if (!offlineAllowed) {
        return remoteAppointments
            .map((app) => app.copyWith(
                  clinicName: (app.clinicName != null && app.clinicName!.isNotEmpty)
                      ? app.clinicName
                      : remoteClinicNames[app.clinicId],
                  patientRegistrationOrder:
                      app.patientRegistrationOrder ?? remoteOrderByPatient[app.patientId],
                  patientProntuarioCode: (app.patientProntuarioCode != null &&
                          app.patientProntuarioCode!.isNotEmpty)
                      ? app.patientProntuarioCode
                      : (remoteCodeByPatient[app.patientId] ??
                          ProntuarioCodeGenerator.fromPatientId(app.patientId)),
                ))
            .toList();
      }
      await _updateLocalCache(
        remoteAppointments,
        start: start,
        end: end,
        clinicId: clinicId,
      );
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403 || throwOnRemoteError) rethrow;
      if (!offlineAllowed) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      _logger.warning('Erro na busca remota: $e');
    } catch (e) {
      if (throwOnRemoteError) rethrow;
      if (!offlineAllowed) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      _logger.warning('Erro na busca remota: $e');
    }

    OfflinePolicy.ensureOfflineAllowed();

    final localClinics = await _localDb.select(_localDb.clinicsLocal).get();
    final clinicNamesById = <String, String>{
      for (final c in localClinics) c.id: c.name,
      ...remoteClinicNames,
    };
    final localMeta = await _loadLocalPatientMeta();
    final orderByPatient = <String, int>{
      ...localMeta.orderByPatient,
      ...remoteOrderByPatient,
    };
    final codeByPatient = <String, String>{
      ...localMeta.codeByPatient,
      ...remoteCodeByPatient,
    };

    final expandedClinicIds = clinicId != null
        ? _expandClinicIds(clinicId, localClinics)
        : null;

    final canUseUnsynced = await _canUseUnsyncedLocal();

    if (remoteAppointments != null) {
      final mappedById = <String, Appointment>{};
      for (final app in remoteAppointments) {
        mappedById[app.id] = app.copyWith(
          clinicName: (app.clinicName != null && app.clinicName!.isNotEmpty)
              ? app.clinicName
              : clinicNamesById[app.clinicId],
          patientRegistrationOrder:
              app.patientRegistrationOrder ?? orderByPatient[app.patientId],
          patientProntuarioCode:
              (app.patientProntuarioCode != null && app.patientProntuarioCode!.isNotEmpty)
                  ? app.patientProntuarioCode
                  : (codeByPatient[app.patientId] ??
                      ProntuarioCodeGenerator.fromPatientId(app.patientId)),
        );
      }
      if (canUseUnsynced) {
        final unsyncedLocal = await (_localDb.select(_localDb.appointmentsLocal)
              ..where((t) {
                var expr = t.isSynced.equals(false) &
                    t.endTime.isBiggerThanValue(start) &
                    t.startTime.isSmallerThanValue(end);
                if (expandedClinicIds != null) {
                  expr = expr & t.clinicId.isIn(expandedClinicIds);
                }
                if (OfflineDemoSession.isActive) {
                  expr = expr & t.id.like('$kDemoOfflineIdPrefix%');
                }
                return expr;
              }))
            .get();
        for (final row in unsyncedLocal) {
          if (!OfflineDemoSession.isActive && OfflineDemoSession.isDemoId(row.id)) continue;
          mappedById[row.id] = _mapSchemaToEntity(
            row,
            clinicName: clinicNamesById[row.clinicId],
            patientRegistrationOrder: orderByPatient[row.patientId],
            patientProntuarioCode: codeByPatient[row.patientId] ??
                ProntuarioCodeGenerator.fromPatientId(row.patientId),
          );
        }
      }
      return mappedById.values.toList();
    }

    final results = await (_localDb.select(_localDb.appointmentsLocal)
          ..where((t) {
            var expr = t.endTime.isBiggerThanValue(start) & t.startTime.isSmallerThanValue(end);
            if (expandedClinicIds != null) {
              expr = expr & t.clinicId.isIn(expandedClinicIds);
            }
            if (OfflineDemoSession.isActive) {
              expr = expr & t.id.like('$kDemoOfflineIdPrefix%');
            }
            return expr;
          }))
        .get();

    final mappedById = <String, Appointment>{};
    for (final row in results) {
      if (!OfflineDemoSession.isActive && OfflineDemoSession.isDemoId(row.id)) continue;
      if (!row.isSynced && !canUseUnsynced) continue;
      mappedById[row.id] = _mapSchemaToEntity(
        row,
        clinicName: clinicNamesById[row.clinicId],
        patientRegistrationOrder: orderByPatient[row.patientId],
        patientProntuarioCode: codeByPatient[row.patientId] ??
            ProntuarioCodeGenerator.fromPatientId(row.patientId),
      );
    }
    return mappedById.values.toList();
  }

  @override
  Future<List<RegistrationQueueItem>> getRegistrationQueue({String? clinicId}) async {
    if (!OfflineDemoSession.isActive) {
      try {
        const pageSize = 200;
        const maxPages = 50;
        final accumulated = <RegistrationQueueItem>[];
        final seenPatientIds = <String>{};
        int? totalCount;

        for (var page = 1; page <= maxPages; page++) {
          final response = await _apiClient.instance.get(
            '/appointments/registration-queue',
            queryParameters: {
              if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
              'page': page,
              'pageSize': pageSize,
            },
          );
          if (response.data is! List) {
            break;
          }
          final rawTotal = response.headers.value('X-Total-Count') ??
              response.headers.value('x-total-count');
          if (rawTotal != null) {
            totalCount = int.tryParse(rawTotal.trim()) ?? totalCount;
          }

          final pageItems = (response.data as List)
              .whereType<Map>()
              .map((m) => RegistrationQueueItem.fromJson(Map<String, dynamic>.from(m)))
              .toList();

          for (final item in pageItems) {
            if (seenPatientIds.add(item.patientId)) {
              accumulated.add(item);
            }
          }

          if (totalCount != null) {
            if (page * pageSize >= totalCount) {
              break;
            }
          } else if (pageItems.length < pageSize) {
            break;
          }
        }
        return accumulated;
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Usando fila local de ordem de cadastro (falha remota): $e');
      } catch (e) {
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Usando fila local de ordem de cadastro (falha remota): $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    final canUseUnsynced = await _canUseUnsyncedLocal();
    final patientsQuery = _localDb.select(_localDb.patientsLocal);
    final apptsQuery = _localDb.select(_localDb.appointmentsLocal);
    if (OfflineDemoSession.isActive) {
      patientsQuery.where((t) => t.id.like('$kDemoOfflineIdPrefix%'));
      apptsQuery.where((t) => t.id.like('$kDemoOfflineIdPrefix%'));
    }

    final rawPatientRows = await patientsQuery.get();
    final rawApptRows = await apptsQuery.get();
    final rawClinicRows = await _localDb.select(_localDb.clinicsLocal).get();
    final rawTreatmentRows = await _localDb.select(_localDb.treatmentItemsLocal).get();

    final patientRows = rawPatientRows.where((r) {
      if (!OfflineDemoSession.isActive && OfflineDemoSession.isDemoId(r.id)) return false;
      return r.isSynced || canUseUnsynced;
    }).toList();
    final visiblePatientIds = patientRows.map((r) => r.id).toSet();

    final apptRows = rawApptRows.where((r) {
      if (!OfflineDemoSession.isActive && OfflineDemoSession.isDemoId(r.id)) return false;
      if (!r.isSynced && !canUseUnsynced) return false;
      return visiblePatientIds.contains(r.patientId);
    }).toList();

    final clinicRows = rawClinicRows.where((c) {
      return OfflineDemoSession.isActive
          ? OfflineDemoSession.isDemoId(c.id)
          : !OfflineDemoSession.isDemoId(c.id);
    }).toList();

    final treatmentRows = rawTreatmentRows.where((t) {
      if (!OfflineDemoSession.isActive && OfflineDemoSession.isDemoId(t.id)) return false;
      if (!t.isSynced && !canUseUnsynced) return false;
      return visiblePatientIds.contains(t.planId);
    }).toList();

    final patients = patientRows
        .map((r) => Patient(
              id: r.id,
              fullName: r.fullName,
              cpf: r.cpf,
              prontuarioCode: r.prontuarioCode,
              registrationOrder: r.registrationOrder,
              birthDate: r.birthDate,
              createdAt: r.createdAt,
            ))
        .toList();

    final clinics = clinicRows
        .map((c) => Clinic(
              id: c.id,
              name: c.name,
              description: c.description ?? '',
              location: c.location ?? '',
              capacity: c.capacity,
              isActive: c.isActive,
              startHour: c.startHour,
              endHour: c.endHour,
              slotDurationMinutes: c.slotDurationMinutes,
            ))
        .toList();
    final clinicNames = <String, String>{for (final c in clinics) c.id: c.name};

    final appointments = apptRows
        .map((row) => _mapSchemaToEntity(row, clinicName: clinicNames[row.clinicId]))
        .toList();

    final treatmentSnapshots = treatmentRows
        .map((t) => TreatmentItemSnapshot(
              patientId: t.planId,
              procedureName: t.procedureName,
              status: t.status,
            ))
        .toList();

    return buildLocalRegistrationQueue(
      patients: patients,
      appointments: appointments,
      treatmentItems: treatmentSnapshots,
      clinics: clinics,
      clinicId: clinicId,
    );
  }

  Future<Appointment> _postAppointmentToServer(Appointment appointment) async {
    final response = await _apiClient.instance.post(
      '/appointments',
      data: _mapEntityToApiJson(appointment),
    );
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
    if (OfflinePolicy.isOfflineModeEnabled) {
      if (saved.id != appointment.id) {
        await (_localDb.delete(_localDb.appointmentsLocal)
              ..where((t) => t.id.equals(appointment.id)))
            .go();
      }
      await _saveLocal(saved, true);
    }
    return saved;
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

    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final canWriteQueue = offlineAllowed && await _canUseUnsyncedLocal();
    if (canWriteQueue) {
      await _saveLocal(appointment, false);
    }
    try {
      return await _postAppointmentToServer(appointment);
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (!offlineAllowed) {
        if (_isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        throw Exception(_extractDioError(e, 'Erro ao salvar agendamento no servidor'));
      }
      // Somente remove o registro local em rejeição definitiva 4xx; em 5xx ou sem rede mantém isSynced=false para retry.
      if (status != null && status >= 400 && status < 500) {
        if (canWriteQueue) {
          await (_localDb.delete(_localDb.appointmentsLocal)
                ..where((t) => t.id.equals(appointment.id)))
              .go();
        }
        throw Exception(_extractDioError(e, 'Erro ao salvar agendamento no servidor'));
      }
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      _logger.warning('Sem conexão/erro temporário ao salvar agendamento; mantido localmente: $e');
    } catch (e) {
      if (!offlineAllowed || e is ForeignOfflineQueueException) rethrow;
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      if (!offlineAllowed) rethrow;
      _logger.warning('Erro inesperado ao sincronizar agendamento: $e');
    }
    return appointment;
  }

  bool _isConnectivityError(DioException e) =>
      e.response == null ||
      e.type == DioExceptionType.connectionTimeout ||
      e.type == DioExceptionType.connectionError ||
      e.type == DioExceptionType.receiveTimeout ||
      e.type == DioExceptionType.sendTimeout;

  String _extractDioError(DioException e, String fallback) {
    final data = e.response?.data;
    if (data is String && data.trim().isNotEmpty) return data.trim();
    if (data is Map) {
      final msg = data['message']?.toString() ??
          data['title']?.toString() ??
          data['error']?.toString();
      if (msg != null && msg.trim().isNotEmpty) return msg.trim();
    }
    return '$fallback (HTTP ${e.response?.statusCode})';
  }

  Future<void> _replayStatusToServer(String appointmentId, AppointmentStatus status) async {
    if (status == AppointmentStatus.arrived) {
      await _apiClient.instance.patch('/appointments/$appointmentId/arrival');
    } else if (status == AppointmentStatus.inProgress) {
      await _apiClient.instance.patch('/appointments/$appointmentId/start');
    } else if (status == AppointmentStatus.completed) {
      await _apiClient.instance.patch('/appointments/$appointmentId/finish');
    } else if (status != AppointmentStatus.scheduled) {
      await _apiClient.instance.patch(
        '/appointments/$appointmentId/status',
        data: {'status': status.apiValue},
      );
    }
  }

  Future<void> _reconcileFromServer(
    String appointmentId, {
    bool allowDeleteOnNotFound = false,
  }) async {
    try {
      final res = await _apiClient.instance.get('/appointments/$appointmentId');
      if (res.statusCode == 200 && res.data is Map) {
        final serverEntity = _appointmentFromJson(Map<String, dynamic>.from(res.data as Map));
        await _saveLocal(serverEntity, true);
        return;
      }
    } on DioException catch (e) {
      // Nunca deleta registro local em 403, 500 ou erro de rede; apenas em 404 explícito quando permitido.
      if (e.response?.statusCode == 404 && allowDeleteOnNotFound) {
        await (_localDb.delete(_localDb.appointmentsLocal)
              ..where((t) => t.id.equals(appointmentId)))
            .go();
      }
    } catch (_) {}
  }

  @override
  Future<void> syncAppointments() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final unsyncedPatientIds = (await (_localDb.select(_localDb.patientsLocal)
              ..where((t) => t.isSynced.equals(false)))
            .get())
        .map((p) => p.id)
        .toSet();
    final unsynced = await (_localDb.select(_localDb.appointmentsLocal)..where((t) => t.isSynced.equals(false))).get();
    for (final row in unsynced) {
      if (unsyncedPatientIds.contains(row.patientId)) {
        _logger.info('Agendamento pendente (${row.id}) aguardando sincronização do paciente ${row.patientId}.');
        continue;
      }
      final entity = _mapSchemaToEntity(row);
      try {
        final isActiveStatus = entity.status != AppointmentStatus.cancelled &&
            entity.status != AppointmentStatus.noShow &&
            entity.status != AppointmentStatus.missed &&
            entity.status != AppointmentStatus.completed;

        // Reagenda primeiro enquanto a consulta ainda pode estar ativa no servidor (inclusive quando
        // o usuário reagendou offline e depois concluiu/cancelou antes de voltar a ficar online).
        try {
          await _apiClient.instance.put(
            '/appointments/${entity.id}/reschedule',
            data: {
              'startTime': entity.startTime.toUtc().toIso8601String(),
              'endTime': entity.endTime.toUtc().toIso8601String(),
            },
          );
        } on DioException catch (rescheduleErr) {
          final rs = rescheduleErr.response?.statusCode;
          if (rs == 404) {
            rethrow; // Deixa cair no fluxo de criação offline abaixo
          } else if (rs == 403) {
            // Se o horário no servidor já coincide com o local, não houve reagendamento
            // (ex.: Aluno iniciou/finalizou atendimento offline): prossegue para PATCH /start|/finish|/arrival.
            bool timesMatchServer = false;
            try {
              final serverRes = await _apiClient.instance.get('/appointments/${entity.id}');
              if (serverRes.statusCode == 200 && serverRes.data is Map) {
                final serverAppt = _appointmentFromJson(
                  Map<String, dynamic>.from(serverRes.data as Map),
                );
                final startDiff = serverAppt.startTime
                    .toUtc()
                    .difference(entity.startTime.toUtc())
                    .inSeconds
                    .abs();
                final endDiff = serverAppt.endTime
                    .toUtc()
                    .difference(entity.endTime.toUtc())
                    .inSeconds
                    .abs();
                timesMatchServer = startDiff <= 1 && endDiff <= 1;
              }
            } catch (_) {}
            if (!timesMatchServer) {
              // Mantém pendente (isSynced=false) para usuário autorizado sincronizar o reagendamento.
              _logger.info('Reagendamento offline ${entity.id} mantido pendente após HTTP 403.');
              continue;
            }
            _logger.info(
              'PUT /reschedule retornou 403 para ${entity.id}, mas horários coincidem com o servidor; prosseguindo para sincronizar status.',
            );
          } else if (rs == 400 && !isActiveStatus) {
            // Servidor já está em status terminal (ex.: concluído/cancelado): prossegue para sincronizar status sem descartar.
            _logger.info('PUT /reschedule retornou 400 para agendamento terminal ${entity.id}; prosseguindo com sincronização de status.');
          } else if (rs == 400 || rs == 409) {
            // Horário rejeitado pelo servidor: reconcilia do servidor em vez de marcar horário rejeitado como sincronizado.
            await _reconcileFromServer(entity.id, allowDeleteOnNotFound: false);
            _logger.info('Reagendamento ${entity.id} rejeitado (HTTP $rs) e reconciliado com o servidor.');
            continue;
          } else {
            rethrow;
          }
        }

        if (entity.status == AppointmentStatus.inProgress) {
          await _apiClient.instance.patch('/appointments/${entity.id}/start');
        } else if (entity.status == AppointmentStatus.completed) {
          await _apiClient.instance.patch('/appointments/${entity.id}/finish');
        } else if (entity.status == AppointmentStatus.arrived) {
          await _apiClient.instance.patch('/appointments/${entity.id}/arrival');
        } else if (entity.status != AppointmentStatus.scheduled) {
          await _apiClient.instance.patch(
            '/appointments/${entity.id}/status',
            data: {'status': entity.status.apiValue},
          );
        }
        await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(entity.id))).write(
          const AppointmentsLocalCompanion(isSynced: Value(true)),
        );
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 404) {
          // Agendamento foi criado offline e ainda não existe no servidor -> cria via POST
          try {
            final created = await _postAppointmentToServer(entity);
            // Preserva transições de status feitas offline após o cadastro local
            if (entity.status != AppointmentStatus.scheduled) {
              try {
                await _replayStatusToServer(created.id, entity.status);
                await _updateLocalStatus(
                  created.id,
                  entity.status,
                  true,
                  arrivalTime: entity.arrivalTime,
                  actualStartTime: entity.actualStartTime,
                  actualEndTime: entity.actualEndTime,
                );
              } on DioException catch (stErr) {
                final ss = stErr.response?.statusCode;
                if (ss == null || ss >= 500 || ss == 403) {
                  await _updateLocalStatus(
                    created.id,
                    entity.status,
                    false,
                    arrivalTime: entity.arrivalTime,
                    actualStartTime: entity.actualStartTime,
                    actualEndTime: entity.actualEndTime,
                  );
                } else {
                  await _reconcileFromServer(created.id, allowDeleteOnNotFound: false);
                }
              }
            }
          } on DioException catch (postErr) {
            final postStatus = postErr.response?.statusCode;
            if (postStatus == 400 || postStatus == 409) {
              await (_localDb.delete(_localDb.appointmentsLocal)
                    ..where((t) => t.id.equals(entity.id)))
                  .go();
              _logger.info('Agendamento offline inválido/conflitante descartado: ${entity.id} (HTTP $postStatus)');
            } else if (postStatus == 403) {
              _logger.info('Usuário atual sem permissão para criar agendamento offline ${entity.id}; mantido na fila.');
            } else {
              _logger.warning('Falha temporária ao criar agendamento offline ${entity.id} no servidor: $postErr');
            }
          } catch (postErr) {
            _logger.warning('Falha ao criar agendamento offline ${entity.id} no servidor: $postErr');
          }
        } else if (status == 400 || status == 409) {
          // Servidor rejeitou definitivamente a alteração: restaura a versão oficial do servidor sem apagar em erro transitório.
          await _reconcileFromServer(entity.id, allowDeleteOnNotFound: false);
          _logger.info('Pendência de agendamento reconciliada com servidor após HTTP $status: ${entity.id}');
        } else if (status == 403) {
          // Nunca apaga nem sobrescreve registro local em 403: mantém pendente para um usuário autorizado.
          _logger.info('Pendência de agendamento ${entity.id} mantida na fila após HTTP 403.');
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
      if (!_isConnectivityError(e)) {
        throw Exception(_extractDioError(e, 'Erro ao atualizar status no servidor'));
      }
      OfflinePolicy.ensureOfflineAllowed();
      if (!await _canUseUnsyncedLocal()) {
        throw const ForeignOfflineQueueException();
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
    try {
      await _apiClient.instance.patch('/appointments/$id/arrival');
      await _updateLocalStatus(id, AppointmentStatus.arrived, true, arrivalTime: now);
    } on DioException catch (e) {
      if (!_isConnectivityError(e)) {
        throw Exception(_extractDioError(e, 'Erro ao registrar chegada'));
      }
      OfflinePolicy.ensureOfflineAllowed();
      if (!await _canUseUnsyncedLocal()) {
        throw const ForeignOfflineQueueException();
      }
      await _updateLocalStatus(id, AppointmentStatus.arrived, false, arrivalTime: now);
      _logger.warning('Sem conexão ao registrar chegada; mantido localmente: $e');
    }
  }

  @override
  Future<void> registerStart(String id) async {
    final now = DateTime.now();
    if (OfflineDemoSession.isActive) {
      await _updateLocalStatus(id, AppointmentStatus.inProgress, true, actualStartTime: now);
      return;
    }
    try {
      await _apiClient.instance.patch('/appointments/$id/start');
      await _updateLocalStatus(id, AppointmentStatus.inProgress, true, actualStartTime: now);
    } on DioException catch (e) {
      if (!_isConnectivityError(e)) {
        throw Exception(_extractDioError(e, 'Erro ao iniciar atendimento'));
      }
      OfflinePolicy.ensureOfflineAllowed();
      if (!await _canUseUnsyncedLocal()) {
        throw const ForeignOfflineQueueException();
      }
      await _updateLocalStatus(id, AppointmentStatus.inProgress, false, actualStartTime: now);
      _logger.warning('Sem conexão ao iniciar atendimento; mantido localmente: $e');
    }
  }

  @override
  Future<void> registerFinish(String id) async {
    final now = DateTime.now();
    if (OfflineDemoSession.isActive) {
      await _updateLocalStatus(id, AppointmentStatus.completed, true, actualEndTime: now);
      return;
    }
    try {
      await _apiClient.instance.patch('/appointments/$id/finish');
      await _updateLocalStatus(id, AppointmentStatus.completed, true, actualEndTime: now);
    } on DioException catch (e) {
      if (!_isConnectivityError(e)) {
        throw Exception(_extractDioError(e, 'Erro ao finalizar atendimento'));
      }
      OfflinePolicy.ensureOfflineAllowed();
      if (!await _canUseUnsyncedLocal()) {
        throw const ForeignOfflineQueueException();
      }
      await _updateLocalStatus(id, AppointmentStatus.completed, false, actualEndTime: now);
      _logger.warning('Sem conexão ao finalizar atendimento; mantido localmente: $e');
    }
  }

  @override
  Future<void> claimAppointment(
    String id, {
    String? studentId,
    String? studentName,
    bool startImmediately = false,
  }) async {
    final trimmedName = (studentName ?? '').trim();
    if (OfflineDemoSession.isActive) {
      final now = DateTime.now();
      await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
        AppointmentsLocalCompanion(
          studentId: studentId != null && studentId.isNotEmpty ? Value(studentId) : const Value.absent(),
          studentName: trimmedName.isNotEmpty ? Value(trimmedName) : const Value.absent(),
          status: startImmediately ? const Value('inProgress') : const Value.absent(),
          actualStartTime: startImmediately ? Value(now) : const Value.absent(),
          isSynced: const Value(true),
        ),
      );
      if (startImmediately) {
        await _removeLocalWaitListForAppointment(id);
      }
      return;
    }

    try {
      final response = await _apiClient.instance.patch(
        '/appointments/$id/claim',
        data: {
          if (trimmedName.isNotEmpty) 'studentName': trimmedName,
          'startImmediately': startImmediately,
        },
      );
      if (OfflinePolicy.isOfflineModeEnabled) {
        final canWriteQueue = await _canUseUnsyncedLocal();
        final existing = await (_localDb.select(_localDb.appointmentsLocal)
              ..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (canWriteQueue || existing == null || existing.isSynced) {
          var startedNow = startImmediately;
          if (response.data is Map) {
            final updated = Appointment.fromJson(Map<String, dynamic>.from(response.data as Map));
            startedNow = startedNow || updated.status == AppointmentStatus.inProgress;
            await _saveLocal(updated, true);
          } else {
            final now = DateTime.now();
            await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
              AppointmentsLocalCompanion(
                studentId: studentId != null && studentId.isNotEmpty ? Value(studentId) : const Value.absent(),
                studentName: trimmedName.isNotEmpty ? Value(trimmedName) : const Value.absent(),
                status: startImmediately ? const Value('inProgress') : const Value.absent(),
                actualStartTime: startImmediately ? Value(now) : const Value.absent(),
                isSynced: const Value(true),
              ),
            );
          }
          if (startedNow) {
            await _removeLocalWaitListForAppointment(id);
          }
        }
      }
    } on DioException catch (e) {
      if (_isConnectivityError(e) && !OfflinePolicy.isOfflineModeEnabled) {
        throw const OfflineDisabledException();
      }
      throw Exception(_extractDioError(e, 'Erro ao assumir atendimento'));
    }
  }

  @override
  Future<void> assignStudent(
    String id, {
    required String studentId,
    String? studentName,
  }) async {
    final trimmedName = (studentName ?? '').trim();
    if (OfflineDemoSession.isActive) {
      await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
        AppointmentsLocalCompanion(
          studentId: Value(studentId),
          studentName: trimmedName.isNotEmpty ? Value(trimmedName) : const Value.absent(),
          isSynced: const Value(true),
        ),
      );
      return;
    }

    try {
      final response = await _apiClient.instance.patch(
        '/appointments/$id/assign-student',
        data: {
          'studentId': studentId,
          if (trimmedName.isNotEmpty) 'studentName': trimmedName,
        },
      );
      if (OfflinePolicy.isOfflineModeEnabled) {
        final canWriteQueue = await _canUseUnsyncedLocal();
        final existing = await (_localDb.select(_localDb.appointmentsLocal)
              ..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (canWriteQueue || existing == null || existing.isSynced) {
          if (response.data is Map) {
            final updated = Appointment.fromJson(Map<String, dynamic>.from(response.data as Map));
            await _saveLocal(updated, true);
          } else {
            await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
              AppointmentsLocalCompanion(
                studentId: Value(studentId),
                studentName: trimmedName.isNotEmpty ? Value(trimmedName) : const Value.absent(),
                isSynced: const Value(true),
              ),
            );
          }
        }
      }
    } on DioException catch (e) {
      if (_isConnectivityError(e) && !OfflinePolicy.isOfflineModeEnabled) {
        throw const OfflineDisabledException();
      }
      throw Exception(_extractDioError(e, 'Erro ao atribuir aluno'));
    }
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
      if (OfflinePolicy.isOfflineModeEnabled) {
        final canWriteQueue = await _canUseUnsyncedLocal();
        final existing = await (_localDb.select(_localDb.appointmentsLocal)
              ..where((t) => t.id.equals(id)))
            .getSingleOrNull();
        if (canWriteQueue || existing == null || existing.isSynced) {
          await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
            AppointmentsLocalCompanion(
              startTime: Value(newStart),
              endTime: Value(newEnd),
              isSynced: const Value(true),
            ),
          );
        }
      }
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
      OfflinePolicy.ensureOfflineAllowed();
      if (!await _canUseUnsyncedLocal()) {
        throw const ForeignOfflineQueueException();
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
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    if (isSynced && !await _canUseUnsyncedLocal()) {
      final existing = await (_localDb.select(_localDb.appointmentsLocal)
            ..where((t) => t.id.equals(id)))
          .getSingleOrNull();
      if (existing != null && !existing.isSynced) {
        return;
      }
    }
    await (_localDb.update(_localDb.appointmentsLocal)..where((t) => t.id.equals(id))).write(
      AppointmentsLocalCompanion(
        status: Value(status.name),
        isSynced: Value(isSynced),
        arrivalTime: arrivalTime != null ? Value(arrivalTime) : const Value.absent(),
        actualStartTime: actualStartTime != null ? Value(actualStartTime) : const Value.absent(),
        actualEndTime: actualEndTime != null ? Value(actualEndTime) : const Value.absent(),
      ),
    );

    if (status == AppointmentStatus.inProgress || status == AppointmentStatus.completed) {
      await _removeLocalWaitListForAppointment(id);
    }
  }

  Future<void> _removeLocalWaitListForAppointment(String appointmentId) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    try {
      final row = await (_localDb.select(_localDb.appointmentsLocal)
            ..where((t) => t.id.equals(appointmentId)))
          .getSingleOrNull();
      if (row != null) {
        final clinicIds = <String>{row.clinicId};
        final localClinics = await _localDb.select(_localDb.clinicsLocal).get();
        for (final c in localClinics) {
          final detId = Clinic.deterministicId(c.name);
          if (c.id == row.clinicId || detId == row.clinicId) {
            clinicIds.add(c.id);
            clinicIds.add(detId);
          }
        }
        await (_localDb.delete(_localDb.waitListLocal)
              ..where((t) =>
                  t.patientId.equals(row.patientId) &
                  t.clinicId.isIn(clinicIds)))
            .go();
      }
    } catch (_) {}
  }

  Future<void> _saveLocal(Appointment app, bool isSynced) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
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
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final remoteIds = appointments.map((a) => a.id).toSet();
    final localClinics = await _localDb.select(_localDb.clinicsLocal).get();
    final expandedClinicIds = clinicId != null
        ? _expandClinicIds(clinicId, localClinics)
        : null;
    final existingRows = await (_localDb.select(_localDb.appointmentsLocal)
          ..where((t) {
            var expr = t.endTime.isBiggerThanValue(start) & t.startTime.isSmallerThanValue(end);
            if (expandedClinicIds != null) {
              expr = expr & t.clinicId.isIn(expandedClinicIds);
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
    // do mesmo paciente e horário quando o registro oficial chega do servidor,
    // preservando histórico legítimo de consultas canceladas ou faltas.
    for (final app in appointments) {
      if (unsyncedIds.contains(app.id)) continue;
      final isAppTerminal = app.status == AppointmentStatus.cancelled ||
          app.status == AppointmentStatus.noShow ||
          app.status == AppointmentStatus.missed;
      if (!isAppTerminal) {
        await (_localDb.delete(_localDb.appointmentsLocal)
              ..where(
                (t) =>
                    t.id.isNotValue(app.id) &
                    t.patientId.equals(app.patientId) &
                    t.startTime.equals(app.startTime) &
                    t.status.isNotIn(const ['cancelled', 'noShow', 'missed']),
              ))
            .go();
      }
      await _saveLocal(app, true);
    }
  }

  Appointment _appointmentFromJson(Map<String, dynamic> json) {
    return Appointment.fromJson(json);
  }

  Appointment _mapSchemaToEntity(
    AppointmentsLocalData row, {
    String? clinicName,
    int? patientRegistrationOrder,
    String? patientProntuarioCode,
  }) {
    return Appointment(
      id: row.id,
      patientId: row.patientId,
      patientName: row.patientName,
      patientRegistrationOrder: patientRegistrationOrder,
      patientProntuarioCode: patientProntuarioCode,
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

  @override
  Future<AppointmentReminderResult> sendReminder(String id) async {
    if (OfflineDemoSession.isActive) {
      return AppointmentReminderResult(
        appointmentId: id,
        patientName: 'Paciente',
        clinicName: 'Clínica Odontológica',
        reminderMessage: 'Lembrete de consulta registrado (Modo Demo).',
      );
    }
    try {
      final response = await _apiClient.instance.post('/appointments/$id/reminder');
      if (response.data is Map) {
        return AppointmentReminderResult.fromJson(
          Map<String, dynamic>.from(response.data as Map),
        );
      }
      throw const FormatException('Resposta inesperada ao registrar lembrete da consulta.');
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
  }
}
