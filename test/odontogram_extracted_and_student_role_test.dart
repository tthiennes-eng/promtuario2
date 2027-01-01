import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/repositories/i_appointment_repository.dart';
import 'package:promt/features/agenda/presentation/views/agenda_screen.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/auth/presentation/views/login_screen.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/patients/presentation/views/patient_list_screen.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';
import 'package:promt/features/prontuario/domain/entities/attachment.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/attachment_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/documents_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/views/certificate_screen.dart';
import 'package:promt/features/prontuario/presentation/views/exams_screen.dart';
import 'package:promt/features/prontuario/presentation/views/prescription_screen.dart';
import 'package:promt/features/prontuario/presentation/views/prontuario_screen.dart';
import 'package:promt/features/prontuario/presentation/views/tcle_screen.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinic_referral_dialog.dart';
import 'package:promt/features/prontuario/presentation/widgets/odontogram_widget.dart';

class _StaticAuthNotifier extends AuthViewModel {
  _StaticAuthNotifier(super.ref, User user) {
    state = AuthState(user: user, isInitialized: true);
  }
}

class _FakeProceduresRepository implements IProceduresRepository {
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

class _FakeSheetNotifier extends EndodontiaViewModel {
  _FakeSheetNotifier(super.ref, super.patientId, Map<String, dynamic>? initial) {
    state = AsyncValue.data(initial);
  }

  @override
  Future<void> load() async {}

  @override
  Future<void> save(Map<String, dynamic> data) async {
    state = AsyncValue.data(data);
  }
}

class _FakeOdontogramNotifier extends ProntuarioViewModel {
  final Odontogram _initial;

  _FakeOdontogramNotifier(super.ref, super.patientId, this._initial) {
    state = AsyncValue.data(_initial);
  }

  @override
  Future<void> refresh() async {
    state = AsyncValue.data(_initial);
  }
}

class _FakeAttachmentNotifier extends AttachmentViewModel {
  _FakeAttachmentNotifier(super.ref, super.patientId) {
    state = const AsyncValue.data(<Attachment>[]);
  }

  @override
  Future<void> refresh() async {
    state = const AsyncValue.data(<Attachment>[]);
  }
}

class _FakeDocumentsNotifier extends DocumentsViewModel {
  _FakeDocumentsNotifier(super.ref, super.patientId) {
    state = const AsyncValue.data(<dynamic>[]);
  }

