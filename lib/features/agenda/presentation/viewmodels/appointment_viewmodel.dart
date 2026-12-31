import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/entities/registration_queue_item.dart';
import 'package:promt/features/agenda/presentation/viewmodels/wait_list_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';

enum AgendaDayPeriod { all, morning, afternoon, night }
enum AgendaViewMode { day, week, waitList }

class TimeSlot {
  final DateTime startTime;
  final DateTime endTime;
  final Appointment? appointment;
  final bool isFree;
  final int availableChairs;
  final int totalChairs;

  TimeSlot({
    required this.startTime,
    required this.endTime,
    this.appointment,
    this.isFree = false,
    this.availableChairs = 1,
    this.totalChairs = 1,
  });
}

class AppointmentState {
  final AsyncValue<List<Appointment>> appointments;
  final AsyncValue<List<Appointment>> institutionalAppointments;
  final DateTime selectedDate;
  final Clinic? selectedClinic;
  final List<Clinic> clinics;
  final AgendaViewMode viewMode;

  final AgendaDayPeriod period;
  final String? filterStudent;
  final String? filterProfessor;
  final String? filterProcedure;
  final AppointmentStatus? filterStatus;

  AppointmentState({
    required this.appointments,
    this.institutionalAppointments = const AsyncValue.data([]),
    required this.selectedDate,
    this.selectedClinic,
    this.clinics = const [],
    this.viewMode = AgendaViewMode.day,
    this.period = AgendaDayPeriod.all,
    this.filterStudent,
    this.filterProfessor,
    this.filterProcedure,
    this.filterStatus,
  });

  List<Appointment> get filteredAppointments {
    return appointments.maybeWhen(
      data: (list) {
        return list.where((app) {
          if (period != AgendaDayPeriod.all) {
            final hour = app.startTime.toLocal().hour;
            if (period == AgendaDayPeriod.morning && (hour < 7 || hour >= 12)) return false;
            if (period == AgendaDayPeriod.afternoon && (hour < 12 || hour >= 18)) return false;
            if (period == AgendaDayPeriod.night && hour < 18) return false;
          }

          final student = app.studentName?.toLowerCase() ?? app.doctorName.toLowerCase();
          final professor = app.professorName?.toLowerCase() ?? "";

          if (filterStudent != null && !student.contains(filterStudent!.toLowerCase())) return false;
          if (filterProfessor != null && !professor.contains(filterProfessor!.toLowerCase())) return false;
          if (filterProcedure != null && !(app.procedureName?.toLowerCase().contains(filterProcedure!.toLowerCase()) ?? false)) return false;
          if (filterStatus != null && app.status != filterStatus) return false;

          return true;
        }).toList();
      },
      orElse: () => [],
    );
  }

