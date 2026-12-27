import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/sync_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/prontuario/data/repositories/attachment_repository.dart';

class PendingSyncSummary {
  final int patients;
  final int appointments;
  final int evolutions;
  final int sheets;
  final int treatmentItems;
  final int waitList;
  final int attachments;
  final int auditLogs;
  final int clinics;

  const PendingSyncSummary({
    this.patients = 0,
    this.appointments = 0,
    this.evolutions = 0,
    this.sheets = 0,
    this.treatmentItems = 0,
    this.waitList = 0,
    this.attachments = 0,
    this.auditLogs = 0,
    this.clinics = 0,
  });

  int get total =>
      patients +
      appointments +
      evolutions +
      sheets +
      treatmentItems +
      waitList +
      attachments +
      auditLogs +
      clinics;

  String get breakdown {
    final parts = <String>[];
    if (patients > 0) parts.add('$patients paciente(s)');
    if (appointments > 0) parts.add('$appointments agendamento(s)');
    if (evolutions > 0) parts.add('$evolutions evolução(ões)');
    if (sheets > 0) parts.add('$sheets ficha(s) clínica(s)');
    if (treatmentItems > 0) parts.add('$treatmentItems item(ns) de plano');
    if (waitList > 0) parts.add('$waitList lista de espera');
    if (attachments > 0) parts.add('$attachments anexo(s)');
    if (clinics > 0) parts.add('$clinics clínica(s)');
    if (auditLogs > 0) parts.add('$auditLogs log(s) de auditoria');
    return parts.join(', ');
  }
}

/// Resultado combinado da sincronização sob demanda (push + pull + contagem de pendências restantes).
class SyncNowOutcome {
  final SyncResult result;
  final PendingSyncSummary remainingPending;

  const SyncNowOutcome({
    required this.result,
    required this.remainingPending,
  });
}

/// Indica se uma sincronização manual está em andamento no momento.
final isSyncingNowProvider = StateProvider<bool>((ref) => false);

/// Horário da última sincronização concluída com sucesso com o servidor.
final lastSyncTimeProvider = StateProvider<DateTime?>((ref) => null);

/// Contador incrementado pelo [SyncCoordinator] sempre que pendências locais são alteradas,
/// permitindo recarregar [pendingSyncSummaryProvider] sem criar dependência circular no Riverpod.
final pendingSyncEpochProvider = StateProvider<int>((ref) => 0);

bool _isRemoteAttachmentPath(String path) {
  final normalized = path.trim().toLowerCase();
  return normalized.startsWith('http://') ||
      normalized.startsWith('https://') ||
      normalized.startsWith('/uploads') ||
      normalized.startsWith('/anexos/') ||
      normalized.startsWith('/api/anexos/');
}

Map<String, dynamic>? _decodeClinicMeta(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is Map) return Map<String, dynamic>.from(decoded);
  } catch (_) {}
  return null;
}

bool _isPendingClinicRow(ClinicLocalData row) {
  final meta = _decodeClinicMeta(row.metadataJson);
  return meta?['_pendingSync'] == true;
}

