using DentalClinic.Api.Controllers;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Infrastructure.Persistence.Repositories;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Logging.Abstractions;
using Npgsql;
using Xunit;

namespace DentalClinic.IntegrationTests;

[Collection(PostgreSqlCollection.Name)]
public sealed class AppointmentConcurrencyIntegrationTests : IAsyncLifetime
{
    private readonly PostgreSqlIntegrationFixture _fixture;

    public AppointmentConcurrencyIntegrationTests(PostgreSqlIntegrationFixture fixture)
    {
        _fixture = fixture;
    }

    public Task InitializeAsync() => _fixture.ResetDatabaseDataAsync();
    public Task DisposeAsync() => Task.CompletedTask;

    private AppointmentsController CreateController(
        NpgsqlDataSource ds,
        IAppointmentBookingLockProvider lockProvider,
        string role,
        Guid actorId,
        out IDisposable dbScope)
    {
        var db = _fixture.CreateDbContextWith(ds);
        dbScope = db;
        return new AppointmentsController(
            new AppointmentRepository(db),
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            hubContext: null!,
            waitListRepository: new WaitListRepository(db),
            treatmentPlanRepository: new TreatmentPlanRepository(db),
            prontuarioRepository: new ProntuarioRepository(db),
            academicRepository: new AcademicRepository(db),
            bookingLockProvider: lockProvider).WithUser(role, actorId);
    }

    [Fact]
    public async Task SamePatientSameSlot_TwoSimultaneousRequests_OnlyOneSucceedsAndOtherReturnsConflict()
    {
        var lockProvider = new PostgreSqlAppointmentBookingLockProvider(_fixture.DataSource);
        Guid doctorId, clinicId, patientId;

        await using (var seed = _fixture.CreateDbContext())
        {
            var doctor = IntegrationTestHelpers.CreateSyntheticUser("Prof. Slot", "prof.slot", UserRole.Professor);
            var clinic = Clinic.CreateBasic("Clinica Concorrencia 1", "Sala 1", 5, 8, 18);
            var patient = IntegrationTestHelpers.CreateSyntheticPatient("MesmoSlot", 10001);
            seed.Users.Add(doctor);
            seed.Clinics.Add(clinic);
            seed.Patients.Add(patient);
            await seed.SaveChangesAsync();
            doctorId = doctor.Id;
            clinicId = clinic.Id;
            patientId = patient.Id;
        }

        var start = new DateTime(2027, 6, 15, 13, 0, 0, DateTimeKind.Utc);
        var end = start.AddHours(1);
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var tasks = Enumerable.Range(0, 2).Select(_ => Task.Run(async () =>
        {
            await gate.Task;
            var controller = CreateController(_fixture.DataSource, lockProvider, "Admin", doctorId, out var dbScope);
            using (dbScope)
            {
                return await controller.Create(new CreateAppointmentRequest(
                    patientId, doctorId, clinicId, start, end, "Restauracao", null, null, null, null, null, null));
            }
        })).ToArray();

        gate.SetResult();
        var results = await Task.WhenAll(tasks);

        Assert.Equal(1, results.Count(r => r is ObjectResult o && o.StatusCode == 201));
        Assert.Equal(1, results.Count(r => r is ConflictObjectResult));

        await using var verify = _fixture.CreateDbContext();
        Assert.Equal(1, await verify.Appointments.CountAsync(a => a.PatientId == patientId));
    }

