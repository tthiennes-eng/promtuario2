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

    [Fact]
    public async Task WaitList_SequentialTicketsAndPerClinicPositions_RealPostgreSql()
    {
        Guid clinicAId, clinicBId;
        var patientIds = new Guid[4];

        await using (var seed = _fixture.CreateDbContext())
        {
            var clinicA = Clinic.CreateBasic("Clínica A Fila", "Sala 1", 2, 8, 18);
            var clinicB = Clinic.CreateBasic("Clínica B Fila", "Sala 2", 2, 8, 18);
            seed.Clinics.AddRange(clinicA, clinicB);

            for (var i = 0; i < 4; i++)
            {
                var p = IntegrationTestHelpers.CreateSyntheticPatient($"Fila{i + 1}", 84000 + i);
                seed.Patients.Add(p);
                patientIds[i] = p.Id;
            }
            await seed.SaveChangesAsync();
            clinicAId = clinicA.Id;
            clinicBId = clinicB.Id;
        }

        // Insere 4 entradas (3 na Clínica A com prioridades distintas + 1 na Clínica B)
        await using (var db = _fixture.CreateDbContext())
        {
            var waitRepo = new WaitListRepository(db);
            var patRepo = new PatientRepository(db);
            var cliRepo = new ClinicRepository(db);
            var controller = new DentalClinic.Api.Controllers.WaitListController(
                waitRepo,
                patRepo,
                cliRepo,
                Microsoft.Extensions.Logging.Abstractions.NullLogger<DentalClinic.Api.Controllers.WaitListController>.Instance)
                .WithUser("Receptionist", Guid.NewGuid());

            var r1 = await controller.Create(new DentalClinic.Api.Controllers.CreateWaitListRequest(patientIds[0], clinicAId, "Dentística", "Normal", "Obs 1"));
            var r2 = await controller.Create(new DentalClinic.Api.Controllers.CreateWaitListRequest(patientIds[1], clinicAId, "Endodontia", "Urgente", "Dor aguda"));
            var r3 = await controller.Create(new DentalClinic.Api.Controllers.CreateWaitListRequest(patientIds[2], clinicAId, "Dentística", "Normal", "Obs 3"));
            var r4 = await controller.Create(new DentalClinic.Api.Controllers.CreateWaitListRequest(patientIds[3], clinicBId, "Cirurgia", "Normal", "Obs 4"));

            Assert.IsType<Microsoft.AspNetCore.Mvc.CreatedAtActionResult>(r1);
            Assert.IsType<Microsoft.AspNetCore.Mvc.CreatedAtActionResult>(r2);
            Assert.IsType<Microsoft.AspNetCore.Mvc.CreatedAtActionResult>(r3);
            Assert.IsType<Microsoft.AspNetCore.Mvc.CreatedAtActionResult>(r4);
        }

        Guid firstInClinicAId;
        await using (var db = _fixture.CreateDbContext())
        {
            var allPersisted = await db.WaitListEntries.AsNoTracking().OrderBy(w => w.QueueNumber).ToListAsync();
            Assert.Equal(new[] { 1, 2, 3, 4 }, allPersisted.Select(w => w.QueueNumber).ToArray());

            var controller = new DentalClinic.Api.Controllers.WaitListController(
                new WaitListRepository(db),
                new PatientRepository(db),
                new ClinicRepository(db),
                Microsoft.Extensions.Logging.Abstractions.NullLogger<DentalClinic.Api.Controllers.WaitListController>.Instance);

            var activeResult = Assert.IsType<Microsoft.AspNetCore.Mvc.OkObjectResult>(await controller.GetAllActive());
            var json = System.Text.Json.JsonSerializer.Serialize(activeResult.Value);
            using var doc = System.Text.Json.JsonDocument.Parse(json);
            var items = doc.RootElement.EnumerateArray().ToList();
            Assert.Equal(4, items.Count);

            var clinicAItems = items.Where(e => e.GetProperty("clinicId").GetGuid() == clinicAId).ToList();
            Assert.Equal(3, clinicAItems.Count);
            // Urgente (senha #2) assume 1º lugar (0 na frente); depois senha #1 (2º, 1 na frente) e senha #3 (3º, 2 na frente)
            Assert.Equal(2, clinicAItems[0].GetProperty("queueNumber").GetInt32());
            Assert.Equal(1, clinicAItems[0].GetProperty("queuePosition").GetInt32());
            Assert.Equal(0, clinicAItems[0].GetProperty("patientsAhead").GetInt32());
            firstInClinicAId = clinicAItems[0].GetProperty("id").GetGuid();

            Assert.Equal(1, clinicAItems[1].GetProperty("queueNumber").GetInt32());
            Assert.Equal(2, clinicAItems[1].GetProperty("queuePosition").GetInt32());
            Assert.Equal(1, clinicAItems[1].GetProperty("patientsAhead").GetInt32());

            Assert.Equal(3, clinicAItems[2].GetProperty("queueNumber").GetInt32());
            Assert.Equal(3, clinicAItems[2].GetProperty("queuePosition").GetInt32());
            Assert.Equal(2, clinicAItems[2].GetProperty("patientsAhead").GetInt32());

            // Clínica B tem sua própria posição independente (1º, 0 na frente, mas preserva sua senha #4)
            var clinicBItems = items.Where(e => e.GetProperty("clinicId").GetGuid() == clinicBId).ToList();
            Assert.Single(clinicBItems);
            Assert.Equal(4, clinicBItems[0].GetProperty("queueNumber").GetInt32());
            Assert.Equal(1, clinicBItems[0].GetProperty("queuePosition").GetInt32());
            Assert.Equal(0, clinicBItems[0].GetProperty("patientsAhead").GetInt32());

            // Resolve o 1º da Clínica A -> o próximo sobe para 1º (0 na frente) mantendo sua senha #1
            Assert.IsType<Microsoft.AspNetCore.Mvc.NoContentResult>(await controller.Resolve(firstInClinicAId));
            var afterResolve = Assert.IsType<Microsoft.AspNetCore.Mvc.OkObjectResult>(await controller.GetByClinic(clinicAId));
            using var afterDoc = System.Text.Json.JsonDocument.Parse(System.Text.Json.JsonSerializer.Serialize(afterResolve.Value));
            var remainingA = afterDoc.RootElement.EnumerateArray().ToList();
            Assert.Equal(2, remainingA.Count);
            Assert.Equal(1, remainingA[0].GetProperty("queueNumber").GetInt32());
            Assert.Equal(1, remainingA[0].GetProperty("queuePosition").GetInt32());
            Assert.Equal(0, remainingA[0].GetProperty("patientsAhead").GetInt32());
            Assert.Equal(3, remainingA[1].GetProperty("queueNumber").GetInt32());
            Assert.Equal(2, remainingA[1].GetProperty("queuePosition").GetInt32());
            Assert.Equal(1, remainingA[1].GetProperty("patientsAhead").GetInt32());
        }
    }

    [Fact]
    public async Task AppointmentStart_ImmediatelyResolvesWaitListAndPromotesNextPatient_RealPostgreSql()
    {
        var lockProvider = new DentalClinic.Api.Infrastructure.PostgreSqlAppointmentBookingLockProvider(_fixture.DataSource);
        Guid clinicId, professorId, studentId, p1Id, p2Id, appt1Id, appt2Id;

        await using (var seed = _fixture.CreateDbContext())
        {
            var clinic = Clinic.CreateBasic("Clínica Início Fila", "Sala 1", 4, 8, 18);
            var professor = IntegrationTestHelpers.CreateSyntheticUser("Prof. Fila", "prof.fila", UserRole.Professor);
            var student = IntegrationTestHelpers.CreateSyntheticUser("Aluno Fila", "aluno.fila", UserRole.Student);
            var p1 = IntegrationTestHelpers.CreateSyntheticPatient("Inicio1", 85001);
            var p2 = IntegrationTestHelpers.CreateSyntheticPatient("Inicio2", 85002);

            seed.Clinics.Add(clinic);
            seed.Users.AddRange(professor, student);
            seed.Patients.AddRange(p1, p2);
            await seed.SaveChangesAsync();

            var waitRepo = new WaitListRepository(seed);
            await waitRepo.AddAsync(WaitListEntry.Create(p1.Id, clinic.Id, Specialty.IntegratedClinic, "Normal", null));
            await waitRepo.AddAsync(WaitListEntry.Create(p2.Id, clinic.Id, Specialty.IntegratedClinic, "Normal", null));

            var start = new DateTime(2027, 10, 10, 9, 0, 0, DateTimeKind.Utc);
            var appt1 = Appointment.Create(p1.Id, professor.Id, start, start.AddHours(1), clinic.Id);
            var appt2 = Appointment.Create(p2.Id, professor.Id, start.AddHours(1), start.AddHours(2), clinic.Id);
            appt2.RegisterArrival();
            seed.Appointments.AddRange(appt1, appt2);
            await seed.SaveChangesAsync();

            clinicId = clinic.Id;
            professorId = professor.Id;
            studentId = student.Id;
            p1Id = p1.Id;
            p2Id = p2.Id;
            appt1Id = appt1.Id;
            appt2Id = appt2.Id;
        }

        // 1. RegisterStart no agendamento do p1 remove p1 da fila imediatamente e promove p2 para 1º (mantendo senha #2)
        await using (var db = _fixture.CreateDbContext())
        {
            var apptCtrl = new DentalClinic.Api.Controllers.AppointmentsController(
                new AppointmentRepository(db),
                new UserRepository(db),
                new PatientRepository(db),
                new ClinicRepository(db),
                Microsoft.Extensions.Logging.Abstractions.NullLogger<DentalClinic.Api.Controllers.AppointmentsController>.Instance,
                hubContext: null!,
                waitListRepository: new WaitListRepository(db),
                bookingLockProvider: lockProvider).WithUser("Professor", professorId);

            Assert.IsType<Microsoft.AspNetCore.Mvc.NoContentResult>(await apptCtrl.RegisterStart(appt1Id));

            var waitCtrl = new DentalClinic.Api.Controllers.WaitListController(
                new WaitListRepository(db),
                new PatientRepository(db),
                new ClinicRepository(db),
                Microsoft.Extensions.Logging.Abstractions.NullLogger<DentalClinic.Api.Controllers.WaitListController>.Instance);

            var ok = Assert.IsType<Microsoft.AspNetCore.Mvc.OkObjectResult>(await waitCtrl.GetByClinic(clinicId));
            using var doc = System.Text.Json.JsonDocument.Parse(System.Text.Json.JsonSerializer.Serialize(ok.Value));
            var items = doc.RootElement.EnumerateArray().ToList();
            Assert.Single(items);
            Assert.Equal(p2Id, items[0].GetProperty("patientId").GetGuid());
            Assert.Equal(2, items[0].GetProperty("queueNumber").GetInt32());
            Assert.Equal(1, items[0].GetProperty("queuePosition").GetInt32());
            Assert.Equal(0, items[0].GetProperty("patientsAhead").GetInt32());
        }

        // 2. Claim com StartImmediately=true no agendamento do p2 também remove p2 da fila imediatamente
        await using (var db = _fixture.CreateDbContext())
        {
            var apptCtrl = new DentalClinic.Api.Controllers.AppointmentsController(
                new AppointmentRepository(db),
                new UserRepository(db),
                new PatientRepository(db),
                new ClinicRepository(db),
                Microsoft.Extensions.Logging.Abstractions.NullLogger<DentalClinic.Api.Controllers.AppointmentsController>.Instance,
                hubContext: null!,
                waitListRepository: new WaitListRepository(db),
                bookingLockProvider: lockProvider).WithUser("Student", studentId);

            var claimRes = await apptCtrl.Claim(appt2Id, new DentalClinic.Api.Controllers.ClaimAppointmentRequest("Aluno Fila", StartImmediately: true));
            Assert.IsType<Microsoft.AspNetCore.Mvc.OkObjectResult>(claimRes);

            var activeRemaining = (await new WaitListRepository(db).GetActiveByClinicAsync(clinicId)).ToList();
            Assert.Empty(activeRemaining);
        }
    }

    [Fact]
    public async Task UsersController_FilterByEachUserRole_RealPostgreSql()
    {
        await using (var seed = _fixture.CreateDbContext())
        {
            var uAdmin = IntegrationTestHelpers.CreateSyntheticUser("Admin Filtro", "admin.filtro", UserRole.Admin);
            var uCoord = IntegrationTestHelpers.CreateSyntheticUser("Coord Filtro", "coord.filtro", UserRole.Coordinator);
            var uProf = IntegrationTestHelpers.CreateSyntheticUser("Prof Filtro", "prof.filtro", UserRole.Professor);
            var uStud = IntegrationTestHelpers.CreateSyntheticUser("Aluno Filtro", "aluno.filtro", UserRole.Student);
            var uRecep = IntegrationTestHelpers.CreateSyntheticUser("Recep Filtro", "recep.filtro", UserRole.Receptionist);
            var uSec = IntegrationTestHelpers.CreateSyntheticUser("Sec Filtro", "sec.filtro", UserRole.Secretary);
            seed.Users.AddRange(uAdmin, uCoord, uProf, uStud, uRecep, uSec);
            await seed.SaveChangesAsync();
        }

        await using var db = _fixture.CreateDbContext();
        var controller = new DentalClinic.Api.Controllers.UsersController(
            new UserRepository(db),
            new DentalClinic.Infrastructure.Security.PasswordHasher(),
            Microsoft.Extensions.Logging.Abstractions.NullLogger<DentalClinic.Api.Controllers.UsersController>.Instance)
            .WithUser("Admin", Guid.NewGuid());

        // Sem filtro: retorna todos os 6 perfis
        var allRes = Assert.IsType<Microsoft.AspNetCore.Mvc.OkObjectResult>(await controller.Get(role: null, search: null));
        var allDtos = Assert.IsAssignableFrom<IEnumerable<DentalClinic.Core.Application.DTOs.UserDto>>(allRes.Value).ToList();
        Assert.Equal(6, allDtos.Count);

        // Filtro por cada tipo de usuário (usando exatamente os nomes enviados pelo Flutter)
        var cases = new[]
        {
            ("admin", "Admin Filtro"),
            ("coordenador", "Coord Filtro"),
            ("professor", "Prof Filtro"),
            ("aluno", "Aluno Filtro"),
            ("recepcionista", "Recep Filtro"),
            ("secretaria", "Sec Filtro"),
        };

        foreach (var (roleParam, expectedName) in cases)
        {
            var filteredRes = Assert.IsType<Microsoft.AspNetCore.Mvc.OkObjectResult>(await controller.Get(role: roleParam, search: null));
            var filteredDtos = Assert.IsAssignableFrom<IEnumerable<DentalClinic.Core.Application.DTOs.UserDto>>(filteredRes.Value).ToList();
            Assert.Single(filteredDtos);
            Assert.Equal(expectedName, filteredDtos[0].Name);
        }

        // Também valida no PostgreSQL real que ForgotPassword notifica SOMENTE o Administrador ativo
        var userRepo = new UserRepository(db);
        var notifRepo = new NotificationRepository(db);
        var adminUser = (await userRepo.GetAllAsync(UserRole.Admin)).Single();
        var coordUser = (await userRepo.GetAllAsync(UserRole.Coordinator)).Single();
        var studentUser = (await userRepo.GetAllAsync(UserRole.Student)).Single();

        var authController = new DentalClinic.Api.Controllers.AuthController(
            null!,
            userRepo,
            Microsoft.Extensions.Logging.Abstractions.NullLogger<DentalClinic.Api.Controllers.AuthController>.Instance,
            notificationRepository: notifRepo,
            hubContext: null,
            rateLimitStore: new DentalClinic.Api.Infrastructure.InMemoryRateLimitStore())
        {
            ControllerContext = new Microsoft.AspNetCore.Mvc.ControllerContext
            {
                HttpContext = new Microsoft.AspNetCore.Http.DefaultHttpContext()
            }
        };

        var forgotRes = await authController.ForgotPassword(
            new DentalClinic.Api.Controllers.ForgotPasswordRequest(studentUser.EmailAddress.Value));
        Assert.IsType<Microsoft.AspNetCore.Mvc.OkObjectResult>(forgotRes);

        var persistedAdminNotifs = (await notifRepo.GetByUserIdAsync(adminUser.Id)).ToList();
        Assert.Single(persistedAdminNotifs);
        Assert.Equal("Solicitação de Redefinição de Senha", persistedAdminNotifs[0].Title);
        Assert.Empty(await notifRepo.GetByUserIdAsync(coordUser.Id));
        Assert.Empty(await notifRepo.GetByUserIdAsync(studentUser.Id));

        // Valida que UsersController.Create aceita DateOfBirth com DateTimeKind.Unspecified no PostgreSQL real
        var createRes = await controller.Create(new DentalClinic.Api.Controllers.CreateUserRequest(
            "Aluno Data Nascimento",
            "dob.unspecified@test.local",
            "SenhaSegura123!",
            "aluno",
            DateOfBirth: new DateTime(1995, 5, 20, 0, 0, 0, DateTimeKind.Unspecified)));
        Assert.IsType<Microsoft.AspNetCore.Mvc.CreatedAtActionResult>(createRes);
        var createdDobUser = await userRepo.GetByEmailAsync("dob.unspecified@test.local");
        Assert.NotNull(createdDobUser);
        Assert.NotNull(createdDobUser!.DateOfBirth);
        Assert.Equal(DateTimeKind.Utc, createdDobUser.DateOfBirth!.Value.Kind);
    }
}
