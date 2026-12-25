import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/domain/entities/evolution.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';

/// Gerencia as evoluções clínicas dos pacientes.
class EvolutionViewModel extends StateNotifier<AsyncValue<List<Evolution>>> {
  final Ref ref;
  final String patientId;

  EvolutionViewModel(this.ref, this.patientId) : super(const AsyncValue.loading()) {
    _init();
  }

  Future<void> _init() async {
    final result = await AsyncValue.guard(() =>
      ref.read(prontuarioRepositoryProvider).getEvolutions(patientId)
    );
    if (!mounted) return;
    state = result;
  }

  Future<void> refresh() async => _init();

  void _invalidateSummary() {
    if (!mounted) return;
    ref.invalidate(prontuarioSummaryProvider(patientId));
    ref.invalidate(clinicalTimelineProvider(patientId));
  }

  Future<void> addEvolution(
    String description,
    String professorId, {
    String? clinicId,
  }) async {
    await ref.read(prontuarioRepositoryProvider).addEvolution(
      patientId,
      description,
      professorId,
      clinicId: clinicId,
    );
    final result = await AsyncValue.guard(() =>
      ref.read(prontuarioRepositoryProvider).getEvolutions(patientId)
    );
    if (!mounted) return;
    state = result;
    _invalidateSummary();
  }

  Future<void> signEvolution(String evolutionId) async {
    await ref.read(prontuarioRepositoryProvider).signEvolution(evolutionId);
    final result = await AsyncValue.guard(() =>
      ref.read(prontuarioRepositoryProvider).getEvolutions(patientId)
    );
    if (!mounted) return;
    state = result;
    _invalidateSummary();
  }

  Future<void> deleteEvolution(String evolutionId) async {
    await ref.read(prontuarioRepositoryProvider).deleteEvolution(evolutionId);
    final result = await AsyncValue.guard(() =>
      ref.read(prontuarioRepositoryProvider).getEvolutions(patientId)
    );
    if (!mounted) return;
    state = result;
    _invalidateSummary();
  }
}

final evolutionViewModelProvider = StateNotifierProvider.autoDispose
    .family<EvolutionViewModel, AsyncValue<List<Evolution>>, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  ref.watch(prontuarioRepositoryProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final notifier = EvolutionViewModel(ref, patientId);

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