    [Fact]
    public async Task SameStudentDifferentPatients_12ConcurrentRequests_OnlyOneSucceeds()
    {
        var lockProvider = new PostgreSqlAppointmentBookingLockProvider(_fixture.DataSource);
        Guid doctorId, studentId, clinicId;
        var patientIds = new List<Guid>();

        await using (var seed = _fixture.CreateDbContext())
        {
            var doctor = IntegrationTestHelpers.CreateSyntheticUser("Prof. Multi", "prof.multi", UserRole.Professor);
            var student = IntegrationTestHelpers.CreateSyntheticUser("Aluno Concorrente", "aluno.conc", UserRole.Student);
            var clinic = Clinic.CreateBasic("Clinica Multi Aluno", "Sala 2", 20, 8, 18);
            seed.Users.AddRange(doctor, student);
            seed.Clinics.Add(clinic);
            for (var i = 0; i < 12; i++)
            {
                var p = IntegrationTestHelpers.CreateSyntheticPatient($"AlunoRace-{i}", 20000 + i);
                seed.Patients.Add(p);
                patientIds.Add(p.Id);
            }
            await seed.SaveChangesAsync();
            doctorId = doctor.Id;
            studentId = student.Id;
            clinicId = clinic.Id;
        }

        var start = new DateTime(2027, 6, 16, 14, 0, 0, DateTimeKind.Utc);
        var end = start.AddHours(1);
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var tasks = patientIds.Select(pid => Task.Run(async () =>
        {
            await gate.Task;
            var controller = CreateController(_fixture.DataSource, lockProvider, "Admin", doctorId, out var dbScope);
            using (dbScope)
            {
                return await controller.Create(new CreateAppointmentRequest(
                    pid, doctorId, clinicId, start, end, "Profilaxia", null, studentId, "Aluno Concorrente", doctorId, "Prof. Multi", null));
            }
        })).ToArray();

        gate.SetResult();
        var results = await Task.WhenAll(tasks);

        Assert.Equal(1, results.Count(r => r is ObjectResult o && o.StatusCode == 201));
        Assert.Equal(11, results.Count(r => r is ConflictObjectResult));

        await using var verify = _fixture.CreateDbContext();
        Assert.Equal(1, await verify.Appointments.CountAsync(a => a.StudentId == studentId));
    }

    [Fact]
    public async Task DifferentPatients_ClinicCapacityRespected_UnderConcurrency()
    {
        var lockProvider = new PostgreSqlAppointmentBookingLockProvider(_fixture.DataSource);
        Guid doctorId, clinicId;
        var patientIds = new List<Guid>();

        await using (var seed = _fixture.CreateDbContext())
        {
            var doctor = IntegrationTestHelpers.CreateSyntheticUser("Prof. Cap", "prof.cap", UserRole.Professor);
            // Capacidade = 2 cadeiras simultâneas
            var clinic = Clinic.CreateBasic("Clinica 2 Cadeiras", "Sala 3", 2, 8, 18);
            seed.Users.Add(doctor);
            seed.Clinics.Add(clinic);
            for (var i = 0; i < 6; i++)
            {
                var p = IntegrationTestHelpers.CreateSyntheticPatient($"Cap-{i}", 30000 + i);
                seed.Patients.Add(p);
                patientIds.Add(p.Id);
            }
            await seed.SaveChangesAsync();
            doctorId = doctor.Id;
            clinicId = clinic.Id;
        }

        var start = new DateTime(2027, 6, 17, 15, 0, 0, DateTimeKind.Utc);
        var end = start.AddHours(1);
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var tasks = patientIds.Select(pid => Task.Run(async () =>
        {
            await gate.Task;
            var controller = CreateController(_fixture.DataSource, lockProvider, "Admin", doctorId, out var dbScope);
            using (dbScope)
            {
                return await controller.Create(new CreateAppointmentRequest(
                    pid, doctorId, clinicId, start, end, "Avaliacao", null, null, null, null, null, null));
            }
        })).ToArray();

        gate.SetResult();
        var results = await Task.WhenAll(tasks);

        Assert.Equal(2, results.Count(r => r is ObjectResult o && o.StatusCode == 201));
        Assert.Equal(4, results.Count(r => r is ConflictObjectResult));

        await using var verify = _fixture.CreateDbContext();
        Assert.Equal(2, await verify.Appointments.CountAsync(a => a.ClinicId == clinicId));
    }

