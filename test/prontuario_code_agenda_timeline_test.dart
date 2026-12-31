import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/core/utils/prontuario_code_generator.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/entities/registration_queue_item.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/agenda/domain/repositories/i_appointment_repository.dart';
import 'package:promt/features/agenda/domain/repositories/i_wait_list_repository.dart';
import 'package:promt/features/agenda/domain/services/registration_order_helper.dart';
import 'package:promt/features/agenda/presentation/views/agenda_screen.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/data/repositories/patient_repository.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/domain/repositories/i_patient_repository.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';
import 'package:promt/features/prontuario/data/repositories/prontuario_repository.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';
import 'package:promt/features/prontuario/presentation/views/clinical_timeline_screen.dart';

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
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _LiveWaitListRepository implements IWaitListRepository {
  final List<WaitListEntry> entries;
  _LiveWaitListRepository(List<WaitListEntry> initial) : entries = List<WaitListEntry>.from(initial);

  List<WaitListEntry> _ranked(Iterable<WaitListEntry> source) {
    final list = source.toList();
    return [
      for (var i = 0; i < list.length; i++)
        list[i].copyWith(queuePosition: i + 1, patientsAhead: i),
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

class _LiveQueueAppointmentRepository implements IAppointmentRepository {
  final List<Patient> patients;
  final List<Appointment> appointments;
  final List<Clinic> clinics;

  _LiveQueueAppointmentRepository({
    required this.patients,
    required this.appointments,
    required this.clinics,
  });

  @override
  Future<List<Appointment>> getAppointments({
    required DateTime start,
    required DateTime end,
    String? clinicId,
    bool throwOnRemoteError = false,
  }) async {
    return appointments.where((a) {
      if (clinicId != null && a.clinicId != clinicId) return false;
      return !a.startTime.isBefore(start) && !a.startTime.isAfter(end);
    }).toList();
  }

  @override
  Future<List<RegistrationQueueItem>> getRegistrationQueue({String? clinicId}) async {
    return buildLocalRegistrationQueue(
      patients: patients,
      appointments: appointments,
      clinics: clinics,
      clinicId: clinicId,
    );
  }

  @override
  Future<void> registerFinish(String id) async {
    final now = DateTime.now();
    for (int i = 0; i < appointments.length; i++) {
      if (appointments[i].id == id) {
        appointments[i] = appointments[i].copyWith(
          status: AppointmentStatus.completed,
          actualEndTime: now,
        );
      }
    }
  }

  @override
  Future<void> registerStart(String id) async {
    final now = DateTime.now();
    for (int i = 0; i < appointments.length; i++) {
      if (appointments[i].id == id) {
        appointments[i] = appointments[i].copyWith(
          status: AppointmentStatus.inProgress,
          actualStartTime: now,
        );
      }
    }
  }

  @override
  Future<void> updateAppointmentStatus(String id, AppointmentStatus status) async {
    for (int i = 0; i < appointments.length; i++) {
      if (appointments[i].id == id) {
        appointments[i] = appointments[i].copyWith(status: status);
      }
    }
  }

  @override
  Future<void> registerArrival(String id) async =>
      updateAppointmentStatus(id, AppointmentStatus.arrived);

  @override
  Future<Appointment> scheduleAppointment(Appointment appointment) async {
    appointments.add(appointment);
    return appointment;
  }

  @override
  Future<void> claimAppointment(
    String id, {
    String? studentId,
    String? studentName,
    bool startImmediately = false,
  }) async {}

  @override
  Future<void> assignStudent(
    String id, {
    required String studentId,
    String? studentName,
  }) async {}

  @override
  Future<void> rescheduleAppointment(String id, DateTime newStart, DateTime newEnd) async {}

  @override
  Future<void> syncAppointments() async {}

  @override
  Future<AppointmentReminderResult> sendReminder(String id) async =>
      AppointmentReminderResult(
        appointmentId: id,
        patientName: 'Paciente',
        clinicName: 'Clínica',
        reminderMessage: 'Lembrete de teste',
      );
}

class _MemorySecureStorage extends FlutterSecureStorage {
  final Map<String, String> _store = {};

  @override
  Future<void> write({
    required String key,
    required String? value,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    if (value == null) {
      _store.remove(key);
    } else {
      _store[key] = value;
    }
  }

  @override
  Future<String?> read({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      _store[key];

  @override
  Future<void> delete({
    required String key,
    IOSOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    MacOsOptions? mOptions,
    WindowsOptions? wOptions,
  }) async =>
      _store.remove(key);
}

ApiClient _buildTestApiClient() =>
    ApiClient(StorageService(_MemorySecureStorage()), '127.0.0.1');

void main() {
  setUpAll(() async {
    await initializeDateFormatting('pt_BR');
  });

  tearDown(() {
    OfflineDemoSession.isActive = false;
  });

  group('1. Código único alfanumérico de prontuário (letras + números)', () {
    test('ProntuarioCodeGenerator sempre gera códigos únicos com letras e números', () {
      final generated = <String>{};
      for (int i = 0; i < 100; i++) {
        final code = ProntuarioCodeGenerator.generate();
        expect(ProntuarioCodeGenerator.isValid(code), isTrue, reason: 'Código inválido: $code');
        expect(code.startsWith('PR-'), isTrue);
        expect(RegExp(r'[A-Z]').hasMatch(code), isTrue);
        expect(RegExp(r'[0-9]').hasMatch(code), isTrue);
        // Evita caracteres ambíguos 0, 1, I, L, O no sufixo
        final suffix = code.substring(3);
        expect(RegExp(r'[01ILO]').hasMatch(suffix), isFalse);
        generated.add(code);
      }
      expect(generated.length, greaterThan(95));
    });

    test('fromPatientId é determinístico e distinto entre pacientes', () {
      final c1 = ProntuarioCodeGenerator.fromPatientId('11111111-1111-4111-8111-111111111111');
      final c1Repeat = ProntuarioCodeGenerator.fromPatientId('11111111-1111-4111-8111-111111111111');
      final c2 = ProntuarioCodeGenerator.fromPatientId('22222222-2222-4222-8222-222222222222');

      expect(c1, equals(c1Repeat));
      expect(c1, isNot(equals(c2)));
      expect(ProntuarioCodeGenerator.isValid(c1), isTrue);
      expect(ProntuarioCodeGenerator.isValid(c2), isTrue);
    });

    test('PatientRepository gera código único + ordem sequencial e permite busca por código', () async {
      OfflineDemoSession.isActive = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final repo = PatientRepository(_buildTestApiClient(), db);

      final p1 = await repo.createPatient(Patient(
        id: '',
        fullName: 'Ana Clara',
        cpf: '111.111.111-11',
        birthDate: DateTime(1998, 4, 10),
        createdAt: DateTime(2026, 1, 1, 8, 0),
      ));
      final p2 = await repo.createPatient(Patient(
        id: '',
        fullName: 'Bruno Souza',
        cpf: '222.222.222-22',
        birthDate: DateTime(1992, 9, 20),
        createdAt: DateTime(2026, 1, 1, 9, 0),
      ));

      expect(ProntuarioCodeGenerator.isValid(p1.prontuarioCode), isTrue);
      expect(ProntuarioCodeGenerator.isValid(p2.prontuarioCode), isTrue);
      expect(p1.prontuarioCode, isNot(equals(p2.prontuarioCode)));
      expect(p1.registrationOrder, 1);
      expect(p2.registrationOrder, 2);

      final found = await repo.getLocalPatients(query: p2.prontuarioCode);
      expect(found.length, 1);
      expect(found.first.id, p2.id);
    });
  });

  group('2 & 3. Ordem de cadastro na agenda e atualização automática após procedimento', () {
    test('buildLocalRegistrationQueue ordena por cadastro e move paciente para Realizado ao concluir procedimento', () {
      final p1 = Patient(
        id: 'pat-1',
        fullName: 'Primeiro Cadastrado',
        cpf: '111',
        prontuarioCode: 'PR-A2B3C4',
        registrationOrder: 1,
        birthDate: DateTime(1990, 1, 1),
        createdAt: DateTime(2026, 1, 1, 8, 0),
      );
      final p2 = Patient(
        id: 'pat-2',
        fullName: 'Segundo Cadastrado',
        cpf: '222',
        prontuarioCode: 'PR-D5E6F7',
        registrationOrder: 2,
        birthDate: DateTime(1995, 1, 1),
        createdAt: DateTime(2026, 1, 1, 9, 0),
      );

      final before = buildLocalRegistrationQueue(
        patients: [p2, p1], // fora de ordem propositalmente
        appointments: const [],
        treatmentItems: const [
          TreatmentItemSnapshot(patientId: 'pat-1', procedureName: 'Restauração', status: 'pending'),
          TreatmentItemSnapshot(patientId: 'pat-2', procedureName: 'Profilaxia', status: 'pending'),
        ],
      );

      expect(before.map((e) => e.patientId).toList(), ['pat-1', 'pat-2']);
      expect(before[0].registrationOrder, 1);
      expect(before[1].registrationOrder, 2);
      expect(before[0].isProcedureCompleted, isFalse);
      expect(before[1].isProcedureCompleted, isFalse);

      // Procedimento do paciente #1 concluído
      final after = buildLocalRegistrationQueue(
        patients: [p2, p1],
        appointments: const [],
        treatmentItems: const [
          TreatmentItemSnapshot(patientId: 'pat-1', procedureName: 'Restauração', status: 'completed'),
          TreatmentItemSnapshot(patientId: 'pat-2', procedureName: 'Profilaxia', status: 'pending'),
        ],
      );

      final pendingAfter = after.where((i) => !i.isProcedureCompleted).toList();
      final doneAfter = after.where((i) => i.isProcedureCompleted).toList();
      expect(pendingAfter.map((e) => e.patientId).toList(), ['pat-2']);
      expect(doneAfter.map((e) => e.patientId).toList(), ['pat-1']);
      expect(doneAfter.first.lastCompletedProcedure, 'Restauração');
    });

    testWidgets('AgendaScreen exibe aba Lista de Espera com senha, posição e pacientes na frente (sem Cadastro #N)', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final clinic = Clinic(
        id: 'cli-1',
        name: 'Clinica I',
        description: '',
        location: 'Sala 1',
        capacity: 10,
      );
      final patients = [
        Patient(
          id: 'pat-1',
          fullName: 'Carlos Primeiro',
          cpf: '111',
          prontuarioCode: 'PR-A2K4M6',
          registrationOrder: 1,
          birthDate: DateTime(1990, 1, 1),
          createdAt: DateTime(2026, 1, 10, 8, 0),
        ),
        Patient(
          id: 'pat-2',
          fullName: 'Daniela Segunda',
          cpf: '222',
          prontuarioCode: 'PR-B3N5P7',
          registrationOrder: 2,
          birthDate: DateTime(1992, 5, 1),
          createdAt: DateTime(2026, 1, 10, 9, 0),
        ),
      ];
      final now = DateTime.now();
      final appointments = [
        Appointment(
          id: 'appt-1',
          patientId: 'pat-1',
          patientName: 'Carlos Primeiro',
          patientRegistrationOrder: 1,
          patientProntuarioCode: 'PR-A2K4M6',
          doctorId: 'doc-1',
          doctorName: 'Prof. Marcos',
          studentName: 'Dupla 01 — João & Maria',
          startTime: DateTime(now.year, now.month, now.day, 9, 0),
          endTime: DateTime(now.year, now.month, now.day, 10, 0),
          status: AppointmentStatus.inProgress,
          procedureName: 'Restauração',
          clinicId: 'cli-1',
          clinicName: 'Clinica I',
        ),
      ];

      final fakeApptRepo = _LiveQueueAppointmentRepository(
        patients: patients,
        appointments: appointments,
        clinics: [clinic],
      );
      final fakeWaitListRepo = _LiveWaitListRepository([
        WaitListEntry(
          id: 'wl-1',
          patientId: 'pat-1',
          patientName: 'Carlos Primeiro',
          clinicId: 'cli-1',
          clinicName: 'Clinica I',
          priority: 'Normal',
          specialty: 'RestorativeDentistry',
          createdAt: DateTime(2026, 1, 10, 8, 0),
          queueNumber: 1,
        ),
        WaitListEntry(
          id: 'wl-2',
          patientId: 'pat-2',
          patientName: 'Daniela Segunda',
          clinicId: 'cli-1',
          clinicName: 'Clinica I',
          priority: 'Normal',
          specialty: 'IntegratedClinic',
          createdAt: DateTime(2026, 1, 10, 9, 0),
          queueNumber: 2,
        ),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith(
              (ref) => _FakeAuthViewModel(
                ref,
                const User(
                  id: 'prof-queue-1',
                  name: 'Prof. Marcos',
                  email: 'marcos@ufma.br',
                  role: UserRole.professor,
                ),
              ),
            ),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepository([clinic])),
            appointmentRepositoryProvider.overrideWithValue(fakeApptRepo),
            waitListRepositoryProvider.overrideWithValue(fakeWaitListRepo),
            allAppointmentsProvider.overrideWith((ref) async => List<Appointment>.from(appointments)),
          ],
          child: const MaterialApp(home: AgendaScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Ordem de Cadastro foi removida e substituída por Lista de Espera
      expect(find.text('Ordem de Cadastro'), findsNothing);
      expect(find.text('Lista de Espera'), findsOneWidget);
      expect(find.text('Cadastro #1'), findsNothing);
      expect(find.text('Cadastro #2'), findsNothing);

      // Alterna para visualização "Lista de Espera"
      await tester.tap(find.text('Lista de Espera'));
      await tester.pumpAndSettle();

      expect(find.text('Carlos Primeiro'), findsOneWidget);
      expect(find.text('Daniela Segunda'), findsOneWidget);
      expect(find.text('Senha #001'), findsNothing);
      expect(find.text('Senha #002'), findsNothing);
      expect(find.textContaining('de espera'), findsNothing);
      expect(find.textContaining('Aguardando desde:'), findsNWidgets(2));
      expect(find.text('Posição 1º • Próximo a ser chamado'), findsOneWidget);
      expect(find.text('Posição 2º • 1 paciente na frente'), findsOneWidget);
      expect(find.text('Especialidade: Dentística'), findsOneWidget);
      expect(find.text('Especialidade: Clínica Integrada'), findsOneWidget);
      expect(find.textContaining('IntegratedClinic'), findsNothing);
      expect(find.textContaining('RestorativeDentistry'), findsNothing);
      expect(find.text('Cadastro #1'), findsNothing);
      expect(find.text('Cadastro #2'), findsNothing);

      // Remove o primeiro paciente da fila -> o segundo sobe para 1º sem exibir senha!
      await tester.tap(find.byType(PopupMenuButton<String>).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Marcar como Resolvido'));
      await tester.pumpAndSettle();

      expect(find.text('Carlos Primeiro'), findsNothing);
      expect(find.text('Daniela Segunda'), findsOneWidget);
      expect(find.text('Senha #002'), findsNothing);
      expect(find.textContaining('Aguardando desde:'), findsOneWidget);
      expect(find.text('Posição 1º • Próximo a ser chamado'), findsOneWidget);
    });

    testWidgets('Adicionar à Lista de Espera permite pesquisar paciente por prontuário, CPF ou nome', (tester) async {
      await tester.binding.setSurfaceSize(const Size(1280, 900));
      addTearDown(() => tester.binding.setSurfaceSize(null));

      final clinic = Clinic(
        id: 'cli-1',
        name: 'Clinica I',
        description: '',
        location: 'Sala 1',
        capacity: 10,
      );
      final patients = [
        Patient(
          id: 'pat-1',
          fullName: 'João da Silva',
          cpf: '123.456.789-00',
          prontuarioCode: 'PR-A2K4M6',
          birthDate: DateTime(1990, 1, 1),
          createdAt: DateTime(2026, 1, 10, 8, 0),
        ),
        Patient(
          id: 'pat-2',
          fullName: 'Maria Oliveira',
          cpf: '987.654.321-11',
          prontuarioCode: 'PR-B3N5P7',
          birthDate: DateTime(1992, 5, 1),
          createdAt: DateTime(2026, 1, 10, 9, 0),
        ),
      ];

      final fakeApptRepo = _LiveQueueAppointmentRepository(
        patients: patients,
        appointments: const [],
        clinics: [clinic],
      );
      final fakeWaitListRepo = _LiveWaitListRepository(const []);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith(
              (ref) => _FakeAuthViewModel(
                ref,
                const User(
                  id: 'rec-1',
                  name: 'Recepção',
                  email: 'rec@ufma.br',
                  role: UserRole.recepcionista,
                ),
              ),
            ),
            patientRepositoryProvider.overrideWithValue(_FakePatientRepository(patients)),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepository([clinic])),
            appointmentRepositoryProvider.overrideWithValue(fakeApptRepo),
            waitListRepositoryProvider.overrideWithValue(fakeWaitListRepo),
            allAppointmentsProvider.overrideWith((ref) async => const <Appointment>[]),
          ],
          child: const MaterialApp(home: AgendaScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Lista de Espera'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('ADICIONAR À FILA'));
      await tester.pumpAndSettle();

      final searchField = find.widgetWithText(
        TextField,
        'Pesquisar Paciente (Nome, CPF ou Prontuário)',
      );
      expect(searchField, findsOneWidget);

      // 1. Pesquisa por código de prontuário (sem hífen)
      await tester.enterText(searchField, 'B3N5P7');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.text('Maria Oliveira'), findsOneWidget);
      expect(find.text('João da Silva'), findsNothing);

      // 2. Pesquisa por CPF (somente dígitos)
      await tester.enterText(searchField, '12345678900');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.text('João da Silva'), findsOneWidget);
      expect(find.text('Maria Oliveira'), findsNothing);

      // 3. Pesquisa por nome (sem acento)
      await tester.enterText(searchField, 'joao');
      await tester.pump(const Duration(milliseconds: 350));
      await tester.pumpAndSettle();
      expect(find.text('João da Silva'), findsOneWidget);
      expect(find.text('Maria Oliveira'), findsNothing);

      // Seleciona João da Silva e confirma inclusão na fila
      await tester.tap(find.text('João da Silva'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirmar'));
      await tester.pumpAndSettle();

      expect(fakeWaitListRepo.entries, hasLength(1));
      expect(fakeWaitListRepo.entries.first.patientId, 'pat-1');
      expect(fakeWaitListRepo.entries.first.patientName, 'João da Silva');
    });
  });

  group('4. Linha do tempo exibe a dupla responsável em cada alteração', () {
    test('ProntuarioRepository grava e retorna dupla responsável para cada tipo de alteração offline', () async {
      OfflineDemoSession.isActive = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const pairName = 'Dupla 04 — Ana Paula & Lucas Mendes';
      final repo = ProntuarioRepository(
        _buildTestApiClient(),
        db,
        null,
        (_) => pairName,
      );

      const patId = 'd0000000-0000-4000-8000-000000000777';
      await repo.saveOdontogram(Odontogram(
        id: 'odo-1',
        patientId: patId,
        teeth: const [
          ToothCondition(
            toothNumber: 16,
            surfaces: [ToothSurface.occlusal],
            condition: ConditionType.decayed,
          ),
        ],
        updatedAt: DateTime.now(),
        updatedBy: 'aluno-1',
      ));
      await repo.saveEndodontia('anamnese_$patId', {'queixaPrincipal': 'Dor ao frio'});
      await repo.saveTreatmentPlan(TreatmentPlan(
        id: 'tp-1',
        patientId: patId,
        description: 'Plano inicial',
        status: TreatmentPlanStatus.draft,
        items: const [
          TreatmentItem(
            id: 'it-1',
            procedureId: 'proc-1',
            procedureName: 'Restauração de Resina',
            toothNumber: 16,
            status: TreatmentItemStatus.pending,
          ),
        ],
        createdAt: DateTime.now(),
      ));
      await repo.addEvolution(patId, 'Restauração dente 16 realizada', 'prof-1');

      final timeline = await repo.getClinicalTimeline(patId);
      expect(timeline.length, greaterThanOrEqualTo(4));
      for (final event in timeline) {
        expect(
          event['responsiblePair'],
          equals(pairName),
          reason: 'Evento ${event['category']} (${event['title']}) sem dupla responsável correta',
        );
      }
    });

    testWidgets('ClinicalTimelineScreen exibe Dupla responsável em todos os cards', (tester) async {
      final mockEvents = [
        {
          'id': 'ev-1',
          'category': 'evolution',
          'title': 'Evolução Clínica (Clinica I)',
          'description': 'Restauração concluída',
          'date': '2026-12-10T10:00:00Z',
          'badge': 'Assinada',
          'responsiblePair': 'Dupla 02 — Beatriz & Pedro',
        },
        {
          'id': 'od-1',
          'category': 'odontogram',
          'title': 'Odontograma Atualizado',
          'description': '2 dente(s)/face(s) registrado(s).',
          'date': '2026-12-10T09:30:00Z',
          'badge': '2 registro(s)',
          'responsiblePair': 'Dupla 05 — Carla & Rafael',
        },
        {
          'id': 'sh-1',
          'category': 'sheet',
          'title': 'Anamnese (v2)',
          'description': 'Ficha clínica registrada na versão 2.',
          'date': '2026-12-09T15:00:00Z',
          'badge': 'v2',
          'sheetType': 'anamnese',
          'responsiblePair': 'Dupla 01 — João & Maria',
        },
      ];

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            clinicalTimelineProvider('pat-1').overrideWith((ref) async => mockEvents),
          ],
          child: const MaterialApp(
            home: ClinicalTimelineScreen(patientId: 'pat-1', patientName: 'Maria Silva'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Dupla responsável: Dupla 02 — Beatriz & Pedro'), findsOneWidget);
      expect(find.text('Dupla responsável: Dupla 05 — Carla & Rafael'), findsOneWidget);
      expect(find.text('Dupla responsável: Dupla 01 — João & Maria'), findsOneWidget);
    });
  });
}