  @override
  Future<void> refresh() async {
    state = const AsyncValue.data(<dynamic>[]);
  }
}

void main() {
  const studentUser = User(
    id: 'student-1',
    name: 'Aluno Teste',
    email: 'aluno@odontoclinica.edu.br',
    role: UserRole.aluno,
    isActive: true,
  );

  final samplePatient = Patient(
    id: 'pat-student-1',
    fullName: 'João Paciente',
    cpf: '123.456.789-00',
    birthDate: DateTime(1992, 4, 10),
    createdAt: DateTime(2026, 1, 1),
  );

  group('Odontograma — categoria Extraído', () {
    test('ConditionType.extracted serializes and parses by string and index 7', () {
      const tooth = ToothCondition(
        toothNumber: 36,
        surfaces: [ToothSurface.occlusal],
        condition: ConditionType.extracted,
        observation: 'Exodontia prévia',
      );

      final json = tooth.toJson();
      expect(json['condition'], 'extracted');
      expect(ToothCondition.fromJson(json).condition, ConditionType.extracted);

      final fromBackendInt = ToothCondition.fromJson({
        'ToothNumber': 36,
        'Surfaces': [2],
        'Condition': 7,
      });
      expect(fromBackendInt.condition, ConditionType.extracted);

      final fromBackendPascal = ToothCondition.fromJson({
        'ToothNumber': 36,
        'Surfaces': ['Occlusal'],
        'Condition': 'Extracted',
      });
      expect(fromBackendPascal.condition, ConditionType.extracted);
    });

    testWidgets('OdontogramWidget displays Extraído in the legend with specific color', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final odo = Odontogram(
        id: 'odo-1',
        patientId: 'pat-1',
        teeth: const [
          ToothCondition(
            toothNumber: 18,
            surfaces: [ToothSurface.occlusal],
            condition: ConditionType.extracted,
          ),
        ],
        updatedAt: DateTime(2026, 12, 17),
        updatedBy: 'user-1',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            prontuarioViewModelProvider('pat-1').overrideWith(
              (ref) => _FakeOdontogramNotifier(ref, 'pat-1', odo),
            ),
            endodontiaViewModelProvider('odontograma_dentes_pat-1').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'odontograma_dentes_pat-1', null),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: OdontogramWidget(patientId: 'pat-1')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Extraído'), findsOneWidget);
      expect(find.text('Ausente'), findsOneWidget);
    });

    testWidgets('Botão SALVAR ALTERAÇÃO permanece visível e bem posicionado ao selecionar Endodontia', (tester) async {
      tester.view.physicalSize = const Size(900, 620);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final odo = Odontogram(
        id: 'odo-2',
        patientId: 'pat-2',
        teeth: const [],
        updatedAt: DateTime(2026, 12, 21),
        updatedBy: 'user-1',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            prontuarioViewModelProvider('pat-2').overrideWith(
              (ref) => _FakeOdontogramNotifier(ref, 'pat-2', odo),
            ),
            endodontiaViewModelProvider('odontograma_dentes_pat-2').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'odontograma_dentes_pat-2', null),
            ),
          ],
          child: const MaterialApp(
            home: Scaffold(body: OdontogramWidget(patientId: 'pat-2')),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Abre o editor da face tocando na área desenhada do primeiro dente
      await tester.tap(
        find.byWidgetPredicate((w) => w is CustomPaint && w.painter is ToothPainter).first,
      );
      await tester.pumpAndSettle();

      expect(find.text('SALVAR ALTERAÇÃO'), findsOneWidget);

      // Seleciona condição clínica "Endodontia" (exibe checkbox do plano de tratamento)
      await tester.tap(find.byType(DropdownButtonFormField<ConditionType>));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Endodontia').last);
      await tester.pumpAndSettle();

      expect(find.text('Incluir automaticamente no Plano de Tratamento'), findsOneWidget);

      final saveButton = find.widgetWithText(FilledButton, 'SALVAR ALTERAÇÃO');
      expect(saveButton, findsOneWidget);
      final saveRect = tester.getRect(saveButton);
      expect(saveRect.top, greaterThanOrEqualTo(0));
      expect(saveRect.bottom, lessThanOrEqualTo(620));
      expect(saveRect.height, greaterThanOrEqualTo(44));
    });
  });

  group('Perfil Aluno — permissões e login Demo Offline', () {
    test('UserRole helpers allow Student full prontuario editing while keeping patient/agenda management restricted', () {
      expect(UserRole.aluno.isStudent, isTrue);
      expect(UserRole.aluno.canManagePatients, isFalse);
      expect(UserRole.aluno.canManageAgenda, isFalse);
      expect(UserRole.aluno.canStartFinishAppointment, isTrue);
      expect(UserRole.aluno.canEditClinicalSheets, isTrue);
      expect(UserRole.aluno.canManageProntuarioDocuments, isTrue);
      expect(UserRole.aluno.canIssueClinicalDocuments, isTrue);
      expect(UserRole.aluno.canExportProntuario, isFalse);

      for (final role in [
        UserRole.admin,
        UserRole.coordenador,
        UserRole.professor,
        UserRole.recepcionista,
        UserRole.secretaria,
      ]) {
        expect(role.isStudent, isFalse);
        expect(role.canManagePatients, isTrue);
        expect(role.canManageAgenda, isTrue);
        expect(role.canManageProntuarioDocuments, isTrue);
      }

      expect(UserRole.recepcionista.canIssueClinicalDocuments, isFalse);
      expect(UserRole.secretaria.canIssueClinicalDocuments, isFalse);
      expect(UserRole.recepcionista.canEditClinicalSheets, isFalse);
      expect(UserRole.secretaria.canEditClinicalSheets, isFalse);
    });

    test('OfflineDemoSeeder seeds sample patient for Student role and cleans up completely', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() async {
        OfflineDemoSession.isActive = false;
        await db.close();
      });

      await OfflineDemoSeeder.seed(db, forRole: UserRole.aluno);
      final patients = await db.select(db.patientsLocal).get();
      expect(patients.any((p) => p.id == kDemoOfflineSamplePatientId), isTrue);

      await OfflineDemoSeeder.cleanup(db);
      final afterCleanup = await db.select(db.patientsLocal).get();
      expect(afterCleanup, isEmpty);
    });

    testWidgets('LoginScreen displays Demo Student button', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        const ProviderScope(
          child: MaterialApp(home: LoginScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Entrar em Modo Demo (Offline)'), findsOneWidget);
      expect(find.text('Entrar como Aluno (Demo Offline)'), findsOneWidget);
    });

    testWidgets('ProntuarioScreen hides patient edit actions and enables full document/clinical editing for Student', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            endodontiaViewModelProvider('anamnese_${samplePatient.id}').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'anamnese_${samplePatient.id}', null),
            ),
            endodontiaViewModelProvider('odontopediatria_${samplePatient.id}').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'odontopediatria_${samplePatient.id}', null),
            ),
            prontuarioSummaryProvider(samplePatient.id).overrideWith(
              (ref) async => const <String, dynamic>{},
            ),
            allAppointmentsProvider.overrideWith((ref) async => const <Appointment>[]),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepository()),
          ],
          child: MaterialApp(home: ProntuarioScreen(patient: samplePatient)),
        ),
      );
      await tester.pumpAndSettle();

      // Edição de dados cadastrais continua oculta para Aluno
      expect(find.byTooltip('Editar Dados Cadastrais'), findsNothing);
      expect(find.text('Editar'), findsNothing);

      // Seção de documentos, exames, receitas, atestados, TCLE e encaminhamentos liberada para Aluno
      expect(find.text('DOCUMENTOS, EXAMES E CONSENTIMENTO'), findsOneWidget);
      expect(find.text('DOCUMENTOS, EXAMES E CONSENTIMENTO (SOMENTE LEITURA)'), findsNothing);
      expect(find.text('Emitir Receita'), findsOneWidget);
      expect(find.text('Emitir Atestado'), findsOneWidget);
      expect(find.text('Encaminhar Clínica'), findsOneWidget);
      expect(find.text('Somente leitura'), findsNothing);
    });

    testWidgets('TcleScreen is editable for Student', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            endodontiaViewModelProvider('tcle_${samplePatient.id}').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'tcle_${samplePatient.id}', {
                'accepted': true,
                'acceptedAt': '17/12/2026 10:00',
                'termText': 'Termo de teste assinado.',
              }),
            ),
          ],
          child: MaterialApp(
            home: TcleScreen(
              patientId: samplePatient.id,
              patientName: samplePatient.fullName,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Modo somente leitura'), findsNothing);
      expect(find.text('Registrar Consentimento (TCLE)'), findsOneWidget);
      expect(find.text('Limpar'), findsOneWidget);

      final textField = tester.widget<TextField>(find.byType(TextField).first);
      expect(textField.readOnly, isFalse);

      final checkbox = tester.widget<CheckboxListTile>(find.byType(CheckboxListTile));
      expect(checkbox.onChanged, isNotNull);
    });

    testWidgets('ExamsScreen shows upload FAB without read-only banner for Student', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            attachmentViewModelProvider(samplePatient.id).overrideWith(
              (ref) => _FakeAttachmentNotifier(ref, samplePatient.id),
            ),
          ],
          child: MaterialApp(
            home: ExamsScreen(
              patientId: samplePatient.id,
              patientName: samplePatient.fullName,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('Modo somente leitura'), findsNothing);
      expect(find.text('Anexar Exame / Arquivo'), findsOneWidget);
    });

    testWidgets('PrescriptionScreen and CertificateScreen allow Student to emit documents', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            documentsViewModelProvider(samplePatient.id).overrideWith(
              (ref) => _FakeDocumentsNotifier(ref, samplePatient.id),
            ),
            endodontiaViewModelProvider('anamnese_${samplePatient.id}').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'anamnese_${samplePatient.id}', null),
            ),
            endodontiaViewModelProvider('odontopediatria_${samplePatient.id}').overrideWith(
              (ref) => _FakeSheetNotifier(ref, 'odontopediatria_${samplePatient.id}', null),
            ),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepository()),
          ],
          child: MaterialApp(
            home: PrescriptionScreen(
              patientId: samplePatient.id,
              patientName: samplePatient.fullName,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('podem emitir receitas'), findsNothing);
      expect(find.text('Adicionar Item'), findsOneWidget);
      expect(find.text('Protocolos Rápidos'), findsOneWidget);

      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            databaseProvider.overrideWithValue(db),
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            documentsViewModelProvider(samplePatient.id).overrideWith(
              (ref) => _FakeDocumentsNotifier(ref, samplePatient.id),
            ),
          ],
          child: MaterialApp(
            home: CertificateScreen(
              patientId: samplePatient.id,
              patientName: samplePatient.fullName,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.textContaining('podem emitir atestados'), findsNothing);
      expect(find.text('Texto do Atestado'), findsOneWidget);
    });

    testWidgets('ClinicReferralDialog opens editable referral form for Student', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepository()),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => Consumer(
                  builder: (context, ref, _) => ElevatedButton(
                    onPressed: () => showClinicReferralDialog(
                      context: context,
                      ref: ref,
                      patient: samplePatient,
                    ),
                    child: const Text('Abrir Encaminhamento'),
                  ),
                ),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Abrir Encaminhamento'));
      await tester.pumpAndSettle();

      expect(find.text('Encaminhar entre Clínicas'), findsOneWidget);
      expect(find.text('Clínica de Origem (opcional)'), findsOneWidget);
    });

    testWidgets('PatientListScreen hides ADMITIR PACIENTE FAB for Student', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => db.close());

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            patientListWithHistoryProvider.overrideWithValue(
              PatientListState(
                patients: AsyncValue.data([samplePatient]),
                allHistory: const AsyncValue.data(<Appointment>[]),
              ),
            ),
          ],
          child: const MaterialApp(home: PatientListScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('João Paciente'), findsOneWidget);
      expect(find.text('ADMITIR PACIENTE'), findsNothing);
    });

    testWidgets('AgendaScreen for Student is read-only except starting and finishing appointments', (tester) async {
      await initializeDateFormatting('pt_BR', null);
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final now = DateTime.now();
      final arrivedStart = DateTime(now.year, now.month, now.day, 9, 0);
      final unassignedStart = DateTime(now.year, now.month, now.day, 9, 30);
      final inProgressStart = DateTime(now.year, now.month, now.day, 10, 0);
      final repo = _FakeAppointmentRepository([
        Appointment(
          id: 'appt-arrived',
          patientId: samplePatient.id,
          patientName: 'Paciente Aguardando',
          doctorId: 'prof-1',
          doctorName: 'Prof. Ana',
          studentId: studentUser.id,
          studentName: studentUser.name,
          clinicId: 'clinic-1',
          clinicName: 'Clínica I',
          startTime: arrivedStart,
          endTime: arrivedStart.add(const Duration(hours: 1)),
          status: AppointmentStatus.arrived,
          arrivalTime: arrivedStart,
        ),
        Appointment(
          id: 'appt-unassigned',
          patientId: samplePatient.id,
          patientName: 'Paciente Sem Aluno',
          doctorId: 'prof-1',
          doctorName: 'Prof. Ana',
          clinicId: 'clinic-1',
          clinicName: 'Clínica I',
          startTime: unassignedStart,
          endTime: unassignedStart.add(const Duration(hours: 1)),
          status: AppointmentStatus.arrived,
          arrivalTime: unassignedStart,
        ),
        Appointment(
          id: 'appt-inprogress',
          patientId: samplePatient.id,
          patientName: 'Paciente Em Cadeira',
          doctorId: 'prof-1',
          doctorName: 'Prof. Ana',
          studentId: studentUser.id,
          studentName: studentUser.name,
          clinicId: 'clinic-1',
          clinicName: 'Clínica I',
          startTime: inProgressStart,
          endTime: inProgressStart.add(const Duration(hours: 1)),
          status: AppointmentStatus.inProgress,
          arrivalTime: inProgressStart,
          actualStartTime: inProgressStart,
        ),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            appointmentRepositoryProvider.overrideWithValue(repo),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepository()),
            realtimeServiceProvider.overrideWithValue(_FakeRealtimeService()),
            allAppointmentsProvider.overrideWith((ref) async => repo.store),
          ],
          child: const MaterialApp(home: AgendaScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Sem botão de criar agendamento, mas com aviso do modo aluno, Iniciar (próprio) e Assumir (sem aluno)
      expect(find.text('NOVO AGENDAMENTO'), findsNothing);
      expect(find.textContaining('Modo Aluno: agenda somente leitura'), findsOneWidget);
      expect(find.text('Iniciar'), findsOneWidget);
      expect(find.text('Assumir'), findsOneWidget);

      // Abre detalhes do paciente aguardando (vinculado ao aluno) -> pode Iniciar Atendimento e Abrir Prontuário, mas NÃO reagendar/falta/cancelar
      await tester.tap(find.text('PACIENTE AGUARDANDO'));
      await tester.pumpAndSettle();

      expect(find.text('Abrir Prontuário'), findsOneWidget);
      expect(find.text('Iniciar Atendimento'), findsOneWidget);
      expect(find.text('Reagendar'), findsNothing);
      expect(find.text('Falta'), findsNothing);
      expect(find.text('Cancelar'), findsNothing);
      expect(find.text('Confirmar via WhatsApp'), findsNothing);

      // Clica em Iniciar Atendimento e verifica chamada ao repositório
      await tester.tap(find.text('Iniciar Atendimento'));
      await tester.pumpAndSettle();
      expect(repo.startedIds, contains('appt-arrived'));

      // Abre detalhes do paciente sem aluno -> vê Assumir Atendimento (e não Iniciar Atendimento ainda)
      await tester.tap(find.text('PACIENTE SEM ALUNO'));
      await tester.pumpAndSettle();
      expect(find.text('Assumir Atendimento'), findsOneWidget);
      await tester.tap(find.text('Assumir Atendimento'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Confirmar'));
      await tester.pumpAndSettle();
      expect(repo.claimedIds, contains('appt-unassigned'));

      // Abre detalhes do paciente em andamento -> pode Finalizar Atendimento, mas NÃO falta/cancelar
      await tester.tap(find.text('PACIENTE EM CADEIRA'));
      await tester.pumpAndSettle();

      expect(find.text('Abrir Prontuário'), findsOneWidget);
      expect(find.text('Finalizar Atendimento'), findsOneWidget);
      expect(find.text('Falta'), findsNothing);
      expect(find.text('Cancelar'), findsNothing);

      await tester.tap(find.text('Finalizar Atendimento'));
      await tester.pumpAndSettle();
      expect(repo.finishedIds, contains('appt-inprogress'));
    });
  });
}