    [Fact]
    public async Task DifferentClinics_AllowsDifferentProfessionals_BlocksSameProfessorAcrossClinics_AllowsSameProfessorInSameClinic()
    {
        var lockProvider = new PostgreSqlAppointmentBookingLockProvider(_fixture.DataSource);
        Guid profAId, profBId, clinicAId, clinicBId, pat1Id, pat2Id, pat3Id, pat4Id;

        await using (var seed = _fixture.CreateDbContext())
        {
            var profA = IntegrationTestHelpers.CreateSyntheticUser("Prof. Alpha", "prof.a", UserRole.Professor);
            var profB = IntegrationTestHelpers.CreateSyntheticUser("Prof. Beta", "prof.b", UserRole.Professor);
            var clinicA = Clinic.CreateBasic("Clinica A", "Bloco A", 3, 8, 18);
            var clinicB = Clinic.CreateBasic("Clinica B", "Bloco B", 3, 8, 18);
            var p1 = IntegrationTestHelpers.CreateSyntheticPatient("C1", 40001);
            var p2 = IntegrationTestHelpers.CreateSyntheticPatient("C2", 40002);
            var p3 = IntegrationTestHelpers.CreateSyntheticPatient("C3", 40003);
            var p4 = IntegrationTestHelpers.CreateSyntheticPatient("C4", 40004);
            seed.Users.AddRange(profA, profB);
            seed.Clinics.AddRange(clinicA, clinicB);
            seed.Patients.AddRange(p1, p2, p3, p4);
            await seed.SaveChangesAsync();

            profAId = profA.Id;
            profBId = profB.Id;
            clinicAId = clinicA.Id;
            clinicBId = clinicB.Id;
            pat1Id = p1.Id;
            pat2Id = p2.Id;
            pat3Id = p3.Id;
            pat4Id = p4.Id;
        }

        var start = new DateTime(2027, 6, 18, 10, 0, 0, DateTimeKind.Utc);
        var end = start.AddHours(1);

        // 1) Mesmo professor (Prof. Alpha) em clínicas DIFERENTES concorrentemente -> apenas 1 sucesso, 1 conflito 409
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var crossClinicTasks = new[]
        {
            Task.Run(async () =>
            {
                await gate.Task;
                var ctrl = CreateController(_fixture.DataSource, lockProvider, "Admin", profAId, out var s);
                using (s) return await ctrl.Create(new CreateAppointmentRequest(pat1Id, profAId, clinicAId, start, end, "Endo", null, null, null, profAId, "Prof. Alpha", null));
            }),
            Task.Run(async () =>
            {
                await gate.Task;
                var ctrl = CreateController(_fixture.DataSource, lockProvider, "Admin", profAId, out var s);
                using (s) return await ctrl.Create(new CreateAppointmentRequest(pat2Id, profAId, clinicBId, start, end, "Endo", null, null, null, profAId, "Prof. Alpha", null));
            })
        };
        gate.SetResult();
        var crossResults = await Task.WhenAll(crossClinicTasks);
        Assert.Equal(1, crossResults.Count(r => r is ObjectResult o && o.StatusCode == 201));
        Assert.Equal(1, crossResults.Count(r => r is ConflictObjectResult));

        // Descobre em qual clínica o Prof. Alpha foi alocado
        await using var checkDb = _fixture.CreateDbContext();
        var allocatedClinicId = (await checkDb.Appointments.FirstAsync(a => a.ProfessorId == profAId)).ClinicId;
        var otherClinicId = allocatedClinicId == clinicAId ? clinicBId : clinicAId;

        // 2) Mesmo professor na MESMA clínica com outro paciente (supervisão simultânea permitida pelas regras atuais!) -> 201
        var ctrlSameClinic = CreateController(_fixture.DataSource, lockProvider, "Admin", profAId, out var s3);
        using (s3)
        {
            var resSame = await ctrlSameClinic.Create(new CreateAppointmentRequest(
                pat3Id, profAId, allocatedClinicId, start, end, "Perio", null, null, null, profAId, "Prof. Alpha", null));
            var obj = Assert.IsType<ObjectResult>(resSame);
            Assert.Equal(201, obj.StatusCode);
        }

        // 3) Outro professor (Prof. Beta) na outra clínica no mesmo horário -> 201
        var ctrlOtherClinic = CreateController(_fixture.DataSource, lockProvider, "Admin", profBId, out var s4);
        using (s4)
        {
            var resOther = await ctrlOtherClinic.Create(new CreateAppointmentRequest(
                pat4Id, profBId, otherClinicId, start, end, "Cirurgia", null, null, null, profBId, "Prof. Beta", null));
            var obj = Assert.IsType<ObjectResult>(resOther);
            Assert.Equal(201, obj.StatusCode);
        }
    }