  List<TimeSlot> get timeSlots {
    if (selectedClinic == null) return [];

    final allSlots = <TimeSlot>[];
    final date = selectedDate;
    final startHour = selectedClinic!.startHourSafe;
    final endHour = selectedClinic!.endHourSafe;
    final duration = selectedClinic!.slotDurationMinutesSafe;
    final capacity = selectedClinic!.capacity > 0 ? selectedClinic!.capacity : 1;

    final dayAppointments = appointments.valueOrNull ?? [];
    final placedIds = <String>{};

    final dayStartMin = startHour * 60;
    final dayEndMin = endHour * 60;

    int currentMin = dayStartMin;
    while (currentMin < dayEndMin) {
      var nextMin = currentMin + duration;
      if (nextMin > dayEndMin) {
        nextMin = dayEndMin;
      }
      if (nextMin <= currentMin) break;

      final slotStart = DateTime(date.year, date.month, date.day, currentMin ~/ 60, currentMin % 60);
      final slotEnd = DateTime(date.year, date.month, date.day, nextMin ~/ 60, nextMin % 60);

      final appsInSlot = dayAppointments.where((a) {
        if (placedIds.contains(a.id)) return false;
        final startTime = a.startTime.isUtc ? a.startTime.toLocal() : a.startTime;
        return startTime.isAtSameMomentAs(slotStart) || (startTime.isAfter(slotStart) && startTime.isBefore(slotEnd));
      }).toList()
        ..sort((a, b) {
          final timeCmp = a.startTime.compareTo(b.startTime);
          if (timeCmp != 0) return timeCmp;
          final oa = a.patientRegistrationOrder ?? 999999;
          final ob = b.patientRegistrationOrder ?? 999999;
          return oa.compareTo(ob);
        });

      final activeCount = appsInSlot
          .where(
            (a) =>
                a.status != AppointmentStatus.cancelled &&
                a.status != AppointmentStatus.noShow &&
                a.status != AppointmentStatus.missed,
          )
          .length;

      for (final app in appsInSlot) {
        placedIds.add(app.id);
        allSlots.add(
          TimeSlot(
            startTime: slotStart,
            endTime: slotEnd,
            appointment: app,
            availableChairs: (capacity - activeCount).clamp(0, capacity),
            totalChairs: capacity,
          ),
        );
      }

      if (activeCount < capacity) {
        allSlots.add(
          TimeSlot(
            startTime: slotStart,
            endTime: slotEnd,
            isFree: true,
            availableChairs: capacity - activeCount,
            totalChairs: capacity,
          ),
        );
      }

      currentMin = nextMin;
    }

    for (final app in dayAppointments) {
      if (!placedIds.contains(app.id)) {
        final localStart = app.startTime.isUtc ? app.startTime.toLocal() : app.startTime;
        final localEnd = app.endTime.isUtc ? app.endTime.toLocal() : app.endTime;
        allSlots.add(
          TimeSlot(
            startTime: localStart,
            endTime: localEnd,
            appointment: app,
            availableChairs: 0,
            totalChairs: capacity,
          ),
        );
      }
    }
    allSlots.sort((a, b) {
      final timeCmp = a.startTime.compareTo(b.startTime);
      if (timeCmp != 0) return timeCmp;
      if (a.isFree != b.isFree) return a.isFree ? 1 : -1;
      final oa = a.appointment?.patientRegistrationOrder ?? 999999;
      final ob = b.appointment?.patientRegistrationOrder ?? 999999;
      return oa.compareTo(ob);
    });
    return allSlots;
  }

  AppointmentState copyWith({
    AsyncValue<List<Appointment>>? appointments,
    AsyncValue<List<Appointment>>? institutionalAppointments,
    DateTime? selectedDate,
    Clinic? selectedClinic,
    bool clearClinic = false,
    List<Clinic>? clinics,
    AgendaViewMode? viewMode,
    AgendaDayPeriod? period,
    String? filterStudent,
    bool clearFilterStudent = false,
    String? filterProfessor,
    bool clearFilterProfessor = false,
    String? filterProcedure,
    bool clearFilterProcedure = false,
    AppointmentStatus? filterStatus,
    bool clearFilterStatus = false,
  }) {
    return AppointmentState(
      appointments: appointments ?? this.appointments,
      institutionalAppointments: institutionalAppointments ?? this.institutionalAppointments,
      selectedDate: selectedDate ?? this.selectedDate,
      selectedClinic: clearClinic ? null : (selectedClinic ?? this.selectedClinic),
      clinics: clinics ?? this.clinics,
      viewMode: viewMode ?? this.viewMode,
      period: period ?? this.period,
      filterStudent: clearFilterStudent ? null : (filterStudent ?? this.filterStudent),
      filterProfessor: clearFilterProfessor ? null : (filterProfessor ?? this.filterProfessor),
      filterProcedure: clearFilterProcedure ? null : (filterProcedure ?? this.filterProcedure),
      filterStatus: clearFilterStatus ? null : (filterStatus ?? this.filterStatus),
    );
  }
}

class AppointmentViewModel extends StateNotifier<AppointmentState> {
  AppointmentViewModel(this.ref)
    : super(
        AppointmentState(
          appointments: const AsyncValue.loading(),
          selectedDate: DateTime.now(),
        ),
      ) {
    _initRealtime();
    _loadInitialData();
  }

  final Ref ref;
  int _refreshSeq = 0;
  int _institutionalSeq = 0;

