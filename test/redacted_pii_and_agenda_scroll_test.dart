import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/network/realtime_service.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/agenda/domain/repositories/i_appointment_repository.dart';
import 'package:promt/features/agenda/domain/repositories/i_wait_list_repository.dart';
import 'package:promt/features/agenda/presentation/views/agenda_screen.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/patients/presentation/views/patient_list_screen.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';

class _FakeWaitListRepository implements IWaitListRepository {
  final List<WaitListEntry> entries;
  _FakeWaitListRepository(this.entries);

  @override
  Future<List<WaitListEntry>> getWaitListByClinic(String clinicId) async =>
      entries.where((e) => e.clinicId == clinicId).toList();

  @override
  Future<List<WaitListEntry>> getAllActiveWaitList() async => entries;

  @override
  Future<void> addToWaitList(WaitListEntry entry) async {}

  @override
  Future<void> resolveEntry(String entryId) async {}

  @override
  Future<void> syncWaitList() async {}

  @override
  Future<List<WaitListSuggestion>> getSuggestions(
    String clinicId, {
    String? procedureName,
    String? excludePatientId,
    int limit = 5,
  }) async =>
      const [];
}

class _StaticAuthNotifier extends AuthViewModel {
  _StaticAuthNotifier(super.ref, User user) {
    state = AuthState(user: user, isInitialized: true);
  }
}

class _FakeProceduresRepository implements IProceduresRepository {
  @override
  Future<List<Clinic>> getClinics({bool onlyActive = false, bool throwOnRemoteError = false}) async => const [
        Clinic(
          id: 'clinic-1',
          name: 'Clínica I',
          location: 'Bloco A',
          startHour: 8,
          endHour: 18,
          capacity: 4,
          isActive: true,
        ),
      ];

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

class _FakeRealtimeService implements RealtimeService {
  @override
  void on(String eventName, void Function(List<Object?>?) handler) {}