    [Fact]
    public async Task DirectDatabaseInsertsBypassingApi_BlockedByPostgreSqlExclusionConstraints_AndAllowCancelledStatus()
    {
        Guid profId, studentId, clinicAId, clinicBId, pat1Id, pat2Id, pat3Id;
        await using (var seed = _fixture.CreateDbContext())
        {
            var prof = IntegrationTestHelpers.CreateSyntheticUser("Prof. DB", "prof.db", UserRole.Professor);
            var student = IntegrationTestHelpers.CreateSyntheticUser("Aluno DB", "aluno.db", UserRole.Student);
            var clinicA = Clinic.CreateBasic("Clinica DB A", "S1", 5, 8, 18);
            var clinicB = Clinic.CreateBasic("Clinica DB B", "S2", 5, 8, 18);
            var p1 = IntegrationTestHelpers.CreateSyntheticPatient("DB1", 50001);
            var p2 = IntegrationTestHelpers.CreateSyntheticPatient("DB2", 50002);
            var p3 = IntegrationTestHelpers.CreateSyntheticPatient("DB3", 50003);
            seed.Users.AddRange(prof, student);
            seed.Clinics.AddRange(clinicA, clinicB);
            seed.Patients.AddRange(p1, p2, p3);
            await seed.SaveChangesAsync();

            profId = prof.Id;
            studentId = student.Id;
            clinicAId = clinicA.Id;
            clinicBId = clinicB.Id;
            pat1Id = p1.Id;
            pat2Id = p2.Id;
            pat3Id = p3.Id;
        }

        var start = new DateTime(2027, 6, 20, 9, 0, 0, DateTimeKind.Utc);
        var end = start.AddHours(1);

        await using (var db = _fixture.CreateDbContext())
        {
            db.Appointments.Add(Appointment.Create(pat1Id, profId, start, end, clinicAId, "Base", null, studentId, "Aluno DB", profId, "Prof. DB"));
            await db.SaveChangesAsync();
        }

        // 1) Sobreposição de paciente direto no banco -> 23P01 uq_agendamentos_patient_active_overlap
        await using (var db = _fixture.CreateDbContext())
        {
            db.Appointments.Add(Appointment.Create(pat1Id, profId, start.AddMinutes(30), end.AddMinutes(30), clinicAId));
            var ex = await Assert.ThrowsAsync<DbUpdateException>(() => db.SaveChangesAsync());
            var pg = Assert.IsType<PostgresException>(ex.InnerException);
            Assert.Equal(PostgresErrorCodes.ExclusionViolation, pg.SqlState);
            Assert.Equal("uq_agendamentos_patient_active_overlap", pg.ConstraintName);
        }

        // 2) Sobreposição de aluno direto no banco -> 23P01 uq_agendamentos_student_active_overlap
        await using (var db = _fixture.CreateDbContext())
        {
            db.Appointments.Add(Appointment.Create(pat2Id, profId, start.AddMinutes(15), end.AddMinutes(15), clinicAId, studentId: studentId));
            var ex = await Assert.ThrowsAsync<DbUpdateException>(() => db.SaveChangesAsync());
            var pg = Assert.IsType<PostgresException>(ex.InnerException);
            Assert.Equal(PostgresErrorCodes.ExclusionViolation, pg.SqlState);
            Assert.Equal("uq_agendamentos_student_active_overlap", pg.ConstraintName);
        }

        // 3) Sobreposição de professor em clínica DIFERENTE direto no banco -> 23P01 uq_agendamentos_professor_cross_clinic_overlap
        await using (var db = _fixture.CreateDbContext())
        {
            db.Appointments.Add(Appointment.Create(pat3Id, profId, start.AddMinutes(10), end.AddMinutes(10), clinicBId, professorId: profId));
            var ex = await Assert.ThrowsAsync<DbUpdateException>(() => db.SaveChangesAsync());
            var pg = Assert.IsType<PostgresException>(ex.InnerException);
            Assert.Equal(PostgresErrorCodes.ExclusionViolation, pg.SqlState);
            Assert.Equal("uq_agendamentos_professor_cross_clinic_overlap", pg.ConstraintName);
        }

        // 4) Agendamento cancelado NÃO ocupa horário (permite novo agendamento no mesmo intervalo)
        await using (var db = _fixture.CreateDbContext())
        {
            var cancelled = Appointment.Create(pat1Id, profId, start, end, clinicAId);
            cancelled.UpdateStatus(AppointmentStatus.Cancelled);
            db.Appointments.Add(cancelled);
            await db.SaveChangesAsync();
            Assert.Equal(2, await db.Appointments.CountAsync(a => a.PatientId == pat1Id));
        }
    }