  String? _findAppointmentClinicId(String appointmentId) {
    for (final a in state.appointments.valueOrNull ?? const <Appointment>[]) {
      if (a.id == appointmentId && a.clinicId.isNotEmpty) return a.clinicId;
    }
    for (final a in state.institutionalAppointments.valueOrNull ?? const <Appointment>[]) {
      if (a.id == appointmentId && a.clinicId.isNotEmpty) return a.clinicId;
    }
    return null;
  }

  void _invalidateConsumers({String? appointmentId, String? extraClinicId}) {
    if (!mounted) return;
    ref.invalidate(allAppointmentsProvider);
    ref.invalidate(dashboardSummaryProvider);
    ref.invalidate(agendaRegistrationQueueProvider);
    ref.invalidate(waitListViewModelProvider(''));
    final clinicsToInvalidate = <String>{};
    final selectedClinicId = state.selectedClinic?.id;
    if (selectedClinicId != null && selectedClinicId.isNotEmpty) {
      clinicsToInvalidate.add(selectedClinicId);
    }
    if (extraClinicId != null && extraClinicId.isNotEmpty) {
      clinicsToInvalidate.add(extraClinicId);
    }
    if (appointmentId != null && appointmentId.isNotEmpty) {
      final apptClinicId = _findAppointmentClinicId(appointmentId);
      if (apptClinicId != null && apptClinicId.isNotEmpty) {
        clinicsToInvalidate.add(apptClinicId);
      }
    }
    for (final cid in clinicsToInvalidate) {
      ref.invalidate(waitListViewModelProvider(cid));
    }
  }

  RealtimeService? _attachedRealtime;

  void _initRealtime() {
    _attachRealtime(ref.read(realtimeServiceProvider));
    ref.listen<RealtimeService>(realtimeServiceProvider, (_, next) {
      _attachRealtime(next);
    });
  }

  void _onRealtimeRefresh(List<Object?>? args) => _refreshAllFromRealtime();

  void _onPatientRealtimeEvent(List<Object?>? args) {
    if (!mounted) return;
    ref.invalidate(agendaRegistrationQueueProvider);
  }

  void _refreshAllFromRealtime() {
    if (!mounted) return;
    ref.invalidate(agendaRegistrationQueueProvider);
    ref.invalidate(allAppointmentsProvider);
    refresh();
  }

  void _detachRealtime() {
    final rt = _attachedRealtime;
    if (rt == null) return;
    rt.off('AppointmentUpdated', _onRealtimeRefresh);
    rt.off('AppointmentCreated', _onRealtimeRefresh);
    rt.off('PatientArrived', _onRealtimeRefresh);
    rt.off('ProntuarioUpdated', _onRealtimeRefresh);
    rt.off('WaitListUpdated', _onRealtimeRefresh);
    rt.off('PatientCreated', _onPatientRealtimeEvent);
    rt.off('PatientUpdated', _onPatientRealtimeEvent);
    rt.off('PatientDeleted', _onPatientRealtimeEvent);
    _attachedRealtime = null;
  }

  void _attachRealtime(RealtimeService realtime) {
    _detachRealtime();
    _attachedRealtime = realtime;
    realtime.on('AppointmentUpdated', _onRealtimeRefresh);
    realtime.on('AppointmentCreated', _onRealtimeRefresh);
    realtime.on('PatientArrived', _onRealtimeRefresh);
    realtime.on('ProntuarioUpdated', _onRealtimeRefresh);
    realtime.on('WaitListUpdated', _onRealtimeRefresh);
    realtime.on('PatientCreated', _onPatientRealtimeEvent);
    realtime.on('PatientUpdated', _onPatientRealtimeEvent);
    realtime.on('PatientDeleted', _onPatientRealtimeEvent);
  }

  @override
  void dispose() {
    _detachRealtime();
    super.dispose();
  }

  bool _isConfirmedLoggedOut() {
    final auth = ref.read(authViewModelProvider);
    return (auth.isLoggingOut || (auth.isInitialized && auth.user == null)) &&
        !OfflineDemoSession.isActive;
  }

