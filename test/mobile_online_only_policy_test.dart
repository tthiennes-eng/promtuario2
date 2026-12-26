import 'dart:io';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/providers/sync_status_provider.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/core/widgets/sync_now_button.dart';
import 'package:promt/features/agenda/data/repositories/appointment_repository.dart';
import 'package:promt/features/agenda/data/repositories/wait_list_repository.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/audit/data/repositories/audit_repository.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/auth/presentation/views/login_screen.dart';
import 'package:promt/features/dashboard/data/repositories/dashboard_repository.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';
import 'package:promt/features/dashboard/domain/services/statistical_engine.dart';
import 'package:promt/features/notifications/data/repositories/notification_repository.dart';
import 'package:promt/features/patients/data/repositories/patient_repository.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/procedures/data/repositories/procedures_repository.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/prontuario/data/repositories/attachment_repository.dart';
import 'package:promt/features/prontuario/data/repositories/prontuario_repository.dart';
import 'package:promt/features/prontuario/data/services/prontuario_pdf_service.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'package:promt/features/reports/data/repositories/reports_repository.dart';
import 'package:promt/features/users/data/repositories/user_management_repository.dart';

class _StubStorage extends StorageService {
  @override
  Future<String?> getAccessToken() async => 'fake-token';
  @override
  Future<String?> getRefreshToken() async => 'fake-refresh';
  @override
  Future<void> clearSession() async {}
  @override
  Future<String?> getSavedEmail() async => null;
}

class _FakeAuthViewModel extends AuthViewModel {
  _FakeAuthViewModel(super.ref, User? user) {
    state = AuthState(user: user, isInitialized: true);
  }
}

ApiClient _buildMockApiClient(
  Future<void> Function(RequestOptions options, RequestInterceptorHandler handler) onRequest,
) {
  final client = ApiClient(_StubStorage(), 'localhost:5000');
  client.instance.interceptors.clear();
  client.instance.interceptors.add(
    InterceptorsWrapper(onRequest: onRequest),
  );
  return client;
}

