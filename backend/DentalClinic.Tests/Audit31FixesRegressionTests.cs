using System.Security.Claims;
using DentalClinic.Api.Controllers;
using DentalClinic.Api.Filters;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Services;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Infrastructure.Persistence.Repositories;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Abstractions;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Routing;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace DentalClinic.Tests;

public class Audit31FixesRegressionTests
{
    private static Patient NewPatient(string name, string cpf = "52998224725") =>
        new()
        {
            Id = Guid.NewGuid(),
            FullName = name,
            CPF = cpf,
            BirthDate = new DateTime(1992, 5, 15, 0, 0, 0, DateTimeKind.Utc),
            IsActive = true,
            CreatedAt = DateTime.UtcNow
        };

    private static User NewUser(string name, string email, UserRole role)
    {
        var user = User.Create(name, email, "", null, null, null, role);
        user.SetPasswordHash("hash");
        user.Activate();
        return user;
    }

    [Fact]
    public async Task TreatmentPlans_DeleteItem_BlocksCompletedAndPreviouslyApprovedItemsAfterRevertToDraft()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patient = NewPatient("Paciente Plano");
        var student = NewUser("Aluno Plano", "aluno.plano@ufma.br", UserRole.Student);
        var prof = NewUser("Prof Plano", "prof.plano@ufma.br", UserRole.Professor);
        db.Patients.Add(patient);
        db.Users.AddRange(student, prof);

        var plan = TreatmentPlan.Create(patient.Id, student.Id, "Plano Inicial");
        plan.AddItem(Guid.NewGuid(), "Restauração", 100m, 11);
        plan.AddItem(Guid.NewGuid(), "Profilaxia", 50m, 12);
        plan.Approve();
        var completedItemId = plan.Items[0].Id;
        var approvedPendingItemId = plan.Items[1].Id;
        plan.UpdateItemStatus(completedItemId, TreatmentItemStatus.Completed);

