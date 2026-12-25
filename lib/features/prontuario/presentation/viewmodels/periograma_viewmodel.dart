import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';

class PeriogramaViewModel extends StateNotifier<AsyncValue<Map<String, dynamic>?>> {
  final Ref ref;
  final String patientId;
  final KeepAliveLink Function()? _keepAlive;

  PeriogramaViewModel(this.ref, this.patientId, {KeepAliveLink Function()? keepAlive})
      : _keepAlive = keepAlive,
        super(const AsyncValue.loading()) {
    load();
  }

  Future<void> load() async {
    if (!mounted) return;
    final repo = ref.read(prontuarioRepositoryProvider);
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() => repo.getPeriograma(patientId));
    if (!mounted) return;
    state = result;
  }

  Future<void> save(Map<String, dynamic> data) async {
    final link = _keepAlive?.call();
    try {
      final repo = ref.read(prontuarioRepositoryProvider);
      await repo.savePeriograma(patientId, data);
      if (!mounted) return;
      state = AsyncValue.data(data);
      ref.invalidate(prontuarioSummaryProvider(patientId));
      ref.invalidate(clinicalTimelineProvider(patientId));
    } finally {
      link?.close();
    }
  }
}

final periogramaViewModelProvider = StateNotifierProvider.autoDispose
    .family<PeriogramaViewModel, AsyncValue<Map<String, dynamic>?>, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  ref.watch(prontuarioRepositoryProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final notifier = PeriogramaViewModel(ref, patientId, keepAlive: ref.keepAlive);

  void onProntuarioUpdated(List<Object?>? args) {
    if (args != null && args.isNotEmpty && args.first is Map) {
      final payload = Map<String, dynamic>.from(args.first as Map);
      final updatedId = (payload['patientId'] ?? payload['PatientId'] ?? '').toString();
      if (updatedId.isNotEmpty && updatedId.toLowerCase() != patientId.toLowerCase()) {
        return;
      }
    }
    notifier.load();
  }

  realtime.on('ProntuarioUpdated', onProntuarioUpdated);
  ref.onDispose(() => realtime.off('ProntuarioUpdated', onProntuarioUpdated));

  return notifier;
});
