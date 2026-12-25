import 'dart:convert';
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
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/core/widgets/app_shell.dart';
import 'package:promt/features/agenda/data/repositories/appointment_repository.dart';
import 'package:promt/features/agenda/data/repositories/wait_list_repository.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/data/repositories/dashboard_repository.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';
import 'package:promt/features/patients/data/repositories/patient_repository.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/procedures/data/repositories/procedures_repository.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/prontuario/data/repositories/attachment_repository.dart';
import 'package:promt/features/prontuario/data/repositories/prontuario_repository.dart';
import 'package:promt/features/prontuario/data/services/prontuario_pdf_service.dart';
import 'package:promt/features/prontuario/domain/entities/anamnese_clinic_schema.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/domain/entities/prescription.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/responsible_pair_provider.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/treatment_plan_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'package:promt/features/reports/data/repositories/reports_repository.dart';

class _StubStorage extends StorageService {
  @override
  Future<String?> getAccessToken() async => 'fake-token';
  @override
  Future<String?> getRefreshToken() async => 'fake-refresh';
  @override
  Future<void> clearSession() async {}
}

class _FakeAuthNotifier extends AuthViewModel {
  _FakeAuthNotifier(super.ref, User? initialUser) {
    state = AuthState(user: initialUser, isInitialized: true);
  }