/// Calcula diretamente no SQLite local o resumo de pendências de sincronização.
Future<PendingSyncSummary> computePendingSyncSummary(AppDatabase db) async {
  if (!OfflinePolicy.isOfflineModeEnabled) {
    return const PendingSyncSummary();
  }
  final unsyncedPatients = await (db.select(db.patientsLocal)..where((t) => t.isSynced.equals(false))).get();
  final unsyncedAppointments = await (db.select(db.appointmentsLocal)..where((t) => t.isSynced.equals(false))).get();
  final unsyncedEvolutions = await (db.select(db.evolutionsLocal)..where((t) => t.isSynced.equals(false))).get();
  final unsyncedOdontograms = await (db.select(db.odontogramLocal)..where((t) => t.isSynced.equals(false))).get();
  final unsyncedAnamneses = await (db.select(db.anamneseLocal)..where((t) => t.isSynced.equals(false))).get();
  final unsyncedTreatmentItems =
      await (db.select(db.treatmentItemsLocal)..where((t) => t.isSynced.equals(false))).get();
  final unsyncedWaitList = await (db.select(db.waitListLocal)..where((t) => t.isSynced.equals(false))).get();
  final unsyncedAttachments = await (db.select(db.attachmentsLocal)
        ..where((t) => t.isSynced.equals(false) | t.pendingDeletion.equals(true)))
      .get();
  final unsyncedAudits = await (db.select(db.auditLocal)..where((t) => t.isSynced.equals(false))).get();
  final allClinics = await db.select(db.clinicsLocal).get();
  final pendingClinicsCount = allClinics.where(_isPendingClinicRow).length;

  // Evita dupla contagem de planos de tratamento espelhados em `odontogramLocal` com prefixo `tp_` (MED-10).
  final distinctOdontogramSheets = unsyncedOdontograms.where((row) {
    if (row.patientId.startsWith('tp_') && unsyncedTreatmentItems.isNotEmpty) {
      return false;
    }
    return true;
  }).length;

  return PendingSyncSummary(
    patients: unsyncedPatients.length,
    appointments: unsyncedAppointments.length,
    evolutions: unsyncedEvolutions.length,
    sheets: distinctOdontogramSheets + unsyncedAnamneses.length,
    treatmentItems: unsyncedTreatmentItems.length,
    waitList: unsyncedWaitList.length,
    attachments: unsyncedAttachments.length,
    auditLogs: unsyncedAudits.length,
    clinics: pendingClinicsCount,
  );
}

/// Detalha os registros pendentes de sincronização (isSynced == false) no SQLite local
/// visíveis ao usuário atual (oculta detalhes da fila offline pertencente a outro usuário).
final pendingSyncSummaryProvider = FutureProvider.autoDispose<PendingSyncSummary>((ref) async {
  if (!OfflinePolicy.isOfflineModeEnabled) {
    return const PendingSyncSummary();
  }
  ref.watch(sessionEpochProvider);
  ref.watch(pendingSyncEpochProvider);

  final currentUserId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  if (!OfflineDemoSession.isActive) {
    if (currentUserId == null || currentUserId.isEmpty) {
      return const PendingSyncSummary();
    }
    final ownerId = await ref.read(storageServiceProvider).getPendingQueueOwnerId();
    if (ownerId != null && ownerId.isNotEmpty && ownerId != currentUserId) {
      return const PendingSyncSummary();
    }
  }

  final db = ref.watch(databaseProvider);
  return computePendingSyncSummary(db);
});

/// Conta o número total de registros pendentes de sincronização (isSynced == false) no SQLite local.
final pendingSyncCountProvider = FutureProvider.autoDispose<int>((ref) async {
  final summary = await ref.watch(pendingSyncSummaryProvider.future);
  return summary.total;
});

/// Coordenador de sincronização vinculado ao ciclo de vida do [ProviderContainer] (não de um widget),
/// garantindo que navegações durante o sync nunca lancem `StateError` por `WidgetRef` descartado
/// nem deixem [isSyncingNowProvider] travado em `true`.
class SyncCoordinator {
  SyncCoordinator(this._ref) {
    _attachSyncStream(_ref.read(syncServiceProvider));
    _ref.listen<SyncService>(syncServiceProvider, (_, next) {
      _attachSyncStream(next);
    });
  }

  final Ref _ref;
  StreamSubscription<DateTime>? _syncSub;
  Future<SyncNowOutcome>? _inFlightManualSync;

  void _bumpPendingSummary() {
    _ref.read(pendingSyncEpochProvider.notifier).state++;
  }

  void _attachSyncStream(SyncService service) {
    _syncSub?.cancel();
    _syncSub = service.onSyncCompleted.listen((completedAt) {
      // Atualiza badge de pendências e timestamp também em sincronizações de fundo (30s) (MED-10).
      if (!_ref.read(isSyncingNowProvider) &&
          _ref.read(authViewModelProvider).user != null &&
          !OfflineDemoSession.isActive) {
        _ref.read(lastSyncTimeProvider.notifier).state = completedAt;
        _bumpPendingSummary();
      }
    });
  }

  void dispose() {
    _syncSub?.cancel();
    _syncSub = null;
  }

  Future<PendingSyncSummary> syncAllPendingRecords() async {
    try {
      await _ref.read(syncServiceProvider).syncAll();
    } catch (_) {}

    _bumpPendingSummary();
    return computePendingSyncSummary(_ref.read(databaseProvider));
  }

