import 'dart:convert';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';
import 'package:promt/features/procedures/data/repositories/procedures_repository.dart';
import 'package:promt/features/prontuario/data/repositories/prontuario_repository.dart';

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
}
