import 'dart:io';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';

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
      if (mounted) state = AsyncValue.data(updated);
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
      if (mounted) state = AsyncValue.data(updated);
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }
}

final attachmentViewModelProvider = StateNotifierProvider.family<AttachmentViewModel, AsyncValue<List<Attachment>>, String>((ref, patientId) {
  return AttachmentViewModel(ref, patientId);
});