  Future<SyncNowOutcome> syncWithServerNow() {
    // Reutiliza a execução já em andamento em vez de devolver falso sucesso com 0 itens (MED-10).
    final existing = _inFlightManualSync;
    if (existing != null) {
      return existing;
    }

    final future = _runManualSync();
    _inFlightManualSync = future;
    return future.whenComplete(() {
      if (identical(_inFlightManualSync, future)) {
        _inFlightManualSync = null;
      }
    });
  }

  Future<SyncNowOutcome> _runManualSync() async {
    _ref.read(isSyncingNowProvider.notifier).state = true;
    try {
      final result = await _ref.read(syncServiceProvider).syncNow();

      if (result.success) {
        _ref.read(lastSyncTimeProvider.notifier).state = result.syncedAt;
        // Incrementar sessionEpochProvider reconstrói todos os ViewModels e providers derivados
        // de sessão/prontuário de forma acíclica no Riverpod (sem CircularDependencyError).
        _ref.read(sessionEpochProvider.notifier).state++;
      }

      _bumpPendingSummary();
      final remaining = await computePendingSyncSummary(_ref.read(databaseProvider));

      return SyncNowOutcome(result: result, remainingPending: remaining);
    } finally {
      _ref.read(isSyncingNowProvider.notifier).state = false;
    }
  }

