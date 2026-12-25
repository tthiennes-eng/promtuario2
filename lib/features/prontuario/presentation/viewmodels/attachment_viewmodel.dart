import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';

/// Gerencia anexos do prontuário (imagens, exames, etc).
class AttachmentViewModel extends StateNotifier<AsyncValue<List<Attachment>>> {
  final Ref ref;
  final String patientId;

  AttachmentViewModel(this.ref, this.patientId) : super(const AsyncValue.loading()) {
    _init();
  }

  Future<void> _init() async {
    if (!mounted) return;
    final result = await AsyncValue.guard(() =>
      ref.read(attachmentRepositoryProvider).getAttachments(patientId)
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

  Future<void> uploadFile(File file, AttachmentType type, {String? description}) async {
    final previous = state;
    try {
      await ref.read(attachmentRepositoryProvider).uploadAttachment(
        patientId,
        file,
        type,
        description: description,
      );
      final updated = await ref.read(attachmentRepositoryProvider).getAttachments(patientId);
      if (mounted) {
        state = AsyncValue.data(updated);
        _invalidateSummary();
      }
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }

  Future<void> removeAttachment(String id) async {
    final previous = state;
    try {
      await ref.read(attachmentRepositoryProvider).deleteAttachment(id);
      final updated = await ref.read(attachmentRepositoryProvider).getAttachments(patientId);
      if (mounted) {
        state = AsyncValue.data(updated);
        _invalidateSummary();
      }
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }
}

final attachmentViewModelProvider = StateNotifierProvider.autoDispose
    .family<AttachmentViewModel, AsyncValue<List<Attachment>>, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  ref.watch(attachmentRepositoryProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final notifier = AttachmentViewModel(ref, patientId);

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
