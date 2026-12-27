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
  final KeepAliveLink Function()? _keepAlive;

  AttachmentViewModel(
    this.ref,
    this.patientId, {
    KeepAliveLink Function()? keepAlive,
  })  : _keepAlive = keepAlive,
        super(const AsyncValue.loading()) {
    _init();
  }

  Future<void> _init() async {
    if (!mounted) return;
    final repo = ref.read(attachmentRepositoryProvider);
    final result = await AsyncValue.guard(() => repo.getAttachments(patientId));
    if (!mounted) return;
    state = result;
  }

  Future<void> refresh() async => _init();

  void _invalidateSummary() {
    if (!mounted) return;
    ref.invalidate(prontuarioSummaryProvider(patientId));
    ref.invalidate(clinicalTimelineProvider(patientId));
  }

  Future<void> uploadFile(
    File file,
    AttachmentType type, {
    String? description,
    String? apiType,
  }) async {
    if (!mounted) return;
    final link = _keepAlive?.call();
    final repo = ref.read(attachmentRepositoryProvider);
    final previous = state;
    try {
      await repo.uploadAttachment(
        patientId,
        file,
        type,
        description: description,
        apiType: apiType,
      );
      if (!mounted) return;
      final updated = await repo.getAttachments(patientId);
      if (mounted) {
        state = AsyncValue.data(updated);
        _invalidateSummary();
      }
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    } finally {
      link?.close();
    }
  }

  Future<void> removeAttachment(String id) async {
    if (!mounted) return;
    final link = _keepAlive?.call();
    final repo = ref.read(attachmentRepositoryProvider);
    final previous = state;
    try {
      await repo.deleteAttachment(id);
      if (!mounted) return;
      final updated = await repo.getAttachments(patientId);
      if (mounted) {
        state = AsyncValue.data(updated);
        _invalidateSummary();
      }
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    } finally {
      link?.close();
    }
  }
}

final attachmentViewModelProvider = StateNotifierProvider.autoDispose
    .family<AttachmentViewModel, AsyncValue<List<Attachment>>, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  ref.watch(attachmentRepositoryProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final notifier = AttachmentViewModel(ref, patientId, keepAlive: ref.keepAlive);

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
