import 'dart:io';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/providers/sync_status_provider.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/core/widgets/sync_now_button.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/repositories/i_appointment_repository.dart';
import 'package:promt/features/agenda/presentation/views/add_appointment_screen.dart';
import 'package:promt/features/agenda/presentation/views/agenda_screen.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/domain/repositories/i_patient_repository.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';
import 'package:promt/features/prontuario/data/repositories/attachment_repository.dart';
import 'package:promt/features/prontuario/data/services/prontuario_pdf_service.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/domain/repositories/i_attachment_repository.dart';
import 'package:promt/features/prontuario/domain/repositories/i_prontuario_repository.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/documents_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/treatment_plan_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/views/anamnese_screen.dart';
import 'package:promt/features/prontuario/presentation/views/blood_pressure_history_screen.dart';
import 'package:promt/features/prontuario/presentation/views/exams_screen.dart';
import 'package:promt/features/prontuario/presentation/views/pending_approvals_screen.dart';
import 'package:promt/features/prontuario/presentation/views/prescription_screen.dart';
import 'package:promt/features/prontuario/presentation/views/prontuario_screen.dart';
import 'package:promt/features/prontuario/presentation/views/tcle_screen.dart';
import 'package:promt/features/users/domain/repositories/i_user_management_repository.dart';

class _MemSecureStorage extends FlutterSecureStorage {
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

class _FakeAuthViewModel extends AuthViewModel {
  _FakeAuthViewModel(super.ref, User? user) {
    state = AuthState(user: user, isInitialized: true);
  }
}

class _FakeRealtimeService implements RealtimeService {
  @override
  void on(String eventName, void Function(List<Object?>?) handler) {}

