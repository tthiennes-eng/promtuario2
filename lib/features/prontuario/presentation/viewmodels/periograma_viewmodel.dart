import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';

class PeriogramaViewModel extends StateNotifier<AsyncValue<Map<String, dynamic>?>> {
  final Ref ref;
  final String patientId;

  PeriogramaViewModel(this.ref, this.patientId) : super(const AsyncValue.loading()) {
    load();
  }

  Future<void> load() async {
    if (!mounted) return;
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() =>
      ref.read(prontuarioRepositoryProvider).getPeriograma(patientId)
    );
    if (!mounted) return;
    state = result;
  }

  Future<void> save(Map<String, dynamic> data) async {
    await ref.read(prontuarioRepositoryProvider).savePeriograma(patientId, data);
    if (!mounted) return;
    state = AsyncValue.data(data);
    ref.invalidate(prontuarioSummaryProvider(patientId));
    ref.invalidate(clinicalTimelineProvider(patientId));
  }
}

final periogramaViewModelProvider = StateNotifierProvider.family<PeriogramaViewModel, AsyncValue<Map<String, dynamic>?>, String>((ref, patientId) {
  return PeriogramaViewModel(ref, patientId);
});
