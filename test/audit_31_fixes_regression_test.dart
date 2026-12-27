import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/features/audit/domain/entities/audit_log.dart';
import 'package:promt/features/audit/domain/repositories/i_audit_repository.dart';
import 'package:promt/features/audit/presentation/viewmodels/audit_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/reports/domain/entities/report_data.dart';
import 'package:promt/features/reports/domain/repositories/i_reports_repository.dart';
import 'package:promt/features/reports/presentation/views/reports_screen.dart';

class _FakeProceduresRepo implements IProceduresRepository {
  @override
  Future<List<Clinic>> getClinics({bool onlyActive = false, bool throwOnRemoteError = false}) async => const [];

  @override
  Future<void> saveClinic(Clinic clinic) async {}

  @override
  Future<void> syncClinics() async {}

  @override
  Future<List<Procedure>> getProceduresByClinic(String clinicId) async => const [];

  @override
  Future<List<Procedure>> getAllProcedures() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StaticAuthNotifier extends AuthViewModel {
  _StaticAuthNotifier(super.ref, User user) {
    state = AuthState(user: user, isInitialized: true);
  }
}

class _FakeReportsRepository implements IReportsRepository {
  bool metricsCalled = false;
  bool academicCalled = false;

  @override
  Future<ClinicPerformanceMetrics> getClinicMetrics({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    metricsCalled = true;
    return const ClinicPerformanceMetrics(
      totalProceduresThisMonth: 42,
      occupancyRate: 78.5,
      absenceRate: 12.0,
      specialtyProduction: [
        SpecialtyProduction(
          specialty: 'Clínica I',
          appointmentCount: 25,
          efficiencyRate: 88.0,
        ),
      ],
    );
  }

  @override
  Future<List<AcademicProductionItem>> getAcademicProduction({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async {
    academicCalled = true;
    return const [
      AcademicProductionItem(
        personName: 'Aluno Teste',
        role: 'Aluno',
        totalAppointments: 14,
        completedAppointments: 12,
        signedEvolutions: 10,
        pendingEvolutions: 2,
        completedProcedures: 9,
      ),
    ];
  }

  @override
  Future<List<SpecialtyProduction>> getProductionBySpecialty({
    required DateTime start,
    required DateTime end,
    String? clinicId,
  }) async =>
      const [];
}

class _FailingPage2AuditRepository implements IAuditRepository {
  @override
  Future<AuditLogsPage> getLogsPage({
    String? userId,
    String? action,
    String? resourceId,
    int page = 1,
    int pageSize = 50,
  }) async {
    if (page == 1) {
      return AuditLogsPage(
        items: [
          AuditLog(
            id: 'log-1',
            usuarioId: 'admin-1',
            acao: 'GET /api/patients',
            detalhes: '{"StatusCode":200}',
            ipAddress: '127.0.0.1',
            dataHora: DateTime(2026, 5, 1, 10, 0),
          ),
        ],
        total: 100,
        page: 1,
        pageSize: pageSize,
      );
    }
    throw Exception('Falha de rede na página 2');
  }

  @override
  Future<List<AuditLog>> getLogs({
    String? userId,
    String? action,
  }) async =>
      (await getLogsPage(userId: userId, action: action)).items;

  @override
  Future<void> registerAccess(String resourceId, String action) async {}

  @override
  Future<bool> syncPendingAccess(
    String resourceId,
    String action, {
    DateTime? occurredAt,
  }) async =>
      true;
}

void main() {
  group('Correções da auditoria — Datas, OfflinePolicy, Odontograma, Auditoria e Relatórios', () {
    test('SafeDateParser.parseDateOnly preserva data civil exata sem recuar 1 dia por fuso UTC', () {
      final parsedIso = SafeDateParser.parseDateOnly('1990-05-15T00:00:00Z');
      expect(parsedIso.year, 1990);
      expect(parsedIso.month, 5);
      expect(parsedIso.day, 15);
      expect(parsedIso.isUtc, isFalse);

      final parsedDateOnly = SafeDateParser.parseDateOnly('1900-01-01');
      expect(parsedDateOnly.year, 1900);
      expect(parsedDateOnly.month, 1);
      expect(parsedDateOnly.day, 1);

      final p = Patient.fromJson({
        'id': 'p-tz',
        'fullName': 'Paciente Fuso',
        'cpf': '123.456.789-00',
        'birthDate': '1990-05-15T00:00:00Z',
        'gender': 'Feminino',
        'createdAt': '2026-01-01T12:00:00Z',
      });
      expect(p.birthDate, DateTime(1990, 5, 15));
      expect(p.isPiiRedacted, isFalse);

      final redacted = Patient.fromJson({
        'id': 'p-red',
        'fullName': 'Sem Vínculo',
        'cpf': '',
        'birthDate': '1900-01-01T00:00:00Z',
        'gender': null,
        'createdAt': '2026-01-01T12:00:00Z',
      });
      expect(redacted.isPiiRedacted, isTrue);
    });

    test('OfflinePolicy.isConnectivityError não mascara badCertificate ou cancel como erro de conexão', () {
      final req = RequestOptions(path: '/patients');
      final badCert = DioException(requestOptions: req, type: DioExceptionType.badCertificate);
      final cancel = DioException(requestOptions: req, type: DioExceptionType.cancel);
      final connErr = DioException(requestOptions: req, type: DioExceptionType.connectionError);
      final timeout = DioException(requestOptions: req, type: DioExceptionType.connectionTimeout);

      expect(OfflinePolicy.isConnectivityError(badCert), isFalse);
      expect(OfflinePolicy.isConnectivityError(cancel), isFalse);
      expect(OfflinePolicy.isConnectivityError(connErr), isTrue);
      expect(OfflinePolicy.isConnectivityError(timeout), isTrue);
    });

    test('ToothSurface trata palatal e lingual como equivalentes simetricamente', () {
      expect(surfacesEquivalent(ToothSurface.palatal, ToothSurface.lingual), isTrue);
      expect(surfacesEquivalent(ToothSurface.lingual, ToothSurface.palatal), isTrue);
      expect(surfacesEquivalent(ToothSurface.palatal, ToothSurface.palatal), isTrue);
      expect(surfacesEquivalent(ToothSurface.mesial, ToothSurface.distal), isFalse);
    });

    test('AuditViewModel.loadMore propaga erro de paginação em vez de engolir silenciosamente', () async {
      const adminUser = User(
        id: 'admin-1',
        name: 'Admin',
        email: 'admin@ufma.br',
        role: UserRole.admin,
        isActive: true,
      );
      final container = ProviderContainer(
        overrides: [
          authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, adminUser)),
          auditRepositoryProvider.overrideWithValue(_FailingPage2AuditRepository()),
        ],
      );
      addTearDown(container.dispose);

      // Aguarda _init() carregar página 1
      final notifier = container.read(auditViewModelProvider.notifier);
      await notifier.refresh();
      expect(container.read(auditViewModelProvider).valueOrNull?.length, 1);
      expect(notifier.hasMore, isTrue);

      await expectLater(notifier.loadMore(), throwsException);
      expect(notifier.isLoadingMore, isFalse);
    });

    testWidgets('ReportsScreen para Professor carrega Produção Acadêmica sem chamar /metrics e sem overflow em 360px',
        (tester) async {
      tester.view.physicalSize = const Size(360, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const professorUser = User(
        id: 'prof-1',
        name: 'Prof. Teste',
        email: 'prof@ufma.br',
        role: UserRole.professor,
        isActive: true,
      );
      final fakeRepo = _FakeReportsRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, professorUser)),
            reportsRepositoryProvider.overrideWithValue(fakeRepo),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepo()),
          ],
          child: const MaterialApp(home: ReportsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(fakeRepo.academicCalled, isTrue);
      expect(fakeRepo.metricsCalled, isFalse);
      expect(find.text('Aluno Teste'), findsOneWidget);
    });
  });
}
