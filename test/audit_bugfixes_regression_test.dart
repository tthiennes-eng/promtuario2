import 'package:dio/dio.dart';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/agenda/data/repositories/appointment_repository.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/data/repositories/patient_repository.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/prontuario/data/repositories/prontuario_repository.dart';
import 'package:promt/features/prontuario/domain/entities/evolution.dart';
import 'package:promt/features/prontuario/domain/entities/prescription.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/presentation/views/pending_approvals_screen.dart';

class _RecordingAdapter implements HttpClientAdapter {
  final Future<ResponseBody> Function(RequestOptions options) handler;
  final List<RequestOptions> requests = [];

  _RecordingAdapter(this.handler);

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) {
    requests.add(options);
    return handler(options);
  }

  @override
  void close({bool force = false}) {}
}

class _StaticAuthNotifier extends AuthViewModel {
  _StaticAuthNotifier(super.ref, User user) {
    state = AuthState(user: user);
  }
}

class _StaticAppointmentVM extends AppointmentViewModel {
  _StaticAppointmentVM(super.ref, AppointmentState initialState) {
    state = initialState;
  }

  @override
  Future<void> refresh() async {}
}

void main() {
  test('ProntuarioRepository posts encaminhamentos_<uuid> to fichas/encaminhamentos', () async {
    OfflineDemoSession.isActive = false;
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final api = ApiClient(StorageService(), '127.0.0.1');
    final adapter = _RecordingAdapter((options) async {
      return ResponseBody.fromString('{"id":"sheet-1","version":1}', 200, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      });
    });
    api.instance.httpClientAdapter = adapter;

    final repo = ProntuarioRepository(api, db);
    const patientUuid = '11111111-1111-4111-8111-111111111111';
    await repo.saveEndodontia('encaminhamentos_$patientUuid', {
      'registros': [
        {'destino': 'Clinica II', 'motivo': 'Endodontia'}
      ],
    });

    expect(adapter.requests.length, 1);
    expect(adapter.requests.first.path, 'Prontuario/$patientUuid/fichas/encaminhamentos');
  });

  test('AppointmentRepository persists arrivalTime, actualStartTime, and actualEndTime in SQLite', () async {
    OfflineDemoSession.isActive = true;
    addTearDown(() => OfflineDemoSession.isActive = false);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final api = ApiClient(StorageService(), '127.0.0.1');
    final repo = AppointmentRepository(api, db);

    final start = DateTime(2026, 12, 18, 9, 0);
    final appt = Appointment(
      id: OfflineDemoSession.newDemoUuid(),
      patientId: OfflineDemoSession.newDemoUuid(),
      patientName: 'Paciente Chegada',
      doctorId: 'doc-1',
      doctorName: 'Aluno 1',
      startTime: start,
      endTime: start.add(const Duration(minutes: 45)),
      status: AppointmentStatus.scheduled,
      clinicId: 'clinic-1',
    );

    final saved = await repo.scheduleAppointment(appt);
    await repo.registerArrival(saved.id);
    await repo.registerStart(saved.id);
    await repo.registerFinish(saved.id);

    final fetched = await repo.getAppointments(
      start: DateTime(2026, 12, 18, 0, 0),
      end: DateTime(2026, 12, 18, 23, 59),
    );

    expect(fetched.length, 1);
    expect(fetched.first.arrivalTime, isNotNull);
    expect(fetched.first.actualStartTime, isNotNull);
    expect(fetched.first.actualEndTime, isNotNull);
    expect(fetched.first.status, AppointmentStatus.completed);
  });

  test('ProntuarioRepository queues offline evolutions with professorId/clinicId, syncs them, and updates local cache on online sign', () async {
    OfflineDemoSession.isActive = false;
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final api = ApiClient(StorageService(), '127.0.0.1');
    bool online = false;
    final adapter = _RecordingAdapter((options) async {
      if (!online) {
        throw DioException.connectionError(
          requestOptions: options,
          reason: 'offline',
        );
      }
      if (options.method == 'POST' && options.path == 'Evolutions') {
        return ResponseBody.fromString(
          '{"id":"33333333-3333-4333-8333-333333333333","studentId":"stu-1","studentName":"Aluno","professorId":"prof-42","professorName":"Prof. 42","clinicId":"clinic-99","clinicName":"Clinica IV","isSignedByProfessor":false}',
          200,
          headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
        );
      }
      if (options.method == 'POST' && options.path.endsWith('/sign')) {
        return ResponseBody.fromString(
          '{"id":"33333333-3333-4333-8333-333333333333","professorId":"prof-42","isSignedByProfessor":true,"signedAt":"2026-12-18T12:00:00Z"}',
          200,
          headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
        );
      }
      return ResponseBody.fromString('{}', 200, headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      });
    });
    api.instance.httpClientAdapter = adapter;

    const patientUuid = '22222222-2222-4222-8222-222222222222';
    final repo = ProntuarioRepository(api, db);

    // 1) Offline creation queues locally with professorId & clinicId
    await repo.addEvolution(
      patientUuid,
      Evolution.tagWithItemId('Restauração dente 16', 'item-abc12345'),
      'prof-42',
      clinicId: 'clinic-99',
    );
    final localBeforeSync = await db.select(db.evolutionsLocal).get();
    expect(localBeforeSync.length, 1);
    expect(localBeforeSync.first.isSynced, isFalse);
    expect(localBeforeSync.first.professorId, 'prof-42');
    expect(localBeforeSync.first.clinicId, 'clinic-99');

    // 2) Sync sends both professorId and clinicId and reconciles server ID
    online = true;
    await repo.syncPendingData();
    final syncPost = adapter.requests.lastWhere((r) => r.path == 'Evolutions');
    expect(syncPost.data['professorId'], 'prof-42');
    expect(syncPost.data['clinicId'], 'clinic-99');

    final localAfterSync = await db.select(db.evolutionsLocal).get();
    expect(localAfterSync.length, 1);
    expect(localAfterSync.first.id, '33333333-3333-4333-8333-333333333333');
    expect(localAfterSync.first.isSynced, isTrue);

    // 3) Online signEvolution updates local SQLite cache immediately
    await repo.signEvolution('33333333-3333-4333-8333-333333333333');
    final localAfterSign = await db.select(db.evolutionsLocal).get();
    expect(localAfterSign.single.isSignedByProfessor, isTrue);
    expect(localAfterSign.single.signedAt, isNotNull);
  });

  test('Evolution tag helpers round-trip itemId and strip tag cleanly for display', () {
    const itemId = 'aaaaaaaa-bbbb-4ccc-8ddd-eeeeeeeeeeee';
    final tagged = Evolution.tagWithItemId('Restauração de Resina • Dente 16', itemId);
    expect(Evolution.extractItemId(tagged), itemId);
    expect(Evolution.stripItemTag(tagged), 'Restauração de Resina • Dente 16');
  });

  test('AppointmentViewModel.getDayStats scales capacity by 7 in weekly view', () {
    final clinic = Clinic(
      id: 'c1',
      name: 'Clinica I',
      description: '',
      location: 'Bloco A',
      capacity: 2,
      startHour: 8,
      endHour: 18,
      slotDurationMinutes: 60,
    );
    final appt = Appointment(
      id: 'a1',
      patientId: 'p1',
      patientName: 'Paciente',
      doctorId: 'd1',
      doctorName: 'Aluno',
      startTime: DateTime(2026, 12, 18, 9, 0),
      endTime: DateTime(2026, 12, 18, 10, 0),
      status: AppointmentStatus.scheduled,
      clinicId: 'c1',
    );

    final dayContainer = ProviderContainer(overrides: [
      appointmentViewModelProvider.overrideWith(
        (ref) => _StaticAppointmentVM(
          ref,
          AppointmentState(
            appointments: AsyncValue.data([appt]),
            selectedDate: DateTime(2026, 12, 18),
            selectedClinic: clinic,
            clinics: [clinic],
            viewMode: AgendaViewMode.day,
          ),
        ),
      ),
    ]);
    addTearDown(dayContainer.dispose);

    final weekContainer = ProviderContainer(overrides: [
      appointmentViewModelProvider.overrideWith(
        (ref) => _StaticAppointmentVM(
          ref,
          AppointmentState(
            appointments: AsyncValue.data([appt]),
            selectedDate: DateTime(2026, 12, 18),
            selectedClinic: clinic,
            clinics: [clinic],
            viewMode: AgendaViewMode.week,
          ),
        ),
      ),
    ]);
    addTearDown(weekContainer.dispose);

    final dayOcc = dayContainer.read(appointmentViewModelProvider.notifier).getDayStats()['occupancy'] as double;
    final weekOcc = weekContainer.read(appointmentViewModelProvider.notifier).getDayStats()['occupancy'] as double;
    expect(dayOcc, closeTo(weekOcc * 7, 1e-6));
  });

  testWidgets('PendingApprovalsScreen blocks sign button for a different professor and strips [item:...] tag', (tester) async {
    final otherProfessor = User(
      id: 'prof-other',
      name: 'Prof. Outro',
      email: 'outro@ufma.br',
      role: UserRole.professor,
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, otherProfessor)),
          pendingApprovalsProvider.overrideWith(
            (ref) async => PendingApprovalsData(
              evolutions: [
                PendingEvolutionItem(
                  id: 'evo-1',
                  patientId: 'p1',
                  patientName: 'Paciente Teste',
                  studentId: 'stu-1',
                  studentName: 'Aluna Ana',
                  professorId: 'prof-owner',
                  professorName: 'Prof. Responsável',
                  clinicName: 'Clinica I',
                  description: Evolution.tagWithItemId('Restauração Dente 16', '11111111-2222-4333-8444-555555555555'),
                  createdAt: DateTime(2026, 12, 18, 10, 0),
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

    expect(find.text('Restauração Dente 16'), findsOneWidget);
    expect(find.textContaining('[item:'), findsNothing);
    expect(find.text('Assinar Evolução'), findsNothing);
    expect(find.text('Vinculada a Prof. Responsável'), findsOneWidget);
  });

  test('PatientRepository.updatePatient rolls back local SQLite row on server HTTP 409 rejection', () async {
    OfflineDemoSession.isActive = false;
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final api = ApiClient(StorageService(), '127.0.0.1');
    final adapter = _RecordingAdapter((options) async {
      if (options.method == 'POST') {
        return ResponseBody.fromString(
          '{"id":"44444444-4444-4444-8444-444444444444","fullName":"Original Name","cpf":"12345678901","birthDate":"2000-01-01T00:00:00Z","createdAt":"2026-12-18T00:00:00Z"}',
          201,
          headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
        );
      }
      return ResponseBody.fromString(
        '{"message":"Já existe outro paciente cadastrado com este CPF."}',
        409,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
      );
    });
    api.instance.httpClientAdapter = adapter;

    final repo = PatientRepository(api, db);
    final original = Patient(
      id: '44444444-4444-4444-8444-444444444444',
      fullName: 'Original Name',
      cpf: '12345678901',
      birthDate: DateTime(2000, 1, 1),
      createdAt: DateTime(2026, 12, 18),
    );
    await repo.createPatient(original);

    await expectLater(
      repo.updatePatient(original.copyWith(fullName: 'Rejected Name', cpf: '99999999999')),
      throwsException,
    );

    final rows = await db.select(db.patientsLocal).get();
    expect(rows.length, 1);
    expect(rows.single.fullName, 'Original Name');
    expect(rows.single.cpf, '12345678901');
    expect(rows.single.isSynced, isTrue);
  });

  test('ProntuarioRepository supports creating and listing prescriptions and certificates in Offline Demo mode', () async {
    OfflineDemoSession.isActive = true;
    addTearDown(() => OfflineDemoSession.isActive = false);

    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final api = ApiClient(StorageService(), '127.0.0.1');
    final repo = ProntuarioRepository(api, db);
    final demoPatientId = OfflineDemoSession.newDemoUuid();

    await repo.createPrescription(
      Prescription(
        id: '',
        patientId: demoPatientId,
        clinicId: 'c1',
        items: const [
          PrescriptionItem(
            medicineName: 'Amoxicilina 500mg',
            dosage: '8/8h por 7 dias',
            instructions: 'Uso oral',
          ),
        ],
        doctorId: kDemoOfflineUserId,
        doctorName: 'Usuário Demo',
        date: DateTime(2026, 12, 18),
      ),
    );
    await repo.createCertificate(
      MedicalCertificate(
        id: '',
        patientId: demoPatientId,
        doctorId: kDemoOfflineUserId,
        doctorName: 'Usuário Demo',
        content: 'Atesto 2 dias de repouso.',
        daysOfRest: 2,
        cid: 'K04.0',
        date: DateTime(2026, 12, 18),
      ),
    );

    final rxList = await repo.getPrescriptionHistory(demoPatientId);
    final certList = await repo.getCertificateHistory(demoPatientId);
    expect(rxList.length, 1);
    expect(rxList.first.items.first.medicineName, 'Amoxicilina 500mg');
    expect(certList.length, 1);
    expect(certList.first.daysOfRest, 2);

    final summary = await repo.getProntuarioSummary(demoPatientId);
    expect(summary['prescriptionsCount'], 1);
    expect(summary['certificatesCount'], 1);
  });

  test('ProntuarioRepository.saveTreatmentPlan sends client item.id in payload', () async {
    OfflineDemoSession.isActive = false;
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    final api = ApiClient(StorageService(), '127.0.0.1');
    final adapter = _RecordingAdapter((options) async {
      return ResponseBody.fromString(
        '{"id":"plan-1","patientId":"pat-1","description":"Plano","status":1,"createdAt":"2026-12-18T00:00:00Z","items":[{"id":"55555555-5555-4555-8555-555555555555","procedureId":"proc-1","procedureName":"Restauração","toothNumber":16,"status":1}]}',
        200,
        headers: {Headers.contentTypeHeader: [Headers.jsonContentType]},
      );
    });
    api.instance.httpClientAdapter = adapter;

    final repo = ProntuarioRepository(api, db);
    const itemId = '55555555-5555-4555-8555-555555555555';
    await repo.saveTreatmentPlan(
      TreatmentPlan(
        id: 'plan-1',
        patientId: 'pat-1',
        description: 'Plano',
        status: TreatmentPlanStatus.draft,
        items: const [
          TreatmentItem(
            id: itemId,
            procedureId: 'proc-1',
            procedureName: 'Restauração',
            toothNumber: 16,
            status: TreatmentItemStatus.pending,
          ),
        ],
        createdAt: DateTime(2026, 12, 18),
      ),
    );

    expect(adapter.requests.length, 1);
    final sentItems = adapter.requests.first.data['items'] as List;
    expect(sentItems.first['id'], itemId);
  });
}
