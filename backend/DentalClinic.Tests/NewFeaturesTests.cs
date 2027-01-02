using System.Net;
using System.Security.Claims;
using System.Text;
using System.Text.Json;
using DentalClinic.Api.Controllers;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Api.Middlewares;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Application.Services;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using DentalClinic.Infrastructure.Persistence;
using DentalClinic.Infrastructure.Persistence.Repositories;
using DentalClinic.Infrastructure.Storage;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace DentalClinic.Tests;

public class NewFeaturesTests
{
    private sealed class StubTokenService : ITokenService
    {
        public string GenerateAccessToken(User user, Guid? sessionId = null) =>
            $"jwt-{user.Id:N}-{sessionId?.ToString("N") ?? "none"}";
        public string GenerateRefreshToken() => $"ref-{Guid.NewGuid():N}";
        public ClaimsPrincipal GetPrincipalFromExpiredToken(string token) => new(new ClaimsIdentity());
    }

    private sealed class CapturingHttpMessageHandler : HttpMessageHandler
    {
        public List<HttpRequestMessage> Requests { get; } = new();
        private readonly Func<HttpRequestMessage, HttpResponseMessage> _responder;

        public CapturingHttpMessageHandler(Func<HttpRequestMessage, HttpResponseMessage> responder)
        {
            _responder = responder;
        }

        protected override Task<HttpResponseMessage> SendAsync(HttpRequestMessage request, CancellationToken cancellationToken)
        {
            Requests.Add(request);
            return Task.FromResult(_responder(request));
        }
    }

    // ==================== 1. ALTERAÇÃO E REDEFINIÇÃO SEGURA DE SENHA ====================

    [Fact]
    public async Task AuthService_ChangePassword_RevokesOldSessions_ClearsFlag_AndIssuesNewTokens()
    {
        var userRepo = new InMemoryUserRepo();
        var sessionRepo = new TrackingUserSessionRepo();
        var hasher = new StubHasher();
        var user = User.Create("Aluno Teste", "aluno.pass@ufma.br", "", null, null, null, UserRole.Student);
        user.RequirePasswordChange(hasher.HashPassword("TempPass@123"));
        await userRepo.AddAsync(user);

        var oldSession = UserSession.Create(user.Id, "old-refresh-token", 7, "127.0.0.1");
        await sessionRepo.AddAsync(oldSession);

        var authService = new AuthService(
            userRepo,
            sessionRepo,
            new StubTokenService(),
            hasher,
            NullLogger<AuthService>.Instance);

        // Senha atual incorreta falha
        var wrongCurrent = await authService.ChangePasswordAsync(user.Id, "WrongPass", "NovaSenhaSegura!2026", "127.0.0.1");
        Assert.False(wrongCurrent.Success);

        // Nova senha igual à atual falha
        var samePass = await authService.ChangePasswordAsync(user.Id, "TempPass@123", "TempPass@123", "127.0.0.1");
        Assert.False(samePass.Success);

        // Nova senha muito curta falha
        var shortPass = await authService.ChangePasswordAsync(user.Id, "TempPass@123", "1234567", "127.0.0.1");
        Assert.False(shortPass.Success);

        // Alteração válida revoga sessões antigas, limpa MustChangePassword e retorna novos tokens
        var ok = await authService.ChangePasswordAsync(user.Id, "TempPass@123", "NovaSenhaSegura!2026", "127.0.0.1");
        Assert.True(ok.Success);
        Assert.NotNull(ok.Data);
        Assert.False(ok.Data!.User.MustChangePassword);
        Assert.False(user.MustChangePassword);
        Assert.Contains(user.Id, sessionRepo.RevokedUserIds);
        Assert.True(oldSession.IsRevoked);
        Assert.True(hasher.VerifyPassword("NovaSenhaSegura!2026", user.PasswordHash));
    }

    [Fact]
    public async Task UsersController_ResetPassword_GeneratesTemporaryPassword_EnforcesRbacAndRevokesSessions()
    {
        var userRepo = new InMemoryUserRepo();
        var sessionRepo = new TrackingUserSessionRepo();
        var hasher = new StubHasher();

        var admin = User.Create("Admin", "admin@ufma.br", "", null, null, null, UserRole.Admin);
        var coord = User.Create("Coordenador", "coord@ufma.br", "", null, null, null, UserRole.Coordinator);
        var student = User.Create("Aluno Alvo", "alvo@ufma.br", "", null, null, null, UserRole.Student);
        student.SetPasswordHash(hasher.HashPassword("SenhaOriginal123"));
        await userRepo.AddAsync(admin);
        await userRepo.AddAsync(coord);
        await userRepo.AddAsync(student);

        var controller = new UsersController(
            userRepo,
            hasher,
            NullLogger<UsersController>.Instance,
            sessionRepo);

        // Coordenador NÃO pode redefinir senha de Administrador
        controller.WithUser("Coordinator", coord.Id, coord.Name);
        var forbidResult = await controller.ResetPassword(admin.Id);
        Assert.IsType<ForbidResult>(forbidResult);

        // Auto-reset bloqueado
        var selfResult = await controller.ResetPassword(coord.Id);
        Assert.IsType<BadRequestObjectResult>(selfResult);

        // Coordenador pode redefinir senha de Aluno
        var okResult = await controller.ResetPassword(student.Id);
        var okObj = Assert.IsType<OkObjectResult>(okResult);
        var json = JsonSerializer.Serialize(okObj.Value);
        using var doc = JsonDocument.Parse(json);
        var tempPassword = doc.RootElement.GetProperty("temporaryPassword").GetString();

        Assert.False(string.IsNullOrWhiteSpace(tempPassword));
        Assert.True(tempPassword!.Length >= 12);
        Assert.True(student.MustChangePassword);
        Assert.True(hasher.VerifyPassword(tempPassword, student.PasswordHash));
        Assert.Contains(student.Id, sessionRepo.RevokedUserIds);
    }

    [Fact]
    public async Task UsersController_Delete_EnforcesRbac_LastAdminGuard_ClinicalReferenceCheck_AndDeletesCleanUser()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var userRepo = new UserRepository(db);
        var sessionRepo = new TrackingUserSessionRepo();
        var hasher = new StubHasher();

