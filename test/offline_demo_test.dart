import 'package:drift/drift.dart' hide isNotNull, isNull;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/agenda/data/repositories/appointment_repository.dart';
import 'package:promt/features/agenda/data/repositories/wait_list_repository.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/auth/presentation/views/login_screen.dart';
import 'package:promt/features/dashboard/data/repositories/dashboard_repository.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';
import 'package:promt/features/patients/data/repositories/patient_repository.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/prontuario/data/repositories/prontuario_repository.dart';
import 'package:promt/features/reports/data/repositories/reports_repository.dart';
import 'package:promt/features/users/data/repositories/user_management_repository.dart';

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

void main() {
  tearDown(() {
    OfflineDemoSession.isActive = false;
  });

  group('OfflineDemoSeeder & OfflineDemoSession', () {
    test('seed starts with zero patients and zero pre-existing students/professors while providing official clinics', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await OfflineDemoSeeder.seed(db);

      expect(await db.select(db.patientsLocal).get(), isEmpty);
      expect(await db.select(db.usersLocal).get(), isEmpty);
      expect(await db.select(db.appointmentsLocal).get(), isEmpty);
      expect(await db.select(db.waitListLocal).get(), isEmpty);
      expect(await db.select(db.evolutionsLocal).get(), isEmpty);
      expect(await db.select(db.odontogramLocal).get(), isEmpty);
      expect((await db.select(db.clinicsLocal).get()).length, 11);
    });

    test('demo session isolates real cached patients and users and lets user add/edit/delete test records offline', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const realPatientId = '11111111-1111-4111-8111-111111111111';
      await db.into(db.patientsLocal).insert(
            PatientsLocalCompanion.insert(
              id: realPatientId,
              fullName: 'Paciente Real Preservado',
              cpf: '99988877766',
              birthDate: DateTime(1990, 1, 1),
              createdAt: DateTime.now(),
              isSynced: const Value(true),
            ),
          );
      const realUserId = '22222222-2222-4222-8222-222222222222';
      await db.into(db.usersLocal).insert(
            UsersLocalCompanion.insert(
              id: realUserId,
              name: 'Professor Real Preservado',
              email: 'prof.real@ufma.br',
              role: 'professor',
            ),
          );

      final storage = StorageService(_MemorySecureStorage());
      bool sessionExpiredCalled = false;
      final api = ApiClient(
        storage,
        '127.0.0.1',
        onSessionExpired: () => sessionExpiredCalled = true,
      );

      OfflineDemoSession.isActive = true;
      await OfflineDemoSeeder.seed(db);

      final patientRepo = PatientRepository(api, db);
      final userRepo = UserManagementRepository(api, db);
      final appointmentRepo = AppointmentRepository(api, db);
      final prontuarioRepo = ProntuarioRepository(api, db);
      final waitListRepo = WaitListRepository(api, db);
      final reportsRepo = ReportsRepository(api, db);
      final statsRepo = StatisticalStudiesRepository(api, db);
      final dashboardRepo = DashboardRepository(db);

      // Começa com 0 pacientes e 0 alunos/professores visíveis no Modo Demo Offline
      expect(await patientRepo.getPatients(), isEmpty);
      expect(await userRepo.getUsers(), isEmpty);
      await userRepo.createUser(
        const User(
          id: '',
          name: 'Prof. Teste Demo',
          email: 'prof.teste@demo.ufma.br',
          role: UserRole.professor,
        ),
        '123456',
      );
      expect((await userRepo.getUsers()).length, 1);
      final initialSummary = await dashboardRepo.watchSummary().first;
      expect(initialSummary.totalPacientes, 0);

      // Usuário demo cadastra um paciente teste
      final created = await patientRepo.createPatient(
        Patient(
          id: '',
          fullName: 'Paciente Teste Demo',
          cpf: '12345678901',
          birthDate: DateTime(1995, 6, 15),
          createdAt: DateTime.now(),
        ),
      );
      expect(OfflineDemoSession.isDemoId(created.id), isTrue);
      expect(created.isSynced, isTrue);

      final listed = await patientRepo.getPatients();
      expect(listed.length, 1);
      expect(listed.first.fullName, 'Paciente Teste Demo');

      await patientRepo.updatePatient(created.copyWith(phone: '(98) 99999-0000'));

      // Agendar consulta, adicionar lista de espera e evolução para o paciente teste
      final clinicId = (await db.select(db.clinicsLocal).get()).first.id;
      final now = DateTime.now();
      final scheduled = await appointmentRepo.scheduleAppointment(
        Appointment(
          id: '',
          patientId: created.id,
          patientName: created.fullName,
          doctorId: kDemoOfflineUserId,
          doctorName: 'Prof. Demo',
          startTime: DateTime(now.year, now.month, now.day, 10, 0),
          endTime: DateTime(now.year, now.month, now.day, 11, 0),
          status: AppointmentStatus.scheduled,
          clinicId: clinicId,
        ),
      );
      expect(OfflineDemoSession.isDemoId(scheduled.id), isTrue);
      await appointmentRepo.updateAppointmentStatus(scheduled.id, AppointmentStatus.completed);

      await waitListRepo.addToWaitList(
        WaitListEntry(
          id: '',
          patientId: created.id,
          patientName: created.fullName,
          clinicId: clinicId,
          priority: 'Alta',
          specialty: 'Endodontia',
          createdAt: now,
        ),
      );
      expect(await waitListRepo.getWaitListByClinic(clinicId), hasLength(1));

      await prontuarioRepo.addEvolution(created.id, 'Evolução do paciente teste', '');
      final evos = await prontuarioRepo.getEvolutions(created.id);
      expect(evos, hasLength(1));
      await prontuarioRepo.signEvolution(evos.first.id);

      await prontuarioRepo.saveEndodontia('anamnese_${created.id}', {
        'queixaPrincipal': 'Avaliação teste',
      });
      final summary = await prontuarioRepo.getProntuarioSummary(created.id);
      expect((summary['sheets'] as Map).containsKey('anamnese'), isTrue);
      expect(summary['evolutionsCount'], 1);

      // Relatórios, Dashboard e Painel Estatístico refletem apenas os dados teste
      final dashAfter = await dashboardRepo.watchSummary().first;
      expect(dashAfter.totalPacientes, 1);
      expect(dashAfter.agendamentosHoje, 1);
      expect(dashAfter.atendimentos, 1);

      final metrics = await reportsRepo.getClinicMetrics(
        start: now.subtract(const Duration(days: 7)),
        end: now.add(const Duration(days: 7)),
      );
      expect(metrics.totalProceduresThisMonth, 1);

      final stats = await statsRepo.getStatisticalStudies();
      expect((stats['patientDataset'] as List).length, 1);

      // Ao limpar (saída do modo demo), o paciente teste some e o paciente real é preservado
      await OfflineDemoSeeder.cleanup(db);
      OfflineDemoSession.isActive = false;

      final remainingPatients = await db.select(db.patientsLocal).get();
      expect(remainingPatients.length, 1);
      expect(remainingPatients.first.id, realPatientId);
      final remainingUsers = await db.select(db.usersLocal).get();
      expect(remainingUsers.length, 1);
      expect(remainingUsers.first.id, realUserId);
      expect(await db.select(db.appointmentsLocal).get(), isEmpty);
      expect(await db.select(db.evolutionsLocal).get(), isEmpty);
      expect(await db.select(db.waitListLocal).get(), isEmpty);
      expect(sessionExpiredCalled, isFalse);
    });

    test('AuthViewModel loginOfflineDemo starts empty, allows adding test patients, survives handleSessionExpired, and cleans up on logout', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(StorageService(_MemorySecureStorage())),
        ],
      );
      addTearDown(container.dispose);

      final vm = container.read(authViewModelProvider.notifier);
      await vm.loginOfflineDemo();

      expect(OfflineDemoSession.isActive, isTrue);
      expect(container.read(authViewModelProvider).user?.id, kDemoOfflineUserId);
      expect(await db.select(db.patientsLocal).get(), isEmpty);

      // Adiciona paciente teste estando logado no Modo Demo Offline
      final patientRepo = PatientRepository(
        ApiClient(StorageService(_MemorySecureStorage()), '127.0.0.1'),
        db,
      );
      await patientRepo.createPatient(
        Patient(
          id: '',
          fullName: 'Paciente Teste 1',
          cpf: '11122233344',
          birthDate: DateTime(1998, 3, 12),
          createdAt: DateTime.now(),
        ),
      );
      expect((await db.select(db.patientsLocal).get()).length, 1);

      // Não deve expulsar para o login caso handleSessionExpired seja disparado
      vm.handleSessionExpired();
      expect(container.read(authViewModelProvider).user?.id, kDemoOfflineUserId);

      // Ao sair, remove os pacientes teste criados e desativa o modo demo
      await vm.logout();
      expect(OfflineDemoSession.isActive, isFalse);
      expect(container.read(authViewModelProvider).user, isNull);
      expect(await db.select(db.patientsLocal).get(), isEmpty);
    });
  });

  testWidgets('LoginScreen displays Entrar em Modo Demo (Offline) button cleanly', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(StorageService(_MemorySecureStorage())),
        ],
        child: const MaterialApp(home: LoginScreen()),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Entrar no Sistema'), findsOneWidget);
    expect(find.text('Entrar em Modo Demo (Offline)'), findsOneWidget);
  });
}