    [Fact]
    public async Task TwoIndependentApiInstances_SharingSamePostgreSql_PreserveExactConcurrencyIntegrity()
    {
        // Simula 2 réplicas completamente isoladas da API:
        // cada uma possui seu próprio NpgsqlDataSource e seu próprio PostgreSqlAppointmentBookingLockProvider
        // (sem compartilhar NENHUM SemaphoreSlim em memória!). Toda coordenação ocorre via PostgreSQL real.
        await using var instanceADataSource = _fixture.CreateIndependentDataSource(maxPoolSize: 25);
        await using var instanceBDataSource = _fixture.CreateIndependentDataSource(maxPoolSize: 25);
        var locksInstanceA = new PostgreSqlAppointmentBookingLockProvider(instanceADataSource);
        var locksInstanceB = new PostgreSqlAppointmentBookingLockProvider(instanceBDataSource);

        Guid doctorId, clinicId, sharedPatientId;
        var capacityPatientIds = new List<Guid>();
        Guid capacityClinicId;

        await using (var seed = _fixture.CreateDbContext())
        {
            var doctor = IntegrationTestHelpers.CreateSyntheticUser("Prof. Dual", "prof.dual", UserRole.Professor);
            var clinic1 = Clinic.CreateBasic("Clinica Dual Pat", "S1", 5, 8, 18);
            var clinicCap2 = Clinic.CreateBasic("Clinica Dual Cap2", "S2", 2, 8, 18);
            var sharedPat = IntegrationTestHelpers.CreateSyntheticPatient("DualShared", 60001);
            seed.Users.Add(doctor);
            seed.Clinics.AddRange(clinic1, clinicCap2);
            seed.Patients.Add(sharedPat);
            for (var i = 0; i < 8; i++)
            {
                var p = IntegrationTestHelpers.CreateSyntheticPatient($"DualCap-{i}", 60100 + i);
                seed.Patients.Add(p);
                capacityPatientIds.Add(p.Id);
            }
            await seed.SaveChangesAsync();
            doctorId = doctor.Id;
            clinicId = clinic1.Id;
            capacityClinicId = clinicCap2.Id;
            sharedPatientId = sharedPat.Id;
        }

        var start1 = new DateTime(2027, 7, 1, 10, 0, 0, DateTimeKind.Utc);
        var end1 = start1.AddHours(1);
        var gate1 = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        // 10 requisições simultâneas alternando entre Instância A e Instância B para o mesmo paciente/horário
        var racePatientTasks = Enumerable.Range(0, 10).Select(i => Task.Run(async () =>
        {
            await gate1.Task;
            var ds = (i % 2 == 0) ? instanceADataSource : instanceBDataSource;
            var locks = (i % 2 == 0) ? locksInstanceA : locksInstanceB;
            var ctrl = CreateController(ds, locks, "Admin", doctorId, out var scope);
            using (scope)
            {
                return await ctrl.Create(new CreateAppointmentRequest(
                    sharedPatientId, doctorId, clinicId, start1, end1, "Restauracao", null, null, null, null, null, null));
            }
        })).ToArray();

        gate1.SetResult();
        var racePatientResults = await Task.WhenAll(racePatientTasks);
        Assert.Equal(1, racePatientResults.Count(r => r is ObjectResult o && o.StatusCode == 201));
        Assert.Equal(9, racePatientResults.Count(r => r is ConflictObjectResult));

        // 8 requisições simultâneas entre Instância A e Instância B competindo por 2 cadeiras (pacientes diferentes)
        var start2 = new DateTime(2027, 7, 2, 14, 0, 0, DateTimeKind.Utc);
        var end2 = start2.AddHours(1);
        var gate2 = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var raceCapTasks = capacityPatientIds.Select((pid, idx) => Task.Run(async () =>
        {
            await gate2.Task;
            var ds = (idx % 2 == 0) ? instanceADataSource : instanceBDataSource;
            var locks = (idx % 2 == 0) ? locksInstanceA : locksInstanceB;
            var ctrl = CreateController(ds, locks, "Admin", doctorId, out var scope);
            using (scope)
            {
                return await ctrl.Create(new CreateAppointmentRequest(
                    pid, doctorId, capacityClinicId, start2, end2, "Limpeza", null, null, null, null, null, null));
            }
        })).ToArray();

        gate2.SetResult();
        var raceCapResults = await Task.WhenAll(raceCapTasks);
        Assert.Equal(2, raceCapResults.Count(r => r is ObjectResult o && o.StatusCode == 201));
        Assert.Equal(6, raceCapResults.Count(r => r is ConflictObjectResult));

        await using var verify = _fixture.CreateDbContext();
        Assert.Equal(1, await verify.Appointments.CountAsync(a => a.PatientId == sharedPatientId));
        Assert.Equal(2, await verify.Appointments.CountAsync(a => a.ClinicId == capacityClinicId));
    }

