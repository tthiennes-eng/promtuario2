import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/router/app_router.dart';
import 'package:promt/features/academic/data/repositories/academic_repository.dart';
import 'package:promt/features/academic/domain/entities/academic_models.dart';
import 'package:promt/features/academic/presentation/viewmodels/academic_viewmodel.dart';
import 'package:promt/features/academic/presentation/views/academic_management_screen.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/auth/data/models/user_model.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/domain/repositories/i_auth_repository.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/auth/presentation/views/change_password_screen.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';
import 'package:intl/intl.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/presentation/views/add_appointment_screen.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/agenda/data/repositories/wait_list_repository.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';
import 'package:promt/features/prontuario/presentation/views/pending_approvals_screen.dart';
import 'package:promt/features/prontuario/presentation/views/prontuario_screen.dart';
import 'package:promt/features/notifications/domain/entities/notification_item.dart';
import 'package:promt/features/notifications/domain/repositories/i_notification_repository.dart';
import 'package:promt/features/notifications/presentation/viewmodels/notification_viewmodel.dart';
import 'package:promt/features/notifications/presentation/views/notification_list_screen.dart';
import 'package:promt/features/users/domain/repositories/i_user_management_repository.dart';
import 'package:promt/features/users/presentation/viewmodels/user_management_viewmodel.dart';
import 'package:promt/features/users/presentation/views/user_list_screen.dart';

class _TestAuthRepository implements IAuthRepository {
  User currentUser;
  String? lastCurrentPassword;
  String? lastNewPassword;

  _TestAuthRepository(this.currentUser);

  @override
  Future<User> login(String email, String password, {bool rememberMe = true}) async => currentUser;

  @override
  Future<void> logout() async {}

  @override
  Future<User?> getCurrentUser() async => currentUser;

  @override
  Future<String?> refreshToken() async => 'token';

  @override
  Future<User> changePassword({
    required String currentPassword,
    required String newPassword,
  }) async {
    lastCurrentPassword = currentPassword;
    lastNewPassword = newPassword;
    currentUser = currentUser.copyWith(mustChangePassword: false);
    return currentUser;
  }
}

class _TestAcademicRepository implements IAcademicRepository {
  final AcademicSemester semester = AcademicSemester(
    id: 'sem-1',
    name: '2026.2',
    startDate: DateTime(2026, 8, 1),
    endDate: DateTime(2026, 12, 15),
    isActive: true,
  );

  @override
  Future<List<AcademicSemester>> getSemesters() async => [semester];

  @override
  Future<List<StudentPair>> getPairs({String? semesterId, String? clinicId}) async => const [
        StudentPair(
          id: 'pair-1',
          semesterId: 'sem-1',
          semesterName: '2026.2',
          clinicId: 'cli-1',
          clinicName: 'Dentística',
          classGroup: 'Turma A',
          studentAId: 'stu-1',
          studentAName: 'Ana Silva',
          studentBId: 'stu-2',
          studentBName: 'Bruno Costa',
          displayName: 'Ana Silva / Bruno Costa',
        ),
      ];

  @override
  Future<AcademicProgressSummary> getGoalsProgress({String? semesterId, String? clinicId}) async {
    return AcademicProgressSummary(
      semester: semester,
      goals: const [
        AcademicGoal(
          id: 'goal-1',
          semesterId: 'sem-1',
          semesterName: '2026.2',
          clinicId: 'cli-1',
          clinicName: 'Dentística',
          procedureName: 'Restauração',
          requiredCount: 4,
        ),
      ],
      pairProgress: const [
        StudentPairProgress(
          pairId: 'pair-1',
          displayName: 'Ana Silva / Bruno Costa',
          classGroup: 'Turma A',
          clinicId: 'cli-1',
          clinicName: 'Dentística',
          studentAId: 'stu-1',
          studentAName: 'Ana Silva',
          studentAAttendancesTotal: 2,
          studentBId: 'stu-2',
          studentBName: 'Bruno Costa',
          studentBAttendancesTotal: 0,
          overallPercent: 50.0,
          goalsMet: 0,
          totalGoals: 1,
          attendancesTotal: 2,
          validatedProceduresTotal: 2,
          items: [
            AcademicGoalItemProgress(
              goalId: 'goal-1',
              procedureName: 'Restauração',
              requiredCount: 4,
              completedCount: 2,
              percent: 50.0,
              isMet: false,
            ),
          ],
        ),
      ],
      studentProgress: const [
        StudentGoalProgress(
          studentId: 'stu-1',
          studentName: 'Ana Silva',
          clinicId: 'cli-1',
          clinicName: 'Dentística',
          classGroup: 'Turma A',
          pairDisplayName: 'Ana Silva / Bruno Costa',
          partnerName: 'Bruno Costa',
          overallPercent: 50.0,
          goalsMet: 0,
          totalGoals: 0,
          attendancesTotal: 2,
          validatedProceduresTotal: 2,
          items: [],
        ),
        StudentGoalProgress(
          studentId: 'stu-2',
          studentName: 'Bruno Costa',
          clinicId: 'cli-1',
          clinicName: 'Dentística',
          classGroup: 'Turma A',
          pairDisplayName: 'Ana Silva / Bruno Costa',
          partnerName: 'Ana Silva',
          overallPercent: 0.0,
          goalsMet: 0,
          totalGoals: 0,
          attendancesTotal: 0,
          validatedProceduresTotal: 0,
          items: [],
        ),
      ],
    );
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => Future.value(null);
}

class _TestProceduresRepo implements IProceduresRepository {
  @override
  Future<List<Clinic>> getClinics({bool onlyActive = false, bool throwOnRemoteError = false}) async => [
        Clinic(id: 'cli-1', name: 'Dentística', description: 'Restauradora', capacity: 6),
      ];

  @override
  Future<List<Procedure>> getAllProcedures() async => const [];

  @override
  Future<List<Procedure>> getProceduresByClinic(String clinicId) async => const [];

  @override
  Future<void> saveClinic(Clinic clinic) async {}

