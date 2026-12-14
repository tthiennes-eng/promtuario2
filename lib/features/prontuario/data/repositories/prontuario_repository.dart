import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:logging/logging.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart' as drift_db;
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/domain/entities/prescription.dart';
import 'package:promt/features/prontuario/domain/entities/anamnese.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/domain/entities/evolution.dart';
import 'package:promt/features/prontuario/domain/repositories/i_prontuario_repository.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:uuid/uuid.dart';

class ProntuarioRepository implements IProntuarioRepository {
  final ApiClient _apiClient;
  final drift_db.AppDatabase _localDb;
  final User? _currentUser;
  final _logger = Logger('ProntuarioRepository');

  ProntuarioRepository(this._apiClient, this._localDb, [this._currentUser]);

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
    try {
      final response = await _apiClient.instance.get('Clinics');
      if (response.data is List && (response.data as List).isNotEmpty) {
        return response.data[0]['id'].toString();
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }
    return _emptyGuid;
  }

  @override
  Future<Odontogram> getOdontogram(String patientId) async {
    try {
      final response = await _apiClient.instance.get('Prontuario/$patientId/odontogram');
      if (response.data != null && response.data != 'null' && response.data != '') {
        final jsonData = response.data is String ? jsonDecode(response.data) : response.data;
        if (jsonData is Map) {
          final odontogram = Odontogram.fromJson(Map<String, dynamic>.from(jsonData));
          await _saveLocalOdontogram(odontogram, true);
          return odontogram;
        }
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }

    try {
      final local = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals(patientId)))
          .getSingleOrNull();

      if (local != null) {
        return Odontogram.fromJson(jsonDecode(local.dataJson));
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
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

  @override
  Future<void> saveOdontogram(Odontogram odontogram) async {
    if (OfflineDemoSession.isActive) {
      await _saveLocalOdontogram(odontogram, true);
      return;
    }
    await _saveLocalOdontogram(odontogram, false);

    try {
      await _sendOdontogramToApi(odontogram);
      await _saveLocalOdontogram(odontogram, true);
    } catch (e) {
      debugPrint('Erro ao sincronizar odontograma: $e');
    }
  }

  Future<void> _sendOdontogramToApi(Odontogram odontogram) async {
    final data = {
      'patientId': odontogram.patientId,
      'teeth': odontogram.teeth.map((t) => {
        'toothNumber': t.toothNumber,
        'surfaces': t.surfaces.map((s) => s.name.substring(0, 1).toUpperCase() + s.name.substring(1)).toList(),
        'condition': t.condition.name.substring(0, 1).toUpperCase() + t.condition.name.substring(1),
        'observation': t.observation,
      }).toList(),
    };
    await _apiClient.instance.post('Prontuario/odontogram', data: data);
  }

  Future<void> _saveLocalOdontogram(Odontogram odontogram, bool isSynced) async {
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

  @override
  Future<void> syncPendingData() async {
    try {
      final pendingRows = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.isSynced.equals(false)))
          .get();

      for (final row in pendingRows) {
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
            );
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
              continue;
            }
            final decoded = jsonDecode(row.dataJson);
            if (decoded is Map) {
              final plan = TreatmentPlan.fromJson(Map<String, dynamic>.from(decoded));
              await _apiClient.instance.post('TreatmentPlans', data: {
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
              });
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
            await _sendOdontogramToApi(odontogram);
          }

          await (_localDb.update(_localDb.odontogramLocal)
                ..where((t) => t.patientId.equals(row.patientId)))
              .write(const drift_db.OdontogramLocalCompanion(isSynced: Value(true)));
        } on DioException catch (e) {
          final status = e.response?.statusCode;
          if (status == 400 || status == 404) {
            await (_localDb.delete(_localDb.odontogramLocal)
                  ..where((t) => t.patientId.equals(row.patientId)))
                .go();
            _logger.info('Pendência órfã/inválida removida do cache local: ${row.patientId} (HTTP $status)');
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
          await _apiClient.instance.post('Prontuario/${anam.patientId}/anamnese', data: payload);
          await (_localDb.update(_localDb.anamneseLocal)
                ..where((t) => t.patientId.equals(anam.patientId)))
              .write(const drift_db.AnamneseLocalCompanion(isSynced: Value(true)));
        } on DioException catch (e) {
          final status = e.response?.statusCode;
          if (status == 400 || status == 404) {
            await (_localDb.delete(_localDb.anamneseLocal)
                  ..where((t) => t.patientId.equals(anam.patientId)))
                .go();
            _logger.info('Anamnese pendente órfã removida do cache local: ${anam.patientId} (HTTP $status)');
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
        try {
          if (!_isValidGuid(evo.patientId)) {
            await (_localDb.delete(_localDb.evolutionsLocal)
                  ..where((t) => t.id.equals(evo.id)))
                .go();
            continue;
          }
          final resolvedClinicId = await _resolveClinicId(evo.clinicId);
          final response = await _apiClient.instance.post('Evolutions', data: {
            'patientId': evo.patientId,
            'description': evo.description,
            if (evo.professorId != null && evo.professorId!.isNotEmpty)
              'professorId': evo.professorId,
            if (resolvedClinicId.isNotEmpty && resolvedClinicId != _emptyGuid)
              'clinicId': resolvedClinicId,
          });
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
                studentName: Value((map['studentName'] ?? map['StudentName'] ?? evo.studentName ?? 'Aluno').toString()),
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
          if (status == 400 || status == 404) {
            await (_localDb.delete(_localDb.evolutionsLocal)
                  ..where((t) => t.id.equals(evo.id)))
                .go();
            _logger.info('Evolução pendente órfã removida do cache local: ${evo.id} (HTTP $status)');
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
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('tp_${plan.patientId}'),
        dataJson: Value(jsonEncode(plan.toJson())),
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

  Future<TreatmentPlan?> _findLocalTreatmentPlanById(String planId) async {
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
  Future<void> saveTreatmentPlan(TreatmentPlan plan) async {
    if (OfflineDemoSession.isActive) {
      await _saveLocalTreatmentPlan(plan, isSynced: true);
      return;
    }
    final data = {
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
    };
    try {
      final response = await _apiClient.instance.post('TreatmentPlans', data: data);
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
        await _saveLocalTreatmentPlan(plan, isSynced: false);
        _logger.warning('Plano de tratamento salvo localmente para sincronização posterior: $e');
        return;
      }
      rethrow;
    }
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
      final updated = local.copyWith(
        items: local.items
            .map((i) => i.id == itemId ? i.copyWith(status: parsed) : i)
            .toList(),
      );
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      return updated;
    }
    final response = await _apiClient.instance.patch(
      'TreatmentPlans/$planId/items/$itemId/status',
      data: {'status': status},
    );
    if (response.data is Map) {
      final updated = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data));
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      return updated;
    }
    return null;
  }

  @override
  Future<TreatmentPlan?> approveTreatmentPlan(String planId) async {
    if (OfflineDemoSession.isActive) {
      final local = await _findLocalTreatmentPlanById(planId);
      if (local == null) return null;
      final updated = local.copyWith(status: TreatmentPlanStatus.approved);
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      return updated;
    }
    final response = await _apiClient.instance.patch('TreatmentPlans/$planId/approve');
    if (response.data is Map) {
      final updated = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data));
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
    final response = await _apiClient.instance.delete('TreatmentPlans/$planId/items/$itemId');
    if (response.data is Map) {
      final updated = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data));
      await _saveLocalTreatmentPlan(updated, isSynced: true);
      return updated;
    }
    return null;
  }

