import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/academic/data/repositories/academic_repository.dart';
import 'package:promt/features/academic/domain/entities/academic_models.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';
import 'package:promt/features/prontuario/domain/entities/evolution.dart';
import 'package:promt/features/prontuario/domain/entities/treatment_plan.dart';
import 'package:promt/features/prontuario/domain/repositories/i_prontuario_repository.dart';
import 'package:promt/features/prontuario/presentation/views/treatment_plan_screen.dart';
import 'package:promt/features/users/presentation/viewmodels/user_management_viewmodel.dart';

class _FakeProceduresRepo implements IProceduresRepository {
  final List<Clinic> clinics;
  _FakeProceduresRepo([this.clinics = const []]);

  @override
  Future<List<Clinic>> getClinics({bool onlyActive = false, bool throwOnRemoteError = false}) async => clinics;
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

class _FakeAcademicRepo implements IAcademicRepository {
  final List<AcademicSemester> semesters;
  final List<StudentPair> pairs;

  _FakeAcademicRepo({required this.semesters, required this.pairs});

  @override
  Future<List<AcademicSemester>> getSemesters() async => semesters;

  @override
  Future<List<StudentPair>> getPairs({String? semesterId, String? clinicId}) async {
    return pairs.where((p) {
      if (semesterId != null && p.semesterId != semesterId) return false;
      if (clinicId != null && p.clinicId != clinicId) return false;
      return true;
    }).toList();
  }

  @override
  Future<AcademicProgressSummary> getGoalsProgress({String? semesterId, String? clinicId}) async =>
      const AcademicProgressSummary(semester: null, goals: [], pairProgress: []);

  @override
  dynamic noSuchMethod(Invocation invocation) => Future.value(null);
}

class _FakeProntuarioRepo implements IProntuarioRepository {
  final List<TreatmentPlan> plans = [];
  final List<Evolution> evolutions = [];

  @override
  Future<List<TreatmentPlan>> getTreatmentPlans(String patientId) async =>
      List<TreatmentPlan>.from(plans);

  @override
  Future<void> saveTreatmentPlan(TreatmentPlan plan, {String? studentId}) async {
    await Future<void>.delayed(const Duration(milliseconds: 20));
    plans
      ..clear()
      ..add(plan);
  }

  @override
  Future<List<Evolution>> getEvolutions(String patientId) async =>
      List<Evolution>.from(evolutions);

  @override
  Future<void> addEvolution(
    String patientId,
    String description,
    String professorId, {
    String? clinicId,
    String? studentId,
  }) async {
    evolutions.insert(
      0,
      Evolution(
        id: 'evo-${evolutions.length + 1}',
        patientId: patientId,
        studentId: (studentId != null && studentId.isNotEmpty) ? studentId : 'stu-1',
        studentName: 'Aluno Teste',
        professorId: professorId.isEmpty ? 'u-1' : professorId,
        professorName: 'Prof. Teste',
        clinicName: 'Clinica I',
        description: description,
        isSignedByProfessor: false,
        createdAt: DateTime.now(),
      ),
    );
  }

  @override
  Future<TreatmentPlan?> approveTreatmentPlan(String planId) async {
    final idx = plans.indexWhere((p) => p.id == planId);
    if (idx != -1) {
      final completedItems = plans[idx]
          .items
          .map((it) => it.status == TreatmentItemStatus.canceled
              ? it
              : it.copyWith(status: TreatmentItemStatus.completed))
          .toList();
      plans[idx] = plans[idx].copyWith(
        status: TreatmentPlanStatus.completed,
        items: completedItems,
      );
      return plans[idx];
    }
    return null;
  }

  @override
  Future<void> signEvolution(String evolutionId) async {
    final idx = evolutions.indexWhere((e) => e.id == evolutionId);
    if (idx != -1) {
      evolutions[idx] = evolutions[idx].copyWith(
        isSignedByProfessor: true,
        signedAt: DateTime.now(),
      );
    }
  }