  @override
  Future<void> syncClinics() async {}

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _TestUserRepo implements IUserManagementRepository {
  final List<User> users;
  final List<String> deletedUserIds = [];

  _TestUserRepo([List<User>? initialUsers]) : users = List<User>.from(initialUsers ?? const []);

  @override
  Future<List<User>> getUsers({UserRole? role, String? query}) async {
    final trimmed = query?.trim().toLowerCase() ?? '';
    return users.where((u) {
      if (role != null && u.role != role) return false;
      if (trimmed.isNotEmpty &&
          !u.name.toLowerCase().contains(trimmed) &&
          !u.email.toLowerCase().contains(trimmed)) {
        return false;
      }
      return true;
    }).toList();
  }

  @override
  Future<String> resetPassword(String userId) async => 'Temp!Pass9876';

  @override
  Future<void> deleteUser(String userId) async {
    deletedUserIds.add(userId);
    users.removeWhere((u) => u.id == userId);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _TestNotificationRepo implements INotificationRepository {
  final List<NotificationItem> items;

  _TestNotificationRepo(List<NotificationItem> initial) : items = List<NotificationItem>.from(initial);

  @override
  Future<List<NotificationItem>> getNotifications() async => List<NotificationItem>.from(items);

  @override
  Future<void> markAsRead(String notificationId) async {}

  @override
  Future<void> markAllAsRead() async {}

  @override
  Future<void> deleteNotification(String notificationId) async {
    items.removeWhere((e) => e.id == notificationId);
  }

  @override
  Future<void> deleteAllNotifications() async {
    items.clear();
  }
}

class _PresetAuthViewModel extends AuthViewModel {
  _PresetAuthViewModel(super.ref, User initialUser) {
    state = AuthState(user: initialUser, isInitialized: true);
  }
}

void main() {
  group('User & UserModel mustChangePassword parsing', () {
    test('parses mustChangePassword camelCase and PascalCase accurately', () {
      final fromModel = UserModel.fromJson({
        'id': 'u-1',
        'name': 'Aluno Temp',
        'email': 'temp@ufma.br',
        'role': 'Student',
        'isActive': true,
        'mustChangePassword': true,
      }).toEntity();

      expect(fromModel.mustChangePassword, isTrue);
      expect(fromModel.role, UserRole.aluno);

      final roundTrip = User.fromJson(fromModel.toJson());
      expect(roundTrip.mustChangePassword, isTrue);
      expect(roundTrip.copyWith(mustChangePassword: false).mustChangePassword, isFalse);
    });
  });

  group('Forced password change router redirect & ChangePasswordScreen', () {
    testWidgets('redirects user with mustChangePassword=true to /change-password', (tester) async {
      const tempUser = User(
        id: 'u-temp',
        name: 'Usuário Temporário',
        email: 'temp@ufma.br',
        role: UserRole.aluno,
        mustChangePassword: true,
      );
      final authRepo = _TestAuthRepository(tempUser);

      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(authRepo),
          authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, tempUser)),
        ],
      );
      addTearDown(container.dispose);

      final router = container.read(routerProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: MaterialApp.router(routerConfig: router),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(ChangePasswordScreen), findsOneWidget);
      expect(find.text('Troca Obrigatória de Senha'), findsOneWidget);
      expect(find.textContaining('senha temporária'), findsWidgets);
    });
  });

