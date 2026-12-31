import 'dart:io';
import 'package:dio/dio.dart';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/agenda/data/repositories/appointment_repository.dart';
// ignore: depend_on_referenced_packages
import 'package:sqlite3/sqlite3.dart' as sqlite;

void main() {
  group('ETAPA 2 — SQLite non-destructive migrations & integrity (2.2)', () {
    test('Upgrading SQLite from legacy v5 to v11 preserves ALL unsynced clinical records and creates pre-migration backup', () async {
      final tempDir = await Directory.systemTemp.createTemp('sigodonto_sqlite_mig_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File(p.join(tempDir.path, 'db.sqlite'));

      // 1) Cria um banco SQLite legado na versão 5 (faltando colunas novas e com dados offline não sincronizados)
      final raw = sqlite.sqlite3.open(dbFile.path);
      try {
        raw.execute('PRAGMA user_version = 5;');
        raw.execute('''
          CREATE TABLE patients_local (
            id TEXT NOT NULL PRIMARY KEY,
            full_name TEXT NOT NULL,
            cpf TEXT NOT NULL,
            birth_date INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');
        raw.execute('''
          CREATE TABLE appointments_local (
            id TEXT NOT NULL PRIMARY KEY,
            patient_id TEXT NOT NULL,
            patient_name TEXT,
            clinic_id TEXT NOT NULL,
            doctor_id TEXT NOT NULL,
            start_time INTEGER NOT NULL,
            end_time INTEGER NOT NULL,
            status TEXT NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');
        raw.execute('''
          CREATE TABLE evolutions_local (
            id TEXT NOT NULL PRIMARY KEY,
            patient_id TEXT NOT NULL,
            description TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');
        raw.execute('''
          CREATE TABLE odontogram_local (
            patient_id TEXT NOT NULL PRIMARY KEY,
            data_json TEXT NOT NULL,
            last_updated INTEGER NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');
        raw.execute('''
          CREATE TABLE anamnese_local (
            patient_id TEXT NOT NULL PRIMARY KEY,
            responses_json TEXT NOT NULL,
            last_updated INTEGER NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');
        raw.execute('''
          CREATE TABLE attachments_local (
            id TEXT NOT NULL PRIMARY KEY,
            patient_id TEXT NOT NULL,
            file_name TEXT NOT NULL,
            file_path TEXT NOT NULL,
            category TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');
        raw.execute('''
          CREATE TABLE treatment_items_local (
            id TEXT NOT NULL PRIMARY KEY,
            plan_id TEXT NOT NULL,
            procedure_name TEXT NOT NULL,
            status TEXT NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');
        raw.execute('''
          CREATE TABLE wait_list_local (
            id TEXT NOT NULL PRIMARY KEY,
            patient_id TEXT NOT NULL,
            patient_name TEXT NOT NULL,
            clinic_id TEXT NOT NULL,
            priority TEXT NOT NULL,
            specialty TEXT NOT NULL,
            created_at INTEGER NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');

        final nowSec = DateTime.utc(2026, 12, 1).millisecondsSinceEpoch ~/ 1000;
        raw.execute(
          "INSERT INTO patients_local (id, full_name, cpf, birth_date, created_at, is_synced) VALUES "
          "('pat-offline-1', 'Maria Offline', '52998224725', $nowSec, $nowSec, 0), "
          "('pat-offline-2', 'Teste Cadastro Real', '39053344705', $nowSec, $nowSec, 0);",
        );
        raw.execute(
          "INSERT INTO appointments_local (id, patient_id, patient_name, clinic_id, doctor_id, start_time, end_time, status, is_synced) VALUES "
          "('apt-offline-1', 'pat-offline-1', 'Maria Offline', 'cli-1', 'doc-1', $nowSec, ${nowSec + 3600}, 'scheduled', 0);",
        );
        raw.execute(
          "INSERT INTO evolutions_local (id, patient_id, description, created_at, is_synced) VALUES "
          "('evo-offline-1', 'pat-offline-1', 'Evolução clínica offline crítica', $nowSec, 0);",
        );
        raw.execute(
          "INSERT INTO odontogram_local (patient_id, data_json, last_updated, is_synced) VALUES "
          "('pat-offline-1', '{\"16\":{\"O\":\"restored\"}}', $nowSec, 0);",
        );
        raw.execute(
          "INSERT INTO anamnese_local (patient_id, responses_json, last_updated, is_synced) VALUES "
          "('pat-offline-1', '{\"alergia\":\"dipirona\"}', $nowSec, 0);",
        );
        raw.execute(
          "INSERT INTO attachments_local (id, patient_id, file_name, file_path, category, created_at, is_synced) VALUES "
          "('att-offline-1', 'pat-offline-1', 'rx1.png', '/tmp/rx1.png', 'radiografia', $nowSec, 0);",
        );
        raw.execute(
          "INSERT INTO treatment_items_local (id, plan_id, procedure_name, status, is_synced) VALUES "
          "('item-offline-1', 'plan-offline-1', 'Restauração', 'pending', 0);",
        );
        raw.execute(
          "INSERT INTO wait_list_local (id, patient_id, patient_name, clinic_id, priority, specialty, created_at, is_synced) VALUES "
          "('wl-offline-1', 'pat-offline-1', 'Maria Offline', 'cli-1', 'normal', 'Dentística', $nowSec, 0);",
        );
      } finally {
        raw.close();
      }

      // 2) Verifica leitura do user_version no header SQLite e criação do backup preventivo pré-migração
      expect(readSqliteUserVersionFromHeader(dbFile), 5);
      final backup = await createPreMigrationBackupIfNeeded(dbFile);
      expect(backup, isNotNull);
      expect(await backup!.exists(), isTrue);

      // 3) Abre via AppDatabase (aciona onUpgrade v5 -> v11 + beforeOpen + verifyIntegrity)
      final db = AppDatabase(NativeDatabase(dbFile));
      addTearDown(() => db.close());

      final patients = await db.select(db.patientsLocal).get();
      final appointments = await db.select(db.appointmentsLocal).get();
      final evolutions = await db.select(db.evolutionsLocal).get();
      final odontograms = await db.select(db.odontogramLocal).get();
      final anamneses = await db.select(db.anamneseLocal).get();
      final attachments = await db.select(db.attachmentsLocal).get();
      final treatmentItems = await db.select(db.treatmentItemsLocal).get();
      final waitLists = await db.select(db.waitListLocal).get();

      // Nenhum dado clínico offline foi descartado na atualização v5 -> v11
      expect(patients.map((p) => p.id), containsAll(['pat-offline-1', 'pat-offline-2']));
      expect(patients.every((p) => !p.isSynced), isTrue);
      expect(appointments.map((a) => a.id), ['apt-offline-1']);
      expect(evolutions.map((e) => e.id), ['evo-offline-1']);
      expect(odontograms.map((o) => o.patientId), ['pat-offline-1']);
      expect(anamneses.map((a) => a.patientId), ['pat-offline-1']);
      expect(attachments.map((a) => a.id), ['att-offline-1']);
      expect(attachments.first.type, 'radiografia');
      expect(attachments.first.localPath, '/tmp/rx1.png');
      expect(attachments.first.pendingDeletion, isFalse);
      expect(treatmentItems.map((t) => t.id), ['item-offline-1']);
      expect(waitLists.map((w) => w.id), ['wl-offline-1']);

      // Verifica integridade estrutural e sinalização de dados pendentes de sincronização
      expect(db.lastIntegrityCheckPassed, isTrue);
      expect(await db.hasUnsyncedLocalData(), isTrue);
      final report = await db.verifyIntegrity();
      expect(report.isHealthy, isTrue);
      expect(report.tableRowCounts['patients_local'], 2);
      expect(report.tableRowCounts['appointments_local'], 1);
      expect(report.tableRowCounts['evolutions_local'], 1);
      expect(report.tableRowCounts['treatment_items_local'], 1);

      // user_version agora atualizado para v11; backup subsequente não recria cópia desnecessária
      await db.close();
      expect(readSqliteUserVersionFromHeader(dbFile), AppDatabase.currentSchemaVersion);
      expect(await createPreMigrationBackupIfNeeded(dbFile), isNull);
    });

    test('Backup rotation keeps only maxBackupsToKeep snapshots and v7->v11 never auto-deletes patient records', () async {
      final tempDir = await Directory.systemTemp.createTemp('sigodonto_sqlite_rot_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File(p.join(tempDir.path, 'db.sqlite'));
      final raw = sqlite.sqlite3.open(dbFile.path);
      try {
        raw.execute('PRAGMA user_version = 7;');
        final nowSec = DateTime.utc(2026, 12, 1).millisecondsSinceEpoch ~/ 1000;
        raw.execute('''
          CREATE TABLE patients_local (
            id TEXT NOT NULL PRIMARY KEY,
            full_name TEXT NOT NULL,
            cpf TEXT NOT NULL,
            birth_date INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');
        raw.execute(
          "INSERT INTO patients_local (id, full_name, cpf, birth_date, created_at, is_synced) VALUES "
          "('pat-v7-1', 'TesteCadastro Paciente', '11144477735', $nowSec, $nowSec, 0);",
        );
      } finally {
        raw.close();
      }

      // Cria 5 backups em sequência com retenção = 3
      for (var i = 0; i < 5; i++) {
        await createPreMigrationBackupIfNeeded(dbFile, maxBackupsToKeep: 3);
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      final backups = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).endsWith('.bak'))
          .toList();
      expect(backups.length, lessThanOrEqualTo(3));

      // Abre banco v7 -> v11 e valida que nenhum paciente foi apagado automaticamente
      final db = AppDatabase(NativeDatabase(dbFile));
      addTearDown(() => db.close());
      final patients = await db.select(db.patientsLocal).get();
      expect(patients.map((e) => e.id), ['pat-v7-1']);
      expect(patients.first.fullName, 'TesteCadastro Paciente');
    });

    test('Corrupted SQLite header triggers forensic backup instead of silent ignore', () async {
      final tempDir = await Directory.systemTemp.createTemp('sigodonto_sqlite_corrupt_hdr_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File(p.join(tempDir.path, 'db.sqlite'));
      await dbFile.writeAsBytes(List<int>.filled(128, 0xFF));
      await File('${dbFile.path}-wal').writeAsString('wal-bytes');
      await File('${dbFile.path}-shm').writeAsString('shm-bytes');

      expect(hasValidSqliteHeader(dbFile), isFalse);
      final forensic = await createPreMigrationBackupIfNeeded(dbFile);
      expect(forensic, isNotNull);
      expect(p.basename(forensic!.path), contains('.corrupt_invalid_header_'));
      expect(await forensic.exists(), isTrue);
      expect(await File('${forensic.path}-wal').exists(), isTrue);
      expect(await File('${forensic.path}-shm').exists(), isTrue);
      // Arquivo original preservado intacto
      expect(await dbFile.exists(), isTrue);
    });

    test('Corrupted B-tree page detected by PRAGMA quick_check aborts upgrade and creates forensic backup', () async {
      final tempDir = await Directory.systemTemp.createTemp('sigodonto_sqlite_corrupt_page_');
      addTearDown(() async {
        if (await tempDir.exists()) {
          await tempDir.delete(recursive: true);
        }
      });

      final dbFile = File(p.join(tempDir.path, 'db.sqlite'));
      final raw = sqlite.sqlite3.open(dbFile.path);
      try {
        raw.execute('PRAGMA page_size = 4096;');
        raw.execute('PRAGMA user_version = 5;');
        raw.execute('''
          CREATE TABLE patients_local (
            id TEXT NOT NULL PRIMARY KEY,
            full_name TEXT NOT NULL,
            cpf TEXT NOT NULL,
            birth_date INTEGER NOT NULL,
            created_at INTEGER NOT NULL,
            is_synced INTEGER NOT NULL DEFAULT 0
          );
        ''');
        raw.execute('''
          CREATE TABLE extra_payload (
            id INTEGER PRIMARY KEY,
            body TEXT NOT NULL
          );
        ''');
        final nowSec = DateTime.utc(2026, 12, 1).millisecondsSinceEpoch ~/ 1000;
        raw.execute(
          "INSERT INTO patients_local (id, full_name, cpf, birth_date, created_at, is_synced) VALUES "
          "('pat-corrupt-1', 'Paciente Preservado', '52998224725', $nowSec, $nowSec, 0);",
        );
        final bigPayload = 'X' * 3000;
        for (var i = 1; i <= 10; i++) {
          raw.execute("INSERT INTO extra_payload (id, body) VALUES ($i, '$bigPayload');");
        }
      } finally {
        raw.close();
      }

      // Corrompe uma página de dados no final do arquivo (mantendo header SQLite e tabela patients_local legíveis)
      final bytes = await dbFile.readAsBytes();
      expect(bytes.length, greaterThan(4096 * 4));
      final mutated = List<int>.from(bytes);
      final corruptStart = bytes.length - 4096;
      for (var i = corruptStart; i < corruptStart + 256; i++) {
        mutated[i] = 0xAA;
      }
      await dbFile.writeAsBytes(mutated, flush: true);

      final db = AppDatabase(NativeDatabase(dbFile), dbFile);
      addTearDown(() => db.close());

      // Força abertura (aciona onUpgrade + beforeOpen)
      await db.customSelect('SELECT 1').get();

      expect(db.lastIntegrityCheckPassed, isFalse);
      expect(db.corruptionDetected, isTrue);
      expect(db.migrationAbortedDueToCorruption, isTrue);

      // Garante que nenhuma tabela nova foi criada/alterada destrutivamente quando houve corrupção
      final tables = await db.customSelect(
        "SELECT name FROM sqlite_master WHERE type = 'table'",
      ).get();
      final tableNames = tables.map((r) => r.read<String>('name')).toSet();
      expect(tableNames, contains('patients_local'));
      expect(tableNames, isNot(contains('clinics_local')));

      // Garante criação automática do backup forense
      final forensicBackups = tempDir
          .listSync()
          .whereType<File>()
          .where((f) => p.basename(f.path).contains('.corrupt_') && f.path.endsWith('.bak'))
          .toList();
      expect(forensicBackups, isNotEmpty);
    });
  });

  group('Fix #6 — Offline reschedule + terminal status synchronization', () {
    test('syncAppointments replays PUT /reschedule before PATCH /finish even when local status is completed', () async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final calls = <String>[];
      final dio = Dio(BaseOptions(baseUrl: 'http://127.0.0.1:5000/api'));
      dio.interceptors.add(
        InterceptorsWrapper(
          onRequest: (options, handler) {
            calls.add('${options.method} ${options.path}');
            handler.resolve(Response(requestOptions: options, statusCode: 204));
          },
        ),
      );

      final api = _StubApiClient(dio);
      final repo = AppointmentRepository(api, db);

      final rescheduledStart = DateTime.utc(2026, 12, 20, 15, 0);
      final rescheduledEnd = DateTime.utc(2026, 12, 20, 16, 0);

      await db.into(db.appointmentsLocal).insert(
            AppointmentsLocalCompanion.insert(
              id: 'appt-resched-finish-1',
              patientId: const Value('pat-synced-1'),
              patientName: 'Paciente Sync',
              doctorId: const Value('doc-1'),
              doctorName: const Value('Prof'),
              clinicId: const Value('cli-1'),
              startTime: rescheduledStart,
              endTime: rescheduledEnd,
              status: 'completed',
              isSynced: const Value(false),
            ),
          );

      await repo.syncAppointments();

      final rescheduleIdx = calls.indexOf('PUT /appointments/appt-resched-finish-1/reschedule');
      final finishIdx = calls.indexOf('PATCH /appointments/appt-resched-finish-1/finish');
      expect(rescheduleIdx, greaterThanOrEqualTo(0));
      expect(finishIdx, greaterThan(rescheduleIdx));

      final row = await (db.select(db.appointmentsLocal)
            ..where((t) => t.id.equals('appt-resched-finish-1')))
          .getSingle();
      expect(row.isSynced, isTrue);
    });
  });
}

class _StubApiClient extends ApiClient {
  final Dio _customDio;
  _StubApiClient(this._customDio) : super(StorageService(), '127.0.0.1');

  @override
  Dio get instance => _customDio;
}
