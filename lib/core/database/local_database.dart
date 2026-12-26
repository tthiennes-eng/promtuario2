import 'dart:io';
import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:logging/logging.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../security/offline_policy.dart';

part 'local_database.g.dart';

@DataClassName('ClinicLocalData')
class ClinicsLocal extends Table {
  TextColumn get id => text()();
  TextColumn get name => text().withLength(min: 1, max: 255)();
  TextColumn get description => text().nullable()();
  TextColumn get location => text().nullable()();
  IntColumn get capacity => integer().withDefault(const Constant(1))();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();
  IntColumn get startHour => integer().withDefault(const Constant(8))();
  IntColumn get endHour => integer().withDefault(const Constant(18))();
  IntColumn get slotDurationMinutes => integer().withDefault(const Constant(60))();
  TextColumn get metadataJson => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

@DataClassName('PatientLocalData')
class PatientsLocal extends Table {
  TextColumn get id => text()();
  TextColumn get fullName => text()();
  TextColumn get socialName => text().nullable()();
  TextColumn get cpf => text()();
  TextColumn get susNumber => text().nullable()();
  TextColumn get prontuarioCode => text().nullable()();
  IntColumn get registrationOrder => integer().nullable()();
  DateTimeColumn get birthDate => dateTime()();
  TextColumn get email => text().nullable()();
  TextColumn get phone => text().nullable()();
  TextColumn get gender => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  BoolColumn get lgpdConsent => boolean().withDefault(const Constant(false))();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
  TextColumn get street => text().nullable()();
  TextColumn get number => text().nullable()();
  TextColumn get complement => text().nullable()();
  TextColumn get neighborhood => text().nullable()();
  TextColumn get city => text().nullable()();
  TextColumn get state => text().nullable()();
  TextColumn get zipCode => text().nullable()();

  @override
  Set<Column> get primaryKey => {id};
}

class UsersLocal extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get email => text()();
  TextColumn get role => text()();
  BoolColumn get isActive => boolean().withDefault(const Constant(true))();

  @override
  Set<Column> get primaryKey => {id};
}

class AttachmentsLocal extends Table {
  TextColumn get id => text()();
  TextColumn get patientId => text()();
  TextColumn get localPath => text().nullable()();
  TextColumn get type => text()();
  TextColumn get description => text().nullable()();
  TextColumn get responsiblePair => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
  BoolColumn get pendingDeletion => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

class AuditLocal extends Table {
  IntColumn get id => integer().autoIncrement()();
  TextColumn get resourceId => text()();
  TextColumn get action => text()();
  DateTimeColumn get timestamp => dateTime()();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();
}

class AppointmentsLocal extends Table {
  TextColumn get id => text()();
  TextColumn get patientId => text().withDefault(const Constant(''))();
  TextColumn get patientName => text()();
  TextColumn get doctorId => text().withDefault(const Constant(''))();
  TextColumn get doctorName => text().withDefault(const Constant(''))();
  TextColumn get studentId => text().nullable()();
  TextColumn get studentName => text().nullable()();
  TextColumn get professorId => text().nullable()();
  TextColumn get professorName => text().nullable()();
  DateTimeColumn get startTime => dateTime()();
  DateTimeColumn get endTime => dateTime()();
  DateTimeColumn get arrivalTime => dateTime().nullable()();
  DateTimeColumn get actualStartTime => dateTime().nullable()();
  DateTimeColumn get actualEndTime => dateTime().nullable()();
  TextColumn get status => text()();
  TextColumn get procedureName => text().nullable()();
  TextColumn get notes => text().nullable()();
  TextColumn get clinicId => text().withDefault(const Constant(''))();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

class WaitListLocal extends Table {
  TextColumn get id => text()();
  TextColumn get patientId => text()();
  TextColumn get patientName => text()();
  TextColumn get clinicId => text()();
  TextColumn get priority => text()();
  TextColumn get specialty => text()();
  TextColumn get observation => text().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

class OdontogramLocal extends Table {
  TextColumn get patientId => text()();
  TextColumn get dataJson => text()();
  TextColumn get responsiblePair => text().nullable()();
  DateTimeColumn get lastUpdated => dateTime()();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {patientId};
}

class AnamneseLocal extends Table {
  TextColumn get patientId => text()();
  TextColumn get responsesJson => text()();
  TextColumn get responsiblePair => text().nullable()();
  DateTimeColumn get lastUpdated => dateTime()();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {patientId};
}

class EvolutionsLocal extends Table {
  TextColumn get id => text()();
  TextColumn get patientId => text()();
  TextColumn get studentId => text().nullable()();
  TextColumn get studentName => text().nullable()();
  TextColumn get professorId => text().nullable()();
  TextColumn get professorName => text().nullable()();
  TextColumn get description => text()();
  BoolColumn get isSignedByProfessor => boolean().withDefault(const Constant(false))();
  DateTimeColumn get signedAt => dateTime().nullable()();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get clinicId => text().nullable()();
  TextColumn get clinicName => text().nullable()();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

class TreatmentItemsLocal extends Table {
  TextColumn get id => text()();
  TextColumn get planId => text()();
  TextColumn get procedureName => text()();
  IntColumn get toothNumber => integer().nullable()();
  TextColumn get status => text()();
  BoolColumn get isSynced => boolean().withDefault(const Constant(false))();