  group('AcademicManagementScreen & AcademicModels', () {
    testWidgets('renders linked students production, pairs and semesters tabs without goals or percentages', (tester) async {
      const coordUser = User(
        id: 'u-coord',
        name: 'Prof. Coordenador',
        email: 'coord@ufma.br',
        role: UserRole.coordenador,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            academicRepositoryProvider.overrideWithValue(_TestAcademicRepository()),
            proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
            userManagementRepositoryProvider.overrideWithValue(_TestUserRepo()),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, coordUser)),
          ],
          child: const MaterialApp(home: AcademicManagementScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Gestão Acadêmica'), findsOneWidget);
      expect(find.text('Individual (2)'), findsOneWidget);
      expect(find.text('Dupla (1)'), findsOneWidget);
      expect(find.textContaining('Todos'), findsNothing);
      expect(find.text('Ana Silva'), findsOneWidget);
      expect(find.text('Bruno Costa'), findsOneWidget);
      expect(find.text('2 atendimento(s)'), findsOneWidget);
      expect(find.text('0 atendimento(s)'), findsOneWidget);
      expect(find.text('Dupla: Ana Silva / Bruno Costa'), findsNWidgets(2));
      expect(find.text('Nova Meta'), findsNothing);
      expect(find.text('+ Meta'), findsNothing);
      expect(find.textContaining('%'), findsNothing);

      // Alternar para Dupla mostra 1 card da dupla com somatório total e os 2 integrantes com contagens individuais separadas
      await tester.tap(find.text('Dupla (1)'));
      await tester.pumpAndSettle();
      expect(find.text('Ana Silva / Bruno Costa'), findsOneWidget);
      expect(find.text('Dupla'), findsOneWidget);
      expect(find.text('Total: 2 atendimento(s)'), findsOneWidget);
      expect(find.text('Ana Silva'), findsOneWidget);
      expect(find.text('Bruno Costa'), findsOneWidget);
      expect(find.text('2 atendimento(s)'), findsOneWidget);
      expect(find.text('0 atendimento(s)'), findsOneWidget);

      await tester.tap(find.text('Ana Silva'));
      await tester.pumpAndSettle();
      expect(find.text('Produção Individual — Atendimentos Realizados (2)'), findsOneWidget);
      await tester.tap(find.text('Fechar'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Individual (2)'));
      await tester.pumpAndSettle();
      expect(find.text('Ana Silva'), findsOneWidget);
      expect(find.text('Bruno Costa'), findsOneWidget);

      await tester.tap(find.text('Duplas & Turmas'));
      await tester.pumpAndSettle();
      expect(find.text('Duplas Formadas (1)'), findsOneWidget);
      expect(find.text('Ver produção: Ana Silva'), findsOneWidget);
      expect(find.text('Ver produção: Bruno Costa'), findsOneWidget);

      await tester.tap(find.text('Semestres'));
      await tester.pumpAndSettle();
      expect(find.text('2026.2'), findsWidgets);
      expect(find.text('Ativo'), findsOneWidget);
    });
  });

  group('WaitListSuggestion parsing', () {
    test('parses ranked suggestion payload from backend', () {
      final suggestion = WaitListSuggestion.fromJson({
        'id': 'wl-1',
        'patientId': 'pat-1',
        'patientName': 'Maria Fila',
        'patientPhone': '98999991234',
        'clinicId': 'cli-1',
        'specialty': 'Endodontics',
        'priority': 'Urgente',
        'observation': 'Dor em molar',
        'createdAt': '2026-12-01T10:00:00Z',
        'waitDays': 12,
        'compatibilityScore': 3,
        'compatibilityReason': 'Compatível com o procedimento cancelado',
      });

      expect(suggestion.patientName, 'Maria Fila');
      expect(suggestion.priority, 'Urgente');
      expect(suggestion.waitDays, 12);
      expect(suggestion.compatibilityScore, 3);
      expect(suggestion.compatibilityReason, contains('Compatível'));
    });
  });

  group('UserListScreen delete user action', () {
    testWidgets('shows delete button for other users, confirms and calls deleteUser', (tester) async {
      const adminUser = User(
        id: 'u-admin',
        name: 'Administrador',
        email: 'admin@ufma.br',
        role: UserRole.admin,
      );
      const studentUser = User(
        id: 'u-stu',
        name: 'Aluno Removível',
        email: 'aluno.del@ufma.br',
        role: UserRole.aluno,
      );
      final userRepo = _TestUserRepo([adminUser, studentUser]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            userManagementRepositoryProvider.overrideWithValue(userRepo),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, adminUser)),
          ],
          child: const MaterialApp(home: UserListScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Apenas 1 botão de excluir visível (oculto para o próprio admin logado)
      final deleteButton = find.byTooltip('Excluir Usuário');
      expect(deleteButton, findsOneWidget);

      await tester.tap(deleteButton);
      await tester.pumpAndSettle();
      expect(find.text('Excluir Usuário'), findsOneWidget);

      await tester.tap(find.widgetWithText(FilledButton, 'Excluir'));
      await tester.pumpAndSettle();

      expect(userRepo.deletedUserIds, ['u-stu']);
      expect(find.text('Aluno Removível'), findsNothing);
    });

    testWidgets('displays filter chips for every UserRole and filters users by each role', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const allUsers = [
        User(id: 'u-1', name: 'Carlos Admin', email: 'admin@ufma.br', role: UserRole.admin),
        User(id: 'u-2', name: 'Beatriz Coord', email: 'coord@ufma.br', role: UserRole.coordenador),
        User(id: 'u-3', name: 'Ricardo Prof', email: 'prof@ufma.br', role: UserRole.professor),
        User(id: 'u-4', name: 'Lucas Aluno', email: 'aluno@ufma.br', role: UserRole.aluno),
        User(id: 'u-5', name: 'Paula Recep', email: 'recep@ufma.br', role: UserRole.recepcionista),
        User(id: 'u-6', name: 'Marta Sec', email: 'sec@ufma.br', role: UserRole.secretaria),
      ];
      final userRepo = _TestUserRepo(allUsers);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            userManagementRepositoryProvider.overrideWithValue(userRepo),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, allUsers.first)),
          ],
          child: const MaterialApp(home: UserListScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // Todos os chips de tipo de usuário visíveis diretamente na tela
      expect(find.widgetWithText(ChoiceChip, 'Todos'), findsOneWidget);
      for (final role in UserRole.values) {
        expect(find.widgetWithText(ChoiceChip, role.displayName), findsOneWidget);
      }

      // Testa cada filtro de perfil individualmente
      final expectedByRole = <UserRole, String>{
        UserRole.admin: 'Carlos Admin',
        UserRole.coordenador: 'Beatriz Coord',
        UserRole.professor: 'Ricardo Prof',
        UserRole.aluno: 'Lucas Aluno',
        UserRole.recepcionista: 'Paula Recep',
        UserRole.secretaria: 'Marta Sec',
      };

      for (final entry in expectedByRole.entries) {
        await tester.tap(find.widgetWithText(ChoiceChip, entry.key.displayName));
        await tester.pumpAndSettle();

        expect(find.text(entry.value), findsOneWidget);
        for (final other in expectedByRole.entries) {
          if (other.key != entry.key) {
            expect(find.text(other.value), findsNothing);
          }
        }
      }

      // Volta para Todos
      await tester.tap(find.widgetWithText(ChoiceChip, 'Todos'));
      await tester.pumpAndSettle();
      for (final name in expectedByRole.values) {
        expect(find.text(name), findsOneWidget);
      }
    });

    testWidgets('NotificationListScreen shows password reset alerts only for Admin and hides them for Coordinator', (tester) async {
      // Testa em largura estreita de celular (320px) para garantir ausência de RenderFlex overflow
      tester.view.physicalSize = const Size(320, 720);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      const adminUser = User(id: 'u-adm', name: 'Admin', email: 'admin@ufma.br', role: UserRole.admin);
      const coordUser = User(id: 'u-crd', name: 'Coord', email: 'coord@ufma.br', role: UserRole.coordenador);

      final notifications = [
        NotificationItem(
          id: 'n-reset',
          title: 'Solicitação de Redefinição de Senha',
          message: 'O usuário Lucas Aluno (aluno@ufma.br) solicitou redefinição de senha.',
          type: NotificationType.systemAlert,
          timestamp: DateTime(2026, 12, 31, 10, 0),
          isRead: false,
        ),
        NotificationItem(
          id: 'n-info',
          title: 'Aviso da Clínica',
          message: 'Reunião pedagógica às 14h.',
          type: NotificationType.info,
          timestamp: DateTime(2026, 12, 31, 9, 0),
          isRead: false,
        ),
      ];

      // 1) Administrador vê a notificação de troca de senha e o atalho Gerenciar Usuários
      late int adminUnreadCount;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            notificationRepositoryProvider.overrideWithValue(_TestNotificationRepo(notifications)),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, adminUser)),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                adminUnreadCount = ref.watch(unreadNotificationsCountProvider);
                return const NotificationListScreen();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Solicitação de Redefinição de Senha'), findsOneWidget);
      expect(find.text('Gerenciar Usuários'), findsOneWidget);
      expect(find.text('Aviso da Clínica'), findsOneWidget);
      expect(adminUnreadCount, 2);

      // 2) Coordenador NÃO vê notificação de troca de senha e ela não entra no contador de não lidas
      late int coordUnreadCount;
      await tester.pumpWidget(
        ProviderScope(
          key: UniqueKey(),
          overrides: [
            notificationRepositoryProvider.overrideWithValue(_TestNotificationRepo(notifications)),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, coordUser)),
          ],
          child: MaterialApp(
            home: Consumer(
              builder: (context, ref, _) {
                coordUnreadCount = ref.watch(unreadNotificationsCountProvider);
                return const NotificationListScreen();
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Solicitação de Redefinição de Senha'), findsNothing);
      expect(find.text('Gerenciar Usuários'), findsNothing);
      expect(find.text('Aviso da Clínica'), findsOneWidget);
      expect(coordUnreadCount, 1);
    });
  });

  group('AcademicManagementScreen hardening', () {
    testWidgets('requires confirmation dialog before deleting a student pair', (tester) async {
      const coordUser = User(
        id: 'u-coord',
        name: 'Prof. Coordenador',
        email: 'coord@ufma.br',
        role: UserRole.coordenador,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            academicRepositoryProvider.overrideWithValue(_TestAcademicRepository()),
            proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
            userManagementRepositoryProvider.overrideWithValue(_TestUserRepo()),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, coordUser)),
          ],
          child: const MaterialApp(home: AcademicManagementScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Duplas & Turmas'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Remover dupla'));
      await tester.pumpAndSettle();
      expect(find.text('Remover Dupla'), findsOneWidget);

      await tester.tap(find.text('Cancelar'));
      await tester.pumpAndSettle();
      expect(find.text('Ana Silva / Bruno Costa'), findsOneWidget);
    });
  });

  group('Audit 10-point fixes regression (Flutter)', () {
    testWidgets('AddAppointmentScreen converts UTC initialDateTime to local date and time', (tester) async {
      const adminUser = User(
        id: 'u-admin',
        name: 'Administrador',
        email: 'admin@ufma.br',
        role: UserRole.admin,
      );
      final utcSlot = DateTime.utc(2026, 7, 15, 17, 30);
      final expectedLocal = utcSlot.toLocal();
      final expectedDateText = DateFormat('dd/MM/yyyy').format(expectedLocal);
      final expectedTimeText =
          '${expectedLocal.hour.toString().padLeft(2, '0')}:${expectedLocal.minute.toString().padLeft(2, '0')}';

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, adminUser)),
            proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
            userManagementRepositoryProvider.overrideWithValue(_TestUserRepo([adminUser])),
            allAppointmentsProvider.overrideWith((ref) async => const <Appointment>[]),
            patientViewModelProvider.overrideWith((ref) => _NoopPatientViewModel(ref)),
          ],
          child: MaterialApp(
            home: AddAppointmentScreen(
              initialDateTime: utcSlot,
              initialPatientId: 'pat-1',
              initialPatientName: 'Paciente Encaixe',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(expectedDateText), findsOneWidget);
      expect(find.text(expectedTimeText), findsOneWidget);
    });

    test('UserManagementViewModel invalidates activeUsersLookupProvider after deleteUser', () async {
      const adminUser = User(
        id: 'u-admin',
        name: 'Administrador',
        email: 'admin@ufma.br',
        role: UserRole.admin,
      );
      const studentUser = User(
        id: 'u-stu',
        name: 'Aluno Cache',
        email: 'cache@ufma.br',
        role: UserRole.aluno,
      );
      final userRepo = _TestUserRepo([adminUser, studentUser]);
      final container = ProviderContainer(
        overrides: [
          authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, adminUser)),
          userManagementRepositoryProvider.overrideWithValue(userRepo),
        ],
      );
      addTearDown(container.dispose);

      // Mantém activeUsersLookupProvider vivo enquanto deleteUser executa
      final sub = container.listen(activeUsersLookupProvider, (_, __) {});
      addTearDown(sub.close);

      final before = await container.read(activeUsersLookupProvider.future);
      expect(before.map((u) => u.id), contains('u-stu'));

      await container.read(userManagementViewModelProvider.notifier).deleteUser('u-stu');

      final after = await container.read(activeUsersLookupProvider.future);
      expect(after.map((u) => u.id), isNot(contains('u-stu')));
    });
  });

  group('Full-app sweep (7-point fixes) regression (Flutter)', () {
    test('PendingTreatmentPlanItem.fromJson prefers responsiblePair over createdByName', () {
      final withPair = PendingTreatmentPlanItem.fromJson({
        'id': 'tp-1',
        'patientId': 'pat-1',
        'patientName': 'Maria Silva',
        'description': 'Plano Integrado',
        'createdByName': 'Ana Silva',
        'responsiblePair': 'Ana Silva / Bruno Costa',
        'createdAt': '2026-12-20T14:00:00Z',
        'itemsCount': 1,
        'items': [
          {'procedureName': 'Restauração', 'toothNumber': 16},
        ],
      });
      expect(withPair.createdByName, 'Ana Silva / Bruno Costa');

      final withPascalPair = PendingTreatmentPlanItem.fromJson({
        'id': 'tp-2',
        'patientId': 'pat-1',
        'patientName': 'Maria Silva',
        'description': 'Plano Integrado',
        'CreatedByName': 'Ana Silva',
        'ResponsiblePair': 'Carla Souza / Diego Lima',
      });
      expect(withPascalPair.createdByName, 'Carla Souza / Diego Lima');

      final fallbackToCreator = PendingTreatmentPlanItem.fromJson({
        'id': 'tp-3',
        'patientId': 'pat-1',
        'patientName': 'Maria Silva',
        'description': 'Plano Individual',
        'createdByName': 'Ana Silva',
        'responsiblePair': '   ',
      });
      expect(fallbackToCreator.createdByName, 'Ana Silva');
    });

    test('WaitListRepository ranks Prioritário strictly above Normal and below Urgente', () {
      final urgente = WaitListRepository.priorityWeightForTesting('Urgente');
      final prioritario = WaitListRepository.priorityWeightForTesting('Prioritário');
      final prioritarioSemAcento = WaitListRepository.priorityWeightForTesting('prioritario');
      final normal = WaitListRepository.priorityWeightForTesting('Normal');
      final baixa = WaitListRepository.priorityWeightForTesting('Baixa');

      expect(urgente, 4);
      expect(prioritario, 3);
      expect(prioritarioSemAcento, 3);
      expect(normal, 2);
      expect(baixa, 1);
      expect(prioritario, greaterThan(normal));
      expect(prioritario, lessThan(urgente));
    });

    testWidgets('ProntuarioScreen fails fast on PDF export when offline/local export is disabled', (tester) async {
      OfflinePolicy.debugOverrideOfflineEnabled = false;
      addTearDown(() => OfflinePolicy.debugOverrideOfflineEnabled = null);

      const coordUser = User(
        id: 'u-coord',
        name: 'Coord. Teste',
        email: 'coord@ufma.br',
        role: UserRole.coordenador,
      );
      final patient = Patient(
        id: 'pat-pdf-1',
        fullName: 'Paciente Export Teste',
        cpf: '52998224725',
        birthDate: DateTime(1990, 5, 10),
        createdAt: DateTime(2026, 1, 1),
      );

      var repoReadCount = 0;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, coordUser)),
            patientViewModelProvider.overrideWith((ref) => _NoopPatientViewModel(ref)),
            proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
            allAppointmentsProvider.overrideWith((ref) async => const <Appointment>[]),
            prontuarioSummaryProvider.overrideWith((ref, id) async => const <String, dynamic>{}),
            endodontiaViewModelProvider.overrideWith((ref, key) => _NoopEndodontiaViewModel(ref, key)),
            prontuarioRepositoryProvider.overrideWith((ref) {
              repoReadCount++;
              throw AssertionError('prontuarioRepositoryProvider não deve ser chamado em fail-fast mobile/web');
            }),
          ],
          child: MaterialApp(home: ProntuarioScreen(patient: patient)),
        ),
      );
      await tester.pumpAndSettle();

      final pdfButton = find.byTooltip('Exportar Prontuário Completo (PDF)');
      expect(pdfButton, findsOneWidget);

      await tester.tap(pdfButton);
      await tester.pumpAndSettle();

      expect(repoReadCount, 0);
      expect(
        find.text('A exportação local de arquivos PDF está disponível apenas nos computadores da clínica.'),
        findsOneWidget,
      );
    });

    testWidgets('Only Coordenador and Admin see Prontuario PDF export buttons (hidden for Professor and Aluno)', (tester) async {
      expect(UserRole.admin.canExportProntuario, isTrue);
      expect(UserRole.coordenador.canExportProntuario, isTrue);
      expect(UserRole.professor.canExportProntuario, isFalse);
      expect(UserRole.aluno.canExportProntuario, isFalse);
      expect(UserRole.recepcionista.canExportProntuario, isFalse);
      expect(UserRole.secretaria.canExportProntuario, isFalse);

      final patient = Patient(
        id: 'pat-pdf-rbac',
        fullName: 'Paciente RBAC Export',
        cpf: '52998224725',
        birthDate: DateTime(1990, 5, 10),
        createdAt: DateTime(2026, 1, 1),
      );

      for (final role in [UserRole.professor, UserRole.aluno]) {
        final user = User(
          id: 'u-${role.name}',
          name: 'Usuário ${role.name}',
          email: '${role.name}@ufma.br',
          role: role,
        );
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(role),
            overrides: [
              authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, user)),
              patientViewModelProvider.overrideWith((ref) => _NoopPatientViewModel(ref)),
              proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
              allAppointmentsProvider.overrideWith((ref) async => const <Appointment>[]),
              prontuarioSummaryProvider.overrideWith((ref, id) async => const <String, dynamic>{}),
              endodontiaViewModelProvider.overrideWith((ref, key) => _NoopEndodontiaViewModel(ref, key)),
            ],
            child: MaterialApp(home: ProntuarioScreen(patient: patient)),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('Exportar Prontuário Completo (PDF)'), findsNothing);
        expect(find.text('Exportar PDF'), findsNothing);
      }

      for (final role in [UserRole.coordenador, UserRole.admin]) {
        final user = User(
          id: 'u-${role.name}',
          name: 'Usuário ${role.name}',
          email: '${role.name}@ufma.br',
          role: role,
        );
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(role),
            overrides: [
              authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, user)),
              patientViewModelProvider.overrideWith((ref) => _NoopPatientViewModel(ref)),
              proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
              allAppointmentsProvider.overrideWith((ref) async => const <Appointment>[]),
              prontuarioSummaryProvider.overrideWith((ref, id) async => const <String, dynamic>{}),
              endodontiaViewModelProvider.overrideWith((ref, key) => _NoopEndodontiaViewModel(ref, key)),
            ],
            child: MaterialApp(home: ProntuarioScreen(patient: patient)),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.byTooltip('Exportar Prontuário Completo (PDF)'), findsOneWidget);
        expect(find.text('Exportar PDF'), findsOneWidget);
      }
    });
  });

  group('Second sweep (6-point fixes) regression (Flutter)', () {
    test('AcademicSemester.fromJson preserves exact civil date without timezone shift', () {
      final sem = AcademicSemester.fromJson({
        'id': 'sem-tz',
        'name': '2026.2',
        'startDate': '2026-08-01T00:00:00Z',
        'endDate': '2026-12-15T00:00:00Z',
        'isActive': true,
      });

      expect(sem.startDate, DateTime(2026, 8, 1));
      expect(sem.endDate, DateTime(2026, 12, 15));
    });

    test('AcademicViewModel.loadAll discards stale out-of-order responses', () async {
      const coordUser = User(
        id: 'u-coord',
        name: 'Coordenador',
        email: 'coord@ufma.br',
        role: UserRole.coordenador,
      );
      final slowRepo = _OutOfOrderAcademicRepository();
      final container = ProviderContainer(
        overrides: [
          authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, coordUser)),
          academicRepositoryProvider.overrideWithValue(slowRepo),
        ],
      );
      addTearDown(container.dispose);

      // Dispara carga inicial (lenta, sem filtro) e aguarda estacionar em getPairs
      final notifier = container.read(academicViewModelProvider.notifier);
      await Future<void>.delayed(Duration.zero);

      // Troca filtro para cli-B (segunda requisição) enquanto a primeira ainda está em andamento
      final selectB = notifier.selectClinic('cli-B');
      await Future<void>.delayed(Duration.zero);

      // Resolve a segunda requisição (cli-B) antes da primeira (all)
      slowRepo.completePairsFor('cli-B', [
        const StudentPair(
          id: 'pair-b',
          semesterId: 'sem-1',
          semesterName: '2026.2',
          clinicId: 'cli-B',
          clinicName: 'Endodontia',
          classGroup: 'Turma B',
          studentAId: 'u-a',
          studentAName: 'Ana',
          displayName: 'Dupla Endodontia',
        ),
      ]);
      await selectB;

      // Agora a requisição obsoleta (inicial / sem filtro) termina atrasada
      slowRepo.completePairsFor('all', [
        const StudentPair(
          id: 'pair-stale',
          semesterId: 'sem-1',
          semesterName: '2026.2',
          clinicId: 'cli-A',
          clinicName: 'Dentística',
          classGroup: 'Turma A',
          studentAId: 'u-a',
          studentAName: 'Ana',
          displayName: 'Dupla Obsoleta',
        ),
      ]);
      await Future<void>.delayed(Duration.zero);

      final finalState = container.read(academicViewModelProvider);
      expect(finalState.selectedClinicId, 'cli-B');
      expect(finalState.pairs.map((p) => p.displayName), ['Dupla Endodontia']);
    });

    testWidgets('AcademicManagementScreen filters out inactive clinics in Nova Dupla dialog', (tester) async {
      const coordUser = User(
        id: 'u-coord',
        name: 'Prof. Coordenador',
        email: 'coord@ufma.br',
        role: UserRole.coordenador,
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            academicRepositoryProvider.overrideWithValue(_TestAcademicRepository()),
            proceduresRepositoryProvider.overrideWithValue(_MixedActiveClinicsProceduresRepo()),
            userManagementRepositoryProvider.overrideWithValue(_TestUserRepo()),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, coordUser)),
          ],
          child: const MaterialApp(home: AcademicManagementScreen()),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Duplas & Turmas'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Nova Dupla'));
      await tester.pumpAndSettle();

      // A clínica ativa deve aparecer selecionada e a inativa NÃO deve constar no diálogo
      expect(find.text('Clínica Ativa'), findsWidgets);
      expect(find.text('Clínica Desativada'), findsNothing);
    });

    test('AuthViewModel.login and changePassword do not fail with CircularDependencyError on real auditRepositoryProvider', () async {
      OfflinePolicy.debugOverrideOfflineEnabled = false;
      addTearDown(() => OfflinePolicy.debugOverrideOfflineEnabled = null);

      const adminUser = User(
        id: 'u-admin-login',
        name: 'Administrador Inicial',
        email: 'admin@ufma.br',
        role: UserRole.admin,
      );
      final authRepo = _TestAuthRepository(adminUser);
      final storage = _InMemoryStorageService();
      final container = ProviderContainer(
        overrides: [
          authRepositoryProvider.overrideWithValue(authRepo),
          storageServiceProvider.overrideWithValue(storage),
        ],
      );
      addTearDown(container.dispose);

      // Usa auditRepositoryProvider REAL (sem override) para garantir ausência de ciclo com authViewModelProvider
      await container.read(authViewModelProvider.notifier).login(
            'admin@ufma.br',
            'SenhaForte123!',
            rememberMe: false,
          );

      final afterLogin = container.read(authViewModelProvider);
      expect(afterLogin.user?.id, adminUser.id);
      expect(afterLogin.errorMessage, isNull);
      expect(afterLogin.isLoading, isFalse);

      await container.read(authViewModelProvider.notifier).changePassword(
            currentPassword: 'SenhaForte123!',
            newPassword: 'NovaSenhaForte123!',
          );
      expect(container.read(authViewModelProvider).errorMessage, isNull);

      await container.read(authViewModelProvider.notifier).logout();
      expect(container.read(authViewModelProvider).user, isNull);
    });

    test('AcademicProgressSummary parses studentProgress and AcademicGoal studentId/studentName', () {
      final summary = AcademicProgressSummary.fromJson({
        'semester': {
          'id': 'sem-1',
          'name': '2027.1',
          'startDate': '2027-02-01T00:00:00Z',
          'endDate': '2027-07-01T00:00:00Z',
          'isActive': true,
        },
        'goals': [
          {
            'id': 'g-1',
            'semesterId': 'sem-1',
            'semesterName': '2027.1',
            'clinicId': 'cli-1',
            'clinicName': 'Dentística',
            'studentId': 'stu-1',
            'studentName': 'Alice Souza',
            'procedureName': 'Restauração',
            'requiredCount': 3,
          },
        ],
        'pairProgress': const [],
        'studentProgress': [
          {
            'studentId': 'stu-1',
            'studentName': 'Alice Souza',
            'clinicId': 'cli-1',
            'clinicName': 'Dentística',
            'classGroup': 'Turma A',
            'overallPercent': 66.7,
            'goalsMet': 0,
            'totalGoals': 1,
            'validatedProceduresTotal': 2,
            'items': [
              {
                'goalId': 'g-1',
                'procedureName': 'Restauração',
                'studentId': 'stu-1',
                'isIndividual': true,
                'requiredCount': 3,
                'completedCount': 2,
                'percent': 66.7,
                'isMet': false,
              },
            ],
            'completedProcedures': [
              {
                'itemId': 'item-1',
                'procedureName': 'Restauração de Resina',
                'toothNumber': 16,
                'description': 'Restauração classe I concluída.',
                'patientName': 'Paciente Teste',
                'signedByProfessorName': 'Prof. Carlos',
                'signedAt': '2027-03-10T14:30:00Z',
                'performedAt': '2027-03-10T14:00:00Z',
              },
            ],
          },
        ],
      });

      expect(summary.goals.single.studentId, 'stu-1');
      expect(summary.goals.single.studentName, 'Alice Souza');
      expect(summary.studentProgress.single.studentName, 'Alice Souza');
      expect(summary.studentProgress.single.items.single.isIndividual, isTrue);
      expect(summary.studentProgress.single.items.single.completedCount, 2);
      expect(summary.studentProgress.single.completedProcedures.length, 1);
      final proc = summary.studentProgress.single.completedProcedures.single;
      expect(proc.procedureName, 'Restauração de Resina');
      expect(proc.toothNumber, 16);
      expect(proc.description, 'Restauração classe I concluída.');
      expect(proc.patientName, 'Paciente Teste');
      expect(proc.signedByProfessorName, 'Prof. Carlos');
    });

    testWidgets('AcademicManagementScreen supports enrolling students, joining two students into a pair, splitting a pair, and deleting a semester', (tester) async {
      const coordUser = User(
        id: 'u-coord',
        name: 'Prof. Coordenador',
        email: 'coord@ufma.br',
        role: UserRole.coordenador,
      );
      const stu1 = User(
        id: 'stu-1',
        name: 'Ana Silva',
        email: 'ana@ufma.br',
        role: UserRole.aluno,
      );
      const stu2 = User(
        id: 'stu-2',
        name: 'Carlos Pereira',
        email: 'carlos@ufma.br',
        role: UserRole.aluno,
      );
      final repo = _RecordingAcademicRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            academicRepositoryProvider.overrideWithValue(repo),
            proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
            userManagementRepositoryProvider.overrideWithValue(_TestUserRepo([coordUser, stu1, stu2])),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, coordUser)),
          ],
          child: const MaterialApp(home: AcademicManagementScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // 1) Aba Alunos & Produção: mostra apenas nomes vinculados às clínicas, sem metas nem porcentagens
      expect(find.text('Ana Silva'), findsOneWidget);
      expect(find.text('Nova Meta'), findsNothing);
      expect(find.text('+ Meta'), findsNothing);
      expect(find.textContaining('%'), findsNothing);

      // 2) Aba Duplas & Turmas: "Vincular Alunos" seleciona aluno não vinculado
      await tester.tap(find.text('Duplas & Turmas'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Vincular Alunos'));
      await tester.pumpAndSettle();
      expect(find.text('Vincular Alunos à Clínica'), findsOneWidget);
      await tester.tap(find.text('Carlos Pereira'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Vincular (1)'));
      await tester.pumpAndSettle();
      expect(repo.lastEnrolledStudentIds, ['stu-2']);

      // 3) Juntar dois alunos em uma dupla a partir do aluno individual
      await tester.scrollUntilVisible(
        find.byTooltip('Juntar em dupla'),
        150,
        scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Juntar em dupla'));
      await tester.pumpAndSettle();
      expect(find.text('Formar Dupla de Alunos'), findsOneWidget);
      await tester.tap(find.byWidgetPredicate(
        (w) => w is DropdownButtonFormField<String?> && w.decoration.labelText == 'Aluno B (obrigatório para dupla)',
      ));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Carlos Pereira').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cadastrar Dupla'));
      await tester.pumpAndSettle();
      expect(repo.lastCreatedPairStudentAId, 'stu-1');
      expect(repo.lastCreatedPairStudentBId, 'stu-2');

      // 4) Separar dupla existente
      await tester.scrollUntilVisible(
        find.byTooltip('Separar dupla'),
        -150,
        scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first,
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Separar dupla'));
      await tester.pumpAndSettle();
      expect(find.text('Separar Dupla'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Separar'));
      await tester.pumpAndSettle();
      expect(repo.splitPairIds, ['pair-dupla']);

      // 5) Aba Semestres: excluir semestre com confirmação
      await tester.tap(find.text('Semestres'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Remover semestre'));
      await tester.pumpAndSettle();
      expect(find.text('Remover Semestre Letivo'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Remover'));
      await tester.pumpAndSettle();
      expect(repo.deletedSemesterIds, ['sem-1']);
    });

    testWidgets('AcademicManagementScreen opens student production popup grouped by patient-day attendance without shared production', (tester) async {
      const profUser = User(
        id: 'u-prof',
        name: 'Prof. Carlos',
        email: 'carlos.prof@ufma.br',
        role: UserRole.professor,
      );
      final repo = _RecordingAcademicRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            academicRepositoryProvider.overrideWithValue(repo),
            proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
            userManagementRepositoryProvider.overrideWithValue(_TestUserRepo([profUser])),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, profUser)),
          ],
          child: const MaterialApp(home: AcademicManagementScreen()),
        ),
      );
      await tester.pumpAndSettle();

      // 2 procedimentos no mesmo paciente no mesmo dia -> 1 atendimento
      expect(find.text('1 atendimento(s)'), findsOneWidget);

      await tester.tap(find.text('Ana Silva'));
      await tester.pumpAndSettle();

      expect(find.text('Produção Individual — Atendimentos Realizados (1)'), findsOneWidget);
      expect(find.text('2 procedimento(s) assinado(s) • 1 atendimento por paciente/dia'), findsOneWidget);
      expect(find.text('Restauração de Resina'), findsOneWidget);
      expect(find.text('Profilaxia (Limpeza)'), findsOneWidget);
      expect(find.text('Dente 16'), findsOneWidget);
      expect(find.text('Observação do procedimento'), findsNWidgets(2));
      expect(find.text('Restauração classe I em resina composta'), findsOneWidget);
      expect(find.textContaining('Paciente: Paciente Demo'), findsOneWidget);
      expect(find.textContaining('Assinado por: Prof. Carlos'), findsNWidgets(2));
      expect(find.textContaining('Produção compartilhada'), findsNothing);
      expect(find.text('Resumo das Metas'), findsNothing);
      expect(find.textContaining('%'), findsNothing);

      await tester.tap(find.text('Fechar'));
      await tester.pumpAndSettle();
      expect(find.text('Produção Individual — Atendimentos Realizados (1)'), findsNothing);
    });

    testWidgets('AcademicManagementScreen grants write controls to Professor and read-only view to Student', (tester) async {
      const profUser = User(
        id: 'u-prof',
        name: 'Prof. Helena',
        email: 'helena@ufma.br',
        role: UserRole.professor,
      );
      const studentUser = User(
        id: 'stu-1',
        name: 'Ana Silva',
        email: 'ana@ufma.br',
        role: UserRole.aluno,
      );
      final repo = _RecordingAcademicRepository();

      // 1) Professor pode gerenciar vínculos/duplas e semestres (sem metas)
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('prof-academic-scope'),
          overrides: [
            academicRepositoryProvider.overrideWithValue(repo),
            proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
            userManagementRepositoryProvider.overrideWithValue(_TestUserRepo([profUser, studentUser])),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, profUser)),
          ],
          child: const MaterialApp(home: AcademicManagementScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Nova Meta'), findsNothing);
      expect(find.text('+ Meta'), findsNothing);
      expect(find.text('Remover todos os vínculos'), findsOneWidget);

      await tester.tap(find.text('Remover todos os vínculos'));
      await tester.pumpAndSettle();
      expect(find.text('Remover Todos os Vínculos'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, 'Remover Todos'));
      await tester.pumpAndSettle();
      expect(repo.clearedSemesterIds, ['sem-1']);

      await tester.tap(find.text('Duplas & Turmas'));
      await tester.pumpAndSettle();
      expect(find.text('Vincular Alunos'), findsOneWidget);
      expect(find.text('Nova Dupla'), findsOneWidget);
      expect(find.byTooltip('Separar dupla'), findsOneWidget);
      await tester.scrollUntilVisible(
        find.byTooltip('Juntar em dupla'),
        150,
        scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first,
      );
      expect(find.byTooltip('Juntar em dupla'), findsOneWidget);

      await tester.tap(find.text('Semestres'));
      await tester.pumpAndSettle();
      expect(find.text('Novo Semestre Letivo'), findsOneWidget);
      expect(find.byTooltip('Remover semestre'), findsOneWidget);

      // 2) Aluno visualiza apenas em modo somente leitura em todas as abas
      await tester.pumpWidget(
        ProviderScope(
          key: const ValueKey('student-academic-scope'),
          overrides: [
            academicRepositoryProvider.overrideWithValue(repo),
            proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
            userManagementRepositoryProvider.overrideWithValue(_TestUserRepo([profUser, studentUser])),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, studentUser)),
          ],
          child: const MaterialApp(home: AcademicManagementScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Remover todos os vínculos'), findsNothing);

      await tester.tap(find.text('Duplas & Turmas'));
      await tester.pumpAndSettle();
      expect(find.text('Vincular Alunos'), findsNothing);
      expect(find.text('Nova Dupla'), findsNothing);
      expect(find.text('Remover todos os vínculos'), findsNothing);
      expect(find.byTooltip('Juntar em dupla'), findsNothing);
      expect(find.byTooltip('Separar dupla'), findsNothing);

      await tester.tap(find.text('Semestres'));
      await tester.pumpAndSettle();
      expect(find.text('Novo Semestre Letivo'), findsNothing);
      expect(find.byTooltip('Remover semestre'), findsNothing);
    });

    testWidgets('AcademicManagementScreen refresh button reloads progress, clinics, and shows feedback', (tester) async {
      const coordUser = User(
        id: 'u-coord',
        name: 'Prof. Coordenador',
        email: 'coord@ufma.br',
        role: UserRole.coordenador,
      );
      final repo = _RecordingAcademicRepository();

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            academicRepositoryProvider.overrideWithValue(repo),
            proceduresRepositoryProvider.overrideWithValue(_TestProceduresRepo()),
            userManagementRepositoryProvider.overrideWithValue(_TestUserRepo([coordUser])),
            authViewModelProvider.overrideWith((ref) => _PresetAuthViewModel(ref, coordUser)),
          ],
          child: const MaterialApp(home: AcademicManagementScreen()),
        ),
      );
      await tester.pumpAndSettle();

      final initialCalls = repo.progressCalls;
      expect(initialCalls, greaterThanOrEqualTo(1));

      await tester.tap(find.byTooltip('Atualizar dados acadêmicos'));
      await tester.pumpAndSettle();

      expect(repo.progressCalls, greaterThan(initialCalls));
      expect(find.text('Dados acadêmicos atualizados.'), findsOneWidget);
    });
  });
}