  void switchUser(User? user) {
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

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    OfflineDemoSession.isActive = false;
  });

  tearDown(() {
    OfflineDemoSession.isActive = false;
  });

  group('Verificação dos fixes da auditoria completa (Frontend)', () {
    test('getAnamneses trata HTTP 204 sem corromper cache e preserva rascunho offline não sincronizado', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final api = _buildMockApiClient((options, handler) async {
        handler.resolve(Response(requestOptions: options, statusCode: 204, data: ''));
      });
      final repo = ProntuarioRepository(api, db);

      // 1) Sem local e servidor 204 -> lista vazia (não instância fictícia)
      final empty = await repo.getAnamneses('11111111-1111-1111-1111-111111111111');
      expect(empty, isEmpty);

      // 2) Com rascunho offline (isSynced=false) -> leitura não sobrescreve
      await db.into(db.anamneseLocal).insert(
        AnamneseLocalCompanion.insert(
          patientId: '11111111-1111-1111-1111-111111111111',
          responsesJson: jsonEncode({'queixaPrincipal': 'Dor intensa offline'}),
          lastUpdated: DateTime.now(),
          isSynced: const Value(false),
        ),
      );

      final preserved = await repo.getAnamneses('11111111-1111-1111-1111-111111111111');
      expect(preserved, hasLength(1));
      expect(preserved.first.responses['queixaPrincipal'], 'Dor intensa offline');
    });

    test('saveOdontogram restaura versão local em 403 e mantém pendência em 500', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const patientId = '22222222-2222-2222-2222-222222222222';

      var statusToReturn = 403;
      final api = _buildMockApiClient((options, handler) async {
        handler.reject(
          DioException(
            requestOptions: options,
            response: Response(
              requestOptions: options,
              statusCode: statusToReturn,
              data: {'message': 'Erro simulado HTTP $statusToReturn'},
            ),
            type: DioExceptionType.badResponse,
          ),
        );
      });

      final repo = ProntuarioRepository(api, db);
      final initial = Odontogram(
        id: 'odo-1',
        patientId: patientId,
        teeth: const [ToothCondition(toothNumber: 16, surfaces: [ToothSurface.occlusal], condition: ConditionType.decayed)],
        updatedAt: DateTime.now(),
        updatedBy: 'u1',
      );
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: patientId,
          dataJson: jsonEncode({
            'id': initial.id,
            'patientId': patientId,
            'teeth': [
              {'toothNumber': 16, 'surfaces': ['occlusal'], 'condition': 'decayed'}
            ],
            'updatedAt': initial.updatedAt.toIso8601String(),
            'updatedBy': 'u1',
          }),
          lastUpdated: DateTime.now(),
          isSynced: const Value(true),
        ),
      );

      // 403 -> rejeita e restaura estado anterior (dente 16 preservado, isSynced=true)
      final modified = initial.copyWith(teeth: const []);
      await expectLater(repo.saveOdontogram(modified), throwsException);
      final after403 = await (db.select(db.odontogramLocal)..where((t) => t.patientId.equals(patientId))).getSingle();
      expect(after403.isSynced, isTrue);
      expect(Odontogram.fromJson(jsonDecode(after403.dataJson)).teeth, hasLength(1));

      // 500 -> mantém alteração local com isSynced=false para retry posterior
      statusToReturn = 500;
      await expectLater(repo.saveOdontogram(modified), throwsException);
      final after500 = await (db.select(db.odontogramLocal)..where((t) => t.patientId.equals(patientId))).getSingle();
      expect(after500.isSynced, isFalse);
      expect(Odontogram.fromJson(jsonDecode(after500.dataJson)).teeth, isEmpty);
    });

    test('syncPendingData grava ID real retornado pelo servidor para TreatmentPlan criado offline', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const patientId = '33333333-3333-3333-3333-333333333333';
      const localPlanId = '44444444-4444-4444-4444-444444444444';
      const serverPlanId = '55555555-5555-5555-5555-555555555555';

      final api = _buildMockApiClient((options, handler) async {
        if (options.path.contains('TreatmentPlans') && options.method == 'POST') {
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 201,
              data: {
                'id': serverPlanId,
                'patientId': patientId,
                'description': 'Plano Offline',
                'status': 'Draft',
                'createdAt': DateTime.now().toUtc().toIso8601String(),
                'items': [
                  {
                    'id': '66666666-6666-6666-6666-666666666666',
                    'procedureId': '77777777-7777-7777-7777-777777777777',
                    'procedureName': 'Restauração',
                    'toothNumber': 16,
                    'status': 'Pending',
                  }
                ],
              },
            ),
          );
          return;
        }
        handler.resolve(Response(requestOptions: options, statusCode: 200, data: const []));
      });

      final repo = ProntuarioRepository(api, db);
      final plan = TreatmentPlan(
        id: localPlanId,
        patientId: patientId,
        description: 'Plano Offline',
        status: TreatmentPlanStatus.draft,
        createdAt: DateTime.now(),
        items: const [
          TreatmentItem(
            id: '66666666-6666-6666-6666-666666666666',
            procedureId: '77777777-7777-7777-7777-777777777777',
            procedureName: 'Restauração',
            toothNumber: 16,
            status: TreatmentItemStatus.pending,
          ),
        ],
      );
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'tp_$patientId',
          dataJson: jsonEncode(plan.toJson()),
          lastUpdated: DateTime.now(),
          isSynced: const Value(false),
        ),
      );

      await repo.syncPendingData();

      final row = await (db.select(db.odontogramLocal)..where((t) => t.patientId.equals('tp_$patientId'))).getSingle();
      expect(row.isSynced, isTrue);
      final syncedPlan = TreatmentPlan.fromJson(jsonDecode(row.dataJson));
      expect(syncedPlan.id, serverPlanId);
    });

    test('AppointmentRepository mantém agendamento offline em 500 e reaplica status após POST no sync', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final calls = <String>[];
      var failWith500 = true;
      const serverApptId = '99999999-9999-9999-9999-999999999999';

      final api = _buildMockApiClient((options, handler) async {
        calls.add('${options.method} ${options.path}');
        if (options.method == 'POST' && options.path.endsWith('/appointments')) {
          if (failWith500) {
            handler.reject(
              DioException(
                requestOptions: options,
                response: Response(requestOptions: options, statusCode: 500, data: 'Server error'),
                type: DioExceptionType.badResponse,
              ),
            );
            return;
          }
          handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 201,
              data: {
                'id': serverApptId,
                'patientId': 'pat-1',
                'patientName': 'Maria',
                'clinicId': 'cli-1',
                'startTime': DateTime(2026, 12, 18, 9, 0).toUtc().toIso8601String(),
                'endTime': DateTime(2026, 12, 18, 10, 0).toUtc().toIso8601String(),
                'status': 'Scheduled',
              },
            ),
          );
          return;
        }
        if (options.path.contains('local-appt-1')) {
          handler.reject(
            DioException(
              requestOptions: options,
              response: Response(requestOptions: options, statusCode: 404),
              type: DioExceptionType.badResponse,
            ),
          );
          return;
        }
        handler.resolve(Response(requestOptions: options, statusCode: 204));
      });

      final repo = AppointmentRepository(api, db);
      final appt = Appointment(
        id: 'local-appt-1',
        patientId: 'pat-1',
        patientName: 'Maria',
        doctorId: 'doc-1',
        doctorName: 'Prof',
        clinicId: 'cli-1',
        startTime: DateTime(2026, 12, 18, 9, 0),
        endTime: DateTime(2026, 12, 18, 10, 0),
        status: AppointmentStatus.completed,
      );

      // 1) HTTP 500 não apaga o agendamento local
      await repo.scheduleAppointment(appt);
      final localRows = await db.select(db.appointmentsLocal).get();
      expect(localRows, hasLength(1));
      expect(localRows.first.isSynced, isFalse);

      // 2) Ao recuperar conexão, syncAppointments cria no servidor e reaplica /finish
      failWith500 = false;
      await repo.syncAppointments();

      expect(calls.any((c) => c == 'POST /appointments'), isTrue);
      expect(calls.any((c) => c == 'PATCH /appointments/$serverApptId/finish'), isTrue);
      final syncedRows = await db.select(db.appointmentsLocal).get();
      expect(syncedRows, hasLength(1));
      expect(syncedRows.first.id, serverApptId);
      expect(syncedRows.first.status, 'completed');
      expect(syncedRows.first.isSynced, isTrue);
    });

    test('PatientRepository preserva Address.complement no cache SQLite local', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      var online = true;
      final api = _buildMockApiClient((options, handler) async {
        if (!online) {
          handler.reject(DioException(requestOptions: options, type: DioExceptionType.connectionError));
          return;
        }
        if (options.method == 'POST' && options.path == 'patients') {
          handler.resolve(Response(requestOptions: options, statusCode: 201, data: options.data));
          return;
        }
        handler.reject(DioException(requestOptions: options, type: DioExceptionType.connectionError));
      });
      final repo = PatientRepository(api, db);

      final patient = Patient(
        id: 'pat-comp-1',
        fullName: 'João Complemento',
        cpf: '12345678909',
        birthDate: DateTime(1990, 5, 10),
        createdAt: DateTime.now(),
        address: const PatientAddress(
          street: 'Rua A',
          number: '100',
          complement: 'Apto 402 Bloco B',
          neighborhood: 'Centro',
          city: 'São Luís',
          state: 'MA',
          zipCode: '65000-000',
        ),
      );
      await repo.createPatient(patient);
      online = false;
      final cachedList = await repo.getPatients();
      final loaded = cachedList.firstWhere((p) => p.id == 'pat-comp-1');
      expect(loaded.address?.complement, 'Apto 402 Bloco B');
    });

    test('AttachmentRepository enfileira exclusão offline (pendingDeletion) e envia DELETE no sync', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      var online = false;
      var deleteCalled = false;
      final api = _buildMockApiClient((options, handler) async {
        if (!online) {
          handler.reject(DioException(requestOptions: options, type: DioExceptionType.connectionError));
          return;
        }
        if (options.method == 'DELETE' && options.path == 'Anexos/att-synced-1') {
          deleteCalled = true;
          handler.resolve(Response(requestOptions: options, statusCode: 204));
          return;
        }
        handler.resolve(Response(requestOptions: options, statusCode: 200, data: const []));
      });

      final repo = AttachmentRepository(api, db);
      await db.into(db.attachmentsLocal).insert(
        AttachmentsLocalCompanion.insert(
          id: 'att-synced-1',
          patientId: 'pat-1',
          type: AttachmentType.document.name,
          description: const Value('Laudo Periapical'),
          createdAt: DateTime.now(),
          isSynced: const Value(true),
        ),
      );

      // Exclusão offline marca pendingDeletion e oculta na listagem
      await repo.deleteAttachment('att-synced-1');
      final visibleOffline = await repo.getAttachments('pat-1');
      expect(visibleOffline, isEmpty);

      final row = await (db.select(db.attachmentsLocal)..where((t) => t.id.equals('att-synced-1'))).getSingle();
      expect(row.pendingDeletion, isTrue);

      // Ao voltar online, syncPendingAttachment envia DELETE e remove registro local
      online = true;
      final ok = await repo.syncPendingAttachment('att-synced-1');
      expect(ok, isTrue);
      expect(deleteCalled, isTrue);
      final remaining = await db.select(db.attachmentsLocal).get();
      expect(remaining, isEmpty);
    });

    test('AppointmentState.timeSlots não gera sobreposição para 45/90 min e getDayStats não corta meio-período', () {
      const clinic45 = Clinic(
        id: 'c45',
        name: 'Clínica 45min',
        description: '',
        location: '',
        capacity: 4,
        isActive: true,
        startHour: 8,
        endHour: 12,
        slotDurationMinutes: 45,
      );
      final state45 = AppointmentState(
        appointments: const AsyncValue.data([]),
        selectedDate: DateTime(2026, 12, 18),
        selectedClinic: clinic45,
      );
      final slots = state45.timeSlots;
      expect(slots.length, greaterThanOrEqualTo(5));
      for (int i = 1; i < slots.length; i++) {
        expect(
          slots[i].startTime.isBefore(slots[i - 1].endTime),
          isFalse,
          reason: 'Slot $i (${slots[i].startTime}) não pode sobrepor o anterior (${slots[i - 1].endTime})',
        );
      }
    });

    test('extractComorbidityAlerts não sinaliza P.A. normal (120/80) como comorbidade, mas sinaliza 150/95', () {
      final normalData = AnamneseClinicSchema.createDefaultData('Paciente Saudável');
      (normalData['sistemico'] as Map)['pressao'] = {
        'sim': false,
        'usaMeds': false,
        'tipoPressao': 'Normal',
        'qual': '120/80',
      };
      expect(AnamneseClinicSchema.extractComorbidityAlerts(normalData), isEmpty);

      final highData = AnamneseClinicSchema.createDefaultData('Paciente Hipertenso');
      (highData['sistemico'] as Map)['pressao'] = {
        'sim': false,
        'usaMeds': false,
        'tipoPressao': 'Normal',
        'qual': '150/95',
      };
      expect(
        AnamneseClinicSchema.extractComorbidityAlerts(highData),
        contains('Pressão arterial (150/95)'),
      );
    });

    test('activeResponsiblePairOverrideProvider limpa automaticamente ao trocar de usuário', () {
      final userA = User(id: 'user-a', name: 'Aluno A', email: 'a@ufma.br', role: UserRole.aluno);
      final userB = User(id: 'user-b', name: 'Aluno B', email: 'b@ufma.br', role: UserRole.aluno);

      late _FakeAuthNotifier authNotifier;
      final container = ProviderContainer(
        overrides: [
          authViewModelProvider.overrideWith((ref) {
            authNotifier = _FakeAuthNotifier(ref, userA);
            return authNotifier;
          }),
        ],
      );
      addTearDown(container.dispose);

      container.read(activeResponsiblePairOverrideProvider('pat-1').notifier).state = 'Dupla 01';
      expect(container.read(activeResponsiblePairOverrideProvider('pat-1')), 'Dupla 01');

      authNotifier.switchUser(userB);
      expect(container.read(activeResponsiblePairOverrideProvider('pat-1')), isNull);
    });

    testWidgets('AppShell desktop renderiza cada cabeçalho de seção apenas uma vez', (tester) async {
      final admin = User(id: 'adm-1', name: 'Admin', email: 'admin@ufma.br', role: UserRole.admin);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      tester.view.physicalSize = const Size(1400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            authViewModelProvider.overrideWith((ref) => _FakeAuthNotifier(ref, admin)),
            pendingSyncSummaryProvider.overrideWith((ref) async => const PendingSyncSummary()),
          ],
          child: const MaterialApp(
            home: AppShell(
              location: '/dashboard',
              child: SizedBox.shrink(),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Antes do fix, PRINCIPAL e GESTÃO apareciam repetidos em cada item do menu lateral.
      expect(find.text('PRINCIPAL'), findsOneWidget);
      expect(find.text('GESTÃO'), findsOneWidget);
    });

    test('generateReferralGuidePdf suporta motivo clínico extenso em múltiplas páginas sem overflow', () async {
      final patient = Patient(
        id: 'pat-pdf-1',
        fullName: 'Maria da Silva',
        cpf: '12345678909',
        birthDate: DateTime(1985, 3, 20),
        createdAt: DateTime.now(),
      );
      final longReason = List.generate(
        60,
        (i) => 'Parágrafo ${i + 1} — Avaliação endodôntica detalhada • Dente 46 com lesão periapical extensa.',
      ).join('\n');

      final tempDir = Directory.systemTemp.createTempSync('sigodonto_pdf_test');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      // Apenas valida que generateReferralGuidePdf não falha em layout caso path_provider esteja disponível,
      // ou valida estrutura via PdfFontHelper.createDocument()
      try {
        final file = await ProntuarioPdfService.generateReferralGuidePdf(
          patient: patient,
          originClinic: 'Clínica I',
          destinationClinic: 'Clínica de Endodontia',
          specialty: 'Endodontia',
          priority: 'Alta',
          reason: longReason,
          toothOrRegion: 'Dente 46',
          requestedBy: 'Prof. Supervisor',
        );
        expect(await file.exists(), isTrue);
        expect(await file.length(), greaterThan(500));
      } catch (e) {
        // Em testes headless sem path_provider plugin channel, MissingPluginException é esperado após doc.save() não rodar;
        // qualquer erro de layout do pacote pdf falharia antes de salvar.
        expect(e.toString(), contains('MissingPluginException'));
      }
    });

    test('ProntuarioRepository não vaza linhas locais !isSynced de outro proprietário e propaga 403', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const patientId = '33333333-3333-3333-3333-333333333333';

      var statusToReturn = 204;
      final api = _buildMockApiClient((options, handler) async {
        if (statusToReturn == 204) {
          handler.resolve(Response(requestOptions: options, statusCode: 204, data: ''));
          return;
        }
        handler.reject(
          DioException(
            requestOptions: options,
            response: Response(
              requestOptions: options,
              statusCode: statusToReturn,
              data: {'message': 'Acesso negado'},
            ),
          ),
        );
      });

      await db.into(db.anamneseLocal).insert(
        AnamneseLocalCompanion.insert(
          patientId: patientId,
          responsesJson: jsonEncode({'queixaPrincipal': 'Sigilo do Usuário A'}),
          lastUpdated: DateTime.now(),
          isSynced: const Value(false),
        ),
      );
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'endo_$patientId',
          dataJson: jsonEncode({'obs': 'Endo privada do Usuário A'}),
          lastUpdated: DateTime.now(),
          isSynced: const Value(false),
        ),
      );

      final userB = const User(
        id: 'user-b',
        name: 'Usuário B',
        email: 'b@sigodonto.local',
        role: UserRole.aluno,
      );
      final repoUserB = ProntuarioRepository(
        api,
        db,
        userB,
        null,
        () async => 'user-a',
      );

      // Com API retornando 204, Usuário B não recebe rascunhos !isSynced do Usuário A
      expect(await repoUserB.getAnamneses(patientId), isEmpty);
      expect(await repoUserB.getEndodontia(patientId), isNull);

      // Com API retornando 403, o erro é propagado antes de qualquer fallback local
      statusToReturn = 403;
      await expectLater(repoUserB.getAnamneses(patientId), throwsA(isA<DioException>()));
      await expectLater(repoUserB.getEndodontia(patientId), throwsA(isA<DioException>()));

      // Mesmo proprietário ainda lê o rascunho offline
      final userA = const User(
        id: 'user-a',
        name: 'Usuário A',
        email: 'a@sigodonto.local',
        role: UserRole.aluno,
      );
      final repoUserA = ProntuarioRepository(
        api,
        db,
        userA,
        null,
        () async => 'user-a',
      );
      final anamnesesA = await repoUserA.getAnamneses(patientId);
      expect(anamnesesA, hasLength(1));
      expect(anamnesesA.first.responses['queixaPrincipal'], 'Sigilo do Usuário A');
    });

    test('PatientRepository.getPatientHistory propaga 401/403 em vez de retornar lista vazia', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final api = _buildMockApiClient((options, handler) async {
        handler.reject(
          DioException(
            requestOptions: options,
            response: Response(
              requestOptions: options,
              statusCode: 403,
              data: {'message': 'Forbidden'},
            ),
          ),
        );
      });
      final repo = PatientRepository(api, db);
      await expectLater(
        repo.getPatientHistory('44444444-4444-4444-4444-444444444444'),
        throwsA(isA<DioException>()),
      );
    });

    test('getTreatmentPlans, getEvolutions, PatientRepository e WaitListRepository isolam !isSynced de outro usuário', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const patientId = '55555555-5555-5555-5555-555555555555';
      const clinicId = '66666666-6666-6666-6666-666666666666';

      final emptyApi = _buildMockApiClient((options, handler) async {
        handler.resolve(Response(requestOptions: options, statusCode: 200, data: []));
      });

      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'tp_$patientId',
          dataJson: jsonEncode({
            'id': 'tp-1',
            'patientId': patientId,
            'description': 'Plano privado do Usuário A',
            'items': [],
            'createdAt': DateTime.now().toIso8601String(),
          }),
          lastUpdated: DateTime.now(),
          isSynced: const Value(false),
        ),
      );
      await db.into(db.evolutionsLocal).insert(
        EvolutionsLocalCompanion.insert(
          id: 'evo-1',
          patientId: patientId,
          description: 'Evolução privada do Usuário A',
          createdAt: DateTime.now(),
          isSynced: const Value(false),
        ),
      );
      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: patientId,
          fullName: 'Paciente Rascunho Usuário A',
          cpf: '12345678901',
          birthDate: DateTime(1990, 1, 1),
          createdAt: DateTime.now(),
          isSynced: const Value(false),
        ),
      );
      await db.into(db.waitListLocal).insert(
        WaitListLocalCompanion.insert(
          id: 'wl-1',
          patientId: patientId,
          patientName: 'Paciente Fila A',
          clinicId: clinicId,
          specialty: 'Endodontia',
          priority: 'Normal',
          createdAt: DateTime.now(),
          isSynced: const Value(false),
        ),
      );

      const userB = User(
        id: 'user-b',
        name: 'Usuário B',
        email: 'b@sigodonto.local',
        role: UserRole.aluno,
      );
      final prontRepoB = ProntuarioRepository(emptyApi, db, userB, null, () async => 'user-a');
      expect(await prontRepoB.getTreatmentPlans(patientId), isEmpty);
      expect(await prontRepoB.getEvolutions(patientId), isEmpty);

      final patientRepoB = PatientRepository(emptyApi, db, null, () async => false);
      expect(await patientRepoB.getPatients(), isEmpty);

      final waitListRepoB = WaitListRepository(emptyApi, db, () async => false);
      expect(await waitListRepoB.getWaitListByClinic(clinicId), isEmpty);
    });

    test('Repositórios de pacientes, agenda, procedimentos e dashboard propagam HTTP 403', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final forbiddenApi = _buildMockApiClient((options, handler) async {
        handler.reject(
          DioException(
            requestOptions: options,
            response: Response(
              requestOptions: options,
              statusCode: 403,
              data: {'message': 'Forbidden'},
            ),
          ),
        );
      });

      final patientRepo = PatientRepository(forbiddenApi, db);
      await expectLater(patientRepo.getPatients(), throwsA(isA<DioException>()));
      await expectLater(
        patientRepo.getPatientById('77777777-7777-7777-7777-777777777777'),
        throwsA(isA<DioException>()),
      );

      final apptRepo = AppointmentRepository(forbiddenApi, db);
      await expectLater(
        apptRepo.getAppointments(start: DateTime(2026, 1, 1), end: DateTime(2026, 1, 2)),
        throwsA(isA<DioException>()),
      );
      await expectLater(apptRepo.getRegistrationQueue(), throwsA(isA<DioException>()));

      final procRepo = ProceduresRepository(forbiddenApi, db);
      await expectLater(procRepo.getClinics(), throwsA(isA<DioException>()));
      await expectLater(procRepo.getAllProcedures(), throwsA(isA<DioException>()));
      await expectLater(procRepo.getProceduresByClinic('clinic-1'), throwsA(isA<DioException>()));

      final dashRepo = DashboardRepository(db, forbiddenApi);
      await expectLater(dashRepo.watchSummary().first, throwsA(isA<DioException>()));
    });

    test('hasUnsyncedLocalData detecta clínica pendente e anexos/agenda/summary/timeline isolam outro proprietário', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const patientId = '88888888-8888-8888-8888-888888888888';
      const clinicId = '99999999-9999-9999-9999-999999999999';

      // 1) hasUnsyncedLocalData deve detectar edição offline em clinicsLocal
      expect(await db.hasUnsyncedLocalData(), isFalse);
      await db.into(db.clinicsLocal).insert(
        ClinicsLocalCompanion.insert(
          id: clinicId,
          name: 'Clínica Editada Offline',
          metadataJson: Value(jsonEncode({'_pendingSync': true})),
        ),
      );
      expect(await db.hasUnsyncedLocalData(), isTrue);

      // 2) AttachmentRepository não vaza anexo !isSynced nem aplica tombstone de outro usuário
      await db.into(db.attachmentsLocal).insert(
        AttachmentsLocalCompanion.insert(
          id: 'att-local-a',
          patientId: patientId,
          localPath: const Value('/tmp/a.jpg'),
          type: 'photo',
          createdAt: DateTime.now(),
          isSynced: const Value(false),
        ),
      );
      await db.into(db.attachmentsLocal).insert(
        AttachmentsLocalCompanion.insert(
          id: 'att-remote-1',
          patientId: patientId,
          localPath: const Value('/tmp/r.jpg'),
          type: 'photo',
          createdAt: DateTime.now(),
          isSynced: const Value(true),
          pendingDeletion: const Value(true),
        ),
      );
      final remoteAttachmentApi = _buildMockApiClient((options, handler) async {
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 200,
          data: [
            {
              'id': 'att-remote-1',
              'nome': 'Raio-X.jpg',
              'tipo': 'Foto',
              'url': '/api/Anexos/att-remote-1/file',
              'createdAt': DateTime.now().toIso8601String(),
            }
          ],
        ));
      });
      final attRepoB = AttachmentRepository(remoteAttachmentApi, db, null, () async => false);
      final attachmentsB = await attRepoB.getAttachments(patientId);
      expect(attachmentsB.map((a) => a.id), equals(['att-remote-1']));

      // 3) AppointmentRepository não vaza agendamento !isSynced de outro usuário
      final now = DateTime.now();
      await db.into(db.appointmentsLocal).insert(
        AppointmentsLocalCompanion.insert(
          id: 'appt-local-a',
          patientId: const Value(patientId),
          patientName: 'Paciente Privado',
          clinicId: const Value(clinicId),
          startTime: now,
          endTime: now.add(const Duration(hours: 1)),
          status: 'scheduled',
          isSynced: const Value(false),
        ),
      );
      final emptyApi = _buildMockApiClient((options, handler) async {
        handler.resolve(Response(requestOptions: options, statusCode: 200, data: []));
      });
      final apptRepoB = AppointmentRepository(emptyApi, db, () async => false);
      final apptsB = await apptRepoB.getAppointments(
        start: now.subtract(const Duration(hours: 1)),
        end: now.add(const Duration(hours: 2)),
      );
      expect(apptsB, isEmpty);

      // 4) ProntuarioRepository summary e timeline offline não incluem !isSynced de outro usuário
      final offlineApi = _buildMockApiClient((options, handler) async {
        handler.reject(DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        ));
      });
      const userB = User(
        id: 'user-b',
        name: 'Usuário B',
        email: 'b@sigodonto.local',
        role: UserRole.aluno,
      );
      final prontRepoB = ProntuarioRepository(offlineApi, db, userB, null, () async => 'user-a');
      final summaryB = await prontRepoB.getProntuarioSummary(patientId);
      expect(summaryB['attachmentsCount'], 0);
      final timelineB = await prontRepoB.getClinicalTimeline(patientId);
      expect(timelineB, isEmpty);
    });

    test('AppointmentRepository.claimAppointment e assignStudent enviam PATCH correto e atualizam SQLite local', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();
      const apptId = 'aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa';
      const patId = 'bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb';
      const clinicId = 'cccccccc-cccc-cccc-cccc-cccccccccccc';
      const studentId = 'dddddddd-dddd-dddd-dddd-dddddddddddd';

      await db.into(db.appointmentsLocal).insert(
        AppointmentsLocalCompanion.insert(
          id: apptId,
          patientId: const Value(patId),
          patientName: 'Paciente Teste',
          clinicId: const Value(clinicId),
          startTime: now,
          endTime: now.add(const Duration(hours: 1)),
          status: 'arrived',
          isSynced: const Value(true),
        ),
      );

      final recordedPaths = <String>[];
      final api = _buildMockApiClient((options, handler) async {
        recordedPaths.add('${options.method} ${options.path}');
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 200,
          data: {
            'id': apptId,
            'patientId': patId,
            'patientName': 'Paciente Teste',
            'clinicId': clinicId,
            'studentId': studentId,
            'studentName': options.data['studentName'] ?? 'Aluno Teste',
            'startTime': now.toUtc().toIso8601String(),
            'endTime': now.add(const Duration(hours: 1)).toUtc().toIso8601String(),
            'status': options.path.endsWith('/claim') ? 'InProgress' : 'Arrived',
          },
        ));
      });

      final repo = AppointmentRepository(api, db);
      await repo.claimAppointment(
        apptId,
        studentId: studentId,
        studentName: 'Dupla 01',
        startImmediately: true,
      );
      await repo.assignStudent(
        apptId,
        studentId: studentId,
        studentName: 'Dupla 02',
      );

      expect(recordedPaths, equals([
        'PATCH /appointments/$apptId/claim',
        'PATCH /appointments/$apptId/assign-student',
      ]));

      final row = await (db.select(db.appointmentsLocal)..where((t) => t.id.equals(apptId))).getSingle();
      expect(row.studentId, studentId);
      expect(row.studentName, 'Dupla 02');
    });

    test('ClinicalSheetErrorView exibe mensagem amigável em português para 403 do perfil Aluno', () {
      final err = DioException(
        requestOptions: RequestOptions(path: '/api/Prontuario/1/fichas/endodontia'),
        response: Response(
          requestOptions: RequestOptions(path: '/api/Prontuario/1/fichas/endodontia'),
          statusCode: 403,
        ),
      );
      final info = ClinicalSheetErrorView.describeError(err, UserRole.aluno);
      expect(info.title, contains('Acesso restrito'));
      expect(info.message, contains('Assumir Atendimento'));
      expect(info.showAgendaShortcut, isTrue);
    });

    test('[CRÍTICO] TreatmentPlanViewModel.addItem durante loading preserva procedimentos offline/demo anteriores', () async {
      OfflineDemoSession.isActive = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        OfflineDemoSession.isActive = false;
        await db.close();
      });

      final api = _buildMockApiClient((options, handler) async {
        handler.reject(DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        ));
      });
      const demoUser = User(
        id: 'demo-user-1',
        name: 'Aluno Demo',
        email: 'demo@sigodonto.local',
        role: UserRole.aluno,
      );
      final repo = ProntuarioRepository(api, db, demoUser);
      const patientId = 'demo-0000-0000-0000-000000000001';

      // Pré-popula um plano de tratamento offline com 1 procedimento existente
      final existingPlan = TreatmentPlan(
        id: 'demo-plan-1',
        patientId: patientId,
        description: 'Plano Base',
        status: TreatmentPlanStatus.draft,
        createdAt: DateTime.now(),
        items: const [
          TreatmentItem(
            id: 'demo-item-1',
            procedureId: 'proc-1',
            procedureName: 'Profilaxia',
            toothNumber: 11,
            status: TreatmentItemStatus.pending,
          ),
        ],
      );
      await repo.saveTreatmentPlan(existingPlan);

      // Chama addItem diretamente via ref.read sem ter observado o provider antes (estado inicial loading)
      final container = ProviderContainer(
        overrides: [
          prontuarioRepositoryProvider.overrideWithValue(repo),
        ],
      );
      addTearDown(container.dispose);

      await container.read(treatmentPlanViewModelProvider(patientId).notifier).addItem(
            const TreatmentItem(
              id: 'demo-item-2',
              procedureId: 'proc-2',
              procedureName: 'Endodontia Dente 26',
              toothNumber: 26,
              status: TreatmentItemStatus.pending,
            ),
          );

      final persistedPlans = await repo.getTreatmentPlans(patientId);
      final allItemNames = persistedPlans.expand((p) => p.items).map((i) => i.procedureName).toList();
      expect(allItemNames, containsAll(['Profilaxia', 'Endodontia Dente 26']));
    });

    test('[ALTO] claimAppointment incrementa clinicalAccessEpochProvider sem destruir AppointmentViewModel nem resetar filtros', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final customDate = DateTime(2026, 8, 15, 9, 0);
      const apptId = '11111111-1111-1111-1111-111111111111';
      const patId = '22222222-2222-2222-2222-222222222222';
      const clinicId = '33333333-3333-3333-3333-333333333333';
      const studentId = '44444444-4444-4444-4444-444444444444';

      await db.into(db.appointmentsLocal).insert(
        AppointmentsLocalCompanion.insert(
          id: apptId,
          patientId: const Value(patId),
          patientName: 'Paciente Chegou',
          clinicId: const Value(clinicId),
          startTime: customDate,
          endTime: customDate.add(const Duration(hours: 1)),
          status: 'arrived',
          isSynced: const Value(true),
        ),
      );

      final api = _buildMockApiClient((options, handler) async {
        if (options.path.endsWith('/claim')) {
          handler.resolve(Response(
            requestOptions: options,
            statusCode: 200,
            data: {
              'id': apptId,
              'patientId': patId,
              'patientName': 'Paciente Chegou',
              'clinicId': clinicId,
              'studentId': studentId,
              'studentName': 'Dupla Alpha',
              'startTime': customDate.toUtc().toIso8601String(),
              'endTime': customDate.add(const Duration(hours: 1)).toUtc().toIso8601String(),
              'status': 'InProgress',
            },
          ));
        } else {
          handler.resolve(Response(requestOptions: options, statusCode: 200, data: []));
        }
      });

      final repo = AppointmentRepository(api, db);
      final procRepo = ProceduresRepository(api, db);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          apiClientProvider.overrideWithValue(api),
          appointmentRepositoryProvider.overrideWithValue(repo),
          proceduresRepositoryProvider.overrideWithValue(procRepo),
        ],
      );
      addTearDown(container.dispose);

      final sub = container.listen(appointmentViewModelProvider, (_, __) {});
      addTearDown(sub.close);
      // Aguarda _loadInitialData concluir antes de aplicar os filtros do teste.
      await Future<void>.delayed(const Duration(milliseconds: 50));

      final vm = container.read(appointmentViewModelProvider.notifier);
      final targetClinic = Clinic(
        id: clinicId,
        name: 'Clínica I',
        description: '',
        location: '',
        capacity: 5,
      );
      await vm.selectDate(customDate);
      await vm.selectClinic(targetClinic);
      final sessionBefore = container.read(sessionEpochProvider);
      final accessBefore = container.read(clinicalAccessEpochProvider);

      await vm.claimAppointment(
        apptId,
        studentId: studentId,
        studentName: 'Dupla Alpha',
        startImmediately: true,
      );

      expect(container.read(sessionEpochProvider), equals(sessionBefore));
      expect(container.read(clinicalAccessEpochProvider), equals(accessBefore + 1));
      final stateAfter = container.read(appointmentViewModelProvider);
      expect(stateAfter.selectedDate.year, 2026);
      expect(stateAfter.selectedDate.month, 8);
      expect(stateAfter.selectedDate.day, 15);
      expect(stateAfter.selectedClinic?.id, clinicId);
    });

    test('[ALTO] getRegistrationQueue e getClinicalSheetHistory isolam dados !isSynced de outro usuário; receitas/atestados pendentes são mesclados', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();

      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: 'pat-unsynced-a',
          fullName: 'Paciente Rascunho A',
          cpf: '52998224725',
          birthDate: DateTime(1990, 1, 1),
          createdAt: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'peri_pat-unsynced-a',
          dataJson: '{"notes":"sigiloso"}',
          lastUpdated: now,
          isSynced: const Value(false),
        ),
      );

      final offlineApi = _buildMockApiClient((options, handler) async {
        handler.reject(DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        ));
      });
      final apptRepoB = AppointmentRepository(offlineApi, db, () async => false);
      final queueB = await apptRepoB.getRegistrationQueue();
      expect(queueB, isEmpty);

      const userB = User(id: 'user-b', name: 'B', email: 'b@test', role: UserRole.aluno);
      final prontRepoB = ProntuarioRepository(offlineApi, db, userB, null, () async => 'user-a');
      final historyB = await prontRepoB.getClinicalSheetHistory('pat-unsynced-a', 'periograma');
      expect(historyB, isEmpty);

      // Receita e atestado criados offline não somem ao reconectar antes do auto-sync
      const patOnline = 'pat-online-1';
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'rx_pending_local-rx-1',
          dataJson: jsonEncode({
            'patientId': patOnline,
            'clinicId': 'c1',
            'observations': 'Tomar 8/8h',
            'items': [
              {'medicineName': 'Amoxicilina', 'dosage': '500mg', 'instructions': '7 dias'}
            ],
          }),
          lastUpdated: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'cert_pending_local-cert-1',
          dataJson: jsonEncode({
            'patientId': patOnline,
            'content': 'Repouso pós-exodontia',
            'daysOfRest': 2,
          }),
          lastUpdated: now,
          isSynced: const Value(false),
        ),
      );

      final onlineApi = _buildMockApiClient((options, handler) async {
        handler.resolve(Response(requestOptions: options, statusCode: 200, data: []));
      });
      final prontRepoOwner = ProntuarioRepository(onlineApi, db, userB, null, () async => 'user-b');
      final rxs = await prontRepoOwner.getPrescriptionHistory(patOnline);
      final certs = await prontRepoOwner.getCertificateHistory(patOnline);
      expect(rxs.map((r) => r.id), contains('local-rx-1'));
      expect(certs.map((c) => c.id), contains('local-cert-1'));
    });

    test('[ALTO + BAIXO] computePendingSyncSummary conta clinicsLocal e discardPendingLocalRecords limpa clínicas, rx_/cert_ e pendingQueueOwnerId', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();

      await db.into(db.clinicsLocal).insert(
        ClinicsLocalCompanion.insert(
          id: 'clinic-pending-1',
          name: 'Clínica Offline',
          metadataJson: Value(jsonEncode({'_pendingSync': true, '_pendingCreate': true})),
        ),
      );
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'rx_pending_p1',
          dataJson: jsonEncode({'patientId': 'pat-1', 'items': []}),
          lastUpdated: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'rx_pat-1',
          dataJson: jsonEncode([]),
          lastUpdated: now,
          isSynced: const Value(true),
        ),
      );

      final before = await computePendingSyncSummary(db);
      expect(before.clinics, 1);
      expect(before.total, greaterThanOrEqualTo(2));

      String? ownerId = 'user-old';
      final stubStorage = _MutableOwnerStorage(() => ownerId, (v) => ownerId = v);
      const ownerUser = User(id: 'user-old', name: 'Dono', email: 'dono@ufma.br', role: UserRole.admin);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(stubStorage),
          authViewModelProvider.overrideWith((ref) => _FakeAuthNotifier(ref, ownerUser)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(syncCoordinatorProvider).discardPendingLocalRecords();

      final after = await computePendingSyncSummary(db);
      expect(after.total, 0);
      expect(ownerId, isNull);
      final rxCache = await (db.select(db.odontogramLocal)..where((t) => t.patientId.equals('rx_pat-1'))).get();
      expect(rxCache, isEmpty);
    });

    test('[MÉDIO + BAIXO] Busca alfanumérica de prontuário, isolamento de clínicas no Demo Offline e localPath preservado em AttachmentRepository', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();

      // 1) Busca alfanumérica PR-A7K9M2 não retorna CPF com dígitos "792"
      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: 'p-code',
          fullName: 'Maria Alvo',
          cpf: '52998224725',
          prontuarioCode: const Value('PR-A7K9M2'),
          birthDate: DateTime(1990, 1, 1),
          createdAt: now,
          isSynced: const Value(true),
        ),
      );
      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: 'p-cpf',
          fullName: 'Carlos FalsoPositivo',
          cpf: '11179244435',
          prontuarioCode: const Value('PR-ZZZZZZ'),
          birthDate: DateTime(1990, 1, 1),
          createdAt: now,
          isSynced: const Value(true),
        ),
      );
      final offlineApi = _buildMockApiClient((options, handler) async {
        handler.reject(DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        ));
      });
      final patientRepo = PatientRepository(offlineApi, db);
      final matched = await patientRepo.getLocalPatients(query: 'PR-A7K9M2');
      expect(matched.map((p) => p.id), equals(['p-code']));

      // 2) Modo Demo Offline não vaza clínica real salva em clinicsLocal
      await db.into(db.clinicsLocal).insert(
        ClinicsLocalCompanion.insert(
          id: 'real-clinic-uuid-1',
          name: 'Clínica Real Produção',
        ),
      );
      OfflineDemoSession.isActive = true;
      try {
        final procRepo = ProceduresRepository(offlineApi, db);
        final demoClinics = await procRepo.getClinics();
        expect(demoClinics.any((c) => c.id == 'real-clinic-uuid-1'), isFalse);
      } finally {
        OfflineDemoSession.isActive = false;
      }

      // 3) AttachmentRepository reanexa localPath em cache ao retorno remoto
      await db.into(db.attachmentsLocal).insert(
        AttachmentsLocalCompanion.insert(
          id: 'att-cache-1',
          patientId: 'p-code',
          localPath: const Value('/tmp/cached_rx.jpg'),
          type: 'xRay',
          description: const Value('RX Cached'),
          createdAt: now,
          isSynced: const Value(true),
        ),
      );
      final attApi = _buildMockApiClient((options, handler) async {
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 200,
          data: [
            {
              'id': 'att-cache-1',
              'nome': 'RX Cached',
              'tipo': 'Radiografia',
              'url': '/api/Anexos/att-cache-1/file',
              'createdAt': now.toIso8601String(),
            }
          ],
        ));
      });
      final attRepo = AttachmentRepository(attApi, db);
      final fetched = await attRepo.getAttachments('p-code');
      expect(fetched.single.localPath, '/tmp/cached_rx.jpg');
    });

    test('[CRÍTICO] syncPendingData preserva fichas/evoluções enquanto paciente offline não sincronizou e limpa cache consolidado rx_ em rejeição 400', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();
      const unsyncedPatientId = '11111111-1111-4111-8111-111111111111';
      const syncedPatientId = '22222222-2222-4222-8222-222222222222';

      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: unsyncedPatientId,
          fullName: 'Paciente Offline Ainda Não Sincronizado',
          cpf: '52998224725',
          birthDate: DateTime(1995, 1, 1),
          createdAt: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'endo_$unsyncedPatientId',
          dataJson: jsonEncode({'obs': 'Preservar até paciente sincronizar'}),
          lastUpdated: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.anamneseLocal).insert(
        AnamneseLocalCompanion.insert(
          patientId: unsyncedPatientId,
          responsesJson: jsonEncode({'queixa': 'Dor'}),
          lastUpdated: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.evolutionsLocal).insert(
        EvolutionsLocalCompanion.insert(
          id: 'evo-child-1',
          patientId: unsyncedPatientId,
          description: 'Evolução filha offline',
          createdAt: now,
          isSynced: const Value(false),
        ),
      );

      // Receita pendente de paciente já sincronizado que receberá 400 do backend
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'rx_pending_local-rx-1',
          dataJson: jsonEncode({'patientId': syncedPatientId, 'items': []}),
          lastUpdated: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'rx_$syncedPatientId',
          dataJson: jsonEncode([
            {'id': 'local-rx-1', 'patientId': syncedPatientId, 'items': []},
            {'id': 'remote-rx-ok', 'patientId': syncedPatientId, 'items': []},
          ]),
          lastUpdated: now,
          isSynced: const Value(true),
        ),
      );

      var calledPaths = <String>[];
      final api = _buildMockApiClient((options, handler) async {
        calledPaths.add(options.path);
        handler.reject(DioException(
          requestOptions: options,
          response: Response(requestOptions: options, statusCode: 400, data: {'message': 'Invalid'}),
        ));
      });

      final repo = ProntuarioRepository(api, db);
      await repo.syncPendingData();

      // Nenhum endpoint de filho do paciente não sincronizado foi chamado (nem deletado por 404)
      expect(calledPaths.any((p) => p.contains(unsyncedPatientId)), isFalse);
      final remainingEndo = await (db.select(db.odontogramLocal)
            ..where((t) => t.patientId.equals('endo_$unsyncedPatientId')))
          .get();
      expect(remainingEndo, hasLength(1));
      expect(await db.select(db.anamneseLocal).get(), hasLength(1));
      expect(await db.select(db.evolutionsLocal).get(), hasLength(1));

      // Receita rejeitada (400) foi removida tanto da fila quanto do cache consolidado rx_<pid>
      final rxPending = await (db.select(db.odontogramLocal)
            ..where((t) => t.patientId.equals('rx_pending_local-rx-1')))
          .get();
      expect(rxPending, isEmpty);
      final rxConsolidated = await (db.select(db.odontogramLocal)
            ..where((t) => t.patientId.equals('rx_$syncedPatientId')))
          .getSingle();
      final decodedList = jsonDecode(rxConsolidated.dataJson) as List;
      expect(decodedList.map((e) => (e as Map)['id']), equals(['remote-rx-ok']));
    });

    test('[CRÍTICO] Dashboard, Relatórios e Estudos Estatísticos isolam registros !isSynced de outro usuário em fallback offline', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();

      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: 'p-unsynced-a',
          fullName: 'Paciente Rascunho Usuário A',
          cpf: '52998224725',
          birthDate: DateTime(1990, 1, 1),
          createdAt: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.appointmentsLocal).insert(
        AppointmentsLocalCompanion.insert(
          id: 'appt-unsynced-a',
          patientId: const Value('p-unsynced-a'),
          patientName: 'Paciente Rascunho Usuário A',
          clinicId: const Value('clinic-1'),
          startTime: now,
          endTime: now.add(const Duration(hours: 1)),
          status: 'completed',
          studentName: const Value('Aluno A'),
          isSynced: const Value(false),
        ),
      );
      await db.into(db.evolutionsLocal).insert(
        EvolutionsLocalCompanion.insert(
          id: 'evo-unsynced-a',
          patientId: 'p-unsynced-a',
          studentName: const Value('Aluno A'),
          description: 'Evolução privada A',
          createdAt: now,
          isSynced: const Value(false),
        ),
      );

      final offlineApi = _buildMockApiClient((options, handler) async {
        handler.reject(DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        ));
      });

      final dashB = DashboardRepository(db, offlineApi, () async => false);
      final summaryB = await dashB.watchSummary().first;
      expect(summaryB.totalPacientes, 0);
      expect(summaryB.agendamentosHoje, 0);
      expect(summaryB.atendimentos, 0);

      final reportsB = ReportsRepository(offlineApi, db, () async => false);
      final metricsB = await reportsB.getClinicMetrics(
        start: now.subtract(const Duration(days: 1)),
        end: now.add(const Duration(days: 1)),
      );
      expect(metricsB.totalProceduresThisMonth, 0);
      final academicB = await reportsB.getAcademicProduction(
        start: now.subtract(const Duration(days: 1)),
        end: now.add(const Duration(days: 1)),
      );
      expect(academicB, isEmpty);

      final statsB = StatisticalStudiesRepository(
        offlineApi,
        db,
        getCurrentRole: () => UserRole.admin,
        canUseUnsyncedLocal: () async => false,
      );
      final studyB = await statsB.getStatisticalStudies();
      final epi = Map<String, dynamic>.from(studyB['epidemiological'] as Map);
      expect(epi['totalPatients'], 0);
    });

    test('[BAIXO] pendingSyncSummaryProvider oculta pendências de outro usuário e discardPendingLocalRecords bloqueia exclusão cruzada', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: 'p-owner-a',
          fullName: 'Paciente do Usuário A',
          cpf: '52998224725',
          birthDate: DateTime(1990, 1, 1),
          createdAt: DateTime.now(),
          isSynced: const Value(false),
        ),
      );

      String? ownerId = 'user-a';
      final stubStorage = _MutableOwnerStorage(() => ownerId, (v) => ownerId = v);
      const userB = User(id: 'user-b', name: 'Usuário B', email: 'b@ufma.br', role: UserRole.admin);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(stubStorage),
          authViewModelProvider.overrideWith((ref) => _FakeAuthNotifier(ref, userB)),
        ],
      );
      addTearDown(container.dispose);

      final visibleToB = await container.read(pendingSyncSummaryProvider.future);
      expect(visibleToB.total, 0);

      await container.read(syncCoordinatorProvider).discardPendingLocalRecords();
      final remainingInDb = await computePendingSyncSummary(db);
      expect(remainingInDb.patients, 1);
      expect(ownerId, 'user-a');
    });

    test('[MÉDIO] AppointmentViewModel.reloadClinics atualiza metadados (nome/capacidade) de selectedClinic', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      var capacity = 2;
      var clinicName = 'Clínica Inicial';
      final api = _buildMockApiClient((options, handler) async {
        if (options.path.toLowerCase().contains('clinics')) {
          handler.resolve(Response(
            requestOptions: options,
            statusCode: 200,
            data: [
              {
                'id': '11111111-1111-4111-8111-111111111111',
                'name': clinicName,
                'description': '',
                'location': 'Bloco A',
                'capacity': capacity,
                'isActive': true,
                'startHour': 8,
                'endHour': 18,
                'slotDurationMinutes': 60,
              }
            ],
          ));
          return;
        }
        handler.resolve(Response(requestOptions: options, statusCode: 200, data: []));
      });

      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          proceduresRepositoryProvider.overrideWithValue(ProceduresRepository(api, db)),
          appointmentRepositoryProvider.overrideWithValue(AppointmentRepository(api, db)),
        ],
      );
      addTearDown(container.dispose);

      final notifier = container.read(appointmentViewModelProvider.notifier);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(container.read(appointmentViewModelProvider).selectedClinic?.capacity, 2);

      capacity = 8;
      clinicName = 'Clínica Renomeada';
      await notifier.reloadClinics();
      expect(container.read(appointmentViewModelProvider).selectedClinic?.capacity, 8);
      expect(container.read(appointmentViewModelProvider).selectedClinic?.name, 'Clínica Renomeada');
    });

    test('[CRÍTICO] discardPendingLocalRecords nunca exclui arquivo original do usuário fora do staging e exclui apenas cópias em staging', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();

      final externalDir = await Directory.systemTemp.createTemp('sigodonto_user_originals_');
      addTearDown(() async {
        if (await externalDir.exists()) {
          await externalDir.delete(recursive: true);
        }
      });
      final externalFile = File('${externalDir.path}/exame_original.jpg');
      await externalFile.writeAsBytes([1, 2, 3, 4]);

      final stagingDir = await AttachmentRepository.resolveStagingDirectory();
      final stagedFile = File('${stagingDir.path}/staged_test_${now.microsecondsSinceEpoch}.jpg');
      await stagedFile.writeAsBytes([5, 6, 7, 8]);
      addTearDown(() async {
        if (await stagedFile.exists()) {
          await stagedFile.delete();
        }
      });

      await db.into(db.attachmentsLocal).insert(
        AttachmentsLocalCompanion.insert(
          id: 'att-ext-1',
          patientId: 'pat-stage',
          localPath: Value(externalFile.path),
          type: 'xRay',
          createdAt: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.attachmentsLocal).insert(
        AttachmentsLocalCompanion.insert(
          id: 'att-stg-1',
          patientId: 'pat-stage',
          localPath: Value(stagedFile.path),
          type: 'xRay',
          createdAt: now,
          isSynced: const Value(false),
        ),
      );

      String? ownerId = 'owner-stage';
      final stubStorage = _MutableOwnerStorage(() => ownerId, (v) => ownerId = v);
      const ownerUser = User(id: 'owner-stage', name: 'Dono', email: 'dono@ufma.br', role: UserRole.admin);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(stubStorage),
          authViewModelProvider.overrideWith((ref) => _FakeAuthNotifier(ref, ownerUser)),
        ],
      );
      addTearDown(container.dispose);

      await container.read(syncCoordinatorProvider).discardPendingLocalRecords();

      expect(await externalFile.exists(), isTrue);
      expect(await stagedFile.exists(), isFalse);
      expect(await db.select(db.attachmentsLocal).get(), isEmpty);
    });

    test('[ALTO] Receitas e atestados offline não vazam em cache rx_/cert_ para outro usuário e aparecem no resumo/timeline do dono', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const pid = '33333333-3333-4333-8333-333333333333';

      final offlineApi = _buildMockApiClient((options, handler) async {
        handler.reject(DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
        ));
      });

      const ownerUser = User(id: 'doc-1', name: 'Dr. Dono', email: 'dono@ufma.br', role: UserRole.professor);
      const otherUser = User(id: 'doc-2', name: 'Dr. Outro', email: 'outro@ufma.br', role: UserRole.professor);
      final repoOwner = ProntuarioRepository(offlineApi, db, ownerUser, null, () async => 'doc-1');
      await repoOwner.createPrescription(
        Prescription(
          id: '',
          patientId: pid,
          clinicId: 'clinic-1',
          items: const [
            PrescriptionItem(
              medicineName: 'Amoxicilina 500mg',
              dosage: '1 cp',
              instructions: '8/8h por 7 dias',
            ),
          ],
          doctorId: 'doc-1',
          doctorName: 'Dr. Dono',
        ),
      );
      await repoOwner.createCertificate(
        MedicalCertificate(
          id: '',
          patientId: pid,
          content: 'Repouso pós-operatório',
          daysOfRest: 2,
          doctorId: 'doc-1',
          doctorName: 'Dr. Dono',
        ),
      );

      // Nenhuma linha sincronizada consolidada rx_<pid>/cert_<pid> foi gravada offline
      final rxSyncedRows = await (db.select(db.odontogramLocal)
            ..where((t) => t.patientId.equals('rx_$pid')))
          .get();
      final certSyncedRows = await (db.select(db.odontogramLocal)
            ..where((t) => t.patientId.equals('cert_$pid')))
          .get();
      expect(rxSyncedRows, isEmpty);
      expect(certSyncedRows, isEmpty);

      // Dono enxerga no resumo e na timeline
      final ownerSummary = await repoOwner.getProntuarioSummary(pid);
      expect(ownerSummary['prescriptionsCount'], 1);
      expect(ownerSummary['certificatesCount'], 1);
      final ownerTimeline = await repoOwner.getClinicalTimeline(pid);
      expect(ownerTimeline.any((e) => e['category'] == 'prescription'), isTrue);
      expect(ownerTimeline.any((e) => e['category'] == 'certificate'), isTrue);

      // Outro usuário em PC compartilhado NÃO enxerga
      final repoOther = ProntuarioRepository(offlineApi, db, otherUser, null, () async => 'doc-1');
      expect(await repoOther.getPrescriptionHistory(pid), isEmpty);
      expect(await repoOther.getCertificateHistory(pid), isEmpty);
      final otherSummary = await repoOther.getProntuarioSummary(pid);
      expect(otherSummary['prescriptionsCount'], 0);
      expect(otherSummary['certificatesCount'], 0);
      final otherTimeline = await repoOther.getClinicalTimeline(pid);
      expect(otherTimeline, isEmpty);
    });

    test('[ALTO] syncClinics remapeia clinicId em agendamentos/espera/evoluções ao criar clínica offline e limpa criação inválida 400', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();
      const localClinicId = 'local-clinic-1';
      const serverClinicId = '44444444-4444-4444-8444-444444444444';
      const badClinicId = 'local-clinic-bad';

      await db.into(db.clinicsLocal).insert(
        ClinicsLocalCompanion.insert(
          id: localClinicId,
          name: 'Clínica Nova Offline',
          metadataJson: Value(jsonEncode({'_pendingSync': true, '_pendingCreate': true})),
        ),
      );
      await db.into(db.clinicsLocal).insert(
        ClinicsLocalCompanion.insert(
          id: badClinicId,
          name: 'Clínica Inválida',
          metadataJson: Value(jsonEncode({'_pendingSync': true, '_pendingCreate': true})),
        ),
      );
      await db.into(db.appointmentsLocal).insert(
        AppointmentsLocalCompanion.insert(
          id: 'appt-remap-1',
          patientId: const Value('pat-1'),
          patientName: 'Paciente Remap',
          clinicId: const Value(localClinicId),
          startTime: now,
          endTime: now.add(const Duration(hours: 1)),
          status: 'scheduled',
          isSynced: const Value(false),
        ),
      );
      await db.into(db.waitListLocal).insert(
        WaitListLocalCompanion.insert(
          id: 'wl-remap-1',
          patientId: 'pat-1',
          patientName: 'Paciente Remap',
          clinicId: localClinicId,
          priority: 'high',
          specialty: 'Dentística',
          createdAt: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.evolutionsLocal).insert(
        EvolutionsLocalCompanion.insert(
          id: 'evo-remap-1',
          patientId: 'pat-1',
          clinicId: const Value(localClinicId),
          description: 'Evolução na clínica nova',
          createdAt: now,
          isSynced: const Value(false),
        ),
      );

      final api = _buildMockApiClient((options, handler) async {
        if (options.method == 'POST' && options.path.toLowerCase().contains('clinics')) {
          final body = Map<String, dynamic>.from(options.data as Map);
          if (body['name'] == 'Clínica Inválida') {
            handler.reject(DioException(
              requestOptions: options,
              response: Response(requestOptions: options, statusCode: 400, data: {'message': 'Invalid'}),
            ));
            return;
          }
          handler.resolve(Response(
            requestOptions: options,
            statusCode: 201,
            data: {'id': serverClinicId, 'name': body['name'], 'isActive': true},
          ));
          return;
        }
        handler.resolve(Response(requestOptions: options, statusCode: 200, data: []));
      });

      final repo = ProceduresRepository(api, db);
      await repo.syncClinics();

      final appt = await (db.select(db.appointmentsLocal)..where((t) => t.id.equals('appt-remap-1'))).getSingle();
      final wl = await (db.select(db.waitListLocal)..where((t) => t.id.equals('wl-remap-1'))).getSingle();
      final evo = await (db.select(db.evolutionsLocal)..where((t) => t.id.equals('evo-remap-1'))).getSingle();
      expect(appt.clinicId, serverClinicId);
      expect(wl.clinicId, serverClinicId);
      expect(evo.clinicId, serverClinicId);

      // Clínica com rejeição permanente 400 foi removida para não travar a fila
      final badRows = await (db.select(db.clinicsLocal)..where((t) => t.id.equals(badClinicId))).get();
      expect(badRows, isEmpty);
    });

    test('[MÉDIO] pendingSyncSummaryProvider e discardPendingLocalRecords operam fail-closed sem usuário autenticado', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.into(db.patientsLocal).insert(
        PatientsLocalCompanion.insert(
          id: 'p-anon-check',
          fullName: 'Paciente Pendente',
          cpf: '52998224725',
          birthDate: DateTime(1990, 1, 1),
          createdAt: DateTime.now(),
          isSynced: const Value(false),
        ),
      );

      String? ownerId = 'user-a';
      final stubStorage = _MutableOwnerStorage(() => ownerId, (v) => ownerId = v);
      final container = ProviderContainer(
        overrides: [
          databaseProvider.overrideWithValue(db),
          storageServiceProvider.overrideWithValue(stubStorage),
          authViewModelProvider.overrideWith((ref) => _FakeAuthNotifier(ref, null)),
        ],
      );
      addTearDown(container.dispose);

      final summary = await container.read(pendingSyncSummaryProvider.future);
      expect(summary.total, 0);

      await container.read(syncCoordinatorProvider).discardPendingLocalRecords();
      final remaining = await computePendingSyncSummary(db);
      expect(remaining.patients, 1);
      expect(ownerId, 'user-a');
    });

    test('[BAIXO] syncPendingData reconcilia e limpa tp_ local após HTTP 409 Conflict permanente', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();
      const pid = '55555555-5555-4555-8555-555555555555';

      await db.into(db.odontogramLocal).insert(
        OdontogramLocalCompanion.insert(
          patientId: 'tp_$pid',
          dataJson: jsonEncode({
            'id': 'local-plan-1',
            'patientId': pid,
            'description': 'Plano local conflitante',
            'status': 'draft',
            'items': [
              {'id': 'local-item-1', 'procedureName': 'Restauração', 'status': 'pending'},
            ],
          }),
          lastUpdated: now,
          isSynced: const Value(false),
        ),
      );
      await db.into(db.treatmentItemsLocal).insert(
        TreatmentItemsLocalCompanion.insert(
          id: 'local-item-1',
          planId: pid,
          procedureName: 'Restauração',
          status: 'pending',
          isSynced: const Value(false),
        ),
      );

      var saw409Post = false;
      var sawReconcileGet = false;
      final api = _buildMockApiClient((options, handler) async {
        if (options.method == 'POST' && options.path.toLowerCase().contains('treatmentplans')) {
          saw409Post = true;
          handler.reject(DioException(
            requestOptions: options,
            response: Response(
              requestOptions: options,
              statusCode: 409,
              data: {'message': 'Plano já existe ou em estado terminal'},
            ),
          ));
          return;
        }
        if (options.method == 'GET' && options.path.toLowerCase().contains('treatmentplans')) {
          sawReconcileGet = true;
          handler.resolve(Response(
            requestOptions: options,
            statusCode: 200,
            data: [
              {
                'id': '66666666-6666-4666-8666-666666666666',
                'patientId': pid,
                'status': 'Approved',
                'items': [],
              }
            ],
          ));
          return;
        }
        handler.resolve(Response(requestOptions: options, statusCode: 200, data: []));
      });

      final repo = ProntuarioRepository(api, db);
      await repo.syncPendingData();

      expect(saw409Post, isTrue);
      expect(sawReconcileGet, isTrue);
      final allTp = await (db.select(db.odontogramLocal)
            ..where((t) => t.patientId.equals('tp_$pid')))
          .get();
      expect(allTp.where((r) => !r.isSynced), isEmpty);
      final allItems = await db.select(db.treatmentItemsLocal).get();
      expect(allItems.where((r) => !r.isSynced), isEmpty);
    });

    test('[ALTO] AppointmentRepository.getRegistrationQueue pagina múltiplas páginas sem truncar em 200 pacientes', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final requestedPages = <int>[];

      final api = _buildMockApiClient((options, handler) async {
        final page = (options.queryParameters['page'] as num?)?.toInt() ?? 1;
        requestedPages.add(page);
        final items = page == 1
            ? List.generate(
                200,
                (i) => {
                  'patientId': 'pat-$i',
                  'patientName': 'Paciente $i',
                  'prontuarioCode': 'PR-${i.toString().padLeft(6, '0')}',
                  'registrationOrder': i + 1,
                  'queueStatus': 'Aguardando agendamento',
                  'pendingProceduresCount': 0,
                  'completedProceduresCount': 0,
                },
              )
            : [
                {
                  'patientId': 'pat-200',
                  'patientName': 'Paciente 200',
                  'prontuarioCode': 'PR-000200',
                  'registrationOrder': 201,
                  'queueStatus': 'Aguardando agendamento',
                  'pendingProceduresCount': 0,
                  'completedProceduresCount': 0,
                },
              ];
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 200,
          headers: Headers.fromMap({'X-Total-Count': ['201']}),
          data: items,
        ));
      });

      final repo = AppointmentRepository(api, db);
      final queue = await repo.getRegistrationQueue();
      expect(requestedPages, equals([1, 2]));
      expect(queue.length, 201);
      expect(queue.last.patientId, 'pat-200');
    });

    test('[MÉDIO] AttachmentRepository remove cópia PHI em pending_uploads após exclusão local, upload e erro 400', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();
      final stagingDir = await AttachmentRepository.resolveStagingDirectory();

      final stagedDel = File('${stagingDir.path}/del_${now.microsecondsSinceEpoch}.jpg');
      final stagedOk = File('${stagingDir.path}/ok_${now.microsecondsSinceEpoch}.jpg');
      final staged400 = File('${stagingDir.path}/bad_${now.microsecondsSinceEpoch}.jpg');
      await stagedDel.writeAsBytes([1, 2, 3]);
      await stagedOk.writeAsBytes([4, 5, 6]);
      await staged400.writeAsBytes([7, 8, 9]);
      addTearDown(() async {
        for (final f in [stagedDel, stagedOk, staged400]) {
          if (await f.exists()) await f.delete();
        }
      });

      await db.into(db.attachmentsLocal).insert(AttachmentsLocalCompanion.insert(
        id: 'att-staged-del',
        patientId: '11111111-1111-4111-8111-111111111111',
        localPath: Value(stagedDel.path),
        type: 'xRay',
        createdAt: now,
        isSynced: const Value(false),
      ));
      await db.into(db.attachmentsLocal).insert(AttachmentsLocalCompanion.insert(
        id: 'att-staged-ok',
        patientId: '11111111-1111-4111-8111-111111111111',
        localPath: Value(stagedOk.path),
        type: 'xRay',
        createdAt: now,
        isSynced: const Value(false),
      ));
      await db.into(db.attachmentsLocal).insert(AttachmentsLocalCompanion.insert(
        id: 'att-staged-400',
        patientId: '22222222-2222-4222-8222-222222222222',
        localPath: Value(staged400.path),
        type: 'xRay',
        createdAt: now,
        isSynced: const Value(false),
      ));

      final api = _buildMockApiClient((options, handler) async {
        if (options.path.contains('22222222-2222-4222-8222-222222222222')) {
          handler.reject(DioException(
            requestOptions: options,
            response: Response(requestOptions: options, statusCode: 400, data: {'message': 'Invalid'}),
          ));
          return;
        }
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 201,
          data: {
            'id': '99999999-9999-4999-8999-999999999999',
            'nome': 'ok.jpg',
            'tipo': 'Radiografia',
            'url': '/Anexos/99999999-9999-4999-8999-999999999999/file',
          },
        ));
      });

      final repo = AttachmentRepository(api, db);
      await repo.deleteAttachment('att-staged-del');
      expect(await stagedDel.exists(), isFalse);

      expect(await repo.syncPendingAttachment('att-staged-ok'), isTrue);
      expect(await stagedOk.exists(), isFalse);

      expect(await repo.syncPendingAttachment('att-staged-400'), isTrue);
      expect(await staged400.exists(), isFalse);
    });

    test('[MÉDIO] syncClinics remapeia clinicId dentro de rx_pending_* e cert_pending_*', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();
      const localClinicId = 'local-clinic-rx';
      const serverClinicId = '77777777-7777-4777-8777-777777777777';

      await db.into(db.clinicsLocal).insert(ClinicsLocalCompanion.insert(
        id: localClinicId,
        name: 'Clínica Rx Offline',
        metadataJson: Value(jsonEncode({'_pendingSync': true, '_pendingCreate': true})),
      ));
      await db.into(db.odontogramLocal).insert(OdontogramLocalCompanion.insert(
        patientId: 'rx_pending_local-rx-clinic',
        dataJson: jsonEncode({'patientId': 'pat-1', 'clinicId': localClinicId, 'items': []}),
        lastUpdated: now,
        isSynced: const Value(false),
      ));

      final api = _buildMockApiClient((options, handler) async {
        if (options.method == 'POST' && options.path.toLowerCase().contains('clinics')) {
          handler.resolve(Response(
            requestOptions: options,
            statusCode: 201,
            data: {'id': serverClinicId, 'name': 'Clínica Rx Offline', 'isActive': true},
          ));
          return;
        }
        handler.resolve(Response(requestOptions: options, statusCode: 200, data: []));
      });

      await ProceduresRepository(api, db).syncClinics();
      final row = await (db.select(db.odontogramLocal)
            ..where((t) => t.patientId.equals('rx_pending_local-rx-clinic')))
          .getSingle();
      final decoded = jsonDecode(row.dataJson) as Map<String, dynamic>;
      expect(decoded['clinicId'], serverClinicId);
    });

    test('[MÉDIO] syncPendingData preserva tp_ local em HTTP 409 transitório CONCURRENT_UPDATE', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final now = DateTime.now();
      const pid = '88888888-8888-4888-8888-888888888888';

      await db.into(db.odontogramLocal).insert(OdontogramLocalCompanion.insert(
        patientId: 'tp_$pid',
        dataJson: jsonEncode({
          'id': 'local-plan-retry',
          'patientId': pid,
          'description': 'Plano para retry',
          'status': 'draft',
          'items': [
            {'id': 'local-item-retry', 'procedureName': 'Profilaxia', 'status': 'pending'},
          ],
        }),
        lastUpdated: now,
        isSynced: const Value(false),
      ));

      final api = _buildMockApiClient((options, handler) async {
        handler.reject(DioException(
          requestOptions: options,
          response: Response(
            requestOptions: options,
            statusCode: 409,
            data: {'code': 'CONCURRENT_UPDATE', 'message': 'Conflito concorrente'},
          ),
        ));
      });

      await ProntuarioRepository(api, db).syncPendingData();
      final pending = await (db.select(db.odontogramLocal)
            ..where((t) => t.patientId.equals('tp_$pid')))
          .get();
      expect(pending, hasLength(1));
      expect(pending.single.isSynced, isFalse);
    });

    test('[ALTO] refreshAccessToken descarta retorno obsoleto se ocorrer logout ou troca de usuário durante o voo', () async {
      String? accessToken = 'access-a';
      String? refreshToken = 'refresh-a';
      var expiredNotified = 0;

      final memStorage = _SessionRaceStorage(
        getAccess: () => accessToken,
        getRefresh: () => refreshToken,
        onSave: (a, r) {
          accessToken = a;
          refreshToken = r;
        },
        onClear: () {
          accessToken = null;
          refreshToken = null;
        },
      );

      final client = ApiClient(
        memStorage,
        'localhost:5000',
        onSessionExpired: () => expiredNotified++,
      );
      client.instance.interceptors.clear();
      client.instance.interceptors.add(
        InterceptorsWrapper(onRequest: (options, handler) async {
          if (options.path.contains('auth/refresh')) {
            final sent = (options.data as Map)['refreshToken'];
            if (sent == 'refresh-a') {
              // Simula logout de A + login de B enquanto o refresh de A está em andamento
              accessToken = 'access-b';
              refreshToken = 'refresh-b';
              handler.resolve(Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'accessToken': 'new-access-a-stale',
                  'refreshToken': 'new-refresh-a-stale',
                },
              ));
              return;
            }
            // Segundo cenário: refresh de B falha com 401 depois de B já ter trocado para C
            accessToken = 'access-c';
            refreshToken = 'refresh-c';
            handler.reject(DioException(
              requestOptions: options,
              response: Response(requestOptions: options, statusCode: 401, data: {'message': 'Revoked'}),
            ));
            return;
          }
          handler.next(options);
        }),
      );

      final staleOk = await client.refreshAccessToken();
      expect(staleOk, isNull);
      expect(accessToken, 'access-b');
      expect(refreshToken, 'refresh-b');
      expect(expiredNotified, 0);

      final stale401 = await client.refreshAccessToken();
      expect(stale401, isNull);
      expect(accessToken, 'access-c');
      expect(refreshToken, 'refresh-c');
      expect(expiredNotified, 0);
    });

    test('[MÉDIO] getRegistrationQueue continua paginando quando página 1 retorna menos de 200 itens mas X-Total-Count indica mais páginas', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final requestedPages = <int>[];

      final api = _buildMockApiClient((options, handler) async {
        final page = (options.queryParameters['page'] as num?)?.toInt() ?? 1;
        requestedPages.add(page);
        final items = page == 1
            ? List.generate(
                199,
                (i) => {
                  'patientId': 'pf-pat-$i',
                  'patientName': 'Paciente $i',
                  'prontuarioCode': 'PR-${i.toString().padLeft(6, '0')}',
                  'registrationOrder': i + 1,
                  'queueStatus': 'Aguardando agendamento',
                  'pendingProceduresCount': 0,
                  'completedProceduresCount': 0,
                },
              )
            : [
                {
                  'patientId': 'pf-pat-page2',
                  'patientName': 'Paciente Página 2',
                  'prontuarioCode': 'PR-000201',
                  'registrationOrder': 201,
                  'queueStatus': 'Aguardando agendamento',
                  'pendingProceduresCount': 0,
                  'completedProceduresCount': 0,
                },
              ];
        handler.resolve(Response(
          requestOptions: options,
          statusCode: 200,
          headers: Headers.fromMap({'X-Total-Count': ['205']}),
          data: items,
        ));
      });

      final queue = await AppointmentRepository(api, db).getRegistrationQueue();
      expect(requestedPages, equals([1, 2]));
      expect(queue.any((q) => q.patientId == 'pf-pat-page2'), isTrue);
    });
  });
}

class _SessionRaceStorage extends _StubStorage {
  final String? Function() getAccess;
  final String? Function() getRefresh;
  final void Function(String access, String refresh) onSave;
  final void Function() onClear;

  _SessionRaceStorage({
    required this.getAccess,
    required this.getRefresh,
    required this.onSave,
    required this.onClear,
  });

  @override
  Future<String?> getAccessToken() async => getAccess();

  @override
  Future<String?> getRefreshToken() async => getRefresh();

  @override
  Future<void> saveTokens({required String access, required String refresh, bool? persist}) async {
    onSave(access, refresh);
  }

  @override
  Future<void> clearSession() async => onClear();
}

class _MutableOwnerStorage extends _StubStorage {
  final String? Function() _get;
  final void Function(String?) _set;
  _MutableOwnerStorage(this._get, this._set);

  @override
  Future<String?> getPendingQueueOwnerId() async => _get();

  @override
  Future<void> savePendingQueueOwnerId(String? userId) async => _set(userId);
}
