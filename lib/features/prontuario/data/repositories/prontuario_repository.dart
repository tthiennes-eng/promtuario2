import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart' as drift_db;
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/domain/entities/prescription.dart';
import 'package:promt/features/prontuario/domain/entities/anamnese.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/domain/entities/evolution.dart';
import 'package:promt/features/prontuario/data/repositories/attachment_repository.dart';
import 'package:promt/features/prontuario/domain/repositories/i_prontuario_repository.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:uuid/uuid.dart';

class ProntuarioRepository implements IProntuarioRepository {
  final ApiClient _apiClient;
  final drift_db.AppDatabase _localDb;
  final User? _currentUser;
  final String? Function(String patientId)? _resolveResponsiblePair;
  final Future<String?> Function()? _getPendingQueueOwnerId;
  final _logger = Logger('ProntuarioRepository');

  ProntuarioRepository(
    this._apiClient,
    this._localDb, [
    this._currentUser,
    this._resolveResponsiblePair,
    this._getPendingQueueOwnerId,
  ]);

  Future<bool> _canUseUnsyncedLocal() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return false;
    if (OfflineDemoSession.isActive) return true;
    final getOwner = _getPendingQueueOwnerId;
    if (getOwner == null) return true;
    final currentUserId = _currentUser?.id;
    if (currentUserId == null || currentUserId.isEmpty) {
      return false;
    }
    final ownerId = await getOwner();
    if (ownerId == null || ownerId.isEmpty) {
      return true;
    }
    return ownerId == currentUserId;
  }

  String? _resolvedPair(String patientId, [String? explicit]) {
    if (explicit != null && explicit.trim().isNotEmpty) {
      return explicit.trim();
    }
    final fromCallback = _resolveResponsiblePair?.call(patientId)?.trim();
    if (fromCallback != null && fromCallback.isNotEmpty) {
      return fromCallback;
    }
    final userName = _currentUser?.name.trim();
    if (userName != null && userName.isNotEmpty) {
      return userName;
    }
    return null;
  }

  Options? _pairOptions(String patientId, [String? explicit]) {
    final pair = _resolvedPair(patientId, explicit);
    if (pair == null) return null;
    return Options(headers: {'X-Responsible-Pair': Uri.encodeComponent(pair)});
  }

  static const _emptyGuid = '00000000-0000-0000-0000-000000000000';

  /// Extrai (sheetType, realPatientId) a partir de chaves prefixadas usadas
  /// nas fichas clínicas (ex.: `anamnese_<uuid>`, `ppr_<uuid>`, `tcle_<uuid>`).
  (String sheetType, String realPatientId) _parseSheetKey(String key) {
    const knownPrefixes = [
      'anamnese_',
      'extraoral_',
      'intraoral_',
      'periograma_',
      'endodontia_',
      'ppr_',
      'dtm_',
      'odontopediatria_',
      'pressao_arterial_',
      'odontograma_dentes_',
      'oclusal_',
      'encaminhamentos_',
      'tcle_',
    ];
    for (final prefix in knownPrefixes) {
      if (key.startsWith(prefix)) {
        final type = prefix.substring(0, prefix.length - 1);
        return (type, key.substring(prefix.length));
      }
    }
    return ('endodontia', key);
  }

  Future<String> _resolveClinicId(String? preferredClinicId) async {
    if (preferredClinicId != null &&
        preferredClinicId.isNotEmpty &&
        preferredClinicId != _emptyGuid) {
      return preferredClinicId;
    }
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get(
          'Clinics',
          queryParameters: {'onlyActive': true},
        );
        if (response.data is List) {
          for (final item in response.data as List) {
            if (item is Map && item['isActive'] != false) {
              final id = item['id']?.toString() ?? '';
              if (id.isNotEmpty && id != _emptyGuid) {
                return id;
              }
            }
          }
        }
      } catch (e) {
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }
    if (OfflinePolicy.isOfflineModeEnabled) {
      try {
        final activeLocal = await (_localDb.select(_localDb.clinicsLocal)
              ..where((t) => t.isActive.equals(true))
              ..orderBy([(t) => OrderingTerm.asc(t.name)]))
            .get();
        for (final c in activeLocal) {
          if (c.id.isNotEmpty && c.id != _emptyGuid) {
            return c.id;
          }
        }
      } catch (_) {}
    }
    return _emptyGuid;
  }

  Future<void> _restoreLocalOdontogramRow(
    String key,
    drift_db.OdontogramLocalData? previous,
  ) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    if (previous != null) {
      await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
            drift_db.OdontogramLocalCompanion(
              patientId: Value(previous.patientId),
              dataJson: Value(previous.dataJson),
              responsiblePair: Value(previous.responsiblePair),
              lastUpdated: Value(previous.lastUpdated),
              isSynced: Value(previous.isSynced),
            ),
          );
    } else {
      await (_localDb.delete(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals(key)))
          .go();
    }
  }

  Future<void> _restoreLocalAnamneseRow(
    String patientId,
    drift_db.AnamneseLocalData? previous,
  ) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    if (previous != null) {
      await _localDb.into(_localDb.anamneseLocal).insertOnConflictUpdate(
            drift_db.AnamneseLocalCompanion(
              patientId: Value(previous.patientId),
              responsesJson: Value(previous.responsesJson),
              responsiblePair: Value(previous.responsiblePair),
              lastUpdated: Value(previous.lastUpdated),
              isSynced: Value(previous.isSynced),
            ),
          );
    } else {
      await (_localDb.delete(_localDb.anamneseLocal)
            ..where((t) => t.patientId.equals(patientId)))
          .go();
    }
  }

  @override
  Future<Odontogram> getOdontogram(String patientId) async {
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final existingLocal = offlineAllowed
        ? await (_localDb.select(_localDb.odontogramLocal)
              ..where((t) => t.patientId.equals(patientId)))
            .getSingleOrNull()
        : null;
    final canUseUnsynced = offlineAllowed && existingLocal != null && !existingLocal.isSynced
        ? await _canUseUnsyncedLocal()
        : false;
    if (offlineAllowed && existingLocal != null && !existingLocal.isSynced && canUseUnsynced) {
      try {
        return Odontogram.fromJson(jsonDecode(existingLocal.dataJson));
      } catch (_) {}
    }

    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('Prontuario/$patientId/odontogram');
        if (response.statusCode == 204 ||
            response.data == null ||
            response.data == 'null' ||
            response.data == '') {
          if (offlineAllowed && existingLocal != null && existingLocal.isSynced) {
            await (_localDb.delete(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(patientId)))
                .go();
          }
          return _initialOdontogram(patientId);
        }
        final jsonData = response.data is String ? jsonDecode(response.data) : response.data;
        if (jsonData is Map) {
          final odontogram = Odontogram.fromJson(Map<String, dynamic>.from(jsonData));
          if (existingLocal == null || existingLocal.isSynced) {
            await _saveLocalOdontogram(odontogram, true);
          }
          return odontogram;
        }
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        if (status == 404) {
          if (offlineAllowed && existingLocal != null && existingLocal.isSynced) {
            await (_localDb.delete(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(patientId)))
                .go();
          }
          return _initialOdontogram(patientId);
        }
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      } catch (e) {
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    if (existingLocal != null && (existingLocal.isSynced || canUseUnsynced)) {
      try {
        return Odontogram.fromJson(jsonDecode(existingLocal.dataJson));
      } catch (e) {
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    return _initialOdontogram(patientId);
  }

  Odontogram _initialOdontogram(String patientId) => Odontogram(
    id: const Uuid().v4(),
    patientId: patientId,
    teeth: [],
    updatedAt: DateTime.now(),
    updatedBy: _currentUser?.id ?? 'system',
  );

  bool _isConnectivityError(DioException e) =>
      e.response == null ||
      e.type == DioExceptionType.connectionTimeout ||
      e.type == DioExceptionType.connectionError ||
      e.type == DioExceptionType.receiveTimeout ||
      e.type == DioExceptionType.sendTimeout;

  bool _isClientRejection(DioException e) {
    final status = e.response?.statusCode;
    return status != null && status >= 400 && status < 500;
  }

  String _extractDioError(DioException e, String fallback) {
    final data = e.response?.data;
    if (data is String && data.trim().isNotEmpty) return data.trim();
    if (data is Map) {
      final msg = (data['message'] ?? data['Message'] ?? data['title'] ?? data['error'])?.toString();
      if (msg != null && msg.trim().isNotEmpty) return msg.trim();
    }
    return '$fallback (HTTP ${e.response?.statusCode})';
  }

  @override
  Future<void> saveOdontogram(Odontogram odontogram) async {
    if (OfflineDemoSession.isActive) {
      await _saveLocalOdontogram(odontogram, true);
      return;
    }
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final canWriteQueue = offlineAllowed && await _canUseUnsyncedLocal();
    final previousLocal = offlineAllowed
        ? await (_localDb.select(_localDb.odontogramLocal)
              ..where((t) => t.patientId.equals(odontogram.patientId)))
            .getSingleOrNull()
        : null;
    final preserveForeignDraft =
        !canWriteQueue && previousLocal != null && !previousLocal.isSynced;
    if (canWriteQueue) {
      await _saveLocalOdontogram(odontogram, false);
    }

    try {
      await _sendOdontogramToApi(odontogram);
      if (!preserveForeignDraft) {
        await _saveLocalOdontogram(odontogram, true);
      }
    } on DioException catch (e) {
      if (_isClientRejection(e)) {
        // Rejeição definitiva 4xx: restaura o estado local anterior para não exibir dado rejeitado como salvo
        if (canWriteQueue) {
          await _restoreLocalOdontogramRow(odontogram.patientId, previousLocal);
        }
        throw Exception(_extractDioError(e, 'Erro ao salvar odontograma no servidor'));
      }
      if (!_isConnectivityError(e)) {
        // Erro temporário 5xx: mantém isSynced=false apenas se a fila pertence ao usuário atual
        throw Exception(_extractDioError(
          e,
          canWriteQueue
              ? 'Erro temporário ao salvar odontograma (mantido na fila local)'
              : 'Erro temporário ao salvar odontograma no servidor',
        ));
      }
      OfflinePolicy.ensureOfflineAllowed();
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      debugPrint('Odontograma salvo localmente para sincronização posterior: $e');
    } catch (e) {
      if (!offlineAllowed || e is ForeignOfflineQueueException) rethrow;
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      debugPrint('Erro ao sincronizar odontograma: $e');
    }
  }

  Future<void> _sendOdontogramToApi(
    Odontogram odontogram, {
    String? responsiblePair,
  }) async {
    final pair = _resolvedPair(odontogram.patientId, responsiblePair);
    final data = {
      'patientId': odontogram.patientId,
      if (pair != null) 'responsiblePair': pair,
      'teeth': odontogram.teeth.map((t) => {
        'toothNumber': t.toothNumber,
        'surfaces': t.surfaces.map((s) => s.name.substring(0, 1).toUpperCase() + s.name.substring(1)).toList(),
        'condition': t.condition.name.substring(0, 1).toUpperCase() + t.condition.name.substring(1),
        'observation': t.observation,
      }).toList(),
    };
    await _apiClient.instance.post(
      'Prontuario/odontogram',
      data: data,
      options: _pairOptions(odontogram.patientId, pair),
    );
  }

  Future<void> _saveLocalOdontogram(Odontogram odontogram, bool isSynced) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final pair = _resolvedPair(odontogram.patientId);
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value(odontogram.patientId),
        dataJson: Value(jsonEncode({
          'id': odontogram.id,
          'patientId': odontogram.patientId,
          'teeth': odontogram.teeth.map((t) => {
            'toothNumber': t.toothNumber,
            'surfaces': t.surfaces.map((s) => s.name).toList(),
            'condition': t.condition.name,
            'observation': t.observation,
          }).toList(),
          'updatedAt': odontogram.updatedAt.toIso8601String(),
          'updatedBy': odontogram.updatedBy,
        })),
        responsiblePair: Value(pair),
        lastUpdated: Value(DateTime.now()),
        isSynced: Value(isSynced),
      ),
    );
  }

  static final _uuidRegex = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  bool _isValidGuid(String id) =>
      id.isNotEmpty && id != _emptyGuid && _uuidRegex.hasMatch(id);

  String? _extractPendingRowPatientId(String key, String dataJson) {
    if (key.startsWith('rx_pending_') || key.startsWith('cert_pending_')) {
      try {
        final decoded = jsonDecode(dataJson);
        if (decoded is Map) return decoded['patientId']?.toString();
      } catch (_) {}
      return null;
    }
    if (key.startsWith('endo_')) {
      final rawKey = key.substring('endo_'.length);
      final (_, realId) = _parseSheetKey(rawKey);
      return realId;
    }
    if (key.startsWith('peri_')) return key.substring('peri_'.length);
    if (key.startsWith('tp_')) return key.substring('tp_'.length);
    return key;
  }

  Future<void> _removeFromConsolidatedDocCache(String cacheKey, String itemId) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    try {
      final row = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals(cacheKey)))
          .getSingleOrNull();
      if (row == null) return;
      final decoded = jsonDecode(row.dataJson);
      if (decoded is! List) return;
      final filtered = decoded.where((e) {
        if (e is Map) {
          final id = (e['id'] ?? e['Id'])?.toString();
          return id != itemId;
        }
        return true;
      }).toList();
      if (filtered.length != decoded.length) {
        await (_localDb.update(_localDb.odontogramLocal)
              ..where((t) => t.patientId.equals(cacheKey)))
            .write(drift_db.OdontogramLocalCompanion(
          dataJson: Value(jsonEncode(filtered)),
          lastUpdated: Value(DateTime.now()),
        ));
      }
    } catch (_) {}
  }

  @override
  Future<void> syncPendingData() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    try {
      final unsyncedPatientIds = (await (_localDb.select(_localDb.patientsLocal)
                ..where((t) => t.isSynced.equals(false)))
              .get())
          .map((p) => p.id)
          .toSet();

      final pendingRows = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.isSynced.equals(false)))
          .get();

      for (final row in pendingRows) {
        final targetPatientId = _extractPendingRowPatientId(row.patientId, row.dataJson);
        if (targetPatientId != null && unsyncedPatientIds.contains(targetPatientId)) {
          _logger.info('Pendência clínica ${row.patientId} aguardando sincronização do paciente $targetPatientId.');
          continue;
        }
        try {
          if (row.patientId.startsWith('endo_')) {
            final rawKey = row.patientId.substring('endo_'.length);
            final (sheetType, realId) = _parseSheetKey(rawKey);
            if (!_isValidGuid(realId)) {
              await (_localDb.delete(_localDb.odontogramLocal)
                    ..where((t) => t.patientId.equals(row.patientId)))
                  .go();
              continue;
            }
            await _apiClient.instance.post(
              'Prontuario/$realId/fichas/$sheetType',
              data: jsonDecode(row.dataJson),
              options: _pairOptions(realId, row.responsiblePair),
            );
          } else if (row.patientId.startsWith('peri_')) {
            final realId = row.patientId.substring('peri_'.length);
            if (!_isValidGuid(realId)) {
              await (_localDb.delete(_localDb.odontogramLocal)
                    ..where((t) => t.patientId.equals(row.patientId)))
                  .go();
              continue;
            }
            await _apiClient.instance.post(
              'Prontuario/$realId/fichas/periograma',
              data: jsonDecode(row.dataJson),
              options: _pairOptions(realId, row.responsiblePair),
            );
          } else if (row.patientId.startsWith('rx_pending_')) {
            final decoded = jsonDecode(row.dataJson);
            if (decoded is Map) {
              final rxMap = Map<String, dynamic>.from(decoded);
              final pid = (rxMap['patientId'] ?? '').toString();
              if (!_isValidGuid(pid)) {
                await (_localDb.delete(_localDb.odontogramLocal)
                      ..where((t) => t.patientId.equals(row.patientId)))
                    .go();
                continue;
              }
              await _apiClient.instance.post(
                'Documentos/receitas',
                data: rxMap,
                options: _pairOptions(pid, row.responsiblePair),
              );
              await (_localDb.delete(_localDb.odontogramLocal)
                    ..where((t) => t.patientId.equals(row.patientId)))
                  .go();
            }
            continue;
          } else if (row.patientId.startsWith('cert_pending_')) {
            final decoded = jsonDecode(row.dataJson);
            if (decoded is Map) {
              final certMap = Map<String, dynamic>.from(decoded);
              final pid = (certMap['patientId'] ?? '').toString();
              if (!_isValidGuid(pid)) {
                await (_localDb.delete(_localDb.odontogramLocal)
                      ..where((t) => t.patientId.equals(row.patientId)))
                    .go();
                continue;
              }
              await _apiClient.instance.post(
                'Documentos/atestados',
                data: certMap,
                options: _pairOptions(pid, row.responsiblePair),
              );
              await (_localDb.delete(_localDb.odontogramLocal)
                    ..where((t) => t.patientId.equals(row.patientId)))
                  .go();
            }
            continue;
          } else if (row.patientId.startsWith('rx_') || row.patientId.startsWith('cert_')) {
            await (_localDb.update(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(row.patientId)))
                .write(const drift_db.OdontogramLocalCompanion(isSynced: Value(true)));
            continue;
          } else if (row.patientId.startsWith('tp_')) {
            final realId = row.patientId.substring('tp_'.length);
            if (!_isValidGuid(realId)) {
              await (_localDb.delete(_localDb.odontogramLocal)
                    ..where((t) => t.patientId.equals(row.patientId)))
                  .go();
              await (_localDb.delete(_localDb.treatmentItemsLocal)
                    ..where((t) => t.planId.equals(realId)))
                  .go();
              continue;
            }
            final decoded = jsonDecode(row.dataJson);
            if (decoded is Map) {
              final plan = TreatmentPlan.fromJson(Map<String, dynamic>.from(decoded));
              final response = await _apiClient.instance.post(
                'TreatmentPlans',
                data: {
                  'patientId': plan.patientId,
                  'description': plan.description,
                  'items': plan.items.map((i) => {
                    'id': i.id,
                    'procedureId': i.procedureId,
                    'procedureName': i.procedureName,
                    'toothNumber': i.toothNumber,
                    'observation': i.observation,
                    'value': 0,
                  }).toList(),
                },
                options: _pairOptions(plan.patientId, row.responsiblePair),
              );
              if (response.data is Map) {
                final saved = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data as Map));
                await _saveLocalTreatmentPlan(saved, isSynced: true);
                continue;
              }
              await (_localDb.update(_localDb.treatmentItemsLocal)
                    ..where((t) => t.planId.equals(realId)))
                  .write(const drift_db.TreatmentItemsLocalCompanion(isSynced: Value(true)));
            }
          } else {
            if (!_isValidGuid(row.patientId)) {
              await (_localDb.delete(_localDb.odontogramLocal)
                    ..where((t) => t.patientId.equals(row.patientId)))
                  .go();
              continue;
            }
            final odontogram = Odontogram.fromJson(jsonDecode(row.dataJson));
            await _sendOdontogramToApi(odontogram, responsiblePair: row.responsiblePair);
          }

          await (_localDb.update(_localDb.odontogramLocal)
                ..where((t) => t.patientId.equals(row.patientId)))
              .write(const drift_db.OdontogramLocalCompanion(isSynced: Value(true)));
        } on DioException catch (e) {
          final status = e.response?.statusCode;
          // CRIT-11: Nunca deleta pendência clínica local em HTTP 403 (mantém na fila para perfil autorizado).
          if (status == 403) {
            _logger.warning('Sincronização de ${row.patientId} bloqueada por permissão (HTTP 403); mantida na fila local.');
          } else if (status == 400 || status == 404) {
            await (_localDb.delete(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(row.patientId)))
                .go();
            if (row.patientId.startsWith('tp_')) {
              final realId = row.patientId.substring('tp_'.length);
              await (_localDb.delete(_localDb.treatmentItemsLocal)
                    ..where((t) => t.planId.equals(realId)))
                  .go();
            } else if (row.patientId.startsWith('rx_pending_') &&
                targetPatientId != null &&
                targetPatientId.isNotEmpty) {
              await _removeFromConsolidatedDocCache(
                'rx_$targetPatientId',
                row.patientId.substring('rx_pending_'.length),
              );
            } else if (row.patientId.startsWith('cert_pending_') &&
                targetPatientId != null &&
                targetPatientId.isNotEmpty) {
              await _removeFromConsolidatedDocCache(
                'cert_$targetPatientId',
                row.patientId.substring('cert_pending_'.length),
              );
            }
            _logger.info('Pendência órfã/inválida removida do cache local: ${row.patientId} (HTTP $status)');
          } else if (status == 409 && row.patientId.startsWith('tp_')) {
            final data = e.response?.data;
            final conflictCode = data is Map
                ? (data['code'] ?? data['Code'])?.toString().trim().toUpperCase()
                : null;
            if (conflictCode == 'CONCURRENT_UPDATE') {
              _logger.warning('Conflito transitório ao sincronizar ${row.patientId} (HTTP 409 CONCURRENT_UPDATE); mantido para nova tentativa.');
              continue;
            }
            final realId = row.patientId.substring('tp_'.length);
            await (_localDb.delete(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(row.patientId)))
                .go();
            await (_localDb.delete(_localDb.treatmentItemsLocal)
                  ..where((t) => t.planId.equals(realId) & t.isSynced.equals(false)))
                .go();
            if (_isValidGuid(realId)) {
              try {
                await getTreatmentPlans(realId);
              } catch (_) {}
            }
            _logger.info('Plano de tratamento pendente conflitante (HTTP 409) reconciliado com o servidor: $realId');
          } else {
            _logger.warning('Falha de sincronização/leitura no prontuário: $e');
          }
        } catch (e) {
          _logger.warning('Falha de sincronização/leitura no prontuário: $e');
        }
      }

      final pendingAnamneses = await (_localDb.select(_localDb.anamneseLocal)
            ..where((t) => t.isSynced.equals(false)))
          .get();

      for (final anam in pendingAnamneses) {
        if (unsyncedPatientIds.contains(anam.patientId)) {
          _logger.info('Anamnese pendente aguardando sincronização do paciente ${anam.patientId}.');
          continue;
        }
        try {
          if (!_isValidGuid(anam.patientId)) {
            await (_localDb.delete(_localDb.anamneseLocal)
                  ..where((t) => t.patientId.equals(anam.patientId)))
                .go();
            continue;
          }
          final decoded = jsonDecode(anam.responsesJson);
          final payload = decoded is Map && decoded.containsKey('responses') && decoded['responses'] is Map
              ? decoded['responses']
              : decoded;
          await _apiClient.instance.post(
            'Prontuario/${anam.patientId}/anamnese',
            data: payload,
            options: _pairOptions(anam.patientId, anam.responsiblePair),
          );
          await (_localDb.update(_localDb.anamneseLocal)
                ..where((t) => t.patientId.equals(anam.patientId)))
              .write(const drift_db.AnamneseLocalCompanion(isSynced: Value(true)));
        } on DioException catch (e) {
          final status = e.response?.statusCode;
          // CRIT-11: Nunca deleta anamnese pendente em HTTP 403.
          if (status == 403) {
            _logger.warning('Anamnese pendente (${anam.patientId}) bloqueada por permissão (HTTP 403); mantida na fila local.');
          } else if (status == 400 || status == 404) {
            await (_localDb.delete(_localDb.anamneseLocal)
                  ..where((t) => t.patientId.equals(anam.patientId)))
                .go();
            _logger.info('Anamnese pendente órfã/inválida removida do cache local: ${anam.patientId} (HTTP $status)');
          } else {
            _logger.warning('Falha ao sincronizar anamnese offline ${anam.patientId}: $e');
          }
        } catch (e) {
          _logger.warning('Falha ao sincronizar anamnese offline ${anam.patientId}: $e');
        }
      }

      final pendingEvolutions = await (_localDb.select(_localDb.evolutionsLocal)
            ..where((t) => t.isSynced.equals(false)))
          .get();

      for (final evo in pendingEvolutions) {
        if (unsyncedPatientIds.contains(evo.patientId)) {
          _logger.info('Evolução pendente (${evo.id}) aguardando sincronização do paciente ${evo.patientId}.');
          continue;
        }
        try {
          if (!_isValidGuid(evo.patientId)) {
            await (_localDb.delete(_localDb.evolutionsLocal)
                  ..where((t) => t.id.equals(evo.id)))
                .go();
            continue;
          }
          final resolvedClinicId = await _resolveClinicId(evo.clinicId);
          final evoPair = _resolvedPair(evo.patientId, evo.studentName);
          final response = await _apiClient.instance.post(
            'Evolutions',
            data: {
              'patientId': evo.patientId,
              'description': evo.description,
              if (evo.professorId != null && evo.professorId!.isNotEmpty)
                'professorId': evo.professorId,
              if (resolvedClinicId.isNotEmpty && resolvedClinicId != _emptyGuid)
                'clinicId': resolvedClinicId,
              if (evoPair != null) 'responsiblePair': evoPair,
            },
            options: _pairOptions(evo.patientId, evoPair),
          );
          final map = response.data is Map
              ? Map<String, dynamic>.from(response.data as Map)
              : <String, dynamic>{};
          final serverId = (map['id'] ?? map['Id'])?.toString();
          if (serverId != null && serverId.isNotEmpty && serverId != evo.id) {
            await (_localDb.delete(_localDb.evolutionsLocal)
                  ..where((t) => t.id.equals(evo.id)))
                .go();
            await _localDb.into(_localDb.evolutionsLocal).insertOnConflictUpdate(
              drift_db.EvolutionsLocalCompanion(
                id: Value(serverId),
                patientId: Value(evo.patientId),
                studentId: Value((map['studentId'] ?? map['StudentId'] ?? evo.studentId)?.toString()),
                studentName: Value((map['responsiblePair'] ?? map['ResponsiblePair'] ?? map['studentName'] ?? map['StudentName'] ?? evo.studentName ?? 'Aluno').toString()),
                professorId: Value((map['professorId'] ?? map['ProfessorId'] ?? evo.professorId)?.toString()),
                professorName: Value((map['professorName'] ?? map['ProfessorName'] ?? evo.professorName ?? 'Professor').toString()),
                clinicId: Value((map['clinicId'] ?? map['ClinicId'] ?? resolvedClinicId)?.toString()),
                clinicName: Value((map['clinicName'] ?? map['ClinicName'] ?? evo.clinicName)?.toString()),
                description: Value(evo.description),
                isSignedByProfessor: Value((map['isSignedByProfessor'] ?? map['IsSignedByProfessor'] ?? evo.isSignedByProfessor) == true),
                signedAt: Value(DateTime.tryParse((map['signedAt'] ?? map['SignedAt'] ?? '').toString())?.toLocal() ?? evo.signedAt),
                createdAt: Value(DateTime.tryParse((map['createdAt'] ?? map['CreatedAt'] ?? '').toString())?.toLocal() ?? evo.createdAt),
                isSynced: const Value(true),
              ),
            );
          } else {
            await (_localDb.update(_localDb.evolutionsLocal)
                  ..where((t) => t.id.equals(evo.id)))
                .write(const drift_db.EvolutionsLocalCompanion(isSynced: Value(true)));
          }
        } on DioException catch (e) {
          final status = e.response?.statusCode;
          // CRIT-11: Nunca deleta evolução pendente em HTTP 403.
          if (status == 403) {
            _logger.warning('Evolução pendente (${evo.id}) bloqueada por permissão (HTTP 403); mantida na fila local.');
          } else if (status == 400 || status == 404) {
            await (_localDb.delete(_localDb.evolutionsLocal)
                  ..where((t) => t.id.equals(evo.id)))
                .go();
            _logger.info('Evolução pendente órfã/inválida removida do cache local: ${evo.id} (HTTP $status)');
          } else {
            _logger.warning('Falha ao sincronizar evolução offline ${evo.id}: $e');
          }
        } catch (e) {
          _logger.warning('Falha ao sincronizar evolução offline ${evo.id}: $e');
        }
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }
  }

  Future<void> _saveLocalTreatmentPlan(
    TreatmentPlan plan, {
    required bool isSynced,
  }) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    if (isSynced && !await _canUseUnsyncedLocal()) {
      final existing = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals('tp_${plan.patientId}')))
          .getSingleOrNull();
      if (existing != null && !existing.isSynced) {
        return;
      }
    }
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('tp_${plan.patientId}'),
        dataJson: Value(jsonEncode(plan.toJson())),
        responsiblePair: Value(_resolvedPair(plan.patientId)),
        lastUpdated: Value(DateTime.now()),
        isSynced: Value(isSynced),
      ),
    );
    await (_localDb.delete(_localDb.treatmentItemsLocal)
          ..where((t) => t.planId.equals(plan.patientId)))
        .go();
    for (final item in plan.items) {
      await _localDb.into(_localDb.treatmentItemsLocal).insertOnConflictUpdate(
        drift_db.TreatmentItemsLocalCompanion(
          id: Value(item.id),
          planId: Value(plan.patientId),
          procedureName: Value(item.procedureName),
          toothNumber: Value(item.toothNumber),
          status: Value(item.status.name),
          isSynced: Value(isSynced),
        ),
      );
    }
  }

  Future<TreatmentPlan?> _getLocalTreatmentPlan(String patientId) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return null;
    try {
      final row = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals('tp_$patientId')))
          .getSingleOrNull();
      if (row == null) return null;
      final decoded = jsonDecode(row.dataJson);
      if (decoded is Map) {
        return TreatmentPlan.fromJson(Map<String, dynamic>.from(decoded));
      }
    } catch (_) {}
    return null;
  }

  final Map<String, String> _planIdToPatientId = <String, String>{};

  void _rememberPlanOwner(TreatmentPlan plan) {
    if (plan.id.isNotEmpty && plan.patientId.isNotEmpty) {
      _planIdToPatientId[plan.id] = plan.patientId;
    }
  }

  Future<String?> _resolvePlanPatientId(String planId) async {
    final cached = _planIdToPatientId[planId];
    if (cached != null && cached.isNotEmpty) return cached;
    final local = await _findLocalTreatmentPlanById(planId);
    if (local != null) {
      _rememberPlanOwner(local);
      return local.patientId;
    }
    return null;
  }

  Future<TreatmentPlan?> _findLocalTreatmentPlanById(String planId) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return null;
    try {
      final rows = await _localDb.select(_localDb.odontogramLocal).get();
      for (final row in rows) {
        if (!row.patientId.startsWith('tp_')) continue;
        final decoded = jsonDecode(row.dataJson);
        if (decoded is Map) {
          final plan = TreatmentPlan.fromJson(Map<String, dynamic>.from(decoded));
          if (plan.id == planId) return plan;
        }
      }
    } catch (_) {}
    return null;
  }

  @override
  Future<void> saveTreatmentPlan(TreatmentPlan plan, {String? studentId}) async {
    _rememberPlanOwner(plan);
    if (OfflineDemoSession.isActive) {
      await _saveLocalTreatmentPlan(plan, isSynced: true);
      return;
    }
    final data = {
      'patientId': plan.patientId,
      'description': plan.description,
      if (studentId != null && studentId.isNotEmpty) 'studentId': studentId,
      'items': plan.items.map((i) => {
        'id': i.id,
        'procedureId': i.procedureId,
        'procedureName': i.procedureName,
        'toothNumber': i.toothNumber,
        'observation': i.observation,
        'value': 0,
      }).toList(),
    };
    try {
      final response = await _apiClient.instance.post(
        'TreatmentPlans',
        data: data,
        options: _pairOptions(plan.patientId),
      );
      if (response.data is Map) {
        final saved = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data as Map));
        await _saveLocalTreatmentPlan(saved, isSynced: true);
      } else {
        await _saveLocalTreatmentPlan(plan, isSynced: true);
      }
    } on DioException catch (e) {
      final isConnectivityError = e.response == null ||
          e.type == DioExceptionType.connectionTimeout ||
          e.type == DioExceptionType.connectionError ||
          e.type == DioExceptionType.receiveTimeout ||
          e.type == DioExceptionType.sendTimeout;
      if (isConnectivityError) {
        OfflinePolicy.ensureOfflineAllowed();
        if (!await _canUseUnsyncedLocal()) {
          throw const ForeignOfflineQueueException();
        }
        await _saveLocalTreatmentPlan(plan, isSynced: false);
        _logger.warning('Plano de tratamento salvo localmente para sincronização posterior: $e');
        return;
      }
      rethrow;
    }
  }

  Future<void> _syncLocalAgendaAfterProcedureCompleted(
    TreatmentPlan plan,
    String completedItemId,
  ) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    try {
      final now = DateTime.now();
      final completedItem = plan.items
          .where((i) => i.id == completedItemId)
          .firstOrNull;
      final activeItems = plan.items
          .where((i) => i.status != TreatmentItemStatus.canceled)
          .toList();
      final isPlanCompleted = plan.status == TreatmentPlanStatus.completed ||
          (activeItems.isNotEmpty &&
              activeItems.every((i) => i.status == TreatmentItemStatus.completed));

      final patientAppts = await (_localDb.select(_localDb.appointmentsLocal)
            ..where((t) => t.patientId.equals(plan.patientId)))
          .get();
      final active = patientAppts
          .where((a) => a.status == 'inProgress' || a.status == 'arrived')
          .toList()
        ..sort((a, b) {
          final rankA = a.status == 'inProgress' ? 0 : 1;
          final rankB = b.status == 'inProgress' ? 0 : 1;
          final r = rankA.compareTo(rankB);
          if (r != 0) return r;
          return a.startTime.compareTo(b.startTime);
        });

      final targetProc = completedItem?.procedureName.trim().toLowerCase() ?? '';
      drift_db.AppointmentsLocalData? matchingAppt;
      if (targetProc.isNotEmpty) {
        matchingAppt = active
            .where((a) => (a.procedureName ?? '').trim().toLowerCase() == targetProc)
            .firstOrNull;
      }
      if (matchingAppt == null && isPlanCompleted) {
        matchingAppt = active
            .where((a) => a.status == 'inProgress')
            .firstOrNull;
      }

      if (matchingAppt != null) {
        await (_localDb.update(_localDb.appointmentsLocal)
              ..where((t) => t.id.equals(matchingAppt!.id)))
            .write(
          drift_db.AppointmentsLocalCompanion(
            status: const Value('completed'),
            actualEndTime: Value(now),
          ),
        );
        await (_localDb.delete(_localDb.waitListLocal)
              ..where(
                (t) =>
                    t.patientId.equals(plan.patientId) &
                    t.clinicId.equals(matchingAppt!.clinicId),
              ))
            .go();
      }
    } catch (_) {}
  }

  @override
  Future<TreatmentPlan?> updateTreatmentItemStatus(
    String planId,
    String itemId,
    String status,
  ) async {
    if (OfflineDemoSession.isActive) {
      final local = await _findLocalTreatmentPlanById(planId);
      if (local == null) return null;
      final normalized = status.toLowerCase();
      final parsed = switch (normalized) {
        'inprogress' => TreatmentItemStatus.inProgress,
        'completed' => TreatmentItemStatus.completed,
        'cancelled' || 'canceled' => TreatmentItemStatus.canceled,
        _ => TreatmentItemStatus.pending,
      };
      final updatedItems = local.items
          .map((i) => i.id == itemId ? i.copyWith(status: parsed) : i)
          .toList();
      final activeItems = updatedItems
          .where((i) => i.status != TreatmentItemStatus.canceled)
          .toList();
      var nextStatus = local.status;
      if (activeItems.isNotEmpty &&
          activeItems.every((i) => i.status == TreatmentItemStatus.completed)) {
        nextStatus = TreatmentPlanStatus.completed;
      } else if (activeItems.any((i) =>
          i.status == TreatmentItemStatus.inProgress ||
          i.status == TreatmentItemStatus.completed)) {
        if (nextStatus == TreatmentPlanStatus.draft ||
            nextStatus == TreatmentPlanStatus.approved ||
            nextStatus == TreatmentPlanStatus.completed) {
          nextStatus = TreatmentPlanStatus.inProgress;
        }
      } else if (nextStatus == TreatmentPlanStatus.completed && activeItems.isNotEmpty) {
        nextStatus = TreatmentPlanStatus.approved;
      }
      final updated = local.copyWith(items: updatedItems, status: nextStatus);
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      if (parsed == TreatmentItemStatus.completed) {
        await _syncLocalAgendaAfterProcedureCompleted(updated, itemId);
      }
      return updated;
    }
    final patientId = await _resolvePlanPatientId(planId);
    final Response<dynamic> response;
    try {
      response = await _apiClient.instance.patch(
        'TreatmentPlans/$planId/items/$itemId/status',
        data: {'status': status},
        options: patientId != null ? _pairOptions(patientId) : null,
      );
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
    if (response.data is Map) {
      final updated = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data));
      _rememberPlanOwner(updated);
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      if (status.toLowerCase() == 'completed') {
        await _syncLocalAgendaAfterProcedureCompleted(updated, itemId);
      }
      return updated;
    }
    return null;
  }

  @override
  Future<TreatmentPlan?> approveTreatmentPlan(String planId) async {
    if (OfflineDemoSession.isActive) {
      final local = await _findLocalTreatmentPlanById(planId);
      if (local == null) return null;
      final completedItems = local.items
          .map((it) => it.status == TreatmentItemStatus.canceled
              ? it
              : it.copyWith(status: TreatmentItemStatus.completed))
          .toList();
      final updated = local.copyWith(
        status: TreatmentPlanStatus.completed,
        items: completedItems,
      );
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      return updated;
    }
    final patientId = await _resolvePlanPatientId(planId);
    final Response<dynamic> response;
    try {
      response = await _apiClient.instance.patch(
        'TreatmentPlans/$planId/approve',
        options: patientId != null ? _pairOptions(patientId) : null,
      );
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
    if (response.data is Map) {
      final updated = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data));
      _rememberPlanOwner(updated);
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      return updated;
    }
    return null;
  }

  @override
  Future<TreatmentPlan?> removeTreatmentItem(String planId, String itemId) async {
    if (OfflineDemoSession.isActive) {
      final local = await _findLocalTreatmentPlanById(planId);
      if (local == null) return null;
      final updated = local.copyWith(
        items: local.items.where((i) => i.id != itemId).toList(),
      );
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      return updated;
    }
    final patientId = await _resolvePlanPatientId(planId);
    final Response<dynamic> response;
    try {
      response = await _apiClient.instance.delete(
        'TreatmentPlans/$planId/items/$itemId',
        options: patientId != null ? _pairOptions(patientId) : null,
      );
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
    if (response.data is Map) {
      final updated = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data));
      _rememberPlanOwner(updated);
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      return updated;
    }
    return null;
  }

  Future<List<Prescription>> _getLocalPrescriptions(String patientId) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return [];
    try {
      final row = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals('rx_$patientId')))
          .getSingleOrNull();
      if (row == null) return [];
      final decoded = jsonDecode(row.dataJson);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => Prescription.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (_) {}
    return [];
  }

  Future<void> _saveLocalPrescriptions(String patientId, List<Prescription> items) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('rx_$patientId'),
        dataJson: Value(jsonEncode(items.map((e) => e.toJson()).toList())),
        responsiblePair: Value(_resolvedPair(patientId)),
        lastUpdated: Value(DateTime.now()),
        isSynced: const Value(true),
      ),
    );
  }

  Future<List<MedicalCertificate>> _getLocalCertificates(String patientId) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return [];
    try {
      final row = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals('cert_$patientId')))
          .getSingleOrNull();
      if (row == null) return [];
      final decoded = jsonDecode(row.dataJson);
      if (decoded is List) {
        return decoded
            .whereType<Map>()
            .map((e) => MedicalCertificate.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      }
    } catch (_) {}
    return [];
  }

  Future<void> _saveLocalCertificates(String patientId, List<MedicalCertificate> items) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('cert_$patientId'),
        dataJson: Value(jsonEncode(items.map((e) => e.toJson()).toList())),
        responsiblePair: Value(_resolvedPair(patientId)),
        lastUpdated: Value(DateTime.now()),
        isSynced: const Value(true),
      ),
    );
  }

  @override
  Future<Prescription> createPrescription(Prescription prescription) async {
    if (OfflineDemoSession.isActive) {
      final demoRx = Prescription(
        id: OfflineDemoSession.isDemoId(prescription.id)
            ? prescription.id
            : OfflineDemoSession.newDemoUuid(),
        patientId: prescription.patientId,
        clinicId: prescription.clinicId,
        items: prescription.items,
        doctorId: prescription.doctorId,
        doctorName: prescription.doctorName,
        observations: prescription.observations,
        date: prescription.createdAt,
      );
      final existing = await _getLocalPrescriptions(prescription.patientId);
      await _saveLocalPrescriptions(prescription.patientId, [demoRx, ...existing]);
      return demoRx;
    }
    final clinicId = await _resolveClinicId(prescription.clinicId);
    final pair = _resolvedPair(prescription.patientId);
    final data = {
      'patientId': prescription.patientId,
      if (clinicId.isNotEmpty && clinicId != _emptyGuid) 'clinicId': clinicId,
      'observations': prescription.observations,
      if (pair != null) 'responsiblePair': pair,
      'items': prescription.items.map((i) => {
        'medicineName': i.medicineName,
        'dosage': i.dosage,
        'instructions': i.instructions,
      }).toList(),
    };
    try {
      final response = await _apiClient.instance.post(
        'Documentos/receitas',
        data: data,
        options: _pairOptions(prescription.patientId, pair),
      );
      if (response.data is! Map) {
        throw const FormatException('Resposta inválida do servidor ao criar receita.');
      }
      final saved = Prescription.fromJson(Map<String, dynamic>.from(response.data as Map));
      if (OfflinePolicy.isOfflineModeEnabled) {
        final existing = await _getLocalPrescriptions(prescription.patientId);
        await _saveLocalPrescriptions(
          prescription.patientId,
          [saved, ...existing.where((e) => e.id != saved.id)],
        );
      }
      return saved;
    } on DioException catch (e) {
      if (_isConnectivityError(e)) {
        OfflinePolicy.ensureOfflineAllowed();
        if (!await _canUseUnsyncedLocal()) {
          throw const ForeignOfflineQueueException();
        }
        final localId = prescription.id.isNotEmpty ? prescription.id : const Uuid().v4();
        final offlineRx = Prescription(
          id: localId,
          patientId: prescription.patientId,
          clinicId: clinicId,
          items: prescription.items,
          doctorId: prescription.doctorId,
          doctorName: prescription.doctorName,
          observations: prescription.observations,
          date: prescription.createdAt,
        );
        await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
          drift_db.OdontogramLocalCompanion(
            patientId: Value('rx_pending_$localId'),
            dataJson: Value(jsonEncode(data)),
            responsiblePair: Value(pair),
            lastUpdated: Value(DateTime.now()),
            isSynced: const Value(false),
          ),
        );
        return offlineRx;
      }
      rethrow;
    }
  }

  @override
  Future<MedicalCertificate> createCertificate(MedicalCertificate certificate) async {
    if (OfflineDemoSession.isActive) {
      final demoCert = MedicalCertificate(
        id: OfflineDemoSession.isDemoId(certificate.id)
            ? certificate.id
            : OfflineDemoSession.newDemoUuid(),
        patientId: certificate.patientId,
        doctorId: certificate.doctorId,
        doctorName: certificate.doctorName,
        content: certificate.content,
        daysOfRest: certificate.daysOfRest,
        cid: certificate.cid,
        date: certificate.createdAt,
      );
      final existing = await _getLocalCertificates(certificate.patientId);
      await _saveLocalCertificates(certificate.patientId, [demoCert, ...existing]);
      return demoCert;
    }
    final clinicId = await _resolveClinicId(null);
    final pair = _resolvedPair(certificate.patientId);
    final data = {
      'patientId': certificate.patientId,
      if (clinicId.isNotEmpty && clinicId != _emptyGuid) 'clinicId': clinicId,
      'content': certificate.content,
      'daysOfRest': certificate.daysOfRest,
      'cid': certificate.cid,
      if (pair != null) 'responsiblePair': pair,
    };
    try {
      final response = await _apiClient.instance.post(
        'Documentos/atestados',
        data: data,
        options: _pairOptions(certificate.patientId, pair),
      );
      if (response.data is! Map) {
        throw const FormatException('Resposta inválida do servidor ao criar atestado.');
      }
      final saved = MedicalCertificate.fromJson(Map<String, dynamic>.from(response.data as Map));
      if (OfflinePolicy.isOfflineModeEnabled) {
        final existing = await _getLocalCertificates(certificate.patientId);
        await _saveLocalCertificates(
          certificate.patientId,
          [saved, ...existing.where((e) => e.id != saved.id)],
        );
      }
      return saved;
    } on DioException catch (e) {
      if (_isConnectivityError(e)) {
        OfflinePolicy.ensureOfflineAllowed();
        if (!await _canUseUnsyncedLocal()) {
          throw const ForeignOfflineQueueException();
        }
        final localId = certificate.id.isNotEmpty ? certificate.id : const Uuid().v4();
        final offlineCert = MedicalCertificate(
          id: localId,
          patientId: certificate.patientId,
          doctorId: certificate.doctorId,
          doctorName: certificate.doctorName,
          content: certificate.content,
          daysOfRest: certificate.daysOfRest,
          cid: certificate.cid,
          date: certificate.createdAt,
        );
        await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
          drift_db.OdontogramLocalCompanion(
            patientId: Value('cert_pending_$localId'),
            dataJson: Value(jsonEncode(data)),
            responsiblePair: Value(pair),
            lastUpdated: Value(DateTime.now()),
            isSynced: const Value(false),
          ),
        );
        return offlineCert;
      }
      rethrow;
    }
  }

  Future<List<Prescription>> _getPendingLocalPrescriptions(String patientId) async {
    if (!OfflinePolicy.isOfflineModeEnabled ||
        OfflineDemoSession.isActive ||
        !await _canUseUnsyncedLocal()) {
      return const [];
    }
    try {
      final rows = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.isSynced.equals(false) & t.patientId.like('rx_pending_%')))
          .get();
      final pending = <Prescription>[];
      for (final row in rows) {
        try {
          final decoded = jsonDecode(row.dataJson);
          if (decoded is! Map) continue;
          final map = Map<String, dynamic>.from(decoded);
          if ((map['patientId'] ?? '').toString() != patientId) continue;
          final localId = row.patientId.substring('rx_pending_'.length);
          final rawItems = map['items'] is List ? map['items'] as List : const [];
          final items = rawItems
              .whereType<Map>()
              .map((m) => PrescriptionItem(
                    medicineName: (m['medicineName'] ?? '').toString(),
                    dosage: (m['dosage'] ?? '').toString(),
                    instructions: (m['instructions'] ?? '').toString(),
                  ))
              .toList();
          pending.add(Prescription(
            id: localId,
            patientId: patientId,
            clinicId: map['clinicId']?.toString() ?? '',
            items: items,
            doctorId: _currentUser?.id ?? '',
            doctorName: _currentUser?.name ?? 'Pendente de sincronização',
            observations: map['observations']?.toString(),
            date: row.lastUpdated,
          ));
        } catch (_) {}
      }
      pending.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return pending;
    } catch (_) {
      return const [];
    }
  }

  Future<List<MedicalCertificate>> _getPendingLocalCertificates(String patientId) async {
    if (!OfflinePolicy.isOfflineModeEnabled ||
        OfflineDemoSession.isActive ||
        !await _canUseUnsyncedLocal()) {
      return const [];
    }
    try {
      final rows = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.isSynced.equals(false) & t.patientId.like('cert_pending_%')))
          .get();
      final pending = <MedicalCertificate>[];
      for (final row in rows) {
        try {
          final decoded = jsonDecode(row.dataJson);
          if (decoded is! Map) continue;
          final map = Map<String, dynamic>.from(decoded);
          if ((map['patientId'] ?? '').toString() != patientId) continue;
          final localId = row.patientId.substring('cert_pending_'.length);
          pending.add(MedicalCertificate(
            id: localId,
            patientId: patientId,
            doctorId: _currentUser?.id ?? '',
            doctorName: _currentUser?.name ?? 'Pendente de sincronização',
            content: (map['content'] ?? '').toString(),
            daysOfRest: (map['daysOfRest'] as num?)?.toInt() ?? 0,
            cid: map['cid']?.toString(),
            date: row.lastUpdated,
          ));
        } catch (_) {}
      }
      pending.sort((a, b) => b.createdAt.compareTo(a.createdAt));
      return pending;
    } catch (_) {
      return const [];
    }
  }

  @override
  Future<List<Prescription>> getPrescriptionHistory(String patientId) async {
    if (OfflineDemoSession.isActive) {
      return _getLocalPrescriptions(patientId);
    }
    try {
      final response = await _apiClient.instance.get('Documentos/receitas/$patientId');
      final raw = response.data;
      final remoteList = raw is List
          ? raw
              .whereType<Map>()
              .map((json) => Prescription.fromJson(Map<String, dynamic>.from(json)))
              .toList()
          : const <Prescription>[];
      if (!OfflinePolicy.isOfflineModeEnabled) {
        return remoteList;
      }
      final pending = await _getPendingLocalPrescriptions(patientId);
      final remoteIds = remoteList.map((e) => e.id).toSet();
      final merged = [
        ...pending.where((p) => !remoteIds.contains(p.id)),
        ...remoteList,
      ];
      await _saveLocalPrescriptions(patientId, remoteList);
      return merged;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) rethrow;
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      final cached = await _getLocalPrescriptions(patientId);
      final pending = await _getPendingLocalPrescriptions(patientId);
      final cachedIds = cached.map((e) => e.id).toSet();
      return [...pending.where((p) => !cachedIds.contains(p.id)), ...cached];
    } catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      final cached = await _getLocalPrescriptions(patientId);
      final pending = await _getPendingLocalPrescriptions(patientId);
      final cachedIds = cached.map((e) => e.id).toSet();
      return [...pending.where((p) => !cachedIds.contains(p.id)), ...cached];
    }
  }

  @override
  Future<List<MedicalCertificate>> getCertificateHistory(String patientId) async {
    if (OfflineDemoSession.isActive) {
      return _getLocalCertificates(patientId);
    }
    try {
      final response = await _apiClient.instance.get('Documentos/atestados/$patientId');
      final raw = response.data;
      final remoteList = raw is List
          ? raw
              .whereType<Map>()
              .map((json) => MedicalCertificate.fromJson(Map<String, dynamic>.from(json)))
              .toList()
          : const <MedicalCertificate>[];
      if (!OfflinePolicy.isOfflineModeEnabled) {
        return remoteList;
      }
      final pending = await _getPendingLocalCertificates(patientId);
      final remoteIds = remoteList.map((e) => e.id).toSet();
      final merged = [
        ...pending.where((c) => !remoteIds.contains(c.id)),
        ...remoteList,
      ];
      await _saveLocalCertificates(patientId, remoteList);
      return merged;
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) rethrow;
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      final cached = await _getLocalCertificates(patientId);
      final pending = await _getPendingLocalCertificates(patientId);
      final cachedIds = cached.map((e) => e.id).toSet();
      return [...pending.where((c) => !cachedIds.contains(c.id)), ...cached];
    } catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      final cached = await _getLocalCertificates(patientId);
      final pending = await _getPendingLocalCertificates(patientId);
      final cachedIds = cached.map((e) => e.id).toSet();
      return [...pending.where((c) => !cachedIds.contains(c.id)), ...cached];
    }
  }

  @override
  Future<List<Anamnese>> getAnamneses(String patientId) async {
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final existingLocal = offlineAllowed
        ? await (_localDb.select(_localDb.anamneseLocal)
              ..where((t) => t.patientId.equals(patientId)))
            .getSingleOrNull()
        : null;
    final canUseUnsynced = offlineAllowed && existingLocal != null && !existingLocal.isSynced
        ? await _canUseUnsyncedLocal()
        : false;
    if (offlineAllowed && existingLocal != null && !existingLocal.isSynced && canUseUnsynced) {
      try {
        return [Anamnese.fromJson(jsonDecode(existingLocal.responsesJson))];
      } catch (_) {}
    }

    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('Prontuario/$patientId/anamnese');
        if (response.statusCode == 204 || response.data == null || response.data == '') {
          if (offlineAllowed && existingLocal != null && existingLocal.isSynced) {
            await (_localDb.delete(_localDb.anamneseLocal)
                  ..where((t) => t.patientId.equals(patientId)))
                .go();
          }
          return [];
        }
        final raw = response.data is String ? jsonDecode(response.data as String) : response.data;
        if (raw is Map) {
          final map = Map<String, dynamic>.from(raw);
          if (existingLocal == null || existingLocal.isSynced) {
            await _saveLocalAnamnese(patientId, map, true);
          }
          return [Anamnese.fromJson(map)];
        }
        return [];
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        if (status == 404) {
          if (offlineAllowed && existingLocal != null && existingLocal.isSynced) {
            await (_localDb.delete(_localDb.anamneseLocal)
                  ..where((t) => t.patientId.equals(patientId)))
                .go();
          }
          return [];
        }
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      } catch (e) {
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    if (existingLocal == null || (!existingLocal.isSynced && !canUseUnsynced)) {
      return [];
    }
    try {
      return [Anamnese.fromJson(jsonDecode(existingLocal.responsesJson))];
    } catch (_) {
      return [];
    }
  }

  Future<({String? clinicName, String professorName})> _resolveLocalEvolutionLabels({
    required String professorId,
    String? clinicId,
    required String defaultProfessorName,
  }) async {
    String? resolvedClinicName;
    if (clinicId != null && clinicId.isNotEmpty) {
      final clinicRow = await (_localDb.select(_localDb.clinicsLocal)
            ..where((t) => t.id.equals(clinicId)))
          .getSingleOrNull();
      resolvedClinicName = clinicRow?.name;
    }
    String professorName = defaultProfessorName;
    if (professorId.isNotEmpty) {
      final profRow = await (_localDb.select(_localDb.usersLocal)
            ..where((t) => t.id.equals(professorId)))
          .getSingleOrNull();
      if (profRow != null && profRow.name.isNotEmpty) {
        professorName = profRow.name;
      }
    }
    return (clinicName: resolvedClinicName, professorName: professorName);
  }

  @override
  Future<void> addEvolution(
    String patientId,
    String description,
    String professorId, {
    String? clinicId,
    String? studentId,
  }) async {
    final pair = _resolvedPair(patientId);
    if (OfflineDemoSession.isActive) {
      final labels = await _resolveLocalEvolutionLabels(
        professorId: professorId,
        clinicId: clinicId,
        defaultProfessorName: 'Prof. Supervisor (Demo)',
      );
      await _localDb.into(_localDb.evolutionsLocal).insertOnConflictUpdate(
        drift_db.EvolutionsLocalCompanion(
          id: Value(OfflineDemoSession.newDemoUuid()),
          patientId: Value(patientId),
          studentId: Value((studentId != null && studentId.isNotEmpty) ? studentId : (_currentUser?.id ?? kDemoOfflineUserId)),
          studentName: Value(pair ?? _currentUser?.name ?? 'Usuário Demo (Offline)'),
          professorId: Value(professorId.isNotEmpty ? professorId : null),
          professorName: Value(labels.professorName),
          clinicId: Value(clinicId != null && clinicId.isNotEmpty ? clinicId : null),
          clinicName: Value(labels.clinicName ?? 'Clinica I'),
          description: Value(description),
          isSignedByProfessor: const Value(false),
          signedAt: const Value(null),
          createdAt: Value(DateTime.now()),
          isSynced: const Value(true),
        ),
      );
      return;
    }

    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    try {
      final response = await _apiClient.instance.post(
        'Evolutions',
        data: {
          'patientId': patientId,
          'description': description,
          if (professorId.isNotEmpty) 'professorId': professorId,
          if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
          if (studentId != null && studentId.isNotEmpty) 'studentId': studentId,
          if (pair != null) 'responsiblePair': pair,
        },
        options: _pairOptions(patientId, pair),
      );
      if (offlineAllowed) {
        try {
          final map = response.data is Map ? Map<String, dynamic>.from(response.data as Map) : <String, dynamic>{};
          final id = (map['id'] ?? map['Id'] ?? const Uuid().v4()).toString();
          await _localDb.into(_localDb.evolutionsLocal).insertOnConflictUpdate(
            drift_db.EvolutionsLocalCompanion(
              id: Value(id),
              patientId: Value(patientId),
              studentId: Value((map['studentId'] ?? map['StudentId'])?.toString()),
              studentName: Value((map['responsiblePair'] ?? map['ResponsiblePair'] ?? map['studentName'] ?? map['StudentName'] ?? pair ?? 'Aluno').toString()),
              professorId: Value((map['professorId'] ?? map['ProfessorId'])?.toString()),
              professorName: Value((map['professorName'] ?? map['ProfessorName'] ?? 'Professor').toString()),
              clinicId: Value((map['clinicId'] ?? map['ClinicId'] ?? clinicId)?.toString()),
              clinicName: Value((map['clinicName'] ?? map['ClinicName'])?.toString()),
              description: Value(description),
              isSignedByProfessor: Value((map['isSignedByProfessor'] ?? map['IsSignedByProfessor'] ?? false) == true),
              signedAt: Value(DateTime.tryParse((map['signedAt'] ?? map['SignedAt'] ?? '').toString())?.toLocal()),
              createdAt: Value(DateTime.tryParse((map['createdAt'] ?? map['CreatedAt'] ?? '').toString())?.toLocal() ?? DateTime.now()),
              isSynced: const Value(true),
            ),
          );
        } catch (_) {}
      }
    } on DioException catch (e) {
      if (e.response != null) rethrow;
      OfflinePolicy.ensureOfflineAllowed();
      if (!await _canUseUnsyncedLocal()) {
        throw const ForeignOfflineQueueException();
      }
      final labels = await _resolveLocalEvolutionLabels(
        professorId: professorId,
        clinicId: clinicId,
        defaultProfessorName: 'Professor',
      );
      await _localDb.into(_localDb.evolutionsLocal).insertOnConflictUpdate(
        drift_db.EvolutionsLocalCompanion(
          id: Value(const Uuid().v4()),
          patientId: Value(patientId),
          studentId: Value(_currentUser?.id),
          studentName: Value(pair ?? _currentUser?.name ?? 'Aluno'),
          professorId: Value(professorId.isNotEmpty ? professorId : null),
          professorName: Value(labels.professorName),
          clinicId: Value(clinicId != null && clinicId.isNotEmpty ? clinicId : null),
          clinicName: Value(labels.clinicName ?? 'Clínica Geral'),
          description: Value(description),
          isSignedByProfessor: const Value(false),
          signedAt: const Value(null),
          createdAt: Value(DateTime.now()),
          isSynced: const Value(false),
        ),
      );
      _logger.warning('Sem conexão ao registrar evolução; salva localmente para sincronizar: $e');
    }
  }

  @override
  Future<List<Evolution>> getEvolutions(String patientId) async {
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('Prontuario/$patientId/evolutions');
        final evolutions = (response.data as List)
            .whereType<Map>()
            .map((json) => Evolution.fromJson(Map<String, dynamic>.from(json)))
            .toList();
        if (!offlineAllowed) {
          evolutions.sort((a, b) => b.createdAt.compareTo(a.createdAt));
          return evolutions;
        }
        final remoteIds = evolutions.map((e) => e.id).toSet();

        // Remove evoluções sincronizadas que foram excluídas no servidor
        try {
          final existingRows = await (_localDb.select(_localDb.evolutionsLocal)
                ..where((t) => t.patientId.equals(patientId)))
              .get();
          for (final row in existingRows) {
            if (row.isSynced && !remoteIds.contains(row.id)) {
              await (_localDb.delete(_localDb.evolutionsLocal)
                    ..where((t) => t.id.equals(row.id)))
                  .go();
            }
          }
        } catch (_) {}

        for (final evo in evolutions) {
          try {
            await _localDb.into(_localDb.evolutionsLocal).insertOnConflictUpdate(
              drift_db.EvolutionsLocalCompanion(
                id: Value(evo.id),
                patientId: Value(evo.patientId.isNotEmpty ? evo.patientId : patientId),
                studentId: Value(evo.studentId),
                studentName: Value(evo.studentName),
                professorId: Value(evo.professorId),
                professorName: Value(evo.professorName),
                clinicId: Value(evo.clinicId),
                clinicName: Value(evo.clinicName),
                description: Value(evo.description),
                isSignedByProfessor: Value(evo.isSignedByProfessor),
                signedAt: Value(evo.signedAt),
                createdAt: Value(evo.createdAt),
                isSynced: const Value(true),
              ),
            );
          } catch (_) {}
        }

        // Mescla evoluções locais ainda não sincronizadas apenas se pertencerem ao usuário atual
        final canUseUnsynced = await _canUseUnsyncedLocal();
        final unsyncedLocal = canUseUnsynced
            ? await (_localDb.select(_localDb.evolutionsLocal)
                  ..where((t) => t.patientId.equals(patientId) & t.isSynced.equals(false)))
                .get()
            : const <drift_db.EvolutionsLocalData>[];
        final merged = <Evolution>[
          ...evolutions,
          ...unsyncedLocal
              .where((r) => !remoteIds.contains(r.id))
              .map((r) => Evolution(
                    id: r.id,
                    patientId: r.patientId,
                    studentId: r.studentId ?? '',
                    studentName: r.studentName ?? 'Aluno',
                    professorId: r.professorId ?? '',
                    professorName: r.professorName ?? 'Professor',
                    clinicId: r.clinicId,
                    clinicName: r.clinicName,
                    description: r.description,
                    isSignedByProfessor: r.isSignedByProfessor,
                    signedAt: r.signedAt,
                    createdAt: r.createdAt,
                  )),
        ]..sort((a, b) => b.createdAt.compareTo(a.createdAt));

        return merged;
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura de evoluções no prontuário: $e');
      } catch (e) {
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura de evoluções no prontuário: $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    try {
      final canUseUnsynced = await _canUseUnsyncedLocal();
      final localRows = await (_localDb.select(_localDb.evolutionsLocal)
            ..where((t) => t.patientId.equals(patientId))
            ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
          .get();
      return localRows
          .where((r) => r.isSynced || canUseUnsynced)
          .map((r) => Evolution(
                id: r.id,
                patientId: r.patientId,
                studentId: r.studentId ?? '',
                studentName: r.studentName ?? 'Aluno',
                professorId: r.professorId ?? '',
                professorName: r.professorName ?? 'Professor',
                clinicId: r.clinicId,
                clinicName: r.clinicName,
                description: r.description,
                isSignedByProfessor: r.isSignedByProfessor,
                signedAt: r.signedAt,
                createdAt: r.createdAt,
              ))
          .toList();
    } catch (_) {
      return [];
    }
  }

  @override
  Future<void> signEvolution(String evolutionId) async {
    if (OfflineDemoSession.isActive) {
      await (_localDb.update(_localDb.evolutionsLocal)
            ..where((t) => t.id.equals(evolutionId)))
          .write(
        drift_db.EvolutionsLocalCompanion(
          isSignedByProfessor: const Value(true),
          signedAt: Value(DateTime.now()),
          isSynced: const Value(true),
        ),
      );
      return;
    }
    final Response<dynamic> response;
    try {
      response = await _apiClient.instance.post('Evolutions/$evolutionId/sign', data: {});
    } on DioException catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    try {
      final map = response.data is Map ? Map<String, dynamic>.from(response.data as Map) : <String, dynamic>{};
      final signedAt = DateTime.tryParse((map['signedAt'] ?? map['SignedAt'] ?? '').toString())?.toLocal() ?? DateTime.now();
      final profId = (map['professorId'] ?? map['ProfessorId'])?.toString();
      await (_localDb.update(_localDb.evolutionsLocal)
            ..where((t) => t.id.equals(evolutionId)))
          .write(
        drift_db.EvolutionsLocalCompanion(
          isSignedByProfessor: const Value(true),
          signedAt: Value(signedAt),
          professorId: profId != null && profId.isNotEmpty ? Value(profId) : const Value.absent(),
          isSynced: const Value(true),
        ),
      );
    } catch (_) {}
  }

  @override
  Future<void> deleteEvolution(String evolutionId) async {
    if (OfflineDemoSession.isActive) {
      await (_localDb.delete(_localDb.evolutionsLocal)
            ..where((t) => t.id.equals(evolutionId)))
          .go();
      return;
    }
    try {
      await _apiClient.instance.delete('Evolutions/$evolutionId');
    } on DioException catch (e) {
      if (e.response?.statusCode != 404) {
        if (e.response == null && !OfflinePolicy.isOfflineModeEnabled) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
    }
    if (OfflinePolicy.isOfflineModeEnabled) {
      await (_localDb.delete(_localDb.evolutionsLocal)
            ..where((t) => t.id.equals(evolutionId)))
          .go();
    }
  }

  @override
  Future<Anamnese?> getAnamneseByPatientId(String id) async {
    final results = await getAnamneses(id);
    return results.isNotEmpty ? results.first : null;
  }

  @override
  Future<void> saveAnamnese(String id, Map<String, dynamic> r) async {
    if (OfflineDemoSession.isActive) {
      await _saveLocalAnamnese(id, r, true);
      return;
    }
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final canWriteQueue = offlineAllowed && await _canUseUnsyncedLocal();
    final previousLocal = offlineAllowed
        ? await (_localDb.select(_localDb.anamneseLocal)
              ..where((t) => t.patientId.equals(id)))
            .getSingleOrNull()
        : null;
    final preserveForeignDraft =
        !canWriteQueue && previousLocal != null && !previousLocal.isSynced;
    if (canWriteQueue) {
      await _saveLocalAnamnese(id, r, false);
    }
    try {
      await _apiClient.instance.post(
        'Prontuario/$id/anamnese',
        data: r,
        options: _pairOptions(id),
      );
      if (!preserveForeignDraft) {
        await _saveLocalAnamnese(id, r, true);
      }
    } on DioException catch (e) {
      if (_isClientRejection(e)) {
        if (canWriteQueue) {
          await _restoreLocalAnamneseRow(id, previousLocal);
        }
        throw Exception(_extractDioError(e, 'Erro ao salvar anamnese no servidor'));
      }
      if (!_isConnectivityError(e)) {
        throw Exception(_extractDioError(
          e,
          canWriteQueue
              ? 'Erro temporário ao salvar anamnese (mantida na fila local)'
              : 'Erro temporário ao salvar anamnese no servidor',
        ));
      }
      OfflinePolicy.ensureOfflineAllowed();
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      _logger.warning('Anamnese salva localmente para sincronização posterior: $e');
    } catch (e) {
      if (!offlineAllowed || e is ForeignOfflineQueueException) rethrow;
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }
  }

  Future<void> _saveLocalAnamnese(
    String patientId,
    Map<String, dynamic> responses,
    bool isSynced,
  ) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    await _localDb.into(_localDb.anamneseLocal).insertOnConflictUpdate(
      drift_db.AnamneseLocalCompanion(
        patientId: Value(patientId),
        responsesJson: Value(jsonEncode(responses)),
        responsiblePair: Value(_resolvedPair(patientId)),
        lastUpdated: Value(DateTime.now()),
        isSynced: Value(isSynced),
      ),
    );
  }

  @override
  Future<Map<String, dynamic>?> getEndodontia(String patientId) async {
    final (sheetType, realPatientId) = _parseSheetKey(patientId);
    final localKey = 'endo_$patientId';
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final existingLocal = offlineAllowed
        ? await (_localDb.select(_localDb.odontogramLocal)
              ..where((t) => t.patientId.equals(localKey)))
            .getSingleOrNull()
        : null;
    final canUseUnsynced = offlineAllowed && existingLocal != null && !existingLocal.isSynced
        ? await _canUseUnsyncedLocal()
        : false;
    if (offlineAllowed && existingLocal != null && !existingLocal.isSynced && canUseUnsynced) {
      try {
        final decoded = jsonDecode(existingLocal.dataJson);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }

    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get(
          'Prontuario/$realPatientId/fichas/$sheetType',
        );
        if (response.statusCode == 204 ||
            response.data == null ||
            response.data == '' ||
            response.data == 'null') {
          if (offlineAllowed && existingLocal != null && existingLocal.isSynced) {
            await (_localDb.delete(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(localKey)))
                .go();
          }
          return null;
        }
        final decoded = response.data is String
            ? jsonDecode(response.data as String)
            : response.data;
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          if (existingLocal == null || existingLocal.isSynced) {
            await _saveLocalEndo(patientId, map, isSynced: true);
          }
          return map;
        }
        return null;
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        if (status == 404) {
          if (offlineAllowed && existingLocal != null && existingLocal.isSynced) {
            await (_localDb.delete(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(localKey)))
                .go();
          }
          return null;
        }
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      } catch (e) {
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    if (existingLocal != null && (existingLocal.isSynced || canUseUnsynced)) {
      try {
        final decoded = jsonDecode(existingLocal.dataJson);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (e) {
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    return null;
  }

  @override
  Future<void> saveEndodontia(String patientId, Map<String, dynamic> data) async {
    final (sheetType, realPatientId) = _parseSheetKey(patientId);
    if (OfflineDemoSession.isActive) {
      await _saveLocalEndo(patientId, data, isSynced: true);
      return;
    }
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final canWriteQueue = offlineAllowed && await _canUseUnsyncedLocal();
    final localKey = 'endo_$patientId';
    final previousLocal = offlineAllowed
        ? await (_localDb.select(_localDb.odontogramLocal)
              ..where((t) => t.patientId.equals(localKey)))
            .getSingleOrNull()
        : null;
    final preserveForeignDraft =
        !canWriteQueue && previousLocal != null && !previousLocal.isSynced;
    if (canWriteQueue) {
      await _saveLocalEndo(patientId, data, isSynced: false);
    }
    try {
      await _apiClient.instance.post(
        'Prontuario/$realPatientId/fichas/$sheetType',
        data: data,
        options: _pairOptions(realPatientId),
      );
      if (!preserveForeignDraft) {
        await _saveLocalEndo(patientId, data, isSynced: true);
      }
    } on DioException catch (e) {
      if (_isClientRejection(e)) {
        if (canWriteQueue) {
          await _restoreLocalOdontogramRow(localKey, previousLocal);
        }
        throw Exception(_extractDioError(e, 'Erro ao salvar ficha $sheetType no servidor'));
      }
      if (!_isConnectivityError(e)) {
        throw Exception(_extractDioError(
          e,
          canWriteQueue
              ? 'Erro temporário ao salvar ficha $sheetType (mantida na fila local)'
              : 'Erro temporário ao salvar ficha $sheetType no servidor',
        ));
      }
      OfflinePolicy.ensureOfflineAllowed();
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      debugPrint('Ficha $sheetType salva localmente para sincronização posterior: $e');
    } catch (e) {
      if (!offlineAllowed || e is ForeignOfflineQueueException) rethrow;
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      debugPrint('Ficha $sheetType salva localmente. Erro ao sincronizar: $e');
    }
  }

  @override
  Future<Map<String, dynamic>?> getPeriograma(String patientId) async {
    final localKey = 'peri_$patientId';
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final existingLocal = offlineAllowed
        ? await (_localDb.select(_localDb.odontogramLocal)
              ..where((t) => t.patientId.equals(localKey)))
            .getSingleOrNull()
        : null;
    final canUseUnsynced = offlineAllowed && existingLocal != null && !existingLocal.isSynced
        ? await _canUseUnsyncedLocal()
        : false;
    if (offlineAllowed && existingLocal != null && !existingLocal.isSynced && canUseUnsynced) {
      try {
        final decoded = jsonDecode(existingLocal.dataJson);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }

    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get(
          'Prontuario/$patientId/fichas/periograma',
        );
        if (response.statusCode == 204 ||
            response.data == null ||
            response.data == '' ||
            response.data == 'null') {
          if (offlineAllowed && existingLocal != null && existingLocal.isSynced) {
            await (_localDb.delete(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(localKey)))
                .go();
          }
          return null;
        }
        final decoded = response.data is String
            ? jsonDecode(response.data as String)
            : response.data;
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          if (existingLocal == null || existingLocal.isSynced) {
            await _saveLocalPeri(patientId, map, isSynced: true);
          }
          return map;
        }
        return null;
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        if (status == 404) {
          if (offlineAllowed && existingLocal != null && existingLocal.isSynced) {
            await (_localDb.delete(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(localKey)))
                .go();
          }
          return null;
        }
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      } catch (e) {
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    if (existingLocal != null && (existingLocal.isSynced || canUseUnsynced)) {
      try {
        final decoded = jsonDecode(existingLocal.dataJson);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      } catch (e) {
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    return null;
  }

  @override
  Future<void> savePeriograma(String patientId, Map<String, dynamic> data) async {
    if (OfflineDemoSession.isActive) {
      await _saveLocalPeri(patientId, data, isSynced: true);
      return;
    }
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final canWriteQueue = offlineAllowed && await _canUseUnsyncedLocal();
    final localKey = 'peri_$patientId';
    final previousLocal = offlineAllowed
        ? await (_localDb.select(_localDb.odontogramLocal)
              ..where((t) => t.patientId.equals(localKey)))
            .getSingleOrNull()
        : null;
    final preserveForeignDraft =
        !canWriteQueue && previousLocal != null && !previousLocal.isSynced;
    if (canWriteQueue) {
      await _saveLocalPeri(patientId, data, isSynced: false);
    }
    try {
      await _apiClient.instance.post(
        'Prontuario/$patientId/fichas/periograma',
        data: data,
        options: _pairOptions(patientId),
      );
      if (!preserveForeignDraft) {
        await _saveLocalPeri(patientId, data, isSynced: true);
      }
    } on DioException catch (e) {
      if (_isClientRejection(e)) {
        if (canWriteQueue) {
          await _restoreLocalOdontogramRow(localKey, previousLocal);
        }
        throw Exception(_extractDioError(e, 'Erro ao salvar periograma no servidor'));
      }
      if (!_isConnectivityError(e)) {
        throw Exception(_extractDioError(
          e,
          canWriteQueue
              ? 'Erro temporário ao salvar periograma (mantido na fila local)'
              : 'Erro temporário ao salvar periograma no servidor',
        ));
      }
      OfflinePolicy.ensureOfflineAllowed();
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      debugPrint('Periograma salvo localmente para sincronização posterior: $e');
    } catch (e) {
      if (!offlineAllowed || e is ForeignOfflineQueueException) rethrow;
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      debugPrint('Periograma salvo localmente. Erro ao sincronizar: $e');
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getClinicalSheetHistory(
    String patientId,
    String sheetType,
  ) async {
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get(
          'Prontuario/$patientId/fichas/$sheetType/history',
        );
        if (response.data is List) {
          return (response.data as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        if (!OfflinePolicy.isOfflineModeEnabled) {
          return [];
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
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      } catch (e) {
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    // Fallback offline para SheetHistoryDialog (MED-14): sintetiza versão local em cache
    // respeitando isolamento de rascunhos não sincronizados entre usuários.
    final canUseUnsynced = await _canUseUnsyncedLocal();
    final normalizedType = sheetType.trim().toLowerCase();
    final candidateKeys = <String>[
      if (normalizedType == 'periograma') 'peri_$patientId',
      if (normalizedType == 'endodontia') 'endo_$patientId',
      'endo_${normalizedType}_$patientId',
    ];
    for (final key in candidateKeys) {
      final row = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals(key)))
          .getSingleOrNull();
      if (row != null && (row.isSynced || canUseUnsynced)) {
        try {
          final decoded = jsonDecode(row.dataJson);
          return [
            {
              'id': key,
              'version': 1,
              'createdAt': row.lastUpdated.toIso8601String(),
              'createdBy': row.responsiblePair ?? _currentUser?.name ?? 'Cache Local (Offline)',
              'responsiblePair': row.responsiblePair,
              'data': decoded,
              'dataJson': row.dataJson,
            },
          ];
        } catch (_) {}
      }
    }
    if (normalizedType == 'anamnese') {
      final anamRow = await (_localDb.select(_localDb.anamneseLocal)
            ..where((t) => t.patientId.equals(patientId)))
          .getSingleOrNull();
      if (anamRow != null && (anamRow.isSynced || canUseUnsynced)) {
        try {
          final decoded = jsonDecode(anamRow.responsesJson);
          return [
            {
              'id': patientId,
              'version': 1,
              'createdAt': anamRow.lastUpdated.toIso8601String(),
              'createdBy': anamRow.responsiblePair ?? _currentUser?.name ?? 'Cache Local (Offline)',
              'responsiblePair': anamRow.responsiblePair,
              'data': decoded,
              'dataJson': anamRow.responsesJson,
            },
          ];
        } catch (_) {}
      }
    }
    return [];
  }

  @override
  Future<Map<String, dynamic>> getProntuarioSummary(String patientId) async {
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('Prontuario/$patientId/summary');
        if (response.data is Map) {
          return Map<String, dynamic>.from(response.data);
        }
        if (!OfflinePolicy.isOfflineModeEnabled) {
          return const {};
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
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      } catch (e) {
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    // Fallback offline usando o cache SQLite local (isolando pendências !isSynced de outro usuário)
    final canUseUnsynced = await _canUseUnsyncedLocal();
    final sheets = <String, dynamic>{};
    int odontogramTeethCount = 0;
    final localRows = (await _localDb.select(_localDb.odontogramLocal).get())
        .where((r) => r.isSynced || canUseUnsynced);
    for (final row in localRows) {
      if (row.patientId == patientId) {
        try {
          final decoded = jsonDecode(row.dataJson);
          if (decoded is Map && decoded['teeth'] is List) {
            odontogramTeethCount = (decoded['teeth'] as List).length;
          }
        } catch (_) {}
      } else if (row.patientId == 'peri_$patientId') {
        sheets['periograma'] = {'version': 1, 'updatedAt': row.lastUpdated.toIso8601String()};
      } else if (row.patientId.startsWith('endo_')) {
        final key = row.patientId.substring('endo_'.length);
        final (type, realId) = _parseSheetKey(key);
        if (realId == patientId) {
          sheets[type] = {'version': 1, 'updatedAt': row.lastUpdated.toIso8601String()};
        }
      }
    }

    final evolutions = (await (_localDb.select(_localDb.evolutionsLocal)
              ..where((t) => t.patientId.equals(patientId)))
            .get())
        .where((e) => e.isSynced || canUseUnsynced)
        .toList();
    final pendingSigs = evolutions.where((e) => !e.isSignedByProfessor).length;
    final attachments = (await (_localDb.select(_localDb.attachmentsLocal)
              ..where((t) => t.patientId.equals(patientId) & t.pendingDeletion.equals(false)))
            .get())
        .where((a) => a.isSynced || canUseUnsynced)
        .toList();
    final treatmentItems = (await (_localDb.select(_localDb.treatmentItemsLocal)
              ..where((t) => t.planId.equals(patientId)))
            .get())
        .where((i) => i.isSynced || canUseUnsynced)
        .toList();
    final completedItems = treatmentItems
        .where((i) => i.status.toLowerCase() == 'completed')
        .length;

    final prescriptions = await _getLocalPrescriptions(patientId);
    final pendingPrescriptions = await _getPendingLocalPrescriptions(patientId);
    final rxIds = prescriptions.map((e) => e.id).toSet();
    final totalPrescriptions =
        prescriptions.length + pendingPrescriptions.where((p) => !rxIds.contains(p.id)).length;

    final certificates = await _getLocalCertificates(patientId);
    final pendingCertificates = await _getPendingLocalCertificates(patientId);
    final certIds = certificates.map((e) => e.id).toSet();
    final totalCertificates =
        certificates.length + pendingCertificates.where((c) => !certIds.contains(c.id)).length;

    return {
      'sheets': sheets,
      'evolutionsCount': evolutions.length,
      'pendingSignaturesCount': pendingSigs,
      'odontogramTeethCount': odontogramTeethCount,
      'attachmentsCount': attachments.length,
      'prescriptionsCount': totalPrescriptions,
      'certificatesCount': totalCertificates,
      'treatmentPlanTotalItems': treatmentItems.length,
      'treatmentPlanCompletedItems': completedItems,
    };
  }

  static String _sheetDisplayLabel(String sheetType) {
    return switch (sheetType) {
      'anamnese' => 'Anamnese',
      'extraoral' => 'Exame Extraoral',
      'intraoral' => 'Exame Intraoral',
      'periograma' => 'Periograma',
      'endodontia' => 'Endodontia',
      'ppr' => 'Ficha PPR',
      'dtm' => 'Ficha DTM',
      'odontopediatria' => 'Odontopediatria',
      'pressao_arterial' => 'Pressão Arterial',
      'odontograma_dentes' => 'Odontograma — Dentes',
      'oclusal' => 'Exame Oclusal',
      'encaminhamentos' => 'Encaminhamento Interno',
      'tcle' => 'Termo de Consentimento (TCLE)',
      _ => sheetType.toUpperCase(),
    };
  }

  @override
  Future<List<Map<String, dynamic>>> getClinicalTimeline(String patientId) async {
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('Prontuario/$patientId/timeline');
        if (response.data is List) {
          return (response.data as List)
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
        if (!OfflinePolicy.isOfflineModeEnabled) {
          return [];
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
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      } catch (e) {
        if (!OfflinePolicy.isOfflineModeEnabled) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        _logger.warning('Falha de sincronização/leitura no prontuário: $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    // Fallback offline / Modo Demo Offline completo com dupla responsável em cada alteração
    final canUseUnsynced = await _canUseUnsyncedLocal();
    final events = <Map<String, dynamic>>[];
    final appts = (await (_localDb.select(_localDb.appointmentsLocal)
              ..where((t) => t.patientId.equals(patientId)))
            .get())
        .where((a) => a.isSynced || canUseUnsynced)
        .toList();

    String resolveOfflinePair(String? stored, DateTime when, {String? fallback}) {
      if (stored != null && stored.trim().isNotEmpty) return stored.trim();
      final validAppts = appts
          .where((a) =>
              a.studentName != null &&
              a.studentName!.trim().isNotEmpty &&
              a.status != 'cancelled')
          .toList();
      if (validAppts.isNotEmpty) {
        validAppts.sort((a, b) => a.startTime
            .difference(when)
            .abs()
            .compareTo(b.startTime.difference(when).abs()));
        return validAppts.first.studentName!.trim();
      }
      if (fallback != null && fallback.trim().isNotEmpty) return fallback.trim();
      return _resolvedPair(patientId) ?? 'Não informada';
    }

    final evolutions = (await (_localDb.select(_localDb.evolutionsLocal)
              ..where((t) => t.patientId.equals(patientId)))
            .get())
        .where((e) => e.isSynced || canUseUnsynced);
    for (final e in evolutions) {
      events.add({
        'id': e.id,
        'category': 'evolution',
        'title': 'Evolução Clínica (${e.clinicName ?? "Clínica Geral"})',
        'description': Evolution.stripItemTag(e.description),
        'date': e.createdAt.toIso8601String(),
        'badge': e.isSignedByProfessor ? 'Assinada' : 'Pendente de assinatura',
        'metadata': 'Prof: ${e.professorName ?? "Não inf."}',
        'responsiblePair': resolveOfflinePair(e.studentName, e.createdAt),
      });
    }

    final addedRxIds = <String>{};
    final addedCertIds = <String>{};
    final localRows = (await _localDb.select(_localDb.odontogramLocal).get())
        .where((r) => r.isSynced || canUseUnsynced);
    for (final row in localRows) {
      if (row.patientId == patientId) {
        int teethCount = 0;
        try {
          final decoded = jsonDecode(row.dataJson);
          if (decoded is Map && decoded['teeth'] is List) {
            teethCount = (decoded['teeth'] as List).length;
          }
        } catch (_) {}
        events.add({
          'id': 'odo_${row.patientId}',
          'category': 'odontogram',
          'title': 'Odontograma Atualizado',
          'description': '$teethCount dente(s)/face(s) registrado(s) no odontograma.',
          'date': row.lastUpdated.toIso8601String(),
          'badge': '$teethCount registro(s)',
          'responsiblePair': resolveOfflinePair(row.responsiblePair, row.lastUpdated),
        });
      } else if (row.patientId == 'tp_$patientId') {
        try {
          final decoded = jsonDecode(row.dataJson);
          if (decoded is Map) {
            final plan = TreatmentPlan.fromJson(Map<String, dynamic>.from(decoded));
            final active = plan.items.where((i) => i.status != TreatmentItemStatus.canceled).toList();
            final done = active.where((i) => i.status == TreatmentItemStatus.completed).length;
            final summary = active.isNotEmpty
                ? active.take(4).map((i) => i.toothNumber != null ? '${i.procedureName} (Dente ${i.toothNumber})' : i.procedureName).join(', ')
                : plan.description;
            events.add({
              'id': plan.id,
              'category': 'treatment_plan',
              'title': 'Plano de Tratamento',
              'description': summary.isEmpty ? 'Plano de tratamento atualizado.' : summary,
              'date': row.lastUpdated.toIso8601String(),
              'badge': '$done/${active.length} concluído(s)',
              'responsiblePair': resolveOfflinePair(row.responsiblePair, row.lastUpdated),
            });
          }
        } catch (_) {}
      } else if (row.patientId == 'rx_$patientId') {
        final rxList = await _getLocalPrescriptions(patientId);
        for (final rx in rxList) {
          if (!addedRxIds.add(rx.id)) continue;
          final meds = rx.items.map((i) => i.medicineName).join(', ');
          events.add({
            'id': rx.id,
            'category': 'prescription',
            'title': 'Receita Emitida',
            'description': meds.isEmpty ? (rx.observations ?? 'Receita odontológica') : meds,
            'date': rx.createdAt.toIso8601String(),
            'badge': '${rx.items.length} item(ns)',
            'metadata': 'Profissional: ${rx.doctorName}',
            'responsiblePair': resolveOfflinePair(row.responsiblePair, rx.createdAt, fallback: rx.doctorName),
          });
        }
      } else if (row.patientId == 'cert_$patientId') {
        final certList = await _getLocalCertificates(patientId);
        for (final c in certList) {
          if (!addedCertIds.add(c.id)) continue;
          events.add({
            'id': c.id,
            'category': 'certificate',
            'title': 'Atestado (${c.daysOfRest} dia(s))',
            'description': c.content,
            'date': c.createdAt.toIso8601String(),
            'badge': (c.cid != null && c.cid!.isNotEmpty) ? 'CID ${c.cid}' : 'Sem CID',
            'metadata': 'Profissional: ${c.doctorName}',
            'responsiblePair': resolveOfflinePair(row.responsiblePair, c.createdAt, fallback: c.doctorName),
          });
        }
      } else if (row.patientId == 'peri_$patientId') {
        events.add({
          'id': 'sheet_peri_$patientId',
          'category': 'sheet',
          'title': 'Periograma (v1)',
          'description': 'Ficha clínica registrada localmente.',
          'date': row.lastUpdated.toIso8601String(),
          'badge': 'v1',
          'sheetType': 'periograma',
          'responsiblePair': resolveOfflinePair(row.responsiblePair, row.lastUpdated),
        });
      } else if (row.patientId.startsWith('endo_')) {
        final key = row.patientId.substring('endo_'.length);
        final (type, realId) = _parseSheetKey(key);
        if (realId == patientId) {
          events.add({
            'id': 'sheet_${type}_$patientId',
            'category': 'sheet',
            'title': '${_sheetDisplayLabel(type)} (v1)',
            'description': 'Ficha clínica registrada localmente.',
            'date': row.lastUpdated.toIso8601String(),
            'badge': 'v1',
            'sheetType': type,
            'responsiblePair': resolveOfflinePair(row.responsiblePair, row.lastUpdated),
          });
        }
      }
    }

    // Inclui receitas e atestados pendentes de sincronização apenas para o proprietário da fila offline
    final pendingRx = await _getPendingLocalPrescriptions(patientId);
    for (final rx in pendingRx) {
      if (!addedRxIds.add(rx.id)) continue;
      final meds = rx.items.map((i) => i.medicineName).join(', ');
      events.add({
        'id': rx.id,
        'category': 'prescription',
        'title': 'Receita Emitida (Pendente)',
        'description': meds.isEmpty ? (rx.observations ?? 'Receita odontológica') : meds,
        'date': rx.createdAt.toIso8601String(),
        'badge': '${rx.items.length} item(ns)',
        'metadata': 'Profissional: ${rx.doctorName}',
        'responsiblePair': resolveOfflinePair(null, rx.createdAt, fallback: rx.doctorName),
      });
    }
    final pendingCert = await _getPendingLocalCertificates(patientId);
    for (final c in pendingCert) {
      if (!addedCertIds.add(c.id)) continue;
      events.add({
        'id': c.id,
        'category': 'certificate',
        'title': 'Atestado (${c.daysOfRest} dia(s)) (Pendente)',
        'description': c.content,
        'date': c.createdAt.toIso8601String(),
        'badge': (c.cid != null && c.cid!.isNotEmpty) ? 'CID ${c.cid}' : 'Sem CID',
        'metadata': 'Profissional: ${c.doctorName}',
        'responsiblePair': resolveOfflinePair(null, c.createdAt, fallback: c.doctorName),
      });
    }

    if (!events.any((e) => e['sheetType'] == 'anamnese')) {
      final localAnam = await (_localDb.select(_localDb.anamneseLocal)
            ..where((t) => t.patientId.equals(patientId)))
          .getSingleOrNull();
      if (localAnam != null && (localAnam.isSynced || canUseUnsynced)) {
        events.add({
          'id': 'sheet_anamnese_$patientId',
          'category': 'sheet',
          'title': 'Anamnese (v1)',
          'description': 'Ficha clínica registrada localmente.',
          'date': localAnam.lastUpdated.toIso8601String(),
          'badge': 'v1',
          'sheetType': 'anamnese',
          'responsiblePair': resolveOfflinePair(localAnam.responsiblePair, localAnam.lastUpdated),
        });
      }
    }

    final attachments = (await (_localDb.select(_localDb.attachmentsLocal)
              ..where((t) => t.patientId.equals(patientId) & t.pendingDeletion.equals(false)))
            .get())
        .where((a) => a.isSynced || canUseUnsynced);
    for (final a in attachments) {
      final typeLabel = AttachmentRepository.displayTypeLabel(a.type);
      events.add({
        'id': a.id,
        'category': 'exam',
        'title': 'Exame / Anexo ($typeLabel)',
        'description': a.description ?? 'Arquivo anexado',
        'date': a.createdAt.toIso8601String(),
        'badge': typeLabel,
        'responsiblePair': resolveOfflinePair(a.responsiblePair, a.createdAt),
      });
    }

    for (final a in appts) {
      events.add({
        'id': a.id,
        'category': 'appointment',
        'title': 'Agendamento: ${a.procedureName ?? "Avaliação"}',
        'description': a.notes ?? 'Consulta agendada',
        'date': a.startTime.toIso8601String(),
        'badge': a.status,
        if (a.professorName != null && a.professorName!.isNotEmpty)
          'metadata': 'Prof: ${a.professorName}',
        'responsiblePair': resolveOfflinePair(a.studentName, a.startTime, fallback: a.doctorName),
      });
    }

    events.sort((a, b) {
      final da = DateTime.tryParse((a['date'] ?? '').toString()) ?? DateTime(2000);
      final db = DateTime.tryParse((b['date'] ?? '').toString()) ?? DateTime(2000);
      return db.compareTo(da);
    });
    return events;
  }

  Future<void> _saveLocalPeri(
    String patientId,
    Map<String, dynamic> data, {
    bool isSynced = true,
  }) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('peri_$patientId'),
        dataJson: Value(jsonEncode(data)),
        responsiblePair: Value(_resolvedPair(patientId)),
        lastUpdated: Value(DateTime.now()),
        isSynced: Value(isSynced),
      ),
    );
  }

  Future<void> _saveLocalEndo(
    String patientId,
    Map<String, dynamic> data, {
    bool isSynced = true,
  }) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final (_, realPatientId) = _parseSheetKey(patientId);
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('endo_$patientId'),
        dataJson: Value(jsonEncode(data)),
        responsiblePair: Value(_resolvedPair(realPatientId)),
        lastUpdated: Value(DateTime.now()),
        isSynced: Value(isSynced),
      ),
    );
  }

  Future<List<Evolution>> getEvolutionHistory(String id) async => getEvolutions(id);

  @override
  Future<List<TreatmentPlan>> getTreatmentPlans(String id) async {
    if (OfflineDemoSession.isActive) {
      final local = await _getLocalTreatmentPlan(id);
      return local != null ? [local] : [];
    }
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final localRow = offlineAllowed
        ? await (_localDb.select(_localDb.odontogramLocal)
              ..where((t) => t.patientId.equals('tp_$id')))
            .getSingleOrNull()
        : null;
    final canUseUnsynced = offlineAllowed && localRow != null && !localRow.isSynced
        ? await _canUseUnsyncedLocal()
        : false;
    if (offlineAllowed && localRow != null && !localRow.isSynced && canUseUnsynced) {
      try {
        final decoded = jsonDecode(localRow.dataJson);
        if (decoded is Map) {
          return [TreatmentPlan.fromJson(Map<String, dynamic>.from(decoded))];
        }
      } catch (_) {}
    }

    Future<void> clearStaleSyncedPlan() async {
      if (offlineAllowed && localRow != null && localRow.isSynced) {
        await (_localDb.delete(_localDb.odontogramLocal)
              ..where((t) => t.patientId.equals('tp_$id')))
            .go();
        await (_localDb.delete(_localDb.treatmentItemsLocal)
              ..where((t) => t.planId.equals(id) & t.isSynced.equals(true)))
            .go();
      }
    }

    try {
      final allResponse = await _apiClient.instance.get('TreatmentPlans/patient/$id/all');
      if (allResponse.data is List) {
        final plans = (allResponse.data as List)
            .whereType<Map>()
            .map((m) => TreatmentPlan.fromJson(Map<String, dynamic>.from(m)))
            .toList();
        if (plans.isEmpty) {
          await clearStaleSyncedPlan();
          return [];
        }
        for (final p in plans) {
          _rememberPlanOwner(p);
        }
        if (localRow == null || localRow.isSynced) {
          await _saveLocalTreatmentPlan(plans.first, isSynced: true);
        }
        return plans;
      }
      if (!offlineAllowed) {
        return [];
      }
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) rethrow;
      // Fallback para servidores mais antigos que só expõem /active/{id}
      if (status == 404) {
        try {
          final response = await _apiClient.instance.get('TreatmentPlans/active/$id');
          if (response.statusCode != 204 && response.data is Map) {
            final plan = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data));
            _rememberPlanOwner(plan);
            if (localRow == null || localRow.isSynced) {
              await _saveLocalTreatmentPlan(plan, isSynced: true);
            }
            return [plan];
          }
          await clearStaleSyncedPlan();
          return [];
        } on DioException catch (inner) {
          final innerStatus = inner.response?.statusCode;
          if (innerStatus == 401 || innerStatus == 403) rethrow;
          if (innerStatus == 404) {
            await clearStaleSyncedPlan();
            return [];
          }
          if (!offlineAllowed) {
            if (OfflinePolicy.isConnectivityError(inner)) {
              throw const OfflineDisabledException();
            }
            rethrow;
          }
        } catch (inner) {
          if (!offlineAllowed) {
            if (OfflinePolicy.isConnectivityError(inner)) {
              throw const OfflineDisabledException();
            }
            rethrow;
          }
        }
      } else if (!offlineAllowed) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
    } catch (e) {
      if (!offlineAllowed) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    if (localRow != null && !localRow.isSynced && !canUseUnsynced) {
      return [];
    }
    final local = await _getLocalTreatmentPlan(id);
    return local != null ? [local] : [];
  }

  Future<TreatmentPlan?> getTreatmentPlan(String id) async {
    final results = await getTreatmentPlans(id);
    return results.isNotEmpty ? results.first : null;
  }
}