  Future<void> _loadInitialData() async {
    if (_isConfirmedLoggedOut()) {
      state = state.copyWith(appointments: const AsyncValue.data([]));
      return;
    }
    try {
      final clinics = await ref.read(proceduresRepositoryProvider).getClinics(onlyActive: true);
      if (!mounted) return;
      state = state.copyWith(clinics: clinics);
      if (clinics.isNotEmpty) {
        await selectClinic(clinics.first);
      } else {
        await refresh();
      }
    } catch (e, stack) {
      if (!mounted) return;
      state = state.copyWith(appointments: AsyncValue.error(e, stack));
    }
  }

  Future<void> reloadClinics() async {
    if (!mounted || _isConfirmedLoggedOut()) return;
    try {
      final clinics = await ref.read(proceduresRepositoryProvider).getClinics(onlyActive: true);
      if (!mounted) return;
      final selectedId = state.selectedClinic?.id;
      final refreshedSelected = selectedId == null
          ? null
          : clinics.where((c) => c.id == selectedId).firstOrNull;
      state = state.copyWith(
        clinics: clinics,
        selectedClinic: refreshedSelected,
        clearClinic: refreshedSelected == null,
      );
      await refresh();
    } catch (_) {}
  }

  Future<void> selectClinic(Clinic? clinic) async {
    if (!mounted) return;
    state = state.copyWith(selectedClinic: clinic, clearClinic: clinic == null);
    await refresh();
  }

  Future<void> selectDate(DateTime date) async {
    if (!mounted) return;
    state = state.copyWith(selectedDate: date);
    await refresh();
  }

  Future<void> setViewMode(AgendaViewMode mode) async {
    if (!mounted || state.viewMode == mode) return;
    state = state.copyWith(viewMode: mode);
    if (mode == AgendaViewMode.waitList) {
      ref.invalidate(waitListViewModelProvider(state.selectedClinic?.id ?? ''));
      return;
    }
    await refresh();
  }

  /// Retorna a segunda-feira da semana correspondente a [date].
  static DateTime startOfWeek(DateTime date) {
    final normalized = DateTime(date.year, date.month, date.day);
    return normalized.subtract(Duration(days: normalized.weekday - DateTime.monday));
  }

  Future<void> refresh() async {
    if (!mounted) return;
    if (_isConfirmedLoggedOut()) {
      state = state.copyWith(appointments: const AsyncValue.data([]));
      return;
    }
    final seq = ++_refreshSeq;
    state = state.copyWith(appointments: const AsyncValue.loading());
    if (state.clinics.isEmpty) {
      try {
        final clinics = await ref.read(proceduresRepositoryProvider).getClinics(onlyActive: true);
        if (!mounted || seq != _refreshSeq) return;
        if (clinics.isNotEmpty) {
          final selectedId = state.selectedClinic?.id;
          final refreshedSelected = selectedId == null
              ? null
              : clinics.where((c) => c.id == selectedId).firstOrNull;
          state = state.copyWith(
            clinics: clinics,
            selectedClinic: refreshedSelected ?? clinics.first,
          );
        }
      } catch (_) {}
    }
    if (!mounted || seq != _refreshSeq) return;
    final date = state.selectedDate;
    final viewMode = state.viewMode;
    final selectedClinicId = state.selectedClinic?.id;
    final result = await AsyncValue.guard(() async {
      final repository = ref.read(appointmentRepositoryProvider);
      if (viewMode == AgendaViewMode.week) {
        final monday = startOfWeek(date);
        final sunday = monday.add(const Duration(days: 6));
        return await repository.getAppointments(
          start: DateTime(monday.year, monday.month, monday.day, 0, 0),
          end: DateTime(sunday.year, sunday.month, sunday.day, 23, 59, 59),
          clinicId: selectedClinicId,
        );
      }
      return await repository.getAppointments(
        start: DateTime(date.year, date.month, date.day, 0, 0),
        end: DateTime(date.year, date.month, date.day, 23, 59, 59),
        clinicId: selectedClinicId,
      );
    });
    if (!mounted || seq != _refreshSeq) return;
    state = state.copyWith(appointments: result);
  }

