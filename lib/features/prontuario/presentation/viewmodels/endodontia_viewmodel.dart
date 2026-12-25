import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';

class EndodontiaViewModel extends StateNotifier<AsyncValue<Map<String, dynamic>?>> {
  final Ref ref;
  final String patientId;
  final KeepAliveLink Function()? _keepAlive;

  EndodontiaViewModel(this.ref, this.patientId, {KeepAliveLink Function()? keepAlive})
      : _keepAlive = keepAlive,
        super(const AsyncValue.loading()) {
    load();
  }

  static const _sheetPrefixes = [
    'anamnese_',
    'extraoral_',
    'intraoral_',
    'odontopediatria_',
    'endodontia_',
    'ppr_',
    'dtm_',
    'pressao_arterial_',
    'odontograma_dentes_',
    'oclusal_',
    'tcle_',
    'encaminhamentos_',
  ];

  String get basePatientId {
    for (final prefix in _sheetPrefixes) {
      if (patientId.startsWith(prefix)) {
        return patientId.substring(prefix.length);
      }
    }
    return patientId;
  }

  Future<void> load() async {
    if (!mounted) return;
    final repo = ref.read(prontuarioRepositoryProvider);
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() => repo.getEndodontia(patientId));
    if (!mounted) return;
    state = result;
  }

  Future<void> save(Map<String, dynamic> data) async {
    final link = _keepAlive?.call();
    try {
      final repo = ref.read(prontuarioRepositoryProvider);
      await repo.saveEndodontia(patientId, data);
      if (!mounted) return;
      state = AsyncValue.data(data);
      final baseId = basePatientId;
      ref.invalidate(prontuarioSummaryProvider(baseId));
      ref.invalidate(clinicalTimelineProvider(baseId));
    } finally {
      link?.close();
    }
  }
}

final endodontiaViewModelProvider = StateNotifierProvider.autoDispose
    .family<EndodontiaViewModel, AsyncValue<Map<String, dynamic>?>, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  ref.watch(prontuarioRepositoryProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final notifier = EndodontiaViewModel(ref, patientId, keepAlive: ref.keepAlive);
  final baseId = notifier.basePatientId;

  void onProntuarioUpdated(List<Object?>? args) {
    if (args != null && args.isNotEmpty && args.first is Map) {
      final payload = Map<String, dynamic>.from(args.first as Map);
      final updatedId = (payload['patientId'] ?? payload['PatientId'] ?? '').toString();
      if (updatedId.isNotEmpty && updatedId.toLowerCase() != baseId.toLowerCase()) {
        return;
      }
    }
    notifier.load();
  }

  realtime.on('ProntuarioUpdated', onProntuarioUpdated);
  ref.onDispose(() => realtime.off('ProntuarioUpdated', onProntuarioUpdated));

  return notifier;
});
