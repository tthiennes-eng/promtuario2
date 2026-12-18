import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart' as drift_db;
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';

class ProceduresRepository implements IProceduresRepository {
  final ApiClient _apiClient;
  final drift_db.AppDatabase _localDb;

  /// Último erro retornado pela API ao carregar clínicas (usado para diagnóstico na UI).
  static String? lastClinicsError;

  ProceduresRepository(this._apiClient, this._localDb);

  @override
  Future<List<Clinic>> getClinics({bool onlyActive = true}) async {
    try {
      final response = await _apiClient.instance.get('/clinics');
      final rawData = response.data;
      final List<dynamic>? data = rawData is List
          ? rawData
          : (rawData is Map
                ? (rawData['data'] is List
                      ? rawData['data'] as List<dynamic>
                      : rawData['value'] is List
                      ? rawData['value'] as List<dynamic>
                      : rawData['items'] is List
                      ? rawData['items'] as List<dynamic>
                      : null)
                : null);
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

      // Mantém o cache local sincronizado sem impedir o retorno das clínicas da API caso o SQLite falhe.
      try {
        final remoteIds = clinics.map((c) => c.id).toSet();
        final existingLocal = await _localDb.select(_localDb.clinicsLocal).get();
        for (final row in existingLocal) {
          if (!remoteIds.contains(row.id)) {
            await (_localDb.delete(_localDb.clinicsLocal)
                  ..where((t) => t.id.equals(row.id)))
                .go();
          }
        }

        for (final clinic in clinics) {
          final safeName = clinic.name.trim();
          final clampedName = safeName.length > 255 ? safeName.substring(0, 255) : safeName;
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
                    clinic.metadata != null ? jsonEncode(clinic.metadata) : null,
                  ),
                ),
              );
        }
      } catch (cacheErr) {
        debugPrint('Aviso ao atualizar cache local de clínicas: $cacheErr');
      }

      if (clinics.isNotEmpty) {
        return onlyActive ? clinics.where((c) => c.isActive).toList() : clinics;
      }

      // Se o servidor retornou lista vazia, tenta cache local e depois a lista padrão de 11 clínicas.
      final fallback = await _loadLocalOrDefaultClinics(onlyActive: onlyActive);
      return fallback;
    } catch (e) {
      if (e is DioException) {
        final status = e.response?.statusCode;
        final body = e.response?.data;
        lastClinicsError = status != null
            ? 'HTTP $status${body != null ? ': $body' : ''}'
            : '${e.type.name}: ${e.message ?? e.error ?? ''}';
      } else {
        lastClinicsError = e.toString();
      }
      debugPrint('Erro ao carregar clínicas da API (usando cache local/padrão): $lastClinicsError');
      return _loadLocalOrDefaultClinics(onlyActive: onlyActive);
    }
  }

  Future<List<Clinic>> _loadLocalOrDefaultClinics({required bool onlyActive}) async {
    try {
      final localClinics = await _localDb.select(_localDb.clinicsLocal).get();
      if (localClinics.isNotEmpty) {
        final mapped = Clinic.sortBySequence(
          localClinics.map(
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

  @override
  Future<void> saveClinic(Clinic clinic) async {
    final trimmedId = clinic.id.trim();
    if (OfflineDemoSession.isActive) {
      final effectiveId = trimmedId.isNotEmpty
          ? trimmedId
          : OfflineDemoSession.newDemoUuid();
      await _localDb.into(_localDb.clinicsLocal).insertOnConflictUpdate(
            drift_db.ClinicsLocalCompanion.insert(
              id: effectiveId,
              name: clinic.name,
              description: Value(clinic.description),
              location: Value(clinic.location),
              capacity: Value(clinic.capacity),
              isActive: Value(clinic.isActive),
              startHour: Value(clinic.startHour),
              endHour: Value(clinic.endHour),
              slotDurationMinutes: Value(clinic.slotDurationMinutes),
            ),
          );
      return;
    }
    if (trimmedId.isNotEmpty) {
      await _apiClient.instance.put('/clinics/$trimmedId', data: clinic.toJson());
    } else {
      final payload = Map<String, dynamic>.from(clinic.toJson())..remove('id');
      await _apiClient.instance.post('/clinics', data: payload);
    }
  }

  @override
  Future<void> syncClinics() async {
    await getClinics();
  }

  @override
  Future<List<Procedure>> getProceduresByClinic(String clinicId) async {
    try {
      final response = await _apiClient.instance.get(
        '/procedures/clinic/$clinicId',
      );
      final List<dynamic> data = response.data;
      return data.map((json) => Procedure.fromJson(json)).toList();
    } catch (_) {
      return [];
    }
  }

  @override
  Future<List<Procedure>> getAllProcedures() async {
    try {
      final response = await _apiClient.instance.get('/procedures');
      final List<dynamic> data = response.data;
      return data.map((json) => Procedure.fromJson(json)).toList();
    } catch (_) {
      return [];
    }
  }
}
