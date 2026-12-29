import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart' as drift_db;
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/core/utils/prontuario_code_generator.dart';
import 'package:promt/features/patients/domain/entities/patient.dart' as entity;
import 'package:promt/features/patients/domain/repositories/i_patient_repository.dart';
import 'package:promt/features/patients/domain/entities/patient_change_log.dart';
import 'package:uuid/uuid.dart';

class PatientRepository implements IPatientRepository {
  final ApiClient _apiClient;
  final drift_db.AppDatabase _localDb;
  final String? Function(String patientId)? _resolveResponsiblePair;
  final Future<bool> Function()? _canUseUnsyncedLocalFn;
  final _uuid = const Uuid();

  PatientRepository(
    this._apiClient,
    this._localDb, [
    this._resolveResponsiblePair,
    this._canUseUnsyncedLocalFn,
  ]);

  Future<bool> _canUseUnsyncedLocal() async {
    if (OfflineDemoSession.isActive) return true;
    final fn = _canUseUnsyncedLocalFn;
    if (fn == null) return true;
    return await fn();
  }

  Options? _pairOptions(String patientId) {
    final pair = _resolveResponsiblePair?.call(patientId)?.trim();
    if (pair == null || pair.isEmpty) return null;
    return Options(headers: {'X-Responsible-Pair': Uri.encodeComponent(pair)});
  }

  Future<String> _generateUniqueLocalCode() async {
    final existingRows = await _localDb.select(_localDb.patientsLocal).get();
    final existingCodes = existingRows
        .map((r) => (r.prontuarioCode ?? '').trim().toUpperCase())
        .where((c) => c.isNotEmpty)
        .toSet();
    for (var i = 0; i < 40; i++) {
      final candidate = ProntuarioCodeGenerator.generate();
      if (!existingCodes.contains(candidate)) return candidate;
    }
    return ProntuarioCodeGenerator.generate();
  }

  Future<int> _nextLocalRegistrationOrder() async {
    final query = _localDb.select(_localDb.patientsLocal);
    if (OfflineDemoSession.isActive) {
      query.where((t) => t.id.like('$kDemoOfflineIdPrefix%'));
    }
    final existingRows = await query.get();
    var maxOrder = 0;
    for (final row in existingRows) {
      final ord = row.registrationOrder ?? 0;
      if (ord > maxOrder) maxOrder = ord;
    }
    return maxOrder > 0 ? maxOrder + 1 : existingRows.length + 1;
  }

  DateTime _safeParseDate(dynamic v) => SafeDateParser.parse(v);

  static String _normalizeSearch(String input) {
    return input
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[áàâãä]'), 'a')
        .replaceAll(RegExp(r'[éèêë]'), 'e')
        .replaceAll(RegExp(r'[íìîï]'), 'i')
        .replaceAll(RegExp(r'[óòôõö]'), 'o')
        .replaceAll(RegExp(r'[úùûü]'), 'u')
        .replaceAll('ç', 'c');
  }

  static bool _matchesPatientQuery(entity.Patient p, String query) {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return true;
    final norm = _normalizeSearch(trimmed);
    final digits = trimmed.replaceAll(RegExp(r'[^\d]'), '');
    final alnum = norm.replaceAll(RegExp(r'[^a-z0-9]'), '');

    if (_normalizeSearch(p.fullName).contains(norm)) return true;
    if (p.socialName != null && _normalizeSearch(p.socialName!).contains(norm)) return true;
    if (_normalizeSearch(p.cpf).contains(norm)) return true;
    if (p.prontuarioCode != null && _normalizeSearch(p.prontuarioCode!).contains(norm)) return true;
    final displayCodeNorm = _normalizeSearch(p.displayProntuarioCode);
    if (displayCodeNorm.contains(norm)) return true;
    if (alnum.isNotEmpty) {
      final codeAlnum = displayCodeNorm.replaceAll(RegExp(r'[^a-z0-9]'), '');
      if (codeAlnum.contains(alnum)) return true;
    }
    if (p.email != null && _normalizeSearch(p.email!).contains(norm)) return true;
    if (p.phone != null && _normalizeSearch(p.phone!).contains(norm)) return true;
    if (p.address != null && _normalizeSearch(p.address!.city).contains(norm)) return true;
    final hasLetters = RegExp(r'[A-Za-zÀ-ÿ]').hasMatch(trimmed);
    if (!hasLetters && digits.isNotEmpty) {
      final cpfDigits = p.cpf.replaceAll(RegExp(r'[^\d]'), '');
      if (cpfDigits.contains(digits)) return true;
      final phoneDigits = (p.phone ?? '').replaceAll(RegExp(r'[^\d]'), '');
      if (phoneDigits.contains(digits)) return true;
    }
    return false;
  }

