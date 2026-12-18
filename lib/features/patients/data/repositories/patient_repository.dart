import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart' as drift_db;
import 'package:promt/core/utils/prontuario_code_generator.dart';
import 'package:promt/features/patients/domain/entities/patient.dart' as entity;
import 'package:promt/features/patients/domain/repositories/i_patient_repository.dart';
import 'package:promt/features/patients/domain/entities/patient_change_log.dart';
import 'package:uuid/uuid.dart';

class PatientRepository implements IPatientRepository {
  final ApiClient _apiClient;
  final drift_db.AppDatabase _localDb;
  final String? Function(String patientId)? _resolveResponsiblePair;
  final _uuid = const Uuid();

  PatientRepository(
    this._apiClient,
    this._localDb, [
    this._resolveResponsiblePair,
  ]);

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

  DateTime _safeParseDate(dynamic v) {
    if (v == null || v.toString().trim().isEmpty || v.toString() == 'null') {
      return DateTime.now();
    }
    try {
      if (v is DateTime) return v.isUtc ? v.toLocal() : v;
      final s = v.toString();
      final dateStr = s.contains('T') || s.contains(' ') ? s : '${s}T00:00:00';
      final dt = DateTime.parse(dateStr);
      return dt.isUtc ? dt.toLocal() : dt;
    } catch (e) {
      return DateTime.now();
    }
  }

  @override
  Future<List<entity.Patient>> getPatients({
    int page = 1,
    String? query,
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
        final List<dynamic> items = data is Map
            ? (data['items'] ?? data['Items'] ?? data['data'] ?? const [])
            : (data is List ? data : const []);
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
    } catch (e) {
      debugPrint('Erro ao buscar pacientes na API: $e');
    }

    try {
      final local = await getLocalPatients(query: query);
      if (local.isEmpty && apiPatients != null && apiPatients.isNotEmpty) {
        return apiPatients;
      }
      return local;
    } catch (e) {
      debugPrint('Erro ao ler cache local de pacientes, recriando cache: $e');
      try {
        await _localDb.delete(_localDb.patientsLocal).go();
        if (apiPatients != null) {
          await _updateLocalCache(apiPatients);
          return await getLocalPatients(query: query);
        }
      } catch (resetError) {
        debugPrint('Erro ao limpar cache local de pacientes: $resetError');
      }
      return apiPatients ?? const <entity.Patient>[];
    }
  }

  @override
  Future<List<entity.Patient>> getLocalPatients({String? query}) async {
    final selectQuery = _localDb.select(_localDb.patientsLocal);
    if (OfflineDemoSession.isActive) {
      selectQuery.where((t) => t.id.like('$kDemoOfflineIdPrefix%'));
    }
    if (query != null && query.trim().isNotEmpty) {
      final trimmed = query.trim();
      final upper = trimmed.toUpperCase();
      final digits = trimmed.replaceAll(RegExp(r'[^\d]'), '');
      selectQuery.where(
        (t) {
          Expression<bool> cond = t.fullName.contains(trimmed) |
              t.socialName.contains(trimmed) |
              t.cpf.contains(trimmed) |
              t.prontuarioCode.contains(trimmed) |
              t.prontuarioCode.contains(upper);
          if (digits.isNotEmpty && digits != trimmed) {
            cond = cond | t.cpf.contains(digits);
          }
          return cond;
        },
      );
    }
    selectQuery.orderBy([(t) => OrderingTerm(expression: t.fullName)]);
    final results = await selectQuery.get();
    return results.map(_mapSchemaToEntity).toList();
  }

