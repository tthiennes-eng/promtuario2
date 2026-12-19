using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Api.Controllers;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Domain.Entities;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace DentalClinic.Tests;

public class DomainAndControllerTests
{
    [Fact]
    public void Appointment_Create_RejectsEndTimeLessOrEqualStartTime()
    {
        var now = DateTime.UtcNow;
        Assert.Throws<InvalidOperationException>(() =>
            Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), now, now, Guid.NewGuid()));
    }

    [Fact]
    public void Appointment_LifecycleTransitions_AndTerminalGuards()
    {
        var start = new DateTime(2026, 12, 1, 9, 0, 0, DateTimeKind.Utc);
        var end = start.AddHours(1);
        var appt = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), start, end, Guid.NewGuid(), "Restauração");

        Assert.Equal(AppointmentStatus.Scheduled, appt.Status);

        var newStart = start.AddDays(2);
        var newEnd = newStart.AddHours(1);
        appt.Reschedule(newStart, newEnd);
        Assert.Equal(newStart, appt.StartTime);
        Assert.Equal(newEnd, appt.EndTime);

        appt.RegisterArrival();
        Assert.Equal(AppointmentStatus.Arrived, appt.Status);
        Assert.NotNull(appt.ArrivalTime);

        appt.RegisterStart();
        Assert.Equal(AppointmentStatus.InProgress, appt.Status);
        Assert.NotNull(appt.ActualStartTime);

        appt.RegisterFinish();
        Assert.Equal(AppointmentStatus.Completed, appt.Status);
        Assert.NotNull(appt.ActualEndTime);
        Assert.True(appt.IsTerminalStatus);

        Assert.Throws<InvalidOperationException>(() => appt.RegisterStart());
        Assert.Throws<InvalidOperationException>(() => appt.Reschedule(newStart.AddDays(1), newEnd.AddDays(1)));
        // MED-03: Completed não pode mais ser sobrescrito via UpdateStatus
        Assert.Throws<InvalidOperationException>(() => appt.UpdateStatus(AppointmentStatus.NoShow));

        var noShowAppt = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), start, end, Guid.NewGuid());
        noShowAppt.UpdateStatus(AppointmentStatus.NoShow);
        Assert.Equal(AppointmentStatus.NoShow, noShowAppt.Status);
        Assert.Throws<InvalidOperationException>(() => noShowAppt.Reschedule(newStart.AddDays(2), newEnd.AddDays(2)));
    }

    [Fact]
    public void TreatmentPlan_Transitions_Draft_Approved_InProgress_Completed()
    {
        var plan = TreatmentPlan.Create(Guid.NewGuid(), Guid.NewGuid(), "Plano Reabilitador");
        Assert.Equal(TreatmentPlanStatus.Draft, plan.Status);

        plan.Approve();
        Assert.Equal(TreatmentPlanStatus.Approved, plan.Status);

        plan.AddItem(Guid.NewGuid(), "Restauração", 0m, 16, null);
        plan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, null, null);
        var first = plan.Items[0];
        var second = plan.Items[1];

        Assert.True(plan.UpdateItemStatus(first.Id, TreatmentItemStatus.Completed));
        Assert.Equal(TreatmentPlanStatus.InProgress, plan.Status);

        Assert.True(plan.UpdateItemStatus(second.Id, TreatmentItemStatus.Completed));
        Assert.Equal(TreatmentPlanStatus.Completed, plan.Status);
    }

    [Fact]
    public async Task AppointmentsController_UpdateStatus_AcceptsIntAndAliases_AndRejectsInvalid()
    {
        var appt = Appointment.Create(
            Guid.NewGuid(),
            Guid.NewGuid(),
            DateTime.UtcNow.AddHours(1),
            DateTime.UtcNow.AddHours(2),
            Guid.NewGuid());

        var repo = new InMemoryAppointmentRepo(appt);
        var controller = new AppointmentsController(
            repo, null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!)
            .WithUser("Admin");

        using (var doc = JsonDocument.Parse("7"))
        {
            var result = await controller.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
            Assert.IsType<NoContentResult>(result);
            Assert.Equal(AppointmentStatus.NoShow, appt.Status);
        }

        using (var doc = JsonDocument.Parse("\"falta\""))
        {
            var result = await controller.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
            Assert.IsType<NoContentResult>(result);
            Assert.Equal(AppointmentStatus.NoShow, appt.Status);
        }

        using (var doc = JsonDocument.Parse("\"confirmed\""))
        {
            var result = await controller.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
            Assert.IsType<NoContentResult>(result);
            Assert.Equal(AppointmentStatus.Confirmed, appt.Status);
        }

        using (var doc = JsonDocument.Parse("\"status_inexistente\""))
        {
            var result = await controller.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
            Assert.IsType<BadRequestObjectResult>(result);
        }
    }

    [Fact]
    public async Task AppointmentsController_Reschedule_RejectsConflict_AndAllowsNoShowSlot()
    {
        var clinicId = Guid.NewGuid();
        var t1 = new DateTime(2026, 12, 5, 9, 0, 0, DateTimeKind.Utc);
        var t2 = new DateTime(2026, 12, 5, 10, 0, 0, DateTimeKind.Utc);
        var a1 = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), t1, t1.AddHours(1), clinicId);
        var a2 = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), t2, t2.AddHours(1), clinicId);

        var repo = new InMemoryAppointmentRepo(a1, a2);
        var controller = new AppointmentsController(
            repo, null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!)
            .WithUser("Receptionist");

        var conflict = await controller.Reschedule(a2.Id, new RescheduleRequest(t1, t1.AddHours(1)));
        Assert.IsType<ConflictObjectResult>(conflict);

        a1.UpdateStatus(AppointmentStatus.NoShow);
        var freedSlot = await controller.Reschedule(a2.Id, new RescheduleRequest(t1, t1.AddHours(1)));
        Assert.IsType<NoContentResult>(freedSlot);

        var freeSlot = t2.AddHours(2);
        var ok = await controller.Reschedule(a2.Id, new RescheduleRequest(freeSlot, freeSlot.AddHours(1)));
        Assert.IsType<NoContentResult>(ok);
        Assert.Equal(freeSlot, a2.StartTime);
    }

    [Fact]
    public async Task AuthController_ForgotPassword_ValidatesEmail_AndNeverLeaksExistence()
    {
        var controller = new AuthController(null!, new EmptyUserRepo(), NullLogger<AuthController>.Instance)
            .WithAnonymousUser();
        var bad = await controller.ForgotPassword(new ForgotPasswordRequest("invalido"));
        Assert.IsType<BadRequestObjectResult>(bad);

        var ok = await controller.ForgotPassword(new ForgotPasswordRequest("aluno@ufma.br"));
        Assert.IsType<OkObjectResult>(ok);
    }

    [Fact]
    public async Task UsersController_SupportsPtRoles_MinimalPayload_IsActive_AndPatchRole()
    {
        var repo = new InMemoryUserRepo();
        var controller = new UsersController(repo, new StubHasher(), NullLogger<UsersController>.Instance)
            .WithUser("Admin");

        var created = await controller.Create(new CreateUserRequest("Aluno Teste", "aluno@ufma.br", "senha123", "aluno"));
        Assert.IsType<CreatedAtActionResult>(created);

        var listRes = Assert.IsType<OkObjectResult>(await controller.Get(role: "aluno"));
        var dtos = Assert.IsAssignableFrom<IEnumerable<UserDto>>(listRes.Value).ToList();
        Assert.Single(dtos);
        Assert.Equal("Student", dtos[0].Role);
        Assert.True(dtos[0].IsActive);

        var toggleRes = await controller.ToggleStatus(dtos[0].Id, new ToggleStatusRequest(false));
        Assert.IsType<NoContentResult>(toggleRes);

        var roleRes = await controller.UpdateRole(dtos[0].Id, new UpdateRoleRequest("coordenador"));
        Assert.IsType<NoContentResult>(roleRes);

        var afterRes = Assert.IsType<OkObjectResult>(await controller.Get(role: "coordenador"));
        var afterDtos = Assert.IsAssignableFrom<IEnumerable<UserDto>>(afterRes.Value).ToList();
        Assert.Single(afterDtos);
        Assert.False(afterDtos[0].IsActive);
        Assert.Equal("Coordinator", afterDtos[0].Role);
    }

    [Fact]
    public async Task NotificationsController_EnforcesOwnership_AndClearAll()
    {
        var ownerId = Guid.NewGuid();
        var otherId = Guid.NewGuid();
        var notif = Notification.Create(ownerId, "Aviso", "Teste", NotificationType.SystemAlert);
        var repo = new InMemoryNotificationRepo(notif);

        var controller = new NotificationsController(repo, NullLogger<NotificationsController>.Instance)
            .WithUser("Student", otherId);

        Assert.IsType<ForbidResult>(await controller.MarkAsRead(notif.Id));
        Assert.IsType<ForbidResult>(await controller.Delete(notif.Id));

        controller.WithUser("Student", ownerId);
        Assert.IsType<NoContentResult>(await controller.MarkAsRead(notif.Id));
        Assert.True(notif.IsRead);

        Assert.IsType<NoContentResult>(await controller.Delete(notif.Id));
        Assert.Null(await repo.GetByIdAsync(notif.Id));

        await repo.AddAsync(Notification.Create(ownerId, "A", "1", NotificationType.SystemAlert));
        await repo.AddAsync(Notification.Create(otherId, "B", "2", NotificationType.SystemAlert));
        Assert.IsType<NoContentResult>(await controller.DeleteAll());
        Assert.Empty(await repo.GetByUserIdAsync(ownerId));
        Assert.Single(await repo.GetByUserIdAsync(otherId));
    }

    [Fact]
    public void User_Role_ReflectsPersistedRolesList()
    {
        var u = User.Create("Admin", "admin@odontoclinica.edu.br", "", null, null, null, UserRole.Admin);
        u.Roles = new List<UserRole> { UserRole.Admin };
        Assert.Equal(UserRole.Admin, u.Role);
        u.Roles = new List<UserRole> { UserRole.Coordinator };
        Assert.Equal(UserRole.Coordinator, u.Role);
    }

    [Fact]
    public async Task UsersController_BlocksCoordinatorPrivilegeEscalation_AndDuplicateEmail()
    {
        var repo = new InMemoryUserRepo();
        var controller = new UsersController(repo, new StubHasher(), NullLogger<UsersController>.Instance)
            .WithUser("Coordinator");

        Assert.IsType<ForbidResult>(
            await controller.Create(new CreateUserRequest("Hack Admin", "hack@ufma.br", "senha123", "Admin")));

        var okCreate = Assert.IsType<CreatedAtActionResult>(
            await controller.Create(new CreateUserRequest("Aluno 1", "aluno1@ufma.br", "senha123", "Student")));

        Assert.IsType<ConflictObjectResult>(
            await controller.Create(new CreateUserRequest("Aluno Dup", "aluno1@ufma.br", "senha123", "Student")));

        var createdDto = Assert.IsType<UserDto>(okCreate.Value);
        Assert.IsType<ForbidResult>(
            await controller.UpdateRole(createdDto.Id, new UpdateRoleRequest("Admin")));
    }

    [Fact]
    public void Evolution_Sign_EnforcesResponsibleProfessor_AndRecordsOverrideSigner()
    {
        var profA = Guid.NewGuid();
        var profB = Guid.NewGuid();
        var adminId = Guid.NewGuid();
        var evo = Evolution.Create(Guid.NewGuid(), Guid.NewGuid(), profA, Guid.NewGuid(), "Restauração dente 16");

        Assert.Throws<InvalidOperationException>(() => evo.Sign(profB, allowOverride: false));
        Assert.False(evo.IsSignedByProfessor);

        evo.Sign(adminId, allowOverride: true);
        Assert.True(evo.IsSignedByProfessor);
        Assert.Equal(adminId, evo.ProfessorId);
    }

    [Fact]
    public void Evolution_Sign_AllowsAnyProfessorForUnassignedStudentEvolution()
    {
        var studentId = Guid.NewGuid();
        var profId = Guid.NewGuid();
        var evo = Evolution.Create(Guid.NewGuid(), studentId, studentId, Guid.NewGuid(), "Profilaxia");

        evo.Sign(profId, allowOverride: false);
        Assert.True(evo.IsSignedByProfessor);
        Assert.Equal(profId, evo.ProfessorId);
    }

    [Fact]
    public void PasswordHasher_VerifyPassword_SafeOnMalformedOrEmpty_AndSupportsLongPasswords()
    {
        var hasher = new DentalClinic.Infrastructure.Security.PasswordHasher();
        var validHash = hasher.HashPassword("segredo123");
        Assert.True(hasher.VerifyPassword("segredo123", validHash));
        Assert.False(hasher.VerifyPassword("errada", validHash));
        Assert.False(hasher.VerifyPassword("", validHash));
        Assert.False(hasher.VerifyPassword("segredo123", "not-a-valid-bcrypt-hash"));
        Assert.False(hasher.VerifyPassword("segredo123", ""));

        // HIGH-05: Senhas > 72 bytes UTF-8 não devem ser truncadas silenciosamente
        var prefix72 = new string('A', 75);
        var longHash = hasher.HashPassword(prefix72 + "DIFF1");
        Assert.True(hasher.VerifyPassword(prefix72 + "DIFF1", longHash));
        Assert.False(hasher.VerifyPassword(prefix72 + "DIFF2", longHash));

        // Compatibilidade retroativa com hashes BCrypt legados (não-Enhanced)
        var legacyHash = BCrypt.Net.BCrypt.HashPassword("legado123", workFactor: 6);
        Assert.True(hasher.VerifyPassword("legado123", legacyHash));
        Assert.False(hasher.VerifyPassword("errado123", legacyHash));
    }

    [Fact]
    public void TokenService_GenerateAccessToken_HandlesInvalidExpiration_AndEmptyRoles()
    {
        var user = User.Create("Prof", "prof@ufma.br", "", null, null, null, UserRole.Professor);
        foreach (var badVal in new[] { "", "abc", "-5", "0", "Infinity", "9999999" })
        {
            var config = new ConfigurationBuilder()
                .AddInMemoryCollection(new Dictionary<string, string?>
                {
                    ["Jwt:Key"] = "TestSecretKeyWithMoreThan32Characters123456!",
                    ["Jwt:Issuer"] = "DentalClinic.Api",
                    ["Jwt:Audience"] = "DentalClinic.App",
                    ["Jwt:AccessTokenExpirationMinutes"] = badVal
                })
                .Build();
            var service = new DentalClinic.Infrastructure.Security.TokenService(config);
            var token = service.GenerateAccessToken(user);
            Assert.False(string.IsNullOrWhiteSpace(token));
        }

        // MED-06: Usuário com Roles vazia deve incluir fallback de Role (Student) + jti
        user.Roles = new List<UserRole>();
        var cfg = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "TestSecretKeyWithMoreThan32Characters123456!",
                ["Jwt:Issuer"] = "DentalClinic.Api",
                ["Jwt:Audience"] = "DentalClinic.App"
            })
            .Build();
        var svc = new DentalClinic.Infrastructure.Security.TokenService(cfg);
        var jwt = svc.GenerateAccessToken(user);
        var handler = new System.IdentityModel.Tokens.Jwt.JwtSecurityTokenHandler();
        var parsed = handler.ReadJwtToken(jwt);
        Assert.Contains(parsed.Claims, c => c.Type == System.IdentityModel.Tokens.Jwt.JwtRegisteredClaimNames.Jti);
        Assert.Contains(parsed.Claims, c => c.Type == "role" || c.Type == ClaimTypes.Role);
    }

    [Fact]
    public async Task Controllers_RejectOutOfRangeEnumStrings_AndMalformedUserClaims()
    {
        var appt = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2), Guid.NewGuid());
        var apptController = new AppointmentsController(
            new InMemoryAppointmentRepo(appt), null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!)
            .WithUser("Admin");

        using (var doc = JsonDocument.Parse("\"999\""))
        {
            var badStatus = await apptController.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
            Assert.IsType<BadRequestObjectResult>(badStatus);
        }

        var userController = new UsersController(new InMemoryUserRepo(), new StubHasher(), NullLogger<UsersController>.Instance)
            .WithUser("Admin");
        var badRole = await userController.Create(new CreateUserRequest("Teste", "t999@ufma.br", "senha123", "999"));
        Assert.IsType<BadRequestObjectResult>(badRole);

        var notifController = new NotificationsController(new InMemoryNotificationRepo(), NullLogger<NotificationsController>.Instance)
        {
            ControllerContext = new ControllerContext
            {
                HttpContext = new DefaultHttpContext
                {
                    User = new ClaimsPrincipal(new ClaimsIdentity(new[] { new Claim(ClaimTypes.NameIdentifier, "not-a-guid") }, "TestAuth"))
                }
            }
        };
        Assert.IsType<UnauthorizedResult>(await notifController.Get());
    }

    [Fact]
    public async Task AppointmentService_HasConflictAsync_IgnoresCancelledNoShowMissed()
    {
        var doctorId = Guid.NewGuid();
        var t1 = new DateTime(2026, 12, 10, 14, 0, 0, DateTimeKind.Utc);
        var t2 = t1.AddHours(1);
        var appt = Appointment.Create(Guid.NewGuid(), doctorId, t1, t2, Guid.NewGuid());
        var service = new DentalClinic.Core.Application.Services.AppointmentService(
            new InMemoryAppointmentRepo(appt),
            NullLogger<DentalClinic.Core.Application.Services.AppointmentService>.Instance);

        Assert.True(await service.HasConflictAsync(doctorId, t1, t2));
        appt.UpdateStatus(AppointmentStatus.NoShow);
        Assert.False(await service.HasConflictAsync(doctorId, t1, t2));
        appt.UpdateStatus(AppointmentStatus.Missed);
        Assert.False(await service.HasConflictAsync(doctorId, t1, t2));
    }

    [Fact]
    public void TreatmentPlan_ReopensCompleted_AndStoresResponsiblePair()
    {
        var plan = TreatmentPlan.Create(Guid.NewGuid(), Guid.NewGuid(), "Plano Reabilitador", "Dupla 01 — Ana & João");
        Assert.Equal("Dupla 01 — Ana & João", plan.ResponsiblePair);

        plan.Approve();
        plan.AddItem(Guid.NewGuid(), "Restauração", 0m, 16, null);
        var item = plan.Items[0];

        Assert.True(plan.UpdateItemStatus(item.Id, TreatmentItemStatus.Completed));
        Assert.Equal(TreatmentPlanStatus.Completed, plan.Status);

        Assert.True(plan.UpdateItemStatus(item.Id, TreatmentItemStatus.Pending));
        Assert.Equal(TreatmentPlanStatus.Approved, plan.Status);

        Assert.True(plan.UpdateItemStatus(item.Id, TreatmentItemStatus.Completed));
        Assert.Equal(TreatmentPlanStatus.Completed, plan.Status);
        plan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, null, null);
        Assert.Equal(TreatmentPlanStatus.InProgress, plan.Status);
    }

    [Fact]
    public void User_IncrementFailedLogin_ResetsCounterAfterLockoutExpires()
    {
        var user = User.Create("Teste", "lockout@ufma.br", "", null, null, null, UserRole.Student);
        for (int i = 0; i < 5; i++)
            user.IncrementFailedLogin(maxAttempts: 5, lockoutMinutes: 15);
        Assert.True(user.IsLockedOut);

        typeof(User).GetProperty(nameof(User.BlockedAt))!.SetValue(user, DateTime.UtcNow.AddMinutes(-1));
        Assert.False(user.IsLockedOut);

        user.IncrementFailedLogin(maxAttempts: 5, lockoutMinutes: 15);
        Assert.False(user.IsLockedOut);
        Assert.Equal(1, user.FailedLoginAttempts);
    }

    [Fact]
    public async Task AppointmentsController_BlocksTerminalStartFinish_ChecksProfConflict_AndStudentOwnership()
    {
        var clinicA = Guid.NewGuid();
        var clinicB = Guid.NewGuid();
        var profId = Guid.NewGuid();
        var studentA = Guid.NewGuid();
        var studentB = Guid.NewGuid();
        var t1 = new DateTime(2026, 12, 15, 9, 0, 0, DateTimeKind.Utc);
        var t2 = new DateTime(2026, 12, 15, 10, 0, 0, DateTimeKind.Utc);

        var aCancelled = Appointment.Create(Guid.NewGuid(), profId, t1, t1.AddHours(1), clinicA,
            studentId: studentA, studentName: "Aluno A", professorId: profId, professorName: "Prof. Silva");
        aCancelled.UpdateStatus(AppointmentStatus.Cancelled);

        var aActiveA = Appointment.Create(Guid.NewGuid(), profId, t1, t1.AddHours(1), clinicA,
            studentId: studentA, studentName: "Aluno A", professorId: profId, professorName: null);
        var aActiveB = Appointment.Create(Guid.NewGuid(), profId, t2, t2.AddHours(1), clinicB,
            studentId: studentB, studentName: "Aluno B", professorId: profId, professorName: null);

        var repo = new InMemoryAppointmentRepo(aCancelled, aActiveA, aActiveB);
        var controller = new AppointmentsController(
            repo, null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!)
            .WithUser("Admin");

        Assert.IsType<ConflictObjectResult>(await controller.RegisterStart(aCancelled.Id));
        Assert.IsType<ConflictObjectResult>(await controller.RegisterFinish(aCancelled.Id));

        Assert.IsType<ConflictObjectResult>(await controller.Reschedule(aActiveB.Id, new RescheduleRequest(t1, t1.AddHours(1))));

        controller.WithUser("Student", studentB);
        Assert.IsType<ForbidResult>(await controller.RegisterStart(aActiveA.Id));
    }

    [Fact]
    public async Task UsersController_PreventsSelfDeactivation_AndAdminSelfDemotion()
    {
        var repo = new InMemoryUserRepo();
        var admin = User.Create("Admin", "selfadmin@ufma.br", "", null, null, null, UserRole.Admin);
        admin.Activate();
        await repo.AddAsync(admin);

        var controller = new UsersController(repo, new StubHasher(), NullLogger<UsersController>.Instance)
            .WithUser("Admin", admin.Id);

        Assert.IsType<BadRequestObjectResult>(await controller.ToggleStatus(admin.Id, new ToggleStatusRequest(false)));
        Assert.True(admin.IsActive);

        Assert.IsType<BadRequestObjectResult>(await controller.UpdateRole(admin.Id, new UpdateRoleRequest("Student")));
        Assert.Equal(UserRole.Admin, admin.Role);
    }

    [Fact]
    public async Task TreatmentPlan_CancelsAllCancelled_BlocksStudentBypass_AndCreatesNewPlanAfterCompleted()
    {
        var patientId = Guid.NewGuid();
        var studentId = Guid.NewGuid();
        var plan = TreatmentPlan.Create(patientId, studentId, "Plano Teste");
        plan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, 11, null);
        var itemId = plan.Items[0].Id;

        var planCancel = TreatmentPlan.Create(patientId, studentId, "Plano Cancelável");
        planCancel.Approve();
        planCancel.AddItem(Guid.NewGuid(), "Restauração", 0m, 16, null);
        planCancel.UpdateItemStatus(planCancel.Items[0].Id, TreatmentItemStatus.Cancelled);
        Assert.Equal(TreatmentPlanStatus.Cancelled, planCancel.Status);

        var tpRepo = new InMemoryTreatmentPlanRepo(plan);
        var controller = new TreatmentPlansController(tpRepo, NullLogger<TreatmentPlansController>.Instance, null!)
            .WithUser("Student", studentId);

        Assert.IsType<ForbidResult>(
            await controller.UpdateItemStatus(plan.Id, itemId, new UpdateTreatmentItemStatusRequest("InProgress")));

        plan.Approve();
        plan.UpdateItemStatus(itemId, TreatmentItemStatus.Completed);
        Assert.IsType<ForbidResult>(
            await controller.UpdateItemStatus(plan.Id, itemId, new UpdateTreatmentItemStatusRequest("Pending")));

        // CRIT-12: Mesmo reenviando item antigo de plano concluído + novo item, cria novo plano Draft sem 409 deadlock
        var newPlanRes = await controller.Create(new CreateTreatmentPlanRequest(
            patientId,
            "Novo Plano",
            new List<TreatmentPlanItemInput>
            {
                new(Guid.NewGuid(), "Profilaxia", 0m, 11, null, itemId),
                new(Guid.NewGuid(), "Raspagem", 0m, 26, null)
            }));
        var created = Assert.IsType<CreatedAtActionResult>(newPlanRes);
        var createdPlan = Assert.IsType<TreatmentPlan>(created.Value);
        Assert.NotEqual(plan.Id, createdPlan.Id);
        Assert.Equal(TreatmentPlanStatus.Draft, createdPlan.Status);
    }

    [Fact]
    public void Evolution_Sign_IsImmutableOnceSigned()
    {
        var studentId = Guid.NewGuid();
        var profA = Guid.NewGuid();
        var profB = Guid.NewGuid();
        var evo = Evolution.Create(Guid.NewGuid(), studentId, studentId, Guid.NewGuid(), "Acesso endodôntico");
        evo.Sign(profA, allowOverride: false);
        Assert.True(evo.IsSignedByProfessor);
        Assert.Equal(profA, evo.ProfessorId);

        Assert.Throws<InvalidOperationException>(() => evo.Sign(profB, allowOverride: true));
        Assert.Equal(profA, evo.ProfessorId);
    }

    [Fact]
    public async Task AppointmentsController_BlocksRescheduleOnTerminal_AndChecksConflictOnReactivate()
    {
        var clinicId = Guid.NewGuid();
        var t1 = new DateTime(2026, 12, 20, 9, 0, 0, DateTimeKind.Utc);
        var a1 = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), t1, t1.AddHours(1), clinicId);
        var a2 = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), t1, t1.AddHours(1), clinicId);
        a2.UpdateStatus(AppointmentStatus.Cancelled);

        var repo = new InMemoryAppointmentRepo(a1, a2);
        var controller = new AppointmentsController(
            repo, null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!)
            .WithUser("Admin");

        Assert.IsType<BadRequestObjectResult>(
            await controller.Reschedule(a2.Id, new RescheduleRequest(t1.AddHours(2), t1.AddHours(3))));

        using var doc = JsonDocument.Parse("\"Scheduled\"");
        Assert.IsType<ConflictObjectResult>(
            await controller.UpdateStatus(a2.Id, new UpdateStatusRequest(doc.RootElement.Clone())));
    }

    [Fact]
    public async Task UsersController_ValidatesShortPasswords_AndRevokesSessions()
    {
        var userRepo = new InMemoryUserRepo();
        var sessionRepo = new TrackingUserSessionRepo();
        var controller = new UsersController(userRepo, new StubHasher(), NullLogger<UsersController>.Instance, sessionRepo)
            .WithUser("Admin");

        Assert.IsType<BadRequestObjectResult>(
            await controller.Create(new CreateUserRequest("Curto", "curto@ufma.br", "123", "Student")));
        Assert.IsType<BadRequestObjectResult>(
            await controller.Create(new CreateUserRequest("Curto7", "curto7@ufma.br", "1234567", "Student")));

        var ok = Assert.IsType<CreatedAtActionResult>(
            await controller.Create(new CreateUserRequest("Valido", "valido@ufma.br", "senha123", "Student")));
        var dto = Assert.IsType<UserDto>(ok.Value);

        await controller.UpdateRole(dto.Id, new UpdateRoleRequest("Professor"));
        Assert.Single(sessionRepo.RevokedUserIds);
        Assert.Equal(dto.Id, sessionRepo.RevokedUserIds[0]);

        await controller.ToggleStatus(dto.Id, new ToggleStatusRequest(false));
        Assert.Equal(2, sessionRepo.RevokedUserIds.Count);
        Assert.Equal(dto.Id, sessionRepo.RevokedUserIds[1]);
    }

    [Fact]
    public async Task ClinicsController_HonorsIsActiveFalse_RejectsDuplicateNames_AndValidatesLocation()
    {
        var clinicRepo = new InMemoryClinicRepo();
        var controller = new ClinicsController(clinicRepo).WithUser("Admin");

        Assert.IsType<BadRequestObjectResult>(
            await controller.Create(new CreateClinicRequest(null, "Clinica Longa", "Desc", new string('x', 260), 4, true, 8, 18, 60)));

        var inactiveCreated = Assert.IsType<ObjectResult>(
            await controller.Create(new CreateClinicRequest(null, "Clínica Integrada", "Desc", "Bloco A", 4, false, 8, 18, 60)));
        Assert.Equal(201, inactiveCreated.StatusCode);
        var resp = Assert.IsType<ClinicResponse>(inactiveCreated.Value);
        Assert.False(resp.IsActive);

        Assert.IsType<ConflictObjectResult>(
            await controller.Create(new CreateClinicRequest(null, "clinica integrada", "Desc", "Bloco B", 4, true, 8, 18, 60)));
    }

    [Fact]
    public async Task ReportsController_RedactsStatisticalArraysForStudent_WithoutMutatingSharedPayload()
    {
        var sharedPayload = new Dictionary<string, object>
        {
            ["patientDataset"] = new List<Dictionary<string, object?>> { new() { ["code"] = "P001" } },
            ["management"] = new Dictionary<string, object>
            {
                ["totalAppointments"] = 10,
                ["productivityByStudent"] = new List<Dictionary<string, object>> { new() { ["name"] = "Aluno 1" } },
                ["productivityByProfessor"] = new List<Dictionary<string, object>> { new() { ["name"] = "Prof 1" } }
            },
            ["quality"] = new Dictionary<string, object>
            {
                ["audit"] = new Dictionary<string, object>
                {
                    ["totalChangeLogs"] = 5,
                    ["topEditors"] = new List<Dictionary<string, object>> { new() { ["name"] = "Admin" } }
                }
            }
        };

        var controller = new ReportsController(new StubReportRepo(sharedPayload), new InMemoryClinicRepo(), NullLogger<ReportsController>.Instance)
            .WithUser("Student");

        var res = Assert.IsType<OkObjectResult>(await controller.GetStatisticalStudies(null, null, null));
        var redacted = Assert.IsType<Dictionary<string, object>>(res.Value);
        Assert.Empty((List<Dictionary<string, object?>>)redacted["patientDataset"]);
        var mgmt = (Dictionary<string, object>)redacted["management"];
        Assert.Empty((List<Dictionary<string, object>>)mgmt["productivityByStudent"]);
        Assert.Single((List<Dictionary<string, object?>>)sharedPayload["patientDataset"]);
    }
}