  @override
  Future<List<entity.Patient>> getPatients({
    int page = 1,
    String? query,
    bool throwOnRemoteError = false,
  }) async {
    List<entity.Patient>? apiPatients;
    try {
      const batchSize = 200;
      final isFullListFetch = page == 1 && (query == null || query.trim().isEmpty);
      final accumulated = <entity.Patient>[];
      int currentPage = page;
      int? totalFromServer;

      while (true) {
        final response = await _apiClient.instance.get(
          'patients',
          queryParameters: {
            'page': currentPage,
            'pageSize': batchSize,
            if (query != null && query.trim().isNotEmpty) 'search': query.trim(),
          },
        );

        if (response.data == null) break;
        final data = response.data;
        final dynamic rawItems = data is Map
            ? (data['items'] ?? data['Items'] ?? data['data'] ?? const [])
            : (data is List ? data : const []);
        final List<dynamic> items = rawItems is List ? rawItems : const [];
        if (data is Map) {
          final rawTotal = data['total'] ?? data['Total'];
          if (rawTotal is num) totalFromServer = rawTotal.toInt();
        }

        final pagePatients = items
            .whereType<Map>()
            .map((json) => _mapJsonToEntity(Map<String, dynamic>.from(json)))
            .toList();
        accumulated.addAll(pagePatients);

        final hasMorePages = isFullListFetch &&
            pagePatients.isNotEmpty &&
            currentPage < 50 &&
            (totalFromServer != null
                ? accumulated.length < totalFromServer
                : pagePatients.length >= batchSize);
        if (!hasMorePages) break;
        currentPage++;
      }

      apiPatients = accumulated;
      try {
        await _updateLocalCache(
          apiPatients,
          replaceSynced: isFullListFetch,
        );
      } catch (cacheErr) {
        debugPrint('Aviso ao atualizar cache local de pacientes: $cacheErr');
      }
    } on DioException catch (e) {
      final status = e.response?.statusCode;
      if (status == 401 || status == 403 || throwOnRemoteError) rethrow;
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      debugPrint('Erro ao buscar pacientes na API: $e');
    } catch (e) {
      if (throwOnRemoteError) rethrow;
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
      debugPrint('Erro ao buscar pacientes na API: $e');
    }

    final canUseUnsynced = await _canUseUnsyncedLocal();
    if (apiPatients != null) {
      if (!OfflinePolicy.isOfflineModeEnabled || page > 1 || !canUseUnsynced) {
        return apiPatients;
      }
      // Preserva exatamente os resultados da API (inclusive busca sem acento do servidor)
      // e mescla rascunhos locais não sincronizados apenas do proprietário atual.
      try {
        final unsyncedRows = await (_localDb.select(_localDb.patientsLocal)
              ..where((t) => t.isSynced.equals(false)))
            .get();
        final mergedById = <String, entity.Patient>{
          for (final p in apiPatients) p.id: p,
        };
        for (final row in unsyncedRows) {
          if (!OfflineDemoSession.isActive && OfflineDemoSession.isDemoId(row.id)) continue;
          final localEntity = _mapSchemaToEntity(row);
          if (query == null ||
              query.trim().isEmpty ||
              _matchesPatientQuery(localEntity, query)) {
            mergedById[localEntity.id] = localEntity;
          }
        }
        final merged = mergedById.values.toList()
          ..sort((a, b) => _normalizeSearch(a.fullName).compareTo(_normalizeSearch(b.fullName)));
        return merged;
      } catch (_) {
        return apiPatients;
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    try {
      final local = await getLocalPatients(query: query);
      return canUseUnsynced ? local : local.where((p) => p.isSynced).toList();
    } catch (e) {
      debugPrint('Erro ao ler cache local de pacientes: $e');
      return const <entity.Patient>[];
    }
  }

  @override
  Future<List<entity.Patient>> getLocalPatients({String? query}) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return const <entity.Patient>[];
    final selectQuery = _localDb.select(_localDb.patientsLocal);
    if (OfflineDemoSession.isActive) {
      selectQuery.where((t) => t.id.like('$kDemoOfflineIdPrefix%'));
    }
    selectQuery.orderBy([(t) => OrderingTerm(expression: t.fullName)]);
    final results = await selectQuery.get();
    final filteredRows = OfflineDemoSession.isActive
        ? results
        : results.where((r) => !OfflineDemoSession.isDemoId(r.id));
    final entities = filteredRows.map(_mapSchemaToEntity);
    if (query != null && query.trim().isNotEmpty) {
      return entities.where((p) => _matchesPatientQuery(p, query)).toList();
    }
    return entities.toList();
  }

  @override
  Future<entity.Patient> createPatient(entity.Patient patient) async {
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final assignedCode = ProntuarioCodeGenerator.isValid(patient.prontuarioCode)
        ? ProntuarioCodeGenerator.normalize(patient.prontuarioCode!)
        : (offlineAllowed ? await _generateUniqueLocalCode() : ProntuarioCodeGenerator.generate());

    if (OfflineDemoSession.isActive) {
      final demoId = OfflineDemoSession.isDemoId(patient.id)
          ? patient.id
          : OfflineDemoSession.newDemoUuid();
      final order = (patient.registrationOrder != null && patient.registrationOrder! > 0)
          ? patient.registrationOrder!
          : await _nextLocalRegistrationOrder();
      final patientWithId = patient.copyWith(
        id: demoId,
        prontuarioCode: assignedCode,
        registrationOrder: order,
        isSynced: true,
      );
      await _saveLocal(patientWithId, true);
      return patientWithId;
    }

    final id = patient.id.isEmpty ? _uuid.v4() : patient.id;
    final canWriteQueue = offlineAllowed && await _canUseUnsyncedLocal();
    final localOrder = (patient.registrationOrder != null && patient.registrationOrder! > 0)
        ? patient.registrationOrder!
        : (offlineAllowed ? await _nextLocalRegistrationOrder() : null);
    final patientWithId = patient.copyWith(
      id: id,
      prontuarioCode: assignedCode,
      registrationOrder: localOrder,
    );

    if (canWriteQueue) {
      await _saveLocal(patientWithId, false);
    }

    Response response;
    try {
      response = await _apiClient.instance.post(
        'patients',
        data: _mapEntityToJson(patientWithId),
      );
    } on DioException catch (e) {
      if (OfflinePolicy.isConnectivityError(e)) {
        if (!offlineAllowed) {
          throw const OfflineDisabledException();
        }
        if (!canWriteQueue) {
          throw const ForeignOfflineQueueException();
        }
        // No computador (modo offline), mantém o paciente salvo localmente com isSynced=false para sincronizar depois.
        debugPrint('Sem conexão ao criar paciente; mantido na fila offline local: $e');
        return patientWithId.copyWith(isSynced: false);
      }
      if (canWriteQueue) {
        await _deleteLocalPatientData(id);
      }
      final data = e.response?.data;
      String? message;
      if (data is Map) {
        message = data['message']?.toString() ?? data['title']?.toString() ?? data['error']?.toString();
      } else if (data is String && data.trim().isNotEmpty) {
        message = data.trim();
      }
      throw Exception(message ?? 'Falha ao salvar o paciente no servidor');
    }

    if (response.statusCode == 200 || response.statusCode == 201) {
      final body = response.data;
      if (body is Map) {
        final serverPatient = _mapJsonToEntity(Map<String, dynamic>.from(body));
        await _saveLocal(serverPatient, true);
        return serverPatient;
      }
      await _saveLocal(patientWithId, true);
    }
    return patientWithId;
  }

  @override
  Future<void> updatePatient(entity.Patient patient) async {
    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final canWriteQueue = offlineAllowed && await _canUseUnsyncedLocal();
    final previousLocal = offlineAllowed
        ? await (_localDb.select(_localDb.patientsLocal)
              ..where((t) => t.id.equals(patient.id)))
            .getSingleOrNull()
        : null;
    final preserveForeignDraft =
        !canWriteQueue && previousLocal != null && !previousLocal.isSynced;

    final effectivePatient = patient.copyWith(
      prontuarioCode: ProntuarioCodeGenerator.isValid(patient.prontuarioCode)
          ? ProntuarioCodeGenerator.normalize(patient.prontuarioCode!)
          : previousLocal?.prontuarioCode,
      registrationOrder: (patient.registrationOrder != null && patient.registrationOrder! > 0)
          ? patient.registrationOrder
          : previousLocal?.registrationOrder,
    );

    if (OfflineDemoSession.isActive) {
      await _saveLocal(effectivePatient.copyWith(isSynced: true), true);
      return;
    }

    if (canWriteQueue) {
      await _saveLocal(effectivePatient, false);
    }
    try {
      final response = await _apiClient.instance.put(
        'patients/${effectivePatient.id}',
        data: _mapEntityToJson(effectivePatient),
        options: _pairOptions(effectivePatient.id),
      );
      if (offlineAllowed &&
          !preserveForeignDraft &&
          (response.statusCode == 200 || response.statusCode == 204)) {
        if (canWriteQueue) {
          await (_localDb.update(_localDb.patientsLocal)
                ..where((t) => t.id.equals(effectivePatient.id)))
              .write(const drift_db.PatientsLocalCompanion(isSynced: Value(true)));
        } else {
          await _saveLocal(effectivePatient, true);
        }
      }
    } on DioException catch (e) {
      if (e.response != null) {
        if (canWriteQueue) {
          // Reverte cache local para o estado anterior para não manter dados rejeitados nem travar a fila de sync
          if (previousLocal != null) {
            await _localDb.into(_localDb.patientsLocal).insertOnConflictUpdate(previousLocal);
          } else {
            await (_localDb.delete(_localDb.patientsLocal)
                  ..where((t) => t.id.equals(patient.id)))
                .go();
          }
        }
        final data = e.response?.data;
        String? message;
        if (data is Map) {
          message = (data['message'] ?? data['title'] ?? data['error'])?.toString();
        } else if (data is String && data.trim().isNotEmpty) {
          message = data.trim();
        }
        throw Exception(
          message ?? 'Erro ao atualizar paciente no servidor (HTTP ${e.response?.statusCode}).',
        );
      }
      if (!offlineAllowed) {
        throw const OfflineDisabledException();
      }
      if (!canWriteQueue) {
        throw const ForeignOfflineQueueException();
      }
      debugPrint('Sem conexão ao atualizar paciente; salvo offline: $e');
    }
  }

  @override
  Future<void> syncPatients() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final pendingPatients = await (_localDb.select(_localDb.patientsLocal)
          ..where((t) => t.isSynced.equals(false)))
        .get();
    for (final row in pendingPatients) {
      try {
        final patientEntity = _mapSchemaToEntity(row);
        Response response;
        try {
          response = await _apiClient.instance.put(
            'patients/${row.id}',
            data: _mapEntityToJson(patientEntity),
            options: _pairOptions(row.id),
          );
        } on DioException catch (e) {
          if (e.response?.statusCode == 404) {
            response = await _apiClient.instance.post(
              'patients',
              data: _mapEntityToJson(patientEntity),
            );
          } else {
            rethrow;
          }
        }
        if (response.statusCode == 200 || response.statusCode == 201 || response.statusCode == 204) {
          if (response.data is Map) {
            await _saveLocal(_mapJsonToEntity(Map<String, dynamic>.from(response.data as Map)), true);
          } else {
            await (_localDb.update(_localDb.patientsLocal)
                  ..where((t) => t.id.equals(row.id)))
                .write(const drift_db.PatientsLocalCompanion(isSynced: Value(true)));
          }
        }
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 403) {
          // Nunca apaga registro offline em HTTP 403; mantém pendente para um usuário autorizado sincronizar.
          debugPrint('Paciente ${row.id} mantido pendente após HTTP 403 na sincronização.');
        } else if (status == 400 || status == 404 || status == 409) {
          // Tenta reconciliar com o estado oficial do servidor sem apagar dados locais em caso de erro de rede/5xx.
          try {
            final serverRes = await _apiClient.instance.get('patients/${row.id}');
            if (serverRes.statusCode == 200 && serverRes.data is Map) {
              await _saveLocal(_mapJsonToEntity(Map<String, dynamic>.from(serverRes.data as Map)), true);
            }
          } on DioException catch (recoverErr) {
            debugPrint(
              'Falha ao reconciliar paciente ${row.id} (HTTP ${recoverErr.response?.statusCode}); mantendo pendente: $recoverErr',
            );
          } catch (recoverErr) {
            debugPrint('Falha ao reconciliar paciente ${row.id}; mantendo pendente: $recoverErr');
          }
        } else {
          debugPrint('Falha ao sincronizar paciente: $e');
        }
      } catch (e) {
        debugPrint('Falha ao sincronizar paciente: $e');
      }
    }
  }

  static bool _parseBool(dynamic value, bool fallback) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final s = value.trim().toLowerCase();
      if (s == 'true' || s == '1') return true;
      if (s == 'false' || s == '0') return false;
    }
    return fallback;
  }

  entity.Patient _mapJsonToEntity(Map<String, dynamic> json) {
    final rawAddr = json['address'] ?? json['Address'];
    entity.PatientAddress? address;
    if (rawAddr is Map) {
      final parsed = entity.PatientAddress.fromJson(Map<String, dynamic>.from(rawAddr));
      if (parsed.street.isNotEmpty ||
          parsed.number.isNotEmpty ||
          (parsed.complement?.isNotEmpty ?? false) ||
          parsed.neighborhood.isNotEmpty ||
          parsed.city.isNotEmpty ||
          parsed.state.isNotEmpty ||
          parsed.zipCode.isNotEmpty) {
        address = parsed;
      }
    }

    final rawCode = (json['prontuarioCode'] ?? json['ProntuarioCode'])?.toString();
    final rawOrder = json['registrationOrder'] ?? json['RegistrationOrder'];
    final parsedOrder = rawOrder is num
        ? rawOrder.toInt()
        : int.tryParse((rawOrder ?? '').toString());

    return entity.Patient(
      id: (json['id'] ?? json['Id'] ?? '').toString(),
      fullName: (json['fullName'] ?? json['FullName'] ?? 'Sem Nome').toString(),
      socialName: (json['socialName'] ?? json['SocialName'])?.toString(),
      cpf: (json['cpf'] ?? json['CPF'] ?? '').toString(),
      susNumber: (json['susNumber'] ?? json['SusNumber'])?.toString(),
      prontuarioCode: ProntuarioCodeGenerator.isValid(rawCode)
          ? ProntuarioCodeGenerator.normalize(rawCode!)
          : null,
      registrationOrder: (parsedOrder != null && parsedOrder > 0) ? parsedOrder : null,
      birthDate: SafeDateParser.parseDateOnly(json['birthDate'] ?? json['BirthDate']),
      email: (json['email'] ?? json['Email'])?.toString(),
      phone: (json['phone'] ?? json['Phone'])?.toString(),
      gender: (json['gender'] ?? json['Gender'])?.toString(),
      address: address,
      lgpdConsent: _parseBool(json['lgpdConsent'] ?? json['LgpdConsent'], false),
      isActive: _parseBool(json['isActive'] ?? json['IsActive'], true),
      createdAt: _safeParseDate(json['createdAt'] ?? json['CreatedAt']),
    );
  }

  entity.Patient _mapSchemaToEntity(drift_db.PatientLocalData row) {
    final hasAddress = (row.street?.isNotEmpty ?? false) ||
        (row.number?.isNotEmpty ?? false) ||
        (row.complement?.isNotEmpty ?? false) ||
        (row.neighborhood?.isNotEmpty ?? false) ||
        (row.city?.isNotEmpty ?? false) ||
        (row.state?.isNotEmpty ?? false) ||
        (row.zipCode?.isNotEmpty ?? false);

    return entity.Patient(
      id: row.id,
      fullName: row.fullName,
      socialName: row.socialName,
      cpf: row.cpf,
      susNumber: row.susNumber,
      prontuarioCode: ProntuarioCodeGenerator.isValid(row.prontuarioCode)
          ? ProntuarioCodeGenerator.normalize(row.prontuarioCode!)
          : null,
      registrationOrder: (row.registrationOrder != null && row.registrationOrder! > 0)
          ? row.registrationOrder
          : null,
      birthDate: DateTime(row.birthDate.year, row.birthDate.month, row.birthDate.day),
      email: row.email,
      phone: row.phone,
      gender: row.gender,
      address: hasAddress
          ? entity.PatientAddress(
              street: row.street ?? '',
              number: row.number ?? '',
              complement: row.complement,
              neighborhood: row.neighborhood ?? '',
              city: row.city ?? '',
              state: row.state ?? '',
              zipCode: row.zipCode ?? '',
            )
          : null,
      lgpdConsent: row.lgpdConsent,
      isSynced: row.isSynced,
      createdAt: row.createdAt,
    );
  }

  Map<String, dynamic> _mapEntityToJson(entity.Patient patient) {
    final birthDateUtc = DateTime.utc(
      patient.birthDate.year,
      patient.birthDate.month,
      patient.birthDate.day,
    );
    final addr = patient.address;
    final hasAddress = addr != null &&
        (addr.street.isNotEmpty ||
            addr.number.isNotEmpty ||
            (addr.complement?.isNotEmpty ?? false) ||
            addr.neighborhood.isNotEmpty ||
            addr.city.isNotEmpty ||
            addr.state.isNotEmpty ||
            addr.zipCode.isNotEmpty);
    return {
      'Id': patient.id,
      'FullName': patient.fullName,
      'SocialName': patient.socialName,
      'CPF': patient.cpf,
      'SusNumber': patient.susNumber,
      if (ProntuarioCodeGenerator.isValid(patient.prontuarioCode))
        'ProntuarioCode': ProntuarioCodeGenerator.normalize(patient.prontuarioCode!),
      'Email': patient.email,
      'Phone': patient.phone,
      'BirthDate': birthDateUtc.toIso8601String(),
      'Gender': patient.gender,
      'Address': hasAddress
          ? {
              'Street': addr.street,
              'Number': addr.number,
              'Complement': addr.complement,
              'Neighborhood': addr.neighborhood,
              'City': addr.city,
              'State': addr.state,
              'ZipCode': addr.zipCode,
            }
          : {
              'Street': '',
              'Number': '',
              'Complement': null,
              'Neighborhood': '',
              'City': '',
              'State': '',
              'ZipCode': '',
            },
      if (!hasAddress) 'ClearAddress': true,
      'LgpdConsent': patient.lgpdConsent,
      'IsActive': patient.isActive,
      'CreatedAt': patient.createdAt.toUtc().toIso8601String(),
    };
  }

  Future<void> _saveLocal(entity.Patient patient, bool isSynced) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    await _localDb.into(_localDb.patientsLocal).insertOnConflictUpdate(
          drift_db.PatientsLocalCompanion.insert(
            id: patient.id,
            fullName: patient.fullName,
            socialName: Value(patient.socialName),
            cpf: patient.cpf,
            susNumber: Value(patient.susNumber),
            prontuarioCode: Value(patient.displayProntuarioCode),
            registrationOrder: Value(patient.registrationOrder),
            birthDate: DateTime(patient.birthDate.year, patient.birthDate.month, patient.birthDate.day),
            createdAt: patient.createdAt,
            email: Value(patient.email),
            phone: Value(patient.phone),
            gender: Value(patient.gender),
            street: Value(patient.address?.street),
            number: Value(patient.address?.number),
            complement: Value(patient.address?.complement),
            neighborhood: Value(patient.address?.neighborhood),
            city: Value(patient.address?.city),
            state: Value(patient.address?.state),
            zipCode: Value(patient.address?.zipCode),
            lgpdConsent: Value(patient.lgpdConsent),
            isSynced: Value(isSynced),
          ),
        );
  }

  Future<void> _updateLocalCache(
    List<entity.Patient> patients, {
    bool replaceSynced = false,
  }) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final unsyncedIds = (await (_localDb.select(_localDb.patientsLocal)
              ..where((t) => t.isSynced.equals(false)))
            .get())
        .map((r) => r.id)
        .toSet();

    if (replaceSynced) {
      final remoteIds = patients.map((p) => p.id).toSet();
      final existingSynced = await (_localDb.select(_localDb.patientsLocal)
            ..where((t) => t.isSynced.equals(true)))
          .get();
      for (final row in existingSynced) {
        if (!remoteIds.contains(row.id)) {
          await _deleteLocalPatientData(row.id, onlySynced: true);
        }
      }
    }
    for (var p in patients) {
      if (unsyncedIds.contains(p.id)) continue;
      await _saveLocal(p, true);
    }
  }

  @override
  Future<void> deletePatient(String id) async {
    if (OfflineDemoSession.isActive) {
      await _deleteLocalPatientData(id);
      return;
    }
    try {
      await _apiClient.instance.delete('patients/$id');
    } on DioException catch (e) {
      if (e.response == null && !OfflinePolicy.isOfflineModeEnabled) {
        throw const OfflineDisabledException();
      }
      if (e.response?.statusCode != 404) {
        final data = e.response?.data;
        String? message;
        if (data is Map) {
          message = data['message']?.toString() ??
              data['title']?.toString() ??
              data['error']?.toString();
        }
        throw Exception(
          message ??
              'Falha ao excluir o paciente no servidor (HTTP ${e.response?.statusCode ?? "erro de rede"})',
        );
      }
    }
    if (OfflinePolicy.isOfflineModeEnabled) {
      await _deleteLocalPatientData(id);
    }
  }

  Expression<bool> _odontogramPatientKeys(drift_db.$OdontogramLocalTable t, String patientId) =>
      t.patientId.equals(patientId) |
      t.patientId.equals('endo_$patientId') |
      t.patientId.equals('peri_$patientId') |
      t.patientId.equals('endo_ppr_$patientId') |
      t.patientId.equals('endo_dtm_$patientId') |
      t.patientId.equals('endo_odontopediatria_$patientId') |
      t.patientId.equals('endo_tcle_$patientId') |
      t.patientId.equals('endo_anamnese_$patientId') |
      t.patientId.equals('endo_extraoral_$patientId') |
      t.patientId.equals('endo_intraoral_$patientId') |
      t.patientId.equals('endo_pressao_arterial_$patientId') |
      t.patientId.equals('endo_odontograma_dentes_$patientId') |
      t.patientId.equals('endo_oclusal_$patientId') |
      t.patientId.equals('endo_encaminhamentos_$patientId') |
      t.patientId.equals('tp_$patientId') |
      t.patientId.equals('rx_$patientId') |
      t.patientId.equals('cert_$patientId');

  Future<List<String>> _findPendingDocumentKeysForPatient(
    String patientId, {
    bool onlyUnsynced = false,
  }) async {
    final rows = await (_localDb.select(_localDb.odontogramLocal)
          ..where((t) {
            final isPendingDoc =
                t.patientId.like('rx_pending_%') | t.patientId.like('cert_pending_%');
            return onlyUnsynced ? (isPendingDoc & t.isSynced.equals(false)) : isPendingDoc;
          }))
        .get();
    final matchedKeys = <String>[];
    for (final row in rows) {
      try {
        final decoded = jsonDecode(row.dataJson);
        if (decoded is Map && decoded['patientId']?.toString().trim() == patientId) {
          matchedKeys.add(row.patientId);
        }
      } catch (_) {}
    }
    return matchedKeys;
  }

  Future<void> _deleteLocalPatientData(String patientId, {bool onlySynced = false}) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    await (_localDb.delete(_localDb.appointmentsLocal)
          ..where((t) => onlySynced
              ? t.patientId.equals(patientId) & t.isSynced.equals(true)
              : t.patientId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.waitListLocal)
          ..where((t) => onlySynced
              ? t.patientId.equals(patientId) & t.isSynced.equals(true)
              : t.patientId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.odontogramLocal)
          ..where((t) => onlySynced
              ? _odontogramPatientKeys(t, patientId) & t.isSynced.equals(true)
              : _odontogramPatientKeys(t, patientId)))
        .go();
    if (!onlySynced) {
      final pendingDocKeys = await _findPendingDocumentKeysForPatient(patientId);
      for (final key in pendingDocKeys) {
        await (_localDb.delete(_localDb.odontogramLocal)..where((t) => t.patientId.equals(key))).go();
      }
    }
    await (_localDb.delete(_localDb.treatmentItemsLocal)
          ..where((t) => onlySynced
              ? t.planId.equals(patientId) & t.isSynced.equals(true)
              : t.planId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.anamneseLocal)
          ..where((t) => onlySynced
              ? t.patientId.equals(patientId) & t.isSynced.equals(true)
              : t.patientId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.evolutionsLocal)
          ..where((t) => onlySynced
              ? t.patientId.equals(patientId) & t.isSynced.equals(true)
              : t.patientId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.attachmentsLocal)
          ..where((t) => onlySynced
              ? t.patientId.equals(patientId) &
                  t.isSynced.equals(true) &
                  t.pendingDeletion.equals(false)
              : t.patientId.equals(patientId)))
        .go();

    if (onlySynced) {
      // Preserva o cabeçalho local do paciente enquanto existir qualquer filho clínico offline pendente
      final hasPendingChild =
          (await (_localDb.select(_localDb.appointmentsLocal)
                    ..where((t) => t.patientId.equals(patientId) & t.isSynced.equals(false))
                    ..limit(1))
                  .get())
              .isNotEmpty ||
          (await (_localDb.select(_localDb.waitListLocal)
                    ..where((t) => t.patientId.equals(patientId) & t.isSynced.equals(false))
                    ..limit(1))
                  .get())
              .isNotEmpty ||
          (await (_localDb.select(_localDb.odontogramLocal)
                    ..where((t) => _odontogramPatientKeys(t, patientId) & t.isSynced.equals(false))
                    ..limit(1))
                  .get())
              .isNotEmpty ||
          (await _findPendingDocumentKeysForPatient(patientId, onlyUnsynced: true)).isNotEmpty ||
          (await (_localDb.select(_localDb.treatmentItemsLocal)
                    ..where((t) => t.planId.equals(patientId) & t.isSynced.equals(false))
                    ..limit(1))
                  .get())
              .isNotEmpty ||
          (await (_localDb.select(_localDb.anamneseLocal)
                    ..where((t) => t.patientId.equals(patientId) & t.isSynced.equals(false))
                    ..limit(1))
                  .get())
              .isNotEmpty ||
          (await (_localDb.select(_localDb.evolutionsLocal)
                    ..where((t) => t.patientId.equals(patientId) & t.isSynced.equals(false))
                    ..limit(1))
                  .get())
              .isNotEmpty ||
          (await (_localDb.select(_localDb.attachmentsLocal)
                    ..where((t) =>
                        t.patientId.equals(patientId) &
                        (t.isSynced.equals(false) | t.pendingDeletion.equals(true)))
                    ..limit(1))
                  .get())
              .isNotEmpty;
      if (hasPendingChild) {
        return;
      }
    }

    await (_localDb.delete(_localDb.patientsLocal)
          ..where((t) => onlySynced
              ? t.id.equals(patientId) & t.isSynced.equals(true)
              : t.id.equals(patientId)))
        .go();
  }

  @override
  Future<entity.Patient> getPatientById(String id) async {
    final trimmedId = id.trim();
    if (trimmedId.isEmpty) {
      throw StateError('Identificador de paciente inválido.');
    }

    final offlineAllowed = OfflinePolicy.isOfflineModeEnabled;
    final localRow = offlineAllowed
        ? await (_localDb.select(_localDb.patientsLocal)
              ..where((t) => t.id.equals(trimmedId)))
            .getSingleOrNull()
        : null;

    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('patients/$trimmedId');
        if (response.statusCode == 200 && response.data is Map) {
          final remote = _mapJsonToEntity(Map<String, dynamic>.from(response.data as Map));
          if (offlineAllowed && (localRow == null || localRow.isSynced)) {
            await _saveLocal(remote, true);
          }
          return remote;
        }
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        if (!offlineAllowed) {
          if (status == 404) {
            throw StateError('Paciente não encontrado: $trimmedId');
          }
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        debugPrint('Aviso ao buscar paciente $trimmedId na API (usando cache local): $e');
      } catch (e) {
        if (!offlineAllowed) {
          if (OfflinePolicy.isConnectivityError(e)) {
            throw const OfflineDisabledException();
          }
          rethrow;
        }
        debugPrint('Aviso ao buscar paciente $trimmedId na API (usando cache local): $e');
      }
    }

    OfflinePolicy.ensureOfflineAllowed();

    if (localRow != null && (localRow.isSynced || await _canUseUnsyncedLocal())) {
      return _mapSchemaToEntity(localRow);
    }
    throw StateError('Paciente não encontrado: $trimmedId');
  }

  @override
  Future<List<PatientChangeLog>> getPatientHistory(String patientId) async {
    try {
      final response = await _apiClient.instance.get('patients/$patientId/history');
      final raw = response.data;
      final List<dynamic>? list = raw is List
          ? raw
          : (raw is Map && raw['items'] is List
              ? raw['items'] as List<dynamic>
              : (raw is Map && raw['data'] is List ? raw['data'] as List<dynamic> : null));
      if (list != null) {
        return list
            .whereType<Map>()
            .map((json) => PatientChangeLog.fromJson(Map<String, dynamic>.from(json)))
            .toList();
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
    } catch (e) {
      if (!OfflinePolicy.isOfflineModeEnabled) {
        if (OfflinePolicy.isConnectivityError(e)) {
          throw const OfflineDisabledException();
        }
        rethrow;
      }
    }
    return [];
  }
}
