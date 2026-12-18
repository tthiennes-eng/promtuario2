import 'package:drift/drift.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/sync_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/statistical_studies_viewmodel.dart';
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
      patients + appointments + evolutions + sheets + treatmentItems + waitList + attachments + auditLogs;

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

  return PendingSyncSummary(
    patients: unsyncedPatients.length,
    appointments: unsyncedAppointments.length,
    evolutions: unsyncedEvolutions.length,
    sheets: unsyncedOdontograms.length + unsyncedAnamneses.length,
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
  SyncCoordinator(this._ref);
  final Ref _ref;

  Future<PendingSyncSummary> syncAllPendingRecords() async {
    try {
      await _ref.read(syncServiceProvider).syncAll();
    } catch (_) {}

    _ref.invalidate(pendingSyncSummaryProvider);
    _ref.invalidate(pendingSyncCountProvider);
    return await _ref.read(pendingSyncSummaryProvider.future);
  }

  Future<SyncNowOutcome> syncWithServerNow() async {
    if (_ref.read(isSyncingNowProvider)) {
      final pending = _ref.read(pendingSyncSummaryProvider).valueOrNull ?? const PendingSyncSummary();
      return SyncNowOutcome(
        result: SyncResult(success: true, syncedAt: DateTime.now()),
        remainingPending: pending,
      );
    }

    _ref.read(isSyncingNowProvider.notifier).state = true;
    try {
      final result = await _ref.read(syncServiceProvider).syncNow();

      if (result.success) {
        _ref.read(lastSyncTimeProvider.notifier).state = result.syncedAt;
        final role = _ref.read(authViewModelProvider).user?.role;
        final canAccessReports = role == UserRole.admin || role == UserRole.coordenador;
        // Atualiza imediatamente todas as telas/providers com os dados baixados do servidor
        _ref.invalidate(allAppointmentsProvider);
        _ref.invalidate(agendaRegistrationQueueProvider);
        _ref.invalidate(dashboardSummaryProvider);
        _ref.invalidate(statisticalStudiesProvider);
        _ref.invalidate(pendingApprovalsProvider);
        await Future.wait([
          _ref.read(patientViewModelProvider.notifier).refresh().catchError((_) {}),
          _ref.read(appointmentViewModelProvider.notifier).refresh().catchError((_) {}),
          _ref.read(clinicsViewModelProvider.notifier).refresh().catchError((_) {}),
          _ref.read(userManagementViewModelProvider.notifier).refresh().catchError((_) {}),
          if (canAccessReports)
            _ref.read(reportsViewModelProvider.notifier).refresh().catchError((_) {}),
        ]);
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
    await (db.delete(db.odontogramLocal)..where((t) => t.isSynced.equals(false))).go();
    await (db.delete(db.anamneseLocal)..where((t) => t.isSynced.equals(false))).go();
    await (db.delete(db.evolutionsLocal)..where((t) => t.isSynced.equals(false))).go();
    await (db.delete(db.treatmentItemsLocal)..where((t) => t.isSynced.equals(false))).go();
    await (db.delete(db.patientsLocal)..where((t) => t.isSynced.equals(false))).go();
    await (db.delete(db.appointmentsLocal)..where((t) => t.isSynced.equals(false))).go();
    await (db.delete(db.waitListLocal)..where((t) => t.isSynced.equals(false))).go();
    await (db.delete(db.attachmentsLocal)
          ..where((t) => t.isSynced.equals(false) | t.pendingDeletion.equals(true)))
        .go();
    await (db.delete(db.auditLocal)..where((t) => t.isSynced.equals(false))).go();

    _ref.invalidate(pendingSyncSummaryProvider);
    _ref.invalidate(pendingSyncCountProvider);
    _ref.invalidate(dashboardSummaryProvider);
    _ref.invalidate(statisticalStudiesProvider);
  }
}

final syncCoordinatorProvider = Provider<SyncCoordinator>((ref) => SyncCoordinator(ref));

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
