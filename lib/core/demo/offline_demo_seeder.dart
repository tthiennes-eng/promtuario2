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

/// Prepara o ambiente do Modo Demo Offline limpo (sem pacientes nem usuários pré-cadastrados),
/// garantindo apenas as 11 clínicas oficiais para que o usuário cadastre seus próprios
/// pacientes e equipe de teste livremente.
class OfflineDemoSeeder {
  /// Inicializa a sessão Demo Offline limpa (0 pacientes e 0 alunos/professores pré-cadastrados),
  /// garantindo apenas as 11 clínicas oficiais no cache local.
  static Future<void> seed(AppDatabase db) async {
    // Limpa eventuais registros demo antigos para iniciar completamente zerado
    await cleanup(db);

    // Garante que as 11 clínicas oficiais existam no cache local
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
