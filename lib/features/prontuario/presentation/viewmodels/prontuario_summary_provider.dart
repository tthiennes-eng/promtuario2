import 'dart:async';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';

bool _matchesPatientEvent(List<Object?>? args, String patientId) {
  if (args == null || args.isEmpty || args.first is! Map) return true;
  final payload = Map<String, dynamic>.from(args.first as Map);
  final updatedId = (payload['patientId'] ?? payload['PatientId'] ?? '').toString();
  if (updatedId.isEmpty) return true;
  return updatedId.toLowerCase() == patientId.toLowerCase();
}

final prontuarioSummaryProvider =
    FutureProvider.autoDispose.family<Map<String, dynamic>, String>((ref, patientId) async {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final repo = ref.watch(prontuarioRepositoryProvider);

  void onProntuarioUpdated(List<Object?>? args) {
    if (!_matchesPatientEvent(args, patientId)) return;
    ref.invalidateSelf();
    ref.invalidate(clinicalTimelineProvider(patientId));
  }

  realtime.on('ProntuarioUpdated', onProntuarioUpdated);
  unawaited(realtime.joinPatientGroup(patientId));
  ref.onDispose(() {
    realtime.off('ProntuarioUpdated', onProntuarioUpdated);
    unawaited(realtime.leavePatientGroup(patientId));
  });

  return repo.getProntuarioSummary(patientId);
});

final clinicalTimelineProvider =
    FutureProvider.autoDispose.family<List<Map<String, dynamic>>, String>((ref, patientId) async {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final repo = ref.watch(prontuarioRepositoryProvider);

  void onProntuarioUpdated(List<Object?>? args) {
    if (!_matchesPatientEvent(args, patientId)) return;
    ref.invalidateSelf();
  }

  realtime.on('ProntuarioUpdated', onProntuarioUpdated);
  unawaited(realtime.joinPatientGroup(patientId));
  ref.onDispose(() {
    realtime.off('ProntuarioUpdated', onProntuarioUpdated);
    unawaited(realtime.leavePatientGroup(patientId));
  });

  return repo.getClinicalTimeline(patientId);
});

final clinicalSheetHistoryProvider =
    FutureProvider.autoDispose.family<List<Map<String, dynamic>>, ({String patientId, String sheetType})>(
        (ref, params) async {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  final repo = ref.watch(prontuarioRepositoryProvider);
  return repo.getClinicalSheetHistory(params.patientId, params.sheetType);
});