  @override
  Set<Column> get primaryKey => {id};
}

@DriftDatabase(tables: [
  ClinicsLocal,
  PatientsLocal,
  UsersLocal,
  AttachmentsLocal,
  AuditLocal,
  AppointmentsLocal,
  WaitListLocal,
  OdontogramLocal,
  AnamneseLocal,
  EvolutionsLocal,
  TreatmentItemsLocal,
])
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor]) : super(executor ?? _openConnection());

  @override
  int get schemaVersion => 11;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) => migrator.createAll(),
    onUpgrade: (migrator, from, to) async {
      if (from < 6) {
        // Limpeza única do cache local de pacientes, agendamentos e registros vinculados.
        final tablesToClear = <TableInfo<Table, dynamic>>[
          patientsLocal,
          appointmentsLocal,
          waitListLocal,
          odontogramLocal,
          anamneseLocal,
          evolutionsLocal,
          attachmentsLocal,
          treatmentItemsLocal,
        ];
        for (final table in tablesToClear) {
          await migrator.deleteTable(table.actualTableName);
        }
      }
      await migrator.createAll();
      if (from < 8) {
        await customStatement(
          "DELETE FROM appointments_local WHERE patient_id IN (SELECT id FROM patients_local WHERE REPLACE(LOWER(full_name), ' ', '') LIKE '%testecadastro%') OR REPLACE(LOWER(patient_name), ' ', '') LIKE '%testecadastro%'",
        );
        await customStatement(
          "DELETE FROM wait_list_local WHERE patient_id IN (SELECT id FROM patients_local WHERE REPLACE(LOWER(full_name), ' ', '') LIKE '%testecadastro%') OR REPLACE(LOWER(patient_name), ' ', '') LIKE '%testecadastro%'",
        );
        await customStatement(
          "DELETE FROM patients_local WHERE REPLACE(LOWER(full_name), ' ', '') LIKE '%testecadastro%'",
        );
      }
    },
    beforeOpen: (details) async {
      final migrator = createMigrator();
      for (final table in allTables) {
        final rows = await customSelect(
          'PRAGMA table_info("${table.actualTableName}")',
        ).get();
        if (rows.isEmpty) {
          await migrator.createTable(table);
          continue;
        }
        final existingColumns = rows
            .map((row) => row.read<String>('name'))
            .toSet();
        final missingColumns = table.$columns
            .where((c) => !existingColumns.contains(c.$name))
            .toList();
        if (missingColumns.isNotEmpty) {
          var needsRebuild = false;
          for (final column in missingColumns) {
            try {
              await migrator.addColumn(table, column);
              existingColumns.add(column.$name);
            } catch (e) {
              _dbLogger.warning(
                'Falha ao executar ALTER TABLE ADD COLUMN "${column.$name}" em "${table.actualTableName}": $e',
              );
              needsRebuild = true;
            }
          }

          if (needsRebuild) {
            await _rebuildTablePreservingData(
              migrator: migrator,
              table: table,
              existingColumns: existingColumns,
            );
          }
        }
      }
    },
  );

  static final Logger _dbLogger = Logger('AppDatabase');

  Future<void> _rebuildTablePreservingData({
    required Migrator migrator,
    required TableInfo<Table, dynamic> table,
    required Set<String> existingColumns,
  }) async {
    final tableName = table.actualTableName;
    final countRow = await customSelect(
      'SELECT COUNT(*) AS cnt FROM "$tableName"',
    ).getSingleOrNull();
    final rowCount = countRow?.read<int>('cnt') ?? 0;

    if (rowCount == 0) {
      await migrator.deleteTable(tableName);
      await migrator.createTable(table);
      return;
    }

    final backupName = '${tableName}__migrate_backup';
    final commonColumns = table.$columns
        .map((c) => c.$name)
        .where(existingColumns.contains)
        .toList();

    if (commonColumns.isEmpty) {
      _dbLogger.severe(
        'Tabela "$tableName" possui $rowCount registro(s) e nenhuma coluna compatível; migração destrutiva abortada para preservar dados offline.',
      );
      return;
    }

    try {
      await transaction(() async {
        await customStatement('DROP TABLE IF EXISTS "$backupName"');
        await customStatement('ALTER TABLE "$tableName" RENAME TO "$backupName"');
        await migrator.createTable(table);
        final colsCsv = commonColumns.map((c) => '"$c"').join(', ');
        await customStatement(
          'INSERT INTO "$tableName" ($colsCsv) SELECT $colsCsv FROM "$backupName"',
        );
        await customStatement('DROP TABLE "$backupName"');
      });
      _dbLogger.info(
        'Tabela "$tableName" reconstruída preservando $rowCount registro(s) existentes.',
      );
    } catch (e, stack) {
      _dbLogger.severe(
        'Erro ao reconstruir tabela "$tableName" com $rowCount registro(s); mantendo tabela original para não perder dados offline: $e',
        e,
        stack,
      );
      // Transaction rollback already restores the original table name on SQLite.
    }
  }

  /// Limpa sempre `usersLocal` (evitando vazamento de e-mails da equipe entre sessões)
  /// e limpa registros PHI sincronizados (`isSynced == true`, ou todos quando `clearAll: true`).
  Future<void> clearSyncedUserCache({bool clearAll = false}) async {
    await transaction(() async {
      await delete(usersLocal).go();

      if (clearAll) {
        await delete(patientsLocal).go();
        await delete(appointmentsLocal).go();
        await delete(waitListLocal).go();
        await delete(odontogramLocal).go();
        await delete(anamneseLocal).go();
        await delete(evolutionsLocal).go();
        await delete(attachmentsLocal).go();
        await delete(treatmentItemsLocal).go();
        await delete(auditLocal).go();
      } else {
        await (delete(patientsLocal)..where((t) => t.isSynced.equals(true))).go();
        await (delete(appointmentsLocal)..where((t) => t.isSynced.equals(true))).go();
        await (delete(waitListLocal)..where((t) => t.isSynced.equals(true))).go();
        await (delete(odontogramLocal)..where((t) => t.isSynced.equals(true))).go();
        await (delete(anamneseLocal)..where((t) => t.isSynced.equals(true))).go();
        await (delete(evolutionsLocal)..where((t) => t.isSynced.equals(true))).go();
        await (delete(attachmentsLocal)
              ..where((t) =>
                  t.isSynced.equals(true) & t.pendingDeletion.equals(false)))
            .go();
        await (delete(treatmentItemsLocal)..where((t) => t.isSynced.equals(true))).go();
        await (delete(auditLocal)..where((t) => t.isSynced.equals(true))).go();
      }
    });
  }

  /// Indica se existem registros reais não sincronizados no banco SQLite local.
  Future<bool> hasUnsyncedLocalData() async {
    const demoLike = 'd0000000-0000-4000-8000-%';
    const demoContains = '%d0000000-0000-4000-8000-%';
    if ((await (select(patientsLocal)
              ..where((t) => t.isSynced.equals(false) & t.id.like(demoLike).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    if ((await (select(appointmentsLocal)
              ..where((t) => t.isSynced.equals(false) & t.id.like(demoLike).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    if ((await (select(waitListLocal)
              ..where((t) => t.isSynced.equals(false) & t.id.like(demoLike).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    if ((await (select(odontogramLocal)
              ..where((t) =>
                  t.isSynced.equals(false) & t.patientId.like(demoContains).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    if ((await (select(anamneseLocal)
              ..where((t) => t.isSynced.equals(false) & t.patientId.like(demoLike).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    if ((await (select(evolutionsLocal)
              ..where((t) => t.isSynced.equals(false) & t.id.like(demoLike).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    if ((await (select(attachmentsLocal)
              ..where((t) =>
                  (t.isSynced.equals(false) | t.pendingDeletion.equals(true)) &
                  t.id.like(demoLike).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    if ((await (select(treatmentItemsLocal)
              ..where((t) => t.isSynced.equals(false) & t.id.like(demoLike).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    if ((await (select(auditLocal)
              ..where((t) => t.isSynced.equals(false) & t.resourceId.like(demoLike).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    if ((await (select(clinicsLocal)
              ..where((t) =>
                  t.metadataJson.like('%"_pendingSync":true%') &
                  t.id.like(demoLike).not())
              ..limit(1))
            .get())
        .isNotEmpty) {
      return true;
    }
    return false;
  }
}

Future<void> _restrictPosixFilePermissions(File file) async {
  if (!(Platform.isLinux || Platform.isMacOS)) return;
  try {
    if (!await file.exists()) {
      await file.create(recursive: true);
    }
    await Process.run('chmod', ['600', file.path]);
    for (final suffix in const ['-wal', '-shm', '-journal']) {
      final aux = File('${file.path}$suffix');
      if (await aux.exists()) {
        await Process.run('chmod', ['600', aux.path]);
      }
    }
  } catch (_) {
    // Best-effort on POSIX filesystems that support chmod.
  }
}

LazyDatabase _openConnection() {
  return LazyDatabase(() async {
    if (!OfflinePolicy.isOfflineModeEnabled) {
      // Em celulares (Android/iOS), o modo offline é desativado: remove eventual db.sqlite legado
      // e nunca grava banco de dados em disco.
      await OfflinePolicy.purgeMobileLocalArtifacts();
      return NativeDatabase.memory();
    }
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'db.sqlite'));
    await _restrictPosixFilePermissions(file);
    return NativeDatabase(
      file,
      setup: (rawDb) {
        // Best-effort re-harden permissions once SQLite initializes journal/WAL files.
        _restrictPosixFilePermissions(file);
      },
    );
  });
}

final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase();
  ref.onDispose(() => db.close());
  return db;
});
