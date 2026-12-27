import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';

/// Gerencia o prontuário eletrônico com suporte a faces de dentes independentes.
class ProntuarioViewModel extends StateNotifier<AsyncValue<Odontogram?>> {
  final Ref ref;
  final String patientId;
  final KeepAliveLink Function()? _keepAlive;
  int _saveEpoch = 0;
  Future<void> _saveQueue = Future.value();

  ProntuarioViewModel(
    this.ref,
    this.patientId, {
    KeepAliveLink Function()? keepAlive,
  })  : _keepAlive = keepAlive,
        super(const AsyncValue.loading()) {
    _fetchOdontogram();
  }

  Future<void> _fetchOdontogram() async {
    if (!mounted) return;
    final repo = ref.read(prontuarioRepositoryProvider);
    final result = await AsyncValue.guard(() => repo.getOdontogram(patientId));
    if (!mounted) return;
    state = result;
  }

  Future<void> refresh() async => _fetchOdontogram();

  /// Atualiza a condição das faces especificadas preservando as demais condições do dente.
  /// Aplica atualização otimista imediata e serializa gravações para evitar sobrescrita em cliques rápidos.
  Future<void> updateToothCondition(ToothCondition newCondition) async {
    if (!mounted) return;
    final current = state.valueOrNull;
    if (current == null || newCondition.surfaces.isEmpty) return;

    final link = _keepAlive?.call();
    try {
      final repo = ref.read(prontuarioRepositoryProvider);
      final List<ToothCondition> updatedTeeth = List.from(current.teeth);
      final surfacesToUpdate = newCondition.surfaces.toSet();

      // 1. Remove as faces atualizadas (e equivalentes palatal/lingual) de qualquer registro existente deste dente
      for (int i = 0; i < updatedTeeth.length; i++) {
        if (updatedTeeth[i].toothNumber == newCondition.toothNumber) {
          final remaining = updatedTeeth[i]
              .surfaces
              .where((s) => !surfacesToUpdate.any((target) => surfacesEquivalent(s, target)))
              .toList();
          if (remaining.length != updatedTeeth[i].surfaces.length) {
            if (remaining.isEmpty) {
              updatedTeeth.removeAt(i);
              i--;
            } else {
              updatedTeeth[i] = updatedTeeth[i].copyWith(surfaces: remaining);
            }
          }
        }
      }

      // 2. Adiciona a nova condição se não for "Hígido"
      if (newCondition.condition != ConditionType.healthy) {
        updatedTeeth.add(newCondition);
      }

      final updated = current.copyWith(
        teeth: updatedTeeth,
        updatedAt: DateTime.now(),
      );

      final myEpoch = ++_saveEpoch;
      if (mounted) {
        state = AsyncValue.data(updated);
      }

      final prevQueue = _saveQueue;
      Future<void> runSave() async {
        await prevQueue.catchError((_) {});
        try {
          await repo.saveOdontogram(updated);
          if (!mounted) return;
          ref.invalidate(prontuarioSummaryProvider(patientId));
          ref.invalidate(clinicalTimelineProvider(patientId));
        } catch (_) {
          if (mounted && _saveEpoch == myEpoch) {
            state = AsyncValue.data(current);
          }
          rethrow;
        }
      }

      final saveFuture = runSave();
      _saveQueue = saveFuture.catchError((_) {});
      await saveFuture;
    } finally {
      link?.close();
    }
  }
}

final prontuarioViewModelProvider = StateNotifierProvider.autoDispose
    .family<ProntuarioViewModel, AsyncValue<Odontogram?>, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  ref.watch(prontuarioRepositoryProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final notifier = ProntuarioViewModel(ref, patientId, keepAlive: ref.keepAlive);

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
