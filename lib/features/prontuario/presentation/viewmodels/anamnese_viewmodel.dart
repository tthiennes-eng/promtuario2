import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/features/prontuario/domain/entities/anamnese.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';

/// Gerencia as anamneses dos pacientes.
class AnamneseViewModel extends StateNotifier<AsyncValue<List<Anamnese>>> {
  final Ref ref;
  final String patientId;

  AnamneseViewModel(this.ref, this.patientId) : super(const AsyncValue.loading()) {
    _init();
  }

  Future<void> _init() async {
    if (!mounted) return;
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() async {
      // Método sincronizado com a interface IProntuarioRepository
      return await ref.read(prontuarioRepositoryProvider).getAnamneses(patientId);
    });
    if (!mounted) return;
    state = result;
  }

  Future<void> refresh() async => _init();

  Future<void> saveAnamnese(Map<String, dynamic> responses) async {
    if (!mounted) return;
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() async {
      await ref.read(prontuarioRepositoryProvider).saveAnamnese(patientId, responses);
      if (mounted) {
        ref.invalidate(prontuarioSummaryProvider(patientId));
        ref.invalidate(clinicalTimelineProvider(patientId));
      }
      return await ref.read(prontuarioRepositoryProvider).getAnamneses(patientId);
    });
    if (!mounted) return;
    state = result;
  }
}

final anamneseViewModelProvider = StateNotifierProvider.family<AnamneseViewModel, AsyncValue<List<Anamnese>>, String>((ref, patientId) {
  return AnamneseViewModel(ref, patientId);
});
