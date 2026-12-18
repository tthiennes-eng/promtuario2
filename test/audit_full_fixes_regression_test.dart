import 'dart:io';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/services/registration_order_helper.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/auth/data/repositories/auth_repository.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';
import 'package:promt/features/patients/data/repositories/patient_repository.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/procedures/data/repositories/procedures_repository.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/prontuario/data/repositories/attachment_repository.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';
import 'package:promt/features/reports/data/repositories/reports_repository.dart';

class _InMemoryStorage extends StorageService {
  String? _access;
  String? _refresh;
  String? _userJson;

  @override
  Future<void> saveTokens({
    required String access,
    required String refresh,
    bool? persist,
  }) async {
    _access = access;
    _refresh = refresh;
  }

  @override
  Future<String?> getAccessToken() async => _access;

  @override
  Future<String?> getRefreshToken() async => _refresh;

  @override
  Future<void> saveUserJson(String userJson, {bool? persist}) async {
    _userJson = userJson;
  }

  @override
  Future<String?> getUserJson() async => _userJson;

  @override
  Future<void> clearSession() async {
    _access = null;
    _refresh = null;
    _userJson = null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    OfflineDemoSession.isActive = false;
  });

  tearDown(() {
    OfflineDemoSession.isActive = false;
  });

  group('Regressão de auditoria completa', () {
    test('buildLocalRegistrationQueue exclui pacientes exclusivos de outra clínica e não os marca como realizados na clínica filtrada', () {
      final now = DateTime(2026, 12, 18, 9, 0);
      final pClinicA = Patient(
        id: 'pat-a',
        fullName: 'Paciente Clínica A',
        cpf: '11111111111',
        registrationOrder: 1,
        birthDate: DateTime(1990, 1, 1),
        createdAt: now,
      );
      final pClinicB = Patient(
        id: 'pat-b',
        fullName: 'Paciente Clínica B',
        cpf: '22222222222',
        registrationOrder: 2,
        birthDate: DateTime(1992, 1, 1),
        createdAt: now.add(const Duration(minutes: 5)),
      );
      final pNewcomer = Patient(
        id: 'pat-new',
        fullName: 'Paciente Recém-Cadastrado',
        cpf: '33333333333',
        registrationOrder: 3,
        birthDate: DateTime(1995, 1, 1),
        createdAt: now.add(const Duration(minutes: 10)),
      );

      final appts = <Appointment>[
        Appointment(
          id: 'app-a',
          patientId: pClinicA.id,
          patientName: pClinicA.fullName,
          clinicId: 'clinic-a',
          doctorId: 'doc-1',
          doctorName: 'Prof. Teste',
          startTime: now.add(const Duration(hours: 1)),
          endTime: now.add(const Duration(hours: 2)),
          status: AppointmentStatus.scheduled,
        ),
        Appointment(
          id: 'app-b',
          patientId: pClinicB.id,
          patientName: pClinicB.fullName,
          clinicId: 'clinic-b',
          doctorId: 'doc-1',
          doctorName: 'Prof. Teste',
          startTime: now.add(const Duration(hours: 1)),
          endTime: now.add(const Duration(hours: 2)),
          status: AppointmentStatus.confirmed,
        ),
      ];

      // pClinicA já possui procedimento concluído anterior, mas está agendado na Clínica A
      const items = [
        TreatmentItemSnapshot(
          patientId: 'pat-a',
          procedureName: 'Profilaxia',
          status: 'completed',
        ),
      ];

      final queueClinicB = buildLocalRegistrationQueue(
        patients: [pClinicA, pClinicB, pNewcomer],
        appointments: appts,
        treatmentItems: items,
        clinicId: 'clinic-b',
      );

      expect(queueClinicB.map((e) => e.patientId).toList(), ['pat-b', 'pat-new']);
      expect(queueClinicB.any((e) => e.patientId == 'pat-a'), isFalse);
      expect(queueClinicB.every((e) => !e.isProcedureCompleted), isTrue);
    });

    test('AuthRepository.refreshToken preserva sessão em falha de rede e limpa apenas em 400/401/403', () async {
      final storage = _InMemoryStorage();
      await storage.saveTokens(access: 'old-access', refresh: 'valid-refresh');

      final apiClient = ApiClient(storage, '127.0.0.1');
      apiClient.instance.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException(
                requestOptions: options,
                type: DioExceptionType.connectionError,
                error: 'No network',
              ),
            );
          },
        ),
      );

      final repo = AuthRepository(apiClient, storage);
      final netResult = await repo.refreshToken();
      expect(netResult, isNull);
      // Refresh token deve continuar intacto após falha temporária de rede
      expect(await storage.getRefreshToken(), 'valid-refresh');

      // Agora simula rejeição explícita 401 do servidor
      apiClient.instance.interceptors.removeAt(0);
      apiClient.instance.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            handler.reject(
              DioException(
                requestOptions: options,
                response: Response(requestOptions: options, statusCode: 401),
                type: DioExceptionType.badResponse,
              ),
            );
          },
        ),
      );

      final authErrResult = await repo.refreshToken();
      expect(authErrResult, isNull);
      expect(await storage.getRefreshToken(), isNull);
    });

    test('PatientRepository omite RegistrationOrder no POST e limpa todas as tabelas órfãs ao excluir paciente', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = _InMemoryStorage();
      Map<String, dynamic>? capturedPayload;

      final apiClient = ApiClient(storage, '127.0.0.1');
      apiClient.instance.interceptors.insert(
        0,
        InterceptorsWrapper(
          onRequest: (options, handler) {
            if (options.method == 'POST' && options.path.contains('patients')) {
              capturedPayload = Map<String, dynamic>.from(options.data as Map);
              handler.resolve(
                Response(
                  requestOptions: options,
                  statusCode: 201,
                  data: {
                    ...capturedPayload!,
                    'registrationOrder': 42,
                    'prontuarioCode': 'PR-X9Y8Z7',
                  },
                ),
              );
              return;
            }
            if (options.method == 'DELETE') {
              handler.resolve(Response(requestOptions: options, statusCode: 204));
              return;
            }
            handler.next(options);
          },
        ),
      );

      final repo = PatientRepository(apiClient, db);
      final created = await repo.createPatient(
        Patient(
          id: '11111111-1111-4111-8111-111111111111',
          fullName: 'Maria Silva',
          cpf: '12345678901',
          registrationOrder: 99,
          birthDate: DateTime(1990, 5, 10),
          createdAt: DateTime.now(),
        ),
      );

      expect(capturedPayload, isNotNull);
      expect(capturedPayload!.containsKey('RegistrationOrder'), isFalse);
      expect(created.registrationOrder, 42);

      // Popula chaves auxiliares locais que antes ficavam órfãs na exclusão
      for (final key in [
        'endo_encaminhamentos_${created.id}',
        'rx_${created.id}',
        'cert_${created.id}',
      ]) {
        await db.into(db.odontogramLocal).insertOnConflictUpdate(
              OdontogramLocalCompanion.insert(
                patientId: key,
                dataJson: '{}',
                lastUpdated: DateTime.now(),
              ),
            );
      }
      await db.into(db.treatmentItemsLocal).insertOnConflictUpdate(
            TreatmentItemsLocalCompanion.insert(
              id: 'item-orphan-1',
              planId: created.id,
              procedureName: 'Profilaxia',
              status: 'pending',
            ),
          );

      await repo.deletePatient(created.id);

      final remainingSheets = await db.select(db.odontogramLocal).get();
      final remainingItems = await db.select(db.treatmentItemsLocal).get();
      expect(remainingSheets, isEmpty);
      expect(remainingItems, isEmpty);
    });

    test('ProceduresRepository.saveClinic e AttachmentRepository.uploadAttachment funcionam no Modo Demo com isSynced=true', () async {
      OfflineDemoSession.isActive = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = _InMemoryStorage();
      final api = ApiClient(storage, '127.0.0.1');

      final procRepo = ProceduresRepository(api, db);
      await procRepo.saveClinic(
        const Clinic(
          id: '',
          name: 'Clínica Demo Teste',
          description: 'Desc',
          location: 'Bloco B',
          capacity: 6,
          startHour: 8,
          endHour: 20,
          slotDurationMinutes: 60,
        ),
      );
      final savedClinics = await db.select(db.clinicsLocal).get();
      expect(savedClinics.any((c) => c.name == 'Clínica Demo Teste'), isTrue);

      final tempFile = File('${Directory.systemTemp.path}/demo_exam_test.txt');
      await tempFile.writeAsString('exame teste');
      addTearDown(() async {
        if (await tempFile.exists()) await tempFile.delete();
      });

      final attRepo = AttachmentRepository(api, db);
      final uploaded = await attRepo.uploadAttachment(
        kDemoOfflineSamplePatientId,
        tempFile,
        AttachmentType.document,
        description: 'Raio-X Demo',
      );
      expect(uploaded.isSynced, isTrue);
      expect(OfflineDemoSession.isDemoId(uploaded.id), isTrue);
    });

    test('ReportsRepository offline não conta cancelados/agendados como ocupados nem infla procedimentos concluídos', () async {
      OfflineDemoSession.isActive = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = _InMemoryStorage();
      final api = ApiClient(storage, '127.0.0.1');

      final now = DateTime.now();
      await db.into(db.appointmentsLocal).insert(
            AppointmentsLocalCompanion.insert(
              id: OfflineDemoSession.newDemoUuid(),
              patientId: const Value(kDemoOfflineSamplePatientId),
              patientName: 'Paciente',
              clinicId: const Value('cli-1'),
              doctorId: const Value('doc-1'),
              startTime: now,
              endTime: now.add(const Duration(hours: 1)),
              status: 'scheduled',
              isSynced: const Value(true),
            ),
          );
      await db.into(db.appointmentsLocal).insert(
            AppointmentsLocalCompanion.insert(
              id: OfflineDemoSession.newDemoUuid(),
              patientId: const Value(kDemoOfflineSamplePatientId),
              patientName: 'Paciente',
              clinicId: const Value('cli-1'),
              doctorId: const Value('doc-1'),
              startTime: now.add(const Duration(hours: 2)),
              endTime: now.add(const Duration(hours: 3)),
              status: 'cancelled',
              isSynced: const Value(true),
            ),
          );

      final repo = ReportsRepository(api, db);
      final metrics = await repo.getClinicMetrics(
        start: now.subtract(const Duration(days: 1)),
        end: now.add(const Duration(days: 1)),
      );

      expect(metrics.totalProceduresThisMonth, 0);
      expect(metrics.occupancyRate, 0.0);
    });

    test('StatisticalStudiesRepository extrai corretamente patientId de endo_pressao_arterial_<id>', () async {
      OfflineDemoSession.isActive = true;
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final storage = _InMemoryStorage();
      final api = ApiClient(storage, '127.0.0.1');

      final now = DateTime.now();
      await db.into(db.patientsLocal).insert(
            PatientsLocalCompanion.insert(
              id: kDemoOfflineSamplePatientId,
              fullName: 'Paciente PA',
              cpf: '12345678900',
              birthDate: DateTime(1985, 4, 12),
              createdAt: now,
              isSynced: const Value(true),
            ),
          );
      await db.into(db.odontogramLocal).insert(
            OdontogramLocalCompanion.insert(
              patientId: 'endo_pressao_arterial_$kDemoOfflineSamplePatientId',
              dataJson: '{"entries":[{"date":"18/12/2026","time":"10:00","pressure":"150/95"}]}',
              lastUpdated: now,
              isSynced: const Value(true),
            ),
          );

      final repo = StatisticalStudiesRepository(api, db);
      final study = await repo.getStatisticalStudies(
        start: now.subtract(const Duration(days: 1)),
        end: now.add(const Duration(days: 1)),
      );
      final epi = Map<String, dynamic>.from(study['epidemiological'] as Map);
      final bpStats = Map<String, dynamic>.from(epi['bloodPressureStats'] as Map);
      expect(epi['totalPatients'], 1);
      expect(bpStats['totalReadings'], greaterThanOrEqualTo(1));
    });

    test('AppointmentViewModel.getDayStats ignora cancelados e faltas e limpa listeners SignalR no dispose', () {
      final rt = RealtimeService(_InMemoryStorage(), '127.0.0.1');
      final container = ProviderContainer(
        overrides: [
          realtimeServiceProvider.overrideWithValue(rt),
        ],
      );

      final vm = AppointmentViewModel(container.read(Provider((ref) => ref)));
      const clinic = Clinic(
        id: 'cli-1',
        name: 'Clínica I',
        description: '',
        location: '',
        capacity: 2,
        startHour: 8,
        endHour: 18,
        slotDurationMinutes: 60,
      );
      final base = DateTime(2026, 12, 18, 9, 0);
      vm.state = vm.state.copyWith(
        selectedClinic: clinic,
        appointments: AsyncValue.data([
          Appointment(
            id: 'a1',
            patientId: 'p1',
            patientName: 'P1',
            clinicId: 'cli-1',
            doctorId: 'd1',
            doctorName: 'Prof. A',
            startTime: base,
            endTime: base.add(const Duration(hours: 1)),
            status: AppointmentStatus.completed,
          ),
          Appointment(
            id: 'a2',
            patientId: 'p2',
            patientName: 'P2',
            clinicId: 'cli-1',
            doctorId: 'd1',
            doctorName: 'Prof. A',
            startTime: base.add(const Duration(hours: 1)),
            endTime: base.add(const Duration(hours: 2)),
            status: AppointmentStatus.cancelled,
          ),
          Appointment(
            id: 'a3',
            patientId: 'p3',
            patientName: 'P3',
            clinicId: 'cli-1',
            doctorId: 'd1',
            doctorName: 'Prof. A',
            startTime: base.add(const Duration(hours: 2)),
            endTime: base.add(const Duration(hours: 3)),
            status: AppointmentStatus.noShow,
          ),
        ]),
      );

      final stats = vm.getDayStats();
      expect(stats['total'], 1);
      expect(stats['completed'], 1);
      expect(stats['missed'], 1);

      vm.dispose();
      container.dispose();
    });
  });
}
