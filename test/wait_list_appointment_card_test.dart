import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/entities/registration_queue_item.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/agenda/domain/repositories/i_appointment_repository.dart';
import 'package:promt/features/agenda/domain/repositories/i_wait_list_repository.dart';
import 'package:promt/features/agenda/presentation/views/agenda_screen.dart';
import 'package:promt/features/agenda/presentation/views/wait_list_screen.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/domain/repositories/i_patient_repository.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';

class _FakeAuthViewModel extends AuthViewModel {
  _FakeAuthViewModel(super.ref, User user) {
    state = AuthState(user: user, isInitialized: true);
  }
}

class _FakePatientRepository implements IPatientRepository {
  final List<Patient> patients;
  _FakePatientRepository(this.patients);

  @override
  Future<List<Patient>> getPatients({int page = 1, String? query, bool throwOnRemoteError = false}) async {
    return patients;
  }

  @override
  Future<Patient> getPatientById(String id) async {
    return patients.firstWhere((p) => p.id == id);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeProceduresRepository implements IProceduresRepository {
  final List<Clinic> clinics;
  _FakeProceduresRepository(this.clinics);

  @override
  Future<List<Clinic>> getClinics({bool onlyActive = false, bool throwOnRemoteError = false}) async => clinics;

  @override
  Future<List<Procedure>> getAllProcedures() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeWaitListRepository implements IWaitListRepository {
  final List<WaitListEntry> entries;
  _FakeWaitListRepository(List<WaitListEntry> initial) : entries = List<WaitListEntry>.from(initial);

  List<WaitListEntry> _ranked(Iterable<WaitListEntry> source) {
    final list = source.toList();
    return [
      for (var i = 0; i < list.length; i++)
        list[i].copyWith(
          queueNumber: list[i].queueNumber ?? (i + 1),
          queuePosition: i + 1,
          patientsAhead: i,
        ),
    ];
  }

  @override
  Future<List<WaitListEntry>> getWaitListByClinic(String clinicId) async =>
      _ranked(entries.where((e) => e.clinicId == clinicId));

  @override
  Future<List<WaitListEntry>> getAllActiveWaitList() async => _ranked(entries);

  @override
  Future<void> addToWaitList(WaitListEntry entry) async => entries.add(entry);

  @override
  Future<void> resolveEntry(String entryId) async {
    entries.removeWhere((e) => e.id == entryId);
  }

  @override
  Future<void> syncWaitList() async {}

  @override
  Future<List<WaitListSuggestion>> getSuggestions(
    String clinicId, {
    String? procedureName,
    String? excludePatientId,
    int limit = 5,
  }) async =>
      const [];
}

class _FakeAppointmentRepository implements IAppointmentRepository {
  final List<Appointment> appointments;
  _FakeAppointmentRepository(this.appointments);

  @override
  Future<List<Appointment>> getAppointments({
    required DateTime start,
    required DateTime end,
    String? clinicId,
    bool throwOnRemoteError = false,
  }) async {
    return appointments.where((a) {
      if (clinicId != null && clinicId.isNotEmpty && a.clinicId != clinicId) {
        return false;
      }
      return true;
    }).toList();
  }

  @override
  Future<List<RegistrationQueueItem>> getRegistrationQueue({String? clinicId}) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('pt_BR', null);
  });

  group('findBestAppointmentForWaitListEntry', () {
    const clinicA = Clinic(id: 'clinic-a', name: 'Clínica I', description: 'Geral');
    const clinicB = Clinic(id: 'clinic-b', name: 'Clínica II', description: 'Endo');
    final now = DateTime(2026, 12, 31, 10, 0);

    final entry = WaitListEntry(
      id: 'wl-1',
      patientId: 'pat-1',
      patientName: 'Maria Silva',
      clinicId: clinicA.id,
      clinicName: clinicA.name,
      priority: 'Normal',
      specialty: 'IntegratedClinic',
      createdAt: now.subtract(const Duration(hours: 2)),
      queueNumber: 1,
    );

    test('prioritizes active appointment in the same clinic over other clinics and terminal ones', () {
      final terminalSameClinic = Appointment(
        id: 'a-done',
        patientId: 'pat-1',
        patientName: 'Maria Silva',
        doctorId: 'doc-1',
        doctorName: 'Prof. Carlos',
        clinicId: clinicA.id,
        clinicName: clinicA.name,
        startTime: now.subtract(const Duration(hours: 1)),
        endTime: now,
        status: AppointmentStatus.completed,
      );
      final activeOtherClinic = Appointment(
        id: 'a-other',
        patientId: 'pat-1',
        patientName: 'Maria Silva',
        doctorId: 'doc-1',
        doctorName: 'Prof. Carlos',
        clinicId: clinicB.id,
        clinicName: clinicB.name,
        startTime: now.add(const Duration(minutes: 30)),
        endTime: now.add(const Duration(hours: 1, minutes: 30)),
        status: AppointmentStatus.arrived,
      );
      final activeSameClinic = Appointment(
        id: 'a-same',
        patientId: 'pat-1',
        patientName: 'Maria Silva',
        doctorId: 'doc-1',
        doctorName: 'Prof. Carlos',
        clinicId: clinicA.id,
        clinicName: clinicA.name,
        startTime: now.add(const Duration(hours: 1)),
        endTime: now.add(const Duration(hours: 2)),
        status: AppointmentStatus.scheduled,
      );

      final matched = findBestAppointmentForWaitListEntry(
        entry,
        [terminalSameClinic, activeOtherClinic, activeSameClinic],
        [clinicA, clinicB],
        now: now,
      );

      expect(matched?.id, equals('a-same'));
    });

    test('returns null when patient has no appointments', () {
      final matched = findBestAppointmentForWaitListEntry(
        entry,
        const [],
        [clinicA],
        now: now,
      );
      expect(matched, isNull);
    });
  });

  group('AgendaScreen <-> Lista de Espera card integration', () {
    const adminUser = User(
      id: 'admin-1',
      name: 'Recepção Admin',
      email: 'admin@clinic.edu.br',
      role: UserRole.admin,
    );
    const clinic = Clinic(
      id: 'clinic-1',
      name: 'Clínica Integrada',
      description: 'Clínica Escola',
      startHour: 8,
      endHour: 18,
    );
    final patient = Patient(
      id: 'pat-1',
      fullName: 'Maria Silva',
      cpf: '123.456.789-00',
      phone: '11999998888',
      birthDate: DateTime(1992, 5, 10),
      prontuarioCode: 'PRONT-0001',
      createdAt: DateTime(2026, 1, 1),
    );

    testWidgets(
      'scheduled appointment modal offers Adicionar à Lista de Espera with preselected patient, and tapping patient in Lista de Espera opens the same appointment modal',
      (tester) async {
        tester.view.physicalSize = const Size(1280, 960);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        final now = DateTime.now();
        final todayStart = DateTime(now.year, now.month, now.day, 10, 0);
        final appt = Appointment(
          id: 'appt-1',
          patientId: patient.id,
          patientName: patient.fullName,
          patientProntuarioCode: patient.prontuarioCode,
          doctorId: 'prof-1',
          doctorName: 'Prof. Ana',
          clinicId: clinic.id,
          clinicName: clinic.name,
          procedureName: 'Restauração Dente 16',
          startTime: todayStart,
          endTime: todayStart.add(const Duration(hours: 1)),
          status: AppointmentStatus.scheduled,
        );

        final waitListRepo = _FakeWaitListRepository([]);
        final apptRepo = _FakeAppointmentRepository([appt]);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, adminUser)),
              patientRepositoryProvider.overrideWithValue(_FakePatientRepository([patient])),
              proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepository([clinic])),
              appointmentRepositoryProvider.overrideWithValue(apptRepo),
              waitListRepositoryProvider.overrideWithValue(waitListRepo),
              allAppointmentsProvider.overrideWith((ref) async => [appt]),
            ],
            child: const MaterialApp(
              home: AgendaScreen(),
            ),
          ),
        );
        await tester.pumpAndSettle();

        // 1. Toca no card do paciente agendado na Agenda (nome exibido em caixa alta no card)
        expect(find.text('MARIA SILVA'), findsWidgets);
        await tester.tap(find.text('MARIA SILVA').first);
        await tester.pumpAndSettle();

        // Verifica que o modal do agendamento exibe a nova opção "Adicionar à Lista de Espera"
        expect(find.text('Ações do Agendamento'), findsOneWidget);
        expect(find.text('Adicionar à Lista de Espera'), findsOneWidget);

        // 2. Clica em "Adicionar à Lista de Espera" -> abre diálogo já com o paciente selecionado
        await tester.ensureVisible(find.text('Adicionar à Lista de Espera'));
        await tester.tap(find.text('Adicionar à Lista de Espera'));
        await tester.pumpAndSettle();

        expect(find.text('Confirmar'), findsOneWidget);
        expect(find.text('Maria Silva'), findsWidgets);

        await tester.tap(find.text('Confirmar'));
        await tester.pumpAndSettle();

        expect(waitListRepo.entries.length, equals(1));
        expect(waitListRepo.entries.first.patientId, equals(patient.id));
        expect(waitListRepo.entries.first.clinicId, equals(clinic.id));

        // 3. Vai para a aba "Lista de Espera"
        await tester.tap(find.text('Lista de Espera'));
        await tester.pumpAndSettle();

        expect(find.byType(WaitListEntryCard), findsOneWidget);

        // 4. Toca no paciente na Lista de Espera -> invoca o MESMO card/modal do agendamento
        await tester.tap(find.byType(WaitListEntryCard));
        await tester.pumpAndSettle();

        expect(find.text('Ações do Agendamento'), findsOneWidget);
        expect(find.text('Iniciar Atendimento'), findsOneWidget);
        expect(find.text('Abrir Prontuário'), findsOneWidget);
        expect(find.text('Restauração Dente 16'), findsOneWidget);
      },
    );
  });
}
