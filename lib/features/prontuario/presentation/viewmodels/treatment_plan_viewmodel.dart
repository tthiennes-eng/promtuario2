import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:uuid/uuid.dart';

class TreatmentPlanViewModel extends StateNotifier<AsyncValue<List<TreatmentPlan>>> {
  final Ref _ref;
  final String _patientId;

  TreatmentPlanViewModel(this._ref, this._patientId) : super(const AsyncValue.loading()) {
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

  Future<TreatmentItem> addItem(TreatmentItem item) async {
    final currentState = state.valueOrNull ?? [];
    if (mounted) state = const AsyncValue.loading();

    final result = await AsyncValue.guard(() async {
      final repo = _ref.read(prontuarioRepositoryProvider);

      if (currentState.isEmpty) {
        final plan = TreatmentPlan(
          id: const Uuid().v4(),
          patientId: _patientId,
          description: 'Plano de tratamento',
          items: [item],
          status: TreatmentPlanStatus.draft,
          createdAt: DateTime.now(),
        );
        await repo.saveTreatmentPlan(plan);
      } else {
        final plan = currentState.first;
        final updatedPlan = plan.copyWith(items: [...plan.items, item]);
        await repo.saveTreatmentPlan(updatedPlan);
      }
      return repo.getTreatmentPlans(_patientId);
    });

    if (result is AsyncError) {
      if (mounted) state = AsyncValue.data(currentState);
      throw result.error!;
    }
    if (mounted) state = result;
    final plans = result.valueOrNull ?? const <TreatmentPlan>[];
    if (plans.isNotEmpty) {
      final savedItems = plans.first.items;
      for (final saved in savedItems) {
        if (saved.id == item.id) return saved;
      }
      final prevIds = currentState.isNotEmpty
          ? currentState.first.items.map((i) => i.id).toSet()
          : const <String>{};
      for (final saved in savedItems.reversed) {
        if (!prevIds.contains(saved.id) &&
            saved.procedureName.trim().toLowerCase() == item.procedureName.trim().toLowerCase() &&
            saved.toothNumber == item.toothNumber) {
          return saved;
        }
      }
    }
    return item;
  }

  Future<void> updateItemStatus(String planId, String itemId, TreatmentItemStatus status) async {
    final currentState = state.valueOrNull ?? [];
    final apiStatus = switch (status) {
      TreatmentItemStatus.pending => 'Pending',
      TreatmentItemStatus.inProgress => 'InProgress',
      TreatmentItemStatus.completed => 'Completed',
      TreatmentItemStatus.canceled => 'Cancelled',
    };
    final result = await AsyncValue.guard(() async {
      final repo = _ref.read(prontuarioRepositoryProvider);
      await repo.updateTreatmentItemStatus(planId, itemId, apiStatus);
      return repo.getTreatmentPlans(_patientId);
    });
    if (result is AsyncError) {
      if (mounted) state = AsyncValue.data(currentState);
      throw result.error!;
    }
    if (mounted) state = result;
  }

  Future<void> approvePlan(String planId) async {
    final currentState = state.valueOrNull ?? [];
    final result = await AsyncValue.guard(() async {
      final repo = _ref.read(prontuarioRepositoryProvider);
      await repo.approveTreatmentPlan(planId);
      return repo.getTreatmentPlans(_patientId);
    });
    if (result is AsyncError) {
      if (mounted) state = AsyncValue.data(currentState);
      throw result.error!;
    }
    if (mounted) state = result;
  }

  Future<void> removeItem(String planId, String itemId) async {
    final currentState = state.valueOrNull ?? [];
    final result = await AsyncValue.guard(() async {
      final repo = _ref.read(prontuarioRepositoryProvider);
      await repo.removeTreatmentItem(planId, itemId);
      return repo.getTreatmentPlans(_patientId);
    });
    if (result is AsyncError) {
      if (mounted) state = AsyncValue.data(currentState);
      throw result.error!;
    }
    if (mounted) state = result;
  }
}

final treatmentPlanViewModelProvider = StateNotifierProvider.family<TreatmentPlanViewModel, AsyncValue<List<TreatmentPlan>>, String>((ref, patientId) {
  return TreatmentPlanViewModel(ref, patientId);
});
