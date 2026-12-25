import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/domain/entities/prescription.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';

/// Gerencia documentos (atestados/receitas) com sincronização imediata após salvamento.
class DocumentsViewModel extends StateNotifier<AsyncValue<List<dynamic>>> {
  DocumentsViewModel(
    this.ref,
    this.patientId, {
    KeepAliveLink Function()? keepAlive,
  })  : _keepAlive = keepAlive,
        super(const AsyncValue.loading()) {
    _fetchDocuments();
  }

  final Ref ref;
  final String patientId;
  final KeepAliveLink Function()? _keepAlive;

  Future<void> _fetchDocuments() async {
    if (!mounted) return;
    final repo = ref.read(prontuarioRepositoryProvider);
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() => _fetchDocumentsInternal(repo));
    if (!mounted) return;
    state = result;
  }

  Future<void> refresh() async => _fetchDocuments();

  void _invalidateSummary() {
    if (!mounted) return;
    ref.invalidate(prontuarioSummaryProvider(patientId));
    ref.invalidate(clinicalTimelineProvider(patientId));
  }

  Future<void> emitPrescription(Prescription prescription) async {
    if (!mounted) return;
    final link = _keepAlive?.call();
    try {
      final repo = ref.read(prontuarioRepositoryProvider);
      await repo.createPrescription(prescription);
      if (!mounted) return;
      final result = await AsyncValue.guard(() => _fetchDocumentsInternal(repo));
      if (!mounted) return;
      state = result;
      _invalidateSummary();
    } finally {
      link?.close();
    }
  }

  Future<void> emitCertificate(MedicalCertificate certificate) async {
    if (!mounted) return;
    final link = _keepAlive?.call();
    try {
      final repo = ref.read(prontuarioRepositoryProvider);
      await repo.createCertificate(certificate);
      if (!mounted) return;
      final result = await AsyncValue.guard(() => _fetchDocumentsInternal(repo));
      if (!mounted) return;
      state = result;
      _invalidateSummary();
    } finally {
      link?.close();
    }
  }

  Future<List<dynamic>> _fetchDocumentsInternal(dynamic repo) async {
    final p = await repo.getPrescriptionHistory(patientId);
    final c = await repo.getCertificateHistory(patientId);
    return [...p, ...c];
  }
}

final documentsViewModelProvider = StateNotifierProvider.autoDispose
    .family<DocumentsViewModel, AsyncValue<List<dynamic>>, String>((ref, patientId) {
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  ref.watch(prontuarioRepositoryProvider);
  final realtime = ref.watch(realtimeServiceProvider);
  final notifier = DocumentsViewModel(ref, patientId, keepAlive: ref.keepAlive);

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