        var admin = User.Create("Admin Único", "admin.del@ufma.br", "", null, null, null, UserRole.Admin);
        var coord = User.Create("Coordenador", "coord.del@ufma.br", "", null, null, null, UserRole.Coordinator);
        var studentClean = User.Create("Aluno Novo", "novo.del@ufma.br", "", null, null, null, UserRole.Student);
        var studentWithHistory = User.Create("Aluno Com Histórico", "hist.del@ufma.br", "", null, null, null, UserRole.Student);
        var clinic = Clinic.CreateBasic("Clínica I", "Geral", 4, 8, 18);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Histórico",
            CPF = "52998224725",
            BirthDate = new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };

        db.Users.AddRange(admin, coord, studentClean, studentWithHistory);
        db.Clinics.Add(clinic);
        db.Patients.Add(patient);
        db.Appointments.Add(Appointment.Create(
            patient.Id,
            admin.Id,
            DateTime.UtcNow.AddDays(1),
            DateTime.UtcNow.AddDays(1).AddHours(1),
            clinic.Id,
            "Consulta",
            null,
            studentWithHistory.Id,
            studentWithHistory.Name));
        await db.SaveChangesAsync();

        var controller = new UsersController(
            userRepo,
            hasher,
            NullLogger<UsersController>.Instance,
            sessionRepo);

        // Coordenador NÃO pode excluir Admin
        controller.WithUser("Coordinator", coord.Id, coord.Name);
        Assert.IsType<ForbidResult>(await controller.Delete(admin.Id));

        // Auto-exclusão bloqueada
        Assert.IsType<BadRequestObjectResult>(await controller.Delete(coord.Id));

        // Usuário com histórico clínico retorna 409 Conflict
        controller.WithUser("Admin", admin.Id, admin.Name);
        Assert.IsType<ConflictObjectResult>(await controller.Delete(studentWithHistory.Id));
        Assert.NotNull(await userRepo.GetByIdAsync(studentWithHistory.Id));

        // Usuário sem vínculos clínicos é excluído com sucesso (204 NoContent) e sessões revogadas
        Assert.IsType<NoContentResult>(await controller.Delete(studentClean.Id));
        Assert.Null(await userRepo.GetByIdAsync(studentClean.Id));
        Assert.Contains(studentClean.Id, sessionRepo.RevokedUserIds);

        // Único Admin ativo não pode ser excluído por outro Admin simulado
        var fakeOtherAdminId = Guid.NewGuid();
        controller.WithUser("Admin", fakeOtherAdminId, "Outro Admin");
        Assert.IsType<BadRequestObjectResult>(await controller.Delete(admin.Id));
    }

    [Fact]
    public async Task PasswordChangeEnforcementMiddleware_BlocksClinicalRoutes_AllowsExemptRoutes()
    {
        var userRepo = new InMemoryUserRepo();
        var user = User.Create("Aluno Temporário", "temp@ufma.br", "", null, null, null, UserRole.Student);
        user.RequirePasswordChange("hashed:temp");
        await userRepo.AddAsync(user);

        var services = new ServiceCollection();
        services.AddSingleton<IUserRepository>(userRepo);
        using var provider = services.BuildServiceProvider();

        var nextCalled = false;
        var middleware = new PasswordChangeEnforcementMiddleware(_ =>
        {
            nextCalled = true;
            return Task.CompletedTask;
        });

        HttpContext BuildContext(string path)
        {
            var ctx = new DefaultHttpContext
            {
                RequestServices = provider
            };
            ctx.Request.Path = path;
            ctx.Response.Body = new MemoryStream();
            ctx.User = new ClaimsPrincipal(new ClaimsIdentity(new[]
            {
                new Claim(ClaimTypes.NameIdentifier, user.Id.ToString()),
                new Claim(ClaimTypes.Role, "Student"),
            }, "TestAuth"));
            return ctx;
        }

        // Rota protegida bloqueada com HTTP 403 PASSWORD_CHANGE_REQUIRED
        var blockedCtx = BuildContext("/api/patients");
        await middleware.InvokeAsync(blockedCtx);
        Assert.False(nextCalled);
        Assert.Equal(StatusCodes.Status403Forbidden, blockedCtx.Response.StatusCode);
        blockedCtx.Response.Body.Position = 0;
        var bodyText = await new StreamReader(blockedCtx.Response.Body).ReadToEndAsync();
        Assert.Contains("PASSWORD_CHANGE_REQUIRED", bodyText);

        // Rota isenta (/api/auth/change-password) liberada
        nextCalled = false;
        var allowedCtx = BuildContext("/api/auth/change-password");
        await middleware.InvokeAsync(allowedCtx);
        Assert.True(nextCalled);

        // Após completar troca de senha, /api/patients é liberada
        user.CompletePasswordChange("hashed:newpass");
        nextCalled = false;
        var unlockedCtx = BuildContext("/api/patients");
        await middleware.InvokeAsync(unlockedCtx);
        Assert.True(nextCalled);
    }

    // ==================== 2 & 3. SEMESTRES, DUPLAS, ACESSO HORIZONTAL E METAS ====================

    [Fact]
    public async Task AcademicPairs_GrantHorizontalPartnerAccess_AndResolveCanonicalPairName()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinic = Clinic.CreateBasic("Dentística", "Restauradora", 6, 8, 18);
        var studentA = User.Create("Ana Silva", "ana@ufma.br", "", null, null, null, UserRole.Student);
        var studentB = User.Create("Bruno Costa", "bruno@ufma.br", "", null, null, null, UserRole.Student);
        var studentC = User.Create("Carlos Outro", "carlos@ufma.br", "", null, null, null, UserRole.Student);
        var doctor = User.Create("Prof. Marcos", "marcos@ufma.br", "", null, null, null, UserRole.Professor);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente da Dupla",
            CPF = "52998224725",
            BirthDate = new DateTime(1992, 3, 10, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };

        db.Clinics.Add(clinic);
        db.Users.AddRange(studentA, studentB, studentC, doctor);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var semester = AcademicSemester.Create("2026.2", DateTime.UtcNow.AddDays(-30), DateTime.UtcNow.AddDays(120), isActive: true);
        await academicRepo.AddSemesterAsync(semester);

        var pair = StudentPair.Create(semester.Id, clinic.Id, "Turma A", studentA.Id, studentB.Id, "Ana Silva / Bruno Costa");
        await academicRepo.AddPairAsync(pair);

        // Apenas Student A possui agendamento com o paciente
        var appt = Appointment.Create(
            patient.Id,
            doctor.Id,
            DateTime.UtcNow.AddHours(-1),
            DateTime.UtcNow.AddHours(1),
            clinic.Id,
            "Restauração",
            null,
            studentA.Id,
            studentA.Name);
        var apptRepo = new InMemoryAppointmentRepo(appt);

        ClaimsPrincipal PrincipalFor(User u) => new(new ClaimsIdentity(new[]
        {
            new Claim(ClaimTypes.NameIdentifier, u.Id.ToString()),
            new Claim(ClaimTypes.Role, "Student"),
            new Claim(ClaimTypes.Name, u.Name)
        }, "TestAuth"));

        // Student B (parceiro formal na dupla) ganha acesso horizontal ao paciente de Student A
        var partnerCanAccess = await PatientAccessGuard.CanAccessPatientClinicallyAsync(
            PrincipalFor(studentB),
            patient.Id,
            apptRepo,
            null,
            null,
            null,
            academicRepo);
        Assert.True(partnerCanAccess);

        // Student C (fora da dupla) continua bloqueado
        var outsiderCanAccess = await PatientAccessGuard.CanAccessPatientClinicallyAsync(
            PrincipalFor(studentC),
            patient.Id,
            apptRepo,
            null,
            null,
            null,
            academicRepo);
        Assert.False(outsiderCanAccess);

        // ResponsiblePairResolver normaliza qualquer variação de grafia para o nome canônico da dupla
        var httpContext = new DefaultHttpContext();
        httpContext.Request.Headers["X-Responsible-Pair"] = "ana e bruno (grafia livre)";
        var resolvedName = await ResponsiblePairResolver.ResolveForWriteAsync(
            patient.Id,
            studentB.Id,
            null,
            httpContext.Request,
            apptRepo,
            new UserRepository(db),
            academicRepo,
            clinic.Id);
        Assert.Equal("Ana Silva / Bruno Costa", resolvedName);
    }

    [Fact]
    public async Task AcademicController_GoalsProgress_CountsOnlyCompletedItemsWithProfessorSignedEvolution()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinicRepo = new ClinicRepository(db);
        var userRepo = new UserRepository(db);
        var planRepo = new TreatmentPlanRepository(db);
        var prontuarioRepo = new ProntuarioRepository(db);
        var apptRepo = new InMemoryAppointmentRepo();

        var clinic = Clinic.CreateBasic("Clínica Endodontia", "Endo", 6, 8, 18);
        var studentA = User.Create("Helena Rocha", "helena@ufma.br", "", null, null, null, UserRole.Student);
        var studentB = User.Create("Igor Mendes", "igor@ufma.br", "", null, null, null, UserRole.Student);
        var prof = User.Create("Prof. Claudia", "claudia@ufma.br", "", null, null, null, UserRole.Professor);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Meta",
            CPF = "11144477735",
            BirthDate = new DateTime(1988, 7, 15, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.Add(clinic);
        db.Users.AddRange(studentA, studentB, prof);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var semester = AcademicSemester.Create("2026.2", DateTime.UtcNow.AddDays(-20), DateTime.UtcNow.AddDays(90), isActive: true);
        await academicRepo.AddSemesterAsync(semester);
        var pair = StudentPair.Create(semester.Id, clinic.Id, "Turma B", studentA.Id, studentB.Id, "Helena Rocha / Igor Mendes");
        await academicRepo.AddPairAsync(pair);
        var goal = AcademicGoal.Create(semester.Id, clinic.Id, "Endodontia", 2, "Mínimo 2 tratamentos endodônticos");
        await academicRepo.AddGoalAsync(goal);

        // Plano com itens:
        // - item1: Completed + evolução ASSINADA -> DEVE CONTAR
        // - item2 (patient2): Completed + evolução NÃO assinada -> NÃO deve contar
        // - item3: Planned (pendente) -> NÃO deve contar
        var plan1 = TreatmentPlan.Create(patient.Id, studentA.Id, "Plano Endo 1", pair.DisplayName);
        var item1 = TreatmentItem.Create(plan1.Id, Guid.NewGuid(), "Endodontia Molar", 0m, 16, null);
        item1.UpdateStatus(TreatmentItemStatus.Completed);
        var item3 = TreatmentItem.Create(plan1.Id, Guid.NewGuid(), "Endodontia Pré-molar", 0m, 14, null);
        plan1.Items.Add(item1);
        plan1.Items.Add(item3);
        db.TreatmentPlans.Add(plan1);

        var patient2 = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Sem Assinatura",
            CPF = "98765432100",
            BirthDate = new DateTime(1995, 2, 20, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Patients.Add(patient2);
        var plan2 = TreatmentPlan.Create(patient2.Id, studentB.Id, "Plano Endo 2", pair.DisplayName);
        var item2 = TreatmentItem.Create(plan2.Id, Guid.NewGuid(), "Endodontia Incisivo", 0m, 11, null);
        item2.UpdateStatus(TreatmentItemStatus.Completed);
        plan2.Items.Add(item2);
        db.TreatmentPlans.Add(plan2);

        // Evolução ASSINADA para patient1
        var signedEvo = Evolution.Create(patient.Id, studentA.Id, prof.Id, clinic.Id, $"Obturação concluída [item:{item1.Id}]", pair.DisplayName);
        signedEvo.Sign(prof.Id);
        db.Evolutions.Add(signedEvo);

        // Evolução NÃO assinada para patient2
        var unsignedEvo = Evolution.Create(patient2.Id, studentB.Id, prof.Id, clinic.Id, $"Aguardando assinatura [item:{item2.Id}]", pair.DisplayName);
        db.Evolutions.Add(unsignedEvo);
        await db.SaveChangesAsync();

        var controller = new AcademicController(
            academicRepo,
            clinicRepo,
            userRepo,
            planRepo,
            prontuarioRepo,
            apptRepo,
            NullLogger<AcademicController>.Instance).WithUser("Coordinator");

        var result = await controller.GetGoalsProgress(semester.Id, clinic.Id);
        var ok = Assert.IsType<OkObjectResult>(result);
        var json = JsonSerializer.Serialize(ok.Value);
        using var doc = JsonDocument.Parse(json);
        var pairProgress = doc.RootElement.GetProperty("pairProgress")[0];
        var itemProgress = pairProgress.GetProperty("items")[0];

        Assert.Equal(1, itemProgress.GetProperty("completedCount").GetInt32());
        Assert.Equal(2, itemProgress.GetProperty("requiredCount").GetInt32());
        Assert.Equal(50.0, itemProgress.GetProperty("percent").GetDouble());
        Assert.False(itemProgress.GetProperty("isMet").GetBoolean());
    }

    // ==================== 4. FILA DE ESPERA INTELIGENTE & LEMBRETE ====================

    [Fact]
    public async Task WaitListController_GetSuggestions_RanksByProcedureCompatibility_Priority_AndWaitTime()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Integrada", "Geral", 6, 8, 18);
        var pNormalOld = new Patient { Id = Guid.NewGuid(), FullName = "Antigo Normal", CPF = "11111111111", BirthDate = DateTime.UtcNow.AddYears(-30), IsActive = true };
        var pUrgent = new Patient { Id = Guid.NewGuid(), FullName = "Urgente Dor", CPF = "22222222222", BirthDate = DateTime.UtcNow.AddYears(-40), IsActive = true };
        var pCompatible = new Patient { Id = Guid.NewGuid(), FullName = "Compatível Endo", CPF = "33333333333", BirthDate = DateTime.UtcNow.AddYears(-25), IsActive = true };
        db.Clinics.Add(clinic);
        db.Patients.AddRange(pNormalOld, pUrgent, pCompatible);
        await db.SaveChangesAsync();

        var eOld = WaitListEntry.Create(pNormalOld.Id, clinic.Id, Specialty.IntegratedClinic, "Normal", "Limpeza");
        var eUrgent = WaitListEntry.Create(pUrgent.Id, clinic.Id, Specialty.IntegratedClinic, "Urgente", "Dor aguda");
        var eCompat = WaitListEntry.Create(pCompatible.Id, clinic.Id, Specialty.Endodontics, "Normal", "Tratamento Endodontia canal");
        db.WaitListEntries.AddRange(eOld, eUrgent, eCompat);
        await db.SaveChangesAsync();

        var controller = new WaitListController(
            new WaitListRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<WaitListController>.Instance).WithUser("Receptionist");

        var res = await controller.GetSuggestions(clinic.Id, procedure: "Endodontia", limit: 5);
        var ok = Assert.IsType<OkObjectResult>(res);
        var json = JsonSerializer.Serialize(ok.Value);
        using var doc = JsonDocument.Parse(json);
        var list = doc.RootElement;

        Assert.Equal(3, list.GetArrayLength());
        Assert.Equal("Compatível Endo", list[0].GetProperty("patientName").GetString());
        Assert.Equal("Urgente Dor", list[1].GetProperty("patientName").GetString());
        Assert.Equal("Antigo Normal", list[2].GetProperty("patientName").GetString());
    }

    [Fact]
    public async Task AppointmentsController_SendReminder_ReturnsFormattedMessage_AndRejectsCancelled()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica I", "Geral", 4, 8, 18);
        var doctor = User.Create("Prof. Ana", "ana.doc@ufma.br", "", null, null, null, UserRole.Professor);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Maria Lembrada",
            CPF = "52998224725",
            Phone = "98999990000",
            BirthDate = new DateTime(1990, 5, 1, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.Add(clinic);
        db.Users.Add(doctor);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var appt = Appointment.Create(patient.Id, doctor.Id, DateTime.UtcNow.AddDays(1), DateTime.UtcNow.AddDays(1).AddHours(1), clinic.Id, "Avaliação");
        var apptRepo = new InMemoryAppointmentRepo(appt);

        var controller = new AppointmentsController(
            apptRepo,
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            null!).WithUser("Receptionist");

        var okRes = await controller.SendReminder(appt.Id);
        var okObj = Assert.IsType<OkObjectResult>(okRes);
        var json = JsonSerializer.Serialize(okObj.Value);
        using var doc = JsonDocument.Parse(json);
        Assert.Equal("98999990000", doc.RootElement.GetProperty("patientPhone").GetString());
        Assert.Contains("Maria Lembrada", doc.RootElement.GetProperty("reminderMessage").GetString());

        // Cancelado não deve gerar lembrete
        appt.UpdateStatus(AppointmentStatus.Cancelled);
        var badRes = await controller.SendReminder(appt.Id);
        Assert.IsType<BadRequestObjectResult>(badRes);
    }

    // ==================== 6. HEALTH CHECKS & OBSERVABILIDADE ====================

    [Fact]
    public async Task HealthChecks_AndRequestCorrelationMiddleware_WorkEndToEnd()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var dbCheck = new DatabaseHealthCheck(db);
        var dbHealth = await dbCheck.CheckHealthAsync(new HealthCheckContext());
        Assert.Equal(HealthStatus.Healthy, dbHealth.Status);

        var tempDir = Path.Combine(Path.GetTempPath(), $"sigodonto_hc_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        try
        {
            var cfg = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?> { ["Storage:LocalPath"] = tempDir })
                .Build();
            var localStorage = new LocalStorageService(cfg);
            var storageCheck = new StorageHealthCheck(localStorage);
            var storageHealth = await storageCheck.CheckHealthAsync(new HealthCheckContext());
            Assert.Equal(HealthStatus.Healthy, storageHealth.Status);
        }
        finally
        {
            Directory.Delete(tempDir, recursive: true);
        }

        // InMemoryRateLimitStore (single-instance) retorna Healthy no RedisHealthCheck
        var redisCheck = new RedisHealthCheck(new InMemoryRateLimitStore());
        var redisHealth = await redisCheck.CheckHealthAsync(new HealthCheckContext());
        Assert.Equal(HealthStatus.Healthy, redisHealth.Status);

        // RequestCorrelationMiddleware preserva X-Request-Id válido e ecoa na resposta
        var mw = new RequestCorrelationMiddleware(
            _ => Task.CompletedTask,
            NullLogger<RequestCorrelationMiddleware>.Instance);
        var ctx = new DefaultHttpContext();
        ctx.Request.Headers["X-Request-Id"] = "req-corr-12345";
        await mw.InvokeAsync(ctx);
        Assert.Equal("req-corr-12345", ctx.TraceIdentifier);
        Assert.Equal("req-corr-12345", ctx.Response.Headers["X-Request-Id"].ToString());
    }

    // ==================== 7. STORAGE S3/MINIO (AWS SIGV4) ====================

    [Fact]
    public async Task S3CompatibleStorageService_SignsRequestsWithSigV4_AndSupportsCrudAndHealthCheck()
    {
        var payloadBytes = Encoding.UTF8.GetBytes("conteudo-exame-clinico");
        var handler = new CapturingHttpMessageHandler(req =>
        {
            if (req.Method == HttpMethod.Get)
            {
                return new HttpResponseMessage(HttpStatusCode.OK)
                {
                    Content = new ByteArrayContent(payloadBytes)
                };
            }
            return new HttpResponseMessage(HttpStatusCode.OK);
        });

        var cfg = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["Storage:S3:Bucket"] = "sigodonto-test",
            ["Storage:S3:Endpoint"] = "https://minio.local:9000",
            ["Storage:S3:Region"] = "us-east-1",
            ["Storage:S3:AccessKey"] = "AKIAIOSFODNN7EXAMPLE",
            ["Storage:S3:SecretKey"] = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY",
            ["Storage:S3:KeyPrefix"] = "anexos",
            ["Storage:S3:ForcePathStyle"] = "true"
        }).Build();

        using var httpClient = new HttpClient(handler);
        var service = new S3CompatibleStorageService(cfg, httpClient);

        await using var uploadStream = new MemoryStream(payloadBytes);
        var s3Uri = await service.UploadFileAsync(uploadStream, "radiografia.png", "image/png");
        Assert.StartsWith("s3://sigodonto-test/anexos/", s3Uri);
        Assert.EndsWith(".png", s3Uri);

        // Verifica cabeçalhos AWS SigV4 no PUT
        var putReq = handler.Requests.Single(r => r.Method == HttpMethod.Put);
        Assert.True(putReq.Headers.TryGetValues("Authorization", out var authValues));
        Assert.StartsWith("AWS4-HMAC-SHA256 Credential=AKIAIOSFODNN7EXAMPLE/", authValues.Single());
        Assert.True(putReq.Headers.Contains("x-amz-date"));
        Assert.True(putReq.Headers.Contains("x-amz-content-sha256"));

        // Leitura via OpenReadAsync
        await using var readStream = await service.OpenReadAsync(s3Uri);
        Assert.NotNull(readStream);
        using var ms = new MemoryStream();
        await readStream!.CopyToAsync(ms);
        Assert.Equal(payloadBytes, ms.ToArray());

        // Health check (HEAD bucket) e Delete
        Assert.True(await service.CheckHealthAsync());
        await service.DeleteFileAsync(s3Uri);
        Assert.Contains(handler.Requests, r => r.Method == HttpMethod.Head);
        Assert.Contains(handler.Requests, r => r.Method == HttpMethod.Delete);
    }

    // ==================== 8. RATE LIMITING DISTRIBUÍDO & FALLBACK ====================

    [Fact]
    public async Task RateLimitStore_EnforcesWindowAndCooldown_AndRedisFallsBackGracefullyWhenUnreachable()
    {
        var memStore = new InMemoryRateLimitStore();
        var d1 = await memStore.IncrementWindowAsync("login:ip:1", 2, TimeSpan.FromMinutes(1));
        var d2 = await memStore.IncrementWindowAsync("login:ip:1", 2, TimeSpan.FromMinutes(1));
        var d3 = await memStore.IncrementWindowAsync("login:ip:1", 2, TimeSpan.FromMinutes(1));
        var d4 = await memStore.IncrementWindowAsync("login:ip:1", 2, TimeSpan.FromMinutes(1));

        Assert.True(d1.Allowed);
        Assert.True(d2.Allowed);
        Assert.False(d3.Allowed);
        Assert.True(d3.FirstThrottleHit);
        Assert.False(d4.Allowed);
        Assert.False(d4.FirstThrottleHit);

        await memStore.ResetAsync("login:ip:1");
        var afterReset = await memStore.IncrementWindowAsync("login:ip:1", 2, TimeSpan.FromMinutes(1));
        Assert.True(afterReset.Allowed);

        // Cooldown
        var c1 = await memStore.TryConsumeCooldownAsync("forgot:a@b.com", TimeSpan.FromMinutes(5));
        var c2 = await memStore.TryConsumeCooldownAsync("forgot:a@b.com", TimeSpan.FromMinutes(5));
        Assert.True(c1.Allowed);
        Assert.False(c2.Allowed);
        Assert.True(c2.FirstThrottleHit);

        // Redis unreachable (porta fechada local) -> fallback transparente para InMemory sem lançar exceção
        var redisStore = new RedisRateLimitStore(
            "127.0.0.1:1",
            new InMemoryRateLimitStore(),
            NullLogger<RedisRateLimitStore>.Instance);
        Assert.False(await redisStore.CheckHealthAsync());
        var fallbackDecision = await redisStore.IncrementWindowAsync("stats:u1", 1, TimeSpan.FromMinutes(1));
        Assert.True(fallbackDecision.Allowed);
        var fallbackBlocked = await redisStore.IncrementWindowAsync("stats:u1", 1, TimeSpan.FromMinutes(1));
        Assert.False(fallbackBlocked.Allowed);

        // EOF no stream TCP retorna null em vez de string vazia (evita busy-loop 100% CPU no backplane)
        using var emptyStream = new MemoryStream(Array.Empty<byte>());
        var eofResult = await RedisRateLimitStore.ReadRespLineAsync(emptyStream, CancellationToken.None);
        Assert.Null(eofResult);
    }

    [Fact]
    public async Task AuditFixes_ChangePasswordRateLimit_S3ParameterizedMime_AcademicStudentRole_AndAppointmentsPairAccess()
    {
        // 1. AuthController.ChangePassword aplica rate-limit por usuário (HTTP 429 após 10 tentativas)
        var userRepo = new InMemoryUserRepo();
        var sessionRepo = new TrackingUserSessionRepo();
        var hasher = new StubHasher();
        var student = User.Create("Aluno Rate", "rate@ufma.br", "", null, null, null, UserRole.Student);
        student.SetPasswordHash(hasher.HashPassword("SenhaAtual123!"));
        await userRepo.AddAsync(student);

        var authService = new AuthService(userRepo, sessionRepo, new StubTokenService(), hasher, NullLogger<AuthService>.Instance);
        var authCtrl = new AuthController(
            authService,
            userRepo,
            NullLogger<AuthController>.Instance,
            rateLimitStore: new InMemoryRateLimitStore()).WithUser("Student", student.Id, student.Name);

        for (var i = 0; i < 10; i++)
        {
            var r = await authCtrl.ChangePassword(new ChangePasswordRequest("Errada123!", "NovaSenha123!"));
            Assert.IsType<BadRequestObjectResult>(r);
        }
        var throttled = await authCtrl.ChangePassword(new ChangePasswordRequest("Errada123!", "NovaSenha123!"));
        var statusObj = Assert.IsType<ObjectResult>(throttled);
        Assert.Equal(StatusCodes.Status429TooManyRequests, statusObj.StatusCode);

        // 2. S3CompatibleStorageService aceita Content-Type parametrizado sem lançar FormatException
        var handler = new CapturingHttpMessageHandler(_ => new HttpResponseMessage(HttpStatusCode.OK));
        var s3Cfg = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["Storage:S3:Bucket"] = "sigodonto-test",
            ["Storage:S3:Endpoint"] = "https://minio.local:9000",
            ["Storage:S3:Region"] = "us-east-1",
            ["Storage:S3:AccessKey"] = "AKIAIOSFODNN7EXAMPLE",
            ["Storage:S3:SecretKey"] = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        }).Build();
        using var http = new HttpClient(handler);
        var s3 = new S3CompatibleStorageService(s3Cfg, http);
        await using var txtStream = new MemoryStream(Encoding.UTF8.GetBytes("laudo"));
        var uploaded = await s3.UploadFileAsync(txtStream, "laudo.txt", "text/plain; charset=utf-8");
        Assert.StartsWith("s3://sigodonto-test/", uploaded);

        // 3. AcademicController.CreatePair rejeita usuários sem perfil Student (ex: Professor)
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinic = Clinic.CreateBasic("Dentística", "Desc", 4, 8, 18);
        var prof = User.Create("Prof. João", "prof.joao@ufma.br", "", null, null, null, UserRole.Professor);
        var stuA = User.Create("Aluno A", "stua@ufma.br", "", null, null, null, UserRole.Student);
        var stuB = User.Create("Aluno B", "stub@ufma.br", "", null, null, null, UserRole.Student);
        var stuC = User.Create("Aluno C", "stuc@ufma.br", "", null, null, null, UserRole.Student);
        var pat = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Agenda Dupla",
            CPF = "52998224725",
            BirthDate = new DateTime(1990, 5, 1, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.Add(clinic);
        db.Users.AddRange(prof, stuA, stuB, stuC);
        db.Patients.Add(pat);
        await db.SaveChangesAsync();

        var sem = AcademicSemester.Create("2026.2", DateTime.UtcNow.AddDays(-5), DateTime.UtcNow.AddDays(90), isActive: true);
        await academicRepo.AddSemesterAsync(sem);

        var acadCtrl = new AcademicController(
            academicRepo,
            new ClinicRepository(db),
            new UserRepository(db),
            new TreatmentPlanRepository(db),
            new ProntuarioRepository(db),
            new InMemoryAppointmentRepo(),
            NullLogger<AcademicController>.Instance).WithUser("Coordinator");

        var nonStudentRes = await acadCtrl.CreatePair(new SaveStudentPairRequest(sem.Id, clinic.Id, "Turma A", prof.Id, stuB.Id));
        Assert.IsType<BadRequestObjectResult>(nonStudentRes);

        var validPairRes = await acadCtrl.CreatePair(new SaveStudentPairRequest(sem.Id, clinic.Id, "Turma A", stuA.Id, stuB.Id));
        var createdPair = Assert.IsType<ObjectResult>(validPairRes);
        Assert.Equal(201, createdPair.StatusCode);

        // 4. AppointmentsController libera GetById e RegisterStart para parceiro ativo da dupla (stuB) e bloqueia stuC
        var appt = Appointment.Create(pat.Id, prof.Id, DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2), clinic.Id, "Restauração", null, stuA.Id, stuA.Name);
        var apptRepo = new InMemoryAppointmentRepo(appt);
        var apptCtrl = new AppointmentsController(
            apptRepo,
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            null!,
            academicRepository: academicRepo);

        apptCtrl.WithUser("Student", stuB.Id, stuB.Name);
        Assert.IsType<OkObjectResult>(await apptCtrl.GetById(appt.Id));
        Assert.IsType<NoContentResult>(await apptCtrl.RegisterStart(appt.Id));

        apptCtrl.WithUser("Student", stuC.Id, stuC.Name);
        Assert.IsType<ForbidResult>(await apptCtrl.GetById(appt.Id));
    }

    // ==================== 8. REGRESSÃO DA VARREDURA (10 PONTOS) ====================

    private sealed class CapturingDistributedBus : IDistributedRealtimeBus
    {
        public List<(string Group, string Method)> Events { get; } = new();

        public Task PublishGroupEventAsync(string groupName, string method, object payload, CancellationToken cancellationToken = default)
        {
            Events.Add((groupName, method));
            return Task.CompletedTask;
        }
    }

    [Fact]
    public async Task UsersController_GetAndGetById_RedactsMustChangePasswordForNonPrivilegedRoles()
    {
        var userRepo = new InMemoryUserRepo();
        var hasher = new StubHasher();
        var admin = User.Create("Admin", "admin.red@ufma.br", "", null, null, null, UserRole.Admin);
        var student = User.Create("Aluno Consulta", "consulta@ufma.br", "", null, null, null, UserRole.Student);
        var target = User.Create("Usuario Temp", "temp.red@ufma.br", "", null, null, null, UserRole.Professor);
        target.RequirePasswordChange(hasher.HashPassword("TempPass@999"));
        await userRepo.AddAsync(admin);
        await userRepo.AddAsync(student);
        await userRepo.AddAsync(target);

        var ctrl = new UsersController(userRepo, hasher, NullLogger<UsersController>.Instance);

        // Aluno consultando lista e GetById de terceiros NÃO vê MustChangePassword nem e-mail
        ctrl.WithUser("Student", student.Id, student.Name);
        var listOk = Assert.IsType<OkObjectResult>(await ctrl.Get());
        var listDtos = Assert.IsAssignableFrom<IEnumerable<UserDto>>(listOk.Value).ToList();
        var targetFromList = Assert.Single(listDtos, d => d.Id == target.Id);
        Assert.False(targetFromList.MustChangePassword);
        Assert.Equal(string.Empty, targetFromList.Email);

        var byIdStudentOk = Assert.IsType<OkObjectResult>(await ctrl.GetById(target.Id));
        var byIdStudentDto = Assert.IsType<UserDto>(byIdStudentOk.Value);
        Assert.False(byIdStudentDto.MustChangePassword);

        // Próprio usuário vê seu próprio MustChangePassword = true em GetById
        ctrl.WithUser("Professor", target.Id, target.Name);
        var byIdSelfOk = Assert.IsType<OkObjectResult>(await ctrl.GetById(target.Id));
        var byIdSelfDto = Assert.IsType<UserDto>(byIdSelfOk.Value);
        Assert.True(byIdSelfDto.MustChangePassword);

        // Admin vê MustChangePassword = true na listagem
        ctrl.WithUser("Admin", admin.Id, admin.Name);
        var listAdminOk = Assert.IsType<OkObjectResult>(await ctrl.Get());
        var listAdminDtos = Assert.IsAssignableFrom<IEnumerable<UserDto>>(listAdminOk.Value).ToList();
        Assert.True(Assert.Single(listAdminDtos, d => d.Id == target.Id).MustChangePassword);
    }

    [Fact]
    public async Task AcademicController_CreateAndUpdatePair_RejectsDuplicateActivePairsIncludingSwapped()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinic = Clinic.CreateBasic("Clínica I", "Geral", 6, 8, 18);
        var stuA = User.Create("Aluno A", "dup.a@ufma.br", "", null, null, null, UserRole.Student);
        var stuB = User.Create("Aluno B", "dup.b@ufma.br", "", null, null, null, UserRole.Student);
        var stuC = User.Create("Aluno C", "dup.c@ufma.br", "", null, null, null, UserRole.Student);
        db.Clinics.Add(clinic);
        db.Users.AddRange(stuA, stuB, stuC);
        await db.SaveChangesAsync();

        var sem = AcademicSemester.Create("2026.2", DateTime.UtcNow.AddDays(-5), DateTime.UtcNow.AddDays(90), isActive: true);
        await academicRepo.AddSemesterAsync(sem);

        var ctrl = new AcademicController(
            academicRepo,
            new ClinicRepository(db),
            new UserRepository(db),
            new TreatmentPlanRepository(db),
            new ProntuarioRepository(db),
            new InMemoryAppointmentRepo(),
            NullLogger<AcademicController>.Instance).WithUser("Coordinator");

        var first = Assert.IsType<ObjectResult>(await ctrl.CreatePair(new SaveStudentPairRequest(sem.Id, clinic.Id, "Turma A", stuA.Id, stuB.Id)));
        Assert.Equal(201, first.StatusCode);

        // Mesma ordem -> 409 Conflict
        Assert.IsType<ConflictObjectResult>(await ctrl.CreatePair(new SaveStudentPairRequest(sem.Id, clinic.Id, "Turma A", stuA.Id, stuB.Id)));

        // Ordem invertida (B, A) -> 409 Conflict
        Assert.IsType<ConflictObjectResult>(await ctrl.CreatePair(new SaveStudentPairRequest(sem.Id, clinic.Id, "Turma B", stuB.Id, stuA.Id)));

        // Dupla diferente (A, C) -> 201, mas tentar atualizar para (B, A) -> 409 Conflict
        var second = Assert.IsType<ObjectResult>(await ctrl.CreatePair(new SaveStudentPairRequest(sem.Id, clinic.Id, "Turma A", stuA.Id, stuC.Id)));
        Assert.Equal(201, second.StatusCode);
        using var secondDoc = JsonDocument.Parse(JsonSerializer.Serialize(second.Value));
        var secondId = secondDoc.RootElement.GetProperty("id").GetGuid();

        Assert.IsType<ConflictObjectResult>(await ctrl.UpdatePair(secondId, new SaveStudentPairRequest(sem.Id, clinic.Id, "Turma A", stuB.Id, stuA.Id, IsActive: true)));
    }

    [Fact]
    public async Task AcademicController_GoalsProgress_NormalizesAccents_PreventsCrossClinicLeak_AndIncludesBrazilEndOfDay()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinicDent = Clinic.CreateBasic("Dentística", "Restauradora", 6, 8, 18);
        var clinicEndo = Clinic.CreateBasic("Endodontia", "Canal", 6, 8, 18);
        var stuA = User.Create("Clara Lima", "clara@ufma.br", "", null, null, null, UserRole.Student);
        var prof = User.Create("Prof. André", "andre@ufma.br", "", null, null, null, UserRole.Professor);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Multi-Clínica",
            CPF = "52998224725",
            BirthDate = new DateTime(1991, 4, 12, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.AddRange(clinicDent, clinicEndo);
        db.Users.AddRange(stuA, prof);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        // Semestre com EndDate meia-noite UTC (2026-06-30): último dia em BRT vai até 2026-07-01T02:59:59Z
        var startUtc = new DateTime(2026, 2, 1, 0, 0, 0, DateTimeKind.Utc);
        var endUtc = new DateTime(2026, 6, 30, 0, 0, 0, DateTimeKind.Utc);
        var semester = AcademicSemester.Create("2026.1", startUtc, endUtc, isActive: true);
        await academicRepo.AddSemesterAsync(semester);

        var pairDent = StudentPair.Create(semester.Id, clinicDent.Id, "Turma A", stuA.Id, null, "Clara Lima");
        await academicRepo.AddPairAsync(pairDent);

        // Meta com acento ("Restauração") + meta geral ("*") na Dentística
        await academicRepo.AddGoalAsync(AcademicGoal.Create(semester.Id, clinicDent.Id, "Restauração", 1));
        await academicRepo.AddGoalAsync(AcademicGoal.Create(semester.Id, clinicDent.Id, "*", 2));

        // Plano pertencente a stuA contendo 2 itens concluídos:
        // 1) "Restauracao Resina" (SEM acento) concluído às 22:30 BRT do último dia (01:30Z do dia 01/07) -> tagueado na Dentística
        // 2) "Endodontia Molar" tagueado na Endodontia -> NÃO pode vazar para a Dentística!
        var lastDayEveningBrtInUtc = new DateTime(2026, 7, 1, 1, 30, 0, DateTimeKind.Utc);
        var plan = TreatmentPlan.Create(patient.Id, stuA.Id, "Plano Integrado", pairDent.DisplayName);
        var itemRest = TreatmentItem.Create(plan.Id, Guid.NewGuid(), "Restauracao Resina", 0m, 11, null);
        itemRest.UpdateStatus(TreatmentItemStatus.Completed);
        itemRest.UpdatedAt = lastDayEveningBrtInUtc;
        var itemEndo = TreatmentItem.Create(plan.Id, Guid.NewGuid(), "Endodontia Molar", 0m, 16, null);
        itemEndo.UpdateStatus(TreatmentItemStatus.Completed);
        itemEndo.UpdatedAt = new DateTime(2026, 5, 10, 15, 0, 0, DateTimeKind.Utc);
        plan.Items.Add(itemRest);
        plan.Items.Add(itemEndo);
        db.TreatmentPlans.Add(plan);

        var evoDent = Evolution.Create(patient.Id, stuA.Id, prof.Id, clinicDent.Id, $"Restauracao realizada [item:{itemRest.Id}]", pairDent.DisplayName);
        evoDent.CreatedAt = lastDayEveningBrtInUtc;
        evoDent.Sign(prof.Id);

        var evoEndo = Evolution.Create(patient.Id, stuA.Id, prof.Id, clinicEndo.Id, $"Canal obturado [item:{itemEndo.Id}]", pairDent.DisplayName);
        evoEndo.CreatedAt = new DateTime(2026, 5, 10, 16, 0, 0, DateTimeKind.Utc);
        evoEndo.Sign(prof.Id);

        db.Evolutions.AddRange(evoDent, evoEndo);
        await db.SaveChangesAsync();

        var ctrl = new AcademicController(
            academicRepo,
            new ClinicRepository(db),
            new UserRepository(db),
            new TreatmentPlanRepository(db),
            new ProntuarioRepository(db),
            new InMemoryAppointmentRepo(),
            NullLogger<AcademicController>.Instance).WithUser("Coordinator");

        var ok = Assert.IsType<OkObjectResult>(await ctrl.GetGoalsProgress(semester.Id, clinicDent.Id));
        using var doc = JsonDocument.Parse(JsonSerializer.Serialize(ok.Value));
        var row = doc.RootElement.GetProperty("pairProgress")[0];

        // Apenas 1 procedimento validado na Dentística (sem vazar o item da Endodontia)
        Assert.Equal(1, row.GetProperty("validatedProceduresTotal").GetInt32());
        var items = row.GetProperty("items").EnumerateArray().ToList();
        var restGoal = Assert.Single(items, x => x.GetProperty("procedureName").GetString() == "Restauração");
        Assert.Equal(1, restGoal.GetProperty("completedCount").GetInt32());
        Assert.True(restGoal.GetProperty("isMet").GetBoolean());
    }

    [Fact]
    public void RedisEndpointConfig_ParsesAclUsernameAndBuildsCorrectAuthCommand()
    {
        var aclUri = RedisEndpointConfig.Parse("redis://siguser:s3cr%21et@redis.local:6380");
        Assert.Equal("redis.local", aclUri.Host);
        Assert.Equal(6380, aclUri.Port);
        Assert.Equal("siguser", aclUri.Username);
        Assert.Equal("s3cr!et", aclUri.Password);
        Assert.Equal(new[] { "AUTH", "siguser", "s3cr!et" }, RedisRateLimitStore.BuildAuthCommand(aclUri));

        var passOnlyUri = RedisEndpointConfig.Parse("redis://:onlypass@redis.local:6379");
        Assert.Null(passOnlyUri.Username);
        Assert.Equal("onlypass", passOnlyUri.Password);
        Assert.Equal(new[] { "AUTH", "onlypass" }, RedisRateLimitStore.BuildAuthCommand(passOnlyUri));

        var kvAcl = RedisEndpointConfig.Parse("redis.local:6379,user=svc,password=p@ss");
        Assert.Equal("svc", kvAcl.Username);
        Assert.Equal("p@ss", kvAcl.Password);
        Assert.Equal(new[] { "AUTH", "svc", "p@ss" }, RedisRateLimitStore.BuildAuthCommand(kvAcl));
    }

    [Fact]
    public async Task AuthController_ForgotPassword_PublishesNotificationThroughDistributedBus()
    {
        var userRepo = new InMemoryUserRepo();
        var admin = User.Create("Admin Alerta", "admin.alerta@ufma.br", "", null, null, null, UserRole.Admin);
        var inactiveAdmin = User.Create("Admin Inativo", "admin.inativo@ufma.br", "", null, null, null, UserRole.Admin);
        inactiveAdmin.Deactivate();
        var coordinator = User.Create("Coordenador Teste", "coord.alerta@ufma.br", "", null, null, null, UserRole.Coordinator);
        var professor = User.Create("Professor Teste", "prof.alerta@ufma.br", "", null, null, null, UserRole.Professor);
        var receptionist = User.Create("Recepcionista Teste", "recep.alerta@ufma.br", "", null, null, null, UserRole.Receptionist);
        var secretary = User.Create("Secretaria Teste", "sec.alerta@ufma.br", "", null, null, null, UserRole.Secretary);
        var student = User.Create("Aluno Esquecido", "esquecido@ufma.br", "", null, null, null, UserRole.Student);
        await userRepo.AddAsync(admin);
        await userRepo.AddAsync(inactiveAdmin);
        await userRepo.AddAsync(coordinator);
        await userRepo.AddAsync(professor);
        await userRepo.AddAsync(receptionist);
        await userRepo.AddAsync(secretary);
        await userRepo.AddAsync(student);

        using var db = TestHelpers.CreateInMemoryDb();
        var notifRepo = new NotificationRepository(db);
        var bus = new CapturingDistributedBus();
        DentalClinic.Api.Hubs.ClinicHub.ConfigureDistributedBus(bus);
        try
        {
            var authService = new AuthService(
                userRepo,
                new TrackingUserSessionRepo(),
                new StubTokenService(),
                new StubHasher(),
                NullLogger<AuthService>.Instance);

            var ctrl = new AuthController(
                authService,
                userRepo,
                NullLogger<AuthController>.Instance,
                notificationRepository: notifRepo,
                hubContext: null,
                rateLimitStore: new InMemoryRateLimitStore())
            {
                ControllerContext = new ControllerContext { HttpContext = new DefaultHttpContext() }
            };

            var res = await ctrl.ForgotPassword(new ForgotPasswordRequest(student.EmailAddress.Value));
            Assert.IsType<OkObjectResult>(res);

            // Somente o Administrador ativo deve receber a notificação (banco + tempo real)
            Assert.Single(bus.Events, e => e.Method == "ReceiveNotification");
            Assert.Contains(bus.Events, e =>
                e.Group == DentalClinic.Api.Hubs.ClinicHub.UserGroup(admin.Id) &&
                e.Method == "ReceiveNotification");
            Assert.DoesNotContain(bus.Events, e => e.Group == DentalClinic.Api.Hubs.ClinicHub.UserGroup(inactiveAdmin.Id));
            Assert.DoesNotContain(bus.Events, e => e.Group == DentalClinic.Api.Hubs.ClinicHub.UserGroup(coordinator.Id));
            Assert.DoesNotContain(bus.Events, e => e.Group == DentalClinic.Api.Hubs.ClinicHub.UserGroup(professor.Id));
            Assert.DoesNotContain(bus.Events, e => e.Group == DentalClinic.Api.Hubs.ClinicHub.UserGroup(receptionist.Id));
            Assert.DoesNotContain(bus.Events, e => e.Group == DentalClinic.Api.Hubs.ClinicHub.UserGroup(secretary.Id));
            Assert.DoesNotContain(bus.Events, e => e.Group == DentalClinic.Api.Hubs.ClinicHub.UserGroup(student.Id));

            var adminNotifications = (await notifRepo.GetByUserIdAsync(admin.Id)).ToList();
            Assert.Single(adminNotifications);
            Assert.Equal("Solicitação de Redefinição de Senha", adminNotifications[0].Title);
            Assert.Empty(await notifRepo.GetByUserIdAsync(coordinator.Id));
            Assert.Empty(await notifRepo.GetByUserIdAsync(inactiveAdmin.Id));

            // Defesa em profundidade no NotificationsController.Get:
            // mesmo que exista uma notificação legada de troca de senha atribuída a um Coordenador, ela é ocultada.
            await notifRepo.AddAsync(Notification.Create(
                coordinator.Id,
                "Solicitação de Redefinição de Senha",
                "Legado para coordenador",
                NotificationType.SystemAlert));
            await notifRepo.AddAsync(Notification.Create(
                coordinator.Id,
                "Aviso Geral",
                "Notificação comum visível",
                NotificationType.AppointmentReminder));

            var notifCtrl = new NotificationsController(notifRepo, NullLogger<NotificationsController>.Instance)
                .WithUser("Coordinator", coordinator.Id);
            var coordRes = Assert.IsType<OkObjectResult>(await notifCtrl.Get());
            var coordList = Assert.IsAssignableFrom<IEnumerable<Notification>>(coordRes.Value).ToList();
            Assert.Single(coordList);
            Assert.Equal("Aviso Geral", coordList[0].Title);

            notifCtrl.WithUser("Admin", admin.Id);
            var adminRes = Assert.IsType<OkObjectResult>(await notifCtrl.Get());
            var adminList = Assert.IsAssignableFrom<IEnumerable<Notification>>(adminRes.Value).ToList();
            Assert.Single(adminList);
            Assert.Equal("Solicitação de Redefinição de Senha", adminList[0].Title);
        }
        finally
        {
            DentalClinic.Api.Hubs.ClinicHub.ConfigureDistributedBus(null);
        }
    }

    [Fact]
    public async Task S3CompatibleStorageService_OpenReadAsync_SupportsByteArrayReadAsyncAndCopyToAsync()
    {
        var content = Encoding.UTF8.GetBytes("conteudo-exame-clinico-s3");
        var handler = new CapturingHttpMessageHandler(_ => new HttpResponseMessage(HttpStatusCode.OK)
        {
            Content = new ByteArrayContent(content)
        });
        var s3Cfg = new ConfigurationBuilder().AddInMemoryCollection(new Dictionary<string, string?>
        {
            ["Storage:S3:Bucket"] = "sigodonto-test",
            ["Storage:S3:Endpoint"] = "https://minio.local:9000",
            ["Storage:S3:Region"] = "us-east-1",
            ["Storage:S3:AccessKey"] = "AKIAIOSFODNN7EXAMPLE",
            ["Storage:S3:SecretKey"] = "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
        }).Build();
        using var http = new HttpClient(handler);
        var s3 = new S3CompatibleStorageService(s3Cfg, http);

        await using var stream1 = await s3.OpenReadAsync("s3://sigodonto-test/anexos/exame.pdf");
        Assert.NotNull(stream1);
        var buf = new byte[content.Length];
        var read = await stream1!.ReadAsync(buf, 0, buf.Length, CancellationToken.None);
        Assert.Equal(content.Length, read);
        Assert.Equal(content, buf);

        await using var stream2 = await s3.OpenReadAsync("s3://sigodonto-test/anexos/exame.pdf");
        Assert.NotNull(stream2);
        await using var dest = new MemoryStream();
        await stream2!.CopyToAsync(dest, 1024, CancellationToken.None);
        Assert.Equal(content, dest.ToArray());
    }

    // ==================== 9. REGRESSÃO DA VARREDURA COMPLETA (7 PONTOS) ====================

    [Fact]
    public void ApplicationDbContext_HasNoPendingModelChanges()
    {
        var options = new DbContextOptionsBuilder<ApplicationDbContext>()
            .UseNpgsql("Host=localhost;Database=sigodonto_model_check;Username=postgres;Password=postgres")
            .Options;

        using var db = new ApplicationDbContext(options);
        Assert.False(db.Database.HasPendingModelChanges());
    }

    [Fact]
    public async Task PatientsController_GetWithSearch_PreservesStudentPairHorizontalAccess()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinic = Clinic.CreateBasic("Clínica I", "Geral", 4, 8, 18);
        var prof = User.Create("Prof. Carlos", "carlos.pair@ufma.br", "", null, null, null, UserRole.Professor);
        var studentA = User.Create("Aluno Alfa", "alfa.pair@ufma.br", "", null, null, null, UserRole.Student);
        var studentB = User.Create("Aluno Beta", "beta.pair@ufma.br", "", null, null, null, UserRole.Student);
        var studentOutsider = User.Create("Aluno Externo", "ext.pair@ufma.br", "", null, null, null, UserRole.Student);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Compartilhado Dupla",
            CPF = "52998224725",
            Phone = "98991112222",
            BirthDate = new DateTime(1992, 3, 15, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };

        db.Clinics.Add(clinic);
        db.Users.AddRange(prof, studentA, studentB, studentOutsider);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var semester = AcademicSemester.Create("2026.2", DateTime.UtcNow.AddDays(-10), DateTime.UtcNow.AddDays(90), isActive: true);
        await academicRepo.AddSemesterAsync(semester);
        await academicRepo.AddPairAsync(StudentPair.Create(semester.Id, clinic.Id, "Turma A", studentA.Id, studentB.Id, "Aluno Alfa / Aluno Beta"));

        var appt = Appointment.Create(patient.Id, prof.Id, DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2), clinic.Id, "Restauração", null, studentA.Id, studentA.Name);
        db.Appointments.Add(appt);
        await db.SaveChangesAsync();

        var ctrl = new PatientsController(
            new PatientRepository(db),
            new PatientChangeLogRepository(db),
            NullLogger<PatientsController>.Instance,
            null!,
            appointmentRepository: new AppointmentRepository(db),
            prontuarioRepository: new ProntuarioRepository(db),
            treatmentPlanRepository: new TreatmentPlanRepository(db),
            academicRepository: academicRepo);

        // Parceiro da dupla (studentB) buscando por CPF e por nome deve localizar o paciente com CPF e telefone íntegros
        ctrl.WithUser("Student", studentB.Id, studentB.Name);
        var byCpfOk = Assert.IsType<OkObjectResult>(await ctrl.Get(page: 1, pageSize: 10, searchTerm: patient.CPF));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(byCpfOk.Value)))
        {
            var items = doc.RootElement.GetProperty("Items");
            Assert.Equal(1, items.GetArrayLength());
            Assert.Equal(patient.CPF, items[0].GetProperty("CPF").GetString());
            Assert.Equal(patient.Phone, items[0].GetProperty("Phone").GetString());
        }

        var byNameOk = Assert.IsType<OkObjectResult>(await ctrl.Get(page: 1, pageSize: 10, searchTerm: "Compartilhado Dupla"));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(byNameOk.Value)))
        {
            var items = doc.RootElement.GetProperty("Items");
            Assert.Equal(1, items.GetArrayLength());
            Assert.Equal(patient.CPF, items[0].GetProperty("CPF").GetString());
        }

        // Aluno externo fora da dupla NÃO encontra paciente buscando por CPF
        ctrl.WithUser("Student", studentOutsider.Id, studentOutsider.Name);
        var outsiderCpfOk = Assert.IsType<OkObjectResult>(await ctrl.Get(page: 1, pageSize: 10, searchTerm: patient.CPF));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(outsiderCpfOk.Value)))
        {
            Assert.Equal(0, doc.RootElement.GetProperty("Items").GetArrayLength());
        }
    }

    [Fact]
    public async Task WaitListController_GetSuggestions_RanksPrioritarioAboveNormal()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Integrada", "Geral", 6, 8, 18);
        var pNormal = new Patient { Id = Guid.NewGuid(), FullName = "Paciente Normal Antigo", CPF = "11111111111", BirthDate = DateTime.UtcNow.AddYears(-30), IsActive = true };
        var pPrioritario = new Patient { Id = Guid.NewGuid(), FullName = "Paciente Prioritário", CPF = "22222222222", BirthDate = DateTime.UtcNow.AddYears(-65), IsActive = true };
        var pUrgente = new Patient { Id = Guid.NewGuid(), FullName = "Paciente Urgente", CPF = "33333333333", BirthDate = DateTime.UtcNow.AddYears(-40), IsActive = true };
        db.Clinics.Add(clinic);
        db.Patients.AddRange(pNormal, pPrioritario, pUrgente);
        await db.SaveChangesAsync();

        var eNormal = WaitListEntry.Create(pNormal.Id, clinic.Id, Specialty.IntegratedClinic, "Normal", "Avaliação");
        eNormal.CreatedAt = DateTime.UtcNow.AddDays(-20);
        var ePrioritario = WaitListEntry.Create(pPrioritario.Id, clinic.Id, Specialty.IntegratedClinic, "Prioritário", "Avaliação");
        ePrioritario.CreatedAt = DateTime.UtcNow.AddDays(-1);
        var eUrgente = WaitListEntry.Create(pUrgente.Id, clinic.Id, Specialty.IntegratedClinic, "Urgente", "Dor");
        eUrgente.CreatedAt = DateTime.UtcNow;

        db.WaitListEntries.AddRange(eNormal, ePrioritario, eUrgente);
        await db.SaveChangesAsync();

        var controller = new WaitListController(
            new WaitListRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<WaitListController>.Instance).WithUser("Receptionist");

        var res = await controller.GetSuggestions(clinic.Id, limit: 5);
        var ok = Assert.IsType<OkObjectResult>(res);
        using var doc = JsonDocument.Parse(JsonSerializer.Serialize(ok.Value));
        var list = doc.RootElement;

        Assert.Equal(3, list.GetArrayLength());
        Assert.Equal("Paciente Urgente", list[0].GetProperty("patientName").GetString());
        Assert.Equal("Paciente Prioritário", list[1].GetProperty("patientName").GetString());
        Assert.Equal("Prioridade Prioritário", list[1].GetProperty("compatibilityReason").GetString());
        Assert.Equal("Paciente Normal Antigo", list[2].GetProperty("patientName").GetString());
    }

    [Fact]
    public async Task ReportRepository_GetAcademicProduction_UnifiesPairAppointmentsAndEvolutions()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Dentística", "Restauradora", 6, 8, 18);
        var prof = User.Create("Prof. Renata", "renata.prod@ufma.br", "", null, null, null, UserRole.Professor);
        var studentA = User.Create("Ana Silva", "ana.prod@ufma.br", "", null, null, null, UserRole.Student);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Produção",
            CPF = "52998224725",
            BirthDate = new DateTime(1990, 8, 10, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.Add(clinic);
        db.Users.AddRange(prof, studentA);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        const string pairLabel = "Ana Silva / Bruno Costa";
        var start = DateTime.UtcNow.AddDays(-2);
        var end = DateTime.UtcNow.AddDays(2);

        var appt = Appointment.Create(patient.Id, prof.Id, DateTime.UtcNow.AddHours(-2), DateTime.UtcNow.AddHours(-1), clinic.Id, "Restauração Resina", null, studentA.Id, pairLabel);
        appt.UpdateStatus(AppointmentStatus.Completed);
        db.Appointments.Add(appt);

        var evo = Evolution.Create(patient.Id, studentA.Id, prof.Id, clinic.Id, "Restauração concluída sem intercorrências.", pairLabel);
        evo.Sign(prof.Id);
        db.Evolutions.Add(evo);
        await db.SaveChangesAsync();

        var repo = new ReportRepository(db);
        var production = (await repo.GetAcademicProductionAsync(start, end, clinic.Id)).ToList();

        var studentRows = production.Where(p => p.Role == "Aluno").ToList();
        var unifiedRow = Assert.Single(studentRows);
        Assert.Equal(pairLabel, unifiedRow.PersonName);
        Assert.Equal(1, unifiedRow.TotalAppointments);
        Assert.Equal(1, unifiedRow.CompletedAppointments);
        Assert.Equal(1, unifiedRow.SignedEvolutions);
        Assert.Equal(0, unifiedRow.PendingEvolutions);
    }

    // ==================== 10. REGRESSÃO DA NOVA VARREDURA (6 PONTOS) ====================

    [Fact]
    public async Task AcademicController_GetGoalsProgress_IncludesLastDayWhenEndDateIsBrazilMidnightUtc()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinic = Clinic.CreateBasic("Dentística", "Restauradora", 6, 8, 18);
        var student = User.Create("Lucas Dias", "lucas.brt@ufma.br", "", null, null, null, UserRole.Student);
        var prof = User.Create("Prof. Beatriz", "beatriz.brt@ufma.br", "", null, null, null, UserRole.Professor);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Último Dia BRT",
            CPF = "52998224725",
            BirthDate = new DateTime(1993, 6, 10, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.Add(clinic);
        db.Users.AddRange(student, prof);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        // EndDate gravado como meia-noite BRT em UTC (03:00:00Z)
        var startBrtMidnightUtc = new DateTime(2026, 2, 1, 3, 0, 0, DateTimeKind.Utc);
        var endBrtMidnightUtc = new DateTime(2026, 6, 30, 3, 0, 0, DateTimeKind.Utc);
        var semester = AcademicSemester.Create("2026.1-BRT", startBrtMidnightUtc, endBrtMidnightUtc, isActive: true);
        await academicRepo.AddSemesterAsync(semester);

        var pair = StudentPair.Create(semester.Id, clinic.Id, "Turma A", student.Id, null, "Lucas Dias");
        await academicRepo.AddPairAsync(pair);
        await academicRepo.AddGoalAsync(AcademicGoal.Create(semester.Id, clinic.Id, "Restauração", 1));

        // Procedimento realizado às 16:00 BRT do último dia do semestre (19:00Z de 30/06)
        var lastDayAfternoonUtc = new DateTime(2026, 6, 30, 19, 0, 0, DateTimeKind.Utc);
        var plan = TreatmentPlan.Create(patient.Id, student.Id, "Plano BRT", pair.DisplayName);
        var item = TreatmentItem.Create(plan.Id, Guid.NewGuid(), "Restauração Classe I", 0m, 26, null);
        item.UpdateStatus(TreatmentItemStatus.Completed);
        item.UpdatedAt = lastDayAfternoonUtc;
        plan.Items.Add(item);
        db.TreatmentPlans.Add(plan);

        var evo = Evolution.Create(patient.Id, student.Id, prof.Id, clinic.Id, $"Concluído [item:{item.Id}]", pair.DisplayName);
        evo.CreatedAt = lastDayAfternoonUtc;
        evo.Sign(prof.Id);
        db.Evolutions.Add(evo);
        await db.SaveChangesAsync();

        var ctrl = new AcademicController(
            academicRepo,
            new ClinicRepository(db),
            new UserRepository(db),
            new TreatmentPlanRepository(db),
            new ProntuarioRepository(db),
            new InMemoryAppointmentRepo(),
            NullLogger<AcademicController>.Instance).WithUser("Coordinator");

        var ok = Assert.IsType<OkObjectResult>(await ctrl.GetGoalsProgress(semester.Id, clinic.Id));
        using var doc = JsonDocument.Parse(JsonSerializer.Serialize(ok.Value));
        var row = doc.RootElement.GetProperty("pairProgress")[0];
        Assert.Equal(1, row.GetProperty("validatedProceduresTotal").GetInt32());
        Assert.True(row.GetProperty("items")[0].GetProperty("isMet").GetBoolean());
    }

    [Fact]
    public async Task AcademicController_UpdateSemester_SupportsDeactivation()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var semester = AcademicSemester.Create("2026.2", new DateTime(2026, 8, 1, 0, 0, 0, DateTimeKind.Utc), new DateTime(2026, 12, 15, 0, 0, 0, DateTimeKind.Utc), isActive: true);
        await academicRepo.AddSemesterAsync(semester);

        var ctrl = new AcademicController(
            academicRepo,
            new ClinicRepository(db),
            new UserRepository(db),
            new TreatmentPlanRepository(db),
            new ProntuarioRepository(db),
            new InMemoryAppointmentRepo(),
            NullLogger<AcademicController>.Instance).WithUser("Coordinator");

        var ok = Assert.IsType<OkObjectResult>(await ctrl.UpdateSemester(
            semester.Id,
            new SaveSemesterRequest("2026.2 Encerrado", semester.StartDate, semester.EndDate, IsActive: false)));

        using var doc = JsonDocument.Parse(JsonSerializer.Serialize(ok.Value));
        Assert.False(doc.RootElement.GetProperty("isActive").GetBoolean());
        var persisted = await academicRepo.GetSemesterByIdAsync(semester.Id);
        Assert.NotNull(persisted);
        Assert.False(persisted!.IsActive);
    }

    [Fact]
    public async Task AppointmentsController_DetectsTimeConflictForActiveStudentPairPartner()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinic = Clinic.CreateBasic("Clínica I", "Geral", 6, 8, 18);
        var prof = User.Create("Prof. Marcos", "marcos.conf@ufma.br", "", null, null, null, UserRole.Professor);
        var studentA = User.Create("Aluno A", "conf.a@ufma.br", "", null, null, null, UserRole.Student);
        var studentB = User.Create("Aluno B", "conf.b@ufma.br", "", null, null, null, UserRole.Student);
        var patient1 = new Patient { Id = Guid.NewGuid(), FullName = "Paciente 1", CPF = "52998224725", BirthDate = new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc), IsActive = true };
        var patient2 = new Patient { Id = Guid.NewGuid(), FullName = "Paciente 2", CPF = "11144477735", BirthDate = new DateTime(1992, 2, 2, 0, 0, 0, DateTimeKind.Utc), IsActive = true };
        db.Clinics.Add(clinic);
        db.Users.AddRange(prof, studentA, studentB);
        db.Patients.AddRange(patient1, patient2);
        await db.SaveChangesAsync();

        var sem = AcademicSemester.Create("2026.2", DateTime.UtcNow.AddDays(-5), DateTime.UtcNow.AddDays(90), isActive: true);
        await academicRepo.AddSemesterAsync(sem);
        await academicRepo.AddPairAsync(StudentPair.Create(sem.Id, clinic.Id, "Turma A", studentA.Id, studentB.Id, "Aluno A / Aluno B"));

        var start = DateTime.UtcNow.Date.AddDays(1).AddHours(13);
        var end = start.AddHours(1);
        var existingAppt = Appointment.Create(patient1.Id, prof.Id, start, end, clinic.Id, "Restauração", null, studentA.Id, studentA.Name);
        var unassignedAppt = Appointment.Create(patient2.Id, prof.Id, start, end, clinic.Id, "Profilaxia", null, null, null);
        db.Appointments.AddRange(existingAppt, unassignedAppt);
        await db.SaveChangesAsync();

        var ctrl = new AppointmentsController(
            new AppointmentRepository(db),
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            null!,
            academicRepository: academicRepo).WithUser("Receptionist");

        // 1) Criar novo agendamento no mesmo horário para o parceiro studentB -> Conflict
        var createRes = await ctrl.Create(new CreateAppointmentRequest(
            PatientId: patient2.Id,
            DoctorId: prof.Id,
            ClinicId: clinic.Id,
            StartTime: start,
            EndTime: end,
            ProcedureName: "Avaliação",
            Notes: null,
            StudentId: studentB.Id,
            StudentName: studentB.Name,
            ProfessorId: prof.Id,
            ProfessorName: prof.Name,
            ClinicName: clinic.Name));
        Assert.IsType<ConflictObjectResult>(createRes);

        // 2) Atribuir studentB via AssignStudent a um agendamento paralelo no mesmo horário -> Conflict
        var assignRes = await ctrl.AssignStudent(unassignedAppt.Id, new AssignStudentRequest(studentB.Id, studentB.Name));
        Assert.IsType<ConflictObjectResult>(assignRes);
    }

    [Fact]
    public void RedisEndpointConfig_ParsesRedissAndSslFlags()
    {
        var rediss = RedisEndpointConfig.Parse("rediss://default:tok%21en@cloud.upstash.io:6379");
        Assert.Equal("cloud.upstash.io", rediss.Host);
        Assert.Equal(6379, rediss.Port);
        Assert.Equal("default", rediss.Username);
        Assert.Equal("tok!en", rediss.Password);
        Assert.True(rediss.UseTls);

        var queryTls = RedisEndpointConfig.Parse("redis://:pass@redis.internal:6380?tls=true");
        Assert.True(queryTls.UseTls);
        Assert.Equal(6380, queryTls.Port);

        var kvSsl = RedisEndpointConfig.Parse("cache.azure.net:6380,password=abc,ssl=true");
        Assert.Equal("cache.azure.net", kvSsl.Host);
        Assert.Equal(6380, kvSsl.Port);
        Assert.Equal("abc", kvSsl.Password);
        Assert.True(kvSsl.UseTls);

        var plain = RedisEndpointConfig.Parse("redis://localhost:6379");
        Assert.False(plain.UseTls);
    }

    // ==================== 11. REGRESSÃO CLINICHUB BACKPLANE & MUSTCHANGEPASSWORD ====================

    private sealed class MiniHubCallerContext : Microsoft.AspNetCore.SignalR.HubCallerContext
    {
        private readonly CancellationTokenSource _cts = new();
        private readonly Dictionary<object, object?> _items = new();
        private readonly Microsoft.AspNetCore.Http.Features.IFeatureCollection _features =
            new Microsoft.AspNetCore.Http.Features.FeatureCollection();

        public MiniHubCallerContext(string connectionId, ClaimsPrincipal user)
        {
            ConnectionId = connectionId;
            User = user;
        }

        public bool Aborted { get; private set; }
        public override string ConnectionId { get; }
        public override string? UserIdentifier => User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        public override ClaimsPrincipal? User { get; }
        public override IDictionary<object, object?> Items => _items;
        public override Microsoft.AspNetCore.Http.Features.IFeatureCollection Features => _features;
        public override CancellationToken ConnectionAborted => _cts.Token;

        public override void Abort()
        {
            Aborted = true;
            if (!_cts.IsCancellationRequested) _cts.Cancel();
        }
    }

    private sealed class MiniGroupManager : Microsoft.AspNetCore.SignalR.IGroupManager
    {
        public Task AddToGroupAsync(string connectionId, string groupName, CancellationToken cancellationToken = default) =>
            Task.CompletedTask;
        public Task RemoveFromGroupAsync(string connectionId, string groupName, CancellationToken cancellationToken = default) =>
            Task.CompletedTask;
    }

    [Fact]
    public async Task ClinicHub_Revocations_PropagateThroughDistributedBus_AndDispatchRevokesRemoteReplica()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var prof = User.Create("Prof Backplane", "bp.prof@ufma.br", "", null, null, null, UserRole.Professor);
        var session = UserSession.Create(prof.Id, "bp-refresh-token", 7, "127.0.0.1");
        db.Users.Add(prof);
        db.UserSessions.Add(session);
        await db.SaveChangesAsync();

        var bus = new CapturingDistributedBus();
        DentalClinic.Api.Hubs.ClinicHub.ConfigureDistributedBus(bus);
        try
        {
            var principal = new ClaimsPrincipal(new ClaimsIdentity(new[]
            {
                new Claim(ClaimTypes.NameIdentifier, prof.Id.ToString()),
                new Claim(ClaimTypes.Role, "Professor"),
                new Claim("sid", session.Id.ToString())
            }, "TestAuth"));

            // 1) RevokeUserConnectionsAsync publica evento de controle no backplane e aborta conexão local
            var ctxLocal = new MiniHubCallerContext($"conn-bp-local-{Guid.NewGuid():N}", principal);
            var hubLocal = new DentalClinic.Api.Hubs.ClinicHub(
                new AppointmentRepository(db),
                new ProntuarioRepository(db),
                new TreatmentPlanRepository(db),
                new UserRepository(db),
                new UserSessionRepository(db))
            {
                Context = ctxLocal,
                Groups = new MiniGroupManager()
            };
            await hubLocal.OnConnectedAsync();
            Assert.False(ctxLocal.Aborted);

            await DentalClinic.Api.Hubs.ClinicHub.RevokeUserConnectionsAsync(null, prof.Id);
            Assert.True(ctxLocal.Aborted);
            Assert.Contains(bus.Events, e => e.Group == "__control__" && e.Method == "__revoke_user");

            // 2) Réplica remota recebendo mensagem de controle via Redis Pub/Sub aborta sua própria conexão
            var ctxRemote = new MiniHubCallerContext($"conn-bp-remote-{Guid.NewGuid():N}", principal);
            var hubRemote = new DentalClinic.Api.Hubs.ClinicHub(
                new AppointmentRepository(db),
                new ProntuarioRepository(db),
                new TreatmentPlanRepository(db),
                new UserRepository(db),
                new UserSessionRepository(db))
            {
                Context = ctxRemote,
                Groups = new MiniGroupManager()
            };
            await hubRemote.OnConnectedAsync();
            Assert.False(ctxRemote.Aborted);

            var payload = JsonSerializer.SerializeToElement(new { userId = prof.Id });
            await RedisSignalRBackplaneService.DispatchBackplaneMessageAsync(null, "__control__", "__revoke_user", payload);
            Assert.True(ctxRemote.Aborted);

            // 3) Revogações de grupo de paciente também propagam pelo backplane
            var patientId = Guid.NewGuid();
            await DentalClinic.Api.Hubs.ClinicHub.RevokePatientGroupForUserAsync(null, prof.Id, patientId);
            await DentalClinic.Api.Hubs.ClinicHub.RevokePatientGroupAllAsync(null, patientId);
            Assert.Contains(bus.Events, e => e.Group == "__control__" && e.Method == "__revoke_patient_user");
            Assert.Contains(bus.Events, e => e.Group == "__control__" && e.Method == "__revoke_patient_all");
        }
        finally
        {
            DentalClinic.Api.Hubs.ClinicHub.ConfigureDistributedBus(null);
        }
    }

    [Fact]
    public async Task ClinicHub_ValidateActiveConnection_BlocksUserWithMustChangePassword()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var user = User.Create("Prof Temp Pass", "temp.hub@ufma.br", "", null, null, null, UserRole.Professor);
        user.RequirePasswordChange("hashed-temp");
        var session = UserSession.Create(user.Id, "hub-temp-refresh", 7, "127.0.0.1");
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Hub",
            CPF = "52998224725",
            BirthDate = new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Users.Add(user);
        db.UserSessions.Add(session);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var principal = new ClaimsPrincipal(new ClaimsIdentity(new[]
        {
            new Claim(ClaimTypes.NameIdentifier, user.Id.ToString()),
            new Claim(ClaimTypes.Role, "Professor"),
            new Claim("sid", session.Id.ToString())
        }, "TestAuth"));
        var ctx = new MiniHubCallerContext($"conn-mustpw-{Guid.NewGuid():N}", principal);
        var hub = new DentalClinic.Api.Hubs.ClinicHub(
            new AppointmentRepository(db),
            new ProntuarioRepository(db),
            new TreatmentPlanRepository(db),
            new UserRepository(db),
            new UserSessionRepository(db),
            patientRepository: new PatientRepository(db))
        {
            Context = ctx,
            Groups = new MiniGroupManager()
        };

        await Assert.ThrowsAsync<Microsoft.AspNetCore.SignalR.HubException>(
            () => hub.JoinPatientGroup(patient.Id.ToString()));
        Assert.True(ctx.Aborted);
    }

    [Fact]
    public async Task AcademicController_DeleteSemester_CleansAssociatedPairsAndLegacyGoals_AndDeletesSemester()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinic = Clinic.CreateBasic("Dentística", "Restauradora", 6, 8, 18);
        var student = User.Create("Aluno Vínculo", "vinc@ufma.br", "", null, null, null, UserRole.Student);
        db.Clinics.Add(clinic);
        db.Users.Add(student);
        await db.SaveChangesAsync();

        var semester = AcademicSemester.Create("2027.1", DateTime.UtcNow.AddDays(-5), DateTime.UtcNow.AddDays(120), isActive: true);
        await academicRepo.AddSemesterAsync(semester);

        var pair = StudentPair.Create(semester.Id, clinic.Id, "Turma A", student.Id, null, student.Name);
        await academicRepo.AddPairAsync(pair);

        var goal = AcademicGoal.Create(semester.Id, clinic.Id, "Restauração", 3, null, student.Id);
        await academicRepo.AddGoalAsync(goal);

        var ctrl = new AcademicController(
            academicRepo,
            new ClinicRepository(db),
            new UserRepository(db),
            new TreatmentPlanRepository(db),
            new ProntuarioRepository(db),
            new AppointmentRepository(db),
            NullLogger<AcademicController>.Instance).WithUser("Coordinator");

        // Exclusão do semestre limpa automaticamente vínculos e metas legadas e retorna 204 sem impedimento
        Assert.IsType<NoContentResult>(await ctrl.DeleteSemester(semester.Id));
        Assert.Null(await academicRepo.GetSemesterByIdAsync(semester.Id));
        Assert.Empty(await academicRepo.GetPairsAsync(semester.Id, null, includeInactive: true));
        Assert.Empty(await academicRepo.GetGoalsAsync(semester.Id, null));
    }

    [Fact]
    public async Task AcademicController_EnrollClinicStudents_AndIndividualStudentGoals_TrackPerStudentProgress()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var userRepo = new UserRepository(db);
        var clinic = Clinic.CreateBasic("Clínica Integrada", "Geral", 6, 8, 18);
        var prof = User.Create("Prof. Carlos", "carlos.ind@ufma.br", "", null, null, null, UserRole.Professor);
        var alice = User.Create("Alice Souza", "alice.ind@ufma.br", "", null, null, null, UserRole.Student);
        var bruno = User.Create("Bruno Lima", "bruno.ind@ufma.br", "", null, null, null, UserRole.Student);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Meta Individual",
            CPF = "52998224725",
            BirthDate = new DateTime(1991, 4, 20, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.Add(clinic);
        db.Users.AddRange(prof, alice, bruno);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var semester = AcademicSemester.Create("2027.2", DateTime.UtcNow.AddDays(-10), DateTime.UtcNow.AddDays(100), isActive: true);
        await academicRepo.AddSemesterAsync(semester);

        var ctrl = new AcademicController(
            academicRepo,
            new ClinicRepository(db),
            userRepo,
            new TreatmentPlanRepository(db),
            new ProntuarioRepository(db),
            new AppointmentRepository(db),
            NullLogger<AcademicController>.Instance).WithUser("Coordinator");

        // Rejeita usuário não-aluno
        var nonStudentRes = await ctrl.EnrollClinicStudents(
            new EnrollClinicStudentsRequest(semester.Id, clinic.Id, "Turma A", new List<Guid> { prof.Id }));
        Assert.IsType<BadRequestObjectResult>(nonStudentRes);

        // Vincula Alice e Bruno em lote
        var enroll1 = Assert.IsType<ObjectResult>(await ctrl.EnrollClinicStudents(
            new EnrollClinicStudentsRequest(semester.Id, clinic.Id, "Turma A", new List<Guid> { alice.Id, bruno.Id })));
        Assert.Equal(201, enroll1.StatusCode);
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(enroll1.Value)))
        {
            Assert.Equal(2, doc.RootElement.GetProperty("enrolledCount").GetInt32());
            Assert.Equal(0, doc.RootElement.GetProperty("skippedCount").GetInt32());
        }

        // Reenvio idempotente ignora já vinculados
        var enroll2 = Assert.IsType<ObjectResult>(await ctrl.EnrollClinicStudents(
            new EnrollClinicStudentsRequest(semester.Id, clinic.Id, "Turma A", new List<Guid> { alice.Id, bruno.Id })));
        Assert.Equal(201, enroll2.StatusCode);
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(enroll2.Value)))
        {
            Assert.Equal(0, doc.RootElement.GetProperty("enrolledCount").GetInt32());
            Assert.Equal(2, doc.RootElement.GetProperty("skippedCount").GetInt32());
        }

        // Metas individuais distintas por aluno
        var goalAliceRes = Assert.IsType<ObjectResult>(await ctrl.CreateGoal(
            new SaveAcademicGoalRequest(semester.Id, clinic.Id, "Restauração", 2, "Meta Alice", alice.Id)));
        Assert.Equal(201, goalAliceRes.StatusCode);

        var goalBrunoRes = Assert.IsType<ObjectResult>(await ctrl.CreateGoal(
            new SaveAcademicGoalRequest(semester.Id, clinic.Id, "Endodontia", 3, "Meta Bruno", bruno.Id)));
        Assert.Equal(201, goalBrunoRes.StatusCode);

        // Duplicidade de meta para o mesmo aluno e procedimento retorna 409
        Assert.IsType<ConflictObjectResult>(await ctrl.CreateGoal(
            new SaveAcademicGoalRequest(semester.Id, clinic.Id, "restauracao", 5, null, alice.Id)));

        // Plano com 1 Restauração concluída por Alice e 1 Endodontia concluída por Bruno (ambas com evolução assinada)
        var plan = TreatmentPlan.Create(patient.Id, alice.Id, "Plano Individual");
        var itemAlice = TreatmentItem.Create(plan.Id, Guid.NewGuid(), "Restauração Resina", 0m, 16, "O");
        itemAlice.UpdateStatus(TreatmentItemStatus.Completed);
        var itemBruno = TreatmentItem.Create(plan.Id, Guid.NewGuid(), "Endodontia Molar", 0m, 36, null);
        itemBruno.UpdateStatus(TreatmentItemStatus.Completed);
        plan.Items.Add(itemAlice);
        plan.Items.Add(itemBruno);
        db.TreatmentPlans.Add(plan);

        var evoAlice = Evolution.Create(patient.Id, alice.Id, prof.Id, clinic.Id, $"Restauração finalizada [item:{itemAlice.Id}]");
        evoAlice.Sign(prof.Id);
        var evoBruno = Evolution.Create(patient.Id, bruno.Id, prof.Id, clinic.Id, $"Endodontia finalizada [item:{itemBruno.Id}]");
        evoBruno.Sign(prof.Id);
        db.Evolutions.AddRange(evoAlice, evoBruno);
        await db.SaveChangesAsync();

        // Coordenador enxerga o progresso individual de ambos os alunos
        var progOk = Assert.IsType<OkObjectResult>(await ctrl.GetGoalsProgress(semester.Id, clinic.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(progOk.Value)))
        {
            var studentRows = doc.RootElement.GetProperty("studentProgress");
            Assert.Equal(2, studentRows.GetArrayLength());

            var aliceRow = studentRows.EnumerateArray().Single(r => r.GetProperty("studentName").GetString() == "Alice Souza");
            Assert.Equal(1, aliceRow.GetProperty("totalGoals").GetInt32());
            Assert.Equal(50.0, aliceRow.GetProperty("overallPercent").GetDouble());
            Assert.Equal("Restauração", aliceRow.GetProperty("items")[0].GetProperty("procedureName").GetString());
            Assert.Equal(1, aliceRow.GetProperty("items")[0].GetProperty("completedCount").GetInt32());
            Assert.True(aliceRow.GetProperty("items")[0].GetProperty("isIndividual").GetBoolean());

            var brunoRow = studentRows.EnumerateArray().Single(r => r.GetProperty("studentName").GetString() == "Bruno Lima");
            Assert.Equal(1, brunoRow.GetProperty("totalGoals").GetInt32());
            Assert.Equal("Endodontia", brunoRow.GetProperty("items")[0].GetProperty("procedureName").GetString());
            Assert.Equal(1, brunoRow.GetProperty("items")[0].GetProperty("completedCount").GetInt32());
            Assert.Equal(3, brunoRow.GetProperty("items")[0].GetProperty("requiredCount").GetInt32());
        }

        // Aluno autenticado (Alice) vê apenas a si própria e suas próprias metas
        ctrl.WithUser("Student", alice.Id, alice.Name);
        var aliceOnlyOk = Assert.IsType<OkObjectResult>(await ctrl.GetGoalsProgress(semester.Id, clinic.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(aliceOnlyOk.Value)))
        {
            var studentRows = doc.RootElement.GetProperty("studentProgress");
            Assert.Equal(1, studentRows.GetArrayLength());
            Assert.Equal("Alice Souza", studentRows[0].GetProperty("studentName").GetString());
        }

        // Integridade referencial: usuário com meta individual continua protegido contra exclusão física
        Assert.True(await userRepo.HasClinicalOrAcademicReferencesAsync(alice.Id));
    }

    [Fact]
    public async Task AcademicController_SigningOrApprovingTreatmentPlan_ImmediatelyMarksApprovedAndCountsGoal()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinicRepo = new ClinicRepository(db);
        var userRepo = new UserRepository(db);
        var planRepo = new TreatmentPlanRepository(db);
        var prontuarioRepo = new ProntuarioRepository(db);
        var apptRepo = new AppointmentRepository(db);

        var clinic = Clinic.CreateBasic("Dentística", "Restauradora", 6, 8, 18);
        var prof = User.Create("Prof. Marcos", "marcos.sign@ufma.br", "", null, null, null, UserRole.Professor);
        var student = User.Create("Julia Mendes", "julia.sign@ufma.br", "", null, null, null, UserRole.Student);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Assinatura Plano",
            CPF = "52998224725",
            BirthDate = new DateTime(1992, 5, 12, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.Add(clinic);
        db.Users.AddRange(prof, student);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        var semester = AcademicSemester.Create("2027.1", DateTime.UtcNow.AddDays(-5), DateTime.UtcNow.AddDays(120), isActive: true);
        await academicRepo.AddSemesterAsync(semester);
        await academicRepo.AddPairAsync(StudentPair.Create(semester.Id, clinic.Id, "Turma A", student.Id, null, student.Name));
        await academicRepo.AddGoalAsync(AcademicGoal.Create(semester.Id, clinic.Id, "Restauração", 3, null, student.Id));

        // Plano 1 (Draft, item Pending) + evolução pendente [item:<id>] -> professor chama Approve(plan1)
        var plan1 = TreatmentPlan.Create(patient.Id, student.Id, "Plano 1");
        var item1 = TreatmentItem.Create(plan1.Id, Guid.NewGuid(), "Restauração Classe I", 0m, 16, null);
        plan1.Items.Add(item1);
        db.TreatmentPlans.Add(plan1);
        var evo1 = Evolution.Create(patient.Id, student.Id, prof.Id, clinic.Id, $"Restauração [item:{item1.Id}]");
        db.Evolutions.Add(evo1);
        await db.SaveChangesAsync();

        var academicCtrl = new AcademicController(
            academicRepo, clinicRepo, userRepo, planRepo, prontuarioRepo, apptRepo,
            NullLogger<AcademicController>.Instance).WithUser("Coordinator");

        // Antes de assinar/aprovar: contador deve estar em 0
        var beforeOk = Assert.IsType<OkObjectResult>(await academicCtrl.GetGoalsProgress(semester.Id, clinic.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(beforeOk.Value)))
        {
            var stu = doc.RootElement.GetProperty("studentProgress")[0];
            Assert.Equal(0, stu.GetProperty("items")[0].GetProperty("completedCount").GetInt32());
        }

        // 1) Professor aprova o Plano 1 -> já fica Approved, assina evo1 e incrementa a meta (mesmo com item Pending)
        var plansCtrl = new TreatmentPlansController(
            planRepo,
            NullLogger<TreatmentPlansController>.Instance,
            null!,
            prontuarioRepository: prontuarioRepo).WithUser("Professor", prof.Id, prof.Name);

        Assert.IsType<OkObjectResult>(await plansCtrl.Approve(plan1.Id));
        var reloadedPlan1 = await planRepo.GetByIdAsync(plan1.Id);
        var reloadedEvo1 = await prontuarioRepo.GetEvolutionByIdAsync(evo1.Id);
        Assert.Equal(TreatmentPlanStatus.Completed, reloadedPlan1!.Status);
        Assert.Equal(TreatmentItemStatus.Completed, reloadedPlan1.Items[0].Status);
        Assert.True(reloadedEvo1!.IsSignedByProfessor);

        var afterPlan1Ok = Assert.IsType<OkObjectResult>(await academicCtrl.GetGoalsProgress(semester.Id, clinic.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(afterPlan1Ok.Value)))
        {
            var stu = doc.RootElement.GetProperty("studentProgress")[0];
            Assert.Equal(1, stu.GetProperty("items")[0].GetProperty("completedCount").GetInt32());
        }

        // 2) Plano 2 (Draft, item Pending) + evolução pendente -> professor assina a evolução direto em EvolutionsController.Sign
        var plan2 = TreatmentPlan.Create(patient.Id, student.Id, "Plano 2");
        var item2 = TreatmentItem.Create(plan2.Id, Guid.NewGuid(), "Restauração Classe II", 0m, 26, null);
        plan2.Items.Add(item2);
        db.TreatmentPlans.Add(plan2);
        var evo2 = Evolution.Create(patient.Id, student.Id, prof.Id, clinic.Id, $"Restauração [item:{item2.Id}]");
        db.Evolutions.Add(evo2);
        await db.SaveChangesAsync();

        var evoCtrl = new EvolutionsController(
            prontuarioRepo,
            NullLogger<EvolutionsController>.Instance,
            null!,
            treatmentPlanRepository: planRepo).WithUser("Professor", prof.Id, prof.Name);

        Assert.IsType<OkObjectResult>(await evoCtrl.Sign(evo2.Id));
        var reloadedPlan2 = await planRepo.GetByIdAsync(plan2.Id);
        Assert.Equal(TreatmentPlanStatus.Completed, reloadedPlan2!.Status);
        Assert.Equal(TreatmentItemStatus.Completed, reloadedPlan2.Items[0].Status);

        // 3) Plano 3 (Draft, item Pending) SEM nenhuma evolução -> professor apenas aprova o plano
        var plan3 = TreatmentPlan.Create(patient.Id, student.Id, "Plano 3 Sem Evolução");
        var item3 = TreatmentItem.Create(plan3.Id, Guid.NewGuid(), "Restauração Classe V", 0m, 36, null);
        plan3.Items.Add(item3);
        db.TreatmentPlans.Add(plan3);
        await db.SaveChangesAsync();

        Assert.IsType<OkObjectResult>(await plansCtrl.Approve(plan3.Id));
        var reloadedPlan3 = await planRepo.GetByIdAsync(plan3.Id);
        Assert.Equal(TreatmentPlanStatus.Completed, reloadedPlan3!.Status);
        Assert.Equal(TreatmentItemStatus.Completed, reloadedPlan3.Items[0].Status);

        // Todos os 3 procedimentos assinados/concluídos devem somar 3 / 3 (100%, isMet = true)
        var finalOk = Assert.IsType<OkObjectResult>(await academicCtrl.GetGoalsProgress(semester.Id, clinic.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(finalOk.Value)))
        {
            var stu = doc.RootElement.GetProperty("studentProgress")[0];
            Assert.Equal(3, stu.GetProperty("items")[0].GetProperty("completedCount").GetInt32());
            Assert.Equal(100.0, stu.GetProperty("overallPercent").GetDouble());
            Assert.True(stu.GetProperty("items")[0].GetProperty("isMet").GetBoolean());
        }
    }

    [Fact]
    public async Task AcademicController_MatchesTreatmentPlanProcedures_AutoResolvesClinic_AllowsProfessorSemesters_AndReturnsStudentCompletedProcedures()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinicRepo = new ClinicRepository(db);
        var userRepo = new UserRepository(db);
        var planRepo = new TreatmentPlanRepository(db);
        var prontuarioRepo = new ProntuarioRepository(db);
        var apptRepo = new AppointmentRepository(db);

        // Cria duas clínicas para garantir que o fallback de clínica padrão (clínica 1) NÃO roube a evolução da clínica 2
        var clinicOther = Clinic.CreateBasic("Clínica Triagem", "Geral", 4, 8, 18);
        var clinicEndo = Clinic.CreateBasic("Endodontia", "Canal", 6, 8, 18);
        var prof = User.Create("Prof. Ricardo", "ricardo.endo@ufma.br", "", null, null, null, UserRole.Professor);
        var student = User.Create("Lucas Ferreira", "lucas.endo@ufma.br", "", null, null, null, UserRole.Student);
        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Maria Clara Paciente",
            CPF = "52998224725",
            BirthDate = new DateTime(1990, 8, 20, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.AddRange(clinicOther, clinicEndo);
        db.Users.AddRange(prof, student);
        db.Patients.Add(patient);
        await db.SaveChangesAsync();

        // 1) Verifica atributos [Authorize(Roles = "Admin,Coordinator,Professor")] nos endpoints de semestre
        var semesterActions = new[] { "CreateSemester", "UpdateSemester", "ActivateSemester", "DeleteSemester" };
        foreach (var actionName in semesterActions)
        {
            var method = typeof(AcademicController).GetMethod(actionName);
            Assert.NotNull(method);
            var authAttr = Assert.Single(method!.GetCustomAttributes(typeof(Microsoft.AspNetCore.Authorization.AuthorizeAttribute), inherit: false)
                .Cast<Microsoft.AspNetCore.Authorization.AuthorizeAttribute>());
            var roles = (authAttr.Roles ?? string.Empty).Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            Assert.Contains("Professor", roles);
            Assert.Contains("Coordinator", roles);
            Assert.Contains("Admin", roles);
            Assert.DoesNotContain("Student", roles);
        }

        // Professor cria, ativa e remove um semestre vazio e cria o semestre ativo oficial
        var academicCtrl = new AcademicController(
            academicRepo, clinicRepo, userRepo, planRepo, prontuarioRepo, apptRepo,
            NullLogger<AcademicController>.Instance).WithUser("Professor", prof.Id, prof.Name);

        var tempSemRes = Assert.IsType<ObjectResult>(await academicCtrl.CreateSemester(
            new SaveSemesterRequest("2027.0-Temp", DateTime.UtcNow.AddDays(-60), DateTime.UtcNow.AddDays(-10), false)));
        Assert.Equal(201, tempSemRes.StatusCode);
        using var tempDoc = JsonDocument.Parse(JsonSerializer.Serialize(tempSemRes.Value));
        var tempSemId = tempDoc.RootElement.GetProperty("id").GetGuid();
        Assert.IsType<NoContentResult>(await academicCtrl.ActivateSemester(tempSemId));
        Assert.IsType<NoContentResult>(await academicCtrl.DeleteSemester(tempSemId));

        var activeSemRes = Assert.IsType<ObjectResult>(await academicCtrl.CreateSemester(
            new SaveSemesterRequest("2027.2", DateTime.UtcNow.AddDays(-5), DateTime.UtcNow.AddDays(120), true)));
        Assert.Equal(201, activeSemRes.StatusCode);
        using var activeDoc = JsonDocument.Parse(JsonSerializer.Serialize(activeSemRes.Value));
        var semesterId = activeDoc.RootElement.GetProperty("id").GetGuid();

        // Recruta aluno na clínica Endodontia (segunda clínica) e cria meta com nome curto "Endodontia"
        Assert.IsType<ObjectResult>(await academicCtrl.EnrollClinicStudents(
            new EnrollClinicStudentsRequest(semesterId, clinicEndo.Id, "Turma B", new List<Guid> { student.Id })));
        Assert.IsType<ObjectResult>(await academicCtrl.CreateGoal(
            new SaveAcademicGoalRequest(semesterId, clinicEndo.Id, "Endodontia", 2, "Meta Canal", student.Id)));

        // 2) Plano de tratamento com procedimento do catálogo padrão "Tratamento Endodôntico (Canal)"
        var plan = TreatmentPlan.Create(patient.Id, student.Id, "Plano Endodôntico");
        var item = TreatmentItem.Create(plan.Id, Guid.NewGuid(), "Tratamento Endodôntico (Canal)", 0m, 16, null);
        plan.Items.Add(item);
        db.TreatmentPlans.Add(plan);
        await db.SaveChangesAsync();

        // Professor lança a evolução pelo Plano de Tratamento sem informar ClinicId explícito, passando StudentId do aluno
        var evoCtrl = new EvolutionsController(
            prontuarioRepo,
            NullLogger<EvolutionsController>.Instance,
            null!,
            appointmentRepository: apptRepo,
            userRepository: userRepo,
            treatmentPlanRepository: planRepo,
            patientRepository: new PatientRepository(db),
            academicRepository: academicRepo).WithUser("Professor", prof.Id, prof.Name);

        var createEvoRes = Assert.IsType<OkObjectResult>(await evoCtrl.Create(new CreateEvolutionRequest(
            PatientId: patient.Id,
            Description: $"Instrumentação e obturação do dente 16 [item:{item.Id}]",
            ProfessorId: prof.Id,
            ClinicId: null,
            StudentId: student.Id)));
        using var evoDoc = JsonDocument.Parse(JsonSerializer.Serialize(createEvoRes.Value));
        var evoId = evoDoc.RootElement.GetProperty("id").GetGuid();

        // A evolução deve ter sido atribuída ao aluno e auto-resolvida para clinicEndo (e não clinicOther!)
        var createdEvo = await prontuarioRepo.GetEvolutionByIdAsync(evoId);
        Assert.NotNull(createdEvo);
        Assert.Equal(student.Id, createdEvo!.StudentId);
        Assert.Equal(clinicEndo.Id, createdEvo.ClinicId);

        // Antes da assinatura do professor: contador = 0 e nenhum procedimento no popup
        var beforeSignOk = Assert.IsType<OkObjectResult>(await academicCtrl.GetGoalsProgress(semesterId, clinicEndo.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(beforeSignOk.Value)))
        {
            var stu = doc.RootElement.GetProperty("studentProgress")[0];
            Assert.Equal(0, stu.GetProperty("items")[0].GetProperty("completedCount").GetInt32());
            Assert.Equal(0, stu.GetProperty("completedProcedures").GetArrayLength());
        }

        // 3) Professor assina a evolução (único requisito) -> meta "Endodontia" casa com "Tratamento Endodôntico (Canal)"
        Assert.IsType<OkObjectResult>(await evoCtrl.Sign(evoId));

        var afterSignOk = Assert.IsType<OkObjectResult>(await academicCtrl.GetGoalsProgress(semesterId, clinicEndo.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(afterSignOk.Value)))
        {
            var stu = doc.RootElement.GetProperty("studentProgress")[0];
            Assert.Equal(1, stu.GetProperty("items")[0].GetProperty("completedCount").GetInt32());
            Assert.Equal(50.0, stu.GetProperty("overallPercent").GetDouble());

            // Popup do aluno retorna o procedimento realizado com descrição limpa (sem [item:...]), paciente e professor
            var procs = stu.GetProperty("completedProcedures");
            Assert.Equal(1, procs.GetArrayLength());
            var proc = procs[0];
            Assert.Equal("Tratamento Endodôntico (Canal)", proc.GetProperty("procedureName").GetString());
            Assert.Equal(16, proc.GetProperty("toothNumber").GetInt32());
            Assert.Equal("Instrumentação e obturação do dente 16", proc.GetProperty("description").GetString());
            Assert.Equal("Maria Clara Paciente", proc.GetProperty("patientName").GetString());
            Assert.Equal("Prof. Ricardo", proc.GetProperty("signedByProfessorName").GetString());
            Assert.NotEqual(JsonValueKind.Null, proc.GetProperty("signedAt").ValueKind);
        }
    }

    [Fact]
    public async Task AcademicController_PairsMergeIndividuals_SplitPreservesBoth_AndNonSharedProductionCountsPerPatientDay()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinicRepo = new ClinicRepository(db);
        var userRepo = new UserRepository(db);
        var planRepo = new TreatmentPlanRepository(db);
        var prontuarioRepo = new ProntuarioRepository(db);
        var apptRepo = new AppointmentRepository(db);

        var clinic = Clinic.CreateBasic("Dentística", "Restauradora", 6, 8, 18);
        var prof = User.Create("Prof. Beatriz", "beatriz.pair@ufma.br", "", null, null, null, UserRole.Professor);
        var ana = User.Create("Ana Silva", "ana.shared@ufma.br", "", null, null, null, UserRole.Student);
        var bruno = User.Create("Bruno Lima", "bruno.shared@ufma.br", "", null, null, null, UserRole.Student);
        var patient1 = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Qualquer",
            CPF = "52998224725",
            BirthDate = new DateTime(1988, 4, 10, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        var patient2 = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Dois",
            CPF = "39053344705",
            BirthDate = new DateTime(1992, 6, 12, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Clinics.Add(clinic);
        db.Users.AddRange(prof, ana, bruno);
        db.Patients.AddRange(patient1, patient2);
        await db.SaveChangesAsync();

        var semester = AcademicSemester.Create("2028.1", DateTime.UtcNow.AddDays(-10), DateTime.UtcNow.AddDays(120), isActive: true);
        await academicRepo.AddSemesterAsync(semester);

        var academicCtrl = new AcademicController(
            academicRepo, clinicRepo, userRepo, planRepo, prontuarioRepo, apptRepo,
            NullLogger<AcademicController>.Instance).WithUser("Professor", prof.Id, prof.Name);

        // 1) Recruta Ana e Bruno individualmente primeiro (2 vínculos individuais)
        Assert.IsType<ObjectResult>(await academicCtrl.EnrollClinicStudents(
            new EnrollClinicStudentsRequest(semester.Id, clinic.Id, "Turma A", new List<Guid> { ana.Id, bruno.Id })));
        var beforePairs = (await academicRepo.GetPairsAsync(semester.Id, clinic.Id)).ToList();
        Assert.Equal(2, beforePairs.Count);

        // 2) Junta Ana + Bruno em uma dupla -> os 2 vínculos individuais anteriores são mesclados automaticamente (fica apenas 1 dupla)
        var pairRes = Assert.IsType<ObjectResult>(await academicCtrl.CreatePair(
            new SaveStudentPairRequest(semester.Id, clinic.Id, "Turma A", ana.Id, bruno.Id)));
        Assert.Equal(201, pairRes.StatusCode);
        using var pairDoc = JsonDocument.Parse(JsonSerializer.Serialize(pairRes.Value));
        var pairId = pairDoc.RootElement.GetProperty("id").GetGuid();

        var afterMergePairs = (await academicRepo.GetPairsAsync(semester.Id, clinic.Id)).ToList();
        var mergedPair = Assert.Single(afterMergePairs);
        Assert.Equal(ana.Id, mergedPair.StudentAId);
        Assert.Equal(bruno.Id, mergedPair.StudentBId);
        Assert.Equal("Ana Silva / Bruno Lima", mergedPair.DisplayName);

        // 3) Ana registra 2 procedimentos no MESMO paciente no MESMO dia (conta como 1 atendimento)
        //    e 1 procedimento no MESMO paciente em OUTRO dia (passa a contar 2 atendimentos).
        //    Bruno registra 1 procedimento no Paciente Dois (conta como 1 atendimento só para Bruno).
        const string expectedObs = "Restauração classe II em resina composta A2 com polimento final";
        var plan1 = TreatmentPlan.Create(patient1.Id, ana.Id, "Plano Clínico", mergedPair.DisplayName);
        var item1 = TreatmentItem.Create(plan1.Id, Guid.NewGuid(), "Restauração de Resina", 0m, 16, expectedObs);
        var item2 = TreatmentItem.Create(plan1.Id, Guid.NewGuid(), "Profilaxia (Limpeza)", 0m, null, "Polimento coronário");
        var item3 = TreatmentItem.Create(plan1.Id, Guid.NewGuid(), "Aplicação de Flúor", 0m, null, "Retorno no dia seguinte");
        plan1.Items.Add(item1);
        plan1.Items.Add(item2);
        plan1.Items.Add(item3);

        var plan2 = TreatmentPlan.Create(patient2.Id, bruno.Id, "Plano Clínico 2", mergedPair.DisplayName);
        var itemBruno = TreatmentItem.Create(plan2.Id, Guid.NewGuid(), "Raspagem", 0m, 21, "Raspagem supragengival");
        plan2.Items.Add(itemBruno);

        db.TreatmentPlans.AddRange(plan1, plan2);
        await db.SaveChangesAsync();

        var day1 = DateTime.UtcNow.AddDays(-2).Date.AddHours(14);
        var day2 = DateTime.UtcNow.AddDays(-1).Date.AddHours(14);

        var evo1 = Evolution.Create(patient1.Id, ana.Id, prof.Id, clinic.Id,
            $"Restauração de Resina • Dente 16 — {expectedObs} [item:{item1.Id}]", mergedPair.DisplayName);
        evo1.CreatedAt = day1;
        evo1.Sign(prof.Id);

        var evo2 = Evolution.Create(patient1.Id, ana.Id, prof.Id, clinic.Id,
            $"Profilaxia (Limpeza) — Polimento coronário [item:{item2.Id}]", mergedPair.DisplayName);
        evo2.CreatedAt = day1.AddMinutes(30);
        evo2.Sign(prof.Id);

        var evo3 = Evolution.Create(patient1.Id, ana.Id, prof.Id, clinic.Id,
            $"Aplicação de Flúor — Retorno no dia seguinte [item:{item3.Id}]", mergedPair.DisplayName);
        evo3.CreatedAt = day2;
        evo3.Sign(prof.Id);

        var evoBruno = Evolution.Create(patient2.Id, bruno.Id, prof.Id, clinic.Id,
            $"Raspagem • Dente 21 — Raspagem supragengival [item:{itemBruno.Id}]", mergedPair.DisplayName);
        evoBruno.CreatedAt = day1;
        evoBruno.Sign(prof.Id);

        db.Evolutions.AddRange(evo1, evo2, evo3, evoBruno);
        await db.SaveChangesAsync();

        // 4) Produção NÃO compartilhada: Ana tem 2 atendimentos (3 procedimentos em 2 dias) e Bruno tem 1 atendimento (1 procedimento)
        var progOk = Assert.IsType<OkObjectResult>(await academicCtrl.GetGoalsProgress(semester.Id, clinic.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(progOk.Value)))
        {
            var students = doc.RootElement.GetProperty("studentProgress").EnumerateArray().ToList();
            Assert.Equal(2, students.Count);

            var anaRow = Assert.Single(students, s => s.GetProperty("studentName").GetString() == "Ana Silva");
            Assert.Equal("Ana Silva / Bruno Lima", anaRow.GetProperty("pairDisplayName").GetString());
            Assert.Equal(2, anaRow.GetProperty("attendancesTotal").GetInt32());
            Assert.Equal(3, anaRow.GetProperty("validatedProceduresTotal").GetInt32());
            var anaProcs = anaRow.GetProperty("completedProcedures").EnumerateArray().ToList();
            Assert.Equal(3, anaProcs.Count);
            Assert.All(anaProcs, p => Assert.False(p.GetProperty("isSharedFromPair").GetBoolean()));
            var restProc = Assert.Single(anaProcs, p => p.GetProperty("procedureName").GetString() == "Restauração de Resina");
            Assert.Equal(16, restProc.GetProperty("toothNumber").GetInt32());
            Assert.Equal(expectedObs, restProc.GetProperty("observation").GetString());
            Assert.Equal("Paciente Qualquer", restProc.GetProperty("patientName").GetString());

            var brunoRow = Assert.Single(students, s => s.GetProperty("studentName").GetString() == "Bruno Lima");
            Assert.Equal(1, brunoRow.GetProperty("attendancesTotal").GetInt32());
            Assert.Equal(1, brunoRow.GetProperty("validatedProceduresTotal").GetInt32());
            var brunoProc = Assert.Single(brunoRow.GetProperty("completedProcedures").EnumerateArray());
            Assert.Equal("Raspagem", brunoProc.GetProperty("procedureName").GetString());
            Assert.False(brunoProc.GetProperty("isSharedFromPair").GetBoolean());

            var pairRow = Assert.Single(doc.RootElement.GetProperty("pairProgress").EnumerateArray());
            Assert.Equal(2, pairRow.GetProperty("studentAAttendancesTotal").GetInt32());
            Assert.Equal(1, pairRow.GetProperty("studentBAttendancesTotal").GetInt32());
            Assert.Equal(3, pairRow.GetProperty("attendancesTotal").GetInt32());
        }

        // 5) Separar dupla preserva ambos os alunos como vínculos individuais na clínica
        Assert.IsType<OkObjectResult>(await academicCtrl.SplitPair(pairId));
        var afterSplitPairs = (await academicRepo.GetPairsAsync(semester.Id, clinic.Id)).ToList();
        Assert.Equal(2, afterSplitPairs.Count);
        Assert.All(afterSplitPairs, p => Assert.Null(p.StudentBId));
        Assert.Contains(afterSplitPairs, p => p.StudentAId == ana.Id);
        Assert.Contains(afterSplitPairs, p => p.StudentAId == bruno.Id);
    }

    [Fact]
    public async Task AcademicController_ClearPairs_RemovesAllLinksAndLegacyGoals_AndPreventsGhostStudents()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinicRepo = new ClinicRepository(db);
        var userRepo = new UserRepository(db);
        var planRepo = new TreatmentPlanRepository(db);
        var prontuarioRepo = new ProntuarioRepository(db);
        var apptRepo = new AppointmentRepository(db);

        var clinicA = Clinic.CreateBasic("Dentística", "Restauradora", 6, 8, 18);
        var clinicB = Clinic.CreateBasic("Endodontia", "Canal", 6, 8, 18);
        var prof = User.Create("Prof. Clara", "clara.clear@ufma.br", "", null, null, null, UserRole.Professor);
        var ana = User.Create("Ana Limpeza", "ana.clear@ufma.br", "", null, null, null, UserRole.Student);
        var bruno = User.Create("Bruno Limpeza", "bruno.clear@ufma.br", "", null, null, null, UserRole.Student);
        db.Clinics.AddRange(clinicA, clinicB);
        db.Users.AddRange(prof, ana, bruno);
        await db.SaveChangesAsync();

        var semester = AcademicSemester.Create("2028.2", DateTime.UtcNow.AddDays(-5), DateTime.UtcNow.AddDays(120), isActive: true);
        await academicRepo.AddSemesterAsync(semester);

        // Cria vínculos nas duas clínicas + uma meta legada individual sem vínculo para Bruno em clinicB
        await academicRepo.AddPairAsync(StudentPair.Create(semester.Id, clinicA.Id, "Turma A", ana.Id, bruno.Id, "Ana Limpeza / Bruno Limpeza"));
        await academicRepo.AddPairAsync(StudentPair.Create(semester.Id, clinicB.Id, "Turma B", ana.Id, null, "Ana Limpeza"));
        await academicRepo.AddGoalAsync(AcademicGoal.Create(semester.Id, clinicB.Id, "Endodontia", 2, "Meta legada", bruno.Id));

        var ctrl = new AcademicController(
            academicRepo, clinicRepo, userRepo, planRepo, prontuarioRepo, apptRepo,
            NullLogger<AcademicController>.Instance).WithUser("Professor", prof.Id, prof.Name);

        // Meta legada individual de Bruno em clinicB NÃO gera aluno fantasma em studentProgress
        var progClinicB = Assert.IsType<OkObjectResult>(await ctrl.GetGoalsProgress(semester.Id, clinicB.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(progClinicB.Value)))
        {
            var students = doc.RootElement.GetProperty("studentProgress").EnumerateArray().ToList();
            var onlyAna = Assert.Single(students);
            Assert.Equal("Ana Limpeza", onlyAna.GetProperty("studentName").GetString());
        }

        // Limpa apenas clinicA -> clinicB permanece intacta
        var clearA = Assert.IsType<OkObjectResult>(await ctrl.ClearPairs(semester.Id, clinicA.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(clearA.Value)))
        {
            Assert.Equal(1, doc.RootElement.GetProperty("removedPairsCount").GetInt32());
        }
        Assert.Empty(await academicRepo.GetPairsAsync(semester.Id, clinicA.Id));
        Assert.Single(await academicRepo.GetPairsAsync(semester.Id, clinicB.Id));

        // Limpa todo o semestre (clinicId = null) -> remove vínculos restantes E metas legadas, liberando DeleteSemester
        var clearAll = Assert.IsType<OkObjectResult>(await ctrl.ClearPairs(semester.Id, null));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(clearAll.Value)))
        {
            Assert.Equal(1, doc.RootElement.GetProperty("removedPairsCount").GetInt32());
            Assert.Equal(1, doc.RootElement.GetProperty("removedGoalsCount").GetInt32());
        }
        Assert.Empty(await academicRepo.GetPairsAsync(semester.Id, null, includeInactive: true));
        Assert.Empty(await academicRepo.GetGoalsAsync(semester.Id, null));
        Assert.IsType<NoContentResult>(await ctrl.DeleteSemester(semester.Id));
    }

    [Fact]
    public async Task AcademicController_DeleteSemester_RemovesSemesterWithPairsAndGoalsAtomically()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinicRepo = new ClinicRepository(db);
        var userRepo = new UserRepository(db);
        var planRepo = new TreatmentPlanRepository(db);
        var prontuarioRepo = new ProntuarioRepository(db);
        var apptRepo = new AppointmentRepository(db);

        var prof = User.Create("Prof Atomico", "prof.atomico@odonto.edu.br", "", null, null, null, UserRole.Professor);
        var studentA = User.Create("Aluno Atomico A", "aluno.a.atomico@odonto.edu.br", "", null, null, null, UserRole.Student);
        var studentB = User.Create("Aluno Atomico B", "aluno.b.atomico@odonto.edu.br", "", null, null, null, UserRole.Student);
        db.Users.AddRange(prof, studentA, studentB);

        var clinic = Clinic.CreateBasic("Clínica Atômica", "Dentística", 5, 8, 18);
        db.Clinics.Add(clinic);

        var semester = AcademicSemester.Create("2026.2-Atomico", new DateTime(2026, 8, 1, 0, 0, 0, DateTimeKind.Utc), new DateTime(2026, 12, 15, 0, 0, 0, DateTimeKind.Utc), true);
        db.AcademicSemesters.Add(semester);
        await db.SaveChangesAsync();

        await academicRepo.AddPairAsync(StudentPair.Create(semester.Id, clinic.Id, "Turma A", studentA.Id, studentB.Id, "Dupla Atômica"));
        await academicRepo.AddGoalAsync(AcademicGoal.Create(semester.Id, clinic.Id, "Restauração", 3, "Meta Atômica", studentA.Id));

        var ctrl = new AcademicController(
            academicRepo, clinicRepo, userRepo, planRepo, prontuarioRepo, apptRepo,
            NullLogger<AcademicController>.Instance).WithUser("Professor", prof.Id, prof.Name);

        var result = await ctrl.DeleteSemester(semester.Id);
        Assert.IsType<NoContentResult>(result);
        Assert.Null(await academicRepo.GetSemesterByIdAsync(semester.Id));
        Assert.Empty(await academicRepo.GetPairsAsync(semester.Id, null, includeInactive: true));
        Assert.Empty(await academicRepo.GetGoalsAsync(semester.Id, null));
    }

    [Fact]
    public async Task AcademicController_SplitPair_SplitsIntoTwoIndividualPairsAtomically()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinicRepo = new ClinicRepository(db);
        var userRepo = new UserRepository(db);
        var planRepo = new TreatmentPlanRepository(db);
        var prontuarioRepo = new ProntuarioRepository(db);
        var apptRepo = new AppointmentRepository(db);

        var prof = User.Create("Prof Split", "prof.split@odonto.edu.br", "", null, null, null, UserRole.Professor);
        var studentA = User.Create("Aluno Split A", "aluno.a.split@odonto.edu.br", "", null, null, null, UserRole.Student);
        var studentB = User.Create("Aluno Split B", "aluno.b.split@odonto.edu.br", "", null, null, null, UserRole.Student);
        db.Users.AddRange(prof, studentA, studentB);

        var clinic = Clinic.CreateBasic("Clínica Split", "Dentística", 5, 8, 18);
        db.Clinics.Add(clinic);

        var semester = AcademicSemester.Create("2026.2-Split", new DateTime(2026, 8, 1, 0, 0, 0, DateTimeKind.Utc), new DateTime(2026, 12, 15, 0, 0, 0, DateTimeKind.Utc), true);
        db.AcademicSemesters.Add(semester);
        await db.SaveChangesAsync();

        var pair = StudentPair.Create(semester.Id, clinic.Id, "Turma Split", studentA.Id, studentB.Id, "Aluno Split A / Aluno Split B");
        await academicRepo.AddPairAsync(pair);

        var ctrl = new AcademicController(
            academicRepo, clinicRepo, userRepo, planRepo, prontuarioRepo, apptRepo,
            NullLogger<AcademicController>.Instance).WithUser("Professor", prof.Id, prof.Name);

        var ok = Assert.IsType<OkObjectResult>(await ctrl.SplitPair(pair.Id));
        using (var doc = JsonDocument.Parse(JsonSerializer.Serialize(ok.Value)))
        {
            var pairs = doc.RootElement.GetProperty("pairs").EnumerateArray().ToList();
            Assert.Equal(2, pairs.Count);
        }

        var storedPairs = (await academicRepo.GetPairsAsync(semester.Id, clinic.Id)).ToList();
        Assert.Equal(2, storedPairs.Count);
        Assert.All(storedPairs, p => Assert.Null(p.StudentBId));
        Assert.Contains(storedPairs, p => p.StudentAId == studentA.Id);
        Assert.Contains(storedPairs, p => p.StudentAId == studentB.Id);
    }

    [Fact]
    public async Task AcademicController_CreatePair_MergesRedundantIndividualsAtomically()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var academicRepo = new AcademicRepository(db);
        var clinicRepo = new ClinicRepository(db);
        var userRepo = new UserRepository(db);
        var planRepo = new TreatmentPlanRepository(db);
        var prontuarioRepo = new ProntuarioRepository(db);
        var apptRepo = new AppointmentRepository(db);

        var prof = User.Create("Prof Merge", "prof.merge@odonto.edu.br", "", null, null, null, UserRole.Professor);
        var studentA = User.Create("Aluno Merge A", "aluno.a.merge@odonto.edu.br", "", null, null, null, UserRole.Student);
        var studentB = User.Create("Aluno Merge B", "aluno.b.merge@odonto.edu.br", "", null, null, null, UserRole.Student);
        db.Users.AddRange(prof, studentA, studentB);

        var clinic = Clinic.CreateBasic("Clínica Merge", "Dentística", 5, 8, 18);
        db.Clinics.Add(clinic);

        var semester = AcademicSemester.Create("2026.2-Merge", new DateTime(2026, 8, 1, 0, 0, 0, DateTimeKind.Utc), new DateTime(2026, 12, 15, 0, 0, 0, DateTimeKind.Utc), true);
        db.AcademicSemesters.Add(semester);
        await db.SaveChangesAsync();

        await academicRepo.AddPairAsync(StudentPair.Create(semester.Id, clinic.Id, "Turma M", studentA.Id, null, studentA.Name));
        await academicRepo.AddPairAsync(StudentPair.Create(semester.Id, clinic.Id, "Turma M", studentB.Id, null, studentB.Name));

        var ctrl = new AcademicController(
            academicRepo, clinicRepo, userRepo, planRepo, prontuarioRepo, apptRepo,
            NullLogger<AcademicController>.Instance).WithUser("Professor", prof.Id, prof.Name);

        var created = await ctrl.CreatePair(new SaveStudentPairRequest(
            semester.Id,
            clinic.Id,
            "Turma M",
            studentA.Id,
            studentB.Id,
            null,
            true));
        var obj = Assert.IsType<ObjectResult>(created);
        Assert.Equal(201, obj.StatusCode);

        var storedPairs = (await academicRepo.GetPairsAsync(semester.Id, clinic.Id)).ToList();
        var singlePair = Assert.Single(storedPairs);
        Assert.Equal(studentA.Id, singlePair.StudentAId);
        Assert.Equal(studentB.Id, singlePair.StudentBId);
    }

    [Fact]
    public async Task UserRepository_HasClinicalOrAcademicReferencesAsync_DetectsAttachmentUploader()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var userRepo = new UserRepository(db);

        var uploader = User.Create("Uploader Ref", "uploader.ref@odonto.edu.br", "", null, null, null, UserRole.Student);
        var unused = User.Create("Unused Ref", "unused.ref@odonto.edu.br", "", null, null, null, UserRole.Student);
        db.Users.AddRange(uploader, unused);

        var patient = new Patient
        {
            Id = Guid.NewGuid(),
            FullName = "Paciente Ref",
            CPF = "52998224725",
            BirthDate = new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true
        };
        db.Patients.Add(patient);
        db.Attachments.Add(new Attachment
        {
            Id = Guid.NewGuid(),
            PatientId = patient.Id,
            FileName = "rx.png",
            FileType = "Image",
            Url = "/uploads/rx.png",
            UploadedByUserId = uploader.Id
        });
        await db.SaveChangesAsync();

        Assert.True(await userRepo.HasClinicalOrAcademicReferencesAsync(uploader.Id));
        Assert.False(await userRepo.HasClinicalOrAcademicReferencesAsync(unused.Id));
    }
}
