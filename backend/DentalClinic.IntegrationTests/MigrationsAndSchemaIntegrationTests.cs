using DentalClinic.Core.Domain.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Infrastructure;
using Microsoft.EntityFrameworkCore.Migrations;
using Xunit;

namespace DentalClinic.IntegrationTests;

[Collection(PostgreSqlCollection.Name)]
public sealed class MigrationsAndSchemaIntegrationTests
{
    private readonly PostgreSqlIntegrationFixture _fixture;

    public MigrationsAndSchemaIntegrationTests(PostgreSqlIntegrationFixture fixture)
    {
        _fixture = fixture;
    }

    [Fact]
    public async Task Migrations_ApplyCleanlyOnFreshPostgreSql_WithNoPendingChanges_AndAllIntegrityConstraintsValid()
    {
        var (_, _, ds) = await _fixture.CreateIsolatedEmptyDatabaseAsync("sigodonto_fresh");
        await using (ds)
        {
            await using var db = _fixture.CreateDbContextWith(ds);
            Assert.False(db.Database.HasPendingModelChanges());

            await db.Database.MigrateAsync();

            var pending = await db.Database.GetPendingMigrationsAsync();
            Assert.Empty(pending);

            await using var conn = await ds.OpenConnectionAsync();

            // 1) Extensão btree_gist e sequência atômica
            await using (var cmd = conn.CreateCommand())
            {
                cmd.CommandText = "SELECT EXISTS(SELECT 1 FROM pg_extension WHERE extname = 'btree_gist');";
                Assert.True((bool)(await cmd.ExecuteScalarAsync())!);
            }
            await using (var cmd = conn.CreateCommand())
            {
                cmd.CommandText = "SELECT to_regclass('public.pacientes_ordem_cadastro_seq') IS NOT NULL;";
                Assert.True((bool)(await cmd.ExecuteScalarAsync())!);
            }

            // 2) Exclusion constraints (EXCLUDE USING GIST) e CHECK constraints
            var expectedConstraints = new[]
            {
                "uq_agendamentos_patient_active_overlap",
                "uq_agendamentos_student_active_overlap",
                "uq_agendamentos_professor_cross_clinic_overlap",
                "chk_agendamentos_time_range",
                "chk_clinicas_capacidade",
                "chk_clinicas_duracao_slot",
                "chk_treatment_items_value_non_negative",
                "chk_semestres_letivos_date_range",
                "FK_agendamentos_clinicas_ClinicId",
                "FK_agendamentos_usuarios_StudentId",
                "FK_agendamentos_usuarios_ProfessorId",
                "FK_receitas_clinicas_ClinicId",
                "FK_atestados_clinicas_ClinicId",
                "FK_Attachments_pacientes_PatientId",
                "FK_MedicalRecords_pacientes_PatientId"
            };

            foreach (var conName in expectedConstraints)
            {
                await using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT convalidated FROM pg_constraint WHERE conname = @name;";
                cmd.Parameters.AddWithValue("name", conName);
                var validated = await cmd.ExecuteScalarAsync();
                Assert.True(validated is true, $"Constraint '{conName}' ausente ou não validada no PostgreSQL.");
            }

            // 3) Verifica que FKs clínicas em Attachments e MedicalRecords usam RESTRICT ('r'), nunca CASCADE ('c')
            await using (var cmd = conn.CreateCommand())
            {
                cmd.CommandText = @"
                    SELECT count(*) FROM pg_constraint
                    WHERE conname IN ('FK_Attachments_pacientes_PatientId', 'FK_MedicalRecords_pacientes_PatientId')
                      AND confdeltype = 'r';";
                Assert.Equal(2L, (long)(await cmd.ExecuteScalarAsync())!);
            }

            // 4) Índices únicos parciais
            var expectedIndexes = new[]
            {
                "IX_lista_espera_paciente_clinica_ativo",
                "IX_semestres_letivos_ativo_unico",
                "IX_metas_academicas_semestre_clinica_proc_global",
                "ix_clinicas_nome_lower_unique"
            };
            foreach (var idxName in expectedIndexes)
            {
                await using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT EXISTS(SELECT 1 FROM pg_indexes WHERE schemaname = 'public' AND lower(indexname) = lower(@idx));";
                cmd.Parameters.AddWithValue("idx", idxName);
                Assert.True((bool)(await cmd.ExecuteScalarAsync())!, $"Índice '{idxName}' ausente no PostgreSQL.");
            }
        }
    }

    [Fact]
    public async Task Migrations_SupportRollbackDown_AndCleanReapplyUp()
    {
        var (_, _, ds) = await _fixture.CreateIsolatedEmptyDatabaseAsync("sigodonto_rb");
        await using (ds)
        {
            await using var db = _fixture.CreateDbContextWith(ds);
            var migrator = db.GetService<IMigrator>();

            // Aplica todas as migrations
            await migrator.MigrateAsync();

            // Faz rollback da migration mais recente para a anterior
            await migrator.MigrateAsync("20261230033459_AddAppointmentConcurrencyIndexes");

            await using (var conn = await ds.OpenConnectionAsync())
            {
                await using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT EXISTS(SELECT 1 FROM pg_constraint WHERE conname = 'uq_agendamentos_student_active_overlap');";
                Assert.False((bool)(await cmd.ExecuteScalarAsync())!);
            }

            // Reaplica para a versão mais recente sem erro
            await migrator.MigrateAsync();

            await using (var conn = await ds.OpenConnectionAsync())
            {
                await using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT EXISTS(SELECT 1 FROM pg_constraint WHERE conname = 'uq_agendamentos_student_active_overlap');";
                Assert.True((bool)(await cmd.ExecuteScalarAsync())!);
            }
        }
    }

    [Fact]
    public async Task Migrations_AreNonDestructive_WhenLegacyDatabaseHasPreExistingOverlappingAppointments()
    {
        var (_, _, ds) = await _fixture.CreateIsolatedEmptyDatabaseAsync("sigodonto_legacy");
        await using (ds)
        {
            await using var db = _fixture.CreateDbContextWith(ds);
            var migrator = db.GetService<IMigrator>();

            // Sobe o banco até a migration anterior (simulando banco legado em produção)
            await migrator.MigrateAsync("20261230033459_AddAppointmentConcurrencyIndexes");

            var clinic = Clinic.CreateBasic("Clinica Legada", "Bloco A", 2, 8, 18);
            var doctor = IntegrationTestHelpers.CreateSyntheticUser("Prof. Legado", "prof.leg", UserRole.Professor);
            var patient = IntegrationTestHelpers.CreateSyntheticPatient("Legado", 70001);
            db.Clinics.Add(clinic);
            db.Users.Add(doctor);
            db.Patients.Add(patient);
            await db.SaveChangesAsync();

            var start = new DateTime(2027, 5, 10, 10, 0, 0, DateTimeKind.Utc);
            var a1 = Appointment.Create(patient.Id, doctor.Id, start, start.AddHours(1), clinic.Id);
            var a2 = Appointment.Create(patient.Id, doctor.Id, start.AddMinutes(30), start.AddHours(1).AddMinutes(30), clinic.Id);
            db.Appointments.AddRange(a1, a2);
            await db.SaveChangesAsync();

            // Aplica a nova migration sobre o banco legado conflitante -> NÃO pode falhar nem apagar registros!
            await migrator.MigrateAsync();

            var countAfter = await db.Appointments.AsNoTracking().CountAsync(a => a.PatientId == patient.Id);
            Assert.Equal(2, countAfter);
        }
    }
}
