import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/core/providers/providers.dart';

class ClinicsViewModel extends StateNotifier<AsyncValue<List<Clinic>>> {
  ClinicsViewModel(this.ref) : super(const AsyncValue.loading()) {
    refresh();
  }

  final Ref ref;

  bool _isConfirmedLoggedOut() {
    final auth = ref.read(authViewModelProvider);
    return (auth.isLoggingOut || (auth.isInitialized && auth.user == null)) &&
        !OfflineDemoSession.isActive;
  }

  Future<void> refresh() async {
    if (!mounted) return;
    if (_isConfirmedLoggedOut()) {
      state = const AsyncValue.data([]);
      return;
    }
    state = const AsyncValue.loading();
    final result = await AsyncValue.guard(() async {
      final repository = ref.read(proceduresRepositoryProvider);
      return await repository.getClinics(onlyActive: false);
    });
    if (!mounted) return;
    state = result;
  }

  Future<void> saveClinic(Clinic clinic) async {
    final repository = ref.read(proceduresRepositoryProvider);
    await repository.saveClinic(clinic);
    if (!mounted) return;
    await refresh();
    if (!mounted) return;
    ref.read(appointmentViewModelProvider.notifier).reloadClinics();
  }

  Future<void> toggleClinicStatus(Clinic clinic) async {
    final updated = clinic.copyWith(isActive: !clinic.isActive);
    await saveClinic(updated);
  }

  Future<void> addClinic({
    required String name,
    String? description,
    String? location,
    int capacity = 1,
    int startHour = 8,
    int endHour = 18,
    int slotDuration = 60,
  }) async {
    final clinic = Clinic(
      id: '',
      name: name,
      description: description ?? '',
      location: location ?? '',
      capacity: capacity,
      startHour: startHour,
      endHour: endHour,
      slotDurationMinutes: slotDuration,
      isActive: true,
      metadata: {},
    );
    await saveClinic(clinic);
  }
}

final clinicsViewModelProvider = StateNotifierProvider<ClinicsViewModel, AsyncValue<List<Clinic>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  return ClinicsViewModel(ref);
});
