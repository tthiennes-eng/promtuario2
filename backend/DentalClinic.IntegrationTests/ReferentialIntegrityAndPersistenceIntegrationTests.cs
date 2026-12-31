using DentalClinic.Core.Domain.Entities;
using DentalClinic.Infrastructure.Persistence.Repositories;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using Xunit;

namespace DentalClinic.IntegrationTests;

[Collection(PostgreSqlCollection.Name)]
public sealed class ReferentialIntegrityAndPersistenceIntegrationTests : IAsyncLifetime
{
    private readonly PostgreSqlIntegrationFixture _fixture;

    public ReferentialIntegrityAndPersistenceIntegrationTests(PostgreSqlIntegrationFixture fixture)
    {
        _fixture = fixture;
    }

    public Task InitializeAsync() => _fixture.ResetDatabaseDataAsync();
    public Task DisposeAsync() => Task.CompletedTask;

    [Fact]
    public async Task PatientPersistence_ConcurrentInserts_AllocateUniqueAtomicRegistrationOrdersAndProntuarioCodes()
    {
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var tasks = Enumerable.Range(0, 10).Select(i => Task.Run(async () =>
        {
            await gate.Task;
            await using var db = _fixture.CreateDbContext();
            var repo = new PatientRepository(db);
            var patient = IntegrationTestHelpers.CreateSyntheticPatient($"Seq-{i}", 80000 + i);
            await repo.AddAsync(patient);
            return patient;
        })).ToArray();

        gate.SetResult();
        var created = await Task.WhenAll(tasks);

        var orders = created.Select(p => p.RegistrationOrder).OrderBy(x => x).ToList();
        Assert.Equal(10, orders.Distinct().Count());
        Assert.All(orders, o => Assert.True(o > 0));

        var codes = created.Select(p => p.ProntuarioCode).ToList();
        Assert.Equal(10, codes.Distinct(StringComparer.OrdinalIgnoreCase).Count());
        Assert.All(codes, c => Assert.False(string.IsNullOrWhiteSpace(c)));

        // CPF duplicado rejeitado pelo índice UNIQUE do PostgreSQL (23505)
        await using var dupDb = _fixture.CreateDbContext();
        var dupPatient = IntegrationTestHelpers.CreateSyntheticPatient("DupCpf", 80000);
        dupDb.Patients.Add(dupPatient);
        var ex = await Assert.ThrowsAsync<DbUpdateException>(() => dupDb.SaveChangesAsync());
        var pg = Assert.IsType<PostgresException>(ex.InnerException);
        Assert.Equal(PostgresErrorCodes.UniqueViolation, pg.SqlState);
    }