  Future<void> fetchInstitutionalData() async {
    if (!mounted) return;
    final seq = ++_institutionalSeq;
    state = state.copyWith(institutionalAppointments: const AsyncValue.loading());
    List<Clinic>? loadedClinics;
    if (state.clinics.isEmpty) {
      try {
        final fetched = await ref.read(proceduresRepositoryProvider).getClinics(onlyActive: true);
        if (!mounted || seq != _institutionalSeq) return;
        if (fetched.isNotEmpty) {
          loadedClinics = fetched;
        }
      } catch (_) {}
    }
    final date = state.selectedDate;
    final result = await AsyncValue.guard(() async {
      final repository = ref.read(appointmentRepositoryProvider);
      return await repository.getAppointments(
        start: DateTime(date.year, date.month, date.day, 0, 0),
        end: DateTime(date.year, date.month, date.day, 23, 59, 59),
        clinicId: null,
      );
    });
    if (!mounted || seq != _institutionalSeq) return;
    state = state.copyWith(
      clinics: loadedClinics ?? state.clinics,
      selectedClinic: state.selectedClinic ??
          (loadedClinics != null && loadedClinics.isNotEmpty ? loadedClinics.first : null),
      institutionalAppointments: result,
    );
  }

  Future<void> schedule(Appointment appointment) async {
    final saved = await ref.read(appointmentRepositoryProvider).scheduleAppointment(appointment);
    if (!mounted) return;

    var clinics = state.clinics;
    if (clinics.isEmpty || !clinics.any((c) => c.id == saved.clinicId)) {
      try {
        clinics = await ref.read(proceduresRepositoryProvider).getClinics(onlyActive: true);
      } catch (_) {}
      if (!mounted) return;
    }

    Clinic? matchedClinic;
    for (final c in clinics) {
      if (c.id == saved.clinicId) {
        matchedClinic = c;
        break;
      }
    }
    if (matchedClinic == null && saved.clinicName != null && saved.clinicName!.isNotEmpty) {
      final targetKey = Clinic.normalizeName(saved.clinicName!);
      for (final c in clinics) {
        if (Clinic.normalizeName(c.name) == targetKey) {
          matchedClinic = c;
          break;
        }
      }
    }

    final localStart = saved.startTime.isUtc ? saved.startTime.toLocal() : saved.startTime;
    final scheduledDate = DateTime(localStart.year, localStart.month, localStart.day);

    final shouldSwitchClinic = state.selectedClinic != null &&
        matchedClinic != null &&
        state.selectedClinic!.id != matchedClinic.id;

    state = state.copyWith(
      clinics: clinics,
      selectedDate: scheduledDate,
      selectedClinic: shouldSwitchClinic ? matchedClinic : state.selectedClinic,
    );

    _invalidateConsumers();
    await refresh();
    if (!mounted) return;
    await fetchInstitutionalData();
  }

  Future<void> updateStatus(String id, AppointmentStatus status) async {
    final previous = state.appointments;
    final currentList = previous.valueOrNull;
    if (currentList != null && mounted) {
      state = state.copyWith(
        appointments: AsyncValue.data(
          currentList.map((a) => a.id == id ? a.copyWith(status: status) : a).toList(),
        ),
      );
    }
    try {
      await ref.read(appointmentRepositoryProvider).updateAppointmentStatus(id, status);
      if (!mounted) return;
      _invalidateConsumers(appointmentId: id);
      await refresh();
      if (!mounted) return;
      await fetchInstitutionalData();
    } catch (e) {
      if (mounted) {
        state = state.copyWith(appointments: previous);
      }
      rethrow;
    }
  }

  Future<void> registerArrival(String id) async {
    await ref.read(appointmentRepositoryProvider).registerArrival(id);
    if (!mounted) return;
    _invalidateConsumers(appointmentId: id);
    await refresh();
    if (!mounted) return;
    await fetchInstitutionalData();
  }

  Future<void> registerStart(String id) async {
    await ref.read(appointmentRepositoryProvider).registerStart(id);
    if (!mounted) return;
    _invalidateConsumers(appointmentId: id);
    await refresh();
    if (!mounted) return;
    await fetchInstitutionalData();
  }

