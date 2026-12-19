import 'dart:async';
import 'dart:io';
import 'package:drift/drift.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/sync_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/audit/presentation/viewmodels/audit_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/statistical_studies_viewmodel.dart';
import 'package:promt/features/notifications/presentation/viewmodels/notification_viewmodel.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/views/pending_approvals_screen.dart';
import 'package:promt/features/reports/presentation/viewmodels/reports_viewmodel.dart';
import 'package:promt/features/users/presentation/viewmodels/user_management_viewmodel.dart';

class PendingSyncSummary {
  final int patients;
  final int appointments;
  final int evolutions;
  final int sheets;
  final int treatmentItems;
  final int waitList;
  final int attachments;
  final int auditLogs;

  const PendingSyncSummary({
    this.patients = 0,
    this.appointments = 0,
    this.evolutions = 0,
    this.sheets = 0,
    this.treatmentItems = 0,
    this.waitList = 0,
    this.attachments = 0,
    this.auditLogs = 0,
  });

  int get total =>
      patients +
      appointments +
      evolutions +
      sheets +
      treatmentItems +
      waitList +
      attachments +
      auditLogs;

  String get breakdown {
    final parts = <String>[];
    if (patients > 0) parts.add('$patients paciente(s)');
    if (appointments > 0) parts.add('$appointments agendamento(s)');
    if (evolutions > 0) parts.add('$evolutions evolução(ões)');
    if (sheets > 0) parts.add('$sheets ficha(s) clínica(s)');
    if (treatmentItems > 0) parts.add('$treatmentItems item(ns) de plano');
    if (waitList > 0) parts.add('$waitList lista de espera');
    if (attachments > 0) parts.add('$attachments anexo(s)');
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

/// Detalha os registros pendentes de sincronização (isSynced == false) no SQLite local.
final pendingSyncSummaryProvider = FutureProvider.autoDispose<PendingSyncSummary>((ref) async {
  // Garante que o coordenador esteja ativo para escutar ciclos de sync em segundo plano (MED-10).
  ref.watch(syncCoordinatorProvider);
  ref.watch(sessionEpochProvider);

  final db = ref.watch(databaseProvider);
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
  );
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

  void _attachSyncStream(SyncService service) {
    _syncSub?.cancel();
    _syncSub = service.onSyncCompleted.listen((completedAt) {
      // Atualiza badge de pendências e timestamp também em sincronizações de fundo (30s) (MED-10).
      if (!_ref.read(isSyncingNowProvider) &&
          _ref.read(authViewModelProvider).user != null &&
          !OfflineDemoSession.isActive) {
        _ref.read(lastSyncTimeProvider.notifier).state = completedAt;
        _ref.invalidate(pendingSyncSummaryProvider);
        _ref.invalidate(pendingSyncCountProvider);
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

    _ref.invalidate(pendingSyncSummaryProvider);
    _ref.invalidate(pendingSyncCountProvider);
    return await _ref.read(pendingSyncSummaryProvider.future);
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
        // Incrementa a época da sessão para recarregar providers clínicos .autoDispose (HIGH-25).
        _ref.read(sessionEpochProvider.notifier).state++;

        final role = _ref.read(authViewModelProvider).user?.role;
        final canAccessReports = role == UserRole.admin || role == UserRole.coordenador;
        final isAdmin = role == UserRole.admin;

        // Invalida caches derivados sem disparar pulls HTTP duplicados para as mesmas tabelas (MED-10).
        _ref.invalidate(allAppointmentsProvider);
        _ref.invalidate(agendaRegistrationQueueProvider);
        _ref.invalidate(dashboardSummaryProvider);
        _ref.invalidate(statisticalStudiesProvider);
        _ref.invalidate(pendingApprovalsProvider);
        _ref.invalidate(patientViewModelProvider);
        _ref.invalidate(appointmentViewModelProvider);
        _ref.invalidate(clinicsViewModelProvider);
        _ref.invalidate(userManagementViewModelProvider);
        _ref.invalidate(notificationViewModelProvider);
        if (isAdmin) {
          _ref.invalidate(auditViewModelProvider);
        }
        if (canAccessReports) {
          _ref.invalidate(reportsViewModelProvider);
        }
      }

      _ref.invalidate(pendingSyncSummaryProvider);
      _ref.invalidate(pendingSyncCountProvider);
      final remaining = await _ref.read(pendingSyncSummaryProvider.future);

      return SyncNowOutcome(result: result, remainingPending: remaining);
    } finally {
      _ref.read(isSyncingNowProvider.notifier).state = false;
    }
  }

  Future<void> discardPendingLocalRecords() async {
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
            !localPath.startsWith('http://') &&
            !localPath.startsWith('https://') &&
            !localPath.startsWith('/uploads')) {
          filesToDelete.add(localPath);
        }
      }
    }

    await db.transaction(() async {
      await (db.delete(db.odontogramLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.anamneseLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.evolutionsLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.treatmentItemsLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.patientsLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.appointmentsLocal)..where((t) => t.isSynced.equals(false))).go();
      await (db.delete(db.waitListLocal)..where((t) => t.isSynced.equals(false))).go();

      // Para anexos marcados para exclusão com URL remota preservada, cancela a exclusão
      // pendente em vez de apagar o registro do cache; deleta os puramente locais/tombstones vazios.
      for (final att in pendingAttachments) {
        final path = att.localPath ?? '';
        final hasRemoteUrl = path.startsWith('http://') ||
            path.startsWith('https://') ||
            path.startsWith('/uploads');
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

    if (!kIsWeb) {
      for (final path in filesToDelete) {
        try {
          final file = File(path);
          if (await file.exists()) {
            await file.delete();
          }
        } catch (_) {}
      }
    }

    // Re-baixa silenciosamente registros já existentes no servidor caso tenham sido editados offline.
    if (!OfflineDemoSession.isActive && _ref.read(authViewModelProvider).user != null) {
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
            .getAppointments(start: DateTime(2000), end: DateTime(2100))
            .then<void>((_) {}, onError: (_) {}),
      ]));
    }

    // Força recarga de todos os ViewModels abertos (HIGH-23 / HIGH-25).
    _ref.read(sessionEpochProvider.notifier).state++;
    _ref.invalidate(pendingSyncSummaryProvider);
    _ref.invalidate(pendingSyncCountProvider);
    _ref.invalidate(dashboardSummaryProvider);
    _ref.invalidate(statisticalStudiesProvider);
    _ref.invalidate(pendingApprovalsProvider);
    _ref.invalidate(allAppointmentsProvider);
    _ref.invalidate(agendaRegistrationQueueProvider);
    _ref.invalidate(patientViewModelProvider);
    _ref.invalidate(appointmentViewModelProvider);
    _ref.invalidate(clinicsViewModelProvider);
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
