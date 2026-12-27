import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/network/realtime_service.dart';

import 'package:promt/features/agenda/domain/services/registration_order_helper.dart';

bool _isConfirmedLoggedOut(Ref ref) {
  final auth = ref.read(authViewModelProvider);
  return (auth.isLoggingOut || (auth.isInitialized && auth.user == null)) &&
      !OfflineDemoSession.isActive;
}

/// Estado que combina a lista de pacientes com o histórico global de agendamentos.
class PatientListState {
  final AsyncValue<List<Patient>> patients;
  final AsyncValue<List<Appointment>> allHistory;

  PatientListState({
    required this.patients,
    required this.allHistory,
  });
}

/// Provider que busca todos os agendamentos do sistema para alimentar os prontuários na lista.
final allAppointmentsProvider = FutureProvider<List<Appointment>>((ref) async {
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  if (_isConfirmedLoggedOut(ref)) {
    return const [];
  }
  final repository = ref.watch(appointmentRepositoryProvider);
  final now = DateTime.now();
  return await repository.getAppointments(
    start: now.subtract(const Duration(days: 365)),
    end: now.add(const Duration(days: 180)),
  );
});

/// Notifier para gerenciar a lógica de pacientes.
class PatientViewModel extends StateNotifier<AsyncValue<List<Patient>>> {
  PatientViewModel(this.ref) : super(const AsyncValue.loading()) {
    _initRealtime();
    refresh();
  }

  final Ref ref;

  RealtimeService? _attachedRealtime;
  int _requestSeq = 0;
  String _activeQuery = '';
  Map<String, int> _fullRegistrationOrderMap = const {};

  String get activeQuery => _activeQuery;
  Map<String, int> get fullRegistrationOrderMap => _fullRegistrationOrderMap;

  /// Assina os eventos do SignalR para atualizar a lista automaticamente
  void _initRealtime() {
    _attachRealtime(ref.read(realtimeServiceProvider));
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      _attachRealtime(next);
    });
  }

  void _onPatientEvent(List<Object?>? args) {
    if (!mounted) return;
    if (_activeQuery.isEmpty) {
      refresh();
    } else {
      searchPatients(_activeQuery);
    }
  }

  void _detachRealtime() {
    final rt = _attachedRealtime;
    if (rt == null) return;
    rt.off('PatientCreated', _onPatientEvent);
    rt.off('PatientUpdated', _onPatientEvent);
    rt.off('PatientDeleted', _onPatientEvent);
    _attachedRealtime = null;
  }

  void _attachRealtime(RealtimeService realtime) {
    _detachRealtime();
    _attachedRealtime = realtime;
    realtime.on('PatientCreated', _onPatientEvent);
    realtime.on('PatientUpdated', _onPatientEvent);
    realtime.on('PatientDeleted', _onPatientEvent);
  }

  @override
  void dispose() {
    _detachRealtime();
    super.dispose();
  }

  Future<void> refresh() async {
    if (!mounted) return;
    if (_isConfirmedLoggedOut(ref)) {
      _fullRegistrationOrderMap = const {};
      state = const AsyncValue.data([]);
      return;
    }
    _activeQuery = '';
    final seq = ++_requestSeq;
    state = const AsyncValue.loading();
    final repository = ref.read(patientRepositoryProvider);
    final result = await AsyncValue.guard(() => repository.getPatients());
    if (!mounted || seq != _requestSeq) return;
    final loaded = result.valueOrNull;
    if (loaded != null) {
      _fullRegistrationOrderMap = computePatientRegistrationOrderMap(loaded);
    }
    state = result;
  }

  Future<void> searchPatients(String query) async {
    if (!mounted) return;
    final trimmed = query.trim();
    _activeQuery = trimmed;
    final seq = ++_requestSeq;
    final repository = ref.read(patientRepositoryProvider);
    final result = await AsyncValue.guard(
      () => repository.getPatients(query: trimmed.isEmpty ? null : trimmed),
    );
    if (!mounted || seq != _requestSeq) return;
    if (trimmed.isEmpty && result.valueOrNull != null) {
      _fullRegistrationOrderMap = computePatientRegistrationOrderMap(result.valueOrNull!);
    }
    state = result;
  }

  Future<void> addPatient(Patient patient) async {
    final repository = ref.read(patientRepositoryProvider);
    await repository.createPatient(patient);
    if (!mounted) return;
    await refresh();
  }

  Future<void> editPatient(Patient patient) async {
    final repository = ref.read(patientRepositoryProvider);
    await repository.updatePatient(patient);
    if (!mounted) return;
    await refresh();
  }

  Future<void> deletePatient(String id) async {
    final repository = ref.read(patientRepositoryProvider);
    await repository.deletePatient(id);
    if (!mounted) return;
    ref.invalidate(allAppointmentsProvider);
    await refresh();
  }
}

final patientViewModelProvider = StateNotifierProvider<PatientViewModel, AsyncValue<List<Patient>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  ref.watch(clinicalAccessEpochProvider);
  return PatientViewModel(ref);
});

/// Provider combinado que une Pacientes e Agendamentos de forma reativa.
final patientListWithHistoryProvider = Provider<PatientListState>((ref) {
  final patients = ref.watch(patientViewModelProvider);
  final history = ref.watch(allAppointmentsProvider);

  return PatientListState(
    patients: patients,
    allHistory: history,
  );
});