  Future<void> registerFinish(String id) async {
    await ref.read(appointmentRepositoryProvider).registerFinish(id);
    if (!mounted) return;
    _invalidateConsumers(appointmentId: id);
    await refresh();
    if (!mounted) return;
    await fetchInstitutionalData();
  }

  Future<void> reschedule(String id, DateTime newStart, DateTime newEnd) async {
    await ref.read(appointmentRepositoryProvider).rescheduleAppointment(id, newStart, newEnd);
    if (!mounted) return;
    _invalidateConsumers(appointmentId: id);
    await refresh();
    if (!mounted) return;
    await fetchInstitutionalData();
  }

  Future<void> claimAppointment(
    String id, {
    String? studentId,
    String? studentName,
    bool startImmediately = false,
  }) async {
    await ref.read(appointmentRepositoryProvider).claimAppointment(
          id,
          studentId: studentId,
          studentName: studentName,
          startImmediately: startImmediately,
        );
    if (!mounted) return;
    // Incrementa apenas clinicalAccessEpochProvider para revalidar fichas/prontuário
    // sem destruir AppointmentViewModel (mantendo filtros/data e evitando tela em branco no Quadro Geral).
    ref.read(clinicalAccessEpochProvider.notifier).state++;
    _invalidateConsumers(appointmentId: id);
    await refresh();
    if (!mounted) return;
    await fetchInstitutionalData();
  }

  Future<void> assignStudent(
    String id, {
    required String studentId,
    String? studentName,
  }) async {
    await ref.read(appointmentRepositoryProvider).assignStudent(
          id,
          studentId: studentId,
          studentName: studentName,
        );
    if (!mounted) return;
    _invalidateConsumers();
    await refresh();
    if (!mounted) return;
    await fetchInstitutionalData();
  }

  Map<String, dynamic> getDayStats() {
    final list = state.appointments.valueOrNull ?? [];
    final activeList = list
        .where((a) =>
            a.status != AppointmentStatus.cancelled &&
            a.status != AppointmentStatus.noShow &&
            a.status != AppointmentStatus.missed)
        .toList();
    int total = activeList.length;
    int completed = list.where((a) => a.status == AppointmentStatus.completed).length;
    int missed = list.where((a) => a.status == AppointmentStatus.missed || a.status == AppointmentStatus.noShow).length;

    double occupancy = 0.0;
    if (state.selectedClinic != null && state.selectedClinic!.capacity > 0) {
      final startH = state.selectedClinic!.startHourSafe;
      final endH = state.selectedClinic!.endHourSafe;
      final rawHours = endH - startH;
      final hours = rawHours > 0 ? rawHours : 1;
      final slotMinutes = state.selectedClinic!.slotDurationMinutesSafe;
      final slotsPerDay = ((hours * 60) / slotMinutes).floor().clamp(1, 200);
      final daysInView = state.viewMode == AgendaViewMode.week ? 7 : 1;
      final totalCapacity = slotsPerDay * state.selectedClinic!.capacity * daysInView;
      if (totalCapacity > 0) {
        occupancy = (total / totalCapacity).clamp(0.0, 1.0);
      }
    }

    return {
      'total': total,
      'completed': completed,
      'missed': missed,
      'occupancy': occupancy,
    };
  }
}

final appointmentViewModelProvider = StateNotifierProvider<AppointmentViewModel, AppointmentState>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  return AppointmentViewModel(ref);
});

/// Fila de pacientes ordenados por Ordem de Cadastro na Agenda (por clínica ou geral).
/// Reage automaticamente a novos pacientes, atendimentos finalizados e procedimentos concluídos.
final agendaRegistrationQueueProvider =
    FutureProvider.autoDispose.family<List<RegistrationQueueItem>, String?>((ref, clinicId) async {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  final auth = ref.read(authViewModelProvider);
  if ((auth.isLoggingOut || (auth.isInitialized && auth.user == null)) &&
      !OfflineDemoSession.isActive) {
    return const [];
  }
  ref.watch(patientViewModelProvider);
  ref.watch(allAppointmentsProvider);
  final repository = ref.watch(appointmentRepositoryProvider);
  return repository.getRegistrationQueue(clinicId: clinicId);
});