class _NoopPatientViewModel extends PatientViewModel {
  _NoopPatientViewModel(super.ref) {
    state = const AsyncValue.data(<Patient>[]);
  }

  @override
  Future<void> refresh() async {
    state = const AsyncValue.data(<Patient>[]);
  }
}

class _NoopEndodontiaViewModel extends EndodontiaViewModel {
  _NoopEndodontiaViewModel(super.ref, super.patientId);

  @override
  Future<void> load() async {
    state = const AsyncValue.data(null);
  }
}

class _OutOfOrderAcademicRepository extends _TestAcademicRepository {
  final Map<String, Completer<List<StudentPair>>> _pairCompleters = {};

  void completePairsFor(String key, List<StudentPair> value) {
    final c = _pairCompleters[key];
    if (c != null && !c.isCompleted) {
      c.complete(value);
    }
  }

  @override
  Future<List<StudentPair>> getPairs({String? semesterId, String? clinicId}) {
    final key = (clinicId == null || clinicId.isEmpty) ? 'all' : clinicId;
    final completer = _pairCompleters.putIfAbsent(key, () => Completer<List<StudentPair>>());
    return completer.future;
  }
}

class _MixedActiveClinicsProceduresRepo extends _TestProceduresRepo {
  @override
  Future<List<Clinic>> getClinics({bool onlyActive = true, bool throwOnRemoteError = false}) async {
    final all = [
      const Clinic(
        id: 'cli-inactive',
        name: 'Clínica Desativada',
        description: 'Antiga',
        capacity: 2,
        isActive: false,
      ),
      const Clinic(
        id: 'cli-active',
        name: 'Clínica Ativa',
        description: 'Em operação',
        capacity: 4,
        isActive: true,
      ),
    ];
    return onlyActive ? all.where((c) => c.isActive).toList() : all;
  }
}

