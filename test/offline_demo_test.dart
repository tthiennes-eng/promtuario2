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
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/auth/presentation/views/login_screen.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';
import 'package:promt/features/patients/data/repositories/patient_repository.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/prontuario/data/repositories/prontuario_repository.dart';
import 'package:promt/features/reports/data/repositories/reports_repository.dart';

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
    test('seed populates realistic fictitious patients, clinics, appointments, sheets, and evolutions all marked synced', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await OfflineDemoSeeder.seed(db);

      final patients = await db.select(db.patientsLocal).get();
      final clinics = await db.select(db.clinicsLocal).get();
      final users = await db.select(db.usersLocal).get();
      final appointments = await db.select(db.appointmentsLocal).get();
      final waitList = await db.select(db.waitListLocal).get();
      final evolutions = await db.select(db.evolutionsLocal).get();
      final sheets = await db.select(db.odontogramLocal).get();
      final treatmentItems = await db.select(db.treatmentItemsLocal).get();

      expect(patients.length, 6);
      expect(patients.every((p) => p.isSynced), isTrue);
      expect(clinics.length, 11);
      expect(users.length, 5);
      expect(appointments.length, 8);
      expect(appointments.every((a) => a.isSynced), isTrue);
      expect(waitList.length, 2);
      expect(evolutions.length, 6);
      expect(evolutions.every((e) => e.isSynced), isTrue);
      expect(sheets.length, greaterThanOrEqualTo(18));
      expect(sheets.every((s) => s.isSynced), isTrue);
      expect(treatmentItems.length, 6);
    });

    test('cleanup removes only demo records and preserves real clinic data', () async {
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

      await OfflineDemoSeeder.seed(db);
      expect((await db.select(db.patientsLocal).get()).length, 7);

      await OfflineDemoSeeder.cleanup(db);

      final remainingPatients = await db.select(db.patientsLocal).get();
      expect(remainingPatients.length, 1);
      expect(remainingPatients.first.id, realPatientId);
      expect((await db.select(db.appointmentsLocal).get()), isEmpty);
      expect((await db.select(db.evolutionsLocal).get()), isEmpty);
      expect((await db.select(db.odontogramLocal).get()), isEmpty);
      expect((await db.select(db.waitListLocal).get()), isEmpty);
    });

    test('repositories support full offline demo CRUD, reports, and statistical studies without network', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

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
      final appointmentRepo = AppointmentRepository(api, db);
      final prontuarioRepo = ProntuarioRepository(api, db);
      final waitListRepo = WaitListRepository(api, db);
      final reportsRepo = ReportsRepository(api, db);
      final statsRepo = StatisticalStudiesRepository(api, db);

      // Criar, atualizar e remover paciente offline em modo demo
      final created = await patientRepo.createPatient(
        Patient(
          id: '',
          fullName: 'Paciente Novo Teste',
          cpf: '77766655544',
          birthDate: DateTime(2000, 6, 10),
          createdAt: DateTime.now(),
        ),
      );
      expect(OfflineDemoSession.isDemoId(created.id), isTrue);
      expect(created.isSynced, isTrue);

      await patientRepo.updatePatient(created.copyWith(phone: '(98) 99999-0000'));
      await patientRepo.deletePatient(created.id);

      // Agendar e atualizar consulta offline
      final now = DateTime.now();
      final scheduled = await appointmentRepo.scheduleAppointment(
        Appointment(
          id: '',
          patientId: '${kDemoOfflineIdPrefix}000000000001',
          patientName: 'Maria Clara Oliveira Santos',
          doctorId: kDemoOfflineUserId,
          doctorName: 'Prof. Demo',
          startTime: DateTime(now.year, now.month, now.day, 16, 0),
          endTime: DateTime(now.year, now.month, now.day, 17, 0),
          status: AppointmentStatus.scheduled,
          clinicId: (await db.select(db.clinicsLocal).get()).first.id,
        ),
      );
      expect(OfflineDemoSession.isDemoId(scheduled.id), isTrue);
      await appointmentRepo.updateAppointmentStatus(scheduled.id, AppointmentStatus.completed);

      // Evolução, assinatura e resumo do prontuário offline
      const p1 = '${kDemoOfflineIdPrefix}000000000001';
      await prontuarioRepo.addEvolution(p1, 'Evolução criada em modo demo', '');
      final evos = await prontuarioRepo.getEvolutions(p1);
      expect(evos.length, greaterThanOrEqualTo(3));
      await prontuarioRepo.signEvolution(evos.first.id);

      final summary = await prontuarioRepo.getProntuarioSummary(p1);
      expect(summary['odontogramTeethCount'], 4);
      expect((summary['sheets'] as Map).containsKey('anamnese'), isTrue);
      expect((summary['sheets'] as Map).containsKey('endodontia'), isTrue);

      // Lista de espera offline
      final waitEntries = await waitListRepo.getWaitListByClinic(
        (await db.select(db.waitListLocal).get()).first.clinicId,
      );
      expect(waitEntries, isNotEmpty);

      // Relatórios & Painel Estatístico offline
      final metrics = await reportsRepo.getClinicMetrics(
        start: now.subtract(const Duration(days: 30)),
        end: now.add(const Duration(days: 7)),
      );
      expect(metrics.totalProceduresThisMonth, greaterThan(0));
      expect(metrics.specialtyProduction, isNotEmpty);

      final stats = await statsRepo.getStatisticalStudies();
      expect((stats['patientDataset'] as List).length, 6);

      // Nunca deve disparar expiração de sessão
      expect(sessionExpiredCalled, isFalse);
    });

    test('AuthViewModel loginOfflineDemo survives handleSessionExpired and cleans up on logout', () async {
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
      expect((await db.select(db.patientsLocal).get()).length, 6);

      // Não deve expulsar para o login caso handleSessionExpired seja disparado
      vm.handleSessionExpired();
      expect(container.read(authViewModelProvider).user?.id, kDemoOfflineUserId);

      // Ao sair, limpa os dados fictícios e desativa o modo demo
      await vm.logout();
      expect(OfflineDemoSession.isActive, isFalse);
      expect(container.read(authViewModelProvider).user, isNull);
      expect((await db.select(db.patientsLocal).get()), isEmpty);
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
