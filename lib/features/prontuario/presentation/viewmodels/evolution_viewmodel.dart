import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/domain/entities/evolution.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';

/// Gerencia as evoluções clínicas dos pacientes.
class EvolutionViewModel extends StateNotifier<AsyncValue<List<Evolution>>> {
  final Ref ref;
  final String patientId;
  final KeepAliveLink Function()? _keepAlive;

  EvolutionViewModel(
    this.ref,
    this.patientId, {
    KeepAliveLink Function()? keepAlive,
  })  : _keepAlive = keepAlive,
        super(const AsyncValue.loading()) {
    _init();
  }

  Future<void> _init() async {
    if (!mounted) return;
    final repo = ref.read(prontuarioRepositoryProvider);
    final result = await AsyncValue.guard(() => repo.getEvolutions(patientId));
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
    String? studentId,
  }) async {
    if (!mounted) return;
    final link = _keepAlive?.call();
    try {
      final repo = ref.read(prontuarioRepositoryProvider);
      await repo.addEvolution(
        patientId,
        description,
        professorId,
        clinicId: clinicId,
        studentId: studentId,
      );
      if (!mounted) return;
      final result = await AsyncValue.guard(() => repo.getEvolutions(patientId));
      if (!mounted) return;
      state = result;
      _invalidateSummary();
    } finally {
      link?.close();
    }
  }

  Future<void> signEvolution(String evolutionId) async {
    if (!mounted) return;
    final link = _keepAlive?.call();
    try {
      final repo = ref.read(prontuarioRepositoryProvider);
      await repo.signEvolution(evolutionId);
      if (!mounted) return;
      final result = await AsyncValue.guard(() => repo.getEvolutions(patientId));
      if (!mounted) return;
      state = result;
      _invalidateSummary();
    } finally {
      link?.close();
    }
  }

  Future<void> deleteEvolution(String evolutionId) async {
    if (!mounted) return;
    final link = _keepAlive?.call();
    try {
      final repo = ref.read(prontuarioRepositoryProvider);
      await repo.deleteEvolution(evolutionId);
      if (!mounted) return;
      final result = await AsyncValue.guard(() => repo.getEvolutions(patientId));
      if (!mounted) return;
      state = result;
      _invalidateSummary();
    } finally {
      link?.close();
    }
  }
}

final evolutionViewModelProvider = StateNotifierProvider.autoDispose
    .family<EvolutionViewModel, AsyncValue<List<Evolution>>, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  ref.watch(prontuarioRepositoryProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final notifier = EvolutionViewModel(ref, patientId, keepAlive: ref.keepAlive);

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