    [Fact]
    public async Task RollbackAfterFailure_And_LockReleaseAfterException_KeepDatabaseAndAdvisoryLocksClean()
    {
        var lockProvider = new PostgreSqlAppointmentBookingLockProvider(_fixture.DataSource);
        Guid doctorId, clinicId, patientId;

        await using (var seed = _fixture.CreateDbContext())
        {
            var doctor = IntegrationTestHelpers.CreateSyntheticUser("Prof. RB", "prof.rb", UserRole.Professor);
            var clinic = Clinic.CreateBasic("Clinica RB", "S1", 2, 8, 18);
            var patient = IntegrationTestHelpers.CreateSyntheticPatient("Rollback", 65001);
            seed.Users.Add(doctor);
            seed.Clinics.Add(clinic);
            seed.Patients.Add(patient);
            await seed.SaveChangesAsync();
            doctorId = doctor.Id;
            clinicId = clinic.Id;
            patientId = patient.Id;
        }

        var start = new DateTime(2027, 7, 5, 11, 0, 0, DateTimeKind.Utc);
        var end = start.AddHours(1);

        // 1) Exceção dentro do bloco de lock libera pg_advisory_lock e SemaphoreSlim imediatamente
        await Assert.ThrowsAsync<InvalidOperationException>(async () =>
        {
            using (await lockProvider.AcquirePatientAndDateLocksAsync(patientId, start, end))
            {
                throw new InvalidOperationException("Falha simulada dentro da seção crítica");
            }
        });

        // Verifica em pg_locks que não restou nenhum advisory lock retido
        await using (var conn = await _fixture.DataSource.OpenConnectionAsync())
        await using (var cmd = conn.CreateCommand())
        {
            cmd.CommandText = "SELECT count(*) FROM pg_locks WHERE locktype = 'advisory';";
            Assert.Equal(0L, (long)(await cmd.ExecuteScalarAsync())!);
        }

        // 2) Rollback transacional em falha de FK garante atomicidade (paciente intermediário não persiste)
        var rollbackPatient = IntegrationTestHelpers.CreateSyntheticPatient("TxRollback", 65002);
        await using (var db = _fixture.CreateDbContext())
        {
            await using var tx = await db.Database.BeginTransactionAsync();
            db.Patients.Add(rollbackPatient);
            await db.SaveChangesAsync();

            // Insere agendamento apontando para clínica inexistente -> dispara FK violation 23503
            db.Appointments.Add(Appointment.Create(rollbackPatient.Id, doctorId, start, end, Guid.NewGuid()));
            await Assert.ThrowsAsync<DbUpdateException>(() => db.SaveChangesAsync());
            await tx.RollbackAsync();
        }

        await using (var verify = _fixture.CreateDbContext())
        {
            Assert.False(await verify.Patients.AnyAsync(p => p.Id == rollbackPatient.Id));
        }

        // 3) Agendamento subsequente no mesmo horário adquire o lock liberado e conclui com sucesso (201)
        var ctrl = CreateController(_fixture.DataSource, lockProvider, "Admin", doctorId, out var scope);
        using (scope)
        {
            var res = await ctrl.Create(new CreateAppointmentRequest(
                patientId, doctorId, clinicId, start, end, "PosExcecao", null, null, null, null, null, null));
            var created = Assert.IsType<ObjectResult>(res);
            Assert.Equal(201, created.StatusCode);
        }
    }

