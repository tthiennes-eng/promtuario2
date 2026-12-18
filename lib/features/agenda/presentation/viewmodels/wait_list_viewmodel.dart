import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/core/providers/providers.dart';

/// Gerencia a lista de espera de atendimentos filtrada por clínica.
class WaitListViewModel extends StateNotifier<AsyncValue<List<WaitListEntry>>> {
  final Ref ref;
  final String clinicId;

  WaitListViewModel(this.ref, this.clinicId) : super(const AsyncValue.loading()) {
    _initRealtime();
    _init();
  }

  void _initRealtime() {
    _attachRealtime(ref.read(realtimeServiceProvider));
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      _attachRealtime(next);
    });
  }

  void _attachRealtime(RealtimeService realtime) {
    realtime.on('WaitListUpdated', (_) => refresh());
    realtime.on('AppointmentUpdated', (_) => refresh());
  }

  Future<void> _init() async {
    if (!mounted) return;
    final result = await AsyncValue.guard(() =>
      ref.read(waitListRepositoryProvider).getWaitListByClinic(clinicId)
    );
    if (!mounted) return;
    state = result;
  }

  Future<void> refresh() async => _init();

  Future<void> addEntry(WaitListEntry entry) async {
    final previous = state;
    try {
      await ref.read(waitListRepositoryProvider).addToWaitList(entry);
      final updated = await ref.read(waitListRepositoryProvider).getWaitListByClinic(clinicId);
      if (mounted) state = AsyncValue.data(updated);
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }

  Future<void> resolve(String id) async {
    final previous = state;
    try {
      await ref.read(waitListRepositoryProvider).resolveEntry(id);
      final updated = await ref.read(waitListRepositoryProvider).getWaitListByClinic(clinicId);
      if (mounted) state = AsyncValue.data(updated);
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }
}

final waitListViewModelProvider = StateNotifierProvider.family<WaitListViewModel, AsyncValue<List<WaitListEntry>>, String>((ref, clinicId) {
  return WaitListViewModel(ref, clinicId);
});
