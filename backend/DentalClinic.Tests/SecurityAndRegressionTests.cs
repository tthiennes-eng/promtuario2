using System.Text;
using System.Text.Json;
using DentalClinic.Api.Controllers;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Services;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using DentalClinic.Core.Domain.ValueObjects;
using DentalClinic.Infrastructure.Persistence.Repositories;
using DentalClinic.Infrastructure.Security;
using DentalClinic.Infrastructure.Storage;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace DentalClinic.Tests;

public class SecurityAndRegressionTests
{
    private static Patient NewPatient(string name = "Paciente Teste", string cpf = "52998224725") =>
        new()
        {
            FullName = name,
            CPF = cpf,
            BirthDate = new DateTime(1995, 5, 10, 0, 0, 0, DateTimeKind.Utc),
            Phone = "98999990000",
            IsActive = true
        };

    private static User NewUser(string name, string email, UserRole role, string? passwordHash = null)
    {
        var user = User.Create(name, email, "", null, null, null, role);
        if (!string.IsNullOrEmpty(passwordHash))
            user.SetPasswordHash(passwordHash);
        user.Activate();
        return user;
    }

    [Fact]
    public void EvolutionConfiguration_UsesRestrictOnAllForeignKeys_Crit02()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var entityType = db.Model.FindEntityType(typeof(Evolution));
        Assert.NotNull(entityType);