    [Fact]
    public async Task ConcurrentClaim_And_RescheduleVsCreate_MaintainStrictConsistency()
    {
        var lockProvider = new PostgreSqlAppointmentBookingLockProvider(_fixture.DataSource);
        Guid doctorId, clinicId, pat1Id, pat2Id, arrivedApptId;
        var studentIds = new List<Guid>();

        await using (var seed = _fixture.CreateDbContext())
        {
            var doctor = IntegrationTestHelpers.CreateSyntheticUser("Prof. Claim", "prof.claim", UserRole.Professor);
            var clinic = Clinic.CreateBasic("Clinica Claim", "S1", 1, 8, 18);
            var p1 = IntegrationTestHelpers.CreateSyntheticPatient("Claim1", 68001);
            var p2 = IntegrationTestHelpers.CreateSyntheticPatient("Claim2", 68002);
            seed.Users.Add(doctor);
            seed.Clinics.Add(clinic);
            seed.Patients.AddRange(p1, p2);
            for (var i = 0; i < 6; i++)
            {
                var st = IntegrationTestHelpers.CreateSyntheticUser($"Aluno Claim {i}", $"aclaim{i}", UserRole.Student);
                seed.Users.Add(st);
                studentIds.Add(st.Id);
            }
            var start = new DateTime(2027, 7, 10, 14, 0, 0, DateTimeKind.Utc);
            var appt = Appointment.Create(p1.Id, doctor.Id, start, start.AddHours(1), clinic.Id);
            appt.RegisterArrival();
            seed.Appointments.Add(appt);
            await seed.SaveChangesAsync();

            doctorId = doctor.Id;
            clinicId = clinic.Id;
            pat1Id = p1.Id;
            pat2Id = p2.Id;
            arrivedApptId = appt.Id;
        }

        // 1) 6 alunos disputam simultaneamente o Claim do mesmo agendamento Arrived -> exatamente 1 sucesso (200), 5 conflitos (409)
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);
        var claimTasks = studentIds.Select((sid, i) => Task.Run(async () =>
        {
            await gate.Task;
            var ctrl = CreateController(_fixture.DataSource, lockProvider, "Student", sid, out var scope);
            using (scope)
            {
                return await ctrl.Claim(arrivedApptId, new ClaimAppointmentRequest($"Aluno Claim {i}", StartImmediately: true));
            }
        })).ToArray();
        gate.SetResult();
        var claimResults = await Task.WhenAll(claimTasks);

        Assert.Equal(1, claimResults.Count(r => r is OkObjectResult));
        Assert.Equal(5, claimResults.Count(r => r is ConflictObjectResult));

        // 2) Reschedule do agendamento 1 para 16:00 disputando com Create de pat2 às 16:00 na clínica capacidade 1 -> somente 1 ocupa 16:00
        var targetStart = new DateTime(2027, 7, 10, 16, 0, 0, DateTimeKind.Utc);
        var targetEnd = targetStart.AddHours(1);
        var gate2 = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        var tReschedule = Task.Run(async () =>
        {
            await gate2.Task;
            var ctrl = CreateController(_fixture.DataSource, lockProvider, "Admin", doctorId, out var scope);
            using (scope) return await ctrl.Reschedule(arrivedApptId, new RescheduleRequest(targetStart, targetEnd));
        });
        var tCreate = Task.Run(async () =>
        {
            await gate2.Task;
            var ctrl = CreateController(_fixture.DataSource, lockProvider, "Admin", doctorId, out var scope);
            using (scope) return await ctrl.Create(new CreateAppointmentRequest(pat2Id, doctorId, clinicId, targetStart, targetEnd, "Outro", null, null, null, null, null, null));
        });
        gate2.SetResult();
        await Task.WhenAll(tReschedule, tCreate);

        await using var verify = _fixture.CreateDbContext();
        var at16 = await verify.Appointments.CountAsync(a => a.ClinicId == clinicId && a.StartTime == targetStart);
        Assert.Equal(1, at16);
    }
}
