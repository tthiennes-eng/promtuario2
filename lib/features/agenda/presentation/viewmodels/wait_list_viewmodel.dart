import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/core/providers/providers.dart';

/// Gerencia a lista de espera de atendimentos filtrada por clínica.
class WaitListViewModel extends StateNotifier<AsyncValue<List<WaitListEntry>>> {
  final Ref ref;
  final String clinicId;

  WaitListViewModel(this.ref, this.clinicId) : super(const AsyncValue.loading()) {
    _initRealtime();
    _init();
  }

  RealtimeService? _attachedRealtime;

  void _initRealtime() {
    _attachRealtime(ref.read(realtimeServiceProvider));
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      _attachRealtime(next);
    });
  }

  void _onRealtimeEvent(List<Object?>? _) {
    if (!mounted) return;
    refresh();
  }

  void _detachRealtime() {
    final rt = _attachedRealtime;
    if (rt == null) return;
    rt.off('WaitListUpdated', _onRealtimeEvent);
    rt.off('AppointmentUpdated', _onRealtimeEvent);
    rt.off('PatientDeleted', _onRealtimeEvent);
    _attachedRealtime = null;
  }

  void _attachRealtime(RealtimeService realtime) {
    _detachRealtime();
    _attachedRealtime = realtime;
    realtime.on('WaitListUpdated', _onRealtimeEvent);
    realtime.on('AppointmentUpdated', _onRealtimeEvent);
    realtime.on('PatientDeleted', _onRealtimeEvent);
  }

  @override
  void dispose() {
    _detachRealtime();
    super.dispose();
  }

  Future<List<WaitListEntry>> _fetchEntries() {
    final repo = ref.read(waitListRepositoryProvider);
    if (clinicId.trim().isEmpty) {
      return repo.getAllActiveWaitList();
    }
    return repo.getWaitListByClinic(clinicId);
  }

  Future<void> _init() async {
    if (!mounted) return;
    final result = await AsyncValue.guard(_fetchEntries);
    if (!mounted) return;
    state = result;
  }

  Future<void> refresh() async => _init();

  Future<void> addEntry(WaitListEntry entry) async {
    final previous = state;
    try {
      await ref.read(waitListRepositoryProvider).addToWaitList(entry);
      if (!mounted) return;
      final updated = await _fetchEntries();
      if (mounted) state = AsyncValue.data(updated);
      if (clinicId.trim().isEmpty && entry.clinicId.isNotEmpty) {
        ref.invalidate(waitListViewModelProvider(entry.clinicId));
      } else if (clinicId.trim().isNotEmpty) {
        ref.invalidate(waitListViewModelProvider(''));
      }
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }

  Future<void> resolve(String id, {String? entryClinicId}) async {
    final previous = state;
    try {
      await ref.read(waitListRepositoryProvider).resolveEntry(id);
      if (!mounted) return;
      final updated = await _fetchEntries();
      if (mounted) state = AsyncValue.data(updated);
      if (clinicId.trim().isEmpty && entryClinicId != null && entryClinicId.isNotEmpty) {
        ref.invalidate(waitListViewModelProvider(entryClinicId));
      } else if (clinicId.trim().isNotEmpty) {
        ref.invalidate(waitListViewModelProvider(''));
      }
    } catch (_) {
      if (mounted) state = previous;
      rethrow;
    }
  }
}

final waitListViewModelProvider = StateNotifierProvider.autoDispose
    .family<WaitListViewModel, AsyncValue<List<WaitListEntry>>, String>((ref, clinicId) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  ref.watch(waitListRepositoryProvider);
  return WaitListViewModel(ref, clinicId);
});