class _InMemoryStorageService extends StorageService {
  String? _ownerId;
  String? _lastUserId;
  String? _serverIp;

  @override
  Future<String?> getPendingQueueOwnerId() async => _ownerId;

  @override
  Future<void> savePendingQueueOwnerId(String? userId) async => _ownerId = userId;

  @override
  Future<String?> getLastUserId() async => _lastUserId;

  @override
  Future<void> saveLastUserId(String? userId) async => _lastUserId = userId;

  @override
  Future<String?> getServerIp() async => _serverIp;

  @override
  Future<void> saveServerIp(String ip) async => _serverIp = ip;

  @override
  Future<String?> getAccessToken() async => null;

  @override
  Future<String?> getRefreshToken() async => null;

  @override
  Future<void> clearSession() async {}
}

class _RecordingAcademicRepository extends _TestAcademicRepository {
  final List<String> deletedSemesterIds = [];
  final List<String> splitPairIds = [];
  final List<String> clearedSemesterIds = [];
  List<String>? lastEnrolledStudentIds;
  String? lastCreatedPairStudentAId;
  String? lastCreatedPairStudentBId;
  String? lastCreatedGoalStudentId;
  String? lastCreatedGoalProcedure;
  int progressCalls = 0;

  @override
  Future<List<StudentPair>> getPairs({String? semesterId, String? clinicId}) async => const [
        StudentPair(
          id: 'pair-dupla',
          semesterId: 'sem-1',
          semesterName: '2026.2',
          clinicId: 'cli-1',
          clinicName: 'Dentística',
          classGroup: 'Turma A',
          studentAId: 'stu-3',
          studentAName: 'Beatriz Alves',
          studentBId: 'stu-4',
          studentBName: 'Diego Rocha',
          displayName: 'Beatriz Alves / Diego Rocha',
        ),
        StudentPair(
          id: 'pair-ana',
          semesterId: 'sem-1',
          semesterName: '2026.2',
          clinicId: 'cli-1',
          clinicName: 'Dentística',
          classGroup: 'Turma A',
          studentAId: 'stu-1',
          studentAName: 'Ana Silva',
          displayName: 'Ana Silva',
        ),
      ];