  @override
  Future<void> deleteEvolution(String evolutionId) async {
    evolutions.removeWhere((e) => e.id == evolutionId);
  }

  @override
  Future<TreatmentPlan?> removeTreatmentItem(String planId, String itemId) async {
    final idx = plans.indexWhere((p) => p.id == planId);
    if (idx == -1) return null;
    final updated = plans[idx].copyWith(
      items: plans[idx].items.where((i) => i.id != itemId).toList(),
    );
    plans[idx] = updated;
    return updated;
  }

  @override
  Future<Map<String, dynamic>> getProntuarioSummary(String patientId) async =>
      const <String, dynamic>{};

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeAuthNotifier extends AuthViewModel {
  _FakeAuthNotifier(super.ref) {
    state = AuthState(
      user: User(
        id: 'u-1',
        name: 'Prof. Teste',
        email: 'prof@ufma.br',
        role: UserRole.professor,
      ),
    );
  }
}

void main() {
  testWidgets('Adding a procedure in TreatmentPlanScreen automatically creates pending professor signature',
      (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fakeRepo = _FakeProntuarioRepo();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prontuarioRepositoryProvider.overrideWithValue(fakeRepo),
          proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepo()),
          authViewModelProvider.overrideWith((ref) => _FakeAuthNotifier(ref)),
        ],
        child: const MaterialApp(
          home: TreatmentPlanScreen(
            patientId: 'pat-tp-1',
            patientName: 'Paciente Plano',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Abre o diálogo para adicionar procedimento
    await tester.tap(find.text('Adicionar Primeiro Procedimento'));
    await tester.pumpAndSettle();

    // Seleciona um procedimento no dropdown
    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Restauração de Resina').last);
    await tester.pumpAndSettle();

    // Preenche dente e observações
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Dente (Elemento - Opcional)'),
      '16',
    );
    await tester.enterText(
      find.widgetWithText(TextField, 'Observações Técnicas'),
      'Face oclusal',
    );
    await tester.pumpAndSettle();

    // Salva o procedimento
    await tester.tap(find.text('Adicionar ao Plano'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(find.text('Restauração de Resina'), findsOneWidget);
    expect(find.text('Face oclusal'), findsOneWidget);
    expect(fakeRepo.plans.length, 1);
    expect(fakeRepo.plans.first.items.length, 1);
    expect(fakeRepo.plans.first.items.first.toothNumber, 16);

    // Já gera automaticamente pendência de assinatura docente no mesmo card
    expect(fakeRepo.evolutions.length, 1);
    expect(fakeRepo.evolutions.first.isSignedByProfessor, isFalse);
    expect(find.text('Aguardando Assinatura'), findsOneWidget);
    expect(find.text('Assinar Procedimento'), findsOneWidget);

    // Não existe menu manual de status (Marcar Pendente/Em andamento/Concluído) — somente o ícone de lixeira
    expect(find.byType(PopupMenuButton<String>), findsNothing);
    expect(find.byIcon(Icons.delete_outline), findsOneWidget);

    // Professor assina direto no card do procedimento -> concluído automaticamente e oculta lixeira
    await tester.tap(find.text('Assinar Procedimento'));
    await tester.pumpAndSettle();

    expect(fakeRepo.evolutions.first.isSignedByProfessor, isTrue);
    expect(fakeRepo.plans.first.status, TreatmentPlanStatus.completed);
    expect(fakeRepo.plans.first.items.first.status, TreatmentItemStatus.completed);
    expect(find.text('Concluído'), findsWidgets);
    expect(find.text('Assinado pelo Professor'), findsOneWidget);
    expect(find.byIcon(Icons.delete_outline), findsNothing);
  });

  testWidgets('TreatmentPlanScreen accepts multiple comma-separated teeth (11,22,23) and shows visible error on invalid tooth', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fakeRepo = _FakeProntuarioRepo();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prontuarioRepositoryProvider.overrideWithValue(fakeRepo),
          proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepo()),
          authViewModelProvider.overrideWith((ref) => _FakeAuthNotifier(ref)),
        ],
        child: const MaterialApp(
          home: TreatmentPlanScreen(
            patientId: 'pat-tp-multi',
            patientName: 'Paciente Múltiplos Dentes',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Adicionar Primeiro Procedimento'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(DropdownButtonFormField<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Profilaxia (Limpeza)').last);
    await tester.pumpAndSettle();

    // Entrada inválida exibe mensagem visível sem precisar rolar
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Dente (Elemento - Opcional)'),
      '11,abc',
    );
    await tester.tap(find.text('Adicionar ao Plano'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Número do dente inválido: "abc"'), findsOneWidget);
    expect(fakeRepo.plans, isEmpty);

    // Múltiplos dentes separados por vírgula (11,22,23) salvam normalmente
    await tester.enterText(
      find.widgetWithText(TextFormField, 'Dente (Elemento - Opcional)'),
      '11,22,23',
    );
    await tester.tap(find.text('Adicionar ao Plano'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    await tester.pumpAndSettle();

    expect(fakeRepo.plans.length, 1);
    expect(fakeRepo.plans.first.items.length, 1);
    expect(fakeRepo.plans.first.items.first.procedureName, 'Profilaxia (Limpeza)');
    expect(fakeRepo.plans.first.items.first.toothNumber, isNull);
    expect(fakeRepo.plans.first.items.first.observation, 'Dentes: 11, 22, 23');
    expect(find.text('Profilaxia (Limpeza)'), findsOneWidget);
    expect(find.text('Dentes: 11, 22, 23'), findsOneWidget);

    // Remover pelo ícone de lixeira (com confirmação) remove o procedimento e a evolução pendente
    await tester.tap(find.byIcon(Icons.delete_outline));
    await tester.pumpAndSettle();
    expect(find.text('Remover procedimento'), findsOneWidget);
    await tester.tap(find.text('Remover'));
    await tester.pumpAndSettle();

    expect(fakeRepo.plans.first.items, isEmpty);
    expect(fakeRepo.evolutions, isEmpty);
  });

  testWidgets('AddProcedureDialog only lists students linked to the selected clinic', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final fakeRepo = _FakeProntuarioRepo();
    final clinics = [
      Clinic(id: 'cli-1', name: 'Clinica I', description: 'C1', capacity: 6),
      Clinic(id: 'cli-2', name: 'Clinica II', description: 'C2', capacity: 6),
      Clinic(id: 'cli-3', name: 'Clinica III', description: 'C3', capacity: 6),
    ];
    final users = const [
      User(id: 'u-1', name: 'Prof. Teste', email: 'prof@ufma.br', role: UserRole.professor),
      User(id: 'stu-a', name: 'Ana Clinica 1', email: 'ana@ufma.br', role: UserRole.aluno),
      User(id: 'stu-b', name: 'Bruno Clinica 1', email: 'bruno@ufma.br', role: UserRole.aluno),
      User(id: 'stu-c', name: 'Carla Clinica 2', email: 'carla@ufma.br', role: UserRole.aluno),
      User(id: 'stu-x', name: 'Diego Sem Vinculo', email: 'diego@ufma.br', role: UserRole.aluno),
    ];
    final academicRepo = _FakeAcademicRepo(
      semesters: [
        AcademicSemester(
          id: 'sem-1',
          name: '2026.2',
          startDate: DateTime(2026, 8, 1),
          endDate: DateTime(2026, 12, 20),
          isActive: true,
        ),
      ],
      pairs: const [
        StudentPair(
          id: 'pair-1',
          semesterId: 'sem-1',
          semesterName: '2026.2',
          clinicId: 'cli-1',
          clinicName: 'Clinica I',
          classGroup: 'Turma A',
          studentAId: 'stu-a',
          studentAName: 'Ana Clinica 1',
          studentBId: 'stu-b',
          studentBName: 'Bruno Clinica 1',
          displayName: 'Ana Clinica 1 / Bruno Clinica 1',
        ),
        StudentPair(
          id: 'pair-2',
          semesterId: 'sem-1',
          semesterName: '2026.2',
          clinicId: 'cli-2',
          clinicName: 'Clinica II',
          classGroup: 'Turma B',
          studentAId: 'stu-c',
          studentAName: 'Carla Clinica 2',
          displayName: 'Carla Clinica 2',
        ),
      ],
    );

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prontuarioRepositoryProvider.overrideWithValue(fakeRepo),
          proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepo(clinics)),
          academicRepositoryProvider.overrideWithValue(academicRepo),
          activeUsersLookupProvider.overrideWith((ref) async => users),
          authViewModelProvider.overrideWith((ref) => _FakeAuthNotifier(ref)),
        ],
        child: const MaterialApp(
          home: TreatmentPlanScreen(
            patientId: 'pat-tp-clinic-filter',
            patientName: 'Paciente Filtro Clinica',
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Adicionar Primeiro Procedimento'));
    await tester.pumpAndSettle();

    // Antes de selecionar clínica, orienta a selecionar a clínica
    expect(
      find.text('Selecione a clínica do atendimento para listar os alunos vinculados.'),
      findsOneWidget,
    );

    // Seleciona Clinica I
    await tester.tap(find.byWidgetPredicate(
      (w) => w is DropdownButtonFormField<String> && w.decoration.labelText == 'Clínica do Atendimento',
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clinica I').last);
    await tester.pumpAndSettle();

    // Abre dropdown de Aluno / Dupla Responsável — deve mostrar APENAS Ana e Bruno (da Clinica I)
    await tester.tap(find.byWidgetPredicate(
      (w) =>
          w is DropdownButtonFormField<String?> &&
          w.decoration.labelText == 'Aluno / Dupla Responsável (Produção Acadêmica)',
    ));
    await tester.pumpAndSettle();
    expect(find.text('Ana Clinica 1 (Dupla: Ana Clinica 1 / Bruno Clinica 1)'), findsWidgets);
    expect(find.text('Bruno Clinica 1 (Dupla: Ana Clinica 1 / Bruno Clinica 1)'), findsWidgets);
    expect(find.text('Carla Clinica 2'), findsNothing);
    expect(find.text('Diego Sem Vinculo'), findsNothing);

    // Seleciona Ana
    await tester.tap(find.text('Ana Clinica 1 (Dupla: Ana Clinica 1 / Bruno Clinica 1)').last);
    await tester.pumpAndSettle();

    // Troca para Clinica II — limpa Ana e lista APENAS Carla
    await tester.tap(find.byWidgetPredicate(
      (w) => w is DropdownButtonFormField<String> && w.decoration.labelText == 'Clínica do Atendimento',
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clinica II').last);
    await tester.pumpAndSettle();

    await tester.tap(find.byWidgetPredicate(
      (w) =>
          w is DropdownButtonFormField<String?> &&
          w.decoration.labelText == 'Aluno / Dupla Responsável (Produção Acadêmica)',
    ));
    await tester.pumpAndSettle();
    expect(find.text('Carla Clinica 2'), findsWidgets);
    expect(find.textContaining('Ana Clinica 1'), findsNothing);
    expect(find.textContaining('Bruno Clinica 1'), findsNothing);
    expect(find.text('Diego Sem Vinculo'), findsNothing);
    await tester.tap(find.text('Carla Clinica 2').last);
    await tester.pumpAndSettle();

    // Troca para Clinica III (sem alunos vinculados)
    await tester.tap(find.byWidgetPredicate(
      (w) => w is DropdownButtonFormField<String> && w.decoration.labelText == 'Clínica do Atendimento',
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Clinica III').last);
    await tester.pumpAndSettle();

    expect(
      find.text('Nenhum aluno vinculado a esta clínica na Gestão Acadêmica.'),
      findsOneWidget,
    );
  });
}
