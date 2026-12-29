import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/agenda/data/repositories/appointment_repository.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/dashboard/data/repositories/dashboard_repository.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';
import 'package:promt/features/patients/data/repositories/patient_repository.dart';
import 'package:promt/features/procedures/data/repositories/procedures_repository.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/prontuario/data/repositories/attachment_repository.dart';
import 'package:promt/features/prontuario/data/repositories/prontuario_repository.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';

class _MemStorage extends StorageService {
  String? _ownerId;

  @override
  Future<String?> getPendingQueueOwnerId() async => _ownerId;

  @override
  Future<void> savePendingQueueOwnerId(String? userId) async {
    _ownerId = userId;
  }

  @override
  Future<String?> getAccessToken() async => 'fake-token';
}

void main() {
  test('ProntuarioRepository does not overwrite another user unsynced draft on 200 OK', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    const userAId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const userBId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
    const patientId = '22222222-2222-4222-8222-222222222222';
    await storage.savePendingQueueOwnerId(userAId);

    await db.into(db.anamneseLocal).insert(
          AnamneseLocalCompanion.insert(
            patientId: patientId,
            responsesJson: jsonEncode({
              'id': 'local-anam',
              'patientId': patientId,
              'responses': {'queixaPrincipal': 'Rascunho offline do Usuario A'},
            }),
            lastUpdated: DateTime(2026, 4, 1),
            isSynced: const Value(false),
          ),
        );
    await db.into(db.odontogramLocal).insert(
          OdontogramLocalCompanion.insert(
            patientId: 'endo_extraoral_$patientId',
            dataJson: jsonEncode({'simetria': 'Rascunho Usuario A'}),
            lastUpdated: DateTime(2026, 4, 1),
            isSynced: const Value(false),
          ),
        );

    final userB = User(
      id: userBId,
      name: 'Prof B',
      email: 'profb@ufma.br',
      role: UserRole.professor,
      isActive: true,
    );
    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path.contains('/anamnese')) {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: {
                'id': 'srv-anam',
                'patientId': patientId,
                'responses': {'queixaPrincipal': 'Versao servidor'},
              },
            ));
          }
          if (options.path.contains('/fichas/extraoral')) {
            return handler.resolve(Response(
              requestOptions: options,
              statusCode: 200,
              data: {'simetria': 'Versao servidor'},
            ));
          }
          return handler.resolve(Response(requestOptions: options, statusCode: 200, data: {}));
        },
      ),
    );
    final repoB = ProntuarioRepository(
      apiClient,
      db,
      userB,
      null,
      () => storage.getPendingQueueOwnerId(),
    );

    final remoteAnam = await repoB.getAnamneses(patientId);
    expect(remoteAnam.first.responses['queixaPrincipal'], equals('Versao servidor'));

    final remoteExtra = await repoB.getEndodontia('extraoral_$patientId');
    expect(remoteExtra?['simetria'], equals('Versao servidor'));

    final preservedAnam = await (db.select(db.anamneseLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .getSingle();
    expect(preservedAnam.isSynced, isFalse);
    expect(preservedAnam.responsesJson, contains('Rascunho offline do Usuario A'));

    final preservedExtra = await (db.select(db.odontogramLocal)
          ..where((t) => t.patientId.equals('endo_extraoral_$patientId')))
        .getSingle();
    expect(preservedExtra.isSynced, isFalse);
    expect(preservedExtra.dataJson, contains('Rascunho Usuario A'));
  });

  test('ProntuarioRepository keeps own offline draft visible when pendingQueueOwnerId is null', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    const userId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const patientId = '33333333-3333-4333-8333-333333333333';
    // Simula estado após descarte parcial quando pendingQueueOwnerId foi limpo para null
    await storage.savePendingQueueOwnerId(null);

    await db.into(db.anamneseLocal).insert(
          AnamneseLocalCompanion.insert(
            patientId: patientId,
            responsesJson: jsonEncode({
              'id': 'local-own-anam',
              'patientId': patientId,
              'responses': {'queixaPrincipal': 'Rascunho próprio preservado'},
            }),
            lastUpdated: DateTime(2026, 4, 2),
            isSynced: const Value(false),
          ),
        );

    final user = User(
      id: userId,
      name: 'Prof A',
      email: 'profa@ufma.br',
      role: UserRole.professor,
      isActive: true,
    );
    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.reject(
          DioException(requestOptions: options, type: DioExceptionType.connectionError),
        ),
      ),
    );

    final repo = ProntuarioRepository(
      apiClient,
      db,
      user,
      null,
      () => storage.getPendingQueueOwnerId(),
    );

    final anamneses = await repo.getAnamneses(patientId);
    expect(anamneses, isNotEmpty);
    expect(anamneses.first.responses['queixaPrincipal'], equals('Rascunho próprio preservado'));
  });

  test('DashboardRepository.watchSummary emits error on unexpected non-Dio exception instead of hanging', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.reject(
          DioException(requestOptions: options, type: DioExceptionType.connectionError),
        ),
      ),
    );

    final repo = DashboardRepository(
      db,
      apiClient,
      () async => throw StateError('falha inesperada no dashboard'),
    );
    await expectLater(
      repo.watchSummary().first.timeout(const Duration(seconds: 3)),
      throwsA(isA<StateError>()),
    );
  });

  test('AttachmentRepository sends Documento Administrativo for administrative roles and respects TCLE/Encaminhamento', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    final sentTipos = <String?>[];
    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          sentTipos.add(options.queryParameters['tipo']?.toString());
          return handler.resolve(Response(
            requestOptions: options,
            statusCode: 201,
            data: {
              'id': '44444444-4444-4444-8444-444444444444',
              'nome': 'doc.pdf',
              'tipo': options.queryParameters['tipo'],
              'url': '/uploads/doc.pdf',
            },
          ));
        },
      ),
    );

    final tmpDir = await Directory.systemTemp.createTemp('sigodonto_admin_att_');
    addTearDown(() async {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });
    final tmpFile = File('${tmpDir.path}/termo.pdf');
    await tmpFile.writeAsBytes([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34]);

    final recepRepo = AttachmentRepository(
      apiClient,
      db,
      null,
      () async => true,
      () => UserRole.recepcionista,
    );

    await recepRepo.uploadAttachment('p-1', tmpFile, AttachmentType.document);
    await recepRepo.uploadAttachment('p-1', tmpFile, AttachmentType.document, apiType: 'TCLE');
    await recepRepo.uploadAttachment('p-1', tmpFile, AttachmentType.xRay, apiType: 'Radiografia');

    expect(sentTipos, equals(['Documento Administrativo', 'TCLE', 'Documento Administrativo']));
  });

  test('StatisticalStudiesRepository applies local LGPD k-anonymity suppression for non-privileged small cohort', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.reject(
          DioException(requestOptions: options, type: DioExceptionType.connectionError),
        ),
      ),
    );

    await db.into(db.patientsLocal).insert(
          PatientsLocalCompanion.insert(
            id: '10000000-0000-4000-8000-000000000011',
            fullName: 'Pac 1',
            cpf: '52998224725',
            birthDate: DateTime(1995, 1, 1),
            createdAt: DateTime(2026, 4, 1),
            isSynced: const Value(true),
          ),
        );
    await db.into(db.patientsLocal).insert(
          PatientsLocalCompanion.insert(
            id: '10000000-0000-4000-8000-000000000012',
            fullName: 'Pac 2',
            cpf: '11144477735',
            birthDate: DateTime(1996, 1, 1),
            createdAt: DateTime(2026, 4, 2),
            isSynced: const Value(true),
          ),
        );

    final repo = StatisticalStudiesRepository(
      apiClient,
      db,
      getCurrentRole: () => UserRole.aluno,
      canUseUnsyncedLocal: () async => false,
    );

    final studies = await repo.getStatisticalStudies();
    expect(studies['kAnonymitySuppressed'], isTrue);
    expect(studies['kAnonymityThreshold'], equals(5));
    expect((studies['epidemiological'] as Map)['totalPatients'], equals(2));
    expect((studies['epidemiological'] as Map).containsKey('comorbidities'), isFalse);
    expect((studies['quality'] as Map).containsKey('governance'), isFalse);
  });

  test('ProceduresRepository hides another user pending offline clinic in local fallback', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.reject(
          DioException(requestOptions: options, type: DioExceptionType.connectionError),
        ),
      ),
    );

    await db.into(db.clinicsLocal).insert(
          ClinicsLocalCompanion.insert(
            id: '10000000-0000-4000-8000-000000000001',
            name: 'Clínica Sincronizada',
          ),
        );
    await db.into(db.clinicsLocal).insert(
          ClinicsLocalCompanion.insert(
            id: '10000000-0000-4000-8000-000000000002',
            name: 'Clínica Pendente Outro Usuário',
            metadataJson: const Value('{"_pendingSync":true,"_pendingCreate":true}'),
          ),
        );

    final repoOtherUser = ProceduresRepository(apiClient, db, () async => false);
    final clinicsOther = await repoOtherUser.getClinics(onlyActive: false);
    expect(clinicsOther.map((c) => c.name), contains('Clínica Sincronizada'));
    expect(clinicsOther.map((c) => c.name), isNot(contains('Clínica Pendente Outro Usuário')));

    final repoOwner = ProceduresRepository(apiClient, db, () async => true);
    final clinicsOwner = await repoOwner.getClinics(onlyActive: false);
    expect(clinicsOwner.map((c) => c.name), contains('Clínica Pendente Outro Usuário'));
  });

  test('Multi-user desktop offline write isolation blocks foreign enqueue and preserves foreign drafts on online save', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    const userAId = 'aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
    const userBId = 'bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';
    const patientId = '55555555-5555-4555-8555-555555555555';
    await storage.savePendingQueueOwnerId(userAId);

    // Rascunho offline do Usuário A no SQLite
    await db.into(db.anamneseLocal).insert(
          AnamneseLocalCompanion.insert(
            patientId: patientId,
            responsesJson: jsonEncode({'queixaPrincipal': 'Rascunho do Usuario A'}),
            lastUpdated: DateTime(2026, 4, 1),
            isSynced: const Value(false),
          ),
        );

    final userB = const User(
      id: userBId,
      name: 'Aluno B',
      email: 'alunob@ufma.br',
      role: UserRole.aluno,
    );

    // 1) Offline: Usuário B tentando gravar ficha/agendamento recebe ForeignOfflineQueueException
    final offlineApi = ApiClient(storage, '127.0.0.1:1');
    offlineApi.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.reject(
          DioException(requestOptions: options, type: DioExceptionType.connectionError),
        ),
      ),
    );
    final prontOfflineB = ProntuarioRepository(
      offlineApi,
      db,
      userB,
      null,
      () => storage.getPendingQueueOwnerId(),
    );
    await expectLater(
      prontOfflineB.saveAnamnese(patientId, {'queixaPrincipal': 'Tentativa B offline'}),
      throwsA(isA<ForeignOfflineQueueException>()),
    );

    final apptOfflineB = AppointmentRepository(offlineApi, db, () async => false);
    final now = DateTime.now().add(const Duration(hours: 2));
    await expectLater(
      apptOfflineB.scheduleAppointment(
        Appointment(
          id: 'appt-b-1',
          patientId: patientId,
          patientName: 'Pac',
          doctorId: userBId,
          doctorName: 'Aluno B',
          startTime: now,
          endTime: now.add(const Duration(hours: 1)),
          status: AppointmentStatus.scheduled,
          clinicId: 'clinic-1',
        ),
      ),
      throwsA(isA<ForeignOfflineQueueException>()),
    );

    // 2) Online: Usuário B salva no servidor com sucesso, mas o rascunho !isSynced de A permanece intacto no SQLite
    final onlineApi = ApiClient(storage, '127.0.0.1:1');
    onlineApi.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response(requestOptions: options, statusCode: 200, data: {'ok': true}),
        ),
      ),
    );
    final prontOnlineB = ProntuarioRepository(
      onlineApi,
      db,
      userB,
      null,
      () => storage.getPendingQueueOwnerId(),
    );
    await prontOnlineB.saveAnamnese(patientId, {'queixaPrincipal': 'Versao B online'});

    final preserved = await (db.select(db.anamneseLocal)
          ..where((t) => t.patientId.equals(patientId)))
        .getSingle();
    expect(preserved.isSynced, isFalse);
    expect(preserved.responsesJson, contains('Rascunho do Usuario A'));
  });

  test('PatientRepository._updateLocalCache preserves unsynced clinical children and patient header when remote list omits patient', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    const patientId = '66666666-6666-4666-8666-666666666666';

    await db.into(db.patientsLocal).insert(
          PatientsLocalCompanion.insert(
            id: patientId,
            fullName: 'Paciente com Rascunho',
            cpf: '52998224725',
            birthDate: DateTime(1990, 1, 1),
            createdAt: DateTime(2026, 4, 1),
            isSynced: const Value(true),
          ),
        );
    await db.into(db.evolutionsLocal).insert(
          EvolutionsLocalCompanion.insert(
            id: 'evo-synced',
            patientId: patientId,
            description: 'Evolução sincronizada',
            createdAt: DateTime(2026, 4, 1),
            isSynced: const Value(true),
          ),
        );
    await db.into(db.evolutionsLocal).insert(
          EvolutionsLocalCompanion.insert(
            id: 'evo-unsynced',
            patientId: patientId,
            description: 'Evolução offline pendente',
            createdAt: DateTime(2026, 4, 2),
            isSynced: const Value(false),
          ),
        );
    await db.into(db.anamneseLocal).insert(
          AnamneseLocalCompanion.insert(
            patientId: patientId,
            responsesJson: jsonEncode({'queixaPrincipal': 'Anamnese pendente'}),
            lastUpdated: DateTime(2026, 4, 2),
            isSynced: const Value(false),
          ),
        );

    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.resolve(
          Response(
            requestOptions: options,
            statusCode: 200,
            data: {'items': const [], 'total': 0, 'page': 1, 'pageSize': 20},
          ),
        ),
      ),
    );

    final repo = PatientRepository(apiClient, db, null, () async => true);
    await repo.getPatients(page: 1);

    final remainingEvos = await db.select(db.evolutionsLocal).get();
    expect(remainingEvos.map((e) => e.id), equals(['evo-unsynced']));

    final remainingAnam = await db.select(db.anamneseLocal).get();
    expect(remainingAnam, hasLength(1));

    final remainingPatients = await db.select(db.patientsLocal).get();
    expect(remainingPatients.map((p) => p.id), equals([patientId]));
  });

  test('AttachmentRepository preserves explicit TCLE apiType across offline queue and syncPendingAttachment', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    var isOnline = false;
    final sentTipos = <String?>[];
    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (!isOnline) {
            return handler.reject(
              DioException(requestOptions: options, type: DioExceptionType.connectionError),
            );
          }
          sentTipos.add(options.queryParameters['tipo']?.toString());
          return handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 201,
              data: {
                'id': '77777777-7777-4777-8777-777777777777',
                'nome': 'tcle_assinado.pdf',
                'tipo': options.queryParameters['tipo'],
                'url': '/uploads/tcle_assinado.pdf',
              },
            ),
          );
        },
      ),
    );

    final tmpDir = await Directory.systemTemp.createTemp('sigodonto_tcle_offline_');
    addTearDown(() async {
      if (await tmpDir.exists()) await tmpDir.delete(recursive: true);
    });
    final tmpFile = File('${tmpDir.path}/tcle_assinado.pdf');
    await tmpFile.writeAsBytes([0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34]);

    final repo = AttachmentRepository(
      apiClient,
      db,
      null,
      () async => true,
      () => UserRole.recepcionista,
    );

    final queued = await repo.uploadAttachment(
      'pat-tcle',
      tmpFile,
      AttachmentType.document,
      description: 'tcle_assinado.pdf',
      apiType: 'TCLE',
    );
    expect(queued.isSynced, isFalse);

    isOnline = true;
    final synced = await repo.syncPendingAttachment(queued.id);
    expect(synced, isTrue);
    expect(sentTipos, equals(['TCLE']));
  });

  test('PatientRepository preserves patient with pending rx_pending_/cert_pending_ on page refresh and cleans them on deletePatient', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    const patientId = '88888888-8888-4888-8888-888888888888';
    await db.into(db.patientsLocal).insert(
      PatientsLocalCompanion.insert(
        id: patientId,
        fullName: 'Paciente Com Receita Offline',
        cpf: '52998224725',
        birthDate: DateTime(1992, 5, 10),
        createdAt: DateTime.now(),
        isSynced: const Value(true),
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'rx_pending_local-rx-99',
        dataJson: jsonEncode({'patientId': patientId, 'items': []}),
        lastUpdated: DateTime.now(),
        isSynced: const Value(false),
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'cert_pending_local-cert-99',
        dataJson: jsonEncode({'patientId': patientId, 'daysOfRest': 2}),
        lastUpdated: DateTime.now(),
        isSynced: const Value(false),
      ),
    );

    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.method == 'DELETE') {
            return handler.resolve(Response(requestOptions: options, statusCode: 204));
          }
          return handler.resolve(
            Response(
              requestOptions: options,
              statusCode: 200,
              data: <dynamic>[],
            ),
          );
        },
      ),
    );

    final repo = PatientRepository(apiClient, db, null, () async => true);
    await repo.getPatients(page: 1);

    // Refresh paginado não deve apagar paciente que possui rx_pending_/cert_pending_ pendente
    expect((await db.select(db.patientsLocal).get()).map((p) => p.id), equals([patientId]));
    expect(await db.select(db.odontogramLocal).get(), hasLength(2));

    // Exclusão definitiva deve limpar também os rx_pending_/cert_pending_ do paciente sem deixar órfãos
    await repo.deletePatient(patientId);
    expect(await db.select(db.patientsLocal).get(), isEmpty);
    expect(await db.select(db.odontogramLocal).get(), isEmpty);
  });

  test('claimAppointment, assignStudent, and saveClinic online do not overwrite foreign pending offline rows', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    const apptId = '99999999-9999-4999-8999-999999999991';
    const clinicId = '99999999-9999-4999-8999-999999999992';
    final now = DateTime.now();

    // Usuário A deixou um agendamento e uma clínica com edição offline pendente
    await db.into(db.appointmentsLocal).insert(
      AppointmentsLocalCompanion.insert(
        id: apptId,
        patientId: const Value('pat-1'),
        patientName: 'Paciente Fila A',
        doctorId: const Value('doc-1'),
        clinicId: const Value(clinicId),
        studentId: const Value('stu-a'),
        studentName: const Value('Aluno A Offline'),
        startTime: now,
        endTime: now.add(const Duration(hours: 1)),
        status: 'scheduled',
        isSynced: const Value(false),
      ),
    );
    await db.into(db.clinicsLocal).insert(
      ClinicsLocalCompanion.insert(
        id: clinicId,
        name: 'Clínica Editada Offline por A',
        description: const Value('Rascunho A'),
        capacity: const Value(4),
        isActive: const Value(true),
        startHour: const Value(8),
        endHour: const Value(18),
        slotDurationMinutes: const Value(60),
        metadataJson: Value(jsonEncode({'_pendingSync': true})),
      ),
    );

    final apiClient = ApiClient(storage, '127.0.0.1:1');
    apiClient.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) {
          if (options.path.contains('/claim') || options.path.contains('/assign-student')) {
            return handler.resolve(
              Response(
                requestOptions: options,
                statusCode: 200,
                data: {
                  'id': apptId,
                  'patientId': 'pat-1',
                  'patientName': 'Paciente Fila A',
                  'doctorId': 'doc-1',
                  'clinicId': clinicId,
                  'studentId': 'stu-b',
                  'studentName': 'Aluno B Online',
                  'startTime': now.toUtc().toIso8601String(),
                  'endTime': now.add(const Duration(hours: 1)).toUtc().toIso8601String(),
                  'status': 'inProgress',
                },
              ),
            );
          }
          return handler.resolve(Response(requestOptions: options, statusCode: 204));
        },
      ),
    );

    // Usuário B opera online (canUseUnsynced == false por existir fila pendente de A)
    final apptRepo = AppointmentRepository(apiClient, db, () async => false);
    await apptRepo.claimAppointment(apptId, studentId: 'stu-b', studentName: 'Aluno B Online', startImmediately: true);
    await apptRepo.assignStudent(apptId, studentId: 'stu-b', studentName: 'Aluno B Online');

    final localAppt = await (db.select(db.appointmentsLocal)..where((t) => t.id.equals(apptId))).getSingle();
    expect(localAppt.isSynced, isFalse);
    expect(localAppt.studentName, equals('Aluno A Offline'));

    final procRepo = ProceduresRepository(apiClient, db, () async => false);
    await procRepo.saveClinic(
      Clinic(
        id: clinicId,
        name: 'Clínica Salva Online por B',
        description: 'Online B',
        location: 'Sala 1',
        capacity: 6,
        isActive: true,
        startHour: 8,
        endHour: 18,
        slotDurationMinutes: 60,
      ),
    );

    final localClinic = await (db.select(db.clinicsLocal)..where((t) => t.id.equals(clinicId))).getSingle();
    expect(localClinic.name, equals('Clínica Editada Offline por A'));
    expect((jsonDecode(localClinic.metadataJson!) as Map)['_pendingSync'], isTrue);
  });

  test('Offline timeline and StatisticalStudiesRepository decode stored attachment types and exclude pendingDeletion', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(() async => db.close());

    final storage = _MemStorage();
    final now = DateTime.now();
    const patientId = 'aaaaaaaa-1111-4111-8111-111111111111';

    await db.into(db.patientsLocal).insert(
      PatientsLocalCompanion.insert(
        id: patientId,
        fullName: 'Paciente Anexos Offline',
        cpf: '52998224725',
        birthDate: DateTime(1990, 1, 1),
        createdAt: now,
        isSynced: const Value(true),
      ),
    );
    await db.into(db.attachmentsLocal).insert(
      AttachmentsLocalCompanion.insert(
        id: 'att-tcle',
        patientId: patientId,
        type: 'document|TCLE',
        description: const Value('tcle.pdf'),
        createdAt: now,
        isSynced: const Value(false),
        pendingDeletion: const Value(false),
      ),
    );
    await db.into(db.attachmentsLocal).insert(
      AttachmentsLocalCompanion.insert(
        id: 'att-xray',
        patientId: patientId,
        type: 'xRay',
        description: const Value('panoramica.jpg'),
        createdAt: now,
        isSynced: const Value(true),
        pendingDeletion: const Value(false),
      ),
    );
    await db.into(db.attachmentsLocal).insert(
      AttachmentsLocalCompanion.insert(
        id: 'att-deleted',
        patientId: patientId,
        type: 'document|Encaminhamento',
        description: const Value('encaminhamento.pdf'),
        createdAt: now,
        isSynced: const Value(false),
        pendingDeletion: const Value(true),
      ),
    );

    final offlineApi = ApiClient(storage, '127.0.0.1:1');
    offlineApi.instance.interceptors.insert(
      0,
      InterceptorsWrapper(
        onRequest: (options, handler) => handler.reject(
          DioException(requestOptions: options, type: DioExceptionType.connectionError),
        ),
      ),
    );

    final prontRepo = ProntuarioRepository(offlineApi, db);
    final timeline = await prontRepo.getClinicalTimeline(patientId);
    final examEvents = timeline.where((e) => e['category'] == 'exam').toList();
    expect(examEvents, hasLength(2));
    expect(
      examEvents.map((e) => e['badge']).toSet(),
      equals({'TCLE', 'Radiografia'}),
    );
    expect(
      examEvents.any((e) => e['title'].toString().contains('document|TCLE')),
      isFalse,
    );

    final statsRepo = StatisticalStudiesRepository(
      offlineApi,
      db,
      getCurrentRole: () => UserRole.professor,
      canUseUnsyncedLocal: () async => true,
    );
    final stats = await statsRepo.getStatisticalStudies();
    final quality = stats['quality'] as Map<String, dynamic>;
    final attStats = quality['attachments'] as Map<String, dynamic>;
    final byType = attStats['byType'] as Map<String, dynamic>;

    expect(attStats['totalFiles'], equals(2));
    expect(byType['TCLE'], equals(1));
    expect(byType['Radiografia'], equals(1));
    expect(byType.containsKey('document|TCLE'), isFalse);
    expect(byType.containsKey('Encaminhamento'), isFalse);
  });
}