        var foreignKeys = entityType!.GetForeignKeys().ToList();
        Assert.True(foreignKeys.Count >= 4, "Evolution should have Patient, Student, Professor, and Clinic FKs");
        foreach (var fk in foreignKeys)
        {
            Assert.Equal(DeleteBehavior.Restrict, fk.DeleteBehavior);
        }
    }

    [Fact]
    public async Task LogAuditoriaRepository_GetPagedAsync_FiltersByResourceIdWithoutCrash_Crit03()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var repo = new LogAuditoriaRepository(db);
        var targetId = Guid.NewGuid().ToString();

        await repo.CreateAsync(new LogAuditoria
        {
            UsuarioId = Guid.NewGuid(),
            Acao = "READ",
            Recurso = "Patients",
            IpAddress = "127.0.0.1",
            UserAgent = "TestAgent",
            Detalhes = JsonSerializer.Serialize(new { resourceId = targetId })
        });
        await repo.CreateAsync(new LogAuditoria
        {
            UsuarioId = Guid.NewGuid(),
            Acao = "READ",
            Recurso = "Patients",
            IpAddress = "127.0.0.1",
            UserAgent = "TestAgent",
            Detalhes = JsonSerializer.Serialize(new { resourceId = Guid.NewGuid().ToString() })
        });
        await repo.SaveChangesAsync();

        var (items, total) = await repo.GetPagedAsync(1, 20, null, null, targetId);
        Assert.Equal(1, total);
        Assert.Single(items);
        Assert.Contains(targetId, items[0].Detalhes ?? string.Empty, StringComparison.OrdinalIgnoreCase);
    }

    [Fact]
    public async Task ProntuarioController_BlocksReceptionistAndUnlinkedStudent_Crit05()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var prontuarioRepo = new ProntuarioRepository(db);
        var planRepo = new TreatmentPlanRepository(db);
        var anexoRepo = new AnexoRepository(db);
        var apptRepo = new AppointmentRepository(db);

        var clinic = Clinic.CreateBasic("Clinica I", "Desc", 4, 8, 18, "Bloco A");
        var patient = NewPatient();
        var linkedStudent = NewUser("Aluno Vinculado", "vinculado@ufma.br", UserRole.Student);
        var otherStudent = NewUser("Outro Aluno", "outro@ufma.br", UserRole.Student);
        var prof = NewUser("Prof", "prof@ufma.br", UserRole.Professor);

        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        db.Users.AddRange(linkedStudent, otherStudent, prof);
        db.Appointments.Add(Appointment.Create(
            patient.Id, prof.Id, DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2), clinic.Id,
            studentId: linkedStudent.Id, professorId: prof.Id));
        await db.SaveChangesAsync();

        var controller = new ProntuarioController(prontuarioRepo, planRepo, anexoRepo, apptRepo, null!);

        // Recepcionista não pode ler fichas clínicas
        controller.WithUser("Receptionist");
        Assert.IsType<ForbidResult>(await controller.GetOdontogram(patient.Id));
        Assert.IsType<ForbidResult>(await controller.GetClinicalSheet(patient.Id, "anamnese"));

        // Recepcionista PODE salvar TCLE (ficha administrativa)
        var tcleResult = await controller.SaveClinicalSheet(
            patient.Id, "tcle", JsonDocument.Parse("{\"accepted\":true}").RootElement.Clone());
        Assert.IsType<OkObjectResult>(tcleResult);

        // Aluno SEM vínculo não pode ler/escrever prontuário de terceiro (IDOR)
        controller.WithUser("Student", otherStudent.Id);
        Assert.IsType<ForbidResult>(await controller.GetOdontogram(patient.Id));
        Assert.IsType<ForbidResult>(await controller.SaveClinicalSheet(
            patient.Id, "anamnese", JsonDocument.Parse("{\"queixa\":\"dor\"}").RootElement.Clone()));

        // Aluno COM vínculo (agendamento) pode ler e escrever anamnese
        controller.WithUser("Student", linkedStudent.Id);
        var linkedGet = await controller.GetOdontogram(patient.Id);
        Assert.True(linkedGet is OkObjectResult or NoContentResult);
        var linkedSave = await controller.SaveClinicalSheet(
            patient.Id, "anamnese", JsonDocument.Parse("{\"queixa\":\"dor\"}").RootElement.Clone());
        Assert.IsType<OkObjectResult>(linkedSave);
    }

    [Fact]
    public async Task AppointmentsController_GetById_ReturnsAppointment_Crit10_AndFailClosed_High01()
    {
        var appt = Appointment.Create(
            Guid.NewGuid(), Guid.NewGuid(),
            DateTime.UtcNow.AddHours(2), DateTime.UtcNow.AddHours(3), Guid.NewGuid());
        var repo = new InMemoryAppointmentRepo(appt);
        var controller = new AppointmentsController(
            repo, null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!);

        // HIGH-01: Usuário não autenticado não deve passar CanManageSchedule (fail-closed)
        controller.WithAnonymousUser();
        using (var doc = JsonDocument.Parse("\"Confirmed\""))
        {
            Assert.IsType<ForbidResult>(await controller.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone())));
        }

        // CRIT-10: GET /api/appointments/{id} deve existir e retornar 200 (evita deleção no sync)
        controller.WithUser("Admin");
        var getOk = Assert.IsType<OkObjectResult>(await controller.GetById(appt.Id));
        Assert.NotNull(getOk.Value);
        Assert.IsType<NotFoundResult>(await controller.GetById(Guid.NewGuid()));
    }

    [Fact]
    public async Task ReportsController_FailClosedWhenUnauthenticated_High01()
    {
        var payload = new Dictionary<string, object>
        {
            ["patientDataset"] = new List<Dictionary<string, object?>> { new() { ["code"] = "P1" } },
            ["management"] = new Dictionary<string, object>
            {
                ["productivityByStudent"] = new List<Dictionary<string, object>> { new() { ["name"] = "A1" } },
                ["productivityByProfessor"] = new List<Dictionary<string, object>> { new() { ["name"] = "P1" } }
            },
            ["quality"] = new Dictionary<string, object>
            {
                ["audit"] = new Dictionary<string, object>
                {
                    ["topEditors"] = new List<Dictionary<string, object>> { new() { ["name"] = "Admin" } }
                }
            }
        };

        var controller = new ReportsController(new StubReportRepo(payload), new InMemoryClinicRepo(), NullLogger<ReportsController>.Instance)
            .WithAnonymousUser();

        var res = Assert.IsType<OkObjectResult>(await controller.GetStatisticalStudies(null, null, null));
        var data = Assert.IsType<Dictionary<string, object>>(res.Value);
        Assert.Empty((List<Dictionary<string, object?>>)data["patientDataset"]);
    }

    [Fact]
    public async Task TreatmentPlansController_StudentAppendingToApprovedPlanRevertsToDraft_AndBlocksAddItemOnCompleted_High02()
    {
        var patientId = Guid.NewGuid();
        var studentId = Guid.NewGuid();
        var plan = TreatmentPlan.Create(patientId, studentId, "Plano Inicial");
        plan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, 11, null);
        plan.Approve();

        var repo = new InMemoryTreatmentPlanRepo(plan);
        var controller = new TreatmentPlansController(repo, NullLogger<TreatmentPlansController>.Instance, null!)
            .WithUser("Student", studentId);

        // Aluno anexando item a plano Approved -> volta para Draft exigindo nova aprovação docente
        var appendRes = await controller.Create(new CreateTreatmentPlanRequest(
            patientId,
            "Plano Inicial",
            new List<TreatmentPlanItemInput>
            {
                new(Guid.NewGuid(), "Restauração", 0m, 16, null)
            }));
        Assert.IsType<OkObjectResult>(appendRes);
        Assert.Equal(TreatmentPlanStatus.Draft, plan.Status);

        // Conclui todos os itens e valida que AddItem em plano Completed é bloqueado
        plan.Approve();
        foreach (var item in plan.Items)
            plan.UpdateItemStatus(item.Id, TreatmentItemStatus.Completed);
        Assert.Equal(TreatmentPlanStatus.Completed, plan.Status);

        var addOnCompleted = await controller.AddItem(plan.Id, new AddTreatmentItemRequest(Guid.NewGuid(), "Extração", 0m, 18, null));
        Assert.IsType<ConflictObjectResult>(addOnCompleted);
    }

    [Fact]
    public void JwtKeyResolver_IgnoresEmptyEnvVar_AndUsesSameEphemeralKeyInDev_High03()
    {
        var prev = Environment.GetEnvironmentVariable("JWT_SECRET_KEY");
        try
        {
            Environment.SetEnvironmentVariable("JWT_SECRET_KEY", "   ");
            var cfg = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?>
                {
                    ["Jwt:Key"] = "ConfiguredKeyWithMoreThanThirtyTwoCharacters!123"
                })
                .Build();
            var bytes = JwtKeyResolver.ResolveJwtKeyBytes(cfg, isDevelopment: false);
            Assert.Equal("ConfiguredKeyWithMoreThanThirtyTwoCharacters!123", Encoding.UTF8.GetString(bytes));

            var emptyCfg = new ConfigurationBuilder().Build();
            Assert.Throws<InvalidOperationException>(() => JwtKeyResolver.ResolveJwtKeyBytes(emptyCfg, isDevelopment: false));

            var devKey1 = JwtKeyResolver.ResolveJwtKeyBytes(emptyCfg, isDevelopment: true);
            var devKey2 = JwtKeyResolver.ResolveJwtKeyBytes(emptyCfg, isDevelopment: true);
            Assert.Equal(devKey1, devKey2);
            Assert.True(devKey1.Length >= 32);
        }
        finally
        {
            Environment.SetEnvironmentVariable("JWT_SECRET_KEY", prev);
        }
    }

    [Fact]
    public async Task AuthService_HashesRefreshToken_AndRevokesAllOnReplay_High04()
    {
        var userRepo = new InMemoryUserRepo();
        var sessionRepo = new TrackingUserSessionRepo();
        var hasher = new PasswordHasher();
        var cfg = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "TestSecretKeyWithMoreThan32Characters123456!",
                ["Jwt:Issuer"] = "DentalClinic.Api",
                ["Jwt:Audience"] = "DentalClinic.App",
                ["Jwt:RefreshTokenExpirationDays"] = "14"
            })
            .Build();
        var tokenService = new TokenService(cfg);
        var authService = new AuthService(userRepo, sessionRepo, tokenService, hasher, NullLogger<AuthService>.Instance, cfg);

        var user = NewUser("Prof", "prof.replay@ufma.br", UserRole.Professor, hasher.HashPassword("SenhaForte123!"));
        await userRepo.AddAsync(user);

        var login = await authService.AuthenticateAsync(new LoginDto("prof.replay@ufma.br", "SenhaForte123!"));
        Assert.True(login.Success);
        var rawRefresh1 = login.Data!.RefreshToken;

        // Refresh token persistido deve estar em hash SHA-256 (nunca texto puro)
        var storedSession = await sessionRepo.GetByTokenAsync(rawRefresh1);
        Assert.NotNull(storedSession);
        Assert.NotEqual(rawRefresh1, storedSession!.Token);
        Assert.Equal(UserSession.HashToken(rawRefresh1), storedSession.Token);

        // Primeira rotação funciona
        var rotated = await authService.RefreshTokenAsync(new RefreshTokenRequest(rawRefresh1));
        Assert.True(rotated.Success);
        var rawRefresh2 = rotated.Data!.RefreshToken;
        Assert.True(await sessionRepo.HasActiveSessionAsync(user.Id));

        // Reuso (replay) do token antigo deve falhar E revogar TODAS as sessões do usuário (incluindo rawRefresh2)
        var replay = await authService.RefreshTokenAsync(new RefreshTokenRequest(rawRefresh1));
        Assert.False(replay.Success);
        Assert.Contains(user.Id, sessionRepo.RevokedUserIds);
        Assert.False(await sessionRepo.HasActiveSessionAsync(user.Id));

        var afterReplay = await authService.RefreshTokenAsync(new RefreshTokenRequest(rawRefresh2));
        Assert.False(afterReplay.Success);
    }

    [Fact]
    public async Task LocalStorageService_BlocksPathTraversalAndDisallowedExtensions_High07()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"dental_storage_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            var cfg = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?>
                {
                    ["Storage:LocalPath"] = tempDir,
                    ["Storage:MaxFileSizeBytes"] = "1024"
                })
                .Build();
            var storage = new LocalStorageService(cfg, tempDir);

            // Extensão proibida (.html)
            await using (var s = new MemoryStream(Encoding.UTF8.GetBytes("<script>alert(1)</script>")))
            {
                await Assert.ThrowsAsync<InvalidOperationException>(() => storage.UploadFileAsync(s, "xss.html", "text/html"));
            }

            // Tamanho acima do limite
            await using (var big = new MemoryStream(new byte[2048]))
            {
                await Assert.ThrowsAsync<InvalidOperationException>(() => storage.UploadFileAsync(big, "big.pdf", "application/pdf"));
            }

            // Tentativa de traversal no DeleteFileAsync não deleta arquivo fora da pasta
            var outsideFile = Path.Combine(Path.GetTempPath(), $"dental_outside_{Guid.NewGuid():N}.txt");
            await File.WriteAllTextAsync(outsideFile, "keep-me");
            try
            {
                await storage.DeleteFileAsync($"../{Path.GetFileName(outsideFile)}");
                Assert.True(File.Exists(outsideFile), "Path traversal must never delete files outside storage root");
            }
            finally
            {
                if (File.Exists(outsideFile)) File.Delete(outsideFile);
            }
        }
        finally
        {
            if (Directory.Exists(tempDir)) Directory.Delete(tempDir, recursive: true);
        }
    }

    [Fact]
    public async Task AnexosController_ServesXmlAsAttachmentWithNosniffAndCsp_High07()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"dental_anexo_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            var xmlFile = Path.Combine(tempDir, "payload.xml");
            await File.WriteAllTextAsync(xmlFile, "<?xml version=\"1.0\"?><root/>");

            using var db = TestHelpers.CreateInMemoryDb();
            var patient = NewPatient();
            var anexo = Anexo.Create(
                patient.Id,
                "payload.xml",
                "Documento",
                "/uploads/payload.xml",
                32,
                Guid.NewGuid());
            db.Patients.Add(patient);
            db.Anexos.Add(anexo);
            await db.SaveChangesAsync();

            var cfg = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?> { ["Storage:LocalPath"] = tempDir })
                .Build();
            var controller = new AnexosController(
                new LocalStorageService(cfg, tempDir),
                new AnexoRepository(db),
                cfg,
                NullLogger<AnexosController>.Instance)
                .WithUser("Admin");

            var res = await controller.GetFile(anexo.Id);
            var fileResult = Assert.IsType<PhysicalFileResult>(res);
            Assert.Equal("application/octet-stream", fileResult.ContentType);
            Assert.Equal("payload.xml", fileResult.FileDownloadName);
            Assert.Equal("nosniff", controller.Response.Headers["X-Content-Type-Options"].ToString());
            Assert.Contains("sandbox", controller.Response.Headers["Content-Security-Policy"].ToString());
        }
        finally
        {
            if (Directory.Exists(tempDir)) Directory.Delete(tempDir, recursive: true);
        }
    }

    [Fact]
    public async Task UsersController_DoesNotExposeEmailSearchOracleToNonAdmins_High08()
    {
        var repo = new InMemoryUserRepo();
        var prof = NewUser("Prof Maria", "segredo.pessoal@ufma.br", UserRole.Professor);
        await repo.AddAsync(prof);

        var controller = new UsersController(repo, new StubHasher(), NullLogger<UsersController>.Instance);

        controller.WithUser("Student");
        var studentRes = Assert.IsType<OkObjectResult>(await controller.Get(search: "segredo.pessoal"));
        var studentList = Assert.IsAssignableFrom<IEnumerable<UserDto>>(studentRes.Value).ToList();
        Assert.Empty(studentList);

        var studentByName = Assert.IsType<OkObjectResult>(await controller.Get(search: "Maria"));
        var byNameList = Assert.IsAssignableFrom<IEnumerable<UserDto>>(studentByName.Value).ToList();
        Assert.Single(byNameList);
        Assert.Equal(string.Empty, byNameList[0].Email);

        controller.WithUser("Admin");
        var adminRes = Assert.IsType<OkObjectResult>(await controller.Get(search: "segredo.pessoal"));
        var adminList = Assert.IsAssignableFrom<IEnumerable<UserDto>>(adminRes.Value).ToList();
        Assert.Single(adminList);
        Assert.Equal("segredo.pessoal@ufma.br", adminList[0].Email);

        Assert.IsType<BadRequestObjectResult>(await controller.Get(role: "cargo_inexistente"));
    }

    [Fact]
    public async Task AppointmentsController_DeniesStudentStartOnUnassignedAppointment_High09()
    {
        var studentId = Guid.NewGuid();
        var unassigned = Appointment.Create(
            Guid.NewGuid(), Guid.NewGuid(),
            DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2),
            Guid.NewGuid(), studentId: null);

        var controller = new AppointmentsController(
            new InMemoryAppointmentRepo(unassigned), null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!)
            .WithUser("Student", studentId);

        Assert.IsType<ForbidResult>(await controller.RegisterStart(unassigned.Id));
        Assert.IsType<ForbidResult>(await controller.RegisterFinish(unassigned.Id));
    }

    [Fact]
    public async Task EvolutionsController_ValidatesProfessorIdRole_High10()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var prontuarioRepo = new ProntuarioRepository(db);
        var userRepo = new UserRepository(db);
        var apptRepo = new AppointmentRepository(db);

        var clinic = Clinic.CreateBasic("Clinica II", "Desc", 4, 8, 18, "Bloco B");
        var patient = NewPatient("Paciente Evo");
        var studentA = NewUser("Aluno A", "alunoa@ufma.br", UserRole.Student);
        var studentB = NewUser("Aluno B", "alunob@ufma.br", UserRole.Student);
        var prof = NewUser("Prof Real", "profreal@ufma.br", UserRole.Professor);
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        db.Users.AddRange(studentA, studentB, prof);
        db.Appointments.Add(Appointment.Create(patient.Id, prof.Id, DateTime.UtcNow, DateTime.UtcNow.AddHours(1), clinic.Id, studentId: studentA.Id, professorId: prof.Id));
        await db.SaveChangesAsync();

        var controller = new EvolutionsController(prontuarioRepo, NullLogger<EvolutionsController>.Instance, null!, apptRepo, userRepo)
            .WithUser("Student", studentA.Id);

        // Tentar apontar outro Student como ProfessorId deve retornar 400
        var invalidProf = await controller.Create(new CreateEvolutionRequest(
            patient.Id, "Procedimento realizado", studentB.Id, clinic.Id));
        Assert.IsType<BadRequestObjectResult>(invalidProf);

        // Apontar um Professor válido deve funcionar (200)
        var validProf = await controller.Create(new CreateEvolutionRequest(
            patient.Id, "Procedimento realizado", prof.Id, clinic.Id));
        Assert.IsType<OkObjectResult>(validProf);
    }

    [Fact]
    public async Task LogsController_RejectsDisallowedClientAction_AndHonorsOccurredAt_High11()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var repo = new LogAuditoriaRepository(db);
        var controller = new LogsController(repo, NullLogger<LogsController>.Instance)
            .WithUser("Student");

        // Ação forjada fora da allowlist -> 400
        var forged = await controller.RegisterAccess(new RegisterAuditAccessRequest("123", "DELETE_ALL_PATIENTS"));
        Assert.IsType<BadRequestObjectResult>(forged);

        // Ação permitida com OccurredAt retroativo válido (MED-11)
        var pastUtc = DateTime.UtcNow.AddHours(-2);
        var ok = await controller.RegisterAccess(new RegisterAuditAccessRequest(Guid.NewGuid().ToString(), "VIEW_PRONTUARIO", pastUtc));
        var created = Assert.IsType<ObjectResult>(ok);
        Assert.Equal(201, created.StatusCode);

        var (items, total) = await repo.GetPagedAsync(1, 10, null, "VIEW_PRONTUARIO", null);
        Assert.Equal(1, total);
        Assert.True(Math.Abs((items[0].DataHora - pastUtc).TotalSeconds) < 2);
    }

    [Fact]
    public async Task AppointmentRepository_UpdateAsync_DoesNotOverwriteConcurrentPatientChanges_High12()
    {
        var dbName = $"high12_{Guid.NewGuid():N}";
        Guid apptId;
        Guid patientId;

        using (var seedDb = TestHelpers.CreateInMemoryDb(dbName))
        {
            var clinic = Clinic.CreateBasic("Clinica III", "Desc", 4, 8, 18, "Bloco C");
            var patient = NewPatient("Nome Original");
            var doctor = NewUser("Doc", "doc@ufma.br", UserRole.Professor);
            var appt = Appointment.Create(patient.Id, doctor.Id, DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2), clinic.Id);
            seedDb.Clinics.Add(clinic);
            seedDb.Patients.Add(patient);
            seedDb.Users.Add(doctor);
            seedDb.Appointments.Add(appt);
            await seedDb.SaveChangesAsync();
            apptId = appt.Id;
            patientId = patient.Id;
        }

        // Contexto 1 lê appointment (com Include(Patient) contendo "Nome Original")
        using var db1 = TestHelpers.CreateInMemoryDb(dbName);
        var repo1 = new AppointmentRepository(db1);
        var loadedAppt = await repo1.GetByIdAsync(apptId);
        Assert.NotNull(loadedAppt);

        // Contexto 2 altera o nome do paciente concorrentemente
        using (var db2 = TestHelpers.CreateInMemoryDb(dbName))
        {
            var p2 = await db2.Patients.FindAsync(patientId);
            p2!.FullName = "Nome Atualizado Pela Recepcao";
            await db2.SaveChangesAsync();
        }

        // Contexto 1 atualiza apenas o status do agendamento
        loadedAppt!.RegisterArrival();
        await repo1.UpdateAsync(loadedAppt);

        // Contexto 3 verifica que a alteração do paciente NÃO foi sobrescrita (lost-update prevenido!)
        using var db3 = TestHelpers.CreateInMemoryDb(dbName);
        var finalPatient = await db3.Patients.FindAsync(patientId);
        var finalAppt = await db3.Appointments.FindAsync(apptId);
        Assert.Equal("Nome Atualizado Pela Recepcao", finalPatient!.FullName);
        Assert.Equal(AppointmentStatus.Arrived, finalAppt!.Status);
    }

    [Fact]
    public async Task TreatmentPlanRepository_UpdateAsync_PersistsDetachedItemAddModifyRemove_High13()
    {
        var dbName = $"high13_{Guid.NewGuid():N}";
        Guid planId;
        Guid item1Id;
        Guid item2Id;

        using (var seedDb = TestHelpers.CreateInMemoryDb(dbName))
        {
            var repo = new TreatmentPlanRepository(seedDb);
            var plan = TreatmentPlan.Create(Guid.NewGuid(), Guid.NewGuid(), "Plano Detached");
            plan.Approve();
            plan.AddItem(Guid.NewGuid(), "Item 1", 10m, 11, null);
            plan.AddItem(Guid.NewGuid(), "Item 2", 20m, 12, null);
            await repo.AddAsync(plan);
            planId = plan.Id;
            item1Id = plan.Items[0].Id;
            item2Id = plan.Items[1].Id;
        }

        TreatmentPlan detached;
        using (var readDb = TestHelpers.CreateInMemoryDb(dbName))
        {
            detached = await readDb.TreatmentPlans.AsNoTracking().Include(p => p.Items).FirstAsync(p => p.Id == planId);
        }

        detached.UpdateItemStatus(item1Id, TreatmentItemStatus.Completed);
        detached.RemoveItem(item2Id);
        detached.AddItem(Guid.NewGuid(), "Item 3", 30m, 13, null);

        using (var updateDb = TestHelpers.CreateInMemoryDb(dbName))
        {
            var repo = new TreatmentPlanRepository(updateDb);
            await repo.UpdateAsync(detached);
        }

        using (var verifyDb = TestHelpers.CreateInMemoryDb(dbName))
        {
            var saved = await verifyDb.TreatmentPlans.Include(p => p.Items).FirstAsync(p => p.Id == planId);
            Assert.Equal(2, saved.Items.Count);
            Assert.Contains(saved.Items, i => i.Id == item1Id && i.Status == TreatmentItemStatus.Completed);
            Assert.DoesNotContain(saved.Items, i => i.Id == item2Id);
            Assert.Contains(saved.Items, i => i.ProcedureName == "Item 3");
        }
    }

    [Fact]
    public async Task PatientsController_ValidatesCpf_ClearsAddress_AndAnonymizesOnDelete_High21_Med05()
    {
        Assert.False(CPF.IsValid("11111111111"));
        Assert.False(CPF.IsValid("12345678900"));
        Assert.True(CPF.IsValid("52998224725"));

        using var db = TestHelpers.CreateInMemoryDb();
        var patientRepo = new PatientRepository(db);
        var changeRepo = new PatientChangeLogRepository(db);
        var controller = new PatientsController(patientRepo, changeRepo, NullLogger<PatientsController>.Instance, null!)
            .WithUser("Admin");

        // CPF com dígito verificador inválido -> 400
        var badCpf = await controller.Create(new PatientsController.CreatePatientRequest(
            null, "Paciente Ruim", null, "12345678900", null, null, null, "98999990000",
            new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc), "M", null, true, null));
        Assert.IsType<BadRequestObjectResult>(badCpf);

        // Criação válida com endereço e depois limpeza explícita via ClearAddress=true (HIGH-27)
        var address = Address.Create("Rua A", "10", null, "Centro", "São Luís", "MA", "65000-000");
        var created = Assert.IsType<CreatedAtActionResult>(await controller.Create(new PatientsController.CreatePatientRequest(
            null, "Paciente Bom", null, "52998224725", null, null, null, "98999990000",
            new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc), "M", address, true, null)));
        var patient = Assert.IsType<Patient>(created.Value);
        Assert.NotNull(patient.Address);

        var updateResult = await controller.Update(patient.Id, new PatientsController.UpdatePatientRequest(
            patient.Id, "Paciente Bom", null, "52998224725", null, null, null, "98999990000",
            new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc), "M", null, true, IsActive: null, ClearAddress: true));
        Assert.IsType<NoContentResult>(updateResult);
        var updatedPatient = await db.Patients.FindAsync(patient.Id);
        Assert.NotNull(updatedPatient);
        Assert.Null(updatedPatient!.Address);

        // Anonimização LGPD via DELETE limpa PII e marca inativo (MED-05)
        Assert.IsType<NoContentResult>(await controller.Delete(patient.Id));
        var anonymized = await db.Patients.FindAsync(patient.Id);
        Assert.NotNull(anonymized);
        Assert.False(anonymized!.IsActive);
        Assert.Null(anonymized.Address);
        Assert.Empty(await patientRepo.GetAllAsync(1, 20, null));
    }

    [Fact]
    public async Task ReportRepository_StatisticalStudies_HandlesNumericJsonWithoutAborting_Med07()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clinica Infantil", "Desc", 4, 8, 18, "Bloco A");
        var patient = NewPatient("Crianca Teste");
        patient.BirthDate = new DateTime(2018, 3, 15, 0, 0, 0, DateTimeKind.Utc);
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        // JSON contendo números e booleanos em campos que antes faziam .GetString() direto
        db.ClinicalSheets.Add(ClinicalSheetRecord.Create(
            patient.Id, "odontopediatria",
            "{\"escovacoesDia\": 3, \"usoFluor\": true, \"mamadeiraNoturna\": 1}",
            1, Guid.NewGuid()));
        await db.SaveChangesAsync();

        var repo = new ReportRepository(db, null, NullLogger<ReportRepository>.Instance);
        var result = await repo.GetStatisticalStudiesAsync(null, null, null);
        Assert.NotNull(result);
        Assert.True(result.ContainsKey("management"));
        Assert.True(result.ContainsKey("patientDataset"));
    }

    [Fact]
    public async Task TreatmentPlansController_GetAllByPatient_ReturnsFullPlanHistory_Crit12()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patientId = Guid.NewGuid();
        var userId = Guid.NewGuid();

        var completedPlan = TreatmentPlan.Create(patientId, userId, "Plano Anterior");
        completedPlan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, 11, null);
        completedPlan.Approve();
        completedPlan.UpdateItemStatus(completedPlan.Items[0].Id, TreatmentItemStatus.Completed);
        Assert.Equal(TreatmentPlanStatus.Completed, completedPlan.Status);

        var newPlan = TreatmentPlan.Create(patientId, userId, "Novo Plano");
        newPlan.AddItem(Guid.NewGuid(), "Restauração", 0m, 26, null);

        var repo = new TreatmentPlanRepository(db);
        await repo.AddAsync(completedPlan);
        await repo.AddAsync(newPlan);

        var controller = new TreatmentPlansController(repo, NullLogger<TreatmentPlansController>.Instance, null!)
            .WithUser("Professor", userId);

        var res = Assert.IsType<OkObjectResult>(await controller.GetAllByPatient(patientId));
        var plans = Assert.IsAssignableFrom<IEnumerable<TreatmentPlan>>(res.Value).ToList();
        Assert.Equal(2, plans.Count);
        Assert.Contains(plans, p => p.Id == completedPlan.Id && p.Status == TreatmentPlanStatus.Completed);
        Assert.Contains(plans, p => p.Id == newPlan.Id && p.Status == TreatmentPlanStatus.Draft);
    }

    [Fact]
    public async Task AnexosController_AllowsAlignedExtensionsAndReceptionistReadWhileBlockingUnlinkedStudent()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"sigodonto_anexo_ext_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            var cfg = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?>
                {
                    ["Storage:LocalPath"] = tempDir
                })
                .Build();
            var storage = new LocalStorageService(cfg, tempDir);
            using var db = TestHelpers.CreateInMemoryDb();
            var anexoRepo = new AnexoRepository(db);
            var apptRepo = new AppointmentRepository(db);
            var prontRepo = new ProntuarioRepository(db);
            var planRepo = new TreatmentPlanRepository(db);

            var patient = NewPatient();
            db.Patients.Add(patient);
            await db.SaveChangesAsync();

            var receptionistId = Guid.NewGuid();
            var professorId = Guid.NewGuid();
            var unlinkedStudentId = Guid.NewGuid();
            var controller = new AnexosController(
                storage, anexoRepo, cfg, NullLogger<AnexosController>.Instance,
                apptRepo, null, prontRepo, planRepo);

            // Recepcionista envia .md como Documento Administrativo (permitido) e é bloqueado em .dcm / Radiografia
            controller.WithUser("Receptionist", receptionistId);
            await using var mdStream = new MemoryStream(Encoding.UTF8.GetBytes("# Termo administrativo\nAssinado."));
            var mdFile = new FormFile(mdStream, 0, mdStream.Length, "file", "termo.md")
            {
                Headers = new HeaderDictionary(),
                ContentType = "text/markdown"
            };
            var uploadMd = Assert.IsType<CreatedAtActionResult>(await controller.Upload(patient.Id, mdFile, "Documento Administrativo"));
            var uploadedMd = Assert.IsType<Anexo>(uploadMd.Value);

            var dcmBytes = new byte[140];
            dcmBytes[128] = (byte)'D';
            dcmBytes[129] = (byte)'I';
            dcmBytes[130] = (byte)'C';
            dcmBytes[131] = (byte)'M';
            await using var dcmStream = new MemoryStream(dcmBytes);
            var dcmFile = new FormFile(dcmStream, 0, dcmStream.Length, "file", "rx_panoramica.dcm")
            {
                Headers = new HeaderDictionary(),
                ContentType = "application/dicom"
            };
            Assert.IsType<ForbidResult>(await controller.Upload(patient.Id, dcmFile, "Radiografia"));
            Assert.IsType<ForbidResult>(await controller.Upload(patient.Id, dcmFile, "TCLE"));

            // Professor envia .dcm (Radiografia clínica) confirmando alinhamento entre Controller e LocalStorageService
            controller.WithUser("Professor", professorId);
            dcmStream.Position = 0;
            var uploadDcm = Assert.IsType<CreatedAtActionResult>(await controller.Upload(patient.Id, dcmFile, "Radiografia"));
            var uploadedDcm = Assert.IsType<Anexo>(uploadDcm.Value);

            // Recepcionista lista e baixa apenas o documento administrativo, nunca a radiografia clínica
            controller.WithUser("Receptionist", receptionistId);
            var listRes = Assert.IsType<OkObjectResult>(await controller.GetByPaciente(patient.Id));
            var list = Assert.IsAssignableFrom<IEnumerable<Anexo>>(listRes.Value).ToList();
            Assert.Single(list);
            Assert.Equal(uploadedMd.Id, list[0].Id);
            var fileRes = Assert.IsType<PhysicalFileResult>(await controller.GetFile(uploadedMd.Id));
            Assert.Equal("termo.md", fileRes.FileDownloadName);
            Assert.IsType<ForbidResult>(await controller.GetFile(uploadedDcm.Id));

            // Aluno sem vínculo continua bloqueado (IDOR protegido)
            controller.WithUser("Student", unlinkedStudentId);
            Assert.IsType<ForbidResult>(await controller.GetByPaciente(patient.Id));
            Assert.IsType<ForbidResult>(await controller.GetFile(uploadedMd.Id));
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }

    [Fact]
    public async Task TreatmentPlansController_Create_DoesNotCreateEmptyDraftWhenOnlyLegacyCompletedItemsSent()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patientId = Guid.NewGuid();
        var userId = Guid.NewGuid();

        var completedPlan = TreatmentPlan.Create(patientId, userId, "Plano Concluído");
        completedPlan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, 11, null);
        completedPlan.Approve();
        completedPlan.UpdateItemStatus(completedPlan.Items[0].Id, TreatmentItemStatus.Completed);

        var repo = new TreatmentPlanRepository(db);
        await repo.AddAsync(completedPlan);

        var controller = new TreatmentPlansController(repo, NullLogger<TreatmentPlansController>.Instance, null!)
            .WithUser("Professor", userId);

        var res = await controller.Create(new CreateTreatmentPlanRequest(
            patientId,
            "Reenvio legado",
            new List<TreatmentPlanItemInput>
            {
                new(completedPlan.Items[0].ProcedureId, "Profilaxia", 0m, 11, null, completedPlan.Items[0].Id)
            }));

        Assert.IsType<OkObjectResult>(res);
        var allPlans = (await repo.GetAllByPatientIdAsync(patientId)).ToList();
        Assert.Single(allPlans);
        Assert.Equal(completedPlan.Id, allPlans[0].Id);
    }

    [Fact]
    public void UserCreate_TreatsWhitespaceOnlyCpfAsNull()
    {
        var user = User.Create("Secretaria Teste", "sec@ufma.br", "   ", null, null, null, UserRole.Secretary);
        Assert.Null(user.CPF);
    }

    private sealed class ThrowOnceApplicationDbContext : DentalClinic.Infrastructure.Persistence.ApplicationDbContext
    {
        private bool _threw;
        public ThrowOnceApplicationDbContext(
            DbContextOptions<DentalClinic.Infrastructure.Persistence.ApplicationDbContext> options)
            : base(options) { }

        public override Task<int> SaveChangesAsync(CancellationToken cancellationToken = default)
        {
            if (!_threw)
            {
                _threw = true;
                throw new DbUpdateException("Simulated transient version conflict");
            }
            return base.SaveChangesAsync(cancellationToken);
        }
    }

    [Fact]
    public async Task ProntuarioRepository_SaveAnamneseWithSheetAsync_DetachesCreatedAnamneseOnRetry()
    {
        var options = new DbContextOptionsBuilder<DentalClinic.Infrastructure.Persistence.ApplicationDbContext>()
            .UseInMemoryDatabase($"anamnese-retry-{Guid.NewGuid():N}")
            .Options;
        using var db = new ThrowOnceApplicationDbContext(options);
        var repo = new ProntuarioRepository(db);
        var patientId = Guid.NewGuid();
        var userId = Guid.NewGuid();

        var saved = await repo.SaveAnamneseWithSheetAsync(
            patientId,
            "{\"queixa\":\"Dor de dente\"}",
            userId,
            "Dupla 01");

        Assert.Equal(1, saved.Version);
        Assert.Single(await db.Anamneses.Where(a => a.PatientId == patientId).ToListAsync());
        Assert.Single(await db.ClinicalSheets.Where(s => s.PatientId == patientId && s.SheetType == "anamnese").ToListAsync());
    }

    [Fact]
    public void UserSessionConfiguration_IsRevokedIsExplicitlyInsertedNotStoreGenerated()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var entityType = db.Model.FindEntityType(typeof(UserSession));
        Assert.NotNull(entityType);

        var isRevokedProp = entityType!.FindProperty(nameof(UserSession.IsRevoked));
        Assert.NotNull(isRevokedProp);
        Assert.False(isRevokedProp!.IsNullable);
        Assert.Equal(Microsoft.EntityFrameworkCore.Metadata.ValueGenerated.Never, isRevokedProp.ValueGenerated);
    }

    [Fact]
    public async Task NotificationRepository_DeleteAllByUserIdAsync_RemovesMoreThan50OnlyForUser()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var repo = new DentalClinic.Infrastructure.Persistence.Repositories.NotificationRepository(db);
        var userA = Guid.NewGuid();
        var userB = Guid.NewGuid();

        for (var i = 0; i < 65; i++)
        {
            db.Notifications.Add(Notification.Create(userA, $"T{i}", $"M{i}", NotificationType.SystemAlert));
        }
        db.Notifications.Add(Notification.Create(userB, "Other", "Keep", NotificationType.SystemAlert));
        await db.SaveChangesAsync();

        await repo.DeleteAllByUserIdAsync(userA);

        Assert.Equal(0, await db.Notifications.CountAsync(n => n.UserId == userA));
        Assert.Equal(1, await db.Notifications.CountAsync(n => n.UserId == userB));
    }

    [Fact]
    public void EntityConfigurations_NonNullableDefaultPropertiesAreValueGeneratedNever()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var checks = new (Type EntityType, string PropertyName)[]
        {
            (typeof(Evolution), nameof(Evolution.IsSignedByProfessor)),
            (typeof(WaitListEntry), nameof(WaitListEntry.IsResolved)),
            (typeof(Notification), nameof(Notification.IsRead)),
            (typeof(Patient), nameof(Patient.RegistrationOrder)),
            (typeof(Patient), nameof(Patient.LgpdConsent)),
            (typeof(Patient), nameof(Patient.IsActive)),
            (typeof(Procedure), nameof(Procedure.BaseValue)),
            (typeof(Procedure), nameof(Procedure.EstimatedTimeMinutes)),
            (typeof(Clinic), nameof(Clinic.Specialty)),
            (typeof(Clinic), nameof(Clinic.Location)),
            (typeof(Clinic), nameof(Clinic.MaxCapacity)),
            (typeof(Clinic), nameof(Clinic.OpeningTime)),
            (typeof(Clinic), nameof(Clinic.ClosingTime)),
            (typeof(Clinic), nameof(Clinic.SlotDurationMinutes)),
            (typeof(Clinic), nameof(Clinic.IsActive)),
            (typeof(User), nameof(User.IsActive)),
        };

        foreach (var (type, propName) in checks)
        {
            var entityType = db.Model.FindEntityType(type);
            Assert.NotNull(entityType);
            var prop = entityType!.FindProperty(propName);
            Assert.NotNull(prop);
            Assert.Equal(Microsoft.EntityFrameworkCore.Metadata.ValueGenerated.Never, prop!.ValueGenerated);
        }
    }

    [Fact]
    public async Task AppointmentService_AddToWaitListAsync_PersistsAndPreventsDuplicates()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var waitListRepo = new DentalClinic.Infrastructure.Persistence.Repositories.WaitListRepository(db);
        var apptRepo = new DentalClinic.Infrastructure.Persistence.Repositories.AppointmentRepository(db);
        var service = new DentalClinic.Core.Application.Services.AppointmentService(
            apptRepo,
            NullLogger<DentalClinic.Core.Application.Services.AppointmentService>.Instance,
            waitListRepo);

        var patient = new Patient
        {
            FullName = "Paciente Fila",
            CPF = "52998224725",
            BirthDate = new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var patientId = patient.Id;
        var clinicId = Guid.NewGuid();

        await service.AddToWaitListAsync(patientId, clinicId, "Endodontia");
        await service.AddToWaitListAsync(patientId, clinicId, "Endodontia");

        var saved = await db.WaitListEntries.Where(w => w.PatientId == patientId && w.ClinicId == clinicId).ToListAsync();
        Assert.Single(saved);
        Assert.Equal(Specialty.Endodontics, saved[0].Specialty);
        Assert.Equal("Endodontia", saved[0].Observation);
        Assert.False(saved[0].IsResolved);
    }

    [Fact]
    public async Task AnexosController_Upload_ReturnsNotFoundForMissingOrInactivePatient()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patientRepo = new PatientRepository(db);
        var anexoRepo = new DentalClinic.Infrastructure.Persistence.Repositories.AnexoRepository(db);
        var config = new ConfigurationBuilder().Build();
        var storage = new DentalClinic.Infrastructure.Storage.LocalStorageService(config, Path.GetTempPath());
        var controller = new AnexosController(
            storage,
            anexoRepo,
            config,
            NullLogger<AnexosController>.Instance,
            patientRepository: patientRepo).WithUser("Admin");

        await using var stream = new MemoryStream(new byte[] { 0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34 });
        var file = new FormFile(stream, 0, stream.Length, "file", "exame.pdf")
        {
            Headers = new HeaderDictionary(),
            ContentType = "application/pdf"
        };

        var missingRes = await controller.Upload(Guid.NewGuid(), file, "Documento");
        Assert.IsType<NotFoundObjectResult>(missingRes);

        var inactive = new Patient
        {
            FullName = "Paciente Inativo",
            CPF = "52998224725",
            BirthDate = new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc),
            IsActive = false
        };
        db.Patients.Add(inactive);
        await db.SaveChangesAsync();

        stream.Position = 0;
        var inactiveRes = await controller.Upload(inactive.Id, file, "Documento");
        Assert.IsType<NotFoundObjectResult>(inactiveRes);
    }

    [Fact]
    public async Task AppointmentsController_Claim_RequiresArrivedAndUnlocksPatientAccess()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica I", "", 5, 8, 18);
        db.Clinics.Add(clinic);

        var patient = new Patient
        {
            FullName = "Paciente Sala Espera",
            CPF = "52998224725",
            BirthDate = new DateTime(1992, 5, 10, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Patients.Add(patient);

        var studentA = User.Create("Aluno A", "alunoa@test.local", "", null, null, null, UserRole.Student);
        studentA.SetPasswordHash("hash");
        var studentB = User.Create("Aluno B", "alunob@test.local", "", null, null, null, UserRole.Student);
        studentB.SetPasswordHash("hash");
        var receptionist = User.Create("Recepcao", "recep@test.local", "", null, null, null, UserRole.Receptionist);
        receptionist.SetPasswordHash("hash");
        db.Users.AddRange(studentA, studentB, receptionist);

        var start = DateTime.UtcNow.AddHours(1);
        var appt = Appointment.Create(patient.Id, receptionist.Id, start, start.AddHours(1), clinic.Id, "Endodontia");
        db.Appointments.Add(appt);
        await db.SaveChangesAsync();

        var apptRepo = new DentalClinic.Infrastructure.Persistence.Repositories.AppointmentRepository(db);
        var clinicRepo = new DentalClinic.Infrastructure.Persistence.Repositories.ClinicRepository(db);
        var userRepo = new DentalClinic.Infrastructure.Persistence.Repositories.UserRepository(db);
        var patientRepo = new PatientRepository(db);

        // 1) Antes de "Chegou", aluno não pode assumir (409 Conflict)
        var studentAController = new AppointmentsController(
            apptRepo, userRepo, patientRepo, clinicRepo,
            NullLogger<AppointmentsController>.Instance, null!)
            .WithUser("Student", studentA.Id);
        var earlyClaim = await studentAController.Claim(appt.Id, new ClaimAppointmentRequest("Dupla A", true));
        Assert.IsType<ConflictObjectResult>(earlyClaim);

        // 2) Antes do vínculo, PatientAccessGuard bloqueia Aluno A
        Assert.False(await DentalClinic.Api.Infrastructure.PatientAccessGuard.CanAccessPatientClinicallyAsync(
            studentAController.User, patient.Id, apptRepo, null, null));

        // 3) Recepção registra chegada -> Aluno A assume e inicia atendimento
        appt.RegisterArrival();
        await apptRepo.UpdateAsync(appt);

        var claimOk = Assert.IsType<OkObjectResult>(
            await studentAController.Claim(appt.Id, new ClaimAppointmentRequest("Dupla A", true)));
        var dto = Assert.IsType<AppointmentResponse>(claimOk.Value);
        Assert.Equal(studentA.Id, dto.StudentId);
        Assert.Equal("Dupla A", dto.StudentName);
        Assert.Equal(AppointmentStatus.InProgress, dto.Status);

        // 4) Agora PatientAccessGuard libera prontuário para Aluno A, mas continua bloqueando Aluno B
        Assert.True(await DentalClinic.Api.Infrastructure.PatientAccessGuard.CanAccessPatientClinicallyAsync(
            studentAController.User, patient.Id, apptRepo, null, null));

        var studentBController = new AppointmentsController(
            apptRepo, userRepo, patientRepo, clinicRepo,
            NullLogger<AppointmentsController>.Instance, null!)
            .WithUser("Student", studentB.Id);
        var duplicateClaim = await studentBController.Claim(appt.Id, new ClaimAppointmentRequest("Dupla B", false));
        Assert.IsType<ConflictObjectResult>(duplicateClaim);
        Assert.False(await DentalClinic.Api.Infrastructure.PatientAccessGuard.CanAccessPatientClinicallyAsync(
            studentBController.User, patient.Id, apptRepo, null, null));
    }

    [Fact]
    public async Task AppointmentsController_AssignStudent_AssignsAndPreventsOverlap()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica II", "", 5, 8, 18);
        db.Clinics.Add(clinic);

        var patient1 = new Patient
        {
            FullName = "Paciente Um",
            CPF = "12345678909",
            BirthDate = new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        var patient2 = new Patient
        {
            FullName = "Paciente Dois",
            CPF = "11144477735",
            BirthDate = new DateTime(1991, 2, 2, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Patients.AddRange(patient1, patient2);

        var student = User.Create("Aluno Carlos", "carlos@test.local", "", null, null, null, UserRole.Student);
        student.SetPasswordHash("hash");
        var prof = User.Create("Prof. Maria", "maria@test.local", "", null, null, null, UserRole.Professor);
        prof.SetPasswordHash("hash");
        db.Users.AddRange(student, prof);

        var start = DateTime.UtcNow.AddHours(2);
        var appt1 = Appointment.Create(patient1.Id, prof.Id, start, start.AddHours(1), clinic.Id, "Restauração");
        var appt2 = Appointment.Create(patient2.Id, prof.Id, start.AddMinutes(30), start.AddMinutes(90), clinic.Id, "Endodontia");
        db.Appointments.AddRange(appt1, appt2);
        await db.SaveChangesAsync();

        var apptRepo = new DentalClinic.Infrastructure.Persistence.Repositories.AppointmentRepository(db);
        var clinicRepo = new DentalClinic.Infrastructure.Persistence.Repositories.ClinicRepository(db);
        var userRepo = new DentalClinic.Infrastructure.Persistence.Repositories.UserRepository(db);
        var patientRepo = new PatientRepository(db);

        var profController = new AppointmentsController(
            apptRepo, userRepo, patientRepo, clinicRepo,
            NullLogger<AppointmentsController>.Instance, null!)
            .WithUser("Professor", prof.Id);

        var assigned = Assert.IsType<OkObjectResult>(
            await profController.AssignStudent(appt1.Id, new AssignStudentRequest(student.Id, "Carlos / Ana")));
        var dto = Assert.IsType<AppointmentResponse>(assigned.Value);
        Assert.Equal(student.Id, dto.StudentId);
        Assert.Equal("Carlos / Ana", dto.StudentName);

        // Conflito de horário para o mesmo aluno no appt2 -> 409 Conflict
        var overlap = await profController.AssignStudent(appt2.Id, new AssignStudentRequest(student.Id, "Carlos / Ana"));
        Assert.IsType<ConflictObjectResult>(overlap);

        // Atribuir usuário que não é Student -> 400 BadRequest
        var nonStudentRes = await profController.AssignStudent(appt2.Id, new AssignStudentRequest(prof.Id, "Prof. Maria"));
        Assert.IsType<BadRequestObjectResult>(nonStudentRes);

        // Conflito por mesmo nome de dupla normalizado com outro studentId -> 409 Conflict
        var student2 = User.Create("Aluno Outro", "outro@test.local", "", null, null, null, UserRole.Student);
        student2.SetPasswordHash("hash");
        db.Users.Add(student2);
        await db.SaveChangesAsync();
        var sameNameOverlap = await profController.AssignStudent(appt2.Id, new AssignStudentRequest(student2.Id, "  carlos / ANA "));
        Assert.IsType<ConflictObjectResult>(sameNameOverlap);
    }

    [Fact]
    public async Task PatientsController_LgpdAnonymizedLocked_NonAdminDeactivateBlocked_StudentPiiRedacted()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patientRepo = new PatientRepository(db);
        var changeRepo = new PatientChangeLogRepository(db);
        var apptRepo = new AppointmentRepository(db);
        var prontRepo = new ProntuarioRepository(db);
        var planRepo = new TreatmentPlanRepository(db);

        var adminCtrl = new PatientsController(
            patientRepo, changeRepo, NullLogger<PatientsController>.Instance, null!,
            apptRepo, prontRepo, planRepo).WithUser("Admin");

        var created = Assert.IsType<CreatedAtActionResult>(await adminCtrl.Create(new PatientsController.CreatePatientRequest(
            null, "Maria Silva", null, "52998224725", null, "700000000000000", "maria@test.local", "98999990000",
            new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc), "F",
            Address.Create("Rua X", "10", null, "Centro", "São Luís", "MA", "65000-000"), true, null)));
        var patient = Assert.IsType<Patient>(created.Value);

        // Receptionist não pode inativar via PUT (IsActive: false -> 403)
        var recepCtrl = new PatientsController(
            patientRepo, changeRepo, NullLogger<PatientsController>.Instance, null!,
            apptRepo, prontRepo, planRepo).WithUser("Receptionist");
        var forbiddenToggle = await recepCtrl.Update(patient.Id, new PatientsController.UpdatePatientRequest(
            patient.Id, patient.FullName, null, patient.CPF, patient.ProntuarioCode, patient.SusNumber,
            patient.Email, patient.Phone, patient.BirthDate, patient.Gender, patient.Address, true, IsActive: false));
        Assert.IsType<ForbidResult>(forbiddenToggle);

        // Student sem vínculo recebe PII redatada em GetById
        var studentCtrl = new PatientsController(
            patientRepo, changeRepo, NullLogger<PatientsController>.Instance, null!,
            apptRepo, prontRepo, planRepo).WithUser("Student", Guid.NewGuid());
        var studentGet = Assert.IsType<OkObjectResult>(await studentCtrl.GetById(patient.Id));
        var redacted = Assert.IsType<Patient>(studentGet.Value);
        Assert.Equal(string.Empty, redacted.CPF);
        Assert.Null(redacted.SusNumber);
        Assert.Null(redacted.Email);
        Assert.Null(redacted.Phone);
        Assert.Null(redacted.Address);

        // Anonimização LGPD trava futuras edições/reativações (409 Conflict)
        Assert.IsType<NoContentResult>(await adminCtrl.Delete(patient.Id));
        var reactivateRes = await adminCtrl.Update(patient.Id, new PatientsController.UpdatePatientRequest(
            patient.Id, "Outro Titular", null, "11144477735", null, null, null, null,
            new DateTime(1995, 1, 1, 0, 0, 0, DateTimeKind.Utc), "M", null, true, IsActive: true));
        Assert.IsType<ConflictObjectResult>(reactivateRes);
    }

    [Fact]
    public async Task PatientRepository_AlphanumericProntuarioSearch_DoesNotMatchRandomCpfDigits()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var p1 = NewPatient("Ana Alvo", "52998224725");
        p1.ProntuarioCode = "PR-A7K9M2";
        var p2 = NewPatient("Bruno FalsoPositivo", "11179244435");
        p2.ProntuarioCode = "PR-BBBBBB";
        db.Patients.AddRange(p1, p2);
        await db.SaveChangesAsync();

        var repo = new PatientRepository(db);
        var results = (await repo.GetAllAsync(1, 20, "PR-A7K9M2")).ToList();
        Assert.Single(results);
        Assert.Equal(p1.Id, results[0].Id);
        Assert.Equal(1, await repo.CountAsync("PR-A7K9M2"));
    }

    [Fact]
    public async Task PatientAccessGuard_CancelledOrNoShowAppointment_DoesNotGrantAccess()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica I", "", 5, 8, 18);
        var patient = NewPatient("Paciente Cancelado");
        var studentId = Guid.NewGuid();
        var doctorId = Guid.NewGuid();
        var start = DateTime.UtcNow.AddHours(1);

        var cancelled = Appointment.Create(patient.Id, doctorId, start, start.AddHours(1), clinic.Id, "Limpeza", studentName: "Aluno", studentId: studentId);
        cancelled.UpdateStatus(AppointmentStatus.Cancelled);
        var noShow = Appointment.Create(patient.Id, doctorId, start.AddDays(1), start.AddDays(1).AddHours(1), clinic.Id, "Limpeza", studentName: "Aluno", studentId: studentId);
        noShow.UpdateStatus(AppointmentStatus.NoShow);

        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        db.Appointments.AddRange(cancelled, noShow);
        await db.SaveChangesAsync();

        var apptRepo = new AppointmentRepository(db);
        var controller = new AppointmentsController(
            apptRepo, new UserRepository(db), new PatientRepository(db), new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance, null!).WithUser("Student", studentId);

        Assert.False(await DentalClinic.Api.Infrastructure.PatientAccessGuard.CanAccessPatientClinicallyAsync(
            controller.User, patient.Id, apptRepo, null, null));
    }

    [Fact]
    public async Task TreatmentPlansController_RejectsInactivePatientAndBlocksDeleteOnCompletedPlan()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var inactive = NewPatient("Inativo");
        inactive.IsActive = false;
        var active = NewPatient("Ativo", "11144477735");
        db.Patients.AddRange(inactive, active);
        await db.SaveChangesAsync();

        var planRepo = new TreatmentPlanRepository(db);
        var patientRepo = new PatientRepository(db);
        var userId = Guid.NewGuid();
        var ctrl = new TreatmentPlansController(
            planRepo, NullLogger<TreatmentPlansController>.Instance, null!,
            patientRepository: patientRepo).WithUser("Professor", userId);

        // Paciente inexistente -> 404
        var missingRes = await ctrl.Create(new CreateTreatmentPlanRequest(Guid.NewGuid(), "Teste", null));
        Assert.IsType<NotFoundObjectResult>(missingRes);

        // Paciente inativo -> 400
        var inactiveRes = await ctrl.Create(new CreateTreatmentPlanRequest(inactive.Id, "Teste", null));
        Assert.IsType<BadRequestObjectResult>(inactiveRes);

        // DeleteItem em plano concluído -> 409 Conflict
        var plan = TreatmentPlan.Create(active.Id, userId, "Plano Finalizado");
        plan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, 11, null);
        plan.Approve();
        plan.UpdateItemStatus(plan.Items[0].Id, TreatmentItemStatus.Completed);
        await planRepo.AddAsync(plan);

        var delRes = await ctrl.DeleteItem(plan.Id, plan.Items[0].Id);
        Assert.IsType<ConflictObjectResult>(delRes);
    }

    [Fact]
    public async Task TokenService_And_SessionRepo_BindJwtToSpecificSessionId()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var cfg = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "SuperSecretTestKeyWithMoreThan32Characters!!",
                ["Jwt:Issuer"] = "SIGOdonto",
                ["Jwt:Audience"] = "SIGOdontoApp",
            })
            .Build();
        var tokenService = new TokenService(cfg);
        var sessionRepo = new UserSessionRepository(db);
        var user = NewUser("Aluno Sessão", "sessao@ufma.br", UserRole.Student);

        var revokedSession = UserSession.Create(user.Id, "rt-old", 1, "127.0.0.1");
        revokedSession.Revoke();
        var newSession = UserSession.Create(user.Id, "rt-new", 1, "127.0.0.1");
        db.UserSessions.AddRange(revokedSession, newSession);
        await db.SaveChangesAsync();

        var jwt = tokenService.GenerateAccessToken(user, revokedSession.Id);
        var parsed = new System.IdentityModel.Tokens.Jwt.JwtSecurityTokenHandler().ReadJwtToken(jwt);
        Assert.Equal(revokedSession.Id.ToString(), parsed.Claims.First(c => c.Type == "sid").Value);

        // Sessão revogada continua inativa mesmo havendo nova sessão ativa do mesmo usuário
        Assert.False(await sessionRepo.IsSessionActiveAsync(revokedSession.Id, user.Id));
        Assert.True(await sessionRepo.IsSessionActiveAsync(newSession.Id, user.Id));
    }

    [Fact]
    public async Task ReportsController_StatisticalStudies_SuppressesSensitiveBlocksUnderKAnonymityForStudent()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica I", "", 5, 8, 18);
        var patient = NewPatient("Paciente Único");
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var reportRepo = new ReportRepository(db, null, NullLogger<ReportRepository>.Instance);
        var clinicRepo = new ClinicRepository(db);
        var studentCtrl = new ReportsController(reportRepo, clinicRepo, NullLogger<ReportsController>.Instance)
            .WithUser("Student", Guid.NewGuid());

        var res = Assert.IsType<OkObjectResult>(await studentCtrl.GetStatisticalStudies(null, null, null));
        var payload = Assert.IsAssignableFrom<IDictionary<string, object>>(res.Value);
        Assert.True(payload.TryGetValue("kAnonymitySuppressed", out var suppressed) && suppressed is true);
        Assert.True(payload.TryGetValue("patientDataset", out var ds) && ds is IEnumerable<object> list && !list.Any());
    }

    [Fact]
    public async Task UsersController_MultiRoleAdmin_CannotBeDeactivatedOrDemotedByCoordinator()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var multiAdmin = NewUser("Docente Admin", "docadmin@ufma.br", UserRole.Professor, "hash");
        multiAdmin.Roles.Add(UserRole.Admin);
        db.Users.Add(multiAdmin);
        await db.SaveChangesAsync();

        var ctrl = new UsersController(
            new UserRepository(db),
            new StubHasher(),
            NullLogger<UsersController>.Instance,
            new UserSessionRepository(db)).WithUser("Coordinator", Guid.NewGuid());

        Assert.IsType<ForbidResult>(await ctrl.ToggleStatus(multiAdmin.Id, new ToggleStatusRequest(false)));
        Assert.IsType<ForbidResult>(await ctrl.UpdateRole(multiAdmin.Id, new UpdateRoleRequest("Professor")));
    }

    [Fact]
    public void EntitySerialization_NeverLeaksPasswordHashOrNavigationGraphs()
    {
        var user = NewUser("Usuário Seguro", "seguro@ufma.br", UserRole.Professor, "HASH_SECRETO_999");
        var userJson = JsonSerializer.Serialize(user);
        Assert.DoesNotContain("HASH_SECRETO_999", userJson);
        Assert.DoesNotContain("PasswordHash", userJson);

        var patient = NewPatient("Paciente Seguro");
        var plan = TreatmentPlan.Create(patient.Id, user.Id, "Plano Seguro");
        typeof(TreatmentPlan).GetProperty("Patient")!.SetValue(plan, patient);
        typeof(TreatmentPlan).GetProperty("CreatedBy")!.SetValue(plan, user);
        var planJson = JsonSerializer.Serialize(plan);
        Assert.DoesNotContain("HASH_SECRETO_999", planJson);
        Assert.DoesNotContain("\"Patient\":", planJson);
        Assert.DoesNotContain("\"CreatedBy\":", planJson);

        var anexo = Anexo.Create(patient.Id, "rx.png", "Radiografia", "/uploads/rx.png", 1024, user.Id);
        anexo.Paciente = patient;
        anexo.CriadoPor = user;
        var anexoJson = JsonSerializer.Serialize(anexo);
        Assert.DoesNotContain("HASH_SECRETO_999", anexoJson);
        Assert.DoesNotContain("\"Paciente\":", anexoJson);
        Assert.DoesNotContain("\"CriadoPor\":", anexoJson);
    }

    [Fact]
    public async Task EvolutionsController_Create_RejectsMissingOrInactivePatient()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var inactivePatient = NewPatient("Paciente Inativo", "39053344705");
        inactivePatient.IsActive = false;
        db.Patients.Add(inactivePatient);

        var prof = NewUser("Prof. Evolução", "profevo@ufma.br", UserRole.Professor, "hash");
        db.Users.Add(prof);
        await db.SaveChangesAsync();

        var controller = new EvolutionsController(
            new ProntuarioRepository(db),
            NullLogger<EvolutionsController>.Instance,
            null!,
            new AppointmentRepository(db),
            new UserRepository(db),
            new TreatmentPlanRepository(db),
            new PatientRepository(db))
            .WithUser("Professor", prof.Id);

        var missingRes = await controller.Create(new CreateEvolutionRequest(Guid.NewGuid(), "Teste", prof.Id, null));
        Assert.IsType<NotFoundObjectResult>(missingRes);

        var inactiveRes = await controller.Create(new CreateEvolutionRequest(inactivePatient.Id, "Teste", prof.Id, null));
        Assert.IsType<BadRequestObjectResult>(inactiveRes);
    }

    [Fact]
    public async Task PatientRepository_Search_MatchesNameCpfAndProntuarioCode()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var p1 = NewPatient("Carlos Eduardo", "10020030088");
        p1.ProntuarioCode = "PRT-7K9M2X";
        var p2 = NewPatient("Ana Paula", "20030040094");
        p2.ProntuarioCode = "PRT-4B8N5Q";
        db.Patients.AddRange(p1, p2);
        await db.SaveChangesAsync();

        var repo = new PatientRepository(db);

        var byName = (await repo.GetAllAsync(1, 20, "carlos")).ToList();
        Assert.Single(byName);
        Assert.Equal(p1.Id, byName[0].Id);

        var byCpfFormatted = (await repo.GetAllAsync(1, 20, "200.300.400-94")).ToList();
        Assert.Single(byCpfFormatted);
        Assert.Equal(p2.Id, byCpfFormatted[0].Id);

        var byCodeWithHyphen = (await repo.GetAllAsync(1, 20, "PRT-7K9M2X")).ToList();
        Assert.Single(byCodeWithHyphen);
        Assert.Equal(p1.Id, byCodeWithHyphen[0].Id);

        var byCodeWithoutHyphen = (await repo.GetAllAsync(1, 20, "prt4b8n")).ToList();
        Assert.Single(byCodeWithoutHyphen);
        Assert.Equal(p2.Id, byCodeWithoutHyphen[0].Id);
        Assert.Equal(1, await repo.CountAsync("prt4b8n"));
    }

    [Fact]
    public async Task AppointmentsController_GetByRange_ScopesStudentAndRedactsOpenNotes()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica I", "", 5, 8, 18);
        var p1 = NewPatient("Paciente Próprio", "52998224725");
        var p2 = NewPatient("Paciente Aberto", "11144477735");
        var p3 = NewPatient("Paciente Outro Aluno", "39053344705");
        var prof = NewUser("Prof. Ana", "prof@ufma.br", UserRole.Professor, "hash");
        var studentA = NewUser("Aluno A", "a@ufma.br", UserRole.Student, "hash");
        var studentB = NewUser("Aluno B", "b@ufma.br", UserRole.Student, "hash");
        db.Clinics.Add(clinic);
        db.Patients.AddRange(p1, p2, p3);
        db.Users.AddRange(prof, studentA, studentB);

        var start = new DateTime(2026, 12, 26, 9, 0, 0, DateTimeKind.Utc);
        var ownAppt = Appointment.Create(p1.Id, prof.Id, start, start.AddHours(1), clinic.Id, "Restauração", "Nota privada própria", studentName: studentA.Name, studentId: studentA.Id);
        var openArrivedAppt = Appointment.Create(p2.Id, prof.Id, start.AddHours(1), start.AddHours(2), clinic.Id, "Triagem", "Nota confidencial aberta");
        openArrivedAppt.RegisterArrival();
        var openScheduledAppt = Appointment.Create(p2.Id, prof.Id, start.AddHours(3), start.AddHours(4), clinic.Id, "Triagem futura", "Ainda não chegou");
        var otherAppt = Appointment.Create(p3.Id, prof.Id, start.AddHours(2), start.AddHours(3), clinic.Id, "Endo", "Nota de outro aluno", studentName: studentB.Name, studentId: studentB.Id);
        db.Appointments.AddRange(ownAppt, openArrivedAppt, openScheduledAppt, otherAppt);
        await db.SaveChangesAsync();

        var ctrl = new AppointmentsController(
            new AppointmentRepository(db),
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            null!).WithUser("Student", studentA.Id);

        // end < start -> 400
        Assert.IsType<BadRequestObjectResult>(await ctrl.GetByRange(start.AddHours(2), start, null));
        // intervalo > 730 dias -> 400
        Assert.IsType<BadRequestObjectResult>(await ctrl.GetByRange(start, start.AddDays(800), null));

        var ok = Assert.IsType<OkObjectResult>(await ctrl.GetByRange(start.AddHours(-1), start.AddHours(6), null));
        var list = Assert.IsAssignableFrom<IEnumerable<AppointmentResponse>>(ok.Value).ToList();
        Assert.Equal(2, list.Count);
        Assert.Contains(list, a => a.Id == ownAppt.Id && a.Notes == "Nota privada própria");
        Assert.Contains(list, a => a.Id == openArrivedAppt.Id && a.Notes == null);
        Assert.DoesNotContain(list, a => a.Id == openScheduledAppt.Id);
        Assert.DoesNotContain(list, a => a.Id == otherAppt.Id);

        // GetById consistente: permite ler aberto Arrived sanitizado (Notes == null), bloqueia Scheduled aberto
        var getOpenOk = Assert.IsType<OkObjectResult>(await ctrl.GetById(openArrivedAppt.Id));
        Assert.Null(Assert.IsType<AppointmentResponse>(getOpenOk.Value).Notes);
        Assert.IsType<ForbidResult>(await ctrl.GetById(openScheduledAppt.Id));
    }

    [Fact]
    public async Task PatientRepository_AnonymizeAsync_CancelsAppointmentsAndResolvesWaitList()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica LGPD", "", 5, 8, 18);
        var patient = NewPatient("Paciente LGPD", "52998224725");
        var prof = NewUser("Prof. LGPD", "proflgpd@ufma.br", UserRole.Professor, "hash");
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        db.Users.Add(prof);

        var start = DateTime.UtcNow.AddDays(1);
        var appt = Appointment.Create(patient.Id, prof.Id, start, start.AddHours(1), clinic.Id, "Consulta");
        var waitEntry = WaitListEntry.Create(patient.Id, clinic.Id, Specialty.Endodontics, "Urgente", "Dor");
        db.Appointments.Add(appt);
        db.WaitListEntries.Add(waitEntry);
        await db.SaveChangesAsync();

        var patientRepo = new PatientRepository(db);
        await patientRepo.AnonymizeAsync(patient.Id);

        var reloadedAppt = await db.Appointments.AsNoTracking().FirstAsync(a => a.Id == appt.Id);
        Assert.Equal(AppointmentStatus.Cancelled, reloadedAppt.Status);

        var reloadedWait = await db.WaitListEntries.AsNoTracking().FirstAsync(w => w.Id == waitEntry.Id);
        Assert.True(reloadedWait.IsResolved);

        var waitRepo = new WaitListRepository(db);
        Assert.Empty(await waitRepo.GetActiveByClinicAsync(clinic.Id));
    }

    [Fact]
    public async Task ReportsController_StatisticalStudies_KAnonymitySuppressesSecondaryBlocks()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica I", "", 5, 8, 18);
        var patient = NewPatient("Paciente Único K", "52998224725");
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var reportRepo = new ReportRepository(db, null, NullLogger<ReportRepository>.Instance);
        var clinicRepo = new ClinicRepository(db);
        var studentCtrl = new ReportsController(reportRepo, clinicRepo, NullLogger<ReportsController>.Instance)
            .WithUser("Student", Guid.NewGuid());

        var res = Assert.IsType<OkObjectResult>(await studentCtrl.GetStatisticalStudies(null, null, null));
        var payload = Assert.IsAssignableFrom<IDictionary<string, object>>(res.Value);
        Assert.True(payload["kAnonymitySuppressed"] is true);
        var longitudinal = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["longitudinal"]);
        Assert.True(longitudinal["suppressed"] is true);
        var mgmt = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["management"]);
        var referrals = Assert.IsAssignableFrom<IDictionary<string, object>>(mgmt["referrals"]);
        Assert.True(referrals["suppressed"] is true);
        var quality = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["quality"]);
        Assert.True(Assert.IsAssignableFrom<IDictionary<string, object>>(quality["completeness"])["suppressed"] is true);
        Assert.True(Assert.IsAssignableFrom<IDictionary<string, object>>(quality["lgpd"])["suppressed"] is true);
        Assert.True(Assert.IsAssignableFrom<IDictionary<string, object>>(quality["attachments"])["suppressed"] is true);
    }

    [Fact]
    public async Task ProntuarioController_SaveClinicalSheet_RejectsInvalidSheetTypeAndNonObjectJson()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patient = NewPatient("Paciente Ficha", "52998224725");
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var ctrl = new ProntuarioController(
            new ProntuarioRepository(db),
            new TreatmentPlanRepository(db),
            new AnexoRepository(db),
            new AppointmentRepository(db),
            null!,
            logger: NullLogger<ProntuarioController>.Instance,
            patientRepository: new PatientRepository(db)).WithUser("Professor", Guid.NewGuid());

        var objJson = JsonDocument.Parse("{\"obs\":\"ok\"}").RootElement;
        Assert.IsType<BadRequestObjectResult>(await ctrl.SaveClinicalSheet(patient.Id, "malicious_type", objJson));

        var arrJson = JsonDocument.Parse("[1,2,3]").RootElement;
        Assert.IsType<BadRequestObjectResult>(await ctrl.SaveClinicalSheet(patient.Id, "endodontia", arrJson));
        Assert.IsType<BadRequestObjectResult>(await ctrl.SaveAnamnese(patient.Id, arrJson));
        Assert.IsType<BadRequestObjectResult>(await ctrl.SaveEndodontia(patient.Id, arrJson));
        Assert.IsType<BadRequestObjectResult>(await ctrl.SavePeriograma(patient.Id, arrJson));
    }

    [Fact]
    public void PasswordHasher_UsesEnhPrefixAndSupportsLegacyHashes()
    {
        var hasher = new PasswordHasher();
        var enhanced = hasher.HashPassword("SenhaForte#2026");
        Assert.StartsWith("enh$", enhanced);
        Assert.True(hasher.VerifyPassword("SenhaForte#2026", enhanced));
        Assert.False(hasher.VerifyPassword("SenhaErrada#2026", enhanced));

        // Legacy unprefixed BCrypt hash still verifies
        var legacyHash = BCrypt.Net.BCrypt.HashPassword("Legado@123", workFactor: 4);
        Assert.True(hasher.VerifyPassword("Legado@123", legacyHash));
        Assert.False(hasher.VerifyPassword("Errado", legacyHash));
    }

    [Fact]
    public async Task ClinicsController_ValidatesCapacityAndSubHourTimeSpan()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var ctrl = new ClinicsController(new ClinicRepository(db))
            .WithUser("Admin", Guid.NewGuid());

        // Capacidade <= 0 -> 400
        Assert.IsType<BadRequestObjectResult>(await ctrl.Create(
            new CreateClinicRequest(null, "Clínica Zero", "", "", Capacity: 0, OpeningTime: "08:00", ClosingTime: "12:00")));

        // 08:00–08:30 (mesma hora, minuto posterior) -> 201 Created
        var created = Assert.IsType<ObjectResult>(await ctrl.Create(
            new CreateClinicRequest(null, "Clínica Curta", "", "", Capacity: 2, SlotDurationMinutes: 30, OpeningTime: "08:00", ClosingTime: "08:30")));
        Assert.Equal(201, created.StatusCode);
        Assert.NotNull(created.Value);
    }

    [Fact]
    public async Task AppointmentsController_Claim_BlocksImpersonatingAnotherActiveStudentName()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Claim", "", 5, 8, 18);
        var patient = NewPatient("Paciente Claim", "52998224725");
        var prof = NewUser("Prof. Claim", "profclaim@ufma.br", UserRole.Professor, "hash");
        var studentA = NewUser("Maria Clara", "maria@ufma.br", UserRole.Student, "hash");
        var studentB = NewUser("João Pedro", "joao@ufma.br", UserRole.Student, "hash");
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        db.Users.AddRange(prof, studentA, studentB);

        var start = DateTime.UtcNow.AddHours(1);
        var appt = Appointment.Create(patient.Id, prof.Id, start, start.AddHours(1), clinic.Id, "Restauração");
        db.Appointments.Add(appt);
        await db.SaveChangesAsync();

        var ctrlA = new AppointmentsController(
            new AppointmentRepository(db),
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            null!).WithUser("Student", studentA.Id);

        var impersonation = await ctrlA.Claim(appt.Id, new ClaimAppointmentRequest("João Pedro", false));
        Assert.IsType<BadRequestObjectResult>(impersonation);
    }

    [Fact]
    public async Task AppointmentsController_UpdateStatus_BlocksInactivePatientOnActiveTransition()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Status", "", 5, 8, 18);
        var patient = NewPatient("Paciente Inativo Status", "52998224725");
        patient.IsActive = false;
        var prof = NewUser("Prof. Status", "profstatus@ufma.br", UserRole.Professor, "hash");
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        db.Users.Add(prof);

        var start = DateTime.UtcNow.AddHours(2);
        var appt = Appointment.Create(patient.Id, prof.Id, start, start.AddHours(1), clinic.Id, "Consulta");
        db.Appointments.Add(appt);
        await db.SaveChangesAsync();

        var ctrl = new AppointmentsController(
            new AppointmentRepository(db),
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            null!).WithUser("Receptionist", Guid.NewGuid());

        Assert.IsType<BadRequestObjectResult>(
            await ctrl.UpdateStatus(appt.Id, new UpdateStatusRequest(JsonSerializer.SerializeToElement("Confirmed"))));
    }

    [Fact]
    public async Task PatientsController_StudentCpfSearch_DoesNotLeakUnlinkedTotalInSql()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica CPF", "", 5, 8, 18);
        var prof = NewUser("Prof. CPF", "profcpf@ufma.br", UserRole.Professor, "hash");
        var student = NewUser("Aluno CPF", "alunocpf@ufma.br", UserRole.Student, "hash");
        var linked = NewPatient("Maria Vinculada", "52998224725");
        var unlinked1 = NewPatient("João Não Vinculado", "52998224700");
        var unlinked2 = NewPatient("Pedro Não Vinculado", "52998224711");
        db.Clinics.Add(clinic);
        db.Users.AddRange(prof, student);
        db.Patients.AddRange(linked, unlinked1, unlinked2);
        var start = DateTime.UtcNow.AddHours(1);
        db.Appointments.Add(Appointment.Create(linked.Id, prof.Id, start, start.AddHours(1), clinic.Id, "Limpeza", studentName: student.Name, studentId: student.Id));
        await db.SaveChangesAsync();

        var ctrl = new PatientsController(
            new PatientRepository(db),
            new PatientChangeLogRepository(db),
            NullLogger<PatientsController>.Instance,
            null!,
            new AppointmentRepository(db),
            new ProntuarioRepository(db),
            new TreatmentPlanRepository(db)).WithUser("Student", student.Id);

        var ok = Assert.IsType<OkObjectResult>(await ctrl.Get(page: 1, pageSize: 1, searchTerm: "529982247"));
        var json = JsonSerializer.Serialize(ok.Value);
        using var doc = JsonDocument.Parse(json);
        Assert.Equal(1, doc.RootElement.GetProperty("Total").GetInt32());
        Assert.Equal(1, doc.RootElement.GetProperty("Items").GetArrayLength());
    }

    [Fact]
    public async Task UsersController_Create_RejectsPasswordExceeding256Chars()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var ctrl = new UsersController(
            new UserRepository(db),
            new StubHasher(),
            NullLogger<UsersController>.Instance,
            new UserSessionRepository(db)).WithUser("Admin", Guid.NewGuid());

        var res = await ctrl.Create(new CreateUserRequest(
            "Usuário Longo",
            "longo@ufma.br",
            new string('A', 257),
            "Student"));
        Assert.IsType<BadRequestObjectResult>(res);
    }

    [Fact]
    public async Task AppointmentsController_GetRegistrationQueue_IncludesEvolutionLinkedStudentAndAlwaysEmitsTotalHeader()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Evo", "", 5, 8, 18);
        var prof = NewUser("Prof. Evo", "profevo@ufma.br", UserRole.Professor, "hash");
        var student = NewUser("Aluno Evo", "alunoevo@ufma.br", UserRole.Student, "hash");
        var patient = NewPatient("Paciente Evolução", "52998224725");
        db.Clinics.Add(clinic);
        db.Users.AddRange(prof, student);
        db.Patients.Add(patient);
        db.Evolutions.Add(Evolution.Create(patient.Id, student.Id, prof.Id, clinic.Id, "Evolução vinculada"));
        await db.SaveChangesAsync();

        var ctrl = new AppointmentsController(
            new AppointmentRepository(db),
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            null!,
            null,
            new TreatmentPlanRepository(db),
            new ProntuarioRepository(db)).WithUser("Student", student.Id);

        var ok = Assert.IsType<OkObjectResult>(await ctrl.GetRegistrationQueue());
        Assert.Equal("1", ctrl.Response.Headers["X-Total-Count"].ToString());
        var items = Assert.IsAssignableFrom<IEnumerable<RegistrationQueueItemDto>>(ok.Value);
        Assert.Single(items, i => i.PatientId == patient.Id);
    }

    [Fact]
    public async Task SecurityAuditAuthorizationHandler_RateLimitsAnonymous401WithoutDropping403()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var repo = new LogAuditoriaRepository(db);
        var handler = new DentalClinic.Api.Filters.SecurityAuditAuthorizationHandler();
        var policy = new Microsoft.AspNetCore.Authorization.AuthorizationPolicyBuilder()
            .RequireAuthenticatedUser()
            .Build();

        var services = new Microsoft.Extensions.DependencyInjection.ServiceCollection();
        Microsoft.Extensions.DependencyInjection.ServiceCollectionServiceExtensions.AddSingleton<ILogAuditoriaRepository>(services, repo);
        Microsoft.Extensions.DependencyInjection.ServiceCollectionServiceExtensions.AddSingleton<Microsoft.AspNetCore.Authentication.IAuthenticationService>(services, new StubAuthService());
        using var provider = Microsoft.Extensions.DependencyInjection.ServiceCollectionContainerBuilderExtensions.BuildServiceProvider(services);

        for (var i = 0; i < 30; i++)
        {
            var ctx = new DefaultHttpContext { RequestServices = provider };
            ctx.Connection.RemoteIpAddress = System.Net.IPAddress.Parse("10.0.0.42");
            ctx.Request.Path = "/api/patients";
            ctx.Request.Method = "GET";
            await handler.HandleAsync(
                _ => Task.CompletedTask,
                ctx,
                policy,
                Microsoft.AspNetCore.Authorization.Policy.PolicyAuthorizationResult.Challenge());
        }

        // 401 anônimo limitado a 20 registros/minuto por IP
        Assert.Equal(20, db.LogsAuditoria.Count(l => l.Acao == "AUTH_UNAUTHORIZED"));

        // 403 autenticado do mesmo IP continua sendo sempre auditado
        var ctx403 = new DefaultHttpContext { RequestServices = provider };
        ctx403.Connection.RemoteIpAddress = System.Net.IPAddress.Parse("10.0.0.42");
        ctx403.Request.Path = "/api/users";
        ctx403.Request.Method = "POST";
        await handler.HandleAsync(
            _ => Task.CompletedTask,
            ctx403,
            policy,
            Microsoft.AspNetCore.Authorization.Policy.PolicyAuthorizationResult.Forbid());

        Assert.Equal(1, db.LogsAuditoria.Count(l => l.Acao == "AUTH_FORBIDDEN"));
    }

    [Fact]
    public async Task AuthService_RefreshToken_SetsSecurityRevokedUserIdOnlyOnConfirmedReplay()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var hasher = new PasswordHasher();
        var user = NewUser("Usuário Replay", "replay@ufma.br", UserRole.Professor, hasher.HashPassword("SenhaForte123!"));
        db.Users.Add(user);
        await db.SaveChangesAsync();

        var cfg = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "TestSecretKeyWithMoreThan32Characters123456!",
                ["Jwt:Issuer"] = "DentalClinic.Api",
                ["Jwt:Audience"] = "DentalClinic.App",
                ["Jwt:RefreshTokenExpirationDays"] = "14"
            })
            .Build();
        var authService = new AuthService(
            new UserRepository(db),
            new UserSessionRepository(db),
            new TokenService(cfg),
            hasher,
            NullLogger<AuthService>.Instance,
            cfg);

        var login = await authService.AuthenticateAsync(new LoginDto("replay@ufma.br", "SenhaForte123!"));
        Assert.True(login.Success);
        var rawRefresh1 = login.Data!.RefreshToken;

        // Refresh inválido (não-replay): SecurityRevokedUserId deve ser null
        var unknownResult = await authService.RefreshTokenAsync(new RefreshTokenRequest("non-existent-refresh-token"));
        Assert.False(unknownResult.Success);
        Assert.Null(unknownResult.SecurityRevokedUserId);

        // Rotação legítima
        var rotated = await authService.RefreshTokenAsync(new RefreshTokenRequest(rawRefresh1));
        Assert.True(rotated.Success);

        // Replay real do token já rotacionado: SecurityRevokedUserId == user.Id
        var replayResult = await authService.RefreshTokenAsync(new RefreshTokenRequest(rawRefresh1));
        Assert.False(replayResult.Success);
        Assert.Equal(user.Id, replayResult.SecurityRevokedUserId);
    }

    [Fact]
    public async Task AuthService_LockedOutOrInactiveUser_ReturnsUniformErrorWithoutPasswordOracle()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var hasher = new StubHasher();
        var user = NewUser("Bloqueado", "locked@ufma.br", UserRole.Student, hasher.HashPassword("SenhaCerta123!"));
        for (var i = 0; i < 5; i++) user.IncrementFailedLogin(maxAttempts: 5, lockoutMinutes: 15);
        Assert.True(user.IsLockedOut);
        db.Users.Add(user);
        await db.SaveChangesAsync();

        var cfg = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "SuperChaveSecretaDeTestesAutomatizadosComMaisDe32Caracteres!",
                ["Jwt:Issuer"] = "TestIssuer",
                ["Jwt:Audience"] = "TestAudience"
            }).Build();
        var authService = new AuthService(
            new UserRepository(db),
            new UserSessionRepository(db),
            new TokenService(cfg),
            hasher,
            NullLogger<AuthService>.Instance,
            cfg);

        var wrongRes = await authService.AuthenticateAsync(new LoginDto("locked@ufma.br", "SenhaErrada!"));
        var rightRes = await authService.AuthenticateAsync(new LoginDto("locked@ufma.br", "SenhaCerta123!"));

        Assert.False(wrongRes.Success);
        Assert.False(rightRes.Success);
        Assert.Equal("Credenciais inválidas.", wrongRes.Message);
        Assert.Equal(wrongRes.Message, rightRes.Message);
    }

    [Fact]
    public async Task EvolutionsController_Sign_RejectsDuplicateSignAndPreservesOriginalProfessor()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Sign", "", 5, 8, 18);
        var student = NewUser("Aluno Sign", "alunosign@ufma.br", UserRole.Student, "hash");
        var prof1 = NewUser("Prof 1", "prof1@ufma.br", UserRole.Professor, "hash");
        var prof2 = NewUser("Prof 2", "prof2@ufma.br", UserRole.Professor, "hash");
        var patient = NewPatient("Paciente Sign", "52998224725");
        db.Clinics.Add(clinic);
        db.Users.AddRange(student, prof1, prof2);
        db.Patients.Add(patient);
        var evo = Evolution.Create(patient.Id, student.Id, student.Id, clinic.Id, "Procedimento clínico");
        db.Evolutions.Add(evo);
        await db.SaveChangesAsync();

        var prontRepo = new ProntuarioRepository(db);
        var patientRepo = new PatientRepository(db);
        var ctrl1 = new EvolutionsController(
            prontRepo,
            NullLogger<EvolutionsController>.Instance,
            null!,
            patientRepository: patientRepo).WithUser("Professor", prof1.Id);
        var ctrl2 = new EvolutionsController(
            prontRepo,
            NullLogger<EvolutionsController>.Instance,
            null!,
            patientRepository: patientRepo).WithUser("Professor", prof2.Id);

        Assert.IsType<OkObjectResult>(await ctrl1.Sign(evo.Id));
        Assert.IsType<ConflictObjectResult>(await ctrl2.Sign(evo.Id));

        var saved = await db.Evolutions.FindAsync(evo.Id);
        Assert.NotNull(saved);
        Assert.True(saved!.IsSignedByProfessor);
        Assert.Equal(prof1.Id, saved.ProfessorId);
    }

    [Fact]
    public async Task ReportRepository_StatisticalStudies_CacheKeyDistinguishesBrazilOneDayFromTwoDayUtc()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Cache", "", 5, 8, 18);
        var doctor = NewUser("Prof Cache", "profcache@ufma.br", UserRole.Professor, "hash");
        var patient = NewPatient("Paciente Cache", "52998224725");
        db.Clinics.Add(clinic);
        db.Users.Add(doctor);
        db.Patients.Add(patient);
        // Agendamento no dia 2026-05-02 15:00 UTC (fora do dia 2026-05-01 horário de Brasília, mas dentro de 2026-05-01..02 UTC)
        db.Appointments.Add(Appointment.Create(
            patient.Id, doctor.Id,
            new DateTime(2026, 5, 2, 15, 0, 0, DateTimeKind.Utc),
            new DateTime(2026, 5, 2, 16, 0, 0, DateTimeKind.Utc),
            clinic.Id,
            "Restauração"));
        await db.SaveChangesAsync();

        using var cache = new Microsoft.Extensions.Caching.Memory.MemoryCache(
            new Microsoft.Extensions.Caching.Memory.MemoryCacheOptions { SizeLimit = 32 });
        var repo = new ReportRepository(db, cache, NullLogger<ReportRepository>.Instance);

        // 1 dia no fuso de Brasília: 2026-05-01T03:00Z .. 2026-05-01T03:00Z -> endUtc = 2026-05-02T02:59:59Z
        var oneBrazilDay = await repo.GetStatisticalStudiesAsync(
            new DateTime(2026, 5, 1, 3, 0, 0, DateTimeKind.Utc),
            new DateTime(2026, 5, 1, 3, 0, 0, DateTimeKind.Utc),
            null);

        // 2 dias em UTC: 2026-05-01T00:00Z .. 2026-05-02T00:00Z -> endUtc = 2026-05-02T23:59:59Z
        var twoUtcDays = await repo.GetStatisticalStudiesAsync(
            new DateTime(2026, 5, 1, 0, 0, 0, DateTimeKind.Utc),
            new DateTime(2026, 5, 2, 0, 0, 0, DateTimeKind.Utc),
            null);

        var flow1 = (Dictionary<string, object>)oneBrazilDay["management"];
        var flow2 = (Dictionary<string, object>)twoUtcDays["management"];
        Assert.Equal(0, Convert.ToInt32(flow1["totalAppointments"]));
        Assert.Equal(1, Convert.ToInt32(flow2["totalAppointments"]));
    }

    [Fact]
    public async Task AppointmentsController_GetRegistrationQueue_ShowsClaimableArrivedEvenWhenAnotherStudentIsInProgress()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Fila", "", 5, 8, 18);
        var doctor = NewUser("Prof Fila", "proffila@ufma.br", UserRole.Professor, "hash");
        var studentA = NewUser("Aluno A", "alunoa@ufma.br", UserRole.Student, "hash");
        var studentB = NewUser("Aluno B", "alunob@ufma.br", UserRole.Student, "hash");
        var patient = NewPatient("Paciente Fila", "52998224725");
        db.Clinics.Add(clinic);
        db.Users.AddRange(doctor, studentA, studentB);
        db.Patients.Add(patient);

        var apptOtherInProgress = Appointment.Create(
            patient.Id, doctor.Id,
            DateTime.UtcNow.AddHours(-1), DateTime.UtcNow, clinic.Id, "Restauração",
            studentName: studentA.Name, studentId: studentA.Id);
        apptOtherInProgress.UpdateStatus(AppointmentStatus.InProgress);

        var apptClaimableArrived = Appointment.Create(
            patient.Id, doctor.Id,
            DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2), clinic.Id, "Profilaxia");
        apptClaimableArrived.RegisterArrival();

        db.Appointments.AddRange(apptOtherInProgress, apptClaimableArrived);
        await db.SaveChangesAsync();

        var ctrl = new AppointmentsController(
            new AppointmentRepository(db),
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            null!,
            new WaitListRepository(db),
            new TreatmentPlanRepository(db),
            new ProntuarioRepository(db)).WithUser("Student", studentB.Id);

        var res = Assert.IsType<OkObjectResult>(await ctrl.GetRegistrationQueue(clinic.Id));
        var items = Assert.IsAssignableFrom<IEnumerable<RegistrationQueueItemDto>>(res.Value).ToList();
        Assert.Single(items);
        Assert.Equal(apptClaimableArrived.Id, items[0].NextAppointmentId);
        Assert.Null(items[0].NextAppointmentStudentId);
    }

    [Fact]
    public async Task ProntuarioController_RejectsNonFdiToothNumberAndOversizedClinicalJson()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patient = NewPatient("Pac Validacao", "52998224725");
        var prof = NewUser("Prof Validacao", "profvalid@ufma.br", UserRole.Professor, "hash");
        db.Patients.Add(patient);
        db.Users.Add(prof);
        await db.SaveChangesAsync();

        var controller = new ProntuarioController(
            new ProntuarioRepository(db),
            new TreatmentPlanRepository(db),
            new AnexoRepository(db),
            new AppointmentRepository(db),
            null!,
            new UserRepository(db),
            null,
            NullLogger<ProntuarioController>.Instance,
            new PatientRepository(db))
            .WithUser("Professor", prof.Id);

        // Número de dente 99 não é FDI válido -> 400 BadRequest
        var invalidToothRes = await controller.SaveOdontogram(new SaveOdontogramRequest(
            patient.Id,
            new List<OdontogramToothDto> { new(99, new List<string>(), "Caries", null) }));
        Assert.IsType<BadRequestObjectResult>(invalidToothRes);

        // Payload > 1 MB em ficha clínica -> 400 BadRequest
        var hugeValue = new string('A', 1_100_000);
        using var hugeDoc = System.Text.Json.JsonDocument.Parse($"{{\"obs\":\"{hugeValue}\"}}");
        var hugeSheetRes = await controller.SaveClinicalSheet(patient.Id, "extraoral", hugeDoc.RootElement);
        Assert.IsType<BadRequestObjectResult>(hugeSheetRes);
    }

    [Fact]
    public async Task AuthController_LoginThrottle_WritesAuditOnlyOncePerWindow()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var auditRepo = new LogAuditoriaRepository(db);
        var hasher = new PasswordHasher();
        var cfg = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "TestSecretKeyWithMoreThan32Characters123456!",
                ["Jwt:Issuer"] = "DentalClinic.Api",
                ["Jwt:Audience"] = "DentalClinic.App"
            })
            .Build();
        var authService = new AuthService(
            new UserRepository(db),
            new UserSessionRepository(db),
            new TokenService(cfg),
            hasher,
            NullLogger<AuthService>.Instance,
            cfg);

        var controller = new AuthController(
            authService,
            new UserRepository(db),
            NullLogger<AuthController>.Instance,
            auditRepository: auditRepo);
        controller.ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext()
        };
        controller.ControllerContext.HttpContext.Connection.RemoteIpAddress =
            System.Net.IPAddress.Parse("198.51.100.77");

        var targetEmail = $"throttle_{Guid.NewGuid():N}@ufma.br";
        var throttledResponses = 0;
        for (var i = 0; i < 16; i++)
        {
            var res = await controller.Login(new LoginDto(targetEmail, "SenhaErrada123!"));
            if (res is ObjectResult obj && obj.StatusCode == StatusCodes.Status429TooManyRequests)
                throttledResponses++;
        }

        Assert.True(throttledResponses >= 4);
        var loginFingerprint = DentalClinic.Core.Common.PiiMasker.EmailFingerprint(targetEmail);
        Assert.Equal(1, db.LogsAuditoria.Count(l =>
            l.Acao == "LOGIN_THROTTLED" &&
            l.Detalhes != null &&
            l.Detalhes.Contains(loginFingerprint) &&
            !l.Detalhes.Contains(targetEmail)));
    }

    [Fact]
    public async Task AuthController_ForgotPassword_DeduplicatesThrottledAuditLogs()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var auditRepo = new LogAuditoriaRepository(db);
        var cfg = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "TestSecretKeyWithMoreThan32Characters123456!",
                ["Jwt:Issuer"] = "DentalClinic.Api",
                ["Jwt:Audience"] = "DentalClinic.App"
            })
            .Build();
        var authService = new AuthService(
            new UserRepository(db),
            new UserSessionRepository(db),
            new TokenService(cfg),
            new PasswordHasher(),
            NullLogger<AuthService>.Instance,
            cfg);

        var controller = new AuthController(
            authService,
            new UserRepository(db),
            NullLogger<AuthController>.Instance,
            auditRepository: auditRepo);
        controller.ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext()
        };
        controller.ControllerContext.HttpContext.Connection.RemoteIpAddress =
            System.Net.IPAddress.Parse("198.51.100.88");

        var targetEmail = $"forgot_{Guid.NewGuid():N}@ufma.br";
        for (var i = 0; i < 4; i++)
        {
            Assert.IsType<OkObjectResult>(await controller.ForgotPassword(new ForgotPasswordRequest(targetEmail)));
        }

        var forgotFingerprint = DentalClinic.Core.Common.PiiMasker.EmailFingerprint(targetEmail);
        Assert.Equal(1, db.LogsAuditoria.Count(l =>
            l.Acao == "FORGOT_PASSWORD_REQUESTED" &&
            l.Detalhes != null &&
            l.Detalhes.Contains(forgotFingerprint) &&
            !l.Detalhes.Contains(targetEmail)));
        Assert.Equal(1, db.LogsAuditoria.Count(l =>
            l.Acao == "FORGOT_PASSWORD_THROTTLED" &&
            l.Detalhes != null &&
            l.Detalhes.Contains(forgotFingerprint) &&
            !l.Detalhes.Contains(targetEmail)));
    }

    [Fact]
    public async Task AnexosController_Upload_ValidatesDicomAndHeicMagicBytes()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), $"sigodonto_magic_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempRoot);
        try
        {
            using var db = TestHelpers.CreateInMemoryDb();
            var cfg = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?> { ["Storage:LocalPath"] = tempRoot })
                .Build();
            var storage = new LocalStorageService(cfg);
            var patient = NewPatient("Paciente Magic", "52998224725");
            db.Patients.Add(patient);
            await db.SaveChangesAsync();

            var controller = new AnexosController(
                storage,
                new AnexoRepository(db),
                cfg,
                NullLogger<AnexosController>.Instance,
                new AppointmentRepository(db),
                null,
                new ProntuarioRepository(db),
                new TreatmentPlanRepository(db),
                patientRepository: new PatientRepository(db)).WithUser("Professor", Guid.NewGuid());

            // DICOM sem assinatura "DICM" no offset 128 -> 400
            await using var badDcmStream = new MemoryStream(new byte[140]);
            var badDcm = new FormFile(badDcmStream, 0, badDcmStream.Length, "file", "fake.dcm")
            {
                Headers = new HeaderDictionary(),
                ContentType = "application/dicom"
            };
            Assert.IsType<BadRequestObjectResult>(await controller.Upload(patient.Id, badDcm, "Radiografia"));

            // DICOM válido com "DICM" no offset 128..131 -> 201
            var validDcmBytes = new byte[140];
            validDcmBytes[128] = (byte)'D';
            validDcmBytes[129] = (byte)'I';
            validDcmBytes[130] = (byte)'C';
            validDcmBytes[131] = (byte)'M';
            await using var validDcmStream = new MemoryStream(validDcmBytes);
            var validDcm = new FormFile(validDcmStream, 0, validDcmStream.Length, "file", "real.dcm")
            {
                Headers = new HeaderDictionary(),
                ContentType = "application/dicom"
            };
            Assert.IsType<CreatedAtActionResult>(await controller.Upload(patient.Id, validDcm, "Radiografia"));

            // HEIC sem box "ftyp" no offset 4..7 -> 400
            await using var badHeicStream = new MemoryStream(Encoding.ASCII.GetBytes("NOT_A_HEIC_FILE"));
            var badHeic = new FormFile(badHeicStream, 0, badHeicStream.Length, "file", "fake.heic")
            {
                Headers = new HeaderDictionary(),
                ContentType = "image/heic"
            };
            Assert.IsType<BadRequestObjectResult>(await controller.Upload(patient.Id, badHeic, "Foto"));

            // HEIC válido com "ftyp" no offset 4..7 -> 201
            var validHeicBytes = new byte[] { 0x00, 0x00, 0x00, 0x18, 0x66, 0x74, 0x79, 0x70, 0x68, 0x65, 0x69, 0x63 };
            await using var validHeicStream = new MemoryStream(validHeicBytes);
            var validHeic = new FormFile(validHeicStream, 0, validHeicStream.Length, "file", "real.heic")
            {
                Headers = new HeaderDictionary(),
                ContentType = "image/heic"
            };
            Assert.IsType<CreatedAtActionResult>(await controller.Upload(patient.Id, validHeic, "Foto"));
        }
        finally
        {
            if (Directory.Exists(tempRoot)) Directory.Delete(tempRoot, recursive: true);
        }
    }

    [Fact]
    public async Task TreatmentPlan_UnapprovedCancelledPlan_ReopensToDraftAndBlocksDirectExecution()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patient = NewPatient("Paciente Plano Draft", "52998224725");
        var prof = NewUser("Prof Plano", "profplano@ufma.br", UserRole.Professor, "hash");
        db.Patients.Add(patient);
        db.Users.Add(prof);

        var plan = TreatmentPlan.Create(patient.Id, prof.Id, "Plano Nunca Aprovado");
        plan.AddItem(Guid.NewGuid(), "Restauração", 0m, 16, null);
        var itemId = plan.Items[0].Id;

        // Cancelar o único item de um plano Draft -> Cancelled, mantendo ApprovedAt == null
        Assert.True(plan.UpdateItemStatus(itemId, TreatmentItemStatus.Cancelled));
        Assert.Equal(TreatmentPlanStatus.Cancelled, plan.Status);
        Assert.Null(plan.ApprovedAt);

        db.TreatmentPlans.Add(plan);
        await db.SaveChangesAsync();

        var ctrl = new TreatmentPlansController(
            new TreatmentPlanRepository(db),
            NullLogger<TreatmentPlansController>.Instance,
            null!,
            patientRepository: new PatientRepository(db)).WithUser("Professor", prof.Id);

        // Tentar iniciar diretamente sem aprovação deve retornar 409 PLAN_NOT_APPROVED
        var conflictRes = Assert.IsType<ConflictObjectResult>(
            await ctrl.UpdateItemStatus(plan.Id, itemId, new UpdateTreatmentItemStatusRequest("InProgress")));
        Assert.Contains("PLAN_NOT_APPROVED", JsonSerializer.Serialize(conflictRes.Value));

        // Reabrir item para Pending deve retornar o plano para Draft (nunca Approved com ApprovedAt == null)
        var reopenRes = Assert.IsType<OkObjectResult>(
            await ctrl.UpdateItemStatus(plan.Id, itemId, new UpdateTreatmentItemStatusRequest("Pending")));
        var updated = Assert.IsType<TreatmentPlan>(reopenRes.Value);
        Assert.Equal(TreatmentPlanStatus.Draft, updated.Status);
        Assert.Null(updated.ApprovedAt);
    }

    [Fact]
    public async Task PatientsController_Sync_RedactsInactivePatientPiiForLinkedStudent()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var student = NewUser("Aluno Sync", "alunosync@ufma.br", UserRole.Student, "hash");
        var prof = NewUser("Prof Sync", "profsync@ufma.br", UserRole.Professor, "hash");
        var inactivePatient = NewPatient("Paciente Inativo Vinculado", "52998224725");
        inactivePatient.Email = "sigilo@example.com";
        inactivePatient.Phone = "98999990000";
        inactivePatient.IsActive = false;
        inactivePatient.LastModifiedAt = DateTime.UtcNow;

        var ctrlClinic = Clinic.CreateBasic("Clínica Sync", "", 5, 8, 18);
        db.Clinics.Add(ctrlClinic);
        db.Users.AddRange(student, prof);
        db.Patients.Add(inactivePatient);
        db.Evolutions.Add(Evolution.Create(inactivePatient.Id, student.Id, prof.Id, ctrlClinic.Id, "Evolução histórica"));
        await db.SaveChangesAsync();

        var ctrl = new PatientsController(
            new PatientRepository(db),
            new PatientChangeLogRepository(db),
            NullLogger<PatientsController>.Instance,
            null!,
            new AppointmentRepository(db),
            new ProntuarioRepository(db),
            new TreatmentPlanRepository(db)).WithUser("Student", student.Id);

        var ok = Assert.IsType<OkObjectResult>(await ctrl.Sync(DateTime.UtcNow.AddDays(-1)));
        var json = JsonSerializer.Serialize(ok.Value);
        Assert.DoesNotContain("52998224725", json);
        Assert.DoesNotContain("sigilo@example.com", json);
        Assert.DoesNotContain("98999990000", json);
    }

    [Fact]
    public async Task ReportsController_StatisticalStudies_SuppressesSmallScalarCellsAndRatesWhenTotalPatientsAtLeast5()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica K5", "", 5, 8, 18);
        var prof = NewUser("Prof K5", "profk5@ufma.br", UserRole.Professor, "hash");
        db.Clinics.Add(clinic);
        db.Users.Add(prof);

        var cpfs = new[] { "52998224725", "11144477735", "39053344705", "10020030088", "20030040094" };
        var patients = cpfs.Select((cpf, i) => NewPatient($"Paciente {i + 1}", cpf)).ToList();
        patients[0].LgpdConsent = true; // apenas 1 paciente com consentimento LGPD (< 5)
        db.Patients.AddRange(patients);

        // Apenas 1 evolução (< 5) e 1 agendamento (< 5) no mês atual
        var evo = Evolution.Create(patients[0].Id, prof.Id, prof.Id, clinic.Id, "Evolução única");
        evo.Sign(prof.Id);
        db.Evolutions.Add(evo);

        var start = DateTime.UtcNow.AddHours(-2);
        var appt = Appointment.Create(patients[0].Id, prof.Id, start, start.AddHours(1), clinic.Id, "Restauração");
        appt.UpdateStatus(AppointmentStatus.Completed);
        db.Appointments.Add(appt);

        await db.SaveChangesAsync();

        var reportRepo = new ReportRepository(db, null, NullLogger<ReportRepository>.Instance);
        var clinicRepo = new ClinicRepository(db);
        var studentCtrl = new ReportsController(reportRepo, clinicRepo, NullLogger<ReportsController>.Instance)
            .WithUser("Student", Guid.NewGuid());

        var res = Assert.IsType<OkObjectResult>(await studentCtrl.GetStatisticalStudies(null, null, null));
        var payload = Assert.IsAssignableFrom<IDictionary<string, object>>(res.Value);

        // Com 5 pacientes, totalPatients >= 5, mas células pequenas (< 5) em longitudinal, management e quality devem ser zeradas
        var longitudinal = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["longitudinal"]);
        var monthlyTrend = Assert.IsAssignableFrom<List<Dictionary<string, object>>>(longitudinal["monthlyTrend"]);
        foreach (var month in monthlyTrend)
        {
            Assert.Equal(0, Convert.ToInt32(month["appointments"]));
            Assert.Equal(0, Convert.ToInt32(month["evolutions"]));
        }

        var management = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["management"]);
        Assert.Equal(0, Convert.ToInt32(management["totalAppointments"]));
        Assert.Equal(0.0, Convert.ToDouble(management["completionRate"]));
        var statusBreakdown = Assert.IsAssignableFrom<IDictionary<string, int>>(management["statusBreakdown"]);
        Assert.Empty(statusBreakdown);

        var quality = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["quality"]);
        var completeness = Assert.IsAssignableFrom<IDictionary<string, object>>(quality["completeness"]);
        var evolComp = Assert.IsAssignableFrom<IDictionary<string, object>>(completeness["evolucao"]);
        Assert.Equal(0, Convert.ToInt32(evolComp["count"]));
        Assert.Equal(0.0, Convert.ToDouble(evolComp["percent"]));

        var lgpd = Assert.IsAssignableFrom<IDictionary<string, object>>(quality["lgpd"]);
        Assert.Equal(0, Convert.ToInt32(lgpd["adherentPatients"]));
        Assert.Equal(0.0, Convert.ToDouble(lgpd["adherenceRate"]));
    }

    [Fact]
    public async Task Repositories_NoTrackingAndDetachFailedClinicAdd_WorkCorrectly()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patient = NewPatient("Paciente Tracked", "52998224725");
        var clinic = Clinic.CreateBasic("Clínica Tracked", "", 5, 8, 18);
        db.Patients.Add(patient);
        db.Clinics.Add(clinic);
        await db.SaveChangesAsync();

        var patientRepo = new PatientRepository(db);
        var clinicRepo = new ClinicRepository(db);

        // Altera na memória do ChangeTracker sem salvar: GetByIdNoTrackingAsync deve ler o estado persistido no banco
        var trackedPatient = await patientRepo.GetByIdAsync(patient.Id);
        Assert.NotNull(trackedPatient);
        trackedPatient!.IsActive = false;

        var freshPatient = await patientRepo.GetByIdNoTrackingAsync(patient.Id);
        Assert.NotNull(freshPatient);
        Assert.True(freshPatient!.IsActive);

        // ReloadByIdAsync restaura o estado persistido no tracked entity
        var reloaded = await patientRepo.ReloadByIdAsync(patient.Id);
        Assert.NotNull(reloaded);
        Assert.True(reloaded!.IsActive);

        var freshClinic = await clinicRepo.GetByIdNoTrackingAsync(clinic.Id);
        Assert.NotNull(freshClinic);
        Assert.True(freshClinic!.IsActive);
    }

    [Fact]
    public async Task ClinicHub_AllowsRotatedSessionAndEmptyRolesFallback_AndBlocksRevokedUser()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Hub", "", 5, 8, 18);
        var patient = NewPatient("Paciente Hub", "52998224725");
        var prof = NewUser("Prof Hub", "profhub@ufma.br", UserRole.Professor, "hash");
        var legacyStudent = NewUser("Aluno Legado Hub", "alunohub@ufma.br", UserRole.Student, "hash");
        legacyStudent.Roles.Clear(); // Simula registro legado com Roles vazia (User.Role retorna Student)
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        db.Users.AddRange(prof, legacyStudent);
        db.Evolutions.Add(Evolution.Create(patient.Id, legacyStudent.Id, prof.Id, clinic.Id, "Vínculo ativo"));

        var oldProfSession = UserSession.Create(prof.Id, "old-refresh-token", 7, "127.0.0.1");
        oldProfSession.Revoke();
        var newProfSession = UserSession.Create(prof.Id, "new-refresh-token", 7, "127.0.0.1");
        var studentSession = UserSession.Create(legacyStudent.Id, "student-refresh-token", 7, "127.0.0.1");
        db.UserSessions.AddRange(oldProfSession, newProfSession, studentSession);
        await db.SaveChangesAsync();

        // 1) Professor com sid rotacionado em conexão já estabelecida continua autorizado via HasActiveSessionAsync
        var profPrincipal = new System.Security.Claims.ClaimsPrincipal(
            new System.Security.Claims.ClaimsIdentity(new[]
            {
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.NameIdentifier, prof.Id.ToString()),
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.Role, "Professor"),
                new System.Security.Claims.Claim("sid", oldProfSession.Id.ToString())
            }, "TestAuth"));
        var profContext = new StubHubCallerContext($"conn-prof-{Guid.NewGuid():N}", profPrincipal);
        var hub = new DentalClinic.Api.Hubs.ClinicHub(
            new AppointmentRepository(db),
            new ProntuarioRepository(db),
            new TreatmentPlanRepository(db),
            new UserRepository(db),
            new UserSessionRepository(db),
            patientRepository: new PatientRepository(db))
        {
            Context = profContext,
            Groups = new StubGroupManager()
        };
        await hub.JoinPatientGroup(patient.Id.ToString());
        Assert.False(profContext.Aborted);

        // Após revogar todas as sessões do professor, próxima invocação aborta e lança HubException
        newProfSession.Revoke();
        await db.SaveChangesAsync();
        await Assert.ThrowsAsync<Microsoft.AspNetCore.SignalR.HubException>(
            () => hub.JoinPatientGroup(patient.Id.ToString()));
        Assert.True(profContext.Aborted);

        // 2) Aluno legado com lista Roles vazia faz fallback para User.Role (Student) e consegue acessar paciente vinculado
        var studentPrincipal = new System.Security.Claims.ClaimsPrincipal(
            new System.Security.Claims.ClaimsIdentity(new[]
            {
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.NameIdentifier, legacyStudent.Id.ToString()),
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.Role, "Student"),
                new System.Security.Claims.Claim("sid", studentSession.Id.ToString())
            }, "TestAuth"));
        var studentContext = new StubHubCallerContext($"conn-stu-{Guid.NewGuid():N}", studentPrincipal);
        var studentHub = new DentalClinic.Api.Hubs.ClinicHub(
            new AppointmentRepository(db),
            new ProntuarioRepository(db),
            new TreatmentPlanRepository(db),
            new UserRepository(db),
            new UserSessionRepository(db),
            patientRepository: new PatientRepository(db))
        {
            Context = studentContext,
            Groups = new StubGroupManager()
        };
        await studentHub.JoinPatientGroup(patient.Id.ToString());
        Assert.False(studentContext.Aborted);
    }

    [Fact]
    public async Task AnexosController_Upload_BlocksMultiRoleReceptionistStudentOnClinicalAndDicom()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), $"sigodonto_multirole_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempRoot);
        try
        {
            using var db = TestHelpers.CreateInMemoryDb();
            var cfg = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?> { ["Storage:LocalPath"] = tempRoot })
                .Build();
            var storage = new LocalStorageService(cfg);
            var patient = NewPatient("Paciente MultiRole", "52998224725");
            db.Patients.Add(patient);
            await db.SaveChangesAsync();

            var controller = new AnexosController(
                storage,
                new AnexoRepository(db),
                cfg,
                NullLogger<AnexosController>.Instance,
                new AppointmentRepository(db),
                null,
                new ProntuarioRepository(db),
                new TreatmentPlanRepository(db),
                patientRepository: new PatientRepository(db));

            // Conta com dois papéis combinados: Receptionist + Student (não é supervisor)
            var multiRoleId = Guid.NewGuid();
            var claims = new[]
            {
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.NameIdentifier, multiRoleId.ToString()),
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.Role, "Receptionist"),
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.Role, "Student"),
            };
            controller.ControllerContext = new ControllerContext
            {
                HttpContext = new DefaultHttpContext
                {
                    User = new System.Security.Claims.ClaimsPrincipal(
                        new System.Security.Claims.ClaimsIdentity(claims, "TestAuth"))
                }
            };

            var dcmBytes = new byte[140];
            dcmBytes[128] = (byte)'D';
            dcmBytes[129] = (byte)'I';
            dcmBytes[130] = (byte)'C';
            dcmBytes[131] = (byte)'M';
            await using var dcmStream = new MemoryStream(dcmBytes);
            var dcmFile = new FormFile(dcmStream, 0, dcmStream.Length, "file", "rx.dcm")
            {
                Headers = new HeaderDictionary(),
                ContentType = "application/dicom"
            };
            Assert.IsType<ForbidResult>(await controller.Upload(patient.Id, dcmFile, "Radiografia"));
            Assert.IsType<ForbidResult>(await controller.Upload(patient.Id, dcmFile, "Documento Administrativo"));

            await using var pdfStream = new MemoryStream(new byte[] { 0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34 });
            var pdfFile = new FormFile(pdfStream, 0, pdfStream.Length, "file", "termo.pdf")
            {
                Headers = new HeaderDictionary(),
                ContentType = "application/pdf"
            };
            Assert.IsType<ForbidResult>(await controller.Upload(patient.Id, pdfFile, "Radiografia"));
            pdfStream.Position = 0;
            Assert.IsType<CreatedAtActionResult>(await controller.Upload(patient.Id, pdfFile, "Documento Administrativo"));
        }
        finally
        {
            if (Directory.Exists(tempRoot)) Directory.Delete(tempRoot, recursive: true);
        }
    }

    [Fact]
    public void TreatmentPlan_AddItem_UsesAtLeastOneMicrosecondAfterApprovedAt()
    {
        var plan = TreatmentPlan.Create(Guid.NewGuid(), Guid.NewGuid(), "Plano Precisão");
        plan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, 11, null);
        plan.Approve();
        Assert.NotNull(plan.ApprovedAt);

        // Força ApprovedAt no futuro imediato para disparar o ajuste de monotonicidade em AddItem
        var futureApproval = DateTime.UtcNow.AddSeconds(5);
        typeof(TreatmentPlan).GetProperty(nameof(TreatmentPlan.ApprovedAt))!.SetValue(plan, futureApproval);

        plan.AddItem(Guid.NewGuid(), "Restauração", 0m, 16, null);
        var added = plan.Items[^1];
        Assert.True((added.CreatedAt - futureApproval) >= TimeSpan.FromMicroseconds(1));
    }

    [Fact]
    public async Task ReportsController_RejectsExtremeOutOfRangeDatesWithBadRequest()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var ctrl = new ReportsController(
            new ReportRepository(db, null, NullLogger<ReportRepository>.Instance),
            new ClinicRepository(db),
            NullLogger<ReportsController>.Instance).WithUser("Admin", Guid.NewGuid());

        var minDate = new DateTime(1, 1, 1, 0, 0, 0, DateTimeKind.Utc);
        var maxDate = new DateTime(9999, 12, 31, 0, 0, 0, DateTimeKind.Utc);

        Assert.IsType<BadRequestObjectResult>(await ctrl.GetProductionReport(minDate, null, null, null, null));
        Assert.IsType<BadRequestObjectResult>(await ctrl.GetClinicMetrics(null, maxDate, null, null, null));
        Assert.IsType<BadRequestObjectResult>(await ctrl.GetAcademicProduction(minDate, maxDate, null, null, null));
        Assert.IsType<BadRequestObjectResult>(await ctrl.GetStatisticalStudies(minDate, null, null));
        Assert.IsType<BadRequestObjectResult>(await ctrl.GetStatisticalStudies(null, maxDate, null));
    }

    [Fact]
    public async Task ReportsController_StatisticalStudies_SuppressesEventBlocksUnderKAnonAndComplementDisclosure()
    {
        // Parte 1: 1 paciente (< 5) com 6 agendamentos e 6 evoluções -> management/governance/audit suprimidos e totalPatients == 0
        using (var dbSmall = TestHelpers.CreateInMemoryDb())
        {
            var clinic = Clinic.CreateBasic("Clínica Pequena", "", 5, 8, 18);
            var prof = NewUser("Prof Pequena", "profpeq@ufma.br", UserRole.Professor, "hash");
            var patient = NewPatient("Paciente Solitário", "52998224725");
            dbSmall.Clinics.Add(clinic);
            dbSmall.Users.Add(prof);
            dbSmall.Patients.Add(patient);

            for (var i = 0; i < 6; i++)
            {
                var start = DateTime.UtcNow.AddDays(-i - 1);
                var appt = Appointment.Create(patient.Id, prof.Id, start, start.AddHours(1), clinic.Id, "Consulta");
                appt.UpdateStatus(AppointmentStatus.Completed);
                dbSmall.Appointments.Add(appt);
                dbSmall.Evolutions.Add(Evolution.Create(patient.Id, prof.Id, prof.Id, clinic.Id, $"Evolução {i}"));
            }
            await dbSmall.SaveChangesAsync();

            var studentCtrl = new ReportsController(
                new ReportRepository(dbSmall, null, NullLogger<ReportRepository>.Instance),
                new ClinicRepository(dbSmall),
                NullLogger<ReportsController>.Instance).WithUser("Student", Guid.NewGuid());

            var res = Assert.IsType<OkObjectResult>(await studentCtrl.GetStatisticalStudies(null, null, null));
            var payload = Assert.IsAssignableFrom<IDictionary<string, object>>(res.Value);
            Assert.True(payload["kAnonymitySuppressed"] is true);

            var epi = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["epidemiological"]);
            Assert.Equal(0, Convert.ToInt32(epi["totalPatients"]));

            var mgmt = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["management"]);
            Assert.True(mgmt["suppressed"] is true);
            Assert.False(mgmt.ContainsKey("totalAppointments"));

            var quality = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["quality"]);
            Assert.True(Assert.IsAssignableFrom<IDictionary<string, object>>(quality["governance"])["suppressed"] is true);
            Assert.True(Assert.IsAssignableFrom<IDictionary<string, object>>(quality["audit"])["suppressed"] is true);
        }

        // Parte 2: 6 pacientes (>= 5), com 5 Masculino + 1 Feminino, 5 LGPD aderentes + 1 não aderente,
        // e 6 evoluções (5 assinadas + 1 pendente) -> supressão complementar bloqueia inferência do 1 restante
        using (var dbComp = TestHelpers.CreateInMemoryDb())
        {
            var clinic = Clinic.CreateBasic("Clínica Comp", "", 5, 8, 18);
            var prof = NewUser("Prof Comp", "profcomp@ufma.br", UserRole.Professor, "hash");
            dbComp.Clinics.Add(clinic);
            dbComp.Users.Add(prof);

            var cpfs = new[] { "52998224725", "11144477735", "39053344705", "10020030088", "20030040094", "30040050000" };
            var patients = new List<Patient>();
            for (var i = 0; i < cpfs.Length; i++)
            {
                var p = NewPatient($"Pac Comp {i}", cpfs[i]);
                p.Gender = i < 5 ? "Masculino" : "Feminino";
                p.LgpdConsent = i < 5;
                patients.Add(p);
            }
            dbComp.Patients.AddRange(patients);

            for (var i = 0; i < 6; i++)
            {
                var evo = Evolution.Create(patients[i].Id, prof.Id, prof.Id, clinic.Id, $"Evo Comp {i}");
                if (i < 5) evo.Sign(prof.Id);
                dbComp.Evolutions.Add(evo);
            }
            await dbComp.SaveChangesAsync();

            var studentCtrl = new ReportsController(
                new ReportRepository(dbComp, null, NullLogger<ReportRepository>.Instance),
                new ClinicRepository(dbComp),
                NullLogger<ReportsController>.Instance).WithUser("Student", Guid.NewGuid());

            var res = Assert.IsType<OkObjectResult>(await studentCtrl.GetStatisticalStudies(null, null, null));
            var payload = Assert.IsAssignableFrom<IDictionary<string, object>>(res.Value);

            var epi = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["epidemiological"]);
            var genderDist = Assert.IsAssignableFrom<IDictionary<string, int>>(epi["genderDistribution"]);
            Assert.Empty(genderDist);

            var quality = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["quality"]);
            var lgpd = Assert.IsAssignableFrom<IDictionary<string, object>>(quality["lgpd"]);
            Assert.Equal(0, Convert.ToInt32(lgpd["adherentPatients"]));
            Assert.Equal(0.0, Convert.ToDouble(lgpd["adherenceRate"]));

            var completeness = Assert.IsAssignableFrom<IDictionary<string, object>>(quality["completeness"]);
            var tcleComp = Assert.IsAssignableFrom<IDictionary<string, object>>(completeness["tcleLgpd"]);
            Assert.Equal(0, Convert.ToInt32(tcleComp["count"]));
            Assert.Equal(0.0, Convert.ToDouble(tcleComp["percent"]));

            var governance = Assert.IsAssignableFrom<IDictionary<string, object>>(quality["governance"]);
            Assert.Equal(0, Convert.ToInt32(governance["signedEvolutions"]));
            Assert.Equal(0, Convert.ToInt32(governance["pendingSignatures"]));
            Assert.Equal(0.0, Convert.ToDouble(governance["signedRate"]));
        }
    }

    [Fact]
    public async Task WaitListController_Create_SerializesWithPatientLockAndRejectsAnonymizedPatient()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Espera", "", 5, 8, 18);
        var patient = NewPatient("Paciente Espera", "52998224725");
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var waitRepo = new WaitListRepository(db);
        var patientRepo = new PatientRepository(db);
        var clinicRepo = new ClinicRepository(db);
        var ctrl = new WaitListController(
            waitRepo, patientRepo, clinicRepo, NullLogger<WaitListController>.Instance)
            .WithUser("Receptionist");

        // Simula anonimização LGPD concorrente segurando o lock do paciente antes do WaitListController.Create
        var locksType = typeof(WaitListController).Assembly.GetType("DentalClinic.Api.Infrastructure.AppointmentBookingLocks")!;
        var acquireMethod = locksType.GetMethod("AcquirePatientLockAsync", System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Static)!;
        Task<IActionResult> createTask;
        using (await (Task<IDisposable>)acquireMethod.Invoke(null, new object[] { patient.Id })!)
        {
            createTask = ctrl.Create(new CreateWaitListRequest(
                patient.Id, clinic.Id, "Endodontics", "Alta", "Teste corrida"));

            // Enquanto o lock está retido pela anonimização, Create não conclui a inserção
            await Task.Delay(50);
            Assert.False(createTask.IsCompleted);

            await patientRepo.AnonymizeAsync(patient.Id);
        }

        var result = await createTask;
        Assert.IsType<BadRequestObjectResult>(result);
        Assert.Empty(await waitRepo.GetActiveByClinicAsync(clinic.Id));
    }

    [Fact]
    public async Task AnexosController_MultiRoleReceptionistStudent_AllowsAdministrativeReadWithoutClinicalLinkAndBlocksClinical()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), $"sigodonto_multirole_read_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempRoot);
        try
        {
            using var db = TestHelpers.CreateInMemoryDb();
            var cfg = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?> { ["Storage:LocalPath"] = tempRoot })
                .Build();
            var storage = new LocalStorageService(cfg);
            var patient = NewPatient("Paciente MultiRole Leitura", "52998224725");
            db.Patients.Add(patient);
            await db.SaveChangesAsync();

            var anexoRepo = new AnexoRepository(db);
            var patientRepo = new PatientRepository(db);
            var apptRepo = new AppointmentRepository(db);
            var prontRepo = new ProntuarioRepository(db);
            var planRepo = new TreatmentPlanRepository(db);

            // Cria um anexo clínico (Radiografia) diretamente como professor
            var profCtrl = new AnexosController(
                storage, anexoRepo, cfg, NullLogger<AnexosController>.Instance,
                apptRepo, null, prontRepo, planRepo, patientRepository: patientRepo)
                .WithUser("Professor", Guid.NewGuid());
            await using var rxStream = new MemoryStream(new byte[] { 0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10 });
            var rxFile = new FormFile(rxStream, 0, rxStream.Length, "file", "rx.jpg")
            {
                Headers = new HeaderDictionary(),
                ContentType = "image/jpeg"
            };
            var rxCreated = Assert.IsType<CreatedAtActionResult>(await profCtrl.Upload(patient.Id, rxFile, "Radiografia"));
            var rxAnexo = Assert.IsType<Anexo>(rxCreated.Value);

            // Usuário com perfis combinados Receptionist + Student sem vínculo clínico com o paciente
            var multiCtrl = new AnexosController(
                storage, anexoRepo, cfg, NullLogger<AnexosController>.Instance,
                apptRepo, null, prontRepo, planRepo, patientRepository: patientRepo);
            var claims = new[]
            {
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.NameIdentifier, Guid.NewGuid().ToString()),
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.Role, "Receptionist"),
                new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.Role, "Student"),
            };
            multiCtrl.ControllerContext = new ControllerContext
            {
                HttpContext = new DefaultHttpContext
                {
                    User = new System.Security.Claims.ClaimsPrincipal(
                        new System.Security.Claims.ClaimsIdentity(claims, "TestAuth"))
                }
            };

            // Envia TCLE administrativo (201) e consegue listá-lo e baixá-lo sem vazar a Radiografia
            await using var tcleStream = new MemoryStream(new byte[] { 0x25, 0x50, 0x44, 0x46, 0x2D, 0x31, 0x2E, 0x34 });
            var tcleFile = new FormFile(tcleStream, 0, tcleStream.Length, "file", "tcle.pdf")
            {
                Headers = new HeaderDictionary(),
                ContentType = "application/pdf"
            };
            var tcleCreated = Assert.IsType<CreatedAtActionResult>(await multiCtrl.Upload(patient.Id, tcleFile, "TCLE"));
            var tcleAnexo = Assert.IsType<Anexo>(tcleCreated.Value);

            var listRes = Assert.IsType<OkObjectResult>(await multiCtrl.GetByPaciente(patient.Id));
            var list = Assert.IsAssignableFrom<IEnumerable<Anexo>>(listRes.Value).ToList();
            Assert.Single(list);
            Assert.Equal(tcleAnexo.Id, list[0].Id);

            Assert.IsType<PhysicalFileResult>(await multiCtrl.GetFile(tcleAnexo.Id));
            Assert.IsType<ForbidResult>(await multiCtrl.GetFile(rxAnexo.Id));

            // Após inativação do paciente, o fallback administrativo também é bloqueado
            patient.IsActive = false;
            await db.SaveChangesAsync();
            Assert.IsType<ForbidResult>(await multiCtrl.GetByPaciente(patient.Id));
            Assert.IsType<ForbidResult>(await multiCtrl.GetFile(tcleAnexo.Id));
        }
        finally
        {
            if (Directory.Exists(tempRoot)) Directory.Delete(tempRoot, recursive: true);
        }
    }

    [Fact]
    public async Task Student_LinkedCanEditFullProntuarioDocuments_UnlinkedStudentRemainsBlocked()
    {
        var tempRoot = Path.Combine(Path.GetTempPath(), $"sigodonto_student_full_pront_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempRoot);
        try
        {
            using var db = TestHelpers.CreateInMemoryDb();
            var cfg = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?> { ["Storage:LocalPath"] = tempRoot })
                .Build();
            var storage = new LocalStorageService(cfg);

            var clinic = Clinic.CreateBasic("Clínica Integrada I", "Clínica Geral", 8, 8, 18, "Bloco A");
            var destClinic = Clinic.CreateBasic("Clínica de Endodontia", "Endodontia", 6, 8, 18, "Bloco B");
            var patient = NewPatient("Paciente Prontuário Aluno", "52998224725");
            var linkedStudent = NewUser("Aluno Vinculado", "aluno.vinculado@ufma.br", UserRole.Student);
            var unlinkedStudent = NewUser("Aluno Nao Vinculado", "aluno.outro@ufma.br", UserRole.Student);
            var prof = NewUser("Professor Supervisor", "prof.supervisor@ufma.br", UserRole.Professor);

            db.Clinics.AddRange(clinic, destClinic);
            db.Patients.Add(patient);
            db.Users.AddRange(linkedStudent, unlinkedStudent, prof);
            db.Appointments.Add(Appointment.Create(
                patient.Id, prof.Id, DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2), clinic.Id,
                studentId: linkedStudent.Id, professorId: prof.Id));
            await db.SaveChangesAsync();

            var prontRepo = new ProntuarioRepository(db);
            var clinicRepo = new ClinicRepository(db);
            var apptRepo = new AppointmentRepository(db);
            var userRepo = new UserRepository(db);
            var patientRepo = new PatientRepository(db);
            var planRepo = new TreatmentPlanRepository(db);
            var anexoRepo = new AnexoRepository(db);
            var waitRepo = new WaitListRepository(db);

            // 1) Verifica atributos [Authorize] nos endpoints de documentos/anexos/encaminhamento
            void AssertAuthorizeRoles(Type controllerType, string methodName, string[] expectedRoles, string[] excludedRoles)
            {
                var method = controllerType.GetMethod(methodName);
                Assert.NotNull(method);
                var attr = Assert.Single(method!.GetCustomAttributes(typeof(Microsoft.AspNetCore.Authorization.AuthorizeAttribute), false)
                    .Cast<Microsoft.AspNetCore.Authorization.AuthorizeAttribute>());
                var roles = (attr.Roles ?? string.Empty).Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
                foreach (var role in expectedRoles) Assert.Contains(role, roles);
                foreach (var role in excludedRoles) Assert.DoesNotContain(role, roles);
            }

            AssertAuthorizeRoles(typeof(DocumentosController), nameof(DocumentosController.CreatePrescription),
                new[] { "Admin", "Coordinator", "Professor", "Student" }, new[] { "Receptionist", "Secretary" });
            AssertAuthorizeRoles(typeof(DocumentosController), nameof(DocumentosController.CreateCertificate),
                new[] { "Admin", "Coordinator", "Professor", "Student" }, new[] { "Receptionist", "Secretary" });
            AssertAuthorizeRoles(typeof(AnexosController), nameof(AnexosController.Upload),
                new[] { "Admin", "Coordinator", "Professor", "Student", "Receptionist", "Secretary" }, Array.Empty<string>());
            AssertAuthorizeRoles(typeof(AnexosController), nameof(AnexosController.Delete),
                new[] { "Admin", "Coordinator", "Professor", "Student" }, new[] { "Receptionist", "Secretary" });
            AssertAuthorizeRoles(typeof(WaitListController), nameof(WaitListController.Create),
                new[] { "Admin", "Coordinator", "Professor", "Student", "Receptionist", "Secretary" }, Array.Empty<string>());

            // 2) DocumentosController (Receitas e Atestados)
            var docsCtrl = new DocumentosController(
                prontRepo, clinicRepo, NullLogger<DocumentosController>.Instance,
                apptRepo, userRepo, patientRepo, planRepo);

            var rxReq = new CreatePrescriptionRequest(
                patient.Id, clinic.Id, "Uso conforme orientação.",
                new List<PrescriptionItemDto> { new("Dipirona 500mg", "1 comp 6/6h", "Se dor") });
            var certReq = new CreateCertificateRequest(
                patient.Id, clinic.Id, "Atesto atendimento odontológico.", 1, "K04.0");

            docsCtrl.WithUser("Student", unlinkedStudent.Id);
            Assert.IsType<ForbidResult>(await docsCtrl.CreatePrescription(rxReq));
            Assert.IsType<ForbidResult>(await docsCtrl.CreateCertificate(certReq));

            docsCtrl.WithUser("Student", linkedStudent.Id);
            Assert.IsType<CreatedAtActionResult>(await docsCtrl.CreatePrescription(rxReq));
            Assert.IsType<CreatedAtActionResult>(await docsCtrl.CreateCertificate(certReq));

            // 3) AnexosController (Upload clínico + DICOM + exclusão)
            var anexosCtrl = new AnexosController(
                storage, anexoRepo, cfg, NullLogger<AnexosController>.Instance,
                apptRepo, userRepo, prontRepo, planRepo, patientRepository: patientRepo);

            var dcmBytes = new byte[140];
            dcmBytes[128] = (byte)'D'; dcmBytes[129] = (byte)'I'; dcmBytes[130] = (byte)'C'; dcmBytes[131] = (byte)'M';
            await using var dcmStream1 = new MemoryStream(dcmBytes);
            var dcmFileUnlinked = new FormFile(dcmStream1, 0, dcmStream1.Length, "file", "rx_unlinked.dcm")
            {
                Headers = new HeaderDictionary(),
                ContentType = "application/dicom"
            };
            anexosCtrl.WithUser("Student", unlinkedStudent.Id);
            Assert.IsType<ForbidResult>(await anexosCtrl.Upload(patient.Id, dcmFileUnlinked, "Radiografia"));

            await using var dcmStream2 = new MemoryStream(dcmBytes);
            var dcmFileLinked = new FormFile(dcmStream2, 0, dcmStream2.Length, "file", "rx_linked.dcm")
            {
                Headers = new HeaderDictionary(),
                ContentType = "application/dicom"
            };
            anexosCtrl.WithUser("Student", linkedStudent.Id);
            var dcmCreated = Assert.IsType<CreatedAtActionResult>(await anexosCtrl.Upload(patient.Id, dcmFileLinked, "Radiografia"));
            var uploadedDcm = Assert.IsType<Anexo>(dcmCreated.Value);

            await using var jpgStream = new MemoryStream(new byte[] { 0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10 });
            var jpgFile = new FormFile(jpgStream, 0, jpgStream.Length, "file", "foto_clinica.jpg")
            {
                Headers = new HeaderDictionary(),
                ContentType = "image/jpeg"
            };
            var jpgCreated = Assert.IsType<CreatedAtActionResult>(await anexosCtrl.Upload(patient.Id, jpgFile, "Foto"));
            Assert.IsType<Anexo>(jpgCreated.Value);

            // Aluno não vinculado não pode excluir anexo do paciente; aluno vinculado pode
            anexosCtrl.WithUser("Student", unlinkedStudent.Id);
            Assert.IsType<ForbidResult>(await anexosCtrl.Delete(uploadedDcm.Id));

            anexosCtrl.WithUser("Student", linkedStudent.Id);
            Assert.IsType<NoContentResult>(await anexosCtrl.Delete(uploadedDcm.Id));

            // 4) ProntuarioController (TCLE e Encaminhamentos)
            var prontCtrl = new ProntuarioController(
                prontRepo, planRepo, anexoRepo, apptRepo, null!,
                userRepository: userRepo,
                logger: NullLogger<ProntuarioController>.Instance,
                patientRepository: patientRepo);

            var tcleJson = JsonDocument.Parse("{\"accepted\":true,\"termText\":\"Termo assinado\"}").RootElement.Clone();
            var refJson = JsonDocument.Parse("{\"registros\":[{\"destino\":\"Clínica de Endodontia\"}]}").RootElement.Clone();

            prontCtrl.WithUser("Student", unlinkedStudent.Id);
            Assert.IsType<ForbidResult>(await prontCtrl.SaveClinicalSheet(patient.Id, "tcle", tcleJson));
            Assert.IsType<ForbidResult>(await prontCtrl.SaveClinicalSheet(patient.Id, "encaminhamentos", refJson));

            prontCtrl.WithUser("Student", linkedStudent.Id);
            Assert.IsType<OkObjectResult>(await prontCtrl.SaveClinicalSheet(patient.Id, "tcle", tcleJson));
            Assert.IsType<OkObjectResult>(await prontCtrl.SaveClinicalSheet(patient.Id, "encaminhamentos", refJson));

            // 5) WaitListController (Encaminhamento para fila de espera da clínica destino)
            var waitCtrl = new WaitListController(
                waitRepo, patientRepo, clinicRepo, NullLogger<WaitListController>.Instance,
                appointmentRepository: apptRepo,
                prontuarioRepository: prontRepo,
                treatmentPlanRepository: planRepo);

            var waitReq = new CreateWaitListRequest(
                patient.Id, destClinic.Id, "Endodontics", "Normal", "Encaminhamento de Clínica Integrada I");

            waitCtrl.WithUser("Student", unlinkedStudent.Id);
            Assert.IsType<ForbidResult>(await waitCtrl.Create(waitReq));

            waitCtrl.WithUser("Student", linkedStudent.Id);
            Assert.IsType<CreatedAtActionResult>(await waitCtrl.Create(waitReq));
        }
        finally
        {
            if (Directory.Exists(tempRoot)) Directory.Delete(tempRoot, recursive: true);
        }
    }

    private sealed class StubHubCallerContext : Microsoft.AspNetCore.SignalR.HubCallerContext
    {
        private readonly CancellationTokenSource _cts = new();
        private readonly Dictionary<object, object?> _items = new();
        private readonly Microsoft.AspNetCore.Http.Features.IFeatureCollection _features =
            new Microsoft.AspNetCore.Http.Features.FeatureCollection();

        public StubHubCallerContext(string connectionId, System.Security.Claims.ClaimsPrincipal user)
        {
            ConnectionId = connectionId;
            User = user;
        }

        public bool Aborted { get; private set; }
        public override string ConnectionId { get; }
        public override string? UserIdentifier => User?.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier)?.Value;
        public override System.Security.Claims.ClaimsPrincipal? User { get; }
        public override IDictionary<object, object?> Items => _items;
        public override Microsoft.AspNetCore.Http.Features.IFeatureCollection Features => _features;
        public override CancellationToken ConnectionAborted => _cts.Token;
        public override void Abort()
        {
            Aborted = true;
            if (!_cts.IsCancellationRequested) _cts.Cancel();
        }
    }

    private sealed class StubGroupManager : Microsoft.AspNetCore.SignalR.IGroupManager
    {
        public Task AddToGroupAsync(string connectionId, string groupName, CancellationToken cancellationToken = default) =>
            Task.CompletedTask;
        public Task RemoveFromGroupAsync(string connectionId, string groupName, CancellationToken cancellationToken = default) =>
            Task.CompletedTask;
    }

    private sealed class StubAuthService : Microsoft.AspNetCore.Authentication.IAuthenticationService
    {
        public Task<Microsoft.AspNetCore.Authentication.AuthenticateResult> AuthenticateAsync(HttpContext context, string? scheme) =>
            Task.FromResult(Microsoft.AspNetCore.Authentication.AuthenticateResult.NoResult());
        public Task ChallengeAsync(HttpContext context, string? scheme, Microsoft.AspNetCore.Authentication.AuthenticationProperties? properties)
        {
            context.Response.StatusCode = StatusCodes.Status401Unauthorized;
            return Task.CompletedTask;
        }
        public Task ForbidAsync(HttpContext context, string? scheme, Microsoft.AspNetCore.Authentication.AuthenticationProperties? properties)
        {
            context.Response.StatusCode = StatusCodes.Status403Forbidden;
            return Task.CompletedTask;
        }
        public Task SignInAsync(HttpContext context, string? scheme, System.Security.Claims.ClaimsPrincipal principal, Microsoft.AspNetCore.Authentication.AuthenticationProperties? properties) =>
            Task.CompletedTask;
        public Task SignOutAsync(HttpContext context, string? scheme, Microsoft.AspNetCore.Authentication.AuthenticationProperties? properties) =>
            Task.CompletedTask;
    }
}