  Future<void> discardPendingLocalRecords() async {
    if (!OfflineDemoSession.isActive) {
      final currentUserId = _ref.read(authViewModelProvider).user?.id;
      if (currentUserId == null || currentUserId.isEmpty) {
        return;
      }
      final ownerId = await _ref.read(storageServiceProvider).getPendingQueueOwnerId();
      if (ownerId != null && ownerId.isNotEmpty && ownerId != currentUserId) {
        return;
      }
    }

    final db = _ref.read(databaseProvider);

    // 1. Remove arquivos locais órfãos de anexos ainda não enviados ao servidor (HIGH-23).
    final pendingAttachments = await (db.select(db.attachmentsLocal)
          ..where((t) => t.isSynced.equals(false) | t.pendingDeletion.equals(true)))
        .get();
    final filesToDelete = <String>[];
    for (final att in pendingAttachments) {
      if (!att.isSynced && !att.pendingDeletion) {
        final localPath = att.localPath;
        if (localPath != null &&
            localPath.isNotEmpty &&
            !_isRemoteAttachmentPath(localPath)) {
          filesToDelete.add(localPath);
        }
      }
    }

    // Identifica caches consolidados rx_<patientId>/cert_<patientId> contaminados por rascunhos descartados.
    final pendingOdontogramRows =
        await (db.select(db.odontogramLocal)..where((t) => t.isSynced.equals(false))).get();
    final affectedRxCacheKeys = <String>{};
    final affectedCertCacheKeys = <String>{};
    for (final row in pendingOdontogramRows) {
      if (row.patientId.startsWith('rx_pending_') || row.patientId.startsWith('cert_pending_')) {
        try {
          final decoded = jsonDecode(row.dataJson);
          if (decoded is Map) {
            final pid = decoded['patientId']?.toString().trim();
            if (pid != null && pid.isNotEmpty) {
              if (row.patientId.startsWith('rx_pending_')) {
                affectedRxCacheKeys.add('rx_$pid');
              } else {
                affectedCertCacheKeys.add('cert_$pid');
              }
            }
          }
        } catch (_) {}
      }
    }

    final allClinics = await db.select(db.clinicsLocal).get();
    final pendingClinics = allClinics.where(_isPendingClinicRow).toList();

    await db.transaction(() async {
      await (db.delete(db.odontogramLocal)..where((t) => t.isSynced.equals(false))).go();
      for (final cacheKey in {...affectedRxCacheKeys, ...affectedCertCacheKeys}) {
        await (db.delete(db.odontogramLocal)..where((t) => t.patientId.equals(cacheKey))).go();
      }
      await (db.delete(db.anamneseLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.evolutionsLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.treatmentItemsLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.patientsLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.appointmentsLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.waitListLocal)..where((t) => t.isSynced.equals(false))).go();

      // Descarta clínicas criadas offline ou remove a flag _pendingSync de edições pendentes.
      for (final clinic in pendingClinics) {
        final meta = _decodeClinicMeta(clinic.metadataJson) ?? <String, dynamic>{};
        if (meta['_pendingCreate'] == true) {
          await (db.delete(db.clinicsLocal)..where((t) => t.id.equals(clinic.id))).go();
        } else {
          meta.remove('_pendingSync');
          meta.remove('_pendingCreate');
          await (db.update(db.clinicsLocal)..where((t) => t.id.equals(clinic.id))).write(
            ClinicsLocalCompanion(
              metadataJson: Value(meta.isEmpty ? null : jsonEncode(meta)),
            ),
          );
        }
      }

      // Para anexos marcados para exclusão com URL remota preservada (/uploads, /Anexos/{id}/file ou http(s)),
      // cancela a exclusão pendente em vez de apagar o registro do cache; deleta os puramente locais/tombstones vazios.
      for (final att in pendingAttachments) {
        final path = att.localPath ?? '';
        final hasRemoteUrl = _isRemoteAttachmentPath(path);
        if (att.pendingDeletion && hasRemoteUrl && att.patientId.isNotEmpty) {
          await (db.update(db.attachmentsLocal)..where((t) => t.id.equals(att.id)))
              .write(const AttachmentsLocalCompanion(
            pendingDeletion: Value(false),
            isSynced: Value(true),
          ));
        } else {
          await (db.delete(db.attachmentsLocal)..where((t) => t.id.equals(att.id))).go();
        }
      }
      await (db.delete(db.auditLocal)..where((t) => t.isSynced.equals(false))).go();
    });

    // Nunca exclui arquivos originais do usuário: apenas cópias dentro do diretório privado de staging.
    if (!kIsWeb) {
      for (final path in filesToDelete) {
        try {
          if (!await AttachmentRepository.isInsideStagingDir(path)) continue;
          final file = File(path);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
    }

    // Limpa o proprietário da fila offline quando não restarem pendências;
    // _buildQueueOwnerCheck permite novos rascunhos da sessão atual com ownerId == null,
    // e logout()/handleSessionExpired()/login() carimbam o proprietário se surgirem novas pendências.
    final remaining = await computePendingSyncSummary(db);
    if (remaining.total == 0) {
      await _ref.read(storageServiceProvider).savePendingQueueOwnerId(null);
    }

    // Re-baixa silenciosamente registros já existentes no servidor caso tenham sido editados offline.
    if (!OfflineDemoSession.isActive && _ref.read(authViewModelProvider).user != null) {
      final now = DateTime.now();
      unawaited(Future.wait<void>([
        _ref
            .read(proceduresRepositoryProvider)
            .getClinics(onlyActive: false)
            .then<void>((_) {}, onError: (_) {}),
        _ref
            .read(patientRepositoryProvider)
            .getPatients(page: 1)
            .then<void>((_) {}, onError: (_) {}),
        _ref
            .read(appointmentRepositoryProvider)
            .getAppointments(
              start: now.subtract(const Duration(days: 365)),
              end: now.add(const Duration(days: 180)),
            )
            .then<void>((_) {}, onError: (_) {}),
      ]));
    }

    // Força recarga acíclica de todos os ViewModels abertos e do resumo de pendências (HIGH-23 / HIGH-25).
    _ref.read(sessionEpochProvider.notifier).state++;
    _bumpPendingSummary();
  }
}

final syncCoordinatorProvider = Provider<SyncCoordinator>((ref) {
  final coordinator = SyncCoordinator(ref);
  ref.onDispose(coordinator.dispose);
  return coordinator;
});

/// Dispara a sincronização de todas as tabelas offline pendentes com o servidor.
Future<PendingSyncSummary> syncAllPendingRecords(WidgetRef ref) {
  return ref.read(syncCoordinatorProvider).syncAllPendingRecords();
}

/// Sincroniza dados em tempo real entre computadores:
/// envia pendências locais, baixa todos os pacientes/agendamentos/clínicas/usuários do servidor,
/// reconecta o SignalR e atualiza todas as telas abertas.
Future<SyncNowOutcome> syncWithServerNow(WidgetRef ref) {
  return ref.read(syncCoordinatorProvider).syncWithServerNow();
}

/// Remove do cache SQLite local os registros pendentes (isSynced == false) que não puderam ser sincronizados.
Future<void> discardPendingLocalRecords(WidgetRef ref) {
  return ref.read(syncCoordinatorProvider).discardPendingLocalRecords();
}
