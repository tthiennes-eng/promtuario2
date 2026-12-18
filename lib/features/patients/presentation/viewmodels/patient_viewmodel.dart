import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/network/realtime_service.dart';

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
  final repository = ref.watch(appointmentRepositoryProvider);
  // Busca histórico amplo para garantir que todos os atendimentos apareçam
  return await repository.getAppointments(
    start: DateTime(2000), 
    end: DateTime(2100),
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

  /// Assina os eventos do SignalR para atualizar a lista automaticamente
  void _initRealtime() {
    _attachRealtime(ref.read(realtimeServiceProvider));
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      _attachRealtime(next);
    });
  }

  void _onPatientEvent(List<Object?>? args) {
    if (!mounted) return;
    refresh();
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
    state = const AsyncValue.loading();
    final repository = ref.read(patientRepositoryProvider);
    final result = await AsyncValue.guard(() => repository.getPatients());
    if (!mounted) return;
    state = result;
  }

  Future<void> searchPatients(String query) async {
    if (!mounted) return;
    final repository = ref.read(patientRepositoryProvider);
    final result = await AsyncValue.guard(() => repository.getPatients(query: query));
    if (!mounted) return;
    state = result;
  }

  Future<void> addPatient(Patient patient) async {
    final repository = ref.read(patientRepositoryProvider);
    await repository.createPatient(patient);
    await refresh();
  }

  Future<void> editPatient(Patient patient) async {
    final repository = ref.read(patientRepositoryProvider);
    await repository.updatePatient(patient);
    await refresh();
  }

  Future<void> deletePatient(String id) async {
    final repository = ref.read(patientRepositoryProvider);
    await repository.deletePatient(id);
    ref.invalidate(allAppointmentsProvider);
    await refresh();
  }
}

final patientViewModelProvider = StateNotifierProvider<PatientViewModel, AsyncValue<List<Patient>>>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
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
