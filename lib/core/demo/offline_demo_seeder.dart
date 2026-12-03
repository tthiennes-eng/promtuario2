import 'package:drift/drift.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:uuid/uuid.dart';

/// ID fixo (UUID v4 válido) do usuário administrador no Modo Demo Offline.
const String kDemoOfflineUserId = 'd0000000-0000-4000-8000-000000000000';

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
}

/// Prepara o ambiente do Modo Demo Offline sem pacientes pré-cadastrados,
/// garantindo apenas as 11 clínicas oficiais e a equipe acadêmica de referência
/// para que o usuário possa cadastrar pacientes teste, agendar e avaliar todo o sistema.
class OfflineDemoSeeder {
  static const _uAluno1 = '${kDemoOfflineIdPrefix}000000000101';
  static const _uAluno2 = '${kDemoOfflineIdPrefix}000000000102';
  static const _uProf1 = '${kDemoOfflineIdPrefix}000000000103';
  static const _uProf2 = '${kDemoOfflineIdPrefix}000000000104';
  static const _uCoord = '${kDemoOfflineIdPrefix}000000000105';

  /// Inicializa a sessão Demo Offline limpa (0 pacientes) com as clínicas oficiais
  /// e usuários acadêmicos de referência para os seletores de agendamento e evolução.
  static Future<void> seed(AppDatabase db) async {
    // Limpa eventuais registros demo antigos para iniciar sem pacientes cadastrados
    await cleanup(db);

    // 1. Garante que as 11 clínicas oficiais existam no cache local
    final existingClinics = await db.select(db.clinicsLocal).get();
    if (existingClinics.isEmpty) {
      for (final c in Clinic.defaultClinics()) {
        await db.into(db.clinicsLocal).insertOnConflictUpdate(
              ClinicsLocalCompanion.insert(
                id: c.id,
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
    }

    // 2. Usuários acadêmicos de referência (Dupla Responsável / Professor Supervisor)
    const demoUsers = [
      (_uAluno1, 'Mariana Costa (Aluna)', 'mariana.costa@discente.ufma.br', 'aluno'),
      (_uAluno2, 'Gabriel Nogueira (Aluno)', 'gabriel.nogueira@discente.ufma.br', 'aluno'),
      (_uProf1, 'Prof. Dr. Carlos Eduardo Matos', 'carlos.matos@ufma.br', 'professor'),
      (_uProf2, 'Profa. Dra. Fernanda Lemos', 'fernanda.lemos@ufma.br', 'professor'),
      (_uCoord, 'Profa. Dra. Patrícia Vasconcelos', 'patricia.vasconcelos@ufma.br', 'coordenador'),
    ];
    for (final u in demoUsers) {
      await db.into(db.usersLocal).insertOnConflictUpdate(
            UsersLocalCompanion.insert(
              id: u.$1,
              name: u.$2,
              email: u.$3,
              role: u.$4,
              isActive: const Value(true),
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
  }
}
