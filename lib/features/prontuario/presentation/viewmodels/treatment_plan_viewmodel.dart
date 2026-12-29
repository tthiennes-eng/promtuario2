import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';
import 'package:uuid/uuid.dart';

class TreatmentPlanViewModel extends StateNotifier<AsyncValue<List<TreatmentPlan>>> {
  final Ref _ref;
  final String _patientId;
  final KeepAliveLink Function()? _keepAlive;

  TreatmentPlanViewModel(
    this._ref,
    this._patientId, {
    KeepAliveLink Function()? keepAlive,
  })  : _keepAlive = keepAlive,
        super(const AsyncValue.loading()) {
    _init();
  }

  Future<void> _init() async {
    if (!mounted) return;
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() => _ref.read(prontuarioRepositoryProvider).getTreatmentPlans(_patientId));
    if (!mounted) return;
    state = result;
  }

  Future<void> refresh() async => _init();

  void _invalidateSummary() {
    if (!mounted) return;
    _ref.invalidate(prontuarioSummaryProvider(_patientId));
    _ref.invalidate(clinicalTimelineProvider(_patientId));
  }

  Future<TreatmentItem> addItem(TreatmentItem item, {String? studentId}) async {
    final link = _keepAlive?.call();
    try {
      final repo = _ref.read(prontuarioRepositoryProvider);
      // CRÍTICO: se o provider .autoDispose acabou de ser criado (ex.: chamado direto do Odontograma)
      // e ainda está em loading, carrega os planos existentes antes de mesclar para nunca sobrescrever
      // nem apagar procedimentos anteriores salvos offline/demo.
      final List<TreatmentPlan> currentState = state.hasValue
          ? (state.valueOrNull ?? const <TreatmentPlan>[])
          : await repo.getTreatmentPlans(_patientId);
      if (mounted) state = const AsyncValue.loading();

      final result = await AsyncValue.guard(() async {
        // CRIT-12: Nunca anexa nem reenvia UUIDs de itens de um plano já concluído ou cancelado.
        // Somente planos abertos (Draft, Approved, InProgress) podem receber novos itens;
        // caso contrário, cria-se um novo plano contendo exclusivamente o novo item.
        TreatmentPlan? openPlan;
        for (final candidate in currentState) {
          if (candidate.status != TreatmentPlanStatus.completed &&
              candidate.status != TreatmentPlanStatus.canceled) {
            openPlan = candidate;
            break;
          }
        }

        if (openPlan == null) {
          final plan = TreatmentPlan(
            id: const Uuid().v4(),
            patientId: _patientId,
            description: currentState.isEmpty
                ? 'Plano de tratamento'
                : 'Plano de tratamento #${currentState.length + 1}',
            items: [item],
            status: TreatmentPlanStatus.draft,
            createdAt: DateTime.now(),
          );
          await repo.saveTreatmentPlan(plan, studentId: studentId);
        } else {
          final updatedPlan = openPlan.copyWith(items: [...openPlan.items, item]);
          await repo.saveTreatmentPlan(updatedPlan, studentId: studentId);
        }
        return repo.getTreatmentPlans(_patientId);
      });

      if (result is AsyncError) {
        if (mounted) state = AsyncValue.data(currentState);
        throw result.error!;
      }
      if (mounted) {
        state = result;
        _invalidateSummary();
      }
      final plans = result.valueOrNull ?? const <TreatmentPlan>[];
      if (plans.isNotEmpty) {
        for (final plan in plans) {
          for (final saved in plan.items) {
            if (saved.id == item.id) return saved;
          }
        }
        final prevIds = currentState
            .expand((p) => p.items.map((i) => i.id))
            .toSet();
        for (final plan in plans) {
          for (final saved in plan.items.reversed) {
            if (!prevIds.contains(saved.id) &&
                saved.procedureName.trim().toLowerCase() == item.procedureName.trim().toLowerCase() &&
                saved.toothNumber == item.toothNumber) {
              return saved;
            }
          }
        }
      }
      return item;
    } finally {
      link?.close();
    }
  }

  Future<void> updateItemStatus(String planId, String itemId, TreatmentItemStatus status) async {
    final link = _keepAlive?.call();
    try {
      final currentState = state.valueOrNull ?? [];
      final apiStatus = switch (status) {
        TreatmentItemStatus.pending => 'Pending',
        TreatmentItemStatus.inProgress => 'InProgress',
        TreatmentItemStatus.completed => 'Completed',
        TreatmentItemStatus.canceled => 'Cancelled',
      };
      final repo = _ref.read(prontuarioRepositoryProvider);
      final result = await AsyncValue.guard(() async {
        await repo.updateTreatmentItemStatus(planId, itemId, apiStatus);
        return repo.getTreatmentPlans(_patientId);
      });
      if (result is AsyncError) {
        if (mounted) state = AsyncValue.data(currentState);
        throw result.error!;
      }
      if (mounted) {
        state = result;
        _invalidateSummary();
      }
    } finally {
      link?.close();
    }
  }

  Future<void> approvePlan(String planId) async {
    final link = _keepAlive?.call();
    try {
      final currentState = state.valueOrNull ?? [];
      final repo = _ref.read(prontuarioRepositoryProvider);
      final result = await AsyncValue.guard(() async {
        await repo.approveTreatmentPlan(planId);
        return repo.getTreatmentPlans(_patientId);
      });
      if (result is AsyncError) {
        if (mounted) state = AsyncValue.data(currentState);
        throw result.error!;
      }
      if (mounted) {
        state = result;
        _invalidateSummary();
      }
    } finally {
      link?.close();
    }
  }

  Future<void> removeItem(String planId, String itemId) async {
    final link = _keepAlive?.call();
    try {
      final currentState = state.valueOrNull ?? [];
      final repo = _ref.read(prontuarioRepositoryProvider);
      final result = await AsyncValue.guard(() async {
        await repo.removeTreatmentItem(planId, itemId);
        return repo.getTreatmentPlans(_patientId);
      });
      if (result is AsyncError) {
        if (mounted) state = AsyncValue.data(currentState);
        throw result.error!;
      }
      if (mounted) {
        state = result;
        _invalidateSummary();
      }
    } finally {
      link?.close();
    }
  }
}

final treatmentPlanViewModelProvider = StateNotifierProvider.autoDispose
    .family<TreatmentPlanViewModel, AsyncValue<List<TreatmentPlan>>, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  ref.watch(prontuarioRepositoryProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final notifier = TreatmentPlanViewModel(ref, patientId, keepAlive: ref.keepAlive);

  void onProntuarioUpdated(List<Object?>? args) {
    if (args != null && args.isNotEmpty && args.first is Map) {
      final payload = Map<String, dynamic>.from(args.first as Map);
      final updatedId = (payload['patientId'] ?? payload['PatientId'] ?? '').toString();
      if (updatedId.isNotEmpty && updatedId.toLowerCase() != patientId.toLowerCase()) {
        return;
      }
    }
    notifier.refresh();
  }

  realtime.on('ProntuarioUpdated', onProntuarioUpdated);
  ref.onDispose(() => realtime.off('ProntuarioUpdated', onProntuarioUpdated));

  return notifier;
});