    [Fact]
    public async Task ReferentialIntegrity_RestrictProtectsClinicalRecords_SetNullPreservesAudit_CascadeCleansSessions()
    {
        Guid patientId, doctorId, unreferencedUserId, clinicId, planId;

        await using (var db = _fixture.CreateDbContext())
        {
            var doctor = IntegrationTestHelpers.CreateSyntheticUser("Prof. FK", "prof.fk", UserRole.Professor);
            var unreferenced = IntegrationTestHelpers.CreateSyntheticUser("User Temp", "temp.fk", UserRole.Receptionist);
            var clinic = Clinic.CreateBasic("Clinica FK", "Sala FK", 3, 8, 18);
            var patient = IntegrationTestHelpers.CreateSyntheticPatient("FK", 81001);

            db.Users.AddRange(doctor, unreferenced);
            db.Clinics.Add(clinic);
            db.Patients.Add(patient);
            await db.SaveChangesAsync();

            var start = new DateTime(2027, 8, 1, 10, 0, 0, DateTimeKind.Utc);
            db.Appointments.Add(Appointment.Create(patient.Id, doctor.Id, start, start.AddHours(1), clinic.Id));
            db.Attachments.Add(new Attachment
            {
                Id = Guid.NewGuid(),
                PatientId = patient.Id,
                FileName = "rx.png",
                FileType = "image/png",
                Url = "/uploads/rx.png"
            });
            db.MedicalRecords.Add(new MedicalRecord
            {
                Id = Guid.NewGuid(),
                PatientId = patient.Id,
                Status = "Active"
            });

            var plan = TreatmentPlan.Create(patient.Id, doctor.Id, "Plano FK");
            plan.AddItem(Guid.NewGuid(), "Profilaxia", 50m, 11);
            db.TreatmentPlans.Add(plan);

            var session = UserSession.Create(unreferenced.Id, "token-cascade-1234567890", 7, "127.0.0.1");
            db.UserSessions.Add(session);
            db.LogsAuditoria.Add(new LogAuditoria
            {
                Id = Guid.NewGuid(),
                UsuarioId = unreferenced.Id,
                Acao = "LOGIN_SUCCESS",
                Recurso = "Auth",
                DataHora = DateTime.UtcNow
            });

            await db.SaveChangesAsync();

            patientId = patient.Id;
            doctorId = doctor.Id;
            unreferencedUserId = unreferenced.Id;
            clinicId = clinic.Id;
            planId = plan.Id;
        }

        // 1) DELETE direto em pacientes com registros clínicos -> bloqueado por ON DELETE RESTRICT (23503)
        await using (var conn = await _fixture.DataSource.OpenConnectionAsync())
        {
            await using var cmd = conn.CreateCommand();
            cmd.CommandText = "DELETE FROM public.pacientes WHERE id = @id;";
            cmd.Parameters.AddWithValue("id", patientId);
            var pgEx = await Assert.ThrowsAsync<PostgresException>(() => cmd.ExecuteNonQueryAsync());
            Assert.Equal(PostgresErrorCodes.ForeignKeyViolation, pgEx.SqlState);
        }

        // 2) DELETE direto em clinicas referenciada por agendamento -> bloqueado por ON DELETE RESTRICT (23503)
        await using (var conn = await _fixture.DataSource.OpenConnectionAsync())
        {
            await using var cmd = conn.CreateCommand();
            cmd.CommandText = "DELETE FROM public.clinicas WHERE id = @id;";
            cmd.Parameters.AddWithValue("id", clinicId);
            var pgEx = await Assert.ThrowsAsync<PostgresException>(() => cmd.ExecuteNonQueryAsync());
            Assert.Equal(PostgresErrorCodes.ForeignKeyViolation, pgEx.SqlState);
        }

        // 3) Inserir receita ou atestado com ClinicId inexistente -> bloqueado por FK ON DELETE RESTRICT (23503)
        await using (var db = _fixture.CreateDbContext())
        {
            var invalidPrescription = Prescription.Create(patientId, doctorId, Guid.NewGuid(), "Obs");
            invalidPrescription.AddItem("Amoxicilina", "500mg", "8/8h");
            db.Prescriptions.Add(invalidPrescription);
            var ex = await Assert.ThrowsAsync<DbUpdateException>(() => db.SaveChangesAsync());
            var pg = Assert.IsType<PostgresException>(ex.InnerException);
            Assert.Equal(PostgresErrorCodes.ForeignKeyViolation, pg.SqlState);
        }

        // 4) Excluir usuário sem vínculos clínicos -> CASCADE remove UserSessions, SET NULL preserva logs_auditoria!
        await using (var conn = await _fixture.DataSource.OpenConnectionAsync())
        {
            await using var cmd = conn.CreateCommand();
            cmd.CommandText = "DELETE FROM public.usuarios WHERE id = @id;";
            cmd.Parameters.AddWithValue("id", unreferencedUserId);
            await cmd.ExecuteNonQueryAsync();
        }
        await using (var verify = _fixture.CreateDbContext())
        {
            Assert.Equal(0, await verify.UserSessions.CountAsync(s => s.UserId == unreferencedUserId));
            var preservedLog = await verify.LogsAuditoria.SingleAsync(l => l.Acao == "LOGIN_SUCCESS");
            Assert.Null(preservedLog.UsuarioId);
        }

        // 5) Excluir TreatmentPlan remove TreatmentItems por CASCADE
        await using (var conn = await _fixture.DataSource.OpenConnectionAsync())
        {
            await using var cmd = conn.CreateCommand();
            cmd.CommandText = "DELETE FROM public.\"TreatmentPlans\" WHERE \"Id\" = @id;";
            cmd.Parameters.AddWithValue("id", planId);
            await cmd.ExecuteNonQueryAsync();
        }
        await using (var verify = _fixture.CreateDbContext())
        {
            Assert.Equal(0, await verify.TreatmentItems.CountAsync(i => i.TreatmentPlanId == planId));
        }
    }