  @override
  void off(String eventName, [void Function(List<Object?>?)? handler]) {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeAppointmentRepository implements IAppointmentRepository {
  final List<Appointment> store;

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
  Future<void> syncAppointments() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  const studentUser = User(
    id: 'student-1',
    name: 'Aluno Teste',
    email: 'aluno@odontoclinica.edu.br',
    role: UserRole.aluno,
    isActive: true,
  );

  group('Proteção LGPD — Patient.isPiiRedacted e PatientListScreen', () {
    test('detecta projeção omitida para aluno sem vínculo independente do fuso horário', () {
      final redactedUtc = Patient(
        id: 'p-redacted-utc',
        fullName: 'Maria Sem Vínculo',
        cpf: '',
        birthDate: DateTime.utc(1900, 1, 1),
        gender: null,
        createdAt: DateTime(2026, 1, 1),
      );
      expect(redactedUtc.isPiiRedacted, isTrue);

      final redactedParsed = Patient.fromJson({
        'id': 'p-redacted-json',
        'fullName': 'Carlos Sem Vínculo',
        'cpf': '',
        'birthDate': '1900-01-01T00:00:00Z',
        'gender': null,
        'createdAt': '2026-01-01T00:00:00Z',
      });
      expect(redactedParsed.isPiiRedacted, isTrue);

      final redactedLocalPlaceholder = Patient(
        id: 'p-redacted-local',
        fullName: 'Ana Sem Vínculo',
        cpf: '   ',
        birthDate: SafeDateParser.parse('1900-01-01T00:00:00Z'),
        gender: '',
        createdAt: DateTime(2026, 1, 1),
      );
      expect(redactedLocalPlaceholder.isPiiRedacted, isTrue);

      final normalPatient = Patient(
        id: 'p-normal',
        fullName: 'João Normal',
        cpf: '123.456.789-00',
        birthDate: DateTime(1990, 5, 10),
        gender: 'Masculino',
        createdAt: DateTime(2026, 1, 1),
      );
      expect(normalPatient.isPiiRedacted, isFalse);
    });

    testWidgets('PatientListScreen exibe aviso de dados protegidos em vez de 126 anos e N/I', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(() => db.close());

      final redactedPatient = Patient.fromJson({
        'id': 'p-unlinked',
        'fullName': 'Paciente Sem Vínculo',
        'cpf': '',
        'birthDate': '1900-01-01T00:00:00Z',
        'gender': null,
        'createdAt': '2026-01-01T00:00:00Z',
      });

      final linkedPatient = Patient(
        id: 'p-linked',
        fullName: 'Paciente Vinculado',
        cpf: '111.222.333-44',
        birthDate: DateTime(1996, 3, 15),
        gender: 'Feminino',
        createdAt: DateTime(2026, 1, 1),
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            databaseProvider.overrideWithValue(db),
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            patientListWithHistoryProvider.overrideWithValue(
              PatientListState(
                patients: AsyncValue.data([redactedPatient, linkedPatient]),
                allHistory: const AsyncValue.data(<Appointment>[]),
              ),
            ),
          ],
          child: const MaterialApp(home: PatientListScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Paciente Sem Vínculo'), findsOneWidget);
      expect(find.text('Dados pessoais protegidos (sem vínculo clínico)'), findsOneWidget);
      expect(find.textContaining('126 anos'), findsNothing);
      expect(find.textContaining('N/I'), findsNothing);

      expect(find.text('Paciente Vinculado'), findsOneWidget);
      expect(find.textContaining('CPF: 111.222.333-44'), findsOneWidget);
      expect(find.textContaining('Feminino'), findsOneWidget);
    });
  });

  group('AgendaScreen — rolagem integrada da tela inteira no celular', () {
    testWidgets('arrastar a partir da parte superior rola a tela inteira nos modos Dia, Semana e Ordem de Cadastro',
        (tester) async {
      await initializeDateFormatting('pt_BR', null);
      tester.view.physicalSize = const Size(390, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final now = DateTime.now();
      final appointments = List.generate(12, (i) {
        final start = DateTime(now.year, now.month, now.day, 8 + (i ~/ 2), (i % 2) * 30);
        return Appointment(
          id: 'appt-$i',
          patientId: 'pat-$i',
          patientName: 'Paciente Agenda $i',
          doctorId: 'prof-1',
          doctorName: 'Prof. Ana',
          clinicId: 'clinic-1',
          clinicName: 'Clínica I',
          startTime: start,
          endTime: start.add(const Duration(minutes: 30)),
          status: i == 0 ? AppointmentStatus.arrived : AppointmentStatus.scheduled,
          arrivalTime: i == 0 ? start : null,
        );
      });

      final waitListEntries = List.generate(12, (i) {
        return WaitListEntry(
          id: 'wl-$i',
          patientId: 'pat-$i',
          patientName: 'Paciente Fila $i',
          clinicId: 'clinic-1',
          clinicName: 'Clínica I',
          priority: i == 0 ? 'Urgente' : 'Normal',
          specialty: 'Clínica Geral',
          createdAt: DateTime(2026, 1, 1).add(Duration(hours: i)),
          queueNumber: i + 1,
          queuePosition: i + 1,
          patientsAhead: i,
        );
      });

      final repo = _FakeAppointmentRepository(appointments);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _StaticAuthNotifier(ref, studentUser)),
            appointmentRepositoryProvider.overrideWithValue(repo),
            waitListRepositoryProvider.overrideWithValue(_FakeWaitListRepository(waitListEntries)),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepository()),
            realtimeServiceProvider.overrideWithValue(_FakeRealtimeService()),
            allAppointmentsProvider.overrideWith((ref) async => repo.store),
          ],
          child: const MaterialApp(home: AgendaScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // A tela inteira usa um único CustomScrollView
      expect(find.byType(CustomScrollView), findsOneWidget);

      // Posição inicial do banner de Modo Aluno no topo
      final bannerFinder = find.textContaining('Modo Aluno: agenda somente leitura');
      expect(bannerFinder, findsOneWidget);
      final initialBannerTop = tester.getTopLeft(bannerFinder).dy;

      // Arrasta para cima a partir da parte superior (banner/resumo) — antes não rolava
      await tester.drag(bannerFinder, const Offset(0, -350));
      await tester.pumpAndSettle();

      // O scroll controller do CustomScrollView avançou e o topo subiu junto
      final scrollable = tester.widget<CustomScrollView>(find.byType(CustomScrollView));
      expect(scrollable.controller!.offset, greaterThan(100));
      if (bannerFinder.evaluate().isNotEmpty) {
        expect(tester.getTopLeft(bannerFinder).dy, lessThan(initialBannerTop));
      }

      // Volta ao topo e verifica modo Semana (sem erros de layout/unbounded height)
      scrollable.controller!.jumpTo(0);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Semana'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.drag(bannerFinder, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(scrollable.controller!.offset, greaterThan(100));

      // Volta ao topo e verifica modo Lista de Espera (visível em modo leitura para Aluno)
      scrollable.controller!.jumpTo(0);
      await tester.pumpAndSettle();

      await tester.tap(find.text('Lista de Espera'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      await tester.drag(bannerFinder, const Offset(0, -300));
      await tester.pumpAndSettle();
      expect(scrollable.controller!.offset, greaterThan(100));
      expect(find.text('Senha #001'), findsNothing);
      expect(find.textContaining('Aguardando desde:'), findsWidgets);
      expect(find.text('Posição 1º • Próximo a ser chamado'), findsOneWidget);
    });
  });
}