  @override
  void off(String eventName, [void Function(List<Object?>?)? handler]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeSheetNotifier extends EndodontiaViewModel {
  _FakeSheetNotifier(super.ref, super.patientId, Map<String, dynamic>? initial) {
    state = AsyncValue.data(initial);
  }

  Map<String, dynamic>? lastSaved;

  @override
  Future<void> load() async {}

  @override
  Future<void> save(Map<String, dynamic> data) async {
    lastSaved = Map<String, dynamic>.from(data);
    state = AsyncValue.data(lastSaved);
  }
}

class _FakeDocumentsNotifier extends DocumentsViewModel {
  _FakeDocumentsNotifier(super.ref, super.patientId) {
    state = const AsyncValue.data(<dynamic>[]);
  }

  @override
  Future<void> refresh() async {}
}

class _CapturingTreatmentPlanRepo implements IProntuarioRepository {
  final List<TreatmentPlan> stored;
  final List<TreatmentPlan> savedCalls = [];

  _CapturingTreatmentPlanRepo(this.stored);

  @override
  Future<List<TreatmentPlan>> getTreatmentPlans(String patientId) async =>
      List<TreatmentPlan>.from(stored);

  @override
  Future<void> saveTreatmentPlan(TreatmentPlan plan) async {
    savedCalls.add(plan);
    final idx = stored.indexWhere((p) => p.id == plan.id);
    if (idx >= 0) {
      stored[idx] = plan;
    } else {
      stored.insert(0, plan);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakePatientRepo implements IPatientRepository {
  final List<Patient> patients;
  _FakePatientRepo(this.patients);

  @override
  Future<List<Patient>> getPatients({int page = 1, String? query}) async => patients;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeUserRepo implements IUserManagementRepository {
  @override
  Future<List<User>> getUsers({UserRole? role, String? query}) async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeProceduresRepo implements IProceduresRepository {
  final List<Clinic> clinics;
  _FakeProceduresRepo(this.clinics);

  @override
  Future<List<Clinic>> getClinics({bool onlyActive = false}) async => clinics;

  @override
  Future<List<Procedure>> getProceduresByClinic(String clinicId) async => const [];

  @override
  Future<List<Procedure>> getAllProcedures() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeAppointmentRepo implements IAppointmentRepository {
  @override
  Future<List<Appointment>> getAppointments({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async =>
      const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => Future.value(const []);
}

void main() {
  setUpAll(() async {
    await initializeDateFormatting('pt_BR');
  });

  tearDown(() {
    OfflineDemoSession.isActive = false;
  });

  group('CRIT-08: StatisticalStudiesRepository offline RBAC redaction', () {
    test('redacts sensitive patientDataset and productivity tables for Student and unauthenticated roles', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final now = DateTime.now();
      await db.into(db.patientsLocal).insert(
            PatientsLocalCompanion.insert(
              id: 'p-rbac-1',
              fullName: 'Paciente Confidencial',
              cpf: '52998224725',
              birthDate: DateTime(1990, 5, 10),
              createdAt: now,
              isSynced: const Value(true),
            ),
          );
      await db.into(db.evolutionsLocal).insert(
            EvolutionsLocalCompanion.insert(
              id: 'evo-rbac-1',
              patientId: 'p-rbac-1',
              studentId: const Value('stu-1'),
              professorId: const Value('prof-1'),
              clinicId: const Value('cli-1'),
              description: 'Evolução de teste',
              createdAt: now,
              isSignedByProfessor: const Value(true),
              isSynced: const Value(true),
            ),
          );

      final api = ApiClient(StorageService(_MemSecureStorage()), '127.0.0.1');
      // Força fallback offline sem depender de rede
      api.instance.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) => handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.connectionError,
              error: 'offline',
            ),
          ),
        ),
      );

      final studentRepo = StatisticalStudiesRepository(
        api,
        db,
        getCurrentRole: () => UserRole.aluno,
      );
      final studentStats = await studentRepo.getStatisticalStudies();
      expect(studentStats['patientDataset'], isEmpty);
      final studentMgmt = studentStats['management'] as Map<String, dynamic>;
      expect(studentMgmt['productivityByStudent'], isEmpty);
      expect(studentMgmt['productivityByProfessor'], isEmpty);

      final anonRepo = StatisticalStudiesRepository(
        api,
        db,
        getCurrentRole: () => null,
      );
      final anonStats = await anonRepo.getStatisticalStudies();
      expect(anonStats['patientDataset'], isEmpty);

      final adminRepo = StatisticalStudiesRepository(
        api,
        db,
        getCurrentRole: () => UserRole.admin,
      );
      final adminStats = await adminRepo.getStatisticalStudies();
      expect((adminStats['patientDataset'] as List).length, 1);
    });
  });

  group('CRIT-11: AttachmentRepository preserves local record on HTTP 403', () {
    test('deleteAttachment rethrows 403 without deleting local SQLite record', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final now = DateTime.now();
      await db.into(db.attachmentsLocal).insert(
            AttachmentsLocalCompanion.insert(
              id: 'att-403',
              patientId: 'pat-1',
              localPath: const Value('/uploads/rx.png'),
              type: 'Radiografia',
              description: const Value('rx_periapical.png'),
              createdAt: now,
              isSynced: const Value(true),
            ),
          );

      final api = ApiClient(StorageService(_MemSecureStorage()), '127.0.0.1');
      api.instance.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) => handler.reject(
            DioException(
              requestOptions: options,
              type: DioExceptionType.badResponse,
              response: Response(
                requestOptions: options,
                statusCode: 403,
                data: {'message': 'Sem permissão para excluir anexo.'},
              ),
            ),
          ),
        ),
      );

      final repo = AttachmentRepository(api, db);
      await expectLater(
        repo.deleteAttachment('att-403'),
        throwsA(isA<Exception>()),
      );

      final remaining = await db.select(db.attachmentsLocal).get();
      expect(remaining, hasLength(1));
      expect(remaining.first.id, 'att-403');
      expect(remaining.first.pendingDeletion, isFalse);
    });
  });