  Future<List<Prescription>> _getLocalPrescriptions(String patientId) async {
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
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('rx_$patientId'),
        dataJson: Value(jsonEncode(items.map((e) => e.toJson()).toList())),
        lastUpdated: Value(DateTime.now()),
        isSynced: const Value(true),
      ),
    );
  }

  Future<List<MedicalCertificate>> _getLocalCertificates(String patientId) async {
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
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('cert_$patientId'),
        dataJson: Value(jsonEncode(items.map((e) => e.toJson()).toList())),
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
    final data = {
      'patientId': prescription.patientId,
      'clinicId': clinicId,
      'observations': prescription.observations,
      'items': prescription.items.map((i) => {
        'medicineName': i.medicineName,
        'dosage': i.dosage,
        'instructions': i.instructions,
      }).toList(),
    };
    final response = await _apiClient.instance.post('Documentos/receitas', data: data);
    return Prescription.fromJson(Map<String, dynamic>.from(response.data));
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
    final data = {
      'patientId': certificate.patientId,
      'clinicId': clinicId,
      'content': certificate.content,
      'daysOfRest': certificate.daysOfRest,
      'cid': certificate.cid,
    };
    final response = await _apiClient.instance.post('Documentos/atestados', data: data);
    return MedicalCertificate.fromJson(Map<String, dynamic>.from(response.data));
  }

  @override
  Future<List<Prescription>> getPrescriptionHistory(String patientId) async {
    if (OfflineDemoSession.isActive) {
      return _getLocalPrescriptions(patientId);
    }
    try {
      final response = await _apiClient.instance.get('Documentos/receitas/$patientId');
      final list = (response.data as List)
          .whereType<Map>()
          .map((json) => Prescription.fromJson(Map<String, dynamic>.from(json)))
          .toList();
      await _saveLocalPrescriptions(patientId, list);
      return list;
    } catch (_) {
      return _getLocalPrescriptions(patientId);
    }
  }

  @override
  Future<List<MedicalCertificate>> getCertificateHistory(String patientId) async {
    if (OfflineDemoSession.isActive) {
      return _getLocalCertificates(patientId);
    }
    try {
      final response = await _apiClient.instance.get('Documentos/atestados/$patientId');
      final list = (response.data as List)
          .whereType<Map>()
          .map((json) => MedicalCertificate.fromJson(Map<String, dynamic>.from(json)))
          .toList();
      await _saveLocalCertificates(patientId, list);
      return list;
    } catch (_) {
      return _getLocalCertificates(patientId);
    }
  }

  @override
  Future<List<Anamnese>> getAnamneses(String patientId) async {
    try {
      final response = await _apiClient.instance.get('Prontuario/$patientId/anamnese');
      if (response.data != null) {
        await _saveLocalAnamnese(
          patientId,
          response.data is Map ? Map<String, dynamic>.from(response.data) : <String, dynamic>{},
          true,
        );
        return [Anamnese.fromJson(Map<String, dynamic>.from(response.data))];
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }

    final local = await (_localDb.select(_localDb.anamneseLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .getSingleOrNull();
    if (local == null) return [];
    try {
      return [Anamnese.fromJson(jsonDecode(local.responsesJson))];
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
  }) async {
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
          studentId: Value(_currentUser?.id ?? kDemoOfflineUserId),
          studentName: Value(_currentUser?.name ?? 'Usuário Demo (Offline)'),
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

    try {
      final response = await _apiClient.instance.post('Evolutions', data: {
        'patientId': patientId,
        'description': description,
        if (professorId.isNotEmpty) 'professorId': professorId,
        if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
      });
      try {
        final map = response.data is Map ? Map<String, dynamic>.from(response.data as Map) : <String, dynamic>{};
        final id = (map['id'] ?? map['Id'] ?? const Uuid().v4()).toString();
        await _localDb.into(_localDb.evolutionsLocal).insertOnConflictUpdate(
          drift_db.EvolutionsLocalCompanion(
            id: Value(id),
            patientId: Value(patientId),
            studentId: Value((map['studentId'] ?? map['StudentId'])?.toString()),
            studentName: Value((map['studentName'] ?? map['StudentName'] ?? 'Aluno').toString()),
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
    } on DioException catch (e) {
      if (e.response != null) rethrow;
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
          studentName: Value(_currentUser?.name ?? 'Aluno'),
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
    try {
      final response = await _apiClient.instance.get('Prontuario/$patientId/evolutions');
      final evolutions = (response.data as List)
          .whereType<Map>()
          .map((json) => Evolution.fromJson(Map<String, dynamic>.from(json)))
          .toList();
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
      return evolutions;
    } catch (_) {
      try {
        final localRows = await (_localDb.select(_localDb.evolutionsLocal)
              ..where((t) => t.patientId.equals(patientId))
              ..orderBy([(t) => OrderingTerm.desc(t.createdAt)]))
            .get();
        return localRows
            .map((r) => Evolution(
                  id: r.id,
                  patientId: r.patientId,
                  studentId: r.studentId ?? '',
                  studentName: r.studentName ?? 'Aluno',
                  professorId: r.professorId ?? '',
                  professorName: r.professorName ?? 'Professor',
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
    final response = await _apiClient.instance.post('Evolutions/$evolutionId/sign', data: {});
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
      if (e.response?.statusCode != 404) rethrow;
    }
    await (_localDb.delete(_localDb.evolutionsLocal)
          ..where((t) => t.id.equals(evolutionId)))
        .go();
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
    await _saveLocalAnamnese(id, r, false);
    try {
      await _apiClient.instance.post('Prontuario/$id/anamnese', data: r);
      await _saveLocalAnamnese(id, r, true);
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }
  }

  Future<void> _saveLocalAnamnese(
    String patientId,
    Map<String, dynamic> responses,
    bool isSynced,
  ) async {
    await _localDb.into(_localDb.anamneseLocal).insertOnConflictUpdate(
      drift_db.AnamneseLocalCompanion(
        patientId: Value(patientId),
        responsesJson: Value(jsonEncode(responses)),
        lastUpdated: Value(DateTime.now()),
        isSynced: Value(isSynced),
      ),
    );
  }

  @override
  Future<Map<String, dynamic>?> getEndodontia(String patientId) async {
    final (sheetType, realPatientId) = _parseSheetKey(patientId);

    try {
      final response = await _apiClient.instance.get(
        'Prontuario/$realPatientId/fichas/$sheetType',
      );
      if (response.data != null && response.data != '') {
        final decoded = response.data is String
            ? jsonDecode(response.data as String)
            : response.data;
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          await _saveLocalEndo(patientId, map, isSynced: true);
          return map;
        }
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }

    try {
      final local = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals('endo_$patientId')))
          .getSingleOrNull();
      if (local != null) {
        final decoded = jsonDecode(local.dataJson);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }

    return null;
  }

  @override
  Future<void> saveEndodontia(String patientId, Map<String, dynamic> data) async {
    if (OfflineDemoSession.isActive) {
      await _saveLocalEndo(patientId, data, isSynced: true);
      return;
    }
    final (sheetType, realPatientId) = _parseSheetKey(patientId);
    await _saveLocalEndo(patientId, data, isSynced: false);
    try {
      await _apiClient.instance.post(
        'Prontuario/$realPatientId/fichas/$sheetType',
        data: data,
      );
      await _saveLocalEndo(patientId, data, isSynced: true);
    } catch (e) {
      debugPrint('Ficha $sheetType salva localmente. Erro ao sincronizar: $e');
    }
  }

  @override
  Future<Map<String, dynamic>?> getPeriograma(String patientId) async {
    try {
      final response = await _apiClient.instance.get(
        'Prontuario/$patientId/fichas/periograma',
      );
      if (response.data != null && response.data != '') {
        final decoded = response.data is String
            ? jsonDecode(response.data as String)
            : response.data;
        if (decoded is Map) {
          final map = Map<String, dynamic>.from(decoded);
          await _saveLocalPeri(patientId, map, isSynced: true);
          return map;
        }
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }

    try {
      final local = await (_localDb.select(_localDb.odontogramLocal)
            ..where((t) => t.patientId.equals('peri_$patientId')))
          .getSingleOrNull();
      if (local != null) {
        final decoded = jsonDecode(local.dataJson);
        if (decoded is Map) return Map<String, dynamic>.from(decoded);
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }

    return null;
  }

  @override
  Future<void> savePeriograma(String patientId, Map<String, dynamic> data) async {
    if (OfflineDemoSession.isActive) {
      await _saveLocalPeri(patientId, data, isSynced: true);
      return;
    }
    await _saveLocalPeri(patientId, data, isSynced: false);
    try {
      await _apiClient.instance.post(
        'Prontuario/$patientId/fichas/periograma',
        data: data,
      );
      await _saveLocalPeri(patientId, data, isSynced: true);
    } catch (e) {
      debugPrint('Periograma salvo localmente. Erro ao sincronizar: $e');
    }
  }

  @override
  Future<List<Map<String, dynamic>>> getClinicalSheetHistory(
    String patientId,
    String sheetType,
  ) async {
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
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }
    return [];
  }

  @override
  Future<Map<String, dynamic>> getProntuarioSummary(String patientId) async {
    try {
      final response = await _apiClient.instance.get('Prontuario/$patientId/summary');
      if (response.data is Map) {
        return Map<String, dynamic>.from(response.data);
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }

    // Fallback offline usando o cache SQLite local
    final sheets = <String, dynamic>{};
    int odontogramTeethCount = 0;
    final localRows = await _localDb.select(_localDb.odontogramLocal).get();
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

    final evolutions = await (_localDb.select(_localDb.evolutionsLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .get();
    final pendingSigs = evolutions.where((e) => !e.isSignedByProfessor).length;
    final attachments = await (_localDb.select(_localDb.attachmentsLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .get();
    final treatmentItems = await (_localDb.select(_localDb.treatmentItemsLocal)
          ..where((t) => t.planId.equals(patientId)))
        .get();
    final completedItems = treatmentItems
        .where((i) => i.status.toLowerCase() == 'completed')
        .length;

    final prescriptions = await _getLocalPrescriptions(patientId);
    final certificates = await _getLocalCertificates(patientId);

    return {
      'sheets': sheets,
      'evolutionsCount': evolutions.length,
      'pendingSignaturesCount': pendingSigs,
      'odontogramTeethCount': odontogramTeethCount,
      'attachmentsCount': attachments.length,
      'prescriptionsCount': prescriptions.length,
      'certificatesCount': certificates.length,
      'treatmentPlanTotalItems': treatmentItems.length,
      'treatmentPlanCompletedItems': completedItems,
    };
  }

  @override
  Future<List<Map<String, dynamic>>> getClinicalTimeline(String patientId) async {
    try {
      final response = await _apiClient.instance.get('Prontuario/$patientId/timeline');
      if (response.data is List) {
        return (response.data as List)
            .whereType<Map>()
            .map((e) => Map<String, dynamic>.from(e))
            .toList();
      }
    } catch (e) {
      _logger.warning('Falha de sincronização/leitura no prontuário: $e');
    }
    return [];
  }

  Future<void> _saveLocalPeri(
    String patientId,
    Map<String, dynamic> data, {
    bool isSynced = true,
  }) async {
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('peri_$patientId'),
        dataJson: Value(jsonEncode(data)),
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
    await _localDb.into(_localDb.odontogramLocal).insertOnConflictUpdate(
      drift_db.OdontogramLocalCompanion(
        patientId: Value('endo_$patientId'),
        dataJson: Value(jsonEncode(data)),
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
    try {
      final response = await _apiClient.instance.get('TreatmentPlans/active/$id');
      if (response.data is Map) {
        final plan = TreatmentPlan.fromJson(Map<String, dynamic>.from(response.data));
        await _saveLocalTreatmentPlan(plan, isSynced: true);
        return [plan];
      }
      return [];
    } catch (_) {
      final local = await _getLocalTreatmentPlan(id);
      return local != null ? [local] : [];
    }
  }

  Future<TreatmentPlan?> getTreatmentPlan(String id) async {
    final results = await getTreatmentPlans(id);
    return results.isNotEmpty ? results.first : null;
  }
}
