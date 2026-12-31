import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/agenda/domain/repositories/i_wait_list_repository.dart';

import 'package:promt/features/procedures/domain/entities/clinic.dart';

class WaitListRepository implements IWaitListRepository {
  final ApiClient _apiClient;
  final AppDatabase _localDb;
  final Future<bool> Function()? _canUseUnsyncedLocalFn;

  WaitListRepository(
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

  Future<Set<String>> _expandClinicIds(String clinicId) async {
    final ids = <String>{clinicId};
    if (!OfflinePolicy.isOfflineModeEnabled) return ids;
    final localClinics = await _localDb.select(_localDb.clinicsLocal).get();
    for (final c in localClinics) {
      final detId = Clinic.deterministicId(c.name);
      if (c.id == clinicId || detId == clinicId) {
        ids.add(c.id);
        ids.add(detId);
      }
    }
    return ids;
  }

  Future<Map<String, String>> _loadClinicNameMap() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return const {};
    try {
      final rows = await _localDb.select(_localDb.clinicsLocal).get();
      final map = <String, String>{};
      for (final c in rows) {
        map[c.id] = c.name;
        map[Clinic.deterministicId(c.name)] = c.name;
      }
      return map;
    } catch (_) {
      return const {};
    }
  }

  Future<int> _allocateLocalQueueNumber() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return 1;
    try {
      final rows = await _localDb.select(_localDb.waitListLocal).get();
      var maxNum = 0;
      for (final r in rows) {
        if (r.queueNumber > maxNum) maxNum = r.queueNumber;
      }
      return maxNum + 1;
    } catch (_) {
      return 1;
    }
  }

  List<WaitListEntry> _rankAndAttachPositions(
    List<WaitListEntry> entries, {
    Map<String, String> clinicNames = const {},
  }) {
    final byClinic = <String, List<WaitListEntry>>{};
    for (final entry in entries) {
      byClinic.putIfAbsent(entry.clinicId, () => []).add(entry);
    }

    final clinicKeys = byClinic.keys.toList()
      ..sort((a, b) {
        final nameA = byClinic[a]!.first.clinicName ?? clinicNames[a] ?? a;
        final nameB = byClinic[b]!.first.clinicName ?? clinicNames[b] ?? b;
        return nameA.toLowerCase().compareTo(nameB.toLowerCase());
      });

    final ranked = <WaitListEntry>[];
    for (final key in clinicKeys) {
      final list = byClinic[key]!
        ..sort((a, b) {
          final prioCmp = _priorityWeight(b.priority).compareTo(_priorityWeight(a.priority));
          if (prioCmp != 0) return prioCmp;
          final dateCmp = a.createdAt.compareTo(b.createdAt);
          if (dateCmp != 0) return dateCmp;
          final ticketA = (a.queueNumber != null && a.queueNumber! > 0) ? a.queueNumber! : 1 << 30;
          final ticketB = (b.queueNumber != null && b.queueNumber! > 0) ? b.queueNumber! : 1 << 30;
          final ticketCmp = ticketA.compareTo(ticketB);
          if (ticketCmp != 0) return ticketCmp;
          return a.id.compareTo(b.id);
        });

      for (var i = 0; i < list.length; i++) {
        final item = list[i];
        final resolvedClinicName = (item.clinicName != null && item.clinicName!.isNotEmpty)
            ? item.clinicName
            : clinicNames[item.clinicId];
        ranked.add(
          item.copyWith(
            clinicName: resolvedClinicName,
            queuePosition: i + 1,
            patientsAhead: i,
          ),
        );
      }
    }
    return ranked;
  }

  WaitListEntry _mapRowToEntry(WaitListLocalData row, Map<String, String> clinicNames) {
    return WaitListEntry(
      id: row.id,
      patientId: row.patientId,
      patientName: row.patientName,
      clinicId: row.clinicId,
      clinicName: clinicNames[row.clinicId],
      specialty: row.specialty,
      priority: row.priority,
      observation: row.observation,
      createdAt: row.createdAt,
      queueNumber: row.queueNumber > 0 ? row.queueNumber : null,
    );
  }

  @override
  Future<List<WaitListEntry>> getWaitListByClinic(String clinicId) async {
    final matchingClinicIds = await _expandClinicIds(clinicId);
    final canUseUnsynced = await _canUseUnsyncedLocal();
    final clinicNames = await _loadClinicNameMap();

    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('WaitList/clinic/$clinicId');

        final List<dynamic> data = response.data is List ? response.data as List : const [];
        final remoteEntries = data
            .whereType<Map>()
            .map((json) => WaitListEntry.fromJson(Map<String, dynamic>.from(json)))
            .toList();
        if (!OfflinePolicy.isOfflineModeEnabled) {
          return _rankAndAttachPositions(remoteEntries, clinicNames: clinicNames);
        }
        for (final entry in remoteEntries) {
          if (entry.clinicId.isNotEmpty) {
            matchingClinicIds.add(entry.clinicId);
          }
        }
        await _updateLocalCache(matchingClinicIds, remoteEntries);

        final remoteIds = remoteEntries.map((e) => e.id).toSet();
        final unsyncedLocal = canUseUnsynced
            ? await (_localDb.select(_localDb.waitListLocal)
                  ..where((t) => t.clinicId.isIn(matchingClinicIds) & t.isSynced.equals(false)))
                .get()
            : const <WaitListLocalData>[];
        final merged = [
          ...remoteEntries,
          ...unsyncedLocal
              .where((r) =>
                  !remoteIds.contains(r.id) &&
                  (OfflineDemoSession.isActive || !OfflineDemoSession.isDemoId(r.id)))
              .map((row) => _mapRowToEntry(row, clinicNames)),
        ];
        return _rankAndAttachPositions(merged, clinicNames: clinicNames);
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
    }

    OfflinePolicy.ensureOfflineAllowed();

    final results = await (_localDb.select(_localDb.waitListLocal)
          ..where((t) {
            var expr = t.clinicId.isIn(matchingClinicIds);
            if (OfflineDemoSession.isActive) {
              expr = expr & t.id.like('$kDemoOfflineIdPrefix%');
            }
            return expr;
          }))
        .get();

    final entries = results
        .where((row) =>
            (OfflineDemoSession.isActive || !OfflineDemoSession.isDemoId(row.id)) &&
            (row.isSynced || canUseUnsynced))
        .map((row) => _mapRowToEntry(row, clinicNames))
        .toList();
    return _rankAndAttachPositions(entries, clinicNames: clinicNames);
  }

  @override
  Future<List<WaitListEntry>> getAllActiveWaitList() async {
    final canUseUnsynced = await _canUseUnsyncedLocal();
    final clinicNames = await _loadClinicNameMap();

    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get('WaitList/active');
        final List<dynamic> data = response.data is List ? response.data as List : const [];
        final remoteEntries = data
            .whereType<Map>()
            .map((json) => WaitListEntry.fromJson(Map<String, dynamic>.from(json)))
            .toList();
        if (!OfflinePolicy.isOfflineModeEnabled) {
          return _rankAndAttachPositions(remoteEntries, clinicNames: clinicNames);
        }

        await _updateAllLocalCache(remoteEntries);

        final remoteIds = remoteEntries.map((e) => e.id).toSet();
        final unsyncedLocal = canUseUnsynced
            ? await (_localDb.select(_localDb.waitListLocal)
                  ..where((t) => t.isSynced.equals(false)))
                .get()
            : const <WaitListLocalData>[];
        final merged = [
          ...remoteEntries,
          ...unsyncedLocal
              .where((r) =>
                  !remoteIds.contains(r.id) &&
                  (OfflineDemoSession.isActive || !OfflineDemoSession.isDemoId(r.id)))
              .map((row) => _mapRowToEntry(row, clinicNames)),
        ];
        return _rankAndAttachPositions(merged, clinicNames: clinicNames);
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
    }

    OfflinePolicy.ensureOfflineAllowed();

    final results = await (_localDb.select(_localDb.waitListLocal)
          ..where((t) {
            if (OfflineDemoSession.isActive) {
              return t.id.like('$kDemoOfflineIdPrefix%');
            }
            return const Constant(true);
          }))
        .get();

    final entries = results
        .where((row) =>
            (OfflineDemoSession.isActive || !OfflineDemoSession.isDemoId(row.id)) &&
            (row.isSynced || canUseUnsynced))
        .map((row) => _mapRowToEntry(row, clinicNames))
        .toList();
    return _rankAndAttachPositions(entries, clinicNames: clinicNames);
  }

  static int _priorityWeight(String priority) {
    final norm = priority.trim().toLowerCase();
    return switch (norm) {
      'urgente' || 'emergência' || 'emergencia' || 'crítica' || 'critica' => 4,
      'alta' || 'preferencial' || 'prioritária' || 'prioritaria' || 'prioritário' || 'prioritario' => 3,
      'baixa' => 1,
      _ => 2,
    };
  }

  static int priorityWeightForTesting(String priority) => _priorityWeight(priority);

  @override
  Future<List<WaitListSuggestion>> getSuggestions(
    String clinicId, {
    String? procedureName,
    String? excludePatientId,
    int limit = 5,
  }) async {
    final trimmedExclude = excludePatientId?.trim();
    if (!OfflineDemoSession.isActive) {
      try {
        final response = await _apiClient.instance.get(
          'WaitList/clinic/$clinicId/suggestions',
          queryParameters: {
            if (procedureName != null && procedureName.trim().isNotEmpty)
              'procedure': procedureName.trim(),
            if (trimmedExclude != null && trimmedExclude.isNotEmpty)
              'excludePatientId': trimmedExclude,
            'limit': limit,
          },
        );
        final list = response.data is List ? response.data as List : const [];
        return list
            .whereType<Map>()
            .map((m) => WaitListSuggestion.fromJson(Map<String, dynamic>.from(m)))
            .where((s) => trimmedExclude == null || trimmedExclude.isEmpty || s.patientId != trimmedExclude)
            .toList();
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        if (status == 401 || status == 403) rethrow;
        if (!OfflinePolicy.isOfflineModeEnabled) {
          return const [];
        }
      } catch (_) {
        if (!OfflinePolicy.isOfflineModeEnabled) {
          return const [];
        }
      }
    }

    // Fallback local (desktop offline / modo demo): ranqueia entradas da clínica
    final entries = (await getWaitListByClinic(clinicId))
        .where((e) => trimmedExclude == null || trimmedExclude.isEmpty || e.patientId != trimmedExclude)
        .toList();
    final now = DateTime.now();
    final procNorm = procedureName?.trim().toLowerCase() ?? '';
    final scored = entries.map((e) {
      final obsNorm = e.observation?.trim().toLowerCase() ?? '';
      final procMatched = procNorm.isNotEmpty &&
          obsNorm.isNotEmpty &&
          (obsNorm.contains(procNorm) || procNorm.contains(obsNorm));
      final prio = _priorityWeight(e.priority);
      final waitDays = now.difference(e.createdAt).inDays.clamp(0, 9999);
      final reason = procMatched
          ? 'Compatível com o procedimento cancelado'
          : prio >= 3
              ? 'Prioridade ${e.priority}'
              : 'Aguardando há $waitDays dia(s)';
      return (
        score: procMatched ? 2 : 0,
        prio: prio,
        createdAt: e.createdAt,
        suggestion: WaitListSuggestion(
          id: e.id,
          patientId: e.patientId,
          patientName: e.patientName,
          clinicId: e.clinicId,
          specialty: e.specialty,
          priority: e.priority,
          observation: e.observation,
          createdAt: e.createdAt,
          waitDays: waitDays,
          compatibilityScore: procMatched ? 2 : 0,
          compatibilityReason: reason,
        ),
      );
    }).toList()
      ..sort((a, b) {
        final c1 = b.score.compareTo(a.score);
        if (c1 != 0) return c1;
        final c2 = b.prio.compareTo(a.prio);
        if (c2 != 0) return c2;
        return a.createdAt.compareTo(b.createdAt);
      });

    return scored.take(limit).map((x) => x.suggestion).toList();
  }

  @override
  Future<void> addToWaitList(WaitListEntry entry) async {
    if (OfflineDemoSession.isActive) {
      final assignedTicket = (entry.queueNumber != null && entry.queueNumber! > 0)
          ? entry.queueNumber!
          : await _allocateLocalQueueNumber();
      final demoEntry = OfflineDemoSession.isDemoId(entry.id)
          ? entry.copyWith(queueNumber: assignedTicket)
          : WaitListEntry(
              id: OfflineDemoSession.newDemoUuid(),
              patientId: entry.patientId,
              patientName: entry.patientName,
              clinicId: entry.clinicId,
              clinicName: entry.clinicName,
              priority: entry.priority,
              specialty: entry.specialty,
              observation: entry.observation,
              createdAt: entry.createdAt,
              queueNumber: assignedTicket,
            );
      await _saveLocal(demoEntry, true);
      return;
    }
    try {
      final response = await _apiClient.instance.post('WaitList', data: entry.toJson());
      var saved = entry;
      if (response.data is Map) {
        saved = WaitListEntry.fromJson(Map<String, dynamic>.from(response.data as Map));
      }
      await _saveLocal(saved, true);
    } on DioException catch (e) {
      if (e.response != null) {
        final data = e.response?.data;
        final msg = data is Map ? (data['message'] ?? data['title'])?.toString() : data?.toString();
        throw Exception(msg ?? 'Erro ao adicionar à lista de espera (HTTP ${e.response?.statusCode}).');
      }
      OfflinePolicy.ensureOfflineAllowed();
      if (!await _canUseUnsyncedLocal()) {
        throw const ForeignOfflineQueueException();
      }
      final localTicket = (entry.queueNumber != null && entry.queueNumber! > 0)
          ? entry.queueNumber!
          : await _allocateLocalQueueNumber();
      await _saveLocal(entry.copyWith(queueNumber: localTicket), false);
    }
  }

  @override
  Future<void> resolveEntry(String entryId) async {
    if (OfflineDemoSession.isActive) {
      await (_localDb.delete(_localDb.waitListLocal)..where((t) => t.id.equals(entryId))).go();
      return;
    }
    try {
      await _apiClient.instance.patch('WaitList/$entryId/resolve');
      if (OfflinePolicy.isOfflineModeEnabled) {
        await (_localDb.delete(_localDb.waitListLocal)..where((t) => t.id.equals(entryId))).go();
      }
    } on DioException catch (e) {
      if (e.response != null) {
        final data = e.response?.data;
        final msg = data is Map ? (data['message'] ?? data['title'])?.toString() : data?.toString();
        throw Exception(msg ?? 'Erro ao atualizar lista de espera (HTTP ${e.response?.statusCode}).');
      }
      if (!OfflinePolicy.isOfflineModeEnabled) {
        throw const OfflineDisabledException();
      }
      rethrow;
    }
  }

  @override
  Future<void> syncWaitList() async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final unsyncedPatientIds = (await (_localDb.select(_localDb.patientsLocal)
              ..where((t) => t.isSynced.equals(false)))
            .get())
        .map((p) => p.id)
        .toSet();
    final unsynced = await (_localDb.select(_localDb.waitListLocal)
          ..where((t) => t.isSynced.equals(false)))
        .get();

    for (final row in unsynced) {
      if (unsyncedPatientIds.contains(row.patientId)) {
        continue;
      }
      try {
        final entry = WaitListEntry(
          id: row.id,
          patientId: row.patientId,
          patientName: row.patientName,
          clinicId: row.clinicId,
          priority: row.priority,
          specialty: row.specialty,
          observation: row.observation,
          createdAt: row.createdAt,
          queueNumber: row.queueNumber > 0 ? row.queueNumber : null,
        );
        final response = await _apiClient.instance.post('WaitList', data: entry.toJson());
        if (response.data is Map) {
          final remote = WaitListEntry.fromJson(Map<String, dynamic>.from(response.data as Map));
          if (remote.id.isNotEmpty && remote.id != row.id) {
            await (_localDb.delete(_localDb.waitListLocal)..where((t) => t.id.equals(row.id))).go();
            await _saveLocal(remote, true);
            continue;
          }
          await (_localDb.update(_localDb.waitListLocal)..where((t) => t.id.equals(row.id))).write(
            WaitListLocalCompanion(
              isSynced: const Value(true),
              queueNumber: Value(remote.queueNumber ?? row.queueNumber),
            ),
          );
          continue;
        }
        await (_localDb.update(_localDb.waitListLocal)..where((t) => t.id.equals(row.id))).write(
          const WaitListLocalCompanion(isSynced: Value(true)),
        );
      } on DioException catch (e) {
        final status = e.response?.statusCode;
        // Nunca deleta registro pendente em HTTP 403; mantém para usuário autorizado sincronizar.
        if (status == 400 || status == 404 || status == 409) {
          await (_localDb.delete(_localDb.waitListLocal)..where((t) => t.id.equals(row.id))).go();
        }
      } catch (_) {}
    }
  }

  Future<void> _saveLocal(WaitListEntry entry, bool isSynced) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    await _localDb.into(_localDb.waitListLocal).insertOnConflictUpdate(
      WaitListLocalCompanion.insert(
        id: entry.id,
        patientId: entry.patientId,
        patientName: entry.patientName,
        clinicId: entry.clinicId,
        priority: entry.priority,
        specialty: entry.specialty,
        observation: Value(entry.observation),
        createdAt: entry.createdAt,
        queueNumber: Value(entry.queueNumber ?? 0),
        isSynced: Value(isSynced),
      ),
    );
  }

  Future<void> _updateLocalCache(Set<String> clinicIds, List<WaitListEntry> entries) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final remoteIds = entries.map((e) => e.id).toSet();
    final existingSynced = await (_localDb.select(_localDb.waitListLocal)
          ..where((t) => t.clinicId.isIn(clinicIds) & t.isSynced.equals(true)))
        .get();
    for (final row in existingSynced) {
      if (!remoteIds.contains(row.id)) {
        await (_localDb.delete(_localDb.waitListLocal)..where((t) => t.id.equals(row.id))).go();
      }
    }
    for (var entry in entries) {
      await _saveLocal(entry, true);
    }
  }

  Future<void> _updateAllLocalCache(List<WaitListEntry> entries) async {
    if (!OfflinePolicy.isOfflineModeEnabled) return;
    final remoteIds = entries.map((e) => e.id).toSet();
    final existingSynced = await (_localDb.select(_localDb.waitListLocal)
          ..where((t) => t.isSynced.equals(true)))
        .get();
    for (final row in existingSynced) {
      if (!OfflineDemoSession.isDemoId(row.id) && !remoteIds.contains(row.id)) {
        await (_localDb.delete(_localDb.waitListLocal)..where((t) => t.id.equals(row.id))).go();
      }
    }
    for (var entry in entries) {
      await _saveLocal(entry, true);
    }
  }
}
