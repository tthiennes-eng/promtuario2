import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:intl/intl.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/dashboard/domain/services/statistical_engine.dart';
import 'package:promt/features/prontuario/data/repositories/attachment_repository.dart';

class StatisticalStudiesRepository {
  final ApiClient _apiClient;
  final AppDatabase _localDb;
  final UserRole? Function()? getCurrentRole;
  final Future<bool> Function()? canUseUnsyncedLocal;

  StatisticalStudiesRepository(
    this._apiClient,
    this._localDb, {
    this.getCurrentRole,
    this.canUseUnsyncedLocal,
  });

  Future<bool> _canUseUnsyncedLocal() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return false;
    if (OfflineDemoSession.isActive) return true;
    final fn = canUseUnsyncedLocal;
    if (fn == null) return true;
    return await fn();
  }

  bool _canAccessSensitiveStudies() {
    // Em testes unitários diretos (sem getCurrentRole injetado), mantém comportamento completo.
    final resolver = getCurrentRole;
    if (resolver == null) return true;
    final role = resolver();
    return role == UserRole.admin ||
        role == UserRole.coordenador ||
        role == UserRole.professor;
  }

  Future<Map<String, dynamic>> getStatisticalStudies({
    DateTime? start,
    DateTime? end,
    String? clinicId,
  }) async {
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get(
          '/Reports/statistical-studies',
          queryParameters: {
            if (start != null) 'start': start.toUtc().toIso8601String(),
            if (end != null) 'end': end.toUtc().toIso8601String(),
            if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
          },
        );
        if (response.data is Map) {
          return Map<String, dynamic>.from(response.data as Map);
        }
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) {
          rethrow;
        }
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
        // Fallback para agregação local via SQLite quando offline ou servidor desatualizado
      }
    }

    OfflinePolicy.ensureOfflineAllowed();
    return _buildFromLocalDb(start: start, end: end, clinicId: clinicId);
  }

  static bool _inPeriod(DateTime dt, DateTime? start, DateTime? end) {
    if (start != null && dt.isBefore(start)) return false;
    if (end != null && dt.isAfter(end)) return false;
    return true;
  }

  static DateTime? _tryParseDate(dynamic v) {
    if (v == null) return null;
    if (v is DateTime) return v;
    final s = v.toString().trim();
    if (s.isEmpty || s == 'null') return null;
    try {
      final parsed = DateTime.parse(s.contains('T') || s.contains(' ') ? s : '${s}T00:00:00');
      return parsed.isUtc ? parsed.toLocal() : parsed;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>> _buildFromLocalDb({
    DateTime? start,
    DateTime? end,
    String? clinicId,
  }) async {
    final isDemo = OfflineDemoSession.isActive;
    final canSeeSensitive = _canAccessSensitiveStudies();
    final canUseUnsynced = await _canUseUnsyncedLocal();
    final allPatients = await _localDb.select(_localDb.patientsLocal).get();
    final patients = (isDemo
            ? allPatients.where((p) => OfflineDemoSession.isDemoId(p.id))
            : allPatients.where((p) => !OfflineDemoSession.isDemoId(p.id)))
        .where((p) => p.isSynced || canUseUnsynced)
        .toList();
    final clinics = await _localDb.select(_localDb.clinicsLocal).get();
    final allAppointments = await _localDb.select(_localDb.appointmentsLocal).get();
    final appointments = (isDemo
            ? allAppointments.where((a) => OfflineDemoSession.isDemoId(a.id))
            : allAppointments.where((a) => !OfflineDemoSession.isDemoId(a.id)))
        .where((a) => a.isSynced || canUseUnsynced)
        .toList();
    final allEvolutions = await _localDb.select(_localDb.evolutionsLocal).get();
    final evolutions = (isDemo
            ? allEvolutions.where((e) => OfflineDemoSession.isDemoId(e.id))
            : allEvolutions.where((e) => !OfflineDemoSession.isDemoId(e.id)))
        .where((e) => e.isSynced || canUseUnsynced)
        .toList();
    final rawOdontograms = await _localDb.select(_localDb.odontogramLocal).get();
    final allOdontograms = rawOdontograms
        .where((row) => row.isSynced || canUseUnsynced)
        .toList();
    final rawAnamneses = await _localDb.select(_localDb.anamneseLocal).get();
    final allAnamneses = rawAnamneses
        .where((a) => (isDemo
                ? OfflineDemoSession.isDemoId(a.patientId)
                : !OfflineDemoSession.isDemoId(a.patientId)) &&
            (a.isSynced || canUseUnsynced))
        .toList();
    final allWaitList = await _localDb.select(_localDb.waitListLocal).get();
    final waitList = (isDemo
            ? allWaitList.where((w) => OfflineDemoSession.isDemoId(w.id))
            : allWaitList.where((w) => !OfflineDemoSession.isDemoId(w.id)))
        .where((w) => w.isSynced || canUseUnsynced)
        .toList();
    final allTreatmentItems = await _localDb.select(_localDb.treatmentItemsLocal).get();
    final treatmentItems = (isDemo
            ? allTreatmentItems.where((ti) => OfflineDemoSession.isDemoId(ti.id))
            : allTreatmentItems.where((ti) => !OfflineDemoSession.isDemoId(ti.id)))
        .where((ti) => ti.isSynced || canUseUnsynced)
        .toList();
    final allAttachments = await _localDb.select(_localDb.attachmentsLocal).get();
    final attachments = (isDemo
            ? allAttachments.where((a) => OfflineDemoSession.isDemoId(a.patientId))
            : allAttachments.where((a) => !OfflineDemoSession.isDemoId(a.patientId)))
        .where((a) => !a.pendingDeletion && (a.isSynced || canUseUnsynced))
        .toList();
    // Modo Demo nunca lê logs reais de auditoria do dispositivo (HIGH-24).
    final allAuditLogs = isDemo
        ? const <AuditLocalData>[]
        : (await _localDb.select(_localDb.auditLocal).get())
            .where((l) => l.isSynced || canUseUnsynced)
            .toList();

    final clinicNames = <String, String>{for (final c in clinics) c.id: c.name};

    final filteredAppts = appointments.where((a) {
      if (!_inPeriod(a.startTime, start, end)) return false;
      if (clinicId != null && clinicId.isNotEmpty && a.clinicId != clinicId) return false;
      return true;
    }).toList();

    final filteredEvos = evolutions.where((e) {
      if (!_inPeriod(e.createdAt, start, end)) return false;
      if (clinicId != null && clinicId.isNotEmpty) {
        final targetName = clinicNames[clinicId]?.trim().toLowerCase();
        if (targetName != null && (e.clinicName ?? '').trim().toLowerCase() != targetName) {
          return false;
        }
      }
      return true;
    }).toList();

    final filteredWaitList = waitList.where((w) {
      if (!_inPeriod(w.createdAt, start, end)) return false;
      if (clinicId != null && clinicId.isNotEmpty && w.clinicId != clinicId) return false;
      return true;
    }).toList();

    final periodAttachments = attachments.where((a) => _inPeriod(a.createdAt, start, end)).toList();
    final periodAuditLogs = allAuditLogs.where((l) => _inPeriod(l.timestamp, start, end)).toList();

    // Indexa fichas salvas na tabela odontogramLocal respeitando o filtro de período
    final sheetsByKey = <String, Map<String, dynamic>>{};
    final sheetUpdatedAtByKey = <String, DateTime>{};
    final listDataByKey = <String, List<Map<String, dynamic>>>{};
    final periodSheetPatientIds = <String>{};

    String? extractPatientIdFromSheetKey(String key) {
      const prefixes = [
        'endo_odontograma_dentes_',
        'endo_pressao_arterial_',
        'endo_odontopediatria_',
        'endo_encaminhamentos_',
        'endo_periograma_',
        'endo_extraoral_',
        'endo_intraoral_',
        'endo_anamnese_',
        'endo_oclusal_',
        'endo_tcle_',
        'endo_ppr_',
        'endo_dtm_',
        'endo_',
        'peri_',
        'tp_',
        'rx_',
        'cert_',
      ];
      for (final pre in prefixes) {
        if (key.startsWith(pre)) return key.substring(pre.length);
      }
      return key;
    }

    for (final row in allOdontograms) {
      if (row.patientId.startsWith('rx_pending_') || row.patientId.startsWith('cert_pending_')) {
        continue;
      }
      final pidFromKey = extractPatientIdFromSheetKey(row.patientId);
      if (pidFromKey != null && pidFromKey.isNotEmpty) {
        final isDemoRow = OfflineDemoSession.isDemoId(pidFromKey);
        if (isDemo ? !isDemoRow : isDemoRow) continue;
      }
      final isListCache = row.patientId.startsWith('rx_') || row.patientId.startsWith('cert_');
      if (!isListCache && !_inPeriod(row.lastUpdated, start, end)) continue;
      try {
        final decoded = jsonDecode(row.dataJson);
        if (decoded is Map) {
          sheetsByKey[row.patientId] = Map<String, dynamic>.from(decoded);
          sheetUpdatedAtByKey[row.patientId] = row.lastUpdated;
          if (pidFromKey != null && pidFromKey.isNotEmpty) periodSheetPatientIds.add(pidFromKey);
        } else if (decoded is List) {
          final list = decoded.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
          listDataByKey[row.patientId] = list;
          sheetUpdatedAtByKey[row.patientId] = row.lastUpdated;
        }
      } catch (_) {}
    }

    final anamneseByPatient = <String, Map<String, dynamic>>{};
    for (final a in allAnamneses) {
      if (!_inPeriod(a.lastUpdated, start, end)) continue;
      try {
        final decoded = jsonDecode(a.responsesJson);
        if (decoded is Map) {
          anamneseByPatient[a.patientId] = Map<String, dynamic>.from(decoded);
          periodSheetPatientIds.add(a.patientId);
        }
      } catch (_) {}
    }

    // Escopo de pacientes respeitando clínica e período
    final Set<String> scopedPatientIds;
    if (clinicId != null && clinicId.isNotEmpty) {
      scopedPatientIds = {
        ...filteredAppts.map((a) => a.patientId),
        ...filteredEvos.map((e) => e.patientId),
        ...filteredWaitList.map((w) => w.patientId),
      };
    } else if (start != null || end != null) {
      final activeIds = <String>{
        ...filteredAppts.map((a) => a.patientId),
        ...filteredEvos.map((e) => e.patientId),
        ...filteredWaitList.map((w) => w.patientId),
        ...periodAttachments.map((a) => a.patientId),
        ...periodSheetPatientIds,
      };
      scopedPatientIds = patients
          .where((p) => activeIds.contains(p.id) || _inPeriod(p.createdAt, start, end))
          .map((p) => p.id)
          .toSet();
    } else {
      scopedPatientIds = patients.map((p) => p.id).toSet();
    }

    final scopedPatients = patients.where((p) => scopedPatientIds.contains(p.id)).toList()
      ..sort((a, b) => a.createdAt.compareTo(b.createdAt));

    final scopedAttachments = periodAttachments.where((a) => scopedPatientIds.contains(a.patientId)).toList();
    final attachmentsCountByPatient = <String, int>{};
    final attachmentsByType = <String, int>{};
    for (final a in scopedAttachments) {
      attachmentsCountByPatient[a.patientId] = (attachmentsCountByPatient[a.patientId] ?? 0) + 1;
      final t = AttachmentRepository.displayTypeLabel(a.type);
      attachmentsByType[t] = (attachmentsByType[t] ?? 0) + 1;
    }

    final now = DateTime.now();
    final ages = <double>[];
    final ageGroups = <String, int>{
      '0-5 anos': 0,
      '6-11 anos': 0,
      '12-17 anos': 0,
      '18-29 anos': 0,
      '30-49 anos': 0,
      '50-64 anos': 0,
      '65+ anos': 0,
    };
    final genderDist = <String, int>{};
    final cityDist = <String, int>{};
    final conditionCounts = <String, int>{};
    final toothCounts = <int, int>{};
    final cpodValues = <double>[];

    final comorbidities = <String, int>{};
    final odontogramAdditionalFindings = <String, int>{};
    final occlusalFindings = <String, int>{};
    final extraoralFindings = <String, int>{};
    final intraoralSoftTissue = <String, int>{};
    final intraoralDental = <String, int>{};
    final intraoralPocketDepths = <double>[];
    int intraoralEvaluatedPatients = 0;

    // Pressão Arterial detalhada
    int totalBloodPressureReadings = 0;
    int bpEvaluatedPatients = 0;
    int bpNormalReadings = 0;
    int bpElevatedReadings = 0;
    int bpHypertensivePatients = 0;
    final bpSystolicValues = <double>[];
    final bpDiastolicValues = <double>[];
    final bpPulseValues = <double>[];

    // Perfil estendido da Anamnese
    int anamUsesContMed = 0;
    int anamUsesNonContMed = 0;
    int anamUnderMedTreat = 0;
    int anamStressPatients = 0;
    int anamPainPatients = 0;
    int anamDryMouthPatients = 0;
    final anamPainIntensities = <double>[];
    final anamPainTypes = <String, int>{};
    final anamDentalGingival = <String, int>{};
    final anamPlaqueRetention = <String, int>{};
    final anamOralHygiene = <String, int>{};
    final anamApplianceProsthesis = <String, int>{};
    final anamStressSymptoms = <String, int>{};

    // Periograma estendido
    int perioEvaluatedPatients = 0;
    final perioExamTypes = <String, int>{};
    final perioProbingDepths = <double>[];
    final perioMaxProbingDepths = <double>[];
    final perioRecessions = <double>[];
    final perioNicValues = <double>[];
    int perioPockets4mm = 0;
    int perioPockets6mm = 0;
    int perioSuppurationPatients = 0;
    int perioMobilityPatients = 0;
    final perioMobilityBreakdown = <String, int>{};
    int perioFurcationPatients = 0;
    final perioFurcationBreakdown = <String, int>{};

    // Endodontia
    int endoEvaluatedPatients = 0;
    final endoPulpar = <String, int>{};
    final endoPeriapical = <String, int>{};
    final endoIndicated = <String, int>{};
    final endoRadiographic = <String, int>{};
    final endoVitality = <String, int>{};
    int endoTotalCanals = 0;
    int endoTotalInterventions = 0;

    // PPR
    int pprEvaluatedPatients = 0;
    final pprKennedy = <String, int>{};
    final pprArches = <String, int>{};
    final pprPreparations = <String, int>{};
    int pprDirectRetainers = 0;
    int pprIndirectRetainers = 0;
    int pprGuidePlanes = 0;

    // DTM
    final dtmRisks = <String, Map<String, int>>{
      'carie': {'baixo': 0, 'moderado': 0, 'alto': 0},
      'oclusal': {'baixo': 0, 'moderado': 0, 'alto': 0},
      'dtm': {'baixo': 0, 'moderado': 0, 'alto': 0},
    };
    int dtmEvaluatedPatients = 0;
    int dtmTotalTreatments = 0;
    int dtmPatientsWithTreatment = 0;
    final dtmTopTreatments = <String, int>{};
    int dtmPatientsWithShade = 0;
    int dtmPatientsWithWhitening = 0;

    // Odontopediatria estendida + IPV/ISG
    final ipvValues = <double>[];
    final isgValues = <double>[];
    final angleOcclusion = <String, int>{};
    final facialProfile = <String, int>{};
    final cariesProfile = <String, int>{};
    final pedRxFindings = <String, int>{};
    final pedAnomalies = <String, int>{};
    final pedInvasiveProcs = <String, int>{};
    final pedPrePostHygiene = <String, int>{};
    final pedBehavior = <String, int>{};
    final pedMotherEdu = <String, int>{};
    final pedDentitionClass = <String, int>{};
    int uniquePedOrPeriPatients = 0;

    // Encaminhamentos internos
    int totalReferrals = 0;
    int patientsReferred = 0;
    final referralsByDestination = <String, int>{};
    final referralsByOrigin = <String, int>{};
    final referralsBySpecialty = <String, int>{};
    final referralsByPriority = <String, int>{};

    // Receitas e Atestados locais (cache rx_ / cert_)
    int totalPrescriptions = 0;
    final medCounts = <String, int>{};
    int totalCertificates = 0;
    final certRestDays = <double>[];
    final cidCounts = <String, int>{};

    // Planos de tratamento locais (cache tp_ + treatmentItemsLocal)
    int totalPlans = 0;
    int approvedPlans = 0;
    int completedPlans = 0;
    final planCompletionDays = <double>[];
    final scopedProcItems = <({String name, String status, DateTime? completedAt})>[];

    const sheetTypes = [
      'anamnese',
      'extraoral',
      'intraoral',
      'oclusal',
      'periograma',
      'endodontia',
      'ppr',
      'dtm',
      'odontopediatria',
      'tcle',
      'encaminhamentos',
    ];
    final sheetCounts = <String, int>{for (final s in sheetTypes) s: 0};

    final patientDataset = <Map<String, dynamic>>[];
    int idx = 1;

    for (final p in scopedPatients) {
      final age = _computeAge(p.birthDate, now);
      final isPlaceholderLocal = p.birthDate.year < 1900 ||
          (p.birthDate.year == 1900 && p.birthDate.month == 1 && p.birthDate.day == 1);
      final utcBirth = p.birthDate.toUtc();
      final isPlaceholderUtc = utcBirth.year < 1900 ||
          (utcBirth.year == 1900 && utcBirth.month == 1 && utcBirth.day == 1);
      final isPiiRedacted = p.cpf.trim().isEmpty &&
          (p.gender == null || p.gender!.trim().isEmpty) &&
          (isPlaceholderLocal || isPlaceholderUtc);
      final hasValidAge = age >= 0 && age <= 120 && !isPiiRedacted;
      if (hasValidAge) {
        ages.add(age.toDouble());
        final grp = _ageGroup(age);
        ageGroups[grp] = (ageGroups[grp] ?? 0) + 1;
      }

      final gender = _normalizeGender(p.gender);
      genderDist[gender] = (genderDist[gender] ?? 0) + 1;

      final city = (p.city ?? '').trim().isEmpty ? 'Não informada' : p.city!.trim();
      cityDist[city] = (cityDist[city] ?? 0) + 1;

      final patientComorbSet = <String>{};

      bool hasComorb = false;
      bool hasHypertension = false;
      bool hasDiabetes = false;
      bool isSmoker = false;
      bool usesAlcohol = false;
      bool usesContinuousMedication = false;
      bool hasStressSymptoms = false;
      bool hasPoorHygiene = false;
      bool hasCurrentPain = false;
      bool usesProsthesisOrAppliance = false;
      bool hasAllergy = false;
      bool hasSugaryDiet = false;
      bool hasDeleteriousHabit = false;
      bool hasMalocclusion = false;
      bool hasCaries = false;
      bool highDtmRisk = false;
      bool hasExtraoralFindings = false;
      bool hasIntraoralFindings = false;
      bool hasOdontogramFindings = false;
      bool hasDentalAnomaly = false;
      bool hasPeriodontalPocket = false;
      bool hasSeverePeriodontitis = false;
      bool hasToothMobility = false;
      bool hasSuppuration = false;
      bool hasFurcation = false;
      bool hasExtractionOrEndo = false;
      int patientBpReadings = 0;
      double? latestIpv;
      double? latestIsg;
      double? patientMaxPd;

      final anam = sheetsByKey['endo_anamnese_${p.id}'] ?? anamneseByPatient[p.id];
      final extraoral = sheetsByKey['endo_extraoral_${p.id}'];
      final intraoral = sheetsByKey['endo_intraoral_${p.id}'];
      final oclusal = sheetsByKey['endo_oclusal_${p.id}'];
      final periograma = sheetsByKey['peri_${p.id}'] ?? sheetsByKey['endo_periograma_${p.id}'];
      final endodontia = sheetsByKey['endo_${p.id}'];
      final ppr = sheetsByKey['endo_ppr_${p.id}'];
      final dtm = sheetsByKey['endo_dtm_${p.id}'];
      final ped = sheetsByKey['endo_odontopediatria_${p.id}'];
      final tcle = sheetsByKey['endo_tcle_${p.id}'];
      final encaminhamentos = sheetsByKey['endo_encaminhamentos_${p.id}'];
      final odo = sheetsByKey[p.id];
      final odoNotes = sheetsByKey['endo_odontograma_dentes_${p.id}'];

      if (anam != null) sheetCounts['anamnese'] = sheetCounts['anamnese']! + 1;
      if (extraoral != null) sheetCounts['extraoral'] = sheetCounts['extraoral']! + 1;
      if (intraoral != null) sheetCounts['intraoral'] = sheetCounts['intraoral']! + 1;
      if (oclusal != null) sheetCounts['oclusal'] = sheetCounts['oclusal']! + 1;
      if (periograma != null) sheetCounts['periograma'] = sheetCounts['periograma']! + 1;
      if (endodontia != null) sheetCounts['endodontia'] = sheetCounts['endodontia']! + 1;
      if (ppr != null) sheetCounts['ppr'] = sheetCounts['ppr']! + 1;
      if (dtm != null) sheetCounts['dtm'] = sheetCounts['dtm']! + 1;
      if (ped != null) sheetCounts['odontopediatria'] = sheetCounts['odontopediatria']! + 1;
      if (tcle != null) sheetCounts['tcle'] = sheetCounts['tcle']! + 1;
      if (encaminhamentos != null) sheetCounts['encaminhamentos'] = sheetCounts['encaminhamentos']! + 1;

      // 1) Parse Anamnese (sem falso positivo de P.A., com perfil clínico completo e deduplicação)
      if (anam != null) {
        final anamRes = _parseAnamnese(
          anam,
          patientComorbSet,
          comorbidities,
          bpSystolicValues,
          bpDiastolicValues,
          bpPulseValues,
          anamPainIntensities,
          anamPainTypes,
          anamDentalGingival,
          anamPlaqueRetention,
          anamOralHygiene,
          anamApplianceProsthesis,
          anamStressSymptoms,
        );
        if (anamRes.hasComorbidity) hasComorb = true;
        if (anamRes.hasHypertension) {
          hasHypertension = true;
          bpHypertensivePatients++;
        }
        if (anamRes.hasDiabetes) hasDiabetes = true;
        if (anamRes.isSmoker) isSmoker = true;
        if (anamRes.usesAlcohol) usesAlcohol = true;
        if (anamRes.usesContinuousMedication) {
          usesContinuousMedication = true;
          anamUsesContMed++;
        }
        if (anamRes.usesNonContinuousMedication) anamUsesNonContMed++;
        if (anamRes.underMedicalTreatment) anamUnderMedTreat++;
        if (anamRes.hasStressSymptoms) {
          hasStressSymptoms = true;
          anamStressPatients++;
        }
        if (anamRes.hasPoorHygiene) hasPoorHygiene = true;
        if (anamRes.hasCurrentPain) {
          hasCurrentPain = true;
          anamPainPatients++;
        }
        if (anamRes.hasDryMouth) anamDryMouthPatients++;
        if (anamRes.usesProsthesisOrAppliance) usesProsthesisOrAppliance = true;
        if (anamRes.hasAllergy) hasAllergy = true;
        if (anamRes.hasDeleteriousHabit) hasDeleteriousHabit = true;
        if (anamRes.hasToothMobility) hasToothMobility = true;

        patientBpReadings += anamRes.bloodPressureReadings;
        totalBloodPressureReadings += anamRes.bloodPressureReadings;
        if (anamRes.bloodPressureReadings > 0) bpEvaluatedPatients++;
        bpNormalReadings += anamRes.normalBpReadings;
        bpElevatedReadings += anamRes.elevatedBpReadings;
      }

      // 1b) Parse Histórico dedicado de Pressão Arterial (pressao_arterial_<patientId>)
      final standaloneBpSheet = sheetsByKey['endo_pressao_arterial_${p.id}'];
      if (standaloneBpSheet != null) {
        final rawEntries = standaloneBpSheet['entries'] ?? standaloneBpSheet['afericoes'];
        if (rawEntries is List) {
          int standaloneCount = 0;
          bool standaloneElevated = false;
          for (final item in rawEntries) {
            if (item is! Map) continue;
            final bpRaw = (item['pressure'] ?? item['qual'])?.toString().trim();
            final pulseRaw = item['pulso']?.toString().trim();
            if ((bpRaw == null || bpRaw.isEmpty) && (pulseRaw == null || pulseRaw.isEmpty)) {
              continue;
            }
            standaloneCount++;
            final parsed = _tryParseBloodPressure(bpRaw);
            if (parsed.systolic != null && parsed.diastolic != null) {
              bpSystolicValues.add(parsed.systolic!);
              bpDiastolicValues.add(parsed.diastolic!);
              if (parsed.systolic! >= 140 || parsed.diastolic! >= 90) {
                standaloneElevated = true;
                bpElevatedReadings++;
              } else if (parsed.systolic! >= 90 && parsed.diastolic! >= 60) {
                bpNormalReadings++;
              }
            }
            final pulse = _tryParseFirstDouble(pulseRaw);
            if (pulse != null && pulse >= 30 && pulse <= 250) {
              bpPulseValues.add(pulse);
            }
          }
          if (standaloneCount > 0) {
            if (patientBpReadings == 0) bpEvaluatedPatients++;
            patientBpReadings += standaloneCount;
            totalBloodPressureReadings += standaloneCount;
            if (standaloneElevated && !hasHypertension) {
              hasHypertension = true;
              bpHypertensivePatients++;
            }
          }
        }
      }

      // 2) Parse Exame Extraoral
      if (extraoral != null) {
        if (_parseExameExtraoral(extraoral, extraoralFindings)) {
          hasExtraoralFindings = true;
        }
      }

      // 3) Parse Exame Intraoral
      if (intraoral != null) {
        intraoralEvaluatedPatients++;
        final intraRes = _parseExameIntraoral(
          intraoral,
          intraoralSoftTissue,
          intraoralDental,
          intraoralPocketDepths,
        );
        if (intraRes.hasAnyFinding) hasIntraoralFindings = true;
        if (intraRes.hasCaries) hasCaries = true;
        if (intraRes.hasPulpExposure) hasExtractionOrEndo = true;
        if (intraRes.hasPocket4mm) hasPeriodontalPocket = true;
        if (intraRes.hasMobility) hasToothMobility = true;
        if (intraRes.hasMalocclusion) hasMalocclusion = true;
        if (intraRes.pocketDepthMm != null) {
          patientMaxPd = intraRes.pocketDepthMm;
        }
      }

      // 4) Parse DTM (riscos + tratamentos + cor)
      if (dtm != null) {
        dtmEvaluatedPatients++;
        final dtmRes = _parseDtm(dtm, dtmRisks, dtmTopTreatments);
        if (dtmRes.highRisk) highDtmRisk = true;
        dtmTotalTreatments += dtmRes.treatmentCount;
        if (dtmRes.treatmentCount > 0) dtmPatientsWithTreatment++;
        if (dtmRes.hasShadeRecord) dtmPatientsWithShade++;
        if (dtmRes.hasWhitening) dtmPatientsWithWhitening++;
      }

      // 5) Parse Exame Oclusal
      if (oclusal != null) {
        if (_parseExameOclusal(oclusal, occlusalFindings)) {
          hasMalocclusion = true;
        }
      }

      // 6) Parse Endodontia
      if (endodontia != null) {
        endoEvaluatedPatients++;
        final endoRes = _parseEndodontia(
          endodontia,
          endoPulpar,
          endoPeriapical,
          endoIndicated,
          endoRadiographic,
          endoVitality,
        );
        endoTotalCanals += endoRes.canalsCount;
        endoTotalInterventions += endoRes.interventionsCount;
        hasExtractionOrEndo = true;
      }

      // 7) Parse PPR
      if (ppr != null) {
        pprEvaluatedPatients++;
        final pprRes = _parsePpr(ppr, pprKennedy, pprArches, pprPreparations);
        pprDirectRetainers += pprRes.directRetainers;
        pprIndirectRetainers += pprRes.indirectRetainers;
        pprGuidePlanes += pprRes.guidePlanes;
      }

      // 8) Parse Odontopediatria completa (incl. t8_clinico_grid, t8_rx_grid, T2/T4/T5/T9/T10)
      double? pedIpv;
      double? pedIsg;
      if (ped != null) {
        final pedRes = _parseOdontopediatria(
          ped,
          patientComorbSet,
          comorbidities,
          angleOcclusion,
          facialProfile,
          cariesProfile,
          pedRxFindings,
          pedAnomalies,
          pedInvasiveProcs,
          pedPrePostHygiene,
          pedBehavior,
          pedMotherEdu,
          pedDentitionClass,
        );
        pedIpv = pedRes.ipv;
        pedIsg = pedRes.isg;
        if (pedRes.hasComorbidity) hasComorb = true;
        if (pedRes.hasDiabetes) hasDiabetes = true;
        if (pedRes.hasAllergy) hasAllergy = true;
        if (pedRes.hasSugaryDiet) hasSugaryDiet = true;
        if (pedRes.hasDeleteriousHabit) hasDeleteriousHabit = true;
        if (pedRes.hasMalocclusion) hasMalocclusion = true;
        if (pedRes.hasCaries) hasCaries = true;
        if (pedRes.hasExtractionOrEndo) hasExtractionOrEndo = true;
        if (pedRes.hasDentalAnomaly) hasDentalAnomaly = true;
        if (pedRes.hasPeriodontalAlteration) hasPeriodontalPocket = true;
        if (pedRes.usesContinuousMedication) usesContinuousMedication = true;
      }

      // 9) Parse Periograma completo (IPV, ISG, PS, MG, NIC, supuração, mobilidade, furca)
      double? periIpv;
      double? periIsg;
      if (periograma != null) {
        perioEvaluatedPatients++;
        final periMetrics = _computePeriogramaMetrics(
          periograma,
          perioExamTypes,
          perioProbingDepths,
          perioRecessions,
          perioNicValues,
          perioMobilityBreakdown,
          perioFurcationBreakdown,
        );
        periIpv = periMetrics.ipv;
        periIsg = periMetrics.isg;
        if (periMetrics.maxProbingDepth != null) {
          perioMaxProbingDepths.add(periMetrics.maxProbingDepth!);
          if (patientMaxPd == null || periMetrics.maxProbingDepth! > patientMaxPd) {
            patientMaxPd = periMetrics.maxProbingDepth;
          }
        }
        if (periMetrics.hasPocket4mm) {
          perioPockets4mm++;
          hasPeriodontalPocket = true;
        }
        if (periMetrics.hasPocket6mm) {
          perioPockets6mm++;
          hasSeverePeriodontitis = true;
        }
        if (periMetrics.hasSuppuration) {
          perioSuppurationPatients++;
          hasSuppuration = true;
        }
        if (periMetrics.hasMobility) {
          perioMobilityPatients++;
          hasToothMobility = true;
        }
        if (periMetrics.hasSevereMobility) hasSeverePeriodontitis = true;
        if (periMetrics.hasFurcation) {
          perioFurcationPatients++;
          hasFurcation = true;
        }
        if (periMetrics.hasSevereFurcation) hasSeverePeriodontitis = true;
      }

      if (ped != null || periograma != null) uniquePedOrPeriPatients++;

      // Consolida IPV/ISG (prioriza a ficha mais recente quando ambas existem)
      final periDt = sheetUpdatedAtByKey['peri_${p.id}'] ?? sheetUpdatedAtByKey['endo_periograma_${p.id}'];
      final pedDt = sheetUpdatedAtByKey['endo_odontopediatria_${p.id}'];
      final preferPeri = periDt != null && (pedDt == null || !periDt.isBefore(pedDt));
      latestIpv = preferPeri ? (periIpv ?? pedIpv) : (pedIpv ?? periIpv);
      latestIsg = preferPeri ? (periIsg ?? pedIsg) : (pedIsg ?? periIsg);
      if (latestIpv != null) ipvValues.add(latestIpv);
      if (latestIsg != null) isgValues.add(latestIsg);

      // 10) Parse Odontograma (CPO-D por dente único - critério OMS) + perguntas adicionais
      int pCpod = 0;
      if (odo != null && odo['teeth'] is List) {
        final teeth = odo['teeth'] as List;
        final teethByNumber = <int, Set<String>>{};
        for (final t in teeth) {
          if (t is! Map) continue;
          final cond = (t['condition'] ?? t['Condition'] ?? 'healthy').toString().trim();
          final tn = int.tryParse((t['toothNumber'] ?? t['ToothNumber'] ?? '0').toString()) ?? 0;
          if (tn <= 0) continue;
          teethByNumber.putIfAbsent(tn, () => <String>{}).add(cond);
        }

        teethByNumber.forEach((tn, conds) {
          final lowerConds = <String>{};
          for (final cond in conds) {
            final lc = cond.toLowerCase();
            if (lowerConds.add(lc)) {
              conditionCounts[cond] = (conditionCounts[cond] ?? 0) + 1;
            }
          }
          if (lowerConds.any((lc) => lc != 'healthy')) {
            toothCounts[tn] = (toothCounts[tn] ?? 0) + 1;
          }
          // Critério OMS: no máximo 1 contagem por dente único (Cariado > Extraído/Ausente > Restaurado)
          if (lowerConds.contains('decayed')) {
            pCpod++;
            hasCaries = true;
          } else if (lowerConds.contains('extracted') || lowerConds.contains('missing')) {
            pCpod++;
          } else if (lowerConds.contains('restored')) {
            pCpod++;
          }
          if (lowerConds.contains('missing') ||
              lowerConds.contains('extracted') ||
              lowerConds.contains('endodontic')) {
            hasExtractionOrEndo = true;
          }
        });
        if (teethByNumber.isNotEmpty) cpodValues.add(pCpod.toDouble());
      }

      if (odoNotes != null) {
        final notesRes = _parseOdontogramAdditionalFields(odoNotes, odontogramAdditionalFindings);
        hasOdontogramFindings = notesRes.hasAny;
        if (notesRes.hasMobility) hasToothMobility = true;
      }

      // 11) Parse Encaminhamentos Internos
      int patientReferralsCount = 0;
      if (encaminhamentos != null) {
        patientReferralsCount = _parseEncaminhamentos(
          encaminhamentos,
          referralsByDestination,
          referralsByOrigin,
          referralsBySpecialty,
          referralsByPriority,
        );
        if (patientReferralsCount > 0) {
          totalReferrals += patientReferralsCount;
          patientsReferred++;
        }
      }

      // 12) Receitas e Atestados locais (rx_ / cert_)
      final localRxList = listDataByKey['rx_${p.id}'] ?? const <Map<String, dynamic>>[];
      for (final rx in localRxList) {
        final rxDate = _tryParseDate(rx['date'] ?? rx['createdAt']);
        if (rxDate != null && !_inPeriod(rxDate, start, end)) continue;
        final rxClinic = (rx['clinicId'] ?? '').toString();
        if (clinicId != null && clinicId.isNotEmpty && rxClinic.isNotEmpty && rxClinic != clinicId) {
          continue;
        }
        totalPrescriptions++;
        if (rx['items'] is List) {
          for (final it in rx['items'] as List) {
            if (it is! Map) continue;
            final med = (it['medicineName'] ?? it['MedicineName'] ?? '').toString().trim();
            if (med.isNotEmpty) medCounts[med] = (medCounts[med] ?? 0) + 1;
          }
        }
      }

      final localCertList = listDataByKey['cert_${p.id}'] ?? const <Map<String, dynamic>>[];
      for (final cert in localCertList) {
        final certDate = _tryParseDate(cert['date'] ?? cert['createdAt']);
        if (certDate != null && !_inPeriod(certDate, start, end)) continue;
        totalCertificates++;
        final days = num.tryParse((cert['daysOfRest'] ?? cert['DaysOfRest'] ?? '0').toString())?.toDouble() ?? 0.0;
        certRestDays.add(days);
        final cid = (cert['cid'] ?? cert['CID'] ?? '').toString().trim().toUpperCase();
        if (cid.isNotEmpty) cidCounts[cid] = (cidCounts[cid] ?? 0) + 1;
      }

      // 13) Planos de Tratamento locais (tp_${p.id} ou fallback em treatmentItemsLocal)
      final pPlanMap = sheetsByKey['tp_${p.id}'];
      final pPlanUpdatedAt = sheetUpdatedAtByKey['tp_${p.id}'];
      int completedProcs = 0;
      bool hasTreatmentPlan = false;

      if (pPlanMap != null) {
        final planCreatedAt = _tryParseDate(pPlanMap['createdAt'] ?? pPlanMap['CreatedAt']) ?? pPlanUpdatedAt ?? now;
        if (_inPeriod(planCreatedAt, start, end)) {
          hasTreatmentPlan = true;
          totalPlans++;
          final rawStatus = (pPlanMap['status'] ?? pPlanMap['Status'] ?? 'draft').toString().toLowerCase();
          final rawItems = (pPlanMap['items'] is List) ? pPlanMap['items'] as List : const [];
          int activeItemsCount = 0;
          int doneItemsCount = 0;
          for (final rawItem in rawItems) {
            if (rawItem is! Map) continue;
            final name = (rawItem['procedureName'] ?? rawItem['ProcedureName'] ?? 'Não especificado').toString().trim();
            final st = (rawItem['status'] ?? rawItem['Status'] ?? 'pending').toString().toLowerCase();
            if (st != 'canceled' && st != 'cancelled') activeItemsCount++;
            if (st == 'completed') {
              completedProcs++;
              doneItemsCount++;
            }
            final lowName = name.toLowerCase();
            if (lowName.contains('exodontia') || lowName.contains('canal') || lowName.contains('endod')) {
              hasExtractionOrEndo = true;
            }
            scopedProcItems.add((
              name: name.isEmpty ? 'Não especificado' : name,
              status: st,
              completedAt: st == 'completed' ? (pPlanUpdatedAt ?? planCreatedAt) : null,
            ));
          }
          final isCompleted = rawStatus == 'completed' || (activeItemsCount > 0 && doneItemsCount == activeItemsCount);
          final isApproved = isCompleted ||
              rawStatus == 'approved' ||
              rawStatus == 'inprogress' ||
              rawStatus == 'active';
          if (isApproved) approvedPlans++;
          if (isCompleted) {
            completedPlans++;
            final endDt = pPlanUpdatedAt ?? now;
            final diffDays = endDt.difference(planCreatedAt).inHours / 24.0;
            if (diffDays >= 0) planCompletionDays.add(diffDays);
          }
        }
      } else {
        final pItems = treatmentItems.where((ti) => ti.planId == p.id || ti.planId.contains(p.id)).toList();
        if (pItems.isNotEmpty) {
          hasTreatmentPlan = true;
          totalPlans++;
          int activeCount = 0;
          int doneCount = 0;
          for (final ti in pItems) {
            final st = ti.status.toLowerCase();
            if (st != 'canceled' && st != 'cancelled') activeCount++;
            if (st == 'completed') {
              completedProcs++;
              doneCount++;
            }
            final lowName = ti.procedureName.toLowerCase();
            if (lowName.contains('exodontia') || lowName.contains('canal') || lowName.contains('endod')) {
              hasExtractionOrEndo = true;
            }
            scopedProcItems.add((
              name: ti.procedureName.trim().isEmpty ? 'Não especificado' : ti.procedureName.trim(),
              status: st,
              completedAt: st == 'completed' ? now : null,
            ));
          }
          if (activeCount > 0 && doneCount == activeCount) {
            approvedPlans++;
            completedPlans++;
          } else if (doneCount > 0) {
            approvedPlans++;
          }
        }
      }

      // 14) Agendamentos e Evoluções do paciente
      final pAppts = filteredAppts.where((a) => a.patientId == p.id).toList();
      final hasMissed = pAppts.any((a) {
        final st = a.status.toLowerCase();
        return st == 'noshow' || st == 'missed';
      });
      final pEvos = filteredEvos.where((e) => e.patientId == p.id).toList();
      final patientAttachments = attachmentsCountByPatient[p.id] ?? 0;
      final hasLgpd = p.lgpdConsent || (tcle != null && tcle['accepted'] == true);

      patientDataset.add({
        'code': 'P${idx.toString().padLeft(3, '0')}',
        'age': hasValidAge ? age : null,
        'ageGroup': hasValidAge ? _ageGroup(age) : 'Não informada',
        'gender': gender,
        'city': city,
        'cpod': pCpod,
        'hasHighCpod': pCpod >= 4,
        'hasCaries': hasCaries,
        'hasExtractionOrEndo': hasExtractionOrEndo,
        'hasComorbidity': hasComorb,
        'hasHypertension': hasHypertension,
        'hasDiabetes': hasDiabetes,
        'isSmoker': isSmoker,
        'usesAlcohol': usesAlcohol,
        'usesContinuousMedication': usesContinuousMedication,
        'hasStressSymptoms': hasStressSymptoms,
        'hasPoorHygiene': hasPoorHygiene,
        'hasCurrentPain': hasCurrentPain,
        'usesProsthesisOrAppliance': usesProsthesisOrAppliance,
        'hasAllergy': hasAllergy,
        'hasSugaryDiet': hasSugaryDiet,
        'hasDeleteriousHabit': hasDeleteriousHabit,
        'hasMalocclusion': hasMalocclusion,
        'ipvPercent': latestIpv != null ? double.parse(latestIpv.toStringAsFixed(1)) : null,
        'isgPercent': latestIsg != null ? double.parse(latestIsg.toStringAsFixed(1)) : null,
        'highIpv': latestIpv != null && latestIpv >= 20.0,
        'highIsg': latestIsg != null && latestIsg >= 10.0,
        'maxProbingDepthMm': patientMaxPd != null ? double.parse(patientMaxPd.toStringAsFixed(1)) : null,
        'hasPeriodontalPocket': hasPeriodontalPocket,
        'hasSeverePeriodontitis': hasSeverePeriodontitis,
        'hasToothMobility': hasToothMobility,
        'hasSuppuration': hasSuppuration,
        'hasFurcation': hasFurcation,
        'highDtmRisk': highDtmRisk,
        'hasExtraoralFindings': hasExtraoralFindings,
        'hasIntraoralFindings': hasIntraoralFindings,
        'hasOdontogramFindings': hasOdontogramFindings,
        'hasDentalAnomaly': hasDentalAnomaly,
        'hasMissedAppointment': hasMissed,
        'totalAppointments': pAppts.length,
        'completedProcedures': completedProcs,
        'bloodPressureReadings': patientBpReadings,
        'attachmentsCount': patientAttachments,
        'referralsCount': patientReferralsCount,
        'isFemale': gender == 'Feminino',
        'isChildOrTeen': hasValidAge && age < 18,
        'isElderly': hasValidAge && age >= 60,
        'hasAnamnese': anam != null,
        'hasOdontogram': odo != null || hasOdontogramFindings,
        'hasOclusal': oclusal != null,
        'hasExtraoral': extraoral != null,
        'hasIntraoral': intraoral != null,
        'hasPeriograma': periograma != null,
        'hasEndodontia': endodontia != null,
        'hasPpr': ppr != null,
        'hasDtm': dtm != null,
        'hasOdontopediatria': ped != null,
        'hasTreatmentPlan': hasTreatmentPlan,
        'hasEvolution': pEvos.isNotEmpty,
        'hasAttachments': patientAttachments > 0,
        'hasReferral': patientReferralsCount > 0,
        'hasLgpdConsent': hasLgpd,
      });
      idx++;
    }

    // Agenda / Gestão / Tempos Assistenciais reais do SQLite
    final statusBreakdown = <String, int>{};
    int missedAppts = 0;
    int cancelledAppts = 0;
    int completedAppts = 0;
    final byClinicMap = <String, List<AppointmentsLocalData>>{};
    final waitMinutes = <double>[];
    final delayMinutes = <double>[];
    final durationMinutes = <double>[];

    for (final a in filteredAppts) {
      statusBreakdown[a.status] = (statusBreakdown[a.status] ?? 0) + 1;
      final st = a.status.toLowerCase();
      if (st == 'noshow' || st == 'missed') missedAppts++;
      if (st == 'cancelled') cancelledAppts++;
      if (st == 'completed') completedAppts++;
      final cname = clinicNames[a.clinicId] ?? 'Clínica Geral';
      byClinicMap.putIfAbsent(cname, () => []).add(a);

      if (a.arrivalTime != null && a.actualStartTime != null) {
        final wMin = a.actualStartTime!.difference(a.arrivalTime!).inSeconds / 60.0;
        waitMinutes.add(wMin < 0 ? 0.0 : wMin);
      }
      if (a.actualStartTime != null) {
        delayMinutes.add(a.actualStartTime!.difference(a.startTime).inSeconds / 60.0);
      }
      if (a.actualStartTime != null && a.actualEndTime != null) {
        final dMin = a.actualEndTime!.difference(a.actualStartTime!).inSeconds / 60.0;
        durationMinutes.add(dMin < 0 ? 0.0 : dMin);
      }
    }

    final absenteeismByClinic = byClinicMap.entries.map((e) {
      final total = e.value.length;
      final missed = e.value.where((a) => a.status.toLowerCase() == 'noshow' || a.status.toLowerCase() == 'missed').length;
      final cancelled = e.value.where((a) => a.status.toLowerCase() == 'cancelled').length;
      final completed = e.value.where((a) => a.status.toLowerCase() == 'completed').length;
      return {
        'clinic': e.key,
        'total': total,
        'completed': completed,
        'missed': missed,
        'cancelled': cancelled,
        'absenteeismRate': _pct(missed, total),
      };
    }).toList()
      ..sort((a, b) => (b['total'] as int).compareTo(a['total'] as int));

    const weekdays = [
      (1, 'Seg'),
      (2, 'Ter'),
      (3, 'Qua'),
      (4, 'Qui'),
      (5, 'Sex'),
      (6, 'Sáb'),
      (7, 'Dom'),
    ];
    final absenteeismByWeekday = weekdays.map((w) {
      final list = filteredAppts.where((a) => a.startTime.toLocal().weekday == w.$1).toList();
      final missed = list.where((a) => a.status.toLowerCase() == 'noshow' || a.status.toLowerCase() == 'missed').length;
      return {'day': w.$2, 'total': list.length, 'missed': missed, 'rate': _pct(missed, list.length)};
    }).toList();

    const periods = [('Manhã (07h–12h)', 0, 12), ('Tarde (12h–18h)', 12, 18), ('Noite (18h+)', 18, 24)];
    final absenteeismByPeriod = periods.map((per) {
      final list = filteredAppts.where((a) => a.startTime.toLocal().hour >= per.$2 && a.startTime.toLocal().hour < per.$3).toList();
      final missed = list.where((a) => a.status.toLowerCase() == 'noshow' || a.status.toLowerCase() == 'missed').length;
      return {'period': per.$1, 'total': list.length, 'missed': missed, 'rate': _pct(missed, list.length)};
    }).toList();

    // Série mensal (6 meses) ancorada no fim do período filtrado (MED-09)
    final trendAnchor = (end ?? now).toLocal();
    final monthlyTrend = <Map<String, dynamic>>[];
    for (int i = 5; i >= 0; i--) {
      final mStart = DateTime(trendAnchor.year, trendAnchor.month - i, 1);
      final mEnd = DateTime(mStart.year, mStart.month + 1, 1);
      final mAppts = filteredAppts.where((a) => !a.startTime.isBefore(mStart) && a.startTime.isBefore(mEnd)).toList();
      final mEvos = filteredEvos.where((e) => !e.createdAt.isBefore(mStart) && e.createdAt.isBefore(mEnd)).length;
      final mCompletedProcs = scopedProcItems
          .where((it) => it.completedAt != null && !it.completedAt!.isBefore(mStart) && it.completedAt!.isBefore(mEnd))
          .length;
      monthlyTrend.add({
        'month': DateFormat('MM/yyyy').format(mStart),
        'appointments': mAppts.length,
        'completed': mAppts.where((a) => a.status.toLowerCase() == 'completed').length,
        'missed': mAppts.where((a) => a.status.toLowerCase() == 'noshow' || a.status.toLowerCase() == 'missed').length,
        'evolutions': mEvos,
        'proceduresCompleted': mCompletedProcs,
      });
    }

    // Produtividade
    final byStudent = <String, List<EvolutionsLocalData>>{};
    final byProf = <String, List<EvolutionsLocalData>>{};
    for (final e in filteredEvos) {
      final sn = (e.studentName ?? '').trim().isEmpty ? 'Não informado' : e.studentName!.trim();
      final pn = (e.professorName ?? '').trim().isEmpty ? 'Não informado' : e.professorName!.trim();
      byStudent.putIfAbsent(sn, () => []).add(e);
      byProf.putIfAbsent(pn, () => []).add(e);
    }

    final signedEvos = filteredEvos.where((e) => e.isSignedByProfessor).length;
    final signHours = filteredEvos
        .where((e) => e.isSignedByProfessor && e.signedAt != null)
        .map((e) => e.signedAt!.difference(e.createdAt).inMinutes / 60.0)
        .where((h) => h >= 0)
        .toList();

    final scopedCount = scopedPatients.length;
    final lgpdCount = patientDataset.where((r) => r['hasLgpdConsent'] == true).length;
    final patientsWithAttachments = attachmentsCountByPatient.values.where((v) => v > 0).length;

    // Procedimentos locais filtrados pelo escopo
    final procMap = <String, List<({String name, String status, DateTime? completedAt})>>{};
    for (final ti in scopedProcItems) {
      procMap.putIfAbsent(ti.name, () => []).add(ti);
    }
    final procBreakdown = procMap.entries
        .map((e) => {
              'procedure': e.key,
              'total': e.value.length,
              'completed': e.value.where((i) => i.status == 'completed').length,
              'inProgress': e.value.where((i) => i.status == 'inprogress').length,
              'pending': e.value.where((i) => i.status == 'pending').length,
              'cancelled': e.value.where((i) => i.status == 'canceled' || i.status == 'cancelled').length,
            })
        .toList()
      ..sort((a, b) => (b['total'] as int).compareTo(a['total'] as int));

    final topMeds = medCounts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final topCids = cidCounts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));
    final topTeeth = toothCounts.entries.toList()..sort((a, b) => b.value.compareTo(a.value));

    final auditCutoff30d = now.subtract(const Duration(days: 30));
    final auditActionCounts = <String, int>{};
    for (final log in periodAuditLogs) {
      final act = log.action.trim().isEmpty ? 'Alteração' : log.action.trim();
      auditActionCounts[act] = (auditActionCounts[act] ?? 0) + 1;
    }
    final topEditorsLocal = auditActionCounts.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    Map<String, int> topMap(Map<String, int> m, [int limit = 15]) {
      final sorted = m.entries.where((e) => e.value > 0).toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      return {for (final e in sorted.take(limit)) e.key: e.value};
    }

    final odontogramEvaluated = patientDataset.where((r) => r['hasOdontogram'] == true).length;

    final payload = <String, dynamic>{
      'generatedAt': DateTime.now().toIso8601String(),
      'source': 'local_sqlite',
      'epidemiological': {
        'totalPatients': scopedCount,
        'averageAge': _round1(StatisticalEngine.mean(ages)),
        'medianAge': _round1(StatisticalEngine.median(ages)),
        'stdDevAge': _round1(StatisticalEngine.stdDev(ages)),
        'ageGroups': ageGroups,
        'genderDistribution': genderDist,
        'cityDistribution': topMap(cityDist, 10),
        'odontogram': {
          'evaluatedPatients': odontogramEvaluated,
          'cpodMean': _round1(StatisticalEngine.mean(cpodValues)),
          'cpodMedian': _round1(StatisticalEngine.median(cpodValues)),
          'conditions': conditionCounts,
          'additionalFindings': topMap(odontogramAdditionalFindings),
          'topAffectedTeeth': topTeeth.take(10).map((e) => {'tooth': e.key, 'count': e.value}).toList(),
        },
        'comorbidities': topMap(comorbidities, 30),
        'occlusalFindings': topMap(occlusalFindings),
        'bloodPressureReadingsTotal': totalBloodPressureReadings,
        'bloodPressureStats': {
          'totalReadings': totalBloodPressureReadings,
          'evaluatedPatients': bpEvaluatedPatients,
          'avgSystolic': _round1(StatisticalEngine.mean(bpSystolicValues)),
          'avgDiastolic': _round1(StatisticalEngine.mean(bpDiastolicValues)),
          'avgPulse': _round1(StatisticalEngine.mean(bpPulseValues)),
          'normalReadings': bpNormalReadings,
          'elevatedReadings': bpElevatedReadings,
          'hypertensivePatients': bpHypertensivePatients,
        },
        'anamneseProfile': {
          'usesContinuousMedication': anamUsesContMed,
          'usesNonContinuousMedication': anamUsesNonContMed,
          'underMedicalTreatment': anamUnderMedTreat,
          'hasStressSymptoms': anamStressPatients,
          'hasCurrentPain': anamPainPatients,
          'avgPainIntensity': _round1(StatisticalEngine.mean(anamPainIntensities)),
          'painTypes': topMap(anamPainTypes),
          'dryMouthOrBurning': anamDryMouthPatients,
          'dentalGingivalFindings': topMap(anamDentalGingival),
          'plaqueRetentionFactors': topMap(anamPlaqueRetention),
          'oralHygiene': topMap(anamOralHygiene),
          'applianceOrProsthesis': topMap(anamApplianceProsthesis),
          'stressSymptoms': topMap(anamStressSymptoms),
        },
        'extraoralFindings': topMap(extraoralFindings),
        'intraoral': {
          'evaluatedPatients': intraoralEvaluatedPatients,
          'softTissue': topMap(intraoralSoftTissue),
          'dental': topMap(intraoralDental),
          'avgPocketDepthMm': _round1(StatisticalEngine.mean(intraoralPocketDepths)),
        },
        'periodontal': {
          'evaluatedPatients': perioEvaluatedPatients,
          'examTypes': topMap(perioExamTypes),
          'avgProbingDepthMm': _round1(StatisticalEngine.mean(perioProbingDepths)),
          'avgMaxProbingDepthMm': _round1(StatisticalEngine.mean(perioMaxProbingDepths)),
          'avgRecessionMm': _round1(StatisticalEngine.mean(perioRecessions)),
          'avgClinicalAttachmentLossMm': _round1(StatisticalEngine.mean(perioNicValues)),
          'patientsWithPockets4mm': perioPockets4mm,
          'patientsWithPockets6mm': perioPockets6mm,
          'patientsWithSuppuration': perioSuppurationPatients,
          'patientsWithMobility': perioMobilityPatients,
          'mobilityBreakdown': topMap(perioMobilityBreakdown),
          'patientsWithFurcation': perioFurcationPatients,
          'furcationBreakdown': topMap(perioFurcationBreakdown),
        },
        'endodontia': {
          'evaluatedPatients': endoEvaluatedPatients,
          'pulparDiagnoses': topMap(endoPulpar),
          'periapicalDiagnoses': topMap(endoPeriapical),
          'indicatedTreatments': topMap(endoIndicated),
          'radiographicFindings': topMap(endoRadiographic),
          'vitalityTests': topMap(endoVitality),
          'totalCanalsTreated': endoTotalCanals,
          'totalInterventions': endoTotalInterventions,
        },
        'ppr': {
          'evaluatedPatients': pprEvaluatedPatients,
          'kennedyClasses': topMap(pprKennedy),
          'arches': topMap(pprArches),
          'preparations': topMap(pprPreparations),
          'totalDirectRetainers': pprDirectRetainers,
          'totalIndirectRetainers': pprIndirectRetainers,
          'totalGuidePlanes': pprGuidePlanes,
        },
        'dtmRisks': dtmRisks,
        'dtmDetails': {
          'evaluatedPatients': dtmEvaluatedPatients,
          'totalTreatments': dtmTotalTreatments,
          'patientsWithTreatment': dtmPatientsWithTreatment,
          'topTreatments': topMap(dtmTopTreatments, 10),
          'patientsWithShadeRecord': dtmPatientsWithShade,
          'patientsWithWhitening': dtmPatientsWithWhitening,
        },
        'pediatric': {
          'evaluatedSheets': uniquePedOrPeriPatients,
          'odontopediatriaPatients': sheetCounts['odontopediatria'] ?? 0,
          'periogramaPatients': sheetCounts['periograma'] ?? 0,
          'ipvMean': _round1(StatisticalEngine.mean(ipvValues)),
          'ipvMedian': _round1(StatisticalEngine.median(ipvValues)),
          'isgMean': _round1(StatisticalEngine.mean(isgValues)),
          'isgMedian': _round1(StatisticalEngine.median(isgValues)),
          'angleOcclusion': angleOcclusion,
          'facialProfile': facialProfile,
          'cariesProfile': cariesProfile,
          'radiographicFindings': topMap(pedRxFindings),
          'dentalAnomalies': topMap(pedAnomalies),
          'invasiveProcedures': topMap(pedInvasiveProcs),
          'prePostNatalAndHygiene': topMap(pedPrePostHygiene),
          'behaviorProfile': topMap(pedBehavior),
          'motherEducation': topMap(pedMotherEdu),
          'dentitionClassification': topMap(pedDentitionClass),
        },
        'sheetCounts': sheetCounts,
      },
      'longitudinal': {
        'ipvEvolution': {'pairedPatients': 0, 'meanV1': 0.0, 'meanLatest': 0.0, 'delta': 0.0},
        'isgEvolution': {'pairedPatients': 0, 'meanV1': 0.0, 'meanLatest': 0.0, 'delta': 0.0},
        'treatmentPlans': {
          'totalPlans': totalPlans,
          'approvedPlans': approvedPlans,
          'completedPlans': completedPlans,
          'completionRate': _pct(completedPlans, totalPlans),
          'avgDaysToComplete': _round1(StatisticalEngine.mean(planCompletionDays)),
          'procedures': procBreakdown.take(15).toList(),
        },
        'prescriptionsAndCertificates': {
          'totalPrescriptions': totalPrescriptions,
          'topMedications': topMeds.take(10).map((e) => {'name': e.key, 'count': e.value}).toList(),
          'totalCertificates': totalCertificates,
          'avgRestDays': _round1(StatisticalEngine.mean(certRestDays)),
          'topCids': topCids.take(10).map((e) => {'cid': e.key, 'count': e.value}).toList(),
        },
        'monthlyTrend': monthlyTrend,
      },
      'management': {
        'totalAppointments': filteredAppts.length,
        'completedAppointments': completedAppts,
        'missedAppointments': missedAppts,
        'cancelledAppointments': cancelledAppts,
        'absenteeismRate': _pct(missedAppts, filteredAppts.length),
        'completionRate': _pct(completedAppts, filteredAppts.length),
        'statusBreakdown': statusBreakdown,
        'absenteeismByClinic': absenteeismByClinic,
        'absenteeismByWeekday': absenteeismByWeekday,
        'absenteeismByPeriod': absenteeismByPeriod,
        'timing': {
          'avgWaitMinutes': _round1(StatisticalEngine.mean(waitMinutes)),
          'avgDelayMinutes': _round1(StatisticalEngine.mean(delayMinutes)),
          'avgDurationMinutes': _round1(StatisticalEngine.mean(durationMinutes)),
          'samples': durationMinutes.length,
        },
        'productivityByStudent': !canSeeSensitive
            ? <Map<String, dynamic>>[]
            : (byStudent.entries
                .map((e) => {
                      'name': e.key,
                      'evolutions': e.value.length,
                      'signed': e.value.where((x) => x.isSignedByProfessor).length,
                    })
                .toList()
              ..sort((a, b) => (b['evolutions'] as int).compareTo(a['evolutions'] as int))),
        'productivityByProfessor': !canSeeSensitive
            ? <Map<String, dynamic>>[]
            : (byProf.entries
                .map((e) => {
                      'name': e.key,
                      'evolutions': e.value.length,
                      'signed': e.value.where((x) => x.isSignedByProfessor).length,
                    })
                .toList()
              ..sort((a, b) => (b['evolutions'] as int).compareTo(a['evolutions'] as int))),
        'waitList': {
          'total': filteredWaitList.length,
          'pending': filteredWaitList.length,
          'resolved': 0,
          'avgWaitDays': filteredWaitList.isEmpty
              ? 0.0
              : _round1(StatisticalEngine.mean(
                  filteredWaitList.map((w) => now.difference(w.createdAt).inHours / 24.0).toList(),
                )),
        },
        'referrals': {
          'totalReferrals': totalReferrals,
          'patientsReferred': patientsReferred,
          'byDestination': topMap(referralsByDestination, 10),
          'byOrigin': topMap(referralsByOrigin, 10),
          'bySpecialty': topMap(referralsBySpecialty, 10),
          'byPriority': topMap(referralsByPriority, 10),
        },
      },
      'quality': {
        'completeness': {
          'anamnese': {'count': sheetCounts['anamnese'], 'percent': _pct(sheetCounts['anamnese']!, scopedCount)},
          'odontograma': {'count': odontogramEvaluated, 'percent': _pct(odontogramEvaluated, scopedCount)},
          'planoTratamento': {
            'count': patientDataset.where((r) => r['hasTreatmentPlan'] == true).length,
            'percent': _pct(patientDataset.where((r) => r['hasTreatmentPlan'] == true).length, scopedCount),
          },
          'evolucao': {
            'count': patientDataset.where((r) => r['hasEvolution'] == true).length,
            'percent': _pct(patientDataset.where((r) => r['hasEvolution'] == true).length, scopedCount),
          },
          'tcleLgpd': {'count': lgpdCount, 'percent': _pct(lgpdCount, scopedCount)},
          'extraoral': {'count': sheetCounts['extraoral'], 'percent': _pct(sheetCounts['extraoral']!, scopedCount)},
          'intraoral': {'count': sheetCounts['intraoral'], 'percent': _pct(sheetCounts['intraoral']!, scopedCount)},
          'oclusal': {'count': sheetCounts['oclusal'], 'percent': _pct(sheetCounts['oclusal']!, scopedCount)},
          'periograma': {'count': sheetCounts['periograma'], 'percent': _pct(sheetCounts['periograma']!, scopedCount)},
          'endodontia': {'count': sheetCounts['endodontia'], 'percent': _pct(sheetCounts['endodontia']!, scopedCount)},
          'ppr': {'count': sheetCounts['ppr'], 'percent': _pct(sheetCounts['ppr']!, scopedCount)},
          'dtm': {'count': sheetCounts['dtm'], 'percent': _pct(sheetCounts['dtm']!, scopedCount)},
          'odontopediatria': {
            'count': sheetCounts['odontopediatria'],
            'percent': _pct(sheetCounts['odontopediatria']!, scopedCount),
          },
          'anexos': {'count': patientsWithAttachments, 'percent': _pct(patientsWithAttachments, scopedCount)},
          'encaminhamentos': {'count': patientsReferred, 'percent': _pct(patientsReferred, scopedCount)},
        },
        'governance': {
          'totalEvolutions': filteredEvos.length,
          'signedEvolutions': signedEvos,
          'pendingSignatures': filteredEvos.length - signedEvos,
          'signedRate': _pct(signedEvos, filteredEvos.length),
          'avgHoursToSign': _round1(StatisticalEngine.mean(signHours)),
        },
        'lgpd': {
          'adherentPatients': lgpdCount,
          'totalPatients': scopedCount,
          'adherenceRate': _pct(lgpdCount, scopedCount),
        },
        'attachments': {
          'totalFiles': scopedAttachments.length,
          'patientsWithFiles': patientsWithAttachments,
          'avgPerPatient': patientsWithAttachments > 0
              ? _round1(scopedAttachments.length / patientsWithAttachments)
              : 0.0,
          'byType': topMap(attachmentsByType, 10),
        },
        'audit': {
          'totalChangeLogs': canSeeSensitive ? periodAuditLogs.length : 0,
          'patientsWithChanges': canSeeSensitive
              ? periodAuditLogs.map((l) => l.resourceId).toSet().length
              : 0,
          'recentChanges30d': canSeeSensitive
              ? periodAuditLogs.where((l) => !l.timestamp.isBefore(auditCutoff30d)).length
              : 0,
          'topEditors': canSeeSensitive
              ? topEditorsLocal.take(10).map((e) => {'name': e.key, 'changes': e.value}).toList()
              : <Map<String, dynamic>>[],
        },
      },
      'patientDataset': canSeeSensitive ? patientDataset : <Map<String, dynamic>>[],
    };

    if (!canSeeSensitive && scopedCount > 0 && scopedCount < 5) {
      payload['kAnonymitySuppressed'] = true;
      payload['kAnonymityThreshold'] = 5;
      payload['epidemiological'] = <String, dynamic>{
        'totalPatients': scopedCount,
      };
      payload['longitudinal'] = <String, dynamic>{};
      payload['management'] = <String, dynamic>{
        'totalAppointments': filteredAppts.length,
        'completedAppointments': completedAppts,
        'missedAppointments': missedAppts,
        'cancelledAppointments': cancelledAppts,
        'absenteeismRate': _pct(missedAppts, filteredAppts.length),
        'completionRate': _pct(completedAppts, filteredAppts.length),
        'productivityByStudent': <Map<String, dynamic>>[],
        'productivityByProfessor': <Map<String, dynamic>>[],
      };
      payload['quality'] = <String, dynamic>{
        'completeness': <String, dynamic>{},
        'lgpd': <String, dynamic>{
          'totalPatients': scopedCount,
        },
        'audit': <String, dynamic>{
          'totalChangeLogs': 0,
          'patientsWithChanges': 0,
          'recentChanges30d': 0,
          'topEditors': <Map<String, dynamic>>[],
        },
      };
    }

    return payload;
  }

  static bool _isTruthy(dynamic value) {
    if (value is bool) return value;
    if (value is String) {
      final norm = value.trim().toLowerCase();
      return norm == 'true' || norm == 'sim' || norm == '1';
    }
    return false;
  }

  static bool _isPositiveTestResult(String? raw) {
    final norm = (raw ?? '').trim().toLowerCase();
    if (norm.isEmpty) return false;
    if (norm.contains('negativ') ||
        norm.contains('não reag') ||
        norm.contains('nao reag') ||
        norm == 'não' ||
        norm == 'nao') {
      return false;
    }
    return norm.contains('positiv') ||
        norm.contains('reagent') ||
        norm.contains('+') ||
        norm == 'sim';
  }

  static ({double? systolic, double? diastolic}) _tryParseBloodPressure(String? raw) {
    if (raw == null || raw.trim().isEmpty) return (systolic: null, diastolic: null);
    final match = RegExp(r'(\d{1,3})\s*[/xX\-]\s*(\d{1,3})').firstMatch(raw);
    if (match == null) return (systolic: null, diastolic: null);
    var sys = double.tryParse(match.group(1)!);
    var dia = double.tryParse(match.group(2)!);
    if (sys == null || dia == null) return (systolic: null, diastolic: null);
    if (sys >= 5 && sys <= 30 && dia >= 3 && dia <= 20) {
      sys *= 10;
      dia *= 10;
    }
    if (sys >= 50 && sys <= 300 && dia >= 30 && dia <= 200) {
      return (systolic: sys, diastolic: dia);
    }
    return (systolic: null, diastolic: null);
  }

  static double? _tryParseFirstDouble(dynamic raw) {
    if (raw == null) return null;
    if (raw is num) return raw.toDouble();
    final match = RegExp(r'\d+(?:[.,]\d+)?').firstMatch(raw.toString());
    if (match == null) return null;
    return double.tryParse(match.group(0)!.replaceAll(',', '.'));
  }

  static void _recordUniqueComorb(
    Set<String> patientSet,
    Map<String, int> comorbidities,
    String label,
  ) {
    final norm = label.trim().toLowerCase();
    if (norm.isEmpty) return;
    if (patientSet.add(norm)) {
      comorbidities[label.trim()] = (comorbidities[label.trim()] ?? 0) + 1;
    }
  }

  static ({
    bool hasComorbidity,
    bool hasHypertension,
    bool hasDiabetes,
    bool isSmoker,
    bool usesAlcohol,
    bool usesContinuousMedication,
    bool usesNonContinuousMedication,
    bool underMedicalTreatment,
    bool hasStressSymptoms,
    bool hasPoorHygiene,
    bool hasCurrentPain,
    bool hasDryMouth,
    bool usesProsthesisOrAppliance,
    bool hasAllergy,
    bool hasDeleteriousHabit,
    bool hasToothMobility,
    int bloodPressureReadings,
    int normalBpReadings,
    int elevatedBpReadings,
  }) _parseAnamnese(
    Map<String, dynamic> anam,
    Set<String> patientComorbSet,
    Map<String, int> comorbidities,
    List<double> bpSystolicValues,
    List<double> bpDiastolicValues,
    List<double> bpPulseValues,
    List<double> painIntensities,
    Map<String, int> painTypes,
    Map<String, int> dentalGingivalFindings,
    Map<String, int> plaqueRetentionFactors,
    Map<String, int> oralHygieneCounts,
    Map<String, int> applianceProsthesisCounts,
    Map<String, int> stressSymptomsCounts,
  ) {
    bool hasComorb = false;
    bool hasHypertension = false;
    bool hasDiabetes = false;
    bool isSmoker = false;
    bool usesAlcohol = false;
    bool usesContMed = false;
    bool usesNonContMed = false;
    bool underMedTreat = false;
    bool hasStress = false;
    bool hasPoorHygiene = false;
    bool hasPain = false;
    bool hasDryMouth = false;
    bool usesProsthesisOrApp = false;
    bool hasAllergy = false;
    bool hasHabit = false;
    bool hasMobility = false;
    int bpReadings = 0;
    int normalBp = 0;
    int elevatedBp = 0;

    void record(String label, {bool isAllergy = false}) {
      _recordUniqueComorb(patientComorbSet, comorbidities, label);
      if (isAllergy) {
        hasAllergy = true;
      } else {
        hasComorb = true;
      }
    }

    if (anam['tratamentoMedico'] is Map && _isTruthy((anam['tratamentoMedico'] as Map)['sim'])) {
      underMedTreat = true;
    }
    if (_isTruthy(anam['usaMedicamentos']) ||
        (anam['medicamentosAtuais']?.toString().trim().isNotEmpty ?? false)) {
      usesContMed = true;
    }
    if (anam['medicamentosNaoContinuos']?.toString().trim().isNotEmpty ?? false) {
      usesNonContMed = true;
    }

    if (anam['sistemico'] is Map) {
      final sis = Map<String, dynamic>.from(anam['sistemico'] as Map);
      bool check(String k, String label, {bool isAllergy = false}) {
        final n = sis[k];
        if (n is Map && _isTruthy(n['sim'])) {
          record(label, isAllergy: isAllergy);
          return true;
        }
        return false;
      }

      check('cardiacos', 'Problemas Cardíacos');
      check('marcapassoValvula', 'Marca-passo / Válvula Cardíaca');
      check('febreReumatica', 'Febre Reumática');
      if (check('diabetes', 'Diabetes')) hasDiabetes = true;
      check('alergia', 'Alergias', isAllergy: true);
      check('problemasAnestesicos', 'Problemas com Anestésicos', isAllergy: true);
      check('digestivos', 'Problemas Digestivos');
      check('figado', 'Problemas Hepáticos');
      check('renais', 'Problemas Renais');
      check('respiratorios', 'Distúrbios Respiratórios');
      check('sinusite', 'Sinusite');
      check('neurologicos', 'Problemas Neurológicos');
      check('coagulacao', 'Distúrbios de Coagulação');
      check('hemorragia', 'História de Hemorragia');
      check('cirurgias', 'Cirurgias / Enfermidade Grave');
      check('osteoporose', 'Osteoporose');
      check('doencaVenerea', 'Doença Venérea (IST)');
      check('tuberculoseHanseniase', 'Tuberculose / Hanseníase');

      final inf = sis['inflamatorias'];
      if (inf is Map) {
        if (_isTruthy(inf['sim']) ||
            _isTruthy(inf['reumatismo']) ||
            _isTruthy(inf['artriteReumatoide']) ||
            (inf['qual']?.toString().trim().isNotEmpty ?? false)) {
          record('Enfermidades Inflamatórias');
        }
      }

      final grav = sis['gravidez'];
      if (grav is Map) {
        if (_isTruthy(grav['sim'])) record('Gestante');
        if (_isTruthy(grav['amamentando'])) record('Amamentando');
      }

      final hep = sis['hepatite'];
      if (hep is Map &&
          (_isTruthy(hep['sim']) || _isPositiveTestResult(hep['resultado']?.toString()))) {
        record('Hepatite');
      }

      final hiv = sis['hiv'];
      if (hiv is Map &&
          (_isTruthy(hiv['sim']) || _isPositiveTestResult(hiv['resultado']?.toString()))) {
        record('HIV / AIDS');
      }

      // Pressão Arterial: evita falso positivo quando aferição é normal e hipertensão = Não
      final pr = sis['pressao'];
      if (pr is Map) {
        final sim = _isTruthy(pr['sim']);
        final usaMeds = _isTruthy(pr['usaMeds']);
        final qualStr = (pr['qual'] ?? '').toString().trim();
        final pulsoStr = (pr['pulso'] ?? '').toString().trim();
        final tipo = (pr['tipoPressao'] ?? '').toString().trim();
        final tipoLow = tipo.toLowerCase();
        final tipoAlta = tipoLow.contains('alta') || tipoLow.contains('hipert');
        final tipoBaixa = tipoLow.contains('baixa') || tipoLow.contains('hipot');
        final tipoAlterado = tipo.isNotEmpty && tipoLow != 'normal';

        bool hasElevatedReading = false;
        bool hasLowReading = false;
        int count = 0;

        void inspectReading(String? bpRaw, String? pulseRaw) {
          final hasAny = (bpRaw?.trim().isNotEmpty ?? false) || (pulseRaw?.trim().isNotEmpty ?? false);
          if (!hasAny) return;
          count++;

          final parsed = _tryParseBloodPressure(bpRaw);
          if (parsed.systolic != null && parsed.diastolic != null) {
            bpSystolicValues.add(parsed.systolic!);
            bpDiastolicValues.add(parsed.diastolic!);
            if (parsed.systolic! >= 140 || parsed.diastolic! >= 90) {
              hasElevatedReading = true;
              elevatedBp++;
            } else if (parsed.systolic! < 90 || parsed.diastolic! < 60) {
              hasLowReading = true;
            } else {
              normalBp++;
            }
          }

          final pulse = _tryParseFirstDouble(pulseRaw);
          if (pulse != null && pulse >= 30 && pulse <= 250) {
            bpPulseValues.add(pulse);
          }
        }

        if (pr['afericoes'] is List && (pr['afericoes'] as List).isNotEmpty) {
          for (final item in pr['afericoes'] as List) {
            if (item is! Map) continue;
            final bpVal = (item['qual']?.toString().trim().isNotEmpty ?? false)
                ? item['qual'].toString()
                : item['pressure']?.toString();
            final pVal = item['pulso']?.toString();
            inspectReading(bpVal, pVal);
          }
        } else if (qualStr.isNotEmpty || pulsoStr.isNotEmpty) {
          inspectReading(qualStr, pulsoStr);
        }
        bpReadings += count;

        if (sim || usaMeds || tipoAlta || (tipoAlterado && !tipoBaixa) || hasElevatedReading) {
          record('Hipertensão / Pressão Arterial');
          hasHypertension = true;
        } else if (tipoBaixa || hasLowReading) {
          record('Hipotensão Arterial');
        }
      }
    }

    if (anam['radiacaoQuimio'] is Map && _isTruthy((anam['radiacaoQuimio'] as Map)['sim'])) {
      record('Radiação / Quimioterapia');
    }
    if (anam['tratamentoPsiquiatrico'] is Map &&
        _isTruthy((anam['tratamentoPsiquiatrico'] as Map)['sim'])) {
      record('Tratamento Psiquiátrico');
    }
    if (anam['substanciasControladas'] is Map &&
        _isTruthy((anam['substanciasControladas'] as Map)['sim'])) {
      record('Substâncias Controladas');
    }
    if (anam['clinica2Comorbidades'] is List) {
      for (final item in anam['clinica2Comorbidades'] as List) {
        final label = (item ?? '').toString().trim();
        if (label.isNotEmpty) record(label);
      }
    }
    if (anam['cefaleiaEnxaqueca'] is Map) {
      final cef = anam['cefaleiaEnxaqueca'] as Map;
      if (_isTruthy(cef['cefaleiaSim'])) record('Cefaleia');
      if (_isTruthy(cef['tratamentoEnxaqueca'])) record('Enxaqueca');
    }
    if (anam['tabagismo'] is Map) {
      final tab = anam['tabagismo'] as Map;
      if (_isTruthy(tab['fumante'])) {
        _recordUniqueComorb(patientComorbSet, comorbidities, 'Tabagismo (Fumante)');
        isSmoker = true;
        hasHabit = true;
      }
      if (_isTruthy(tab['exFumante'])) {
        _recordUniqueComorb(patientComorbSet, comorbidities, 'Ex-fumante');
      }
    }
    if (anam['alcool'] is Map && _isTruthy((anam['alcool'] as Map)['sim'])) {
      _recordUniqueComorb(patientComorbSet, comorbidities, 'Etilismo / Álcool');
      usesAlcohol = true;
      hasHabit = true;
    }
    if (anam['drogas'] is Map && _isTruthy((anam['drogas'] as Map)['sim'])) {
      _recordUniqueComorb(patientComorbSet, comorbidities, 'Uso de Drogas');
      hasHabit = true;
    }

    // Estresse
    if (anam['estresse'] is Map) {
      final est = anam['estresse'] as Map;
      if (est['sintomas'] is List) {
        for (final item in est['sintomas'] as List) {
          final lbl = (item ?? '').toString().trim();
          if (lbl.isNotEmpty) {
            stressSymptomsCounts[lbl] = (stressSymptomsCounts[lbl] ?? 0) + 1;
            hasStress = true;
          }
        }
      }
      if (est['desordemQual']?.toString().trim().isNotEmpty ?? false) hasStress = true;
    }

    if (anam['sintomasBocaSecaArdor'] is Map &&
        _isTruthy((anam['sintomasBocaSecaArdor'] as Map)['sim'])) {
      hasDryMouth = true;
    }

    // História Dental / Gengival
    if (anam['dentalGengival'] is Map) {
      final dg = anam['dentalGengival'] as Map;
      const dgMap = {
        'doencaGengival': 'Doença gengival',
        'tratamentoGengival': 'Tratamento gengival prévio',
        'sangraFacil': 'Sangramento gengival fácil',
        'mobilidade': 'Mobilidade dentária relatada',
        'dentesDoem': 'Dor nos dentes',
        'halitose': 'Halitose',
        'alimentosPrendem': 'Impactação alimentar',
      };
      dgMap.forEach((k, label) {
        if (_isTruthy(dg[k])) {
          dentalGingivalFindings[label] = (dentalGingivalFindings[label] ?? 0) + 1;
          if (k == 'mobilidade') hasMobility = true;
        }
      });
    }

    // Fatores Retentivos de Placa
    if (anam['fatoresRetentivosPlaca'] is List) {
      for (final item in anam['fatoresRetentivosPlaca'] as List) {
        final lbl = (item ?? '').toString().trim();
        if (lbl.isNotEmpty) {
          plaqueRetentionFactors[lbl] = (plaqueRetentionFactors[lbl] ?? 0) + 1;
        }
      }
    }

    // Hábitos Bucais
    if (anam['habitosBucais'] is Map) {
      final hb = anam['habitosBucais'] as Map;
      if (_isTruthy(hb['respiradorBucal'])) {
        _recordUniqueComorb(patientComorbSet, comorbidities, 'Respiração Bucal');
        hasHabit = true;
      }
      for (final k in const [
        'bruxismo',
        'apertaDia',
        'apertaNoite',
        'roerUnhas',
        'chuparDedo',
        'morderObjetos',
      ]) {
        if (_isTruthy(hb[k])) hasHabit = true;
      }
    }

    // Aparelho / Prótese
    if (anam['aparelhoProtese'] is Map) {
      final ap = anam['aparelhoProtese'] as Map;
      if (_isTruthy(ap['aparelhoSim'])) {
        applianceProsthesisCounts['Usa aparelho ortodôntico'] =
            (applianceProsthesisCounts['Usa aparelho ortodôntico'] ?? 0) + 1;
        usesProsthesisOrApp = true;
      }
      if (_isTruthy(ap['aparelhoJaUsou'])) {
        applianceProsthesisCounts['Já usou aparelho ortodôntico'] =
            (applianceProsthesisCounts['Já usou aparelho ortodôntico'] ?? 0) + 1;
      }
      if (_isTruthy(ap['usaProtese'])) {
        applianceProsthesisCounts['Usa prótese dentária'] =
            (applianceProsthesisCounts['Usa prótese dentária'] ?? 0) + 1;
        usesProsthesisOrApp = true;
      }
    }

    // Higiene Bucal / Controle de Placa
    if (anam['higiene'] is Map) {
      final hig = anam['higiene'] as Map;
      final cond4 = (hig['condicaoClinica4'] ?? '').toString().trim();
      if (cond4.isNotEmpty) {
        final lbl = 'Condição: $cond4';
        oralHygieneCounts[lbl] = (oralHygieneCounts[lbl] ?? 0) + 1;
        if (cond4.toLowerCase() == 'deficiente') hasPoorHygiene = true;
      }
      final adeq = (hig['consideraAdequada'] ?? '').toString().trim().toLowerCase();
      if (adeq == 'não' || adeq == 'nao') {
        oralHygieneCounts['Higiene inadequada (autorrelato)'] =
            (oralHygieneCounts['Higiene inadequada (autorrelato)'] ?? 0) + 1;
        hasPoorHygiene = true;
      } else if (adeq == 'sim') {
        oralHygieneCounts['Higiene adequada (autorrelato)'] =
            (oralHygieneCounts['Higiene adequada (autorrelato)'] ?? 0) + 1;
      }
      if (_isTruthy(hig['usaFio'])) {
        oralHygieneCounts['Usa fio dental'] = (oralHygieneCounts['Usa fio dental'] ?? 0) + 1;
      }
      if (_isTruthy(hig['usaBochecho'])) {
        oralHygieneCounts['Usa enxaguante / bochecho'] =
            (oralHygieneCounts['Usa enxaguante / bochecho'] ?? 0) + 1;
      }
    }

    // Avaliação da Dor
    final dorStatus = (anam['dor'] ?? '').toString().trim().toLowerCase();
    final painScale = _tryParseFirstDouble(anam['dorIntensidadeEscala']);
    bool hasPainTypes = false;
    if (anam['dorTipos'] is List) {
      for (final item in anam['dorTipos'] as List) {
        final lbl = (item ?? '').toString().trim();
        if (lbl.isNotEmpty) {
          painTypes[lbl] = (painTypes[lbl] ?? 0) + 1;
          hasPainTypes = true;
        }
      }
    }
    if (painScale != null && painScale >= 1 && painScale <= 10) {
      painIntensities.add(painScale);
    }
    if (dorStatus == 'presente' || dorStatus == 'sim' || (painScale != null && painScale > 0) || hasPainTypes) {
      hasPain = true;
    }

    return (
      hasComorbidity: hasComorb,
      hasHypertension: hasHypertension,
      hasDiabetes: hasDiabetes,
      isSmoker: isSmoker,
      usesAlcohol: usesAlcohol,
      usesContinuousMedication: usesContMed,
      usesNonContinuousMedication: usesNonContMed,
      underMedicalTreatment: underMedTreat,
      hasStressSymptoms: hasStress,
      hasPoorHygiene: hasPoorHygiene,
      hasCurrentPain: hasPain,
      hasDryMouth: hasDryMouth,
      usesProsthesisOrAppliance: usesProsthesisOrApp,
      hasAllergy: hasAllergy,
      hasDeleteriousHabit: hasHabit,
      hasToothMobility: hasMobility,
      bloodPressureReadings: bpReadings,
      normalBpReadings: normalBp,
      elevatedBpReadings: elevatedBp,
    );
  }

  static bool _parseExameExtraoral(Map<String, dynamic> data, Map<String, int> findings) {
    bool any = false;
    data.forEach((k, v) {
      if (_isTruthy(v)) {
        final lbl = k.trim();
        if (lbl.isNotEmpty) {
          findings[lbl] = (findings[lbl] ?? 0) + 1;
          any = true;
        }
      }
    });
    return any;
  }

  static ({
    bool hasAnyFinding,
    bool hasCaries,
    bool hasPulpExposure,
    bool hasPocket4mm,
    bool hasMobility,
    bool hasMalocclusion,
    double? pocketDepthMm,
  }) _parseExameIntraoral(
    Map<String, dynamic> data,
    Map<String, int> softTissueCounts,
    Map<String, int> dentalCounts,
    List<double> pocketDepths,
  ) {
    bool any = false;
    bool hasCaries = false;
    bool hasPulp = false;
    bool hasPocket4mm = false;
    bool hasMob = false;
    bool hasMalocc = false;
    double? depthMm;

    if (data['moles'] is Map) {
      (data['moles'] as Map).forEach((k, v) {
        if (!_isTruthy(v)) return;
        final lbl = k.toString().trim();
        if (lbl.isEmpty) return;
        softTissueCounts[lbl] = (softTissueCounts[lbl] ?? 0) + 1;
        any = true;
        if (lbl.toLowerCase().contains('bolsa')) hasPocket4mm = true;
      });
    }

    final depth = _tryParseFirstDouble(data['profundidade']);
    if (depth != null && depth > 0 && depth <= 25) {
      pocketDepths.add(depth);
      depthMm = depth;
      if (depth >= 4) {
        hasPocket4mm = true;
        any = true;
      }
    }

    if (data['dentais'] is Map) {
      (data['dentais'] as Map).forEach((k, v) {
        if (!_isTruthy(v)) return;
        final lbl = k.toString().trim();
        if (lbl.isEmpty) return;
        dentalCounts[lbl] = (dentalCounts[lbl] ?? 0) + 1;
        any = true;
        final low = lbl.toLowerCase();
        if (low.contains('cárie') || low.contains('carie')) hasCaries = true;
        if (low.contains('exposição pulpar') || low.contains('exposicao pulpar')) hasPulp = true;
        if (low.contains('mobilidade')) hasMob = true;
        if (low.contains('infra-oclus') || low.contains('sobre-oclus')) hasMalocc = true;
      });
    }

    return (
      hasAnyFinding: any,
      hasCaries: hasCaries,
      hasPulpExposure: hasPulp,
      hasPocket4mm: hasPocket4mm,
      hasMobility: hasMob,
      hasMalocclusion: hasMalocc,
      pocketDepthMm: depthMm,
    );
  }

  static ({
    double? ipv,
    double? isg,
    double? maxProbingDepth,
    bool hasPocket4mm,
    bool hasPocket6mm,
    bool hasSuppuration,
    bool hasMobility,
    bool hasSevereMobility,
    bool hasFurcation,
    bool hasSevereFurcation,
  }) _computePeriogramaMetrics(
    Map<String, dynamic> peri,
    Map<String, int> examTypes,
    List<double> allProbingDepths,
    List<double> allRecessions,
    List<double> allNicValues,
    Map<String, int> mobilityBreakdown,
    Map<String, int> furcationBreakdown,
  ) {
    final rawTipo = (peri['tipo'] ?? peri['Tipo'] ?? '').toString().trim().toLowerCase();
    if (rawTipo.isNotEmpty) {
      final tipoLabel = switch (rawTipo) {
        'primeiro' => 'Primeiro Exame',
        'reavaliacao' => 'Reavaliação',
        'manutencao' => 'Manutenção',
        _ => rawTipo,
      };
      examTypes[tipoLabel] = (examTypes[tipoLabel] ?? 0) + 1;
    }

    final rawDentes = peri['dentes'] is List
        ? peri['dentes'] as List
        : (peri['Dentes'] is List ? peri['Dentes'] as List : const []);
    int totalSites = 0;
    int plaqueSites = 0;
    int bleedingSites = 0;
    int maxPd = 0;
    int maxMob = 0;
    bool hasPocket4mm = false;
    bool hasPocket6mm = false;
    bool hasSuppuration = false;
    bool hasFurcation = false;
    bool hasSevereFurcation = false;
    final furcationFound = <String>{};

    for (final tooth in rawDentes) {
      if (tooth is! Map) continue;
      final rawPontos = tooth['pontos'] is List
          ? tooth['pontos'] as List
          : (tooth['Pontos'] is List ? tooth['Pontos'] as List : const []);
      final mob = int.tryParse((tooth['mobilidade'] ?? '0').toString()) ?? 0;
      final furca = (tooth['furca'] ?? 'N/A').toString().trim();
      final hasFurca = furca.isNotEmpty && furca.toUpperCase() != 'N/A';
      bool evaluated = mob > 0 || hasFurca;

      if (mob > maxMob) maxMob = mob;
      if (hasFurca) {
        final fUp = furca.toUpperCase();
        furcationFound.add(fUp);
        hasFurcation = true;
        if (fUp == 'II' || fUp == 'III') hasSevereFurcation = true;
      }

      int toothSites = 0;
      int toothPlaque = 0;
      int toothBleeding = 0;

      for (final site in rawPontos) {
        if (site is! Map) continue;
        toothSites++;
        double parseMetric(dynamic raw) {
          if (raw == null) return 0.0;
          if (raw is num) return raw.toDouble();
          return double.tryParse(raw.toString().trim().replaceAll(',', '.')) ?? 0.0;
        }
        final prof = parseMetric(site['profundidade']);
        final rec = parseMetric(site['recessao']);
        final nic = site['nivelInsercao'] != null
            ? (double.tryParse(site['nivelInsercao'].toString().trim().replaceAll(',', '.')) ?? (prof + rec))
            : (prof + rec);
        final pl = _isTruthy(site['placa']);
        final ss = _isTruthy(site['sangramento']);
        final sup = _isTruthy(site['supuracao']);

        if (prof > 0 || rec != 0 || pl || ss || sup) evaluated = true;
        if (pl) toothPlaque++;
        if (ss) toothBleeding++;
        if (sup) hasSuppuration = true;
        if (prof > 0) {
          allProbingDepths.add(prof);
          if (prof.round() > maxPd) maxPd = prof.round();
          if (prof >= 4) hasPocket4mm = true;
          if (prof >= 6) hasPocket6mm = true;
        }
        if (rec != 0) allRecessions.add(rec);
        if (prof > 0 || rec != 0) allNicValues.add(nic);
      }

      if (evaluated && toothSites > 0) {
        totalSites += toothSites;
        plaqueSites += toothPlaque;
        bleedingSites += toothBleeding;
      }
    }

    if (maxMob > 0) {
      final lbl = 'Grau $maxMob';
      mobilityBreakdown[lbl] = (mobilityBreakdown[lbl] ?? 0) + 1;
    }
    for (final f in furcationFound) {
      final lbl = 'Furca Grau $f';
      furcationBreakdown[lbl] = (furcationBreakdown[lbl] ?? 0) + 1;
    }

    return (
      ipv: totalSites == 0 ? null : (plaqueSites / totalSites) * 100.0,
      isg: totalSites == 0 ? null : (bleedingSites / totalSites) * 100.0,
      maxProbingDepth: maxPd > 0 ? maxPd.toDouble() : null,
      hasPocket4mm: hasPocket4mm,
      hasPocket6mm: hasPocket6mm,
      hasSuppuration: hasSuppuration,
      hasMobility: maxMob > 0,
      hasSevereMobility: maxMob >= 2,
      hasFurcation: hasFurcation,
      hasSevereFurcation: hasSevereFurcation,
    );
  }

  static ({int canalsCount, int interventionsCount}) _parseEndodontia(
    Map<String, dynamic> data,
    Map<String, int> pulparCounts,
    Map<String, int> periapicalCounts,
    Map<String, int> indicatedCounts,
    Map<String, int> radiographicCounts,
    Map<String, int> vitalityCounts,
  ) {
    int canals = 0;
    int interventions = 0;

    if (data['vitalidade'] is Map) {
      final vit = data['vitalidade'] as Map;
      if (_isTruthy(vit['suspeitoPositivo'])) {
        vitalityCounts['Teste térmico positivo (dente suspeito)'] =
            (vitalityCounts['Teste térmico positivo (dente suspeito)'] ?? 0) + 1;
      }
      if (_isTruthy(vit['percussaoVPositiva'])) {
        vitalityCounts['Percussão vertical positiva'] =
            (vitalityCounts['Percussão vertical positiva'] ?? 0) + 1;
      }
      if (_isTruthy(vit['percussaoHPositiva'])) {
        vitalityCounts['Percussão horizontal positiva'] =
            (vitalityCounts['Percussão horizontal positiva'] ?? 0) + 1;
      }
      if (_isTruthy(vit['palpacaoPositiva'])) {
        vitalityCounts['Palpação apical positiva'] =
            (vitalityCounts['Palpação apical positiva'] ?? 0) + 1;
      }
    }

    if (data['radiografico'] is Map) {
      final rad = data['radiografico'] as Map;
      void readGroup(String key, String prefix, {bool skipNormal = false}) {
        if (rad[key] is! Map) return;
        (rad[key] as Map).forEach((k, v) {
          if (!_isTruthy(v)) return;
          final name = k.toString().trim();
          if (skipNormal && name.toLowerCase() == 'normal') return;
          final lbl = '$prefix: $name';
          radiographicCounts[lbl] = (radiographicCounts[lbl] ?? 0) + 1;
        });
      }

      readGroup('camara', 'Câmara', skipNormal: true);
      readGroup('canal', 'Canal');
      readGroup('pericemento', 'Pericemento', skipNormal: true);
      readGroup('periapice', 'Periápice');
    }

    if (data['diagnostico'] is Map) {
      final diag = data['diagnostico'] as Map;
      void readList(String key, Map<String, int> target) {
        if (diag[key] is! List) return;
        for (final item in diag[key] as List) {
          final val = (item ?? '').toString().trim();
          if (val.isNotEmpty) target[val] = (target[val] ?? 0) + 1;
        }
      }

      readList('pulpar', pulparCounts);
      readList('periapical', periapicalCounts);
      readList('indicado', indicatedCounts);
    }

    if (data['canais'] is List) {
      for (final c in data['canais'] as List) {
        if (c is! Map) continue;
        final filled = const ['canal', 'cad', 'cpt', 'crd', 'crt', 'iai', 'iaf']
            .any((k) => (c[k] ?? '').toString().trim().isNotEmpty);
        if (filled) canals++;
      }
    }

    if (data['historico'] is List) {
      for (final h in data['historico'] as List) {
        if (h is! Map) continue;
        if ((h['intervencao'] ?? '').toString().trim().isNotEmpty) interventions++;
      }
    }

    return (canalsCount: canals, interventionsCount: interventions);
  }

  static ({int directRetainers, int indirectRetainers, int guidePlanes}) _parsePpr(
    Map<String, dynamic> data,
    Map<String, int> kennedyCounts,
    Map<String, int> archCounts,
    Map<String, int> preparationCounts,
  ) {
    final maxila = _isTruthy(data['maxila']);
    final mandibula = _isTruthy(data['mandibula']);
    if (maxila && mandibula) {
      archCounts['Bimaxilar (Maxila + Mandíbula)'] =
          (archCounts['Bimaxilar (Maxila + Mandíbula)'] ?? 0) + 1;
    } else if (maxila) {
      archCounts['Maxila'] = (archCounts['Maxila'] ?? 0) + 1;
    } else if (mandibula) {
      archCounts['Mandíbula'] = (archCounts['Mandíbula'] ?? 0) + 1;
    }

    final ck = (data['classificacaoKennedy'] ?? '').toString().trim();
    if (ck.isNotEmpty) kennedyCounts[ck] = (kennedyCounts[ck] ?? 0) + 1;

    int countRows(String key, List<String> fields) {
      if (data[key] is! List) return 0;
      int cnt = 0;
      for (final row in data[key] as List) {
        if (row is! Map) continue;
        if (fields.any((f) => (row[f] ?? '').toString().trim().isNotEmpty)) cnt++;
      }
      return cnt;
    }

    final direct = countRows('retentoresDiretos', const ['dente', 'apoio', 'grampos']);
    final indirect = countRows('retentoresIndiretos', const ['dente', 'tipo']);
    final guides = countRows('planoGuia', const ['dente', 'local', 'trajetoria1']);

    if (data['preparos'] is Map) {
      (data['preparos'] as Map).forEach((k, v) {
        if ((v ?? '').toString().trim().isNotEmpty) {
          final lbl = k.toString().trim();
          preparationCounts[lbl] = (preparationCounts[lbl] ?? 0) + 1;
        }
      });
    }

    return (directRetainers: direct, indirectRetainers: indirect, guidePlanes: guides);
  }

  static int _parseEncaminhamentos(
    Map<String, dynamic> data,
    Map<String, int> byDestination,
    Map<String, int> byOrigin,
    Map<String, int> bySpecialty,
    Map<String, int> byPriority,
  ) {
    if (data['registros'] is! List) return 0;
    int count = 0;
    for (final item in data['registros'] as List) {
      if (item is! Map) continue;
      count++;
      String readStr(String k, String fallback) {
        final v = (item[k] ?? '').toString().trim();
        return v.isEmpty ? fallback : v;
      }

      final dest = readStr('destino', 'Não informada');
      final orig = readStr('origem', 'Não informada');
      final spec = readStr('especialidade', 'Não informada');
      final prio = readStr('prioridade', 'Normal');

      byDestination[dest] = (byDestination[dest] ?? 0) + 1;
      byOrigin[orig] = (byOrigin[orig] ?? 0) + 1;
      bySpecialty[spec] = (bySpecialty[spec] ?? 0) + 1;
      byPriority[prio] = (byPriority[prio] ?? 0) + 1;
    }
    return count;
  }

  static ({bool highRisk, int treatmentCount, bool hasShadeRecord, bool hasWhitening}) _parseDtm(
    Map<String, dynamic> dtm,
    Map<String, Map<String, int>> dtmRisks,
    Map<String, int> topTreatments,
  ) {
    bool highRisk = false;
    int treatmentCount = 0;
    bool hasShade = false;
    bool hasWhitening = false;

    for (final entry in [('riscoCarie', 'carie'), ('riscoOclusal', 'oclusal'), ('riscoDtm', 'dtm')]) {
      final v = (dtm[entry.$1] ?? '').toString().trim().toLowerCase();
      if (dtmRisks[entry.$2]!.containsKey(v)) {
        dtmRisks[entry.$2]![v] = dtmRisks[entry.$2]![v]! + 1;
        if (v == 'alto') highRisk = true;
      }
    }

    if (dtm['tratamentos'] is List) {
      for (final item in dtm['tratamentos'] as List) {
        if (item is! Map) continue;
        final tr = (item['tratamentoRealizado'] ?? '').toString().trim();
        if (tr.isNotEmpty) {
          treatmentCount++;
          topTreatments[tr] = (topTreatments[tr] ?? 0) + 1;
        }
      }
    }

    bool hasAnyShade(dynamic obj) {
      if (obj is! Map) return false;
      return const ['anterior', 'canino', 'posterior']
          .any((k) => (obj[k] ?? '').toString().trim().isNotEmpty);
    }

    if (hasAnyShade(dtm['corAtual']) || hasAnyShade(dtm['corPorcelanaResina'])) hasShade = true;
    if (hasAnyShade(dtm['aposClareamento'])) {
      hasShade = true;
      hasWhitening = true;
    }

    return (
      highRisk: highRisk,
      treatmentCount: treatmentCount,
      hasShadeRecord: hasShade,
      hasWhitening: hasWhitening,
    );
  }

  static ({
    double? ipv,
    double? isg,
    bool hasComorbidity,
    bool hasDiabetes,
    bool hasAllergy,
    bool hasSugaryDiet,
    bool hasDeleteriousHabit,
    bool hasMalocclusion,
    bool hasCaries,
    bool hasExtractionOrEndo,
    bool hasDentalAnomaly,
    bool hasPeriodontalAlteration,
    bool usesContinuousMedication,
  }) _parseOdontopediatria(
    Map<String, dynamic> ped,
    Set<String> patientComorbSet,
    Map<String, int> comorbidities,
    Map<String, int> angleOcclusion,
    Map<String, int> facialProfile,
    Map<String, int> cariesProfile,
    Map<String, int> rxFindingsCounts,
    Map<String, int> dentalAnomaliesCounts,
    Map<String, int> invasiveProcsCounts,
    Map<String, int> prePostHygieneCounts,
    Map<String, int> behaviorCounts,
    Map<String, int> motherEducationCounts,
    Map<String, int> dentitionCounts,
  ) {
    final ipv = _computeGridPercent(ped['t7_ipv_grid']);
    final isg = _computeGridPercent(ped['t7_isg_grid']);

    bool hasComorb = false;
    bool hasDiabetes = false;
    bool hasAllergy = false;
    bool hasSugaryDiet = false;
    bool hasHabit = false;
    bool hasMalocc = false;
    bool hasCaries = false;
    bool hasExoEndo = false;
    bool hasAnomaly = false;
    bool hasPerio = false;
    bool usesMed = false;

    String s(String k) => (ped[k] ?? '').toString().trim();

    // Tópico 2 — Escolaridade da mãe
    final instrMae = s('t2_q1_instrucao_mae');
    if (instrMae.isNotEmpty) {
      motherEducationCounts[instrMae] = (motherEducationCounts[instrMae] ?? 0) + 1;
    }

    // Tópico 3 e 6 — Dieta açucarada
    if (s('t3_q1_liquidos_acucar').contains('Sim') ||
        s('t3_q2_refrigerantes').contains('Sim') ||
        s('t3_q5_doces').contains('Sim') ||
        s('t6_2m_bebidas_adocadas') == 'Sim' ||
        s('t6_2m_doces_guloseimas') == 'Sim' ||
        s('t6_6a23_bebidas_adocadas') == 'Sim' ||
        s('t6_6a23_doces_guloseimas') == 'Sim') {
      hasSugaryDiet = true;
    }

    // Tópico 4 — Pré/Pós-natal e Higiene
    if (s('t4_pn_q1_gestacao').contains('Problemática')) {
      prePostHygieneCounts['Gestação com complicações'] =
          (prePostHygieneCounts['Gestação com complicações'] ?? 0) + 1;
    }
    if (s('t4_pn_q3_prematura').contains('Sim')) {
      prePostHygieneCounts['Nascimento prematuro'] =
          (prePostHygieneCounts['Nascimento prematuro'] ?? 0) + 1;
    }
    if (s('t4_pn_q13_acorda_noite').contains('Sim') || s('t4_pn_q14_dorme_mamando').contains('Sim')) {
      prePostHygieneCounts['Aleitamento noturno / dorme mamando'] =
          (prePostHygieneCounts['Aleitamento noturno / dorme mamando'] ?? 0) + 1;
    }
    if (s('t4_hb_q7_tem_fluor').contains('Sim')) {
      prePostHygieneCounts['Usa creme dental fluoretado'] =
          (prePostHygieneCounts['Usa creme dental fluoretado'] ?? 0) + 1;
    }
    if (s('t4_hb_q17_alergia_anestesico').contains('Sim')) {
      hasAllergy = true;
      _recordUniqueComorb(patientComorbSet, comorbidities, 'Problemas com Anestésicos');
    }

    // Tópico 5 — Doenças de infância, alergias, medicação, comportamento e hábitos deletérios
    if (ped['t5_hma_doencas_infancia'] is List) {
      for (final item in ped['t5_hma_doencas_infancia'] as List) {
        final lbl = (item ?? '').toString().trim();
        if (lbl.isEmpty || lbl.toLowerCase().contains('nenhuma')) continue;
        _recordUniqueComorb(patientComorbSet, comorbidities, lbl);
        hasComorb = true;
        if (lbl.toLowerCase().contains('diabetes')) hasDiabetes = true;
      }
    }
    if (s('t5_hma_medicamento_atual').contains('Sim') || s('t5_hmat_uso_meds').isNotEmpty) {
      usesMed = true;
    }
    if (s('t5_hma_alergia').contains('Sim') || s('t5_hmat_tipo_alergia').isNotEmpty) {
      hasAllergy = true;
      _recordUniqueComorb(patientComorbSet, comorbidities, 'Alergias');
    }

    final psicoEsc = s('t5_psico_escolar');
    if (psicoEsc.isNotEmpty && !psicoEsc.contains('Normal')) {
      behaviorCounts['Escolar: $psicoEsc'] = (behaviorCounts['Escolar: $psicoEsc'] ?? 0) + 1;
    }
    final psicoFam = s('t5_psico_familiar');
    if (psicoFam.isNotEmpty && !psicoFam.contains('Normal')) {
      behaviorCounts['Familiar: $psicoFam'] = (behaviorCounts['Familiar: $psicoFam'] ?? 0) + 1;
    }
    final psicoSono = s('t5_psico_sono');
    if (psicoSono.isNotEmpty && !psicoSono.contains('Tranquilo')) {
      behaviorCounts['Sono: $psicoSono'] = (behaviorCounts['Sono: $psicoSono'] ?? 0) + 1;
    }

    if (s('t5_hd_chupeta').contains('Sim') ||
        s('t5_hd_dedo').contains('Sim') ||
        s('t5_hd_outros').contains('Sim') ||
        s('t5_hd_bruxismo').contains('Sim') ||
        s('t5_hmat_respiracao').contains('Bucal')) {
      hasHabit = true;
    }
    if (s('t5_hmat_respiracao').contains('Bucal')) {
      _recordUniqueComorb(patientComorbSet, comorbidities, 'Respiração Bucal');
    }

    // Tópico 8 — Perfil de cárie, exame clínico (t8_clinico_grid) e exame radiográfico (t8_rx_grid)
    final pc = ped['t8_perfil_carie'];
    if (pc is List) {
      for (final item in pc) {
        final label = item.toString().trim();
        if (label.isEmpty) continue;
        cariesProfile[label] = (cariesProfile[label] ?? 0) + 1;
        if (label.toLowerCase().contains('com experiência')) hasCaries = true;
      }
    }

    if (ped['t8_clinico_grid'] is Map) {
      for (final tooth in (ped['t8_clinico_grid'] as Map).values) {
        if (tooth is! Map) continue;
        for (final val in tooth.values) {
          final code = (val ?? '').toString().trim();
          if (code == '1' || code == '3' || code == '8' || code == '9' || code == '10') {
            hasCaries = true;
          }
          if (code == '9' || code == '10') hasExoEndo = true;
        }
      }
    }

    if (ped['t8_rx_grid'] is Map) {
      final rxSeen = <String>{};
      for (final tooth in (ped['t8_rx_grid'] as Map).values) {
        if (tooth is! Map) continue;
        for (final val in tooth.values) {
          final code = (val ?? '').toString().trim();
          final label = switch (code) {
            '1' || '2' => 'Lesão em esmalte (RX)',
            '3' || '4' => 'Lesão em dentina (RX)',
            '5' => 'Comunicação pulpar (RX)',
            '6' => 'Rarefação apical/furca (RX)',
            '7' => 'Rarefação crista óssea (RX)',
            _ => '',
          };
          if (label.isEmpty) continue;
          rxSeen.add(label);
          if (code == '1' || code == '2' || code == '3' || code == '4') hasCaries = true;
          if (code == '5' || code == '6') hasExoEndo = true;
          if (code == '7') hasPerio = true;
        }
      }
      for (final lbl in rxSeen) {
        rxFindingsCounts[lbl] = (rxFindingsCounts[lbl] ?? 0) + 1;
      }
    }

    // Tópico 9 — Anomalias dentárias, Oclusão, Dentição e Perfil Facial
    void recordAnomaly(String label) {
      dentalAnomaliesCounts[label] = (dentalAnomaliesCounts[label] ?? 0) + 1;
      hasAnomaly = true;
    }

    if (s('t9_anodontia').isNotEmpty) recordAnomaly('Anodontia');
    if (s('t9_supranumerarios').isNotEmpty) recordAnomaly('Supranumerários');
    if (s('t9_hipoplasia_esmalte').isNotEmpty) recordAnomaly('Hipoplasia de Esmalte');
    if (s('t9_hipoplasia_dentina').isNotEmpty) recordAnomaly('Hipoplasia de Dentina');
    if (s('t9_amelogenese').isNotEmpty) recordAnomaly('Amelogênese');
    if (s('t9_outras_anomalias').contains('Sim')) recordAnomaly('Outras Anomalias Dentárias');
    if (s('t9_anquilosados').contains('Sim')) recordAnomaly('Dentes Decíduos Anquilosados');
    if (s('t9_seq_erupcao').contains('Sim')) recordAnomaly('Alteração de Erupção/Esfoliação');
    if (s('t9_perda_precoce').isNotEmpty) recordAnomaly('Perda Precoce de Decíduos');

    final ocl = s('t9_mp_oclusao');
    if (ocl.isNotEmpty) {
      angleOcclusion[ocl] = (angleOcclusion[ocl] ?? 0) + 1;
      if (ocl != 'Normal') hasMalocc = true;
    }
    final denticao = s('t9_mp_denticao');
    if (denticao.isNotEmpty) {
      dentitionCounts[denticao] = (dentitionCounts[denticao] ?? 0) + 1;
    }
    final transv = s('t9_orto_q7_transversal');
    final vert = s('t9_orto_q8_vertical');
    if ((transv.isNotEmpty && !transv.contains('Normal')) ||
        (vert.isNotEmpty && (vert.contains('aberta') || vert.contains('Topo')))) {
      hasMalocc = true;
    }
    final pf = s('t9_facial_perfil');
    if (pf.isNotEmpty) facialProfile[pf] = (facialProfile[pf] ?? 0) + 1;
    if (s('t9_endo_sup_dentes').isNotEmpty || s('t9_endo_inf_dentes').isNotEmpty) {
      hasExoEndo = true;
    }

    // Tópico 10 — Procedimentos invasivos planejados (t10_inv_*)
    ped.forEach((key, value) {
      if (!key.toLowerCase().startsWith('t10_inv_')) return;
      final val = (value ?? '').toString().trim();
      if (val.isEmpty) return;
      final low = val.toLowerCase();
      final category = low.contains('exo') || low.contains('extra')
          ? 'Exodontia'
          : low.contains('endo') || low.contains('pulpo') || low.contains('canal')
              ? 'Endodontia / Pulpotomia'
              : low.contains('rest') || low.contains('resina') || low.contains('civ') || low.contains('ionôm')
                  ? 'Dentística / Restauração'
                  : low.contains('selante')
                      ? 'Selante'
                      : val;
      invasiveProcsCounts[category] = (invasiveProcsCounts[category] ?? 0) + 1;
      if (category == 'Exodontia' || category == 'Endodontia / Pulpotomia') {
        hasExoEndo = true;
      }
    });

    return (
      ipv: ipv,
      isg: isg,
      hasComorbidity: hasComorb,
      hasDiabetes: hasDiabetes,
      hasAllergy: hasAllergy,
      hasSugaryDiet: hasSugaryDiet,
      hasDeleteriousHabit: hasHabit,
      hasMalocclusion: hasMalocc,
      hasCaries: hasCaries,
      hasExtractionOrEndo: hasExoEndo,
      hasDentalAnomaly: hasAnomaly,
      hasPeriodontalAlteration: hasPerio,
      usesContinuousMedication: usesMed,
    );
  }

  static bool _parseExameOclusal(
    Map<String, dynamic> data,
    Map<String, int> occlusalFindings,
  ) {
    String v(String k) => (data[k] ?? '').toString().trim().toLowerCase();
    bool hasAlteration = false;
    void record(String label) {
      occlusalFindings[label] = (occlusalFindings[label] ?? 0) + 1;
      hasAlteration = true;
    }

    if (v('curvaSpee') == 'alterada') record('Curva de Spee Alterada');
    if (v('estabilidadeMandibular') == 'nao') record('Sem Estabilidade Mandibular');
    final dvo = v('dimensaoVerticalOclusao');
    if (dvo == 'diminuida' || dvo == 'aumentada') record('DVO Alterada');
    if (v('mordidaAbertaAnterior') == 'presente') record('Mordida Aberta Anterior');
    final mc = v('mordidaCruzada');
    if (mc == 'anterior' || mc == 'posterior') record('Mordida Cruzada');
    if (v('oclusaoAtipica') == 'presente') record('Oclusão Atípica');
    if (v('colapsoOclusal') == 'presente') record('Colapso Oclusal');
    if (v('contatoPrematuro') == 'sim') record('Contato Prematuro');
    final prot = v('protrusao');
    if (prot == 'anteriores_com_interferencia' || prot == 'somente_posteriores') {
      record('Interferência em Protrusão');
    }
    if (v('latDireitaInterfTrabalho') == 'sim' ||
        v('latDireitaInterfBalanceio') == 'sim' ||
        v('latEsquerdaInterfTrabalho') == 'sim' ||
        v('latEsquerdaInterfBalanceio') == 'sim') {
      record('Interferência em Lateralidade');
    }
    return hasAlteration;
  }

  static ({bool hasAny, bool hasMobility}) _parseOdontogramAdditionalFields(
    Map<String, dynamic> data,
    Map<String, int> findings,
  ) {
    const fields = <String, String>{
      'dentesExtruidos': 'Dentes extruídos',
      'abfracoes': 'Abfrações',
      'facetasDesgaste': 'Facetas de desgaste',
      'diastemas': 'Diastemas',
      'fraturasTraumas': 'Fraturas (Traumas)',
      'mobilidade': 'Mobilidade',
      'apinhamento': 'Apinhamento',
    };
    bool hasAny = false;
    bool hasMobility = false;
    fields.forEach((key, label) {
      final val = (data[key] ?? '').toString().trim();
      if (val.isNotEmpty) {
        findings[label] = (findings[label] ?? 0) + 1;
        hasAny = true;
        if (key == 'mobilidade') hasMobility = true;
      }
    });
    return (hasAny: hasAny, hasMobility: hasMobility);
  }

  static double? _computeGridPercent(dynamic grid) {
    if (grid is! Map) return null;
    int total = 0;
    int pos = 0;
    for (final tooth in grid.values) {
      if (tooth is Map) {
        for (final v in tooth.values) {
          final s = v.toString().trim();
          if (s == '0' || s == '1') {
            total++;
            if (s == '1') pos++;
          }
        }
      }
    }
    return total == 0 ? null : (pos / total) * 100.0;
  }

  static int _computeAge(DateTime birthDate, DateTime now) {
    int age = now.year - birthDate.year;
    if (now.month < birthDate.month || (now.month == birthDate.month && now.day < birthDate.day)) {
      age--;
    }
    return age < 0 ? 0 : age;
  }

  static String _ageGroup(int age) {
    if (age <= 5) return '0-5 anos';
    if (age <= 11) return '6-11 anos';
    if (age <= 17) return '12-17 anos';
    if (age <= 29) return '18-29 anos';
    if (age <= 49) return '30-49 anos';
    if (age <= 64) return '50-64 anos';
    return '65+ anos';
  }

  static String _normalizeGender(String? g) {
    final s = (g ?? '').trim().toUpperCase();
    if (s.startsWith('M')) return 'Masculino';
    if (s.startsWith('F')) return 'Feminino';
    return 'Não informado / Outro';
  }

  static double _pct(int n, int d) => d == 0 ? 0.0 : double.parse(((n / d) * 100.0).toStringAsFixed(1));

  static double _round1(double v) =>
      v.isFinite ? double.parse(v.toStringAsFixed(1)) : 0.0;
}