ApiClient _buildOfflineApiClient() {
  return _buildMockApiClient((options, handler) async {
    handler.reject(
      DioException(
        requestOptions: options,
        type: DioExceptionType.connectionError,
        message: 'Sem rede',
      ),
    );
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    OfflineDemoSession.isActive = false;
    OfflinePolicy.debugOverrideOfflineEnabled = false;
  });

  tearDown(() {
    OfflineDemoSession.isActive = false;
    OfflinePolicy.debugOverrideOfflineEnabled = null;
  });

  group('Política Offline (Desktop habilitado vs Celular somente online)', () {
    test('OfflinePolicy alterna corretamente entre desktop e celular', () {
      expect(OfflinePolicy.isOfflineModeEnabled, isFalse);
      expect(OfflinePolicy.isOnlineOnly, isTrue);
      expect(
        () => OfflinePolicy.ensureOfflineAllowed(),
        throwsA(isA<OfflineDisabledException>()),
      );

      OfflinePolicy.debugOverrideOfflineEnabled = true;
      expect(OfflinePolicy.isOfflineModeEnabled, isTrue);
      expect(OfflinePolicy.isOnlineOnly, isFalse);
      expect(() => OfflinePolicy.ensureOfflineAllowed(), returnsNormally);
    });

    test('PatientRepository no celular não grava SQLite e falha explicitamente sem conexão', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const patientId = '11111111-1111-4111-8111-111111111111';
      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: patientId,
          fullName: 'Paciente Cache Legado',
          cpf: '12345678909',
          birthDate: DateTime(1990, 1, 1),
          phone: const Value('98999990000'),
          createdAt: DateTime(2026, 12, 26),
          isSynced: const Value(true),
        ),
      );

      final offlineRepo = PatientRepository(_buildOfflineApiClient(), db);

      await expectLater(
        offlineRepo.getPatients(),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getPatientById(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getPatientHistory(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      expect(await offlineRepo.getLocalPatients(), isEmpty);

      final newPatient = Patient(
        id: '22222222-2222-4222-8222-222222222222',
        fullName: 'Novo Paciente',
        cpf: '52998224725',
        birthDate: DateTime(1995, 5, 10),
        phone: '98988887777',
        createdAt: DateTime(2026, 12, 26),
      );
      await expectLater(
        offlineRepo.createPatient(newPatient),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.updatePatient(newPatient),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.deletePatient(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );

      // Com API online no celular, retorna dados mas NÃO salva em patientsLocal
      await (db.delete(db.patientsLocal)).go();
      final onlineApi = _buildMockApiClient((options, handler) async {
        handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 200,
            data: {
              'items': [
                {
                  'id': patientId,
                  'fullName': 'Maria Online',
                  'cpf': '12345678909',
                  'birthDate': '1990-01-01T00:00:00Z',
                  'phone': '98999990000',
                  'createdAt': '2026-12-26T00:00:00Z',
                },
              ],
              'totalCount': 1,
            },
          ),
        );
      });
      final onlineRepo = PatientRepository(onlineApi, db);
      final list = await onlineRepo.getPatients();
      expect(list, hasLength(1));
      expect(list.first.fullName, 'Maria Online');
      expect(await db.select(db.patientsLocal).get(), isEmpty);
    });

    test('AppointmentRepository no celular bloqueia fallback/gravação offline e não cria cache', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final offlineRepo = AppointmentRepository(_buildOfflineApiClient(), db);
      final now = DateTime(2026, 12, 26, 10, 0);

      await expectLater(
        offlineRepo.getAppointments(
          start: DateTime(2026, 12, 1),
          end: DateTime(2026, 12, 31),
        ),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getRegistrationQueue(),
        throwsA(isA<OfflineDisabledException>()),
      );

      final appt = Appointment(
        id: '33333333-3333-4333-8333-333333333333',
        patientId: '11111111-1111-4111-8111-111111111111',
        patientName: 'Maria Online',
        doctorId: '44444444-4444-4444-8444-444444444444',
        doctorName: 'Prof. Teste',
        startTime: now,
        endTime: now.add(const Duration(minutes: 60)),
        status: AppointmentStatus.scheduled,
        clinicId: '55555555-5555-4555-8555-555555555555',
        clinicName: 'Clínica Integrada',
      );
      await expectLater(
        offlineRepo.scheduleAppointment(appt),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.updateAppointmentStatus(appt.id, AppointmentStatus.inProgress),
        throwsA(isA<OfflineDisabledException>()),
      );
      expect(await db.select(db.appointmentsLocal).get(), isEmpty);
    });

    test('ProntuarioRepository no celular não usa cache local nem grava rascunhos em SQLite', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const patientId = '11111111-1111-4111-8111-111111111111';
      final offlineRepo = ProntuarioRepository(_buildOfflineApiClient(), db);

      await expectLater(
        offlineRepo.getOdontogram(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.saveOdontogram(
          Odontogram(
            id: 'odo-1',
            patientId: patientId,
            teeth: const [],
            updatedAt: DateTime(2026, 12, 26),
            updatedBy: 'Aluno Teste',
          ),
        ),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getAnamneses(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.saveAnamnese(patientId, const {'queixa': 'Dor'}),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getEvolutions(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.addEvolution(
          patientId,
          'Restauração dente 16',
          '44444444-4444-4444-8444-444444444444',
        ),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getTreatmentPlans(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.saveTreatmentPlan(
          TreatmentPlan(
            id: 'tp111111-1111-4111-8111-111111111111',
            patientId: patientId,
            description: 'Plano de tratamento',
            createdAt: DateTime(2026, 12, 26),
            status: TreatmentPlanStatus.draft,
            items: const [],
          ),
        ),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getProntuarioSummary(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getClinicalTimeline(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getEndodontia(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getPeriograma(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.getClinicalSheetHistory(patientId, 'dentistica'),
        throwsA(isA<OfflineDisabledException>()),
      );

      expect(await db.select(db.odontogramLocal).get(), isEmpty);
      expect(await db.select(db.anamneseLocal).get(), isEmpty);
      expect(await db.select(db.evolutionsLocal).get(), isEmpty);
      expect(await db.select(db.treatmentItemsLocal).get(), isEmpty);
    });

    test('AttachmentRepository no celular não salva fila local nem pending_uploads', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const patientId = '11111111-1111-4111-8111-111111111111';
      final offlineRepo = AttachmentRepository(_buildOfflineApiClient(), db);

      await expectLater(
        offlineRepo.getAttachments(patientId),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        offlineRepo.deleteAttachment('att-1'),
        throwsA(isA<OfflineDisabledException>()),
      );

      final tmpFile = File('${Directory.systemTemp.path}/mobile_policy_test_${DateTime.now().microsecondsSinceEpoch}.dcm');
      await tmpFile.writeAsBytes(const [1, 2, 3, 4]);
      addTearDown(() async {
        if (await tmpFile.exists()) await tmpFile.delete();
      });

      await expectLater(
        offlineRepo.uploadAttachment(
          patientId,
          tmpFile,
          AttachmentType.xRay,
          description: 'tc.dcm',
        ),
        throwsA(isA<OfflineDisabledException>()),
      );
      expect(await db.select(db.attachmentsLocal).get(), isEmpty);
      expect(await offlineRepo.syncPendingAttachment('att-1'), isTrue);
    });

    test('Repositórios auxiliares no celular não gravam SQLite e falham offline', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final offlineApi = _buildOfflineApiClient();

      final waitListRepo = WaitListRepository(offlineApi, db);
      await expectLater(
        waitListRepo.getWaitListByClinic('clinic-1'),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        waitListRepo.addToWaitList(
          WaitListEntry(
            id: 'wl-1',
            patientId: 'p-1',
            patientName: 'Paciente',
            clinicId: 'c-1',
            priority: 'Normal',
            specialty: 'Endodontia',
            createdAt: DateTime(2026, 12, 26),
          ),
        ),
        throwsA(isA<OfflineDisabledException>()),
      );
      expect(await db.select(db.waitListLocal).get(), isEmpty);

      final procRepo = ProceduresRepository(offlineApi, db);
      await expectLater(
        procRepo.getClinics(),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        procRepo.saveClinic(const Clinic(id: 'c-1', name: 'Clínica A', isActive: true)),
        throwsA(isA<OfflineDisabledException>()),
      );
      expect(await db.select(db.clinicsLocal).get(), isEmpty);

      final usersRepo = UserManagementRepository(offlineApi, db);
      await expectLater(
        usersRepo.getUsers(),
        throwsA(isA<OfflineDisabledException>()),
      );
      expect(await db.select(db.usersLocal).get(), isEmpty);

      final reportsRepo = ReportsRepository(offlineApi, db);
      await expectLater(
        reportsRepo.getClinicMetrics(
          start: DateTime(2026, 12, 1),
          end: DateTime(2026, 12, 31),
        ),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        reportsRepo.getAcademicProduction(
          start: DateTime(2026, 12, 1),
          end: DateTime(2026, 12, 31),
        ),
        throwsA(isA<OfflineDisabledException>()),
      );

      final statsRepo = StatisticalStudiesRepository(offlineApi, db);
      await expectLater(
        statsRepo.getStatisticalStudies(
          start: DateTime(2026, 12, 1),
          end: DateTime(2026, 12, 31),
        ),
        throwsA(isA<OfflineDisabledException>()),
      );

      final dashboardRepo = DashboardRepository(db, offlineApi);
      await expectLater(
        dashboardRepo.watchSummary().first,
        throwsA(isA<OfflineDisabledException>()),
      );

      final auditRepo = AuditRepository(offlineApi, db);
      await auditRepo.registerAccess('p-1', 'VIEW');
      expect(await db.select(db.auditLocal).get(), isEmpty);
    });

    test('computePendingSyncSummary retorna zero no celular mesmo se houver linhas locais', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: 'p-1',
          fullName: 'Pendente',
          cpf: '12345678909',
          birthDate: DateTime(1990, 1, 1),
          phone: const Value('98999990000'),
          createdAt: DateTime(2026, 12, 26),
          isSynced: const Value(false),
        ),
      );

      final mobileSummary = await computePendingSyncSummary(db);
      expect(mobileSummary.total, 0);

      OfflinePolicy.debugOverrideOfflineEnabled = true;
      final desktopSummary = await computePendingSyncSummary(db);
      expect(desktopSummary.total, 1);
      expect(desktopSummary.patients, 1);
    });

    test('ClinicalSheetErrorView exibe ícone wifi_off e mensagem amigável para OfflineDisabledException', () {
      final info = ClinicalSheetErrorView.describeError(
        const OfflineDisabledException(),
        UserRole.aluno,
      );
      expect(info.icon, Icons.wifi_off_rounded);
      expect(info.title, contains('Sem conexão'));
      expect(info.message, contains('Wi-Fi'));
    });

    test('AuthViewModel.loginOfflineDemo é bloqueado no celular', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(_StubStorage()),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(authViewModelProvider.notifier);
      await notifier.loginOfflineDemo(role: UserRole.aluno);

      final state = container.read(authViewModelProvider);
      expect(state.user, isNull);
      expect(OfflineDemoSession.isActive, isFalse);
      expect(state.errorMessage, contains('computadores da clínica'));
    });

    testWidgets('LoginScreen oculta botões de Modo Demo Offline no celular e exibe no computador', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      // Modo Celular: botões Demo Offline ocultos
      OfflinePolicy.debugOverrideOfflineEnabled = false;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            storageServiceProvider.overrideWithValue(_StubStorage()),
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, null)),
          ],
          child: const MaterialApp(home: LoginScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Entrar em Modo Demo (Offline)'), findsNothing);
      expect(find.text('Entrar como Aluno (Demo Offline)'), findsNothing);

      // Modo Computador (Desktop): botões Demo Offline visíveis
      OfflinePolicy.debugOverrideOfflineEnabled = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            storageServiceProvider.overrideWithValue(_StubStorage()),
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, null)),
          ],
          child: const MaterialApp(home: LoginScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Entrar em Modo Demo (Offline)'), findsOneWidget);
      expect(find.text('Entrar como Aluno (Demo Offline)'), findsOneWidget);
    });

    testWidgets('SyncNowButton exibe Atualizar no celular e Sincronizar no computador', (tester) async {
      const student = User(
        id: 'u-1',
        name: 'Aluno Teste',
        email: 'aluno@ufma.br',
        role: UserRole.aluno,
      );

      OfflinePolicy.debugOverrideOfflineEnabled = false;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, student)),
            pendingSyncSummaryProvider.overrideWith((ref) async => const PendingSyncSummary()),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SyncNowButton()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Atualizar'), findsOneWidget);
      expect(find.text('Sincronizar'), findsNothing);

      OfflinePolicy.debugOverrideOfflineEnabled = true;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, student)),
            pendingSyncSummaryProvider.overrideWith((ref) async => const PendingSyncSummary()),
          ],
          child: const MaterialApp(
            home: Scaffold(body: SyncNowButton()),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Sincronizar'), findsOneWidget);
    });

    test('OfflinePolicy.isConnectivityError diferencia falha de rede de resposta HTTP do servidor', () {
      final req = RequestOptions(path: '/patients');
      final connErr = DioException(
        requestOptions: req,
        type: DioExceptionType.connectionError,
      );
      final server500 = DioException(
        requestOptions: req,
        type: DioExceptionType.badResponse,
        response: Response(requestOptions: req, statusCode: 500, data: {'message': 'Erro interno'}),
      );

      expect(OfflinePolicy.isConnectivityError(connErr), isTrue);
      expect(OfflinePolicy.isConnectivityError(const SocketException('No route')), isTrue);
      expect(OfflinePolicy.isConnectivityError(server500), isFalse);
      expect(OfflinePolicy.isConnectivityError(const FormatException('bad json')), isFalse);
    });

    test('No celular, HTTP 500 do servidor propaga DioException real e não é mascarado como sem Wi-Fi', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final api500 = _buildMockApiClient((options, handler) async {
        handler.reject(
          DioException(
            requestOptions: options,
            type: DioExceptionType.badResponse,
            response: Response(
              requestOptions: options,
              statusCode: 500,
              data: {'message': 'Erro interno no servidor'},
            ),
          ),
        );
      });

      final patientRepo = PatientRepository(api500, db);
      await expectLater(patientRepo.getPatients(), throwsA(isA<DioException>()));

      final apptRepo = AppointmentRepository(api500, db);
      await expectLater(
        apptRepo.getAppointments(start: DateTime(2026, 12, 1), end: DateTime(2026, 12, 31)),
        throwsA(isA<DioException>()),
      );

      final prontRepo = ProntuarioRepository(api500, db);
      await expectLater(prontRepo.getOdontogram('p-1'), throwsA(isA<DioException>()));
      await expectLater(prontRepo.signEvolution('evo-1'), throwsA(isA<DioException>()));

      final procRepo = ProceduresRepository(api500, db);
      await expectLater(procRepo.getClinics(), throwsA(isA<DioException>()));

      final reportsRepo = ReportsRepository(api500, db);
      await expectLater(
        reportsRepo.getClinicMetrics(start: DateTime(2026, 12, 1), end: DateTime(2026, 12, 31)),
        throwsA(isA<DioException>()),
      );

      final attachRepo = AttachmentRepository(api500, db);
      final tmpFile = File(
        '${Directory.systemTemp.path}/mobile_500_test_${DateTime.now().microsecondsSinceEpoch}.dcm',
      );
      await tmpFile.writeAsBytes(const [1, 2, 3]);
      addTearDown(() async {
        if (await tmpFile.exists()) await tmpFile.delete();
      });
      await expectLater(
        attachRepo.uploadAttachment('p-1', tmpFile, AttachmentType.xRay),
        throwsA(predicate((e) => e is! OfflineDisabledException && e.toString().contains('Erro interno'))),
      );
      await expectLater(
        attachRepo.deleteAttachment('att-1'),
        throwsA(predicate((e) => e is! OfflineDisabledException && e.toString().contains('Erro interno'))),
      );
    });

    test('ProntuarioRepository.signEvolution lança OfflineDisabledException sem Wi-Fi no celular', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final offlineRepo = ProntuarioRepository(_buildOfflineApiClient(), db);
      await expectLater(
        offlineRepo.signEvolution('evo-1'),
        throwsA(isA<OfflineDisabledException>()),
      );
    });

    test('Exportações locais de PDF e CSV são bloqueadas no celular', () async {
      await expectLater(
        ProntuarioPdfService.generateTreatmentPlansPdf(patientName: 'Maria Teste', plans: const []),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        StatisticalEngine.exportAnonymizedCsv(const []),
        throwsA(isA<OfflineDisabledException>()),
      );
      await expectLater(
        StatisticalEngine.exportStatisticalSummaryPdf(const {}),
        throwsA(isA<OfflineDisabledException>()),
      );
    });

    test('Desktop offline: PatientRepository.createPatient mantém paciente local em falha de rede e reverte em HTTP 400', () async {
      OfflinePolicy.debugOverrideOfflineEnabled = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final offlineRepo = PatientRepository(_buildOfflineApiClient(), db);
      final pOffline = Patient(
        id: '99999999-9999-4999-8999-999999999991',
        fullName: 'Paciente Offline Desktop',
        cpf: '52998224725',
        birthDate: DateTime(1992, 3, 15),
        phone: '98999990001',
        createdAt: DateTime(2026, 12, 26),
      );
      final saved = await offlineRepo.createPatient(pOffline);
      expect(saved.isSynced, isFalse);
      final rowsAfterOffline = await db.select(db.patientsLocal).get();
      expect(rowsAfterOffline.any((r) => r.id == pOffline.id && !r.isSynced), isTrue);

      final api400 = _buildMockApiClient((options, handler) async {
        handler.reject(
          DioException(
            requestOptions: options,
            type: DioExceptionType.badResponse,
            response: Response(
              requestOptions: options,
              statusCode: 400,
              data: {'message': 'CPF inválido'},
            ),
          ),
        );
      });
      final repo400 = PatientRepository(api400, db);
      final pRejected = pOffline.copyWith(id: '99999999-9999-4999-8999-999999999992');
      await expectLater(repo400.createPatient(pRejected), throwsException);
      final rowsAfter400 = await db.select(db.patientsLocal).get();
      expect(rowsAfter400.any((r) => r.id == pRejected.id), isFalse);
    });

    test('Mobile: ProntuarioRepository envia X-Responsible-Pair em mutações do Plano via mapa em memória', () async {
      OfflinePolicy.debugOverrideOfflineEnabled = false;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const patientId = '11111111-1111-4111-8111-111111111111';
      const planId = '22222222-2222-4222-8222-222222222222';
      final capturedHeaders = <String?>[];

      final api = _buildMockApiClient((options, handler) async {
        if (options.path.contains('TreatmentPlans/patient/')) {
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: [
                {
                  'id': planId,
                  'patientId': patientId,
                  'description': 'Plano Mobile',
                  'status': 'draft',
                  'createdAt': '2026-12-26T10:00:00Z',
                  'items': [],
                },
              ],
            ),
          );
          return;
        }
        capturedHeaders.add(options.headers['X-Responsible-Pair']?.toString());
        handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 200,
            data: {
              'id': planId,
              'patientId': patientId,
              'description': 'Plano Mobile',
              'status': 'approved',
              'createdAt': '2026-12-26T10:00:00Z',
              'items': [],
            },
          ),
        );
      });

      final repo = ProntuarioRepository(
        api,
        db,
        null,
        (pid) => pid == patientId ? 'Ana / Carlos' : null,
      );

      final loaded = await repo.getTreatmentPlans(patientId);
      expect(loaded, hasLength(1));

      await repo.approveTreatmentPlan(planId);
      await repo.updateTreatmentItemStatus(planId, 'item-1', 'completed');
      await repo.removeTreatmentItem(planId, 'item-1');

      expect(capturedHeaders, hasLength(3));
      for (final h in capturedHeaders) {
        expect(Uri.decodeComponent(h ?? ''), 'Ana / Carlos');
      }
      // Garante zero gravação em SQLite no celular
      expect(await db.select(db.odontogramLocal).get(), isEmpty);
    });

    test('Mobile: NotificationRepository, AuditRepository e UserManagementRepository lançam OfflineDisabledException sem Wi-Fi', () async {
      OfflinePolicy.debugOverrideOfflineEnabled = false;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final offlineApi = _buildOfflineApiClient();

      final notifRepo = NotificationRepository(offlineApi);
      await expectLater(notifRepo.getNotifications(), throwsA(isA<OfflineDisabledException>()));
      await expectLater(notifRepo.markAsRead('n-1'), throwsA(isA<OfflineDisabledException>()));
      await expectLater(notifRepo.deleteAllNotifications(), throwsA(isA<OfflineDisabledException>()));

      final auditRepo = AuditRepository(offlineApi, db);
      await expectLater(auditRepo.getLogsPage(), throwsA(isA<OfflineDisabledException>()));

      final userRepo = UserManagementRepository(offlineApi, db);
      const u = User(id: 'u-2', name: 'Novo', email: 'novo@ufma.br', role: UserRole.aluno);
      await expectLater(userRepo.createUser(u, 'Senha123!'), throwsA(isA<OfflineDisabledException>()));
      await expectLater(userRepo.toggleUserStatus('u-2', false), throwsA(isA<OfflineDisabledException>()));
      await expectLater(userRepo.updateUserRole('u-2', UserRole.professor), throwsA(isA<OfflineDisabledException>()));
    });
  });
}
