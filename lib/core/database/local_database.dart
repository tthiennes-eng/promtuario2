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
  IntColumn get queueNumber => integer().withDefault(const Constant(0))();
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

class DatabaseIntegrityReport {
  final bool isHealthy;
  final String quickCheckResult;
  final Map<String, int> tableRowCounts;

  const DatabaseIntegrityReport({
    required this.isHealthy,
    required this.quickCheckResult,
    required this.tableRowCounts,
  });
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
  static const int currentSchemaVersion = 12;

  final File? _databaseFile;

  AppDatabase([QueryExecutor? executor, File? databaseFile])
      : _databaseFile = databaseFile,
        super(executor ?? _openConnection());

  bool _lastIntegrityCheckPassed = true;
  bool get lastIntegrityCheckPassed => _lastIntegrityCheckPassed;

  bool _corruptionDetected = false;
  bool get corruptionDetected => _corruptionDetected;

  bool _migrationAbortedDueToCorruption = false;
  bool get migrationAbortedDueToCorruption => _migrationAbortedDueToCorruption;

  DatabaseIntegrityReport? _lastIntegrityReport;
  DatabaseIntegrityReport? get lastIntegrityReport => _lastIntegrityReport;

  @override
  int get schemaVersion => currentSchemaVersion;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (migrator) => migrator.createAll(),
    onUpgrade: (migrator, from, to) async {
      // HARDENING (2.2 / 3.5): Migrações estritamente incrementais e não destrutivas.
      // Nunca descarta tabelas clínicas existentes nem remove registros offline
      // pendentes de sincronização (pacientes, agendamentos, odontogramas, anamneses,
      // evoluções, itens de tratamento ou anexos).
      // Se PRAGMA quick_check detectar qualquer indício de corrupção, ABORTA a migração
      // automaticamente para proteger os dados locais e cria backup forense se houver arquivo físico.
      _dbLogger.info('Iniciando migração incremental não destrutiva SQLite v$from -> v$to.');
      final preReport = await verifyIntegrity(stage: 'pre_upgrade_v${from}_to_v$to');
      _lastIntegrityReport = preReport;
      _lastIntegrityCheckPassed = preReport.isHealthy;
      if (!preReport.isHealthy) {
        _corruptionDetected = true;
        _migrationAbortedDueToCorruption = true;
        _dbLogger.severe(
          'CORRUPÇÃO DETECTADA pré-migração v$from -> v$to (${preReport.quickCheckResult}); '
          'migração abortada automaticamente para evitar perda de dados offline.',
        );
        if (_databaseFile != null) {
          await createForensicBackupOnCorruption(_databaseFile, reason: 'pre_upgrade_v${from}_to_v$to');
        }
        return;
      }

      await _reconcileSchemaPreservingData(migrator);

      final postReport = await verifyIntegrity(stage: 'post_upgrade_v${from}_to_v$to');
      _lastIntegrityReport = postReport;
      _lastIntegrityCheckPassed = postReport.isHealthy;
      for (final entry in preReport.tableRowCounts.entries) {
        final afterCount = postReport.tableRowCounts[entry.key] ?? 0;
        if (afterCount < entry.value) {
          _dbLogger.severe(
            'ALERTA DE INTEGRIDADE: tabela "${entry.key}" tinha ${entry.value} registro(s) antes da migração e $afterCount após.',
          );
        }
      }
      _dbLogger.info('Migração incremental SQLite v$from -> v$to concluída preservando dados locais.');
    },
    beforeOpen: (details) async {
      final preOpenReport = await verifyIntegrity(stage: 'before_open_pre');
      _lastIntegrityReport = preOpenReport;
      _lastIntegrityCheckPassed = preOpenReport.isHealthy;

      if (!preOpenReport.isHealthy) {
        _corruptionDetected = true;
        _migrationAbortedDueToCorruption = true;
        _dbLogger.severe(
          'CORRUPÇÃO DETECTADA em beforeOpen (${preOpenReport.quickCheckResult}); '
          'reconciliação de schema bloqueada para preservar dados offline.',
        );
        if (_databaseFile != null) {
          await createForensicBackupOnCorruption(_databaseFile, reason: 'before_open');
        }
        return;
      }

      final migrator = createMigrator();
      if (!details.wasCreated) {
        await _reconcileSchemaPreservingData(migrator);
      }
      final report = await verifyIntegrity(stage: 'before_open');
      _lastIntegrityReport = report;
      _lastIntegrityCheckPassed = report.isHealthy;
      if (!report.isHealthy) {
        _corruptionDetected = true;
      }
    },
  );

  static final Logger _dbLogger = Logger('AppDatabase');

  /// Executa verificação de integridade (`PRAGMA quick_check`) e coleta contagem de registros
  /// por tabela existente para auditoria de preservação de dados em migrações.
  Future<DatabaseIntegrityReport> verifyIntegrity({String stage = 'manual'}) async {
    String checkMsg = 'ok';
    bool healthy = false;
    try {
      final checkRows = await customSelect('PRAGMA quick_check').get();
      final results = checkRows
          .map((r) => r.data.values.isNotEmpty ? r.data.values.first?.toString() ?? '' : '')
          .where((s) => s.isNotEmpty)
          .toList();
      checkMsg = results.isEmpty ? 'empty_quick_check_result' : results.join('; ');
      healthy = results.length == 1 && results.first.trim().toLowerCase() == 'ok';
    } catch (e) {
      checkMsg = 'error: $e';
      healthy = false;
      _dbLogger.warning('Falha ao executar PRAGMA quick_check ($stage): $e');
    }

    final counts = <String, int>{};
    for (final table in allTables) {
      final name = table.actualTableName;
      try {
        final info = await customSelect('PRAGMA table_info("$name")').get();
        if (info.isEmpty) continue;
        final row = await customSelect('SELECT COUNT(*) AS cnt FROM "$name"').getSingleOrNull();
        counts[name] = row?.read<int>('cnt') ?? 0;
      } catch (e) {
        _dbLogger.warning('Falha ao contar registros da tabela "$name" ($stage): $e');
      }
    }

    return DatabaseIntegrityReport(
      isHealthy: healthy,
      quickCheckResult: checkMsg,
      tableRowCounts: counts,
    );
  }

  static String _safeFallbackSqlLiteral(GeneratedColumn column) {
    final sqlType = column.type;
    if (sqlType == DriftSqlType.string) return "''";
    if (sqlType == DriftSqlType.bool) return '0';
    if (sqlType == DriftSqlType.int || sqlType == DriftSqlType.bigInt) return '0';
    if (sqlType == DriftSqlType.double) return '0.0';
    if (sqlType == DriftSqlType.dateTime) {
      return "CAST(strftime('%s', 'now') AS INTEGER)";
    }
    if (sqlType == DriftSqlType.blob) return "X''";
    return "''";
  }

  static String? _legacyColumnAlias(String tableName, String columnName) {
    if (tableName == 'attachments_local') {
      if (columnName == 'type') return 'category';
      if (columnName == 'local_path') return 'file_path';
      if (columnName == 'description') return 'file_name';
    }
    return null;
  }

  /// Garante de forma idempotente que todas as tabelas e colunas do schema atual existam
  /// sem jamais executar DROP destrutivo de registros existentes.
  Future<void> _reconcileSchemaPreservingData(Migrator migrator) async {
    for (final table in allTables) {
      final tableName = table.actualTableName;
      final rows = await customSelect(
        'PRAGMA table_info("$tableName")',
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
            final alias = _legacyColumnAlias(tableName, column.$name);
            if (alias != null && existingColumns.contains(alias)) {
              await customStatement(
                'UPDATE "$tableName" SET "${column.$name}" = "$alias" '
                'WHERE "${column.$name}" IS NULL AND "$alias" IS NOT NULL',
              );
            }
          } catch (e) {
            _dbLogger.warning(
              'Falha ao executar ALTER TABLE ADD COLUMN "${column.$name}" em "$tableName": $e',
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

      // Garante que colunas não-nulas adicionadas por ALTER TABLE em registros legados
      // nunca fiquem com NULL (evitando TypeError / Null check ao hidratar entidades Drift).
      await _backfillNullsInNonNullableColumns(table, existingColumns);
    }
  }

  Future<void> _backfillNullsInNonNullableColumns(
    TableInfo<Table, dynamic> table,
    Set<String> existingColumns,
  ) async {
    final tableName = table.actualTableName;
    for (final column in table.$columns) {
      if (column.$nullable) continue;
      if (!existingColumns.contains(column.$name)) continue;
      try {
        final hasNull = await customSelect(
          'SELECT 1 FROM "$tableName" WHERE "${column.$name}" IS NULL LIMIT 1',
        ).getSingleOrNull();
        if (hasNull == null) continue;

        final fallback = _safeFallbackSqlLiteral(column);
        final alias = _legacyColumnAlias(tableName, column.$name);
        if (alias != null && existingColumns.contains(alias)) {
          await customStatement(
            'UPDATE "$tableName" SET "${column.$name}" = COALESCE("$alias", $fallback) '
            'WHERE "${column.$name}" IS NULL',
          );
        } else {
          await customStatement(
            'UPDATE "$tableName" SET "${column.$name}" = $fallback '
            'WHERE "${column.$name}" IS NULL',
          );
        }
      } catch (e) {
        _dbLogger.warning(
          'Falha ao normalizar valores NULL em "$tableName"."${column.$name}": $e',
        );
      }
    }
  }

  Future<void> _rebuildTablePreservingData({
    required Migrator migrator,
    required TableInfo<Table, dynamic> table,
    required Set<String> existingColumns,
  }) async {
    if (_corruptionDetected || !_lastIntegrityCheckPassed) {
      _dbLogger.severe(
        'Reconstrução de tabela "${table.actualTableName}" bloqueada porque o banco apresenta indícios de corrupção.',
      );
      return;
    }

    final tableName = table.actualTableName;
    final countRow = await customSelect(
      'SELECT COUNT(*) AS cnt FROM "$tableName"',
    ).getSingleOrNull();
    final rowCount = countRow?.read<int>('cnt') ?? 0;

    final hasIsSyncedCol = existingColumns.contains('is_synced');
    var unsyncedBefore = 0;
    if (hasIsSyncedCol && rowCount > 0) {
      final unsyncedRow = await customSelect(
        'SELECT COUNT(*) AS cnt FROM "$tableName" WHERE "is_synced" = 0',
      ).getSingleOrNull();
      unsyncedBefore = unsyncedRow?.read<int>('cnt') ?? 0;
    }

    final backupName = '${tableName}__migrate_backup';
    final targetCols = <String>[];
    final selectExprs = <String>[];
    var matchedCount = 0;

    for (final column in table.$columns) {
      final colName = column.$name;
      final fallback = _safeFallbackSqlLiteral(column);
      final alias = _legacyColumnAlias(tableName, colName);

      if (existingColumns.contains(colName)) {
        matchedCount++;
        targetCols.add('"$colName"');
        if (column.$nullable) {
          selectExprs.add('"$colName"');
        } else if (alias != null && existingColumns.contains(alias)) {
          selectExprs.add('COALESCE("$colName", "$alias", $fallback)');
        } else {
          selectExprs.add('COALESCE("$colName", $fallback)');
        }
      } else if (alias != null && existingColumns.contains(alias)) {
        matchedCount++;
        targetCols.add('"$colName"');
        selectExprs.add(
          column.$nullable ? '"$alias"' : 'COALESCE("$alias", $fallback)',
        );
      } else if (!column.$nullable && column.defaultValue == null) {
        targetCols.add('"$colName"');
        selectExprs.add(fallback);
      }
    }

    if (rowCount > 0 && matchedCount == 0) {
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
        if (rowCount > 0) {
          await customStatement(
            'INSERT INTO "$tableName" (${targetCols.join(', ')}) '
            'SELECT ${selectExprs.join(', ')} FROM "$backupName"',
          );
          final migratedRow = await customSelect(
            'SELECT COUNT(*) AS cnt FROM "$tableName"',
          ).getSingleOrNull();
          final migratedCount = migratedRow?.read<int>('cnt') ?? 0;
          if (migratedCount < rowCount) {
            throw StateError(
              'Verificação pós-cópia falhou em "$tableName": esperado $rowCount, copiado $migratedCount.',
            );
          }
          if (unsyncedBefore > 0 &&
              table.$columns.any((c) => c.$name == 'is_synced')) {
            final migratedUnsyncedRow = await customSelect(
              'SELECT COUNT(*) AS cnt FROM "$tableName" WHERE "is_synced" = 0',
            ).getSingleOrNull();
            final unsyncedAfter = migratedUnsyncedRow?.read<int>('cnt') ?? 0;
            if (unsyncedAfter < unsyncedBefore) {
              throw StateError(
                'Verificação de dados offline pendentes falhou em "$tableName": esperado $unsyncedBefore não sincronizado(s), copiado $unsyncedAfter.',
              );
            }
          }
        }
        await customStatement('DROP TABLE "$backupName"');
      });
      _dbLogger.info(
        'Tabela "$tableName" reconstruída transacionalmente preservando $rowCount registro(s) existentes.',
      );
    } catch (e, stack) {
      _dbLogger.severe(
        'Erro ao reconstruir tabela "$tableName" com $rowCount registro(s); transação revertida para preservar dados offline: $e',
        e,
        stack,
      );
      // Rollback da transação SQLite restaura automaticamente a tabela original.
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

/// Valida a assinatura mágica "SQLite format 3\0" nos 16 primeiros bytes do arquivo.
bool hasValidSqliteHeader(File dbFile) {
  try {
    if (!dbFile.existsSync()) return false;
    final raf = dbFile.openSync(mode: FileMode.read);
    try {
      if (raf.lengthSync() < 16) return false;
      raf.setPositionSync(0);
      final header = raf.readSync(16);
      const magic = 'SQLite format 3';
      for (var i = 0; i < magic.length; i++) {
        if (header[i] != magic.codeUnitAt(i)) return false;
      }
      return header[15] == 0;
    } finally {
      raf.closeSync();
    }
  } catch (_) {
    return false;
  }
}

/// Lê o `PRAGMA user_version` diretamente do cabeçalho binário SQLite (bytes 60..63 big-endian)
/// antes de abrir a conexão, permitindo backup físico preventivo pré-migração.
int readSqliteUserVersionFromHeader(File dbFile) {
  try {
    if (!dbFile.existsSync()) return 0;
    final raf = dbFile.openSync(mode: FileMode.read);
    try {
      if (raf.lengthSync() < 64) return 0;
      raf.setPositionSync(0);
      final header = raf.readSync(64);
      // Valida assinatura "SQLite format 3\0"
      const magic = 'SQLite format 3';
      for (var i = 0; i < magic.length; i++) {
        if (header[i] != magic.codeUnitAt(i)) return 0;
      }
      if (header[15] != 0) return 0;
      return (header[60] << 24) |
          (header[61] << 16) |
          (header[62] << 8) |
          header[63];
    } finally {
      raf.closeSync();
    }
  } catch (_) {
    return 0;
  }
}

Future<void> _copySqliteAuxiliaryFiles(File dbFile, String backupPath) async {
  for (final suffix in const ['-wal', '-shm', '-journal']) {
    final aux = File('${dbFile.path}$suffix');
    if (await aux.exists()) {
      final auxBackup = await aux.copy('$backupPath$suffix');
      await _restrictPosixFilePermissions(auxBackup);
    }
  }
}

/// Cria uma cópia forense imutável (0600 em POSIX) quando há indícios de corrupção no SQLite
/// (inclusive cabeçalho inválido ou falha no PRAGMA quick_check), preservando arquivos -wal/-shm/-journal
/// sem jamais apagar ou sobrescrever o banco original.
Future<File?> createForensicBackupOnCorruption(
  File dbFile, {
  String reason = 'corruption_detected',
  int maxForensicBackups = 5,
}) async {
  try {
    if (!await dbFile.exists()) return null;
    final safeReason = reason.replaceAll(RegExp(r'[^a-zA-Z0-9_\-]'), '_');
    final timestamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final backupPath = '${dbFile.path}.corrupt_${safeReason}_$timestamp.bak';
    final backupFile = await dbFile.copy(backupPath);
    await _restrictPosixFilePermissions(backupFile);
    await _copySqliteAuxiliaryFiles(dbFile, backupPath);

    final parent = dbFile.parent;
    final baseName = p.basename(dbFile.path);
    final existing = parent
        .listSync()
        .whereType<File>()
        .where((f) {
          final name = p.basename(f.path);
          return name.startsWith('$baseName.corrupt_') && name.endsWith('.bak');
        })
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));

    if (existing.length > maxForensicBackups) {
      for (final old in existing.skip(maxForensicBackups)) {
        try {
          await old.delete();
          for (final suffix in const ['-wal', '-shm', '-journal']) {
            final aux = File('${old.path}$suffix');
            if (await aux.exists()) await aux.delete();
          }
        } catch (_) {}
      }
    }

    AppDatabase._dbLogger.severe(
      'Backup forense criado após detecção de corrupção ($safeReason): ${backupFile.path}',
    );
    return backupFile;
  } catch (e) {
    AppDatabase._dbLogger.severe('Falha ao criar backup forense do SQLite corrompido: $e');
    return null;
  }
}

