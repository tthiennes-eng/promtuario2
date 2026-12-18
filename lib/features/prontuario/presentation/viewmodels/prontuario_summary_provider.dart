import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';

final prontuarioSummaryProvider =
    FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, patientId) async {
  final realtime = ref.read(realtimeServiceProvider);
  void onProntuarioUpdated(List<Object?>? args) {
    if (args != null && args.isNotEmpty && args.first is Map) {
      final payload = Map<String, dynamic>.from(args.first as Map);
      final updatedId = (payload['patientId'] ?? payload['PatientId'] ?? '').toString();
      if (updatedId.isNotEmpty && updatedId.toLowerCase() != patientId.toLowerCase()) {
        return;
      }
    }
    ref.invalidateSelf();
    ref.invalidate(clinicalTimelineProvider(patientId));
  }

  realtime.on('ProntuarioUpdated', onProntuarioUpdated);
  ref.onDispose(() => realtime.off('ProntuarioUpdated', onProntuarioUpdated));

  return ref.read(prontuarioRepositoryProvider).getProntuarioSummary(patientId);
});

final clinicalTimelineProvider =
    FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, patientId) async {
  return ref.read(prontuarioRepositoryProvider).getClinicalTimeline(patientId);
});

final clinicalSheetHistoryProvider =
    FutureProvider.autoDispose.family<List<Map<String, dynamic>>, ({String patientId, String sheetType})>(
        (ref, params) async {
  return ref
      .read(prontuarioRepositoryProvider)
      .getClinicalSheetHistory(params.patientId, params.sheetType);
});