  group('CRIT-12: TreatmentPlanViewModel starts a fresh plan after completed plan', () {
    test('addItem creates a new TreatmentPlan without reusing completed plan item UUIDs', () async {
      final completedPlan = TreatmentPlan(
        id: 'plan-old-completed',
        patientId: 'pat-12',
        description: 'Plano Anterior',
        status: TreatmentPlanStatus.completed,
        createdAt: DateTime(2026, 1, 10),
        items: const [
          TreatmentItem(
            id: 'old-item-uuid-1',
            procedureId: 'proc-1',
            procedureName: 'Profilaxia',
            toothNumber: 11,
            status: TreatmentItemStatus.completed,
          ),
        ],
      );
      final fakeRepo = _CapturingTreatmentPlanRepo([completedPlan]);
      final container = ProviderContainer(
        overrides: [
          prontuarioRepositoryProvider.overrideWithValue(fakeRepo),
          realtimeServiceProvider.overrideWithValue(_FakeRealtimeService()),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(treatmentPlanViewModelProvider('pat-12'), (_, __) {});
      addTearDown(sub.close);
      await Future<void>.delayed(Duration.zero);

      const newItem = TreatmentItem(
        id: 'new-item-uuid-2',
        procedureId: 'proc-2',
        procedureName: 'Restauração',
        toothNumber: 26,
        status: TreatmentItemStatus.pending,
      );
      await container.read(treatmentPlanViewModelProvider('pat-12').notifier).addItem(newItem);

      expect(fakeRepo.savedCalls, hasLength(1));
      final savedPlan = fakeRepo.savedCalls.single;
      expect(savedPlan.id, isNot(equals(completedPlan.id)));
      expect(savedPlan.status, TreatmentPlanStatus.draft);
      expect(savedPlan.items, hasLength(1));
      expect(savedPlan.items.single.id, 'new-item-uuid-2');
      expect(savedPlan.items.any((i) => i.id == 'old-item-uuid-1'), isFalse);
    });
  });

  group('CRIT-13 & CRIT-14: Blood pressure row IDs and deferred disposal', () {
    testWidgets('AnamneseScreen advances BP row ID sequence past loaded bp_N entries', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late _FakeSheetNotifier anamneseNotifier;
      final existingSheet = {
        'sistemico': {
          'pressao': {
            'sim': true,
            'afericoes': [
              {'id': 'bp_1', 'data': '10/12/2026', 'hora': '08:00', 'qual': '120/80', 'pulso': '72'},
              {'id': 'bp_2', 'data': '11/12/2026', 'hora': '09:00', 'qual': '130/85', 'pulso': '75'},
            ],
          },
        },
      };

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            endodontiaViewModelProvider('anamnese_pat-bp-seq').overrideWith((ref) {
              anamneseNotifier = _FakeSheetNotifier(ref, 'anamnese_pat-bp-seq', existingSheet);
              return anamneseNotifier;
            }),
          ],
          child: const MaterialApp(
            home: AnamneseScreen(patientId: 'pat-bp-seq', patientName: 'Paciente PA'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final addBtn = find.byKey(const Key('anamnese_add_bp_row_button'));
      await tester.ensureVisible(addBtn);
      await tester.tap(addBtn);
      await tester.pumpAndSettle();

      final thirdRow = find.byKey(const Key('anamnese_bp_row_2'));
      expect(thirdRow, findsOneWidget);
      final thirdQualField = find.descendant(of: thirdRow, matching: find.byType(TextFormField)).first;
      await tester.enterText(thirdQualField, '140/90');
      await tester.pumpAndSettle();

      final saveBtn = find.text('SALVAR FICHA DE ANAMNESE');
      await tester.ensureVisible(saveBtn);
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      final sistemico = anamneseNotifier.lastSaved!['sistemico'] as Map;
      final pressao = sistemico['pressao'] as Map;
      final saved = pressao['afericoes'] as List;
      final ids = saved.map((e) => (e as Map)['id'].toString()).toList();
      expect(ids.toSet().length, ids.length, reason: 'IDs de PA devem ser únicos após recarga: $ids');
      expect(ids, containsAll(['bp_1', 'bp_2', 'bp_3']));
    });

    testWidgets('BloodPressureHistoryScreen removes rows cleanly without disposed controller crash', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            endodontiaViewModelProvider('pressao_arterial_pat-bp-del').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'pressao_arterial_pat-bp-del', {
                'entries': [
                  {'id': 'e1', 'date': '10/12/2026', 'time': '08:00', 'pressure': '120/80'},
                  {'id': 'e2', 'date': '11/12/2026', 'time': '09:00', 'pressure': '140/90'},
                ],
              }),
            ),
          ],
          child: const MaterialApp(
            home: BloodPressureHistoryScreen(patientId: 'pat-bp-del', patientName: 'Paciente Delete PA'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const Key('bp_remove_button_0')));
      await tester.pump();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('140/90'), findsOneWidget);
      expect(find.text('120/80'), findsNothing);
    });
  });

  group('CRIT-15: AddAppointmentScreen handles null initialPatientName safely', () {
    testWidgets('mounts without TypeError when initialPatientId is set and initialPatientName is null', (tester) async {
      final patient = Patient(
        id: 'pat-null-name',
        fullName: 'Maria Sem Nome Inicial',
        cpf: '52998224725',
        birthDate: DateTime(1992, 4, 15),
        createdAt: DateTime(2026, 1, 1),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            realtimeServiceProvider.overrideWithValue(_FakeRealtimeService()),
            patientRepositoryProvider.overrideWithValue(_FakePatientRepo([patient])),
            userManagementRepositoryProvider.overrideWithValue(_FakeUserRepo()),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepo(const [])),
            appointmentRepositoryProvider.overrideWithValue(_FakeAppointmentRepo()),
          ],
          child: const MaterialApp(
            home: AddAppointmentScreen(
              initialPatientId: 'pat-null-name',
              initialPatientName: null,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Novo Agendamento'), findsOneWidget);
    });
  });

  group('HIGH-17: Fail-closed RBAC when unauthenticated (user == null)', () {
    testWidgets('AgendaScreen, TcleScreen, and PendingApprovalsScreen fail closed when user is null', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      // 1. AgendaScreen exibe faixa somente leitura quando user == null
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, null)),
            realtimeServiceProvider.overrideWithValue(_FakeRealtimeService()),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepo(const [])),
            appointmentRepositoryProvider.overrideWithValue(_FakeAppointmentRepo()),
          ],
          child: const MaterialApp(home: AgendaScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('agenda somente leitura'), findsOneWidget);

      // 2. TcleScreen oculta botão de registro quando user == null
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, null)),
            endodontiaViewModelProvider('tcle_pat-anon').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'tcle_pat-anon', null),
            ),
          ],
          child: const MaterialApp(
            home: TcleScreen(patientId: 'pat-anon', patientName: 'Paciente Anônimo'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Registrar Consentimento (TCLE)'), findsNothing);

      // 3. PendingApprovalsScreen oculta ações de assinatura quando user == null
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, null)),
            pendingApprovalsProvider.overrideWith(
              (ref) async => PendingApprovalsData(
                evolutions: [
                  PendingEvolutionItem(
                    id: 'evo-anon',
                    patientId: 'pat-anon',
                    patientName: 'Paciente Anônimo',
                    studentName: 'Aluno',
                    professorName: 'Prof',
                    clinicName: 'Clínica I',
                    description: 'Teste',
                    createdAt: DateTime(2026, 12, 13),
                  ),
                ],
                plans: const [],
              ),
            ),
          ],
          child: const MaterialApp(home: PendingApprovalsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Assinar Evolução'), findsNothing);
    });
  });

  group('HIGH-29: Prescription allergy safety & complete clinical PDF rendering', () {
    testWidgets('PrescriptionScreen renders red allergy alert even when qual field is empty', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith(
              (ref) => _FakeAuthViewModel(
                ref,
                const User(
                  id: 'prof-rx-1',
                  name: 'Prof. Prescritor',
                  email: 'prof@ufma.br',
                  role: UserRole.professor,
                ),
              ),
            ),
            documentsViewModelProvider('pat-alergia').overrideWith(
              (ref) => _FakeDocumentsNotifier(ref, 'pat-alergia'),
            ),
            endodontiaViewModelProvider('anamnese_pat-alergia').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'anamnese_pat-alergia', {
                'sistemico': {
                  'alergia': {'sim': true, 'qual': ''},
                },
              }),
            ),
            endodontiaViewModelProvider('odontopediatria_pat-alergia').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'odontopediatria_pat-alergia', null),
            ),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepo(const [])),
          ],
          child: const MaterialApp(
            home: PrescriptionScreen(patientId: 'pat-alergia', patientName: 'Paciente Alérgico'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Alergia informada na anamnese'), findsOneWidget);
      expect(find.textContaining('especificação não informada'), findsOneWidget);
    });

    test('ProntuarioPdfService renders TCLE strokes, PPR arch drawing, multi-plan PDF, and full prontuario PDF', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final tempDir = Directory.systemTemp.createTempSync('sigodonto_audit_pdf_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => tempDir.path,
      );
      addTearDown(
        () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null),
      );

      final tcleFile = await ProntuarioPdfService.generateTclePdf(
        patientName: 'Maria PDF',
        tcleData: {
          'accepted': true,
          'acceptedAt': '19/12/2026 10:00',
          'signerName': 'Maria PDF',
          'signerDocument': '52998224725',
          'strokes': [
            [
              {'x': 0.1, 'y': 0.5},
              {'x': 0.4, 'y': 0.3},
              {'x': 0.8, 'y': 0.6},
            ],
          ],
        },
      );
      expect(await tcleFile.exists(), isTrue);
      expect(await tcleFile.length(), greaterThan(1000));

      final pprFile = await ProntuarioPdfService.generatePprPdf(
        patientName: 'Maria PDF',
        pprData: {
          'arcada': 'maxila',
          'kennedy': 'Classe II',
          'modificacao': 'Modificação 1',
          'desenhoArcada': [
            {
              'color': 0xFFD32F2F,
              'points': [
                {'x': 0.2, 'y': 0.3},
                {'x': 0.5, 'y': 0.2},
                {'x': 0.8, 'y': 0.3},
              ],
            },
          ],
          'preparos': [
            {'tipo': 'Nicho oclusal', 'denteFace': '16 (M)'},
          ],
        },
      );
      expect(await pprFile.exists(), isTrue);
      expect(await pprFile.length(), greaterThan(1000));

      final multiPlansFile = await ProntuarioPdfService.generateTreatmentPlansPdf(
        patientName: 'Maria PDF',
        plans: [
          TreatmentPlan(
            id: 'p1',
            patientId: 'pat-pdf',
            description: 'Plano Anterior',
            status: TreatmentPlanStatus.completed,
            createdAt: DateTime(2026, 1, 10),
            items: const [
              TreatmentItem(
                id: 'i1',
                procedureId: 'pr1',
                procedureName: 'Profilaxia',
                toothNumber: 11,
                status: TreatmentItemStatus.completed,
              ),
            ],
          ),
          TreatmentPlan(
            id: 'p2',
            patientId: 'pat-pdf',
            description: 'Plano Atual',
            status: TreatmentPlanStatus.approved,
            createdAt: DateTime(2026, 12, 10),
            items: const [
              TreatmentItem(
                id: 'i2',
                procedureId: 'pr2',
                procedureName: 'Restauração',
                toothNumber: 26,
                status: TreatmentItemStatus.pending,
              ),
            ],
          ),
        ],
      );
      expect(await multiPlansFile.exists(), isTrue);
      expect(await multiPlansFile.length(), greaterThan(1000));

      final fullFile = await ProntuarioPdfService.generateFullProntuarioPdf(
        patient: Patient(
          id: 'pat-pdf',
          fullName: 'Maria PDF Completa',
          socialName: 'Mari',
          cpf: '52998224725',
          birthDate: DateTime(1990, 5, 10),
          address: const PatientAddress(
            street: 'Av. dos Portugueses',
            number: '1966',
            neighborhood: 'Bacanga',
            city: 'São Luís',
            state: 'MA',
            zipCode: '65080-805',
          ),
          createdAt: DateTime(2026, 1, 1),
        ),
        anamnese: const {
          'queixaPrincipal': 'Dor no molar',
          'alergia': 'Sim',
          'alergiaQual': 'Penicilina',
        },
        ppr: {
          'arcada': 'maxila',
          'desenhoArcada': [
            {
              'color': 0xFF1565C0,
              'points': [
                {'x': 0.2, 'y': 0.4},
                {'x': 0.7, 'y': 0.4},
              ],
            },
          ],
        },
        tcle: {
          'accepted': true,
          'acceptedAt': '19/12/2026 10:00',
          'strokes': [
            [
              {'x': 0.1, 'y': 0.5},
              {'x': 0.6, 'y': 0.5},
            ],
          ],
        },
      );
      expect(await fullFile.exists(), isTrue);
      final headerBytes = await fullFile.openRead(0, 5).first;
      expect(String.fromCharCodes(headerBytes), '%PDF-');
    });
  });

  group('Re-audit fixes: SyncCoordinator acyclic refresh, /Anexos/ discard, Receptionist RBAC & Dialog lifecycle', () {
    testWidgets('tapping SyncNowButton while pendingSyncSummaryProvider is watched runs without CircularDependencyError', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final storage = StorageService(_MemSecureStorage());
      await storage.saveTokens(access: 'jwt-valid', refresh: 'ref-valid', persist: false);

      final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:5000/api/'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            final path = options.path.toLowerCase();
            if (path.contains('patients')) {
              return handler.resolve(
                Response(requestOptions: options, statusCode: 200, data: {'items': const []}),
              );
            }
            return handler.resolve(
              Response(requestOptions: options, statusCode: 200, data: const []),
            );
          },
        ),
      );

      final apiClient = _FakeDioApiClient(storage, dio);
      final fakeRealtime = _NoopRealtime(storage);

      const user = User(
        id: 'sync-user-1',
        name: 'Prof. Sync',
        email: 'sync@ufma.br',
        role: UserRole.professor,
      );

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(db),
            storageServiceProvider.overrideWithValue(storage),
            apiClientProvider.overrideWithValue(apiClient),
            realtimeServiceProvider.overrideWithValue(fakeRealtime),
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, user)),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: Center(child: SyncNowButton()),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Sincronizar'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.textContaining('Sincronizado em tempo real'), findsOneWidget);
    });

    test('discardPendingLocalRecords preserves remote /Anexos/{id}/file attachment on pendingDeletion cancel without CircularDependencyError', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final now = DateTime.now();
      await db.into(db.attachmentsLocal).insert(
            AttachmentsLocalCompanion.insert(
              id: 'att-remote-1',
              patientId: 'pat-1',
              localPath: const Value('/Anexos/att-remote-1/file'),
              type: 'Radiografia',
              description: const Value('rx.png'),
              createdAt: now,
              isSynced: const Value(true),
              pendingDeletion: const Value(true),
            ),
          );

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(StorageService(_MemSecureStorage())),
          realtimeServiceProvider.overrideWithValue(_FakeRealtimeService()),
          authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, null)),
        ],
      );
      addTearDown(container.dispose);

      // Mantém pendingSyncSummaryProvider e syncCoordinatorProvider ativos simultaneamente
      final sub = container.listen(pendingSyncSummaryProvider, (_, __) {});
      addTearDown(sub.close);
      final before = await container.read(pendingSyncSummaryProvider.future);
      expect(before.attachments, 1);

      await container.read(syncCoordinatorProvider).discardPendingLocalRecords();

      final after = await container.read(pendingSyncSummaryProvider.future);
      expect(after.attachments, 0);

      final rows = await db.select(db.attachmentsLocal).get();
      expect(rows, hasLength(1));
      expect(rows.first.id, 'att-remote-1');
      expect(rows.first.pendingDeletion, isFalse);
      expect(rows.first.isSynced, isTrue);
    });

    testWidgets('Receptionist can edit TCLE, upload exams, and sees administrative-only ProntuarioScreen without clinical cards', (tester) async {
      tester.view.physicalSize = const Size(1280, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const receptionist = User(
        id: 'rec-1',
        name: 'Recepção UFMA',
        email: 'recepcao@ufma.br',
        role: UserRole.recepcionista,
      );

      // 1. TcleScreen editável para Recepcionista
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, receptionist)),
            endodontiaViewModelProvider('tcle_pat-rec').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'tcle_pat-rec', null),
            ),
          ],
          child: const MaterialApp(
            home: TcleScreen(patientId: 'pat-rec', patientName: 'Paciente Recepção'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Registrar Consentimento (TCLE)'), findsOneWidget);

      // 2. ExamsScreen exibe FAB de upload para Recepcionista
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, receptionist)),
            attachmentRepositoryProvider.overrideWithValue(_FakeAttachmentRepo()),
          ],
          child: const MaterialApp(
            home: ExamsScreen(patientId: 'pat-rec', patientName: 'Paciente Recepção'),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Anexar Exame / Arquivo'), findsOneWidget);

      // 3. ProntuarioScreen oculta fichas clínicas/receitas e exibe ações administrativas + diálogo seguro
      final patient = Patient(
        id: 'pat-rec',
        fullName: 'Paciente Recepção',
        cpf: '52998224725',
        birthDate: DateTime(1995, 1, 1),
        createdAt: DateTime(2026, 1, 1),
      );
      final memStorage = StorageService(_MemSecureStorage());
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, receptionist)),
            storageServiceProvider.overrideWithValue(memStorage),
            patientRepositoryProvider.overrideWithValue(_FakePatientRepo([patient])),
            allAppointmentsProvider.overrideWith((ref) async => const <Appointment>[]),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepo(const [])),
            realtimeServiceProvider.overrideWithValue(_FakeRealtimeService()),
          ],
          child: MaterialApp(home: ProntuarioScreen(patient: patient)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('TCLE / LGPD'), findsOneWidget);
      expect(find.text('Exames & Fotos'), findsOneWidget);
      expect(find.text('Histórico Cadastral'), findsOneWidget);
      expect(find.text('Encaminhar Clínica'), findsOneWidget);
      expect(find.text('Odontograma'), findsNothing);
      expect(find.text('Anamnese'), findsNothing);
      expect(find.text('Emitir Receita'), findsNothing);

      // Abre e salva o diálogo de Dupla Responsável (StatefulWidget com dispose próprio)
      await tester.tap(find.textContaining('Dupla responsável:'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Dupla 07 — Ana & Pedro');
      await tester.tap(find.text('Salvar Dupla'));
      await tester.pumpAndSettle();
      expect(find.text('Dupla responsável: Dupla 07 — Ana & Pedro'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  });
}

class _FakeDioApiClient extends ApiClient {
  _FakeDioApiClient(StorageService storage, this._customDio) : super(storage, '127.0.0.1');
  final Dio _customDio;

  @override
  Dio get instance => _customDio;
}

class _NoopRealtime extends RealtimeService {
  _NoopRealtime(StorageService storage) : super(storage, '127.0.0.1');

  @override
  Future<void> init() async {}

  @override
  Future<void> stop() async {}
}

class _FakeAttachmentRepo implements IAttachmentRepository {
  @override
  Future<List<Attachment>> getAttachments(String patientId) async => const [];

  @override
  Future<Attachment> uploadAttachment(
    String patientId,
    File file,
    AttachmentType type, {
    String? description,
  }) {
    throw UnimplementedError();
  }

  @override
  Future<bool> syncPendingAttachment(String attachmentId) async => true;

  @override
  Future<void> deleteAttachment(String attachmentId) async {}
}
