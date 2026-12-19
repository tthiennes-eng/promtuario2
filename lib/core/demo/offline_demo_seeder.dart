import 'package:drift/drift.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:uuid/uuid.dart';

/// ID fixo (UUID v4 válido) do usuário administrador no Modo Demo Offline.
const String kDemoOfflineUserId = 'd0000000-0000-4000-8000-000000000000';

/// ID fixo (UUID v4 válido) do usuário aluno no Modo Demo Offline.
const String kDemoOfflineStudentUserId = 'd0000000-0000-4000-8000-000000000001';

/// ID fixo de paciente exemplo criado apenas no Modo Demo Offline do perfil Aluno
/// (pois o aluno não pode cadastrar novos pacientes, apenas preencher fichas clínicas).
const String kDemoOfflineSamplePatientId = 'd0000000-0000-4000-8000-000000000101';

/// Prefixo exclusivo de todos os IDs gerados para o Modo Demo Offline.
/// Permite isolar a sessão de testes e limpar integralmente os dados teste ao sair
/// ou fazer login real, preservando quaisquer dados reais do banco local.
const String kDemoOfflineIdPrefix = 'd0000000-0000-4000-8000-';

/// Controlador global leve que indica se o aplicativo está em Modo Demo Offline.
/// Quando ativo, o `ApiClient` rejeita chamadas HTTP imediatamente (sem timeout nem 401)
/// e os repositórios operam diretamente sobre o banco SQLite local isolado por prefixo demo.
class OfflineDemoSession {
  static bool isActive = false;
  static const _uuid = Uuid();

  static bool isDemoId(String? id) =>
      id != null && id.startsWith(kDemoOfflineIdPrefix);

  static bool isDemoUserId(String? id) =>
      id == kDemoOfflineUserId || id == kDemoOfflineStudentUserId;

  /// Gera um UUID v4 válido com o prefixo de demo para isolamento e limpeza automática ao sair.
  static String newDemoUuid() {
    final tail = _uuid.v4().split('-').last;
    return '$kDemoOfflineIdPrefix$tail';
  }

  static User createDemoUser() => const User(
        id: kDemoOfflineUserId,
        name: 'Usuário Demo (Offline)',
        email: 'demo.offline@sigodonto.ufma.br',
        role: UserRole.admin,
        isActive: true,
      );

  static User createDemoStudentUser() => const User(
        id: kDemoOfflineStudentUserId,
        name: 'Aluno Padrão (Offline)',
        email: 'aluno@odontoclinica.edu.br',
        role: UserRole.aluno,
        isActive: true,
      );
}

/// Prepara o ambiente do Modo Demo Offline limpo (sem pacientes nem usuários pré-cadastrados),
/// garantindo apenas as 11 clínicas oficiais para que o usuário cadastre seus próprios
/// pacientes e equipe de teste livremente.
class OfflineDemoSeeder {
  /// Inicializa a sessão Demo Offline limpa (0 pacientes e 0 alunos/professores pré-cadastrados
  /// para Admin; 1 paciente exemplo quando aberto como Aluno para permitir testar fichas clínicas),
  /// garantindo as 11 clínicas oficiais no cache local.
  static Future<void> seed(AppDatabase db, {UserRole forRole = UserRole.admin}) async {
    // Limpa eventuais registros demo antigos para iniciar completamente zerado
    await cleanup(db);

    // Garante as 11 clínicas oficiais isoladas sob UUIDs de demonstração para nunca
    // sobrescrever ou contaminar clínicas reais já em cache no dispositivo.
    final defaults = Clinic.defaultClinics();
    for (int i = 0; i < defaults.length; i++) {
      final c = defaults[i];
      final demoClinicId =
          '${kDemoOfflineIdPrefix}000000000${(201 + i).toString().padLeft(3, '0')}';
      await db.into(db.clinicsLocal).insertOnConflictUpdate(
            ClinicsLocalCompanion.insert(
              id: demoClinicId,
              name: c.name,
              description: Value(c.description),
              location: Value(c.location),
              capacity: Value(c.capacity),
              isActive: Value(c.isActive),
              startHour: Value(c.startHour),
              endHour: Value(c.endHour),
              slotDurationMinutes: Value(c.slotDurationMinutes),
            ),
          );
    }

    if (forRole == UserRole.aluno) {
      await db.into(db.patientsLocal).insertOnConflictUpdate(
            PatientsLocalCompanion.insert(
              id: kDemoOfflineSamplePatientId,
              fullName: 'Paciente Exemplo (Demo Aluno)',
              cpf: '000.000.000-00',
              prontuarioCode: const Value('PR-A7K9M2'),
              registrationOrder: const Value(1),
              birthDate: DateTime(1995, 5, 15),
              phone: const Value('(98) 99999-0000'),
              gender: const Value('F'),
              createdAt: DateTime.now(),
              isSynced: const Value(true),
            ),
          );
    }
  }

  /// Remove apenas os registros do Modo Demo Offline, preservando quaisquer
  /// dados reais sincronizados anteriormente no dispositivo.
  static Future<void> cleanup(AppDatabase db) async {
    const likePrefix = '$kDemoOfflineIdPrefix%';

    await (db.delete(db.appointmentsLocal)
          ..where((t) => t.id.like(likePrefix) | t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.waitListLocal)
          ..where((t) => t.id.like(likePrefix) | t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.odontogramLocal)
          ..where((t) =>
              t.patientId.like(likePrefix) |
              t.patientId.like('%$kDemoOfflineIdPrefix%')))
        .go();
    await (db.delete(db.anamneseLocal)
          ..where((t) => t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.evolutionsLocal)
          ..where((t) => t.id.like(likePrefix) | t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.treatmentItemsLocal)
          ..where((t) => t.id.like(likePrefix) | t.planId.like(likePrefix)))
        .go();
    await (db.delete(db.attachmentsLocal)
          ..where((t) => t.id.like(likePrefix) | t.patientId.like(likePrefix)))
        .go();
    await (db.delete(db.patientsLocal)..where((t) => t.id.like(likePrefix))).go();
    await (db.delete(db.usersLocal)..where((t) => t.id.like(likePrefix))).go();
    await (db.delete(db.clinicsLocal)..where((t) => t.id.like(likePrefix))).go();
    await (db.delete(db.auditLocal)
          ..where((t) =>
              t.resourceId.like(likePrefix) |
              t.resourceId.like('%$kDemoOfflineIdPrefix%')))
        .go();
  }
}