  @override
  Future<AcademicProgressSummary> getGoalsProgress({String? semesterId, String? clinicId}) async {
    progressCalls++;
    return AcademicProgressSummary(
      semester: semester,
      goals: const [],
      pairProgress: const [],
      studentProgress: [
        StudentGoalProgress(
          studentId: 'stu-1',
          studentName: 'Ana Silva',
          clinicId: 'cli-1',
          clinicName: 'Dentística',
          classGroup: 'Turma A',
          pairDisplayName: 'Ana Silva / Bruno Costa',
          partnerName: 'Bruno Costa',
          overallPercent: 0.0,
          goalsMet: 0,
          totalGoals: 0,
          validatedProceduresTotal: 2,
          items: const [],
          completedProcedures: [
            StudentCompletedProcedure(
              itemId: 'item-rest-1',
              patientId: 'pat-demo-1',
              procedureName: 'Restauração de Resina',
              toothNumber: 16,
              observation: 'Restauração classe I em resina composta',
              description: 'Restauração classe I em resina composta',
              patientName: 'Paciente Demo',
              signedByProfessorName: 'Prof. Carlos',
              performedByStudentId: 'stu-1',
              performedByStudentName: 'Ana Silva',
              responsiblePair: 'Ana Silva / Bruno Costa',
              isSharedFromPair: false,
              signedAt: DateTime(2026, 9, 10, 14, 30),
              performedAt: DateTime(2026, 9, 10, 14, 0),
            ),
            StudentCompletedProcedure(
              itemId: 'item-prof-2',
              patientId: 'pat-demo-1',
              procedureName: 'Profilaxia (Limpeza)',
              observation: 'Polimento coronário completo',
              description: 'Polimento coronário completo',
              patientName: 'Paciente Demo',
              signedByProfessorName: 'Prof. Carlos',
              performedByStudentId: 'stu-1',
              performedByStudentName: 'Ana Silva',
              responsiblePair: 'Ana Silva / Bruno Costa',
              isSharedFromPair: false,
              signedAt: DateTime(2026, 9, 10, 15, 0),
              performedAt: DateTime(2026, 9, 10, 14, 45),
            ),
          ],
        ),
      ],
    );
  }

