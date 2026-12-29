import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart' as drift_db;
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';

class ProceduresRepository implements IProceduresRepository {
  final ApiClient _apiClient;
  final drift_db.AppDatabase _localDb;
  final Future<bool> Function()? _canUseUnsyncedLocal;

  static const String _pendingSyncKey = '_pendingSync';
  static const String _pendingCreateKey = '_pendingCreate';

  /// Último erro retornado pela API ao carregar clínicas (usado para diagnóstico na UI).
  static String? lastClinicsError;

  ProceduresRepository(this._apiClient, this._localDb, [this._canUseUnsyncedLocal]);

  Future<bool> _canReadUnsynced() async {
    final check = _canUseUnsyncedLocal;
    if (check == null) return true;
    try {
      return await check();
    } catch (_) {
      return false;
    }
  }

  Map<String, dynamic>? _decodeMetadata(String? raw, {bool stripInternal = true}) {
    if (raw == null || raw.trim().isEmpty) return null;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        final map = Map<String, dynamic>.from(decoded);
        if (stripInternal) {
          map.remove(_pendingSyncKey);
          map.remove(_pendingCreateKey);
          if (map.isEmpty) return null;
        }
        return map;
      }
    } catch (_) {}
    return null;
  }

  bool _isPendingRow(drift_db.ClinicLocalData row) {
    final meta = _decodeMetadata(row.metadataJson, stripInternal: false);
    return meta?[_pendingSyncKey] == true;
  }

  Map<String, dynamic> _sanitizedClinicPayload(Clinic clinic, {bool includeId = true}) {
    final cleanedMeta = clinic.metadata == null
        ? null
        : (Map<String, dynamic>.from(clinic.metadata!)
          ..remove(_pendingSyncKey)
          ..remove(_pendingCreateKey));
    final payload = Map<String, dynamic>.from(
      clinic.copyWith(metadata: cleanedMeta).toJson(),
    );
    if (!includeId) {
      payload.remove('id');
    }
    return payload;
  }

  bool _isNetworkError(DioException e) {
    return e.response == null ||
        e.type == DioExceptionType.connectionTimeout ||
        e.type == DioExceptionType.receiveTimeout ||
        e.type == DioExceptionType.sendTimeout ||
        e.type == DioExceptionType.connectionError;
  }

  List<dynamic>? _extractList(dynamic rawData) {
    if (rawData is List) return rawData;
    if (rawData is Map) {
      for (final key in const ['data', 'value', 'items']) {
        final candidate = rawData[key];
        if (candidate is List) return candidate;
      }
    }
    return null;
  }

  @override
  Future<List<Clinic>> getClinics({bool onlyActive = true, bool throwOnRemoteError = false}) async {
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    try {
      final response = await _apiClient.instance.get('/clinics');
      final data = _extractList(response.data);
      if (data == null) {
        throw const FormatException('Resposta inválida ao listar clínicas.');
      }
      lastClinicsError = null;
      final clinics = Clinic.sortBySequence(
        data
            .whereType<Map>()
            .map((json) => Clinic.fromJson(Map<String, dynamic>.from(json)))
            .where((c) => c.id.trim().isNotEmpty && c.name.trim().isNotEmpty),
      );

      if (!offlineAllowed) {
        return onlyActive ? clinics.where((c) => c.isActive).toList() : clinics;
      }

      // Mantém o cache local sincronizado preservando edições offline pendentes e metadados locais.
      try {
        final remoteIds = clinics.map((c) => c.id).toSet();
        final existingLocal = await _localDb.select(_localDb.clinicsLocal).get();
        final existingById = {for (final row in existingLocal) row.id: row};

        for (final row in existingLocal) {
          if (!remoteIds.contains(row.id) && !_isPendingRow(row)) {
            await (_localDb.delete(_localDb.clinicsLocal)
                  ..where((t) => t.id.equals(row.id)))
                .go();
          }
        }

        for (final clinic in clinics) {
          final existing = existingById[clinic.id];
          if (existing != null && _isPendingRow(existing)) {
            continue;
          }
          final safeName = clinic.name.trim();
          final clampedName = safeName.length > 255 ? safeName.substring(0, 255) : safeName;
          final effectiveMeta = clinic.metadata ?? _decodeMetadata(existing?.metadataJson);
          await _localDb
              .into(_localDb.clinicsLocal)
              .insertOnConflictUpdate(
                drift_db.ClinicsLocalCompanion(
                  id: Value(clinic.id),
                  name: Value(clampedName),
                  description: Value(clinic.description),
                  location: Value(clinic.location),
                  capacity: Value(clinic.capacity),
                  isActive: Value(clinic.isActive),
                  startHour: Value(clinic.startHour),
                  endHour: Value(clinic.endHour),
                  slotDurationMinutes: Value(clinic.slotDurationMinutes),
                  metadataJson: Value(
                    effectiveMeta != null ? jsonEncode(effectiveMeta) : null,
                  ),
                ),
              );
        }
      } catch (cacheErr) {
        debugPrint('Aviso ao atualizar cache local de clínicas: $cacheErr');
      }

      if (clinics.isNotEmpty) {
        final existingLocal = await _localDb.select(_localDb.clinicsLocal).get();
        final existingMetaById = {
          for (final row in existingLocal) row.id: _decodeMetadata(row.metadataJson),
        };
        final merged = clinics
            .map((c) => c.metadata != null ? c : c.copyWith(metadata: existingMetaById[c.id]))
            .toList();
        return onlyActive ? merged.where((c) => c.isActive).toList() : merged;
      }

      // Se o servidor retornou lista vazia, tenta cache local e depois a lista padrão de 11 clínicas.
      final fallback = await _loadLocalOrDefaultClinics(onlyActive: onlyActive);
      return fallback;
    } catch (e) {
      if (e is DioException) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        final body = e.response?.data;
        lastClinicsError = status != null
            ? 'HTTP $status${body != null ? ': $body' : ''}'
            : '${e.type.name}: ${e.message ?? e.error ?? ''}';
      } else {
        lastClinicsError = e.toString();
      }
      if (throwOnRemoteError) rethrow;
      if (!offlineAllowed) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      debugPrint('Erro ao carregar clínicas da API (usando cache local/padrão): $lastClinicsError');
      return _loadLocalOrDefaultClinics(onlyActive: onlyActive);
    }
  }

  Future<List<Clinic>> _loadLocalOrDefaultClinics({required bool onlyActive}) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return const [];
    try {
      final isDemo = OfflineDemoSession.isActive;
      final canUseUnsynced = isDemo || await _canReadUnsynced();
      final localClinics = await _localDb.select(_localDb.clinicsLocal).get();
      final scopedClinics = localClinics.where((row) {
        final inScope = isDemo
            ? OfflineDemoSession.isDemoId(row.id)
            : !OfflineDemoSession.isDemoId(row.id);
        return inScope && (!_isPendingRow(row) || canUseUnsynced);
      }).toList();
      if (scopedClinics.isNotEmpty) {
        final mapped = Clinic.sortBySequence(
          scopedClinics.map(
            (row) => Clinic(
              id: row.id,
              name: row.name,
              description: row.description ?? '',
              location: row.location ?? '',
              capacity: row.capacity,
              isActive: row.isActive,
              startHour: row.startHour,
              endHour: row.endHour,
              slotDurationMinutes: row.slotDurationMinutes,
              metadata: _decodeMetadata(row.metadataJson),
            ),
          ),
        );
        final filtered = onlyActive ? mapped.where((c) => c.isActive).toList() : mapped;
        if (filtered.isNotEmpty) return filtered;
      }
    } catch (localErr) {
      debugPrint('Aviso ao ler clínicas do cache local: $localErr');
    }
    return Clinic.defaultClinics();
  }

  Future<void> _upsertLocalClinic(
    Clinic clinic, {
    required String id,
    bool pendingSync = false,
    bool pendingCreate = false,
  }) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final meta = <String, dynamic>{
      if (clinic.metadata != null) ...clinic.metadata!,
    }
      ..remove(_pendingSyncKey)
      ..remove(_pendingCreateKey);
    if (pendingSync) {
      meta[_pendingSyncKey] = true;
      if (pendingCreate) {
        meta[_pendingCreateKey] = true;
      }
    }
    final safeName = clinic.name.trim();
    final clampedName = safeName.length > 255 ? safeName.substring(0, 255) : safeName;
    await _localDb.into(_localDb.clinicsLocal).insertOnConflictUpdate(
          drift_db.ClinicsLocalCompanion(
            id: Value(id),
            name: Value(clampedName),
            description: Value(clinic.description),
            location: Value(clinic.location),
            capacity: Value(clinic.capacity),
            isActive: Value(clinic.isActive),
            startHour: Value(clinic.startHour),
            endHour: Value(clinic.endHour),
            slotDurationMinutes: Value(clinic.slotDurationMinutes),
            metadataJson: Value(meta.isEmpty ? null : jsonEncode(meta)),
          ),
        );
  }

  @override
  Future<void> saveClinic(Clinic clinic) async {
    final trimmedId = clinic.id.trim();
    if (OfflineDemoSession.isActive) {
      final effectiveId = trimmedId.isNotEmpty && OfflineDemoSession.isDemoId(trimmedId)
          ? trimmedId
          : OfflineDemoSession.newDemoUuid();
      await _upsertLocalClinic(clinic, id: effectiveId);
      return;
    }

    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final existingLocal = offlineAllowed && trimmedId.isNotEmpty
        ? await (_localDb.select(_localDb.clinicsLocal)
              ..where((t) => t.id.equals(trimmedId)))
            .getSingleOrNull()
        : null;
    final isSyntheticFallback =
        Clinic.isDeterministicDefaultId(trimmedId) && existingLocal == null;
    final shouldCreate = trimmedId.isEmpty || isSyntheticFallback;

    final canWriteQueue = offlineAllowed ? await _canReadUnsynced() : false;
    final hasForeignPendingLocal =
        offlineAllowed && !canWriteQueue && existingLocal != null && _isPendingRow(existingLocal);

    try {
      if (!shouldCreate) {
        await _apiClient.instance.put(
          '/clinics/$trimmedId',
          data: _sanitizedClinicPayload(clinic, includeId: true),
        );
        if (!hasForeignPendingLocal) {
          await _upsertLocalClinic(clinic, id: trimmedId);
        }
      } else {
        final response = await _apiClient.instance.post(
          '/clinics',
          data: _sanitizedClinicPayload(clinic, includeId: false),
        );
        final serverId = (response.data is Map)
            ? ((response.data as Map)['id'] ?? (response.data as Map)['Id'])?.toString().trim()
            : null;
        if (serverId != null && serverId.isNotEmpty) {
          final existingServerRow = offlineAllowed
              ? await (_localDb.select(_localDb.clinicsLocal)
                    ..where((t) => t.id.equals(serverId)))
                  .getSingleOrNull()
              : null;
          final serverHasForeignPending =
              !canWriteQueue && existingServerRow != null && _isPendingRow(existingServerRow);
          if (!serverHasForeignPending) {
            await _upsertLocalClinic(clinic, id: serverId);
          }
        }
      }
    } on DioException catch (e) {
      // Se um ID sintético de fallback chegou em PUT e retornou 404, cria a clínica via POST.
      if (!shouldCreate &&
          e.response?.statusCode == 404 &&
          Clinic.isDeterministicDefaultId(trimmedId)) {
        final response = await _apiClient.instance.post(
          '/clinics',
          data: _sanitizedClinicPayload(clinic, includeId: false),
        );
        final serverId = (response.data is Map)
            ? ((response.data as Map)['id'] ?? (response.data as Map)['Id'])?.toString().trim()
            : null;
        if (offlineAllowed && serverId != null && serverId.isNotEmpty) {
          if (!hasForeignPendingLocal) {
            await (_localDb.delete(_localDb.clinicsLocal)
                  ..where((t) => t.id.equals(trimmedId)))
                .go();
          }
          final existingServerRow = await (_localDb.select(_localDb.clinicsLocal)
                ..where((t) => t.id.equals(serverId)))
              .getSingleOrNull();
          final serverHasForeignPending =
              !canWriteQueue && existingServerRow != null && _isPendingRow(existingServerRow);
          if (!serverHasForeignPending) {
            await _upsertLocalClinic(clinic, id: serverId);
          }
        }
        return;
      }

      if (_isNetworkError(e)) {
        OfflinePolicy.ensureOfflineAllowed();
        if (!await _canReadUnsynced()) {
          throw const ForeignOfflineQueueException();
        }
        final localId = trimmedId.isNotEmpty
            ? trimmedId
            : Clinic.deterministicId('${clinic.name}_${DateTime.now().microsecondsSinceEpoch}');
        await _upsertLocalClinic(
          clinic,
          id: localId,
          pendingSync: true,
          pendingCreate: shouldCreate,
        );
        return;
      }
      rethrow;
    }
  }

  @override
  Future<void> syncClinics() async {
    if (OfflineDemoSession.isActive || !OfflinePolicy.isOfflineModeEnabled) return;

    try {
      final localRows = await _localDb.select(_localDb.clinicsLocal).get();
      for (final row in localRows) {
        if (!_isPendingRow(row)) continue;
        final rawMeta = _decodeMetadata(row.metadataJson, stripInternal: false);
        final cleanMeta = _decodeMetadata(row.metadataJson, stripInternal: true);
        final pendingCreate = rawMeta?[_pendingCreateKey] == true ||
            Clinic.isDeterministicDefaultId(row.id);

        final clinic = Clinic(
          id: row.id,
          name: row.name,
          description: row.description ?? '',
          location: row.location ?? '',
          capacity: row.capacity,
          isActive: row.isActive,
          startHour: row.startHour,
          endHour: row.endHour,
          slotDurationMinutes: row.slotDurationMinutes,
          metadata: cleanMeta,
        );

        try {
          if (pendingCreate) {
            final response = await _apiClient.instance.post(
              '/clinics',
              data: _sanitizedClinicPayload(clinic, includeId: false),
            );
            final serverId = (response.data is Map)
                ? ((response.data as Map)['id'] ?? (response.data as Map)['Id'])
                    ?.toString()
                    .trim()
                : null;
            await _localDb.transaction(() async {
              if (serverId != null && serverId.isNotEmpty && serverId != row.id) {
                await (_localDb.update(_localDb.appointmentsLocal)
                      ..where((t) => t.clinicId.equals(row.id)))
                    .write(drift_db.AppointmentsLocalCompanion(clinicId: Value(serverId)));
                await (_localDb.update(_localDb.waitListLocal)
                      ..where((t) => t.clinicId.equals(row.id)))
                    .write(drift_db.WaitListLocalCompanion(clinicId: Value(serverId)));
                await (_localDb.update(_localDb.evolutionsLocal)
                      ..where((t) => t.clinicId.equals(row.id)))
                    .write(drift_db.EvolutionsLocalCompanion(clinicId: Value(serverId)));

                // Remapeia clinicId dentro dos rascunhos offline de receitas e atestados
                final pendingDocs = await (_localDb.select(_localDb.odontogramLocal)
                      ..where((t) =>
                          t.isSynced.equals(false) &
                          (t.patientId.like('rx_pending_%') | t.patientId.like('cert_pending_%'))))
                    .get();
                for (final docRow in pendingDocs) {
                  try {
                    final decoded = jsonDecode(docRow.dataJson);
                    if (decoded is Map) {
                      final map = Map<String, dynamic>.from(decoded);
                      var changed = false;
                      if (map['clinicId']?.toString() == row.id) {
                        map['clinicId'] = serverId;
                        changed = true;
                      }
                      if (map['ClinicId']?.toString() == row.id) {
                        map['ClinicId'] = serverId;
                        changed = true;
                      }
                      if (changed) {
                        await (_localDb.update(_localDb.odontogramLocal)
                              ..where((t) => t.patientId.equals(docRow.patientId)))
                            .write(drift_db.OdontogramLocalCompanion(
                              dataJson: Value(jsonEncode(map)),
                            ));
                      }
                    }
                  } catch (_) {}
                }
              }
              await (_localDb.delete(_localDb.clinicsLocal)
                    ..where((t) => t.id.equals(row.id)))
                  .go();
              if (serverId != null && serverId.isNotEmpty) {
                await _upsertLocalClinic(clinic, id: serverId);
              }
            });
          } else {
            await _apiClient.instance.put(
              '/clinics/${row.id}',
              data: _sanitizedClinicPayload(clinic, includeId: true),
            );
            await _upsertLocalClinic(clinic, id: row.id);
          }
        } on DioException catch (e) {
          final status = e.response?.statusCode;
          // Nunca apaga edição pendente em 401/403/5xx/rede; mantém pendente para usuário autorizado.
          if (status == 401 || status == 403 || status == null || status >= 500) {
            continue;
          }
          // Rejeição permanente (400/404/409): desbloqueia fila local e reconcilia com o servidor ao final.
          if (status == 400 || status == 404 || status == 409) {
            if (pendingCreate) {
              await (_localDb.delete(_localDb.clinicsLocal)
                    ..where((t) => t.id.equals(row.id)))
                  .go();
            } else {
              await _upsertLocalClinic(clinic, id: row.id, pendingSync: false, pendingCreate: false);
            }
          }
          debugPrint('Aviso ao sincronizar clínica ${row.id} (HTTP $status): ${e.message}');
        } catch (e) {
          debugPrint('Aviso ao sincronizar clínica ${row.id}: $e');
        }
      }
    } catch (e) {
      debugPrint('Aviso ao verificar clínicas pendentes: $e');
    }

    await getClinics(onlyActive: false);
  }

  @override
  Future<List<Procedure>> getProceduresByClinic(String clinicId) async {
    try {
      final response = await _apiClient.instance.get(
        '/procedures/clinic/$clinicId',
      );
      final data = _extractList(response.data);
      if (data == null) return [];
      return data
          .whereType<Map>()
          .map((json) => Procedure.fromJson(Map<String, dynamic>.from(json)))
          .toList();
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) rethrow;
      return [];
    } catch (_) {
      return [];
    }
  }

  @override
  Future<List<Procedure>> getAllProcedures() async {
    try {
      final response = await _apiClient.instance.get('/procedures');
      final data = _extractList(response.data);
      if (data == null) return [];
      return data
          .whereType<Map>()
          .map((json) => Procedure.fromJson(Map<String, dynamic>.from(json)))
          .toList();
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) rethrow;
      return [];
    } catch (_) {
      return [];
    }
  }
}