/// Cria backup físico com permissão restrita (0600 em POSIX) antes de upgrades de schema,
/// mantendo no máximo [maxBackupsToKeep] snapshots mais recentes.
/// Caso o arquivo existente possua cabeçalho SQLite corrompido, cria backup forense preventivo.
Future<File?> createPreMigrationBackupIfNeeded(
  File dbFile, {
  int targetVersion = AppDatabase.currentSchemaVersion,
  int maxBackupsToKeep = 3,
}) async {
  try {
    if (!await dbFile.exists()) return null;
    final length = await dbFile.length();
    if (length >= 16 && !hasValidSqliteHeader(dbFile)) {
      return await createForensicBackupOnCorruption(dbFile, reason: 'invalid_header');
    }

    final existingVersion = readSqliteUserVersionFromHeader(dbFile);
    if (existingVersion <= 0 || existingVersion >= targetVersion) {
      return null;
    }

    final timestamp = DateTime.now().toUtc().millisecondsSinceEpoch;
    final backupPath = '${dbFile.path}.pre_mig_v${existingVersion}_to_v${targetVersion}_$timestamp.bak';
    final backupFile = await dbFile.copy(backupPath);
    await _restrictPosixFilePermissions(backupFile);

    // Copia também arquivos auxiliares (-wal, -shm, -journal) para permitir recuperação completa
    await _copySqliteAuxiliaryFiles(dbFile, backupPath);

    // Retém somente os backups mais recentes para evitar acúmulo ilimitado em disco
    final parent = dbFile.parent;
    final baseName = p.basename(dbFile.path);
    final existingBackups = parent
        .listSync()
        .whereType<File>()
        .where((f) {
          final name = p.basename(f.path);
          return name.startsWith('$baseName.pre_mig_') && name.endsWith('.bak');
        })
        .toList()
      ..sort((a, b) => b.path.compareTo(a.path));

    if (existingBackups.length > maxBackupsToKeep) {
      for (final old in existingBackups.skip(maxBackupsToKeep)) {
        try {
          await old.delete();
          for (final suffix in const ['-wal', '-shm', '-journal']) {
            final aux = File('${old.path}$suffix');
            if (await aux.exists()) await aux.delete();
          }
        } catch (_) {}
      }
    }

    AppDatabase._dbLogger.info(
      'Backup físico pré-migração (v$existingVersion -> v$targetVersion) salvo em: ${backupFile.path}',
    );
    return backupFile;
  } catch (e) {
    AppDatabase._dbLogger.warning('Não foi possível criar backup físico pré-migração: $e');
    return null;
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
    await createPreMigrationBackupIfNeeded(file);
    await _restrictPosixFilePermissions(file);
    return NativeDatabase(
      file,
      setup: (rawDb) {
        try {
          rawDb.execute('PRAGMA journal_mode = WAL;');
          rawDb.execute('PRAGMA synchronous = FULL;');
          rawDb.execute('PRAGMA busy_timeout = 5000;');
        } catch (_) {}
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