class _FakeRealtimeService implements RealtimeService {
  @override
  void on(String eventName, void Function(List<Object?>?) handler) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeAppointmentRepository implements IAppointmentRepository {
  final List<Appointment> store;
  final List<String> startedIds = [];
  final List<String> finishedIds = [];
  final List<String> claimedIds = [];

  _FakeAppointmentRepository(this.store);

  @override
  Future<List<Appointment>> getAppointments({
    required DateTime start,
    required DateTime end,
    String? clinicId,
    bool throwOnRemoteError = false,
  }) async {
    return store.where((a) {
      if (clinicId != null && a.clinicId != clinicId) return false;
      return !a.startTime.isBefore(start) && !a.startTime.isAfter(end);
    }).toList();
  }

  @override
  Future<void> registerStart(String id) async {
    startedIds.add(id);
    for (int i = 0; i < store.length; i++) {
      if (store[i].id == id) {
        store[i] = store[i].copyWith(status: AppointmentStatus.inProgress);
      }
    }
  }

  @override
  Future<void> registerFinish(String id) async {
    finishedIds.add(id);
    for (int i = 0; i < store.length; i++) {
      if (store[i].id == id) {
        store[i] = store[i].copyWith(status: AppointmentStatus.completed);
      }
    }
  }

  @override
  Future<void> claimAppointment(
    String id, {
    String? studentId,
    String? studentName,
    bool startImmediately = false,
  }) async {
    claimedIds.add(id);
    for (int i = 0; i < store.length; i++) {
      if (store[i].id == id) {
        store[i] = store[i].copyWith(
          studentId: studentId,
          studentName: studentName,
          status: startImmediately ? AppointmentStatus.inProgress : store[i].status,
        );
      }
    }
  }

  @override
  Future<void> syncAppointments() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}