  @override
  Future<void> deleteSemester(String id) async {
    deletedSemesterIds.add(id);
  }

  @override
  Future<StudentPair> createPair({
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required String studentAId,
    String? studentBId,
    String? displayName,
  }) async {
    lastCreatedPairStudentAId = studentAId;
    lastCreatedPairStudentBId = studentBId;
    return StudentPair(
      id: 'pair-created',
      semesterId: semesterId,
      semesterName: '2026.2',
      clinicId: clinicId,
      clinicName: 'Dentística',
      classGroup: classGroup,
      studentAId: studentAId,
      studentAName: 'Ana Silva',
      studentBId: studentBId,
      studentBName: 'Carlos Pereira',
      displayName: displayName ?? 'Ana Silva / Carlos Pereira',
    );
  }

  @override
  Future<void> splitPair(String id) async {
    splitPairIds.add(id);
  }

  @override
  Future<int> clearPairs({required String semesterId, String? clinicId}) async {
    clearedSemesterIds.add(semesterId);
    return 2;
  }

  @override
  Future<({int enrolledCount, int skippedCount})> enrollClinicStudents({
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required List<String> studentIds,
  }) async {
    lastEnrolledStudentIds = List<String>.from(studentIds);
    return (enrolledCount: studentIds.length, skippedCount: 0);
  }

  @override
  Future<AcademicGoal> createGoal({
    required String semesterId,
    required String clinicId,
    required String procedureName,
    required int requiredCount,
    String? description,
    String? studentId,
  }) async {
    lastCreatedGoalStudentId = studentId;
    lastCreatedGoalProcedure = procedureName;
    return AcademicGoal(
      id: 'goal-new',
      semesterId: semesterId,
      semesterName: '2026.2',
      clinicId: clinicId,
      clinicName: 'Dentística',
      studentId: studentId,
      studentName: studentId == 'stu-1' ? 'Ana Silva' : null,
      procedureName: procedureName,
      requiredCount: requiredCount,
      description: description,
    );
  }
}