    [Fact]
    public async Task PartialUniqueIndexes_And_CheckConstraints_EnforceBusinessInvariantsInPostgreSql()
    {
        Guid clinicId, patientId, semesterId;
        await using (var db = _fixture.CreateDbContext())
        {
            var clinic = Clinic.CreateBasic("Clinica Invariantes", "S1", 2, 8, 18);
            var patient = IntegrationTestHelpers.CreateSyntheticPatient("Invariante", 82001);
            var sem = AcademicSemester.Create("2027.1", new DateTime(2027, 2, 1, 0, 0, 0, DateTimeKind.Utc), new DateTime(2027, 6, 30, 0, 0, 0, DateTimeKind.Utc), isActive: true);
            db.Clinics.Add(clinic);
            db.Patients.Add(patient);
            db.AcademicSemesters.Add(sem);
            await db.SaveChangesAsync();
            clinicId = clinic.Id;
            patientId = patient.Id;
            semesterId = sem.Id;
        }

        // 1) Fila de espera ativa duplicada para (paciente, clínica) -> rejeitada (23505)
        await using (var db = _fixture.CreateDbContext())
        {
            db.WaitListEntries.Add(WaitListEntry.Create(patientId, clinicId, Specialty.Endodontics, "Alta", null));
            await db.SaveChangesAsync();
        }
        await using (var db = _fixture.CreateDbContext())
        {
            db.WaitListEntries.Add(WaitListEntry.Create(patientId, clinicId, Specialty.Endodontics, "Normal", null));
            var ex = await Assert.ThrowsAsync<DbUpdateException>(() => db.SaveChangesAsync());
            var pg = Assert.IsType<PostgresException>(ex.InnerException);
            Assert.Equal(PostgresErrorCodes.UniqueViolation, pg.SqlState);
        }

        // 2) Meta acadêmica global duplicada (aluno_id IS NULL) -> rejeitada (23505)
        await using (var db = _fixture.CreateDbContext())
        {
            db.AcademicGoals.Add(AcademicGoal.Create(semesterId, clinicId, "Restauracao", 5, studentId: null));
            await db.SaveChangesAsync();
        }
        await using (var db = _fixture.CreateDbContext())
        {
            db.AcademicGoals.Add(AcademicGoal.Create(semesterId, clinicId, "Restauracao", 8, studentId: null));
            var ex = await Assert.ThrowsAsync<DbUpdateException>(() => db.SaveChangesAsync());
            var pg = Assert.IsType<PostgresException>(ex.InnerException);
            Assert.Equal(PostgresErrorCodes.UniqueViolation, pg.SqlState);
        }

        // 3) Segundo semestre ativo simultâneo -> rejeitado (23505)
        await using (var db = _fixture.CreateDbContext())
        {
            db.AcademicSemesters.Add(AcademicSemester.Create("2027.2", new DateTime(2027, 8, 1, 0, 0, 0, DateTimeKind.Utc), new DateTime(2027, 12, 15, 0, 0, 0, DateTimeKind.Utc), isActive: true));
            var ex = await Assert.ThrowsAsync<DbUpdateException>(() => db.SaveChangesAsync());
            var pg = Assert.IsType<PostgresException>(ex.InnerException);
            Assert.Equal(PostgresErrorCodes.UniqueViolation, pg.SqlState);
        }

        // 4) Nome de clínica duplicado case-insensitive -> rejeitado (23505)
        await using (var db = _fixture.CreateDbContext())
        {
            db.Clinics.Add(Clinic.CreateBasic("  clinica invariantes  ", "S2", 1, 8, 18));
            var ex = await Assert.ThrowsAsync<DbUpdateException>(() => db.SaveChangesAsync());
            var pg = Assert.IsType<PostgresException>(ex.InnerException);
            Assert.Equal(PostgresErrorCodes.UniqueViolation, pg.SqlState);
        }

        // 5) CHECK constraint rejeita capacidade = 0 direto no SQL (23514)
        await using (var conn = await _fixture.DataSource.OpenConnectionAsync())
        {
            await using var cmd = conn.CreateCommand();
            cmd.CommandText = "UPDATE public.clinicas SET capacidade = 0 WHERE id = @id;";
            cmd.Parameters.AddWithValue("id", clinicId);
            var pgEx = await Assert.ThrowsAsync<PostgresException>(() => cmd.ExecuteNonQueryAsync());
            Assert.Equal(PostgresErrorCodes.CheckViolation, pgEx.SqlState);
        }
    }