  @override
  Future<entity.Patient> createPatient(entity.Patient patient) async {
    final assignedCode = ProntuarioCodeGenerator.isValid(patient.prontuarioCode)
        ? ProntuarioCodeGenerator.normalize(patient.prontuarioCode!)
        : await _generateUniqueLocalCode();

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
    final localOrder = (patient.registrationOrder != null && patient.registrationOrder! > 0)
        ? patient.registrationOrder!
        : await _nextLocalRegistrationOrder();
    final patientWithId = patient.copyWith(
      id: id,
      prontuarioCode: assignedCode,
      registrationOrder: localOrder,
    );

    await _saveLocal(patientWithId, false);

    Response response;
    try {
      response = await _apiClient.instance.post(
        'patients',
        data: _mapEntityToJson(patientWithId),
      );
    } on DioException catch (e) {
      await _deleteLocalPatientData(id);
      final data = e.response?.data;
      String? message;
      if (data is Map) {
        message = data['message']?.toString() ?? data['title']?.toString() ?? data['error']?.toString();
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
    final previousLocal = await (_localDb.select(_localDb.patientsLocal)
          ..where((t) => t.id.equals(patient.id)))
        .getSingleOrNull();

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

    await _saveLocal(effectivePatient, false);
    try {
      final response = await _apiClient.instance.put(
        'patients/${effectivePatient.id}',
        data: _mapEntityToJson(effectivePatient),
        options: _pairOptions(effectivePatient.id),
      );
      if (response.statusCode == 200 || response.statusCode == 204) {
        await (_localDb.update(_localDb.patientsLocal)
              ..where((t) => t.id.equals(effectivePatient.id)))
            .write(const drift_db.PatientsLocalCompanion(isSynced: Value(true)));
      }
    } on DioException catch (e) {
      if (e.response != null) {
        // Reverte cache local para o estado anterior para não manter dados rejeitados nem travar a fila de sync
        if (previousLocal != null) {
          await _localDb.into(_localDb.patientsLocal).insertOnConflictUpdate(previousLocal);
        } else {
          await (_localDb.delete(_localDb.patientsLocal)
                ..where((t) => t.id.equals(patient.id)))
              .go();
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
      debugPrint('Sem conexão ao atualizar paciente; salvo offline: $e');
    }
  }

  @override
  Future<void> syncPatients() async {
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
        if (status == 400 || status == 403 || status == 404 || status == 409) {
          // Restaura a versão oficial do servidor para não travar a fila de sync.
          // Em 403 (ex.: aluno logado com paciente novo criado offline por admin), mantém se não existir no servidor.
          try {
            final serverRes = await _apiClient.instance.get('patients/${row.id}');
            if (serverRes.data is Map) {
              await _saveLocal(_mapJsonToEntity(Map<String, dynamic>.from(serverRes.data as Map)), true);
            } else if (status != 403) {
              await _deleteLocalPatientData(row.id);
            }
          } catch (_) {
            if (status != 403) {
              await _deleteLocalPatientData(row.id);
            }
          }
          debugPrint('Pendência de paciente (HTTP $status) tratada na sincronização: ${row.id}');
        } else {
          debugPrint('Falha ao sincronizar paciente: $e');
        }
      } catch (e) {
        debugPrint('Falha ao sincronizar paciente: $e');
      }
    }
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
      id: json['id']?.toString() ?? json['Id']?.toString() ?? '',
      fullName: json['fullName'] ?? json['FullName'] ?? 'Sem Nome',
      socialName: json['socialName'] ?? json['SocialName'],
      cpf: json['cpf'] ?? json['CPF'] ?? '',
      susNumber: json['susNumber'] ?? json['SusNumber'],
      prontuarioCode: ProntuarioCodeGenerator.isValid(rawCode)
          ? ProntuarioCodeGenerator.normalize(rawCode!)
          : null,
      registrationOrder: (parsedOrder != null && parsedOrder > 0) ? parsedOrder : null,
      birthDate: _safeParseDate(json['birthDate'] ?? json['BirthDate']),
      email: json['email'] ?? json['Email'],
      phone: json['phone'] ?? json['Phone'],
      gender: json['gender'] ?? json['Gender'],
      address: address,
      lgpdConsent: json['lgpdConsent'] ?? json['LgpdConsent'] ?? false,
      createdAt: _safeParseDate(json['createdAt'] ?? json['CreatedAt']),
    );
  }

  entity.Patient _mapSchemaToEntity(drift_db.PatientLocalData row) {
    final hasAddress = (row.street?.isNotEmpty ?? false) ||
        (row.number?.isNotEmpty ?? false) ||
        (row.complement?.isNotEmpty ?? false) ||
        (row.neighborhood?.isNotEmpty ?? false) ||
        (row.city?.isNotEmpty ?? false) ||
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
      birthDate: row.birthDate,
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
      if (hasAddress)
        'Address': {
          'Street': addr.street,
          'Number': addr.number,
          'Complement': addr.complement,
          'Neighborhood': addr.neighborhood,
          'City': addr.city,
          'State': addr.state,
          'ZipCode': addr.zipCode,
        },
      'LgpdConsent': patient.lgpdConsent,
      'IsActive': true,
      'CreatedAt': patient.createdAt.toUtc().toIso8601String(),
    };
  }

  Future<void> _saveLocal(entity.Patient patient, bool isSynced) async {
    await _localDb.into(_localDb.patientsLocal).insertOnConflictUpdate(
          drift_db.PatientsLocalCompanion.insert(
            id: patient.id,
            fullName: patient.fullName,
            socialName: Value(patient.socialName),
            cpf: patient.cpf,
            susNumber: Value(patient.susNumber),
            prontuarioCode: Value(patient.displayProntuarioCode),
            registrationOrder: Value(patient.registrationOrder),
            birthDate: patient.birthDate,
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
          await _deleteLocalPatientData(row.id);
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
    await _deleteLocalPatientData(id);
  }

  Future<void> _deleteLocalPatientData(String patientId) async {
    await (_localDb.delete(_localDb.appointmentsLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.waitListLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.odontogramLocal)
          ..where(
            (t) =>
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
                t.patientId.equals('cert_$patientId'),
          ))
        .go();
    await (_localDb.delete(_localDb.treatmentItemsLocal)
          ..where((t) => t.planId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.anamneseLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.evolutionsLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.attachmentsLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .go();
    await (_localDb.delete(_localDb.patientsLocal)
          ..where((t) => t.id.equals(patientId)))
        .go();
  }

  @override
  Future<entity.Patient> getPatientById(String id) async => (await getLocalPatients()).firstWhere((p) => p.id == id);

  @override
  Future<List<PatientChangeLog>> getPatientHistory(String patientId) async {
    try {
      final response = await _apiClient.instance.get('patients/$patientId/history');
      if (response.data != null) {
        final List<dynamic> list = response.data;
        return list.map((json) => PatientChangeLog.fromJson(json)).toList();
      }
    } catch (_) {}
    return [];
  }
}
