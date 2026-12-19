import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/core/utils/whatsapp_launcher.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/services/agenda_helpers.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/agenda/presentation/views/agenda_screen.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/prontuario/presentation/views/pending_approvals_screen.dart';
import 'package:promt/features/reports/data/repositories/reports_repository.dart';

class _FakeAuthViewModel extends AuthViewModel {
  _FakeAuthViewModel(super.ref, User user) {
    state = AuthState(user: user, isInitialized: true);
  }
}

const _testAdminUser = User(
  id: 'admin-test-1',
  name: 'Prof. Coordenador Teste',
  email: 'coord@ufma.br',
  role: UserRole.admin,
);

void main() {
  setUpAll(() async {
    await initializeDateFormatting('pt_BR');
  });

  group('WhatsAppLauncher', () {
    test('normalizes Brazilian phone numbers and builds valid wa.me URI', () {
      expect(WhatsAppLauncher.normalizeBrazilPhone('(11) 98765-4321'), '5511987654321');
      expect(WhatsAppLauncher.normalizeBrazilPhone('011987654321'), '5511987654321');
      expect(WhatsAppLauncher.normalizeBrazilPhone('+55 (21) 3344-5566'), '552133445566');
      expect(WhatsAppLauncher.normalizeBrazilPhone('12345'), isNull);
      expect(WhatsAppLauncher.normalizeBrazilPhone(null), isNull);

      final msg = WhatsAppLauncher.buildAppointmentReminderMessage(
        patientName: 'Maria Silva',
        startTime: DateTime(2026, 12, 18, 14, 30),
        clinicName: 'Clinica II',
        procedureName: 'Restauração',
        studentName: 'João Pedro',
      );
      expect(msg, contains('Olá, Maria!'));
      expect(msg, contains('Clinica II'));
      expect(msg, contains('18/12/2026 às 14:30'));
      expect(msg, contains('Restauração'));

      final uri = WhatsAppLauncher.buildWhatsAppUri(phone: '(11) 98765-4321', message: msg);
      expect(uri, isNotNull);
      expect(uri!.scheme, 'https');
      expect(uri.host, 'wa.me');
      expect(uri.path, '/5511987654321');
      expect(uri.queryParameters['text'], msg);
    });
  });

  group('PatientAbsenceSummary & ScheduleConflict helpers', () {
    Appointment makeAppt({
      required String id,
      required String patientId,
      required DateTime start,
      required AppointmentStatus status,
      String clinicId = 'c1',
      String clinicName = 'Clinica I',
      String? studentName,
      String? professorName,
    }) {
      return Appointment(
        id: id,
        patientId: patientId,
        patientName: 'Paciente $patientId',
        doctorId: 'd1',
        doctorName: studentName ?? 'Aluno',
        studentName: studentName,
        professorName: professorName,
        startTime: start,
        endTime: start.add(const Duration(hours: 1)),
        status: status,
        clinicId: clinicId,
        clinicName: clinicName,
      );
    }

    test('computes total, consecutive absences and alert levels accurately', () {
      final list = [
        // p1: 2 faltas seguidas -> critical
        makeAppt(id: '1', patientId: 'p1', start: DateTime(2026, 12, 10, 9), status: AppointmentStatus.noShow),
        makeAppt(id: '2', patientId: 'p1', start: DateTime(2026, 12, 5, 9), status: AppointmentStatus.missed),
        makeAppt(id: '3', patientId: 'p1', start: DateTime(2026, 12, 1, 9), status: AppointmentStatus.completed),
        // p2: 1 falta antiga seguida de atendimento concluído -> warning (1 total, 0 seguidas)
        makeAppt(id: '4', patientId: 'p2', start: DateTime(2026, 12, 11, 9), status: AppointmentStatus.completed),
        makeAppt(id: '5', patientId: 'p2', start: DateTime(2026, 12, 2, 9), status: AppointmentStatus.noShow),
      ];

      final map = computePatientAbsenceMap(list);
      expect(map['p1']!.totalAbsences, 2);
      expect(map['p1']!.consecutiveAbsences, 2);
      expect(map['p1']!.level, AbsenceAlertLevel.critical);

      expect(map['p2']!.totalAbsences, 1);
      expect(map['p2']!.consecutiveAbsences, 0);
      expect(map['p2']!.level, AbsenceAlertLevel.warning);
    });

    test('detects clinic capacity, patient, student, and cross-clinic professor conflicts', () {
      final slot = DateTime(2026, 12, 18, 10, 0);
      final existing = [
        makeAppt(
          id: 'a1',
          patientId: 'p1',
          start: slot,
          status: AppointmentStatus.scheduled,
          clinicId: 'c1',
          clinicName: 'Clinica I',
          studentName: 'Ana Costa',
          professorName: 'Prof. Carlos',
        ),
      ];

      // Mesmo horário, clínica com capacidade 2, mas mesmo aluno e mesmo paciente
      final conflictsSameClinic = detectScheduleConflicts(
        start: slot,
        end: slot.add(const Duration(hours: 1)),
        clinicId: 'c1',
        clinicName: 'Clinica I',
        clinicCapacity: 2,
        existingAppointments: existing,
        patientId: 'p1',
        studentName: 'Ana Costa',
        professorName: 'Prof. Carlos', // mesmo professor na MESMA clínica é permitido
      );
      expect(conflictsSameClinic.any((c) => c.type == ScheduleConflictType.clinicCapacity), isFalse);
      expect(conflictsSameClinic.any((c) => c.type == ScheduleConflictType.patient), isTrue);
      expect(conflictsSameClinic.any((c) => c.type == ScheduleConflictType.student), isTrue);
      expect(conflictsSameClinic.any((c) => c.type == ScheduleConflictType.professor), isFalse);

      // Mesmo professor em OUTRA clínica no mesmo horário -> conflito
      final conflictsOtherClinic = detectScheduleConflicts(
        start: slot,
        end: slot.add(const Duration(hours: 1)),
        clinicId: 'c2',
        clinicName: 'Clinica II',
        clinicCapacity: 1,
        existingAppointments: existing,
        patientId: 'p2',
        studentName: 'Outro Aluno',
        professorName: 'Prof. Carlos',
      );
      expect(conflictsOtherClinic.length, 1);
      expect(conflictsOtherClinic.first.type, ScheduleConflictType.professor);
    });
  });

  group('Academic Production local aggregation', () {
    test('ReportsRepository.getAcademicProduction aggregates students and professors locally', () async {
      OfflineDemoSession.isActive = true;
      addTearDown(() => OfflineDemoSession.isActive = false);

      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final now = DateTime.now();
      final demoPatientId = OfflineDemoSession.newDemoUuid();
      final demoApptId = OfflineDemoSession.newDemoUuid();
      final demoEvoId = OfflineDemoSession.newDemoUuid();
      await db.into(db.appointmentsLocal).insert(
            AppointmentsLocalCompanion.insert(
              id: demoApptId,
              patientId: Value(demoPatientId),
              patientName: 'Paciente Teste',
              doctorId: const Value('u1'),
              doctorName: const Value('Aluno A'),
              studentName: const Value('Aluno A'),
              professorName: const Value('Prof. B'),
              startTime: now,
              endTime: now.add(const Duration(hours: 1)),
              status: 'completed',
              procedureName: const Value('Restauração'),
              clinicId: const Value('c1'),
            ),
          );
      await db.into(db.evolutionsLocal).insert(
            EvolutionsLocalCompanion.insert(
              id: demoEvoId,
              patientId: demoPatientId,
              studentName: const Value('Aluno A'),
              professorName: const Value('Prof. B'),
              description: 'Procedimento concluído',
              isSignedByProfessor: const Value(true),
              createdAt: now,
              clinicName: const Value('Clinica I'),
            ),
          );

      final repo = ReportsRepository(ApiClient(StorageService(), '127.0.0.1'), db);
      final items = await repo.getAcademicProduction(
        start: now.subtract(const Duration(days: 1)),
        end: now.add(const Duration(days: 1)),
      );

      final student = items.firstWhere((i) => i.personName == 'Aluno A' && i.role == 'Aluno');
      final prof = items.firstWhere((i) => i.personName == 'Prof. B' && i.role == 'Professor');
      expect(student.completedAppointments, 1);
      expect(student.signedEvolutions, 1);
      expect(prof.completedAppointments, 1);
      expect(prof.signedEvolutions, 1);
    });
  });

  group('PendingApprovalsScreen & AgendaScreen UI', () {
    testWidgets('PendingApprovalsScreen displays pending evolutions and treatment plans', (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, _testAdminUser)),
            pendingApprovalsProvider.overrideWith(
              (ref) async => PendingApprovalsData(
                evolutions: [
                  PendingEvolutionItem(
                    id: 'evo-1',
                    patientId: 'p1',
                    patientName: 'Carlos Mendes',
                    studentName: 'Aluna Beatriz',
                    professorName: 'Prof. Ricardo',
                    clinicName: 'Clinica III',
                    description: 'Acesso endodôntico dente 26',
                    createdAt: DateTime(2026, 12, 13, 14, 0),
                  ),
                ],
                plans: [
                  PendingTreatmentPlanItem(
                    id: 'plan-1',
                    patientId: 'p1',
                    patientName: 'Carlos Mendes',
                    description: 'Plano Endodontia',
                    createdByName: 'Aluna Beatriz',
                    createdAt: DateTime(2026, 12, 13, 14, 0),
                    itemsCount: 1,
                    procedureSummaries: const ['Tratamento de Canal (Dente 26)'],
                  ),
                ],
              ),
            ),
          ],
          child: const MaterialApp(home: PendingApprovalsScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Pendências para Assinatura'), findsOneWidget);
      expect(find.text('Carlos Mendes'), findsOneWidget);
      expect(find.text('Assinar Evolução'), findsOneWidget);

      await tester.tap(find.text('Planos de Tratamento (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Aprovar Plano'), findsOneWidget);
      expect(find.text('Tratamento de Canal (Dente 26)'), findsOneWidget);
    });

    testWidgets('AgendaScreen renders Waiting Room banner, Dia/Semana toggle, AbsenceBadge and WhatsApp action',
        (tester) async {
      final now = DateTime.now();
      final clinic = Clinic(
        id: 'c1',
        name: 'Clinica I',
        description: '',
        location: 'Bloco A',
        capacity: 2,
        startHour: 8,
        endHour: 18,
      );
      final arrivedAppt = Appointment(
        id: 'appt-arrived',
        patientId: 'p-abs',
        patientName: 'Maria Chegou',
        doctorId: 'd1',
        doctorName: 'Aluno Teste',
        studentName: 'Aluno Teste',
        startTime: DateTime(now.year, now.month, now.day, 9, 0),
        endTime: DateTime(now.year, now.month, now.day, 10, 0),
        status: AppointmentStatus.arrived,
        clinicId: 'c1',
        clinicName: 'Clinica I',
        arrivalTime: now.subtract(const Duration(minutes: 8)),
      );
      final pastAbsence1 = Appointment(
        id: 'appt-miss-1',
        patientId: 'p-abs',
        patientName: 'Maria Chegou',
        doctorId: 'd1',
        doctorName: 'Aluno Teste',
        startTime: now.subtract(const Duration(days: 10)),
        endTime: now.subtract(const Duration(days: 10)).add(const Duration(hours: 1)),
        status: AppointmentStatus.noShow,
        clinicId: 'c1',
        clinicName: 'Clinica I',
      );
      final pastAbsence2 = Appointment(
        id: 'appt-miss-2',
        patientId: 'p-abs',
        patientName: 'Maria Chegou',
        doctorId: 'd1',
        doctorName: 'Aluno Teste',
        startTime: now.subtract(const Duration(days: 20)),
        endTime: now.subtract(const Duration(days: 20)).add(const Duration(hours: 1)),
        status: AppointmentStatus.missed,
        clinicId: 'c1',
        clinicName: 'Clinica I',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _FakeAuthViewModel(ref, _testAdminUser)),
            appointmentViewModelProvider.overrideWith(
              (ref) => _StaticAppointmentViewModel(
                ref,
                AppointmentState(
                  appointments: AsyncValue.data([arrivedAppt]),
                  selectedDate: now,
                  selectedClinic: clinic,
                  clinics: [clinic],
                ),
              ),
            ),
            allAppointmentsProvider.overrideWith(
              (ref) async => [arrivedAppt, pastAbsence1, pastAbsence2],
            ),
          ],
          child: const MaterialApp(home: AgendaScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Dia'), findsOneWidget);
      expect(find.text('Semana'), findsOneWidget);
      expect(find.textContaining('SALA DE ESPERA'), findsOneWidget);
      expect(find.text('2 faltas'), findsOneWidget);

      await tester.tap(find.text('MARIA CHEGOU'));
      await tester.pumpAndSettle();
      expect(find.text('Confirmar via WhatsApp'), findsOneWidget);
    });
  });
}

class _StaticAppointmentViewModel extends AppointmentViewModel {
  _StaticAppointmentViewModel(super.ref, AppointmentState initialState) {
    state = initialState;
  }

  @override
  Future<void> refresh() async {}
}