    [Fact]
    public async Task PatientAnonymize_PreservesClinicalIntegrity_CancelsActiveAppointments_AndResolvesWaitList()
    {
        Guid patientId;
        await using (var db = _fixture.CreateDbContext())
        {
            var doctor = IntegrationTestHelpers.CreateSyntheticUser("Prof. LGPD", "prof.lgpd", UserRole.Professor);
            var clinic = Clinic.CreateBasic("Clinica LGPD", "S1", 2, 8, 18);
            var patient = IntegrationTestHelpers.CreateSyntheticPatient("LgpdTarget", 83001);
            db.Users.Add(doctor);
            db.Clinics.Add(clinic);
            db.Patients.Add(patient);
            await db.SaveChangesAsync();

            var start = new DateTime(2027, 9, 1, 10, 0, 0, DateTimeKind.Utc);
            db.Appointments.Add(Appointment.Create(patient.Id, doctor.Id, start, start.AddHours(1), clinic.Id));
            db.WaitListEntries.Add(WaitListEntry.Create(patient.Id, clinic.Id, Specialty.IntegratedClinic, "Normal", null));
            db.PatientChangeLogs.Add(new PatientChangeLog
            {
                PatientId = patient.Id,
                UserId = doctor.Id,
                UserName = doctor.Name,
                ChangesJson = "{\"FullName\":{\"old\":\"A\",\"new\":\"B\"}}"
            });
            await db.SaveChangesAsync();
            patientId = patient.Id;
        }

        await using (var db = _fixture.CreateDbContext())
        {
            var repo = new PatientRepository(db);
            await repo.AnonymizeAsync(patientId);
        }

        await using (var verify = _fixture.CreateDbContext())
        {
            var p = await verify.Patients.AsNoTracking().SingleAsync(x => x.Id == patientId);
            Assert.False(p.IsActive);
            Assert.Equal("PACIENTE ANONIMIZADO (LGPD)", p.FullName);
            Assert.StartsWith("A", p.CPF);
            Assert.Null(p.ProntuarioCode);

            var appt = await verify.Appointments.AsNoTracking().SingleAsync(a => a.PatientId == patientId);
            Assert.Equal(AppointmentStatus.Cancelled, appt.Status);

            var wl = await verify.WaitListEntries.AsNoTracking().SingleAsync(w => w.PatientId == patientId);
            Assert.True(wl.IsResolved);

            Assert.Equal(0, await verify.PatientChangeLogs.CountAsync(l => l.PatientId == patientId));
        }
    }
}