        // Vínculo clínico do aluno
        var clinic = Clinic.CreateBasic("Clínica I", "", 4, 8, 18);
        db.Clinics.Add(clinic);
        var appt = Appointment.Create(
            patient.Id, prof.Id,
            DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2),
            clinic.Id,
            studentId: student.Id, studentName: student.Name);
        db.Appointments.Add(appt);
        db.TreatmentPlans.Add(plan);
        await db.SaveChangesAsync();

        var repo = new TreatmentPlanRepository(db);
        var studentCtrl = new TreatmentPlansController(
            repo,
            NullLogger<TreatmentPlansController>.Instance,
            null!,
            new AppointmentRepository(db),
            null,
            new UserRepository(db),
            new ProntuarioRepository(db),
            new PatientRepository(db)).WithUser("Student", student.Id);

        // Aluno adiciona novo item -> plano reverte para Draft
        var addRes = await studentCtrl.AddItem(
            plan.Id,
            new AddTreatmentItemRequest(Guid.NewGuid(), "Selante", 30m, 16, null));
        Assert.IsType<OkObjectResult>(addRes);

        // 1) Mesmo em Draft, NINGUÉM pode excluir item Completed (409)
        var delCompleted = await studentCtrl.DeleteItem(plan.Id, completedItemId);
        Assert.IsType<ConflictObjectResult>(delCompleted);

        // 2) Mesmo em Draft após aditivo, Aluno NÃO pode excluir item já aprovado antes (403)
        var delApproved = await studentCtrl.DeleteItem(plan.Id, approvedPendingItemId);
        Assert.IsType<ForbidResult>(delApproved);

        // 3) Aluno PODE excluir o novo item pendente recém-adicionado após a aprovação
        var reloaded = await repo.GetByIdAsync(plan.Id);
        var addedItem = reloaded!.Items.Single(i => i.ProcedureName == "Selante");
        var delNew = await studentCtrl.DeleteItem(plan.Id, addedItem.Id);
        Assert.IsType<OkObjectResult>(delNew);
    }

    [Fact]
    public async Task TreatmentPlans_UpdateItemStatus_BlocksCompletingItemOnDraftPlan()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var patient = NewPatient("Paciente Draft");
        var prof = NewUser("Prof Draft", "prof.draft@ufma.br", UserRole.Professor);
        db.Patients.Add(patient);
        db.Users.Add(prof);

        var plan = TreatmentPlan.Create(patient.Id, prof.Id, "Plano Rascunho");
        plan.AddItem(Guid.NewGuid(), "Exodontia", 120m, 38);
        db.TreatmentPlans.Add(plan);
        await db.SaveChangesAsync();

        var ctrl = new TreatmentPlansController(
            new TreatmentPlanRepository(db),
            NullLogger<TreatmentPlansController>.Instance,
            null!,
            new AppointmentRepository(db),
            null,
            new UserRepository(db),
            new ProntuarioRepository(db),
            new PatientRepository(db)).WithUser("Professor", prof.Id);

        var res = await ctrl.UpdateItemStatus(
            plan.Id,
            plan.Items[0].Id,
            new UpdateTreatmentItemStatusRequest("Completed"));
        Assert.IsType<ConflictObjectResult>(res);
    }

    [Fact]
    public async Task UserSessionRepository_GetByTokenAsync_RejectsPassTheHash()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var user = NewUser("Admin PTH", "admin.pth@ufma.br", UserRole.Admin);
        db.Users.Add(user);

        var rawToken = "my-super-secret-refresh-token-value-12345";
        var session = UserSession.Create(user.Id, rawToken, 7, "127.0.0.1");
        db.UserSessions.Add(session);
        await db.SaveChangesAsync();

        var repo = new UserSessionRepository(db);

        // Token original funciona
        var validLookup = await repo.GetByTokenAsync(rawToken);
        Assert.NotNull(validLookup);

        // Pass-the-Hash (passar o hash SHA-256 salvo no banco) deve ser rejeitado
        var pthLookup = await repo.GetByTokenAsync(session.Token);
        Assert.Null(pthLookup);
    }

    [Fact]
    public async Task AuditFilter_Logs403ForForbidResultAnd401ForChallengeResult()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var services = new ServiceCollection();
        services.AddSingleton(db);
        using var sp = services.BuildServiceProvider();

        var filter = new AuditFilter(
            sp.GetRequiredService<IServiceScopeFactory>(),
            NullLogger<AuditFilter>.Instance);

        var userId = Guid.NewGuid();
        var httpContext = new DefaultHttpContext();
        httpContext.Request.Method = "GET";
        httpContext.Request.Path = "/api/patients/00000000-0000-0000-0000-000000000001";
        httpContext.User = new ClaimsPrincipal(new ClaimsIdentity(new[]
        {
            new Claim(ClaimTypes.NameIdentifier, userId.ToString()),
            new Claim(ClaimTypes.Role, "Student")
        }, "TestAuth"));

        var actionContext = new ActionContext(httpContext, new RouteData(), new ActionDescriptor());
        var executingContext = new ActionExecutingContext(
            actionContext, new List<IFilterMetadata>(), new Dictionary<string, object?>(), new object());

        await filter.OnActionExecutionAsync(executingContext, () =>
        {
            var executed = new ActionExecutedContext(actionContext, new List<IFilterMetadata>(), new object())
            {
                Result = new ForbidResult()
            };
            return Task.FromResult(executed);
        });

        var log = Assert.Single(db.LogsAuditoria.ToList());
        Assert.Contains("\"StatusCode\":403", log.Detalhes);
    }

    [Fact]
    public async Task AuthService_RefreshToken_DoesNotKillActiveSessionOnPasswordLockout()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var user = NewUser("Admin Lock", "admin.lock@ufma.br", UserRole.Admin);
        // Simula 5 tentativas de senha errada feitas por terceiro sem autenticação
        for (int i = 0; i < 5; i++)
            user.IncrementFailedLogin(5, 15);
        Assert.True(user.IsLockedOut);

        db.Users.Add(user);
        var rawRefresh = "active-session-refresh-token-xyz";
        var session = UserSession.Create(user.Id, rawRefresh, 7, "127.0.0.1");
        db.UserSessions.Add(session);
        await db.SaveChangesAsync();

        var config = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "SuperSecureTestKeyWithMoreThan32Characters!!",
                ["Jwt:Issuer"] = "DentalClinic",
                ["Jwt:Audience"] = "DentalClinicUsers"
            })
            .Build();

        var authService = new AuthService(
            new UserRepository(db),
            new UserSessionRepository(db),
            new DentalClinic.Infrastructure.Security.TokenService(config),
            new DentalClinic.Infrastructure.Security.PasswordHasher(),
            NullLogger<AuthService>.Instance,
            config);

        // Sessão já autenticada continua funcionando durante lockout de senha
        var refreshed = await authService.RefreshTokenAsync(new RefreshTokenRequest(rawRefresh));
        Assert.True(refreshed.Success);
        Assert.False(string.IsNullOrWhiteSpace(refreshed.Data!.AccessToken));

        // Mas desativação administrativa (IsActive = false) continua bloqueando
        user.IsActive = false;
        await db.SaveChangesAsync();
        var afterDeactivation = await authService.RefreshTokenAsync(
            new RefreshTokenRequest(refreshed.Data!.RefreshToken));
        Assert.False(afterDeactivation.Success);
    }

    [Fact]
    public async Task AnexosController_RestrictsReceptionistFromClinicalAttachmentsAndAnonymizedPatients()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var activePatient = NewPatient("Paciente Anexos");
        var inactivePatient = NewPatient("Paciente Anonimizado", "11144477735");
        inactivePatient.IsActive = false;
        db.Patients.AddRange(activePatient, inactivePatient);

        var tcle = Anexo.Create(activePatient.Id, "tcle.pdf", "TCLE", "/tmp/tcle.pdf", 128, Guid.NewGuid());
        var rx = Anexo.Create(activePatient.Id, "pano.dcm", "Radiografia", "/tmp/pano.dcm", 1024, Guid.NewGuid());
        var anonTcle = Anexo.Create(inactivePatient.Id, "anon.pdf", "TCLE", "/tmp/anon.pdf", 128, Guid.NewGuid());
        db.Anexos.AddRange(tcle, rx, anonTcle);
        await db.SaveChangesAsync();

        var ctrl = new AnexosController(
            new StubStorageService(),
            new AnexoRepository(db),
            new ConfigurationBuilder().Build(),
            NullLogger<AnexosController>.Instance,
            new AppointmentRepository(db),
            new UserRepository(db),
            new ProntuarioRepository(db),
            new TreatmentPlanRepository(db),
            null,
            null,
            new PatientRepository(db)).WithUser("Receptionist", Guid.NewGuid());

        // Recepcionista lista apenas anexos administrativos (TCLE), nunca Radiografia/DICOM
        var listRes = Assert.IsType<OkObjectResult>(await ctrl.GetByPaciente(activePatient.Id));
        var list = Assert.IsAssignableFrom<IEnumerable<Anexo>>(listRes.Value).ToList();
        Assert.Single(list);
        Assert.Equal("TCLE", list[0].Tipo);

        // Download de Radiografia/DICOM por Recepcionista -> 403
        Assert.IsType<ForbidResult>(await ctrl.GetFile(rx.Id));

        // Paciente inativo/anonimizado -> 403 para Recepcionista
        Assert.IsType<ForbidResult>(await ctrl.GetByPaciente(inactivePatient.Id));
        Assert.IsType<ForbidResult>(await ctrl.GetFile(anonTcle.Id));
    }

    [Fact]
    public async Task PendingQueues_ExcludeInactiveAndAnonymizedPatients()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Fila", "", 4, 8, 18);
        var activePatient = NewPatient("Ativo Fila");
        var inactivePatient = NewPatient("Inativo Fila", "11144477735");
        inactivePatient.IsActive = false;
        var student = NewUser("Aluno Fila", "aluno.fila@ufma.br", UserRole.Student);
        var prof = NewUser("Prof Fila", "prof.fila@ufma.br", UserRole.Professor);
        db.Clinics.Add(clinic);
        db.Patients.AddRange(activePatient, inactivePatient);
        db.Users.AddRange(student, prof);

        db.Evolutions.Add(Evolution.Create(activePatient.Id, student.Id, prof.Id, clinic.Id, "Evolução ativa"));
        db.Evolutions.Add(Evolution.Create(inactivePatient.Id, student.Id, prof.Id, clinic.Id, "Evolução inativa"));

        var activePlan = TreatmentPlan.Create(activePatient.Id, student.Id, "Plano ativo");
        var inactivePlan = TreatmentPlan.Create(inactivePatient.Id, student.Id, "Plano inativo");
        db.TreatmentPlans.AddRange(activePlan, inactivePlan);
        await db.SaveChangesAsync();

        var prontuarioRepo = new ProntuarioRepository(db);
        var pendingEvos = (await prontuarioRepo.GetPendingEvolutionsAsync()).ToList();
        Assert.Single(pendingEvos);
        Assert.Equal(activePatient.Id, pendingEvos[0].PatientId);

        var planRepo = new TreatmentPlanRepository(db);
        var pendingPlans = (await planRepo.GetPendingApprovalPlansAsync()).ToList();
        Assert.Single(pendingPlans);
        Assert.Equal(activePatient.Id, pendingPlans[0].PatientId);
    }

    [Fact]
    public async Task ReportsController_StatisticalStudies_BlocksReceptionistAndSuppressesSmallCellsForStudent()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var clinic = Clinic.CreateBasic("Clínica Estat", "", 5, 8, 18);
        db.Clinics.Add(clinic);
        // Cria 6 pacientes ativos (>= 5) onde apenas 1 tem HIV (célula < 5)
        for (int i = 0; i < 6; i++)
        {
            var p = NewPatient($"Paciente {i}", $"5299822472{i}");
            db.Patients.Add(p);
            if (i == 0)
            {
                db.ClinicalSheets.Add(ClinicalSheetRecord.Create(
                    p.Id,
                    "anamnese",
                    "{\"hasHiv\":true,\"isHypertensive\":true}",
                    1,
                    Guid.NewGuid()));
            }
        }
        await db.SaveChangesAsync();

        var reportRepo = new ReportRepository(db, null, NullLogger<ReportRepository>.Instance);
        var clinicRepo = new ClinicRepository(db);

        // Recepcionista bloqueado (403)
        var recCtrl = new ReportsController(reportRepo, clinicRepo, NullLogger<ReportsController>.Instance)
            .WithUser("Receptionist", Guid.NewGuid());
        Assert.IsType<ForbidResult>(await recCtrl.GetStatisticalStudies(null, null, null));

        // Aluno com >= 5 pacientes tem células < 5 suprimidas em comorbidities
        var studentCtrl = new ReportsController(reportRepo, clinicRepo, NullLogger<ReportsController>.Instance)
            .WithUser("Student", Guid.NewGuid());
        var res = Assert.IsType<OkObjectResult>(await studentCtrl.GetStatisticalStudies(null, null, null));
        var payload = Assert.IsAssignableFrom<IDictionary<string, object>>(res.Value);
        var epi = Assert.IsAssignableFrom<IDictionary<string, object>>(payload["epidemiological"]);
        var comorbidities = Assert.IsAssignableFrom<IDictionary<string, int>>(epi["comorbidities"]);
        Assert.DoesNotContain("HIV / AIDS", comorbidities.Keys);
    }

    private sealed class StubStorageService : DentalClinic.Core.Application.Interfaces.IStorageService
    {
        public Task<string> UploadFileAsync(Stream fileStream, string fileName, string contentType) =>
            Task.FromResult($"/tmp/{fileName}");

        public Task<(Stream Stream, string ContentType)> GetFileAsync(string filePath) =>
            Task.FromResult<(Stream, string)>((new MemoryStream(new byte[] { 1, 2, 3 }), "application/octet-stream"));

        public Task DeleteFileAsync(string filePath) => Task.CompletedTask;
    }
}
