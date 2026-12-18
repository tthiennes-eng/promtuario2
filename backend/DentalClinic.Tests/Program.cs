using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Api.Controllers;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging.Abstractions;

int passed = 0;
int failed = 0;

void Assert(bool condition, string message)
{
    if (!condition) throw new Exception($"Assertion failed: {message}");
}

async Task RunTest(string name, Func<Task> body)
{
    try
    {
        await body();
        passed++;
        Console.WriteLine($"[PASS] {name}");
    }
    catch (Exception ex)
    {
        failed++;
        Console.WriteLine($"[FAIL] {name}: {ex.Message}");
    }
}

await RunTest("Appointment.Create rejects endTime <= startTime", () =>
{
    var now = DateTime.UtcNow;
    bool threw = false;
    try
    {
        Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), now, now, Guid.NewGuid());
    }
    catch (InvalidOperationException)
    {
        threw = true;
    }
    Assert(threw, "Expected InvalidOperationException when endTime <= startTime");
    return Task.CompletedTask;
});

await RunTest("Appointment lifecycle transitions (Reschedule -> Arrival -> Start -> Finish -> terminal guards)", () =>
{
    var start = new DateTime(2026, 12, 1, 9, 0, 0, DateTimeKind.Utc);
    var end = start.AddHours(1);
    var appt = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), start, end, Guid.NewGuid(), "Restauração");

    Assert(appt.Status == AppointmentStatus.Scheduled, "Initial status must be Scheduled");

    var newStart = start.AddDays(2);
    var newEnd = newStart.AddHours(1);
    appt.Reschedule(newStart, newEnd);
    Assert(appt.StartTime == newStart && appt.EndTime == newEnd, "Reschedule must update start/end while active");

    appt.RegisterArrival();
    Assert(appt.Status == AppointmentStatus.Arrived && appt.ArrivalTime.HasValue, "RegisterArrival must set Arrived and ArrivalTime");

    appt.RegisterStart();
    Assert(appt.Status == AppointmentStatus.InProgress && appt.ActualStartTime.HasValue, "RegisterStart must set InProgress and ActualStartTime");

    appt.RegisterFinish();
    Assert(appt.Status == AppointmentStatus.Completed && appt.ActualEndTime.HasValue, "RegisterFinish must set Completed and ActualEndTime");
    Assert(appt.IsTerminalStatus, "Completed must be a terminal status");

    bool blockedStart = false;
    try { appt.RegisterStart(); } catch (InvalidOperationException) { blockedStart = true; }
    Assert(blockedStart, "RegisterStart must reject already Completed appointment");

    bool blockedReschedule = false;
    try { appt.Reschedule(newStart.AddDays(1), newEnd.AddDays(1)); } catch (InvalidOperationException) { blockedReschedule = true; }
    Assert(blockedReschedule, "Reschedule must reject Completed appointment");

    appt.UpdateStatus(AppointmentStatus.NoShow);
    Assert(appt.Status == AppointmentStatus.NoShow, "UpdateStatus must update to NoShow");

    bool blockedNoShowReschedule = false;
    try { appt.Reschedule(newStart.AddDays(2), newEnd.AddDays(2)); } catch (InvalidOperationException) { blockedNoShowReschedule = true; }
    Assert(blockedNoShowReschedule, "Reschedule must reject NoShow appointment");
    return Task.CompletedTask;
});

await RunTest("TreatmentPlan transitions Draft -> Approved -> InProgress -> Completed as items finish", () =>
{
    var plan = TreatmentPlan.Create(Guid.NewGuid(), Guid.NewGuid(), "Plano Reabilitador");
    Assert(plan.Status == TreatmentPlanStatus.Draft, "New plan starts as Draft");

    plan.Approve();
    Assert(plan.Status == TreatmentPlanStatus.Approved, "Approve must set Approved");

    plan.AddItem(Guid.NewGuid(), "Restauração", 0m, 16, null);
    plan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, null, null);
    var first = plan.Items[0];
    var second = plan.Items[1];

    Assert(plan.UpdateItemStatus(first.Id, TreatmentItemStatus.Completed), "First item update should succeed");
    Assert(plan.Status == TreatmentPlanStatus.InProgress, "Plan should move to InProgress when partially completed");

    Assert(plan.UpdateItemStatus(second.Id, TreatmentItemStatus.Completed), "Second item update should succeed");
    Assert(plan.Status == TreatmentPlanStatus.Completed, "Plan should move to Completed when all items completed");
    return Task.CompletedTask;
});

await RunTest("AppointmentsController.UpdateStatus accepts integer 7 (NoShow), string 'falta', and rejects invalid status", async () =>
{
    var appt = Appointment.Create(
        Guid.NewGuid(),
        Guid.NewGuid(),
        DateTime.UtcNow.AddHours(1),
        DateTime.UtcNow.AddHours(2),
        Guid.NewGuid());

    var repo = new InMemoryAppointmentRepo(appt);
    var controller = new AppointmentsController(
        repo,
        null!,
        null!,
        null!,
        NullLogger<AppointmentsController>.Instance,
        null!);

    // Numeric enum value 7 -> NoShow
    using (var doc = JsonDocument.Parse("7"))
    {
        var result = await controller.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
        Assert(result is NoContentResult, $"Expected 204 NoContent for numeric 7, got {result.GetType().Name}");
        Assert(appt.Status == AppointmentStatus.NoShow, "Status should be NoShow");
    }

    // String alias "falta" -> NoShow
    using (var doc = JsonDocument.Parse("\"falta\""))
    {
        var result = await controller.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
        Assert(result is NoContentResult, $"Expected 204 NoContent for 'falta', got {result.GetType().Name}");
        Assert(appt.Status == AppointmentStatus.NoShow, "Status should remain NoShow");
    }

    // String enum name "confirmed" -> Confirmed
    using (var doc = JsonDocument.Parse("\"confirmed\""))
    {
        var result = await controller.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
        Assert(result is NoContentResult, $"Expected 204 NoContent for 'confirmed', got {result.GetType().Name}");
        Assert(appt.Status == AppointmentStatus.Confirmed, "Status should be Confirmed");
    }

    // Invalid string -> 400 BadRequest
    using (var doc = JsonDocument.Parse("\"status_inexistente\""))
    {
        var result = await controller.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
        Assert(result is BadRequestObjectResult, $"Expected 400 BadRequest for invalid status, got {result.GetType().Name}");
    }
});

await RunTest("AppointmentsController.Reschedule rejects conflicting time slot with 409 Conflict", async () =>
{
    var clinicId = Guid.NewGuid();
    var t1 = new DateTime(2026, 12, 5, 9, 0, 0, DateTimeKind.Utc);
    var t2 = new DateTime(2026, 12, 5, 10, 0, 0, DateTimeKind.Utc);
    var a1 = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), t1, t1.AddHours(1), clinicId);
    var a2 = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), t2, t2.AddHours(1), clinicId);

    var repo = new InMemoryAppointmentRepo(a1, a2);
    var controller = new AppointmentsController(
        repo, null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!);

    var conflict = await controller.Reschedule(a2.Id, new RescheduleRequest(t1, t1.AddHours(1)));
    Assert(conflict is ConflictObjectResult, $"Expected 409 Conflict, got {conflict.GetType().Name}");

    // Se a1 tiver status Falta (NoShow), o horário t1 deve ficar liberado para reagendamento
    a1.UpdateStatus(AppointmentStatus.NoShow);
    var freedSlot = await controller.Reschedule(a2.Id, new RescheduleRequest(t1, t1.AddHours(1)));
    Assert(freedSlot is NoContentResult, $"Expected 204 NoContent when conflicting slot is NoShow, got {freedSlot.GetType().Name}");

    var freeSlot = t2.AddHours(2);
    var ok = await controller.Reschedule(a2.Id, new RescheduleRequest(freeSlot, freeSlot.AddHours(1)));
    Assert(ok is NoContentResult, $"Expected 204 NoContent for free slot, got {ok.GetType().Name}");
    Assert(a2.StartTime == freeSlot, "Appointment should have moved to free slot");
});

await RunTest("AuthController.ForgotPassword validates email and never leaks account existence", async () =>
{
    var controller = new AuthController(null!, new EmptyUserRepo(), NullLogger<AuthController>.Instance);
    var bad = await controller.ForgotPassword(new ForgotPasswordRequest("invalido"));
    Assert(bad is BadRequestObjectResult, "Invalid email should return 400");

    var ok = await controller.ForgotPassword(new ForgotPasswordRequest("aluno@ufma.br"));
    Assert(ok is OkObjectResult, "Valid email should return 200 without leaking existence");
});

await RunTest("UsersController supports PT roles, minimal payload, IsActive in GET, and PATCH role", async () =>
{
    var repo = new InMemoryUserRepo();
    var controller = new UsersController(repo, new StubHasher(), NullLogger<UsersController>.Instance);

    var created = await controller.Create(new CreateUserRequest("Aluno Teste", "aluno@ufma.br", "senha123", "aluno"));
    Assert(created is CreatedAtActionResult, $"Expected 201 Created, got {created.GetType().Name}");

    var listRes = await controller.Get(role: "aluno") as OkObjectResult;
    var dtos = (listRes?.Value as IEnumerable<UserDto>)?.ToList() ?? new List<UserDto>();
    Assert(dtos.Count == 1 && dtos[0].Role == "Student" && dtos[0].IsActive, "Should return created Student with IsActive=true");

    var toggleRes = await controller.ToggleStatus(dtos[0].Id, new ToggleStatusRequest(false));
    Assert(toggleRes is NoContentResult, "ToggleStatus should return 204");

    var roleRes = await controller.UpdateRole(dtos[0].Id, new UpdateRoleRequest("coordenador"));
    Assert(roleRes is NoContentResult, "UpdateRole should accept Portuguese role 'coordenador'");

    var afterRes = await controller.Get(role: "coordenador") as OkObjectResult;
    var afterDtos = (afterRes?.Value as IEnumerable<UserDto>)?.ToList() ?? new List<UserDto>();
    Assert(afterDtos.Count == 1 && !afterDtos[0].IsActive && afterDtos[0].Role == "Coordinator", "Updated role and IsActive=false should be reflected");
});

await RunTest("NotificationsController enforces ownership on MarkAsRead and Delete", async () =>
{
    var ownerId = Guid.NewGuid();
    var otherId = Guid.NewGuid();
    var notif = Notification.Create(ownerId, "Aviso", "Teste", NotificationType.SystemAlert);
    var repo = new InMemoryNotificationRepo(notif);

    var controller = new NotificationsController(repo, NullLogger<NotificationsController>.Instance)
    {
        ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                User = new ClaimsPrincipal(new ClaimsIdentity(new[] { new Claim(ClaimTypes.NameIdentifier, otherId.ToString()) }))
            }
        }
    };

    var forbidRead = await controller.MarkAsRead(notif.Id);
    Assert(forbidRead is ForbidResult, $"Expected ForbidResult for other user MarkAsRead, got {forbidRead.GetType().Name}");

    var forbidDel = await controller.Delete(notif.Id);
    Assert(forbidDel is ForbidResult, $"Expected ForbidResult for other user Delete, got {forbidDel.GetType().Name}");

    controller.ControllerContext.HttpContext.User = new ClaimsPrincipal(
        new ClaimsIdentity(new[] { new Claim(ClaimTypes.NameIdentifier, ownerId.ToString()) }));

    var okRead = await controller.MarkAsRead(notif.Id);
    Assert(okRead is NoContentResult && notif.IsRead, "Owner should be able to mark notification as read");

    var okDel = await controller.Delete(notif.Id);
    Assert(okDel is NoContentResult && await repo.GetByIdAsync(notif.Id) == null, "Owner should be able to delete notification");
});

await RunTest("User.Role reflects persisted Roles list (never defaults Admin to Student)", async () =>
{
    var u = User.Create("Admin", "admin@odontoclinica.edu.br", "", null, null, null, UserRole.Admin);
    // Simula materialização EF Core onde apenas Roles (perfis_json) é populado
    u.Roles = new List<UserRole> { UserRole.Admin };
    Assert(u.Role == UserRole.Admin, $"Expected Admin, got {u.Role}");
    u.Roles = new List<UserRole> { UserRole.Coordinator };
    Assert(u.Role == UserRole.Coordinator, $"Expected Coordinator, got {u.Role}");
});

await RunTest("UsersController blocks Coordinator->Admin privilege escalation and duplicate email (409)", async () =>
{
    var repo = new InMemoryUserRepo();
    var controller = new UsersController(repo, new StubHasher(), NullLogger<UsersController>.Instance)
    {
        ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                User = new ClaimsPrincipal(new ClaimsIdentity(new[]
                {
                    new Claim(ClaimTypes.NameIdentifier, Guid.NewGuid().ToString()),
                    new Claim(ClaimTypes.Role, "Coordinator")
                }))
            }
        }
    };

    var forbidCreate = await controller.Create(new CreateUserRequest("Hack Admin", "hack@ufma.br", "senha123", "Admin"));
    Assert(forbidCreate is ForbidResult, $"Expected ForbidResult for Coordinator creating Admin, got {forbidCreate.GetType().Name}");

    var okCreate = await controller.Create(new CreateUserRequest("Aluno 1", "aluno1@ufma.br", "senha123", "Student"));
    Assert(okCreate is CreatedAtActionResult, "Coordinator should be able to create Student");

    var dup = await controller.Create(new CreateUserRequest("Aluno Dup", "aluno1@ufma.br", "senha123", "Student"));
    Assert(dup is ConflictObjectResult, $"Expected 409 Conflict for duplicate email, got {dup.GetType().Name}");

    var createdDto = ((CreatedAtActionResult)okCreate).Value as UserDto;
    var forbidPromote = await controller.UpdateRole(createdDto!.Id, new UpdateRoleRequest("Admin"));
    Assert(forbidPromote is ForbidResult, $"Expected ForbidResult for Coordinator promoting to Admin, got {forbidPromote.GetType().Name}");
});

await RunTest("Evolution.Sign enforces responsible professor and records actual signer on override", () =>
{
    var profA = Guid.NewGuid();
    var profB = Guid.NewGuid();
    var adminId = Guid.NewGuid();
    var evo = Evolution.Create(Guid.NewGuid(), Guid.NewGuid(), profA, Guid.NewGuid(), "Restauração dente 16");

    bool blocked = false;
    try
    {
        evo.Sign(profB, allowOverride: false);
    }
    catch (InvalidOperationException)
    {
        blocked = true;
    }
    Assert(blocked, "Another professor without override must be rejected");
    Assert(!evo.IsSignedByProfessor, "Evolution must remain unsigned after rejection");

    evo.Sign(adminId, allowOverride: true);
    Assert(evo.IsSignedByProfessor && evo.ProfessorId == adminId, "Override sign must record actual signer ID");
    return Task.CompletedTask;
});

await RunTest("Evolution.Sign allows any Professor to sign unassigned student evolution (ProfessorId == StudentId)", () =>
{
    var studentId = Guid.NewGuid();
    var profId = Guid.NewGuid();
    var evo = Evolution.Create(Guid.NewGuid(), studentId, studentId, Guid.NewGuid(), "Profilaxia");

    evo.Sign(profId, allowOverride: false);
    Assert(evo.IsSignedByProfessor && evo.ProfessorId == profId, "Professor must be able to sign unassigned evolution and become ProfessorId");
    return Task.CompletedTask;
});

await RunTest("PasswordHasher.VerifyPassword safely returns false on null/empty or malformed hash", () =>
{
    var hasher = new DentalClinic.Infrastructure.Security.PasswordHasher();
    var validHash = hasher.HashPassword("segredo123");
    Assert(hasher.VerifyPassword("segredo123", validHash), "Valid password must verify true");
    Assert(!hasher.VerifyPassword("errada", validHash), "Wrong password must verify false");
    Assert(!hasher.VerifyPassword("", validHash), "Empty password must verify false");
    Assert(!hasher.VerifyPassword("segredo123", "not-a-valid-bcrypt-hash"), "Malformed hash must return false instead of throwing");
    Assert(!hasher.VerifyPassword("segredo123", ""), "Empty hash must return false");
    return Task.CompletedTask;
});

await RunTest("TokenService.GenerateAccessToken handles invalid or non-positive AccessTokenExpirationMinutes safely", () =>
{
    var user = User.Create("Prof", "prof@ufma.br", "", null, null, null, UserRole.Professor);
    foreach (var badVal in new[] { "", "abc", "-5", "0" })
    {
        var config = new Microsoft.Extensions.Configuration.ConfigurationBuilder()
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
        Assert(!string.IsNullOrWhiteSpace(token), $"Expected valid JWT for config value '{badVal}'");
    }
    return Task.CompletedTask;
});

await RunTest("Controllers reject out-of-range numeric enum strings and malformed userId claims safely", async () =>
{
    var appt = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), DateTime.UtcNow.AddHours(1), DateTime.UtcNow.AddHours(2), Guid.NewGuid());
    var apptController = new AppointmentsController(
        new InMemoryAppointmentRepo(appt), null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!);
    using (var doc = JsonDocument.Parse("\"999\""))
    {
        var badStatus = await apptController.UpdateStatus(appt.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
        Assert(badStatus is BadRequestObjectResult, $"Expected 400 for status '999', got {badStatus.GetType().Name}");
    }

    var userController = new UsersController(new InMemoryUserRepo(), new StubHasher(), NullLogger<UsersController>.Instance);
    var badRole = await userController.Create(new CreateUserRequest("Teste", "t999@ufma.br", "senha123", "999"));
    Assert(badRole is BadRequestObjectResult, $"Expected 400 for role '999', got {badRole.GetType().Name}");

    var notifController = new NotificationsController(new InMemoryNotificationRepo(), NullLogger<NotificationsController>.Instance)
    {
        ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                User = new ClaimsPrincipal(new ClaimsIdentity(new[] { new Claim(ClaimTypes.NameIdentifier, "not-a-guid") }))
            }
        }
    };
    var unauth = await notifController.Get();
    Assert(unauth is UnauthorizedResult, $"Expected 401 for malformed GUID claim, got {unauth.GetType().Name}");
});

await RunTest("AppointmentService.HasConflictAsync ignores Cancelled, NoShow, and Missed slots", async () =>
{
    var doctorId = Guid.NewGuid();
    var t1 = new DateTime(2026, 12, 10, 14, 0, 0, DateTimeKind.Utc);
    var t2 = t1.AddHours(1);
    var appt = Appointment.Create(Guid.NewGuid(), doctorId, t1, t2, Guid.NewGuid());
    var service = new DentalClinic.Core.Application.Services.AppointmentService(
        new InMemoryAppointmentRepo(appt),
        NullLogger<DentalClinic.Core.Application.Services.AppointmentService>.Instance);

    Assert(await service.HasConflictAsync(doctorId, t1, t2), "Scheduled appointment must block slot");
    appt.UpdateStatus(AppointmentStatus.NoShow);
    Assert(!await service.HasConflictAsync(doctorId, t1, t2), "NoShow appointment must not block slot");
    appt.UpdateStatus(AppointmentStatus.Missed);
    Assert(!await service.HasConflictAsync(doctorId, t1, t2), "Missed appointment must not block slot");
});

await RunTest("TreatmentPlan reopens Completed status on item reopen/add and stores ResponsiblePair", () =>
{
    var plan = TreatmentPlan.Create(Guid.NewGuid(), Guid.NewGuid(), "Plano Reabilitador", "Dupla 01 — Ana & João");
    Assert(plan.ResponsiblePair == "Dupla 01 — Ana & João", "ResponsiblePair should be persisted on Create");

    plan.Approve();
    plan.AddItem(Guid.NewGuid(), "Restauração", 0m, 16, null);
    var item = plan.Items[0];

    Assert(plan.UpdateItemStatus(item.Id, TreatmentItemStatus.Completed), "Complete should succeed");
    Assert(plan.Status == TreatmentPlanStatus.Completed, "Plan should be Completed");

    // Reabrir item deve tirar o plano de Completed
    Assert(plan.UpdateItemStatus(item.Id, TreatmentItemStatus.Pending), "Reopen to Pending should succeed");
    Assert(plan.Status == TreatmentPlanStatus.Approved, $"Expected Approved when all items reopened to Pending, got {plan.Status}");

    // Concluir novamente e adicionar novo item deve voltar para InProgress
    Assert(plan.UpdateItemStatus(item.Id, TreatmentItemStatus.Completed), "Re-complete should succeed");
    Assert(plan.Status == TreatmentPlanStatus.Completed, "Plan should return to Completed");
    plan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, null, null);
    Assert(plan.Status == TreatmentPlanStatus.InProgress, $"Expected InProgress after adding item to Completed plan, got {plan.Status}");
    return Task.CompletedTask;
});

await RunTest("User.IncrementFailedLogin resets counter after lockout window expires", () =>
{
    var user = User.Create("Teste", "lockout@ufma.br", "", null, null, null, UserRole.Student);
    for (int i = 0; i < 5; i++)
    {
        user.IncrementFailedLogin(maxAttempts: 5, lockoutMinutes: 15);
    }
    Assert(user.IsLockedOut, "User must be locked out after 5 attempts");

    // Simula janela de bloqueio expirada (BlockedAt no passado)
    typeof(User).GetProperty(nameof(User.BlockedAt))!.SetValue(user, DateTime.UtcNow.AddMinutes(-1));
    Assert(!user.IsLockedOut, "User should no longer be locked out once BlockedAt has passed");

    user.IncrementFailedLogin(maxAttempts: 5, lockoutMinutes: 15);
    Assert(!user.IsLockedOut && user.FailedLoginAttempts == 1,
        $"Expected counter reset to 1 without immediate re-lockout, got attempts={user.FailedLoginAttempts}, locked={user.IsLockedOut}");
    return Task.CompletedTask;
});

await RunTest("AppointmentsController blocks RegisterStart/Finish on Cancelled/NoShow and checks professor conflict on Reschedule", async () =>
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
        repo, null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!);

    var startCancelled = await controller.RegisterStart(aCancelled.Id);
    Assert(startCancelled is ConflictObjectResult, $"Expected 409 on RegisterStart for Cancelled, got {startCancelled.GetType().Name}");

    var finishCancelled = await controller.RegisterFinish(aCancelled.Id);
    Assert(finishCancelled is ConflictObjectResult, $"Expected 409 on RegisterFinish for Cancelled, got {finishCancelled.GetType().Name}");

    // Professor alocado em clinicA no horário t1 (mesmo sem ProfessorName) deve bloquear Reschedule em clinicB para t1
    var profConflict = await controller.Reschedule(aActiveB.Id, new RescheduleRequest(t1, t1.AddHours(1)));
    Assert(profConflict is ConflictObjectResult, $"Expected 409 for cross-clinic professor conflict on Reschedule, got {profConflict.GetType().Name}");

    // Estudante B não pode iniciar atendimento explicitamente atribuído ao Estudante A
    controller.ControllerContext = new ControllerContext
    {
        HttpContext = new DefaultHttpContext
        {
            User = new ClaimsPrincipal(new ClaimsIdentity(new[]
            {
                new Claim(ClaimTypes.NameIdentifier, studentB.ToString()),
                new Claim(ClaimTypes.Role, "Student")
            }, "TestAuth"))
        }
    };
    var wrongStudentStart = await controller.RegisterStart(aActiveA.Id);
    Assert(wrongStudentStart is ForbidResult, $"Expected 403 when another Student starts StudentA appointment, got {wrongStudentStart.GetType().Name}");
});

await RunTest("UsersController prevents self-deactivation and Admin self-demotion", async () =>
{
    var repo = new InMemoryUserRepo();
    var admin = User.Create("Admin", "selfadmin@ufma.br", "", null, null, null, UserRole.Admin);
    admin.Activate();
    await repo.AddAsync(admin);

    var controller = new UsersController(repo, new StubHasher(), NullLogger<UsersController>.Instance)
    {
        ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                User = new ClaimsPrincipal(new ClaimsIdentity(new[]
                {
                    new Claim(ClaimTypes.NameIdentifier, admin.Id.ToString()),
                    new Claim(ClaimTypes.Role, "Admin")
                }, "TestAuth"))
            }
        }
    };

    var selfDeactivate = await controller.ToggleStatus(admin.Id, new ToggleStatusRequest(false));
    Assert(selfDeactivate is BadRequestObjectResult, $"Expected 400 on self-deactivation, got {selfDeactivate.GetType().Name}");
    Assert(admin.IsActive, "Admin must remain active after blocked self-deactivation");

    var selfDemote = await controller.UpdateRole(admin.Id, new UpdateRoleRequest("Student"));
    Assert(selfDemote is BadRequestObjectResult, $"Expected 400 on Admin self-demotion, got {selfDemote.GetType().Name}");
    Assert(admin.Role == UserRole.Admin, "Admin role must remain Admin after blocked self-demotion");
});

await RunTest("TreatmentPlan.RecalculateStatusFromItems cancels all-cancelled plan and blocks Student RBAC bypass", async () =>
{
    var patientId = Guid.NewGuid();
    var studentId = Guid.NewGuid();
    var plan = TreatmentPlan.Create(patientId, studentId, "Plano Teste");
    plan.AddItem(Guid.NewGuid(), "Profilaxia", 0m, 11, null);
    var itemId = plan.Items[0].Id;

    // Todos itens cancelados -> plano Cancelled (nunca Completed)
    var planCancel = TreatmentPlan.Create(patientId, studentId, "Plano Cancelável");
    planCancel.Approve();
    planCancel.AddItem(Guid.NewGuid(), "Restauração", 0m, 16, null);
    planCancel.UpdateItemStatus(planCancel.Items[0].Id, TreatmentItemStatus.Cancelled);
    Assert(planCancel.Status == TreatmentPlanStatus.Cancelled, $"Expected Cancelled when all items cancelled, got {planCancel.Status}");

    var tpRepo = new InMemoryTreatmentPlanRepo(plan);
    var controller = new TreatmentPlansController(tpRepo, NullLogger<TreatmentPlansController>.Instance, null!)
    {
        ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                User = new ClaimsPrincipal(new ClaimsIdentity(new[]
                {
                    new Claim(ClaimTypes.NameIdentifier, studentId.ToString()),
                    new Claim(ClaimTypes.Role, "Student")
                }, "TestAuth"))
            }
        }
    };

    // Student não pode mover item em plano Draft para InProgress (burlaria aprovação docente)
    var bypassDraft = await controller.UpdateItemStatus(plan.Id, itemId, new UpdateTreatmentItemStatusRequest("InProgress"));
    Assert(bypassDraft is ForbidResult, $"Expected 403 when Student starts item in Draft plan, got {bypassDraft.GetType().Name}");

    // Student não pode reverter item já Completed pelo professor
    plan.Approve();
    plan.UpdateItemStatus(itemId, TreatmentItemStatus.Completed);
    var revertCompleted = await controller.UpdateItemStatus(plan.Id, itemId, new UpdateTreatmentItemStatusRequest("Pending"));
    Assert(revertCompleted is ForbidResult, $"Expected 403 when Student reverts Completed item, got {revertCompleted.GetType().Name}");

    // POST /api/TreatmentPlans não reutiliza plano já Completed (cria novo Draft)
    var newPlanRes = await controller.Create(new CreateTreatmentPlanRequest(
        patientId,
        "Novo Plano",
        new List<TreatmentPlanItemInput> { new(Guid.NewGuid(), "Raspagem", 0m, 26, null) }));
    Assert(newPlanRes is CreatedAtActionResult, $"Expected 201 Created for new Draft plan after Completed, got {newPlanRes.GetType().Name}");
    var createdPlan = ((CreatedAtActionResult)newPlanRes).Value as TreatmentPlan;
    Assert(createdPlan != null && createdPlan.Id != plan.Id && createdPlan.Status == TreatmentPlanStatus.Draft,
        "New treatment plan after Completed must be a separate Draft plan");
});

await RunTest("Evolution.Sign is immutable once signed (prevents re-signing)", () =>
{
    var studentId = Guid.NewGuid();
    var profA = Guid.NewGuid();
    var profB = Guid.NewGuid();
    var evo = Evolution.Create(Guid.NewGuid(), studentId, studentId, Guid.NewGuid(), "Acesso endodôntico");
    evo.Sign(profA, allowOverride: false);
    Assert(evo.IsSignedByProfessor && evo.ProfessorId == profA, "First sign should succeed");

    bool threw = false;
    try
    {
        evo.Sign(profB, allowOverride: true);
    }
    catch (InvalidOperationException)
    {
        threw = true;
    }
    Assert(threw, "Re-signing an already signed evolution must throw InvalidOperationException");
    Assert(evo.ProfessorId == profA, "Original signer ProfessorId must not be overwritten");
    return Task.CompletedTask;
});

await RunTest("AppointmentsController blocks Reschedule on terminal status and checks conflicts on reactivating UpdateStatus", async () =>
{
    var clinicId = Guid.NewGuid();
    var t1 = new DateTime(2026, 12, 20, 9, 0, 0, DateTimeKind.Utc);
    var a1 = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), t1, t1.AddHours(1), clinicId);
    var a2 = Appointment.Create(Guid.NewGuid(), Guid.NewGuid(), t1, t1.AddHours(1), clinicId);
    a2.UpdateStatus(AppointmentStatus.Cancelled);

    var repo = new InMemoryAppointmentRepo(a1, a2);
    var controller = new AppointmentsController(
        repo, null!, null!, null!, NullLogger<AppointmentsController>.Instance, null!);

    var reschedCancelled = await controller.Reschedule(a2.Id, new RescheduleRequest(t1.AddHours(2), t1.AddHours(3)));
    Assert(reschedCancelled is BadRequestObjectResult, $"Expected 400 on Reschedule for Cancelled, got {reschedCancelled.GetType().Name}");

    using var doc = JsonDocument.Parse("\"Scheduled\"");
    var reactivateConflict = await controller.UpdateStatus(a2.Id, new UpdateStatusRequest(doc.RootElement.Clone()));
    Assert(reactivateConflict is ConflictObjectResult, $"Expected 409 when reactivating onto occupied slot, got {reactivateConflict.GetType().Name}");
});

await RunTest("UsersController validates short passwords and revokes sessions on deactivation and role change", async () =>
{
    var userRepo = new InMemoryUserRepo();
    var sessionRepo = new TrackingUserSessionRepo();
    var controller = new UsersController(userRepo, new StubHasher(), NullLogger<UsersController>.Instance, sessionRepo);

    var shortPwd = await controller.Create(new CreateUserRequest("Curto", "curto@ufma.br", "123", "Student"));
    Assert(shortPwd is BadRequestObjectResult, $"Expected 400 for password < 6 chars, got {shortPwd.GetType().Name}");

    var ok = await controller.Create(new CreateUserRequest("Valido", "valido@ufma.br", "senha123", "Student")) as CreatedAtActionResult;
    var dto = ok?.Value as UserDto;
    Assert(dto != null, "Expected valid user creation");

    await controller.UpdateRole(dto!.Id, new UpdateRoleRequest("Professor"));
    Assert(sessionRepo.RevokedUserIds.Count == 1 && sessionRepo.RevokedUserIds[0] == dto.Id, "Role change must revoke sessions");

    await controller.ToggleStatus(dto.Id, new ToggleStatusRequest(false));
    Assert(sessionRepo.RevokedUserIds.Count == 2 && sessionRepo.RevokedUserIds[1] == dto.Id, "Deactivation must revoke sessions");
});

await RunTest("ClinicsController honors IsActive=false, rejects duplicate names (409), and validates Location length", async () =>
{
    var clinicRepo = new InMemoryClinicRepo();
    var controller = new ClinicsController(clinicRepo);

    var tooLongLoc = await controller.Create(new CreateClinicRequest(null, "Clinica Longa", "Desc", new string('x', 260), 4, true, 8, 18, 60));
    Assert(tooLongLoc is BadRequestObjectResult, $"Expected 400 for Location > 255, got {tooLongLoc.GetType().Name}");

    var inactiveCreated = await controller.Create(new CreateClinicRequest(null, "Clínica Integrada", "Desc", "Bloco A", 4, false, 8, 18, 60)) as ObjectResult;
    Assert(inactiveCreated?.StatusCode == 201, "Expected 201 Created");
    var resp = inactiveCreated?.Value as ClinicResponse;
    Assert(resp != null && !resp.IsActive, "Create must honor IsActive=false");

    var dup = await controller.Create(new CreateClinicRequest(null, "clinica integrada", "Desc", "Bloco B", 4, true, 8, 18, 60));
    Assert(dup is ConflictObjectResult, $"Expected 409 for duplicate accent/case-insensitive clinic name, got {dup.GetType().Name}");
});

await RunTest("ReportsController redacts sensitive statistical arrays for Student without mutating shared payload", async () =>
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
    {
        ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                User = new ClaimsPrincipal(new ClaimsIdentity(new[]
                {
                    new Claim(ClaimTypes.NameIdentifier, Guid.NewGuid().ToString()),
                    new Claim(ClaimTypes.Role, "Student")
                }, "TestAuth"))
            }
        }
    };

    var res = await controller.GetStatisticalStudies(null, null, null) as OkObjectResult;
    var redacted = res?.Value as Dictionary<string, object>;
    Assert(redacted != null, "Expected Ok dictionary");
    Assert(((List<Dictionary<string, object?>>)redacted!["patientDataset"]).Count == 0, "Student must receive empty patientDataset");
    var mgmt = (Dictionary<string, object>)redacted["management"];
    Assert(((List<Dictionary<string, object>>)mgmt["productivityByStudent"]).Count == 0, "Student must receive empty productivityByStudent");
    // Verifica que o payload original em cache NÃO foi mutado
    Assert(((List<Dictionary<string, object?>>)sharedPayload["patientDataset"]).Count == 1, "Cached payload must remain intact for privileged roles");
});

Console.WriteLine($"\nBackend test summary: {passed} passed, {failed} failed.");
return failed == 0 ? 0 : 1;

sealed class InMemoryAppointmentRepo : IAppointmentRepository
{
    private readonly List<Appointment> _items;
    public InMemoryAppointmentRepo(params Appointment[] items) => _items = items.ToList();

    public Task<Appointment?> GetByIdAsync(Guid id) =>
        Task.FromResult(_items.FirstOrDefault(x => x.Id == id));

    public Task<IEnumerable<Appointment>> GetByRangeAsync(DateTime start, DateTime end, Guid? clinicId) =>
        Task.FromResult<IEnumerable<Appointment>>(_items.Where(a =>
            (!clinicId.HasValue || a.ClinicId == clinicId.Value) &&
            a.StartTime < end && a.EndTime > start).ToList());

    public Task<IEnumerable<Appointment>> GetByPatientIdAsync(Guid patientId) =>
        Task.FromResult<IEnumerable<Appointment>>(_items.Where(a => a.PatientId == patientId).ToList());

    public Task AddAsync(Appointment appointment)
    {
        _items.Add(appointment);
        return Task.CompletedTask;
    }

    public Task UpdateAsync(Appointment appointment) => Task.CompletedTask;
}

sealed class InMemoryTreatmentPlanRepo : ITreatmentPlanRepository
{
    private readonly List<TreatmentPlan> _plans;
    public InMemoryTreatmentPlanRepo(params TreatmentPlan[] plans) => _plans = plans.ToList();
    public Task<TreatmentPlan?> GetByIdAsync(Guid id) => Task.FromResult(_plans.FirstOrDefault(p => p.Id == id));
    public Task<TreatmentPlan?> GetActivePlanByPatientIdAsync(Guid patientId) =>
        Task.FromResult(_plans.Where(p => p.PatientId == patientId && p.Status != TreatmentPlanStatus.Cancelled)
            .OrderByDescending(p => p.CreatedAt).FirstOrDefault());
    public Task<IEnumerable<TreatmentPlan>> GetAllByPatientIdAsync(Guid patientId) =>
        Task.FromResult<IEnumerable<TreatmentPlan>>(_plans.Where(p => p.PatientId == patientId).ToList());
    public Task<IEnumerable<TreatmentPlan>> GetAllPlansAsync() => Task.FromResult<IEnumerable<TreatmentPlan>>(_plans.ToList());
    public Task<IEnumerable<TreatmentPlan>> GetPendingApprovalPlansAsync() =>
        Task.FromResult<IEnumerable<TreatmentPlan>>(_plans.Where(p => p.Status == TreatmentPlanStatus.Draft).ToList());
    public Task<Guid?> GetItemOwnerPlanIdAsync(Guid itemId) =>
        Task.FromResult<Guid?>(_plans.FirstOrDefault(p => p.Items.Any(i => i.Id == itemId))?.Id);
    public Task AddAsync(TreatmentPlan plan) { _plans.Add(plan); return Task.CompletedTask; }
    public Task UpdateAsync(TreatmentPlan plan) => Task.CompletedTask;
}

sealed class TrackingUserSessionRepo : IUserSessionRepository
{
    public List<Guid> RevokedUserIds { get; } = new();
    public Task<UserSession?> GetByTokenAsync(string token) => Task.FromResult<UserSession?>(null);
    public Task AddAsync(UserSession session) => Task.CompletedTask;
    public Task UpdateAsync(UserSession session) => Task.CompletedTask;
    public Task<bool> TryRevokeAsync(Guid sessionId) => Task.FromResult(true);
    public Task RevokeAllUserSessionsAsync(Guid userId) { RevokedUserIds.Add(userId); return Task.CompletedTask; }
}

sealed class InMemoryClinicRepo : IClinicRepository
{
    private readonly List<Clinic> _clinics = new();
    public Task<IEnumerable<Clinic>> GetAllAsync(bool includeInactive = false) =>
        Task.FromResult<IEnumerable<Clinic>>(includeInactive ? _clinics.ToList() : _clinics.Where(c => c.IsActive).ToList());
    public Task<Clinic?> GetByIdAsync(Guid id) => Task.FromResult(_clinics.FirstOrDefault(c => c.Id == id));
    public Task AddAsync(Clinic clinic) { _clinics.Add(clinic); return Task.CompletedTask; }
    public Task UpdateAsync(Clinic clinic) => Task.CompletedTask;
}

sealed class StubReportRepo : IReportRepository
{
    private readonly Dictionary<string, object> _payload;
    public StubReportRepo(Dictionary<string, object> payload) => _payload = payload;
    public Task<DashboardStats> GetDashboardStatsAsync() => Task.FromResult(new DashboardStats(0, 0, 0, 0, new List<MonthlyGrowth>()));
    public Task<IEnumerable<ProductionReport>> GetProductionByProfessionalAsync(DateTime start, DateTime end) => Task.FromResult<IEnumerable<ProductionReport>>(Array.Empty<ProductionReport>());
    public Task<ClinicMetricsReport> GetClinicMetricsAsync(DateTime start, DateTime end, Guid? clinicId) => Task.FromResult(new ClinicMetricsReport(0, 0, 0, new List<SpecialtyProductionDto>()));
    public Task<List<AcademicProductionItemDto>> GetAcademicProductionAsync(DateTime start, DateTime end, Guid? clinicId) => Task.FromResult(new List<AcademicProductionItemDto>());
    public Task<Dictionary<string, object>> GetStatisticalStudiesAsync(DateTime? start, DateTime? end, Guid? clinicId) => Task.FromResult(_payload);
}

sealed class EmptyUserRepo : IUserRepository
{
    public Task<User?> GetByIdAsync(Guid id) => Task.FromResult<User?>(null);
    public Task<User?> GetByEmailAsync(string email) => Task.FromResult<User?>(null);
    public Task<User?> GetByCpfAsync(string cpf) => Task.FromResult<User?>(null);
    public Task<IEnumerable<User>> GetAllAsync(UserRole? role = null, string? query = null) =>
        Task.FromResult<IEnumerable<User>>(Array.Empty<User>());
    public Task AddAsync(User user) => Task.CompletedTask;
    public Task UpdateAsync(User user) => Task.CompletedTask;
    public Task DeleteAsync(Guid id) => Task.CompletedTask;
}

sealed class InMemoryUserRepo : IUserRepository
{
    private readonly List<User> _users = new();
    public Task<User?> GetByIdAsync(Guid id) => Task.FromResult(_users.FirstOrDefault(u => u.Id == id));
    public Task<User?> GetByEmailAsync(string email) => Task.FromResult(_users.FirstOrDefault(u => u.EmailAddress.Value == email));
    public Task<User?> GetByCpfAsync(string cpf) => Task.FromResult<User?>(null);
    public Task<IEnumerable<User>> GetAllAsync(UserRole? role = null, string? query = null) =>
        Task.FromResult<IEnumerable<User>>(_users.Where(u => !role.HasValue || u.Roles.Contains(role.Value)).ToList());
    public Task AddAsync(User user) { _users.Add(user); return Task.CompletedTask; }
    public Task UpdateAsync(User user) => Task.CompletedTask;
    public Task DeleteAsync(Guid id) { _users.RemoveAll(u => u.Id == id); return Task.CompletedTask; }
}

sealed class StubHasher : IPasswordHasher
{
    public string HashPassword(string password) => $"hashed:{password}";
    public bool VerifyPassword(string password, string hash) => hash == $"hashed:{password}";
}

sealed class InMemoryNotificationRepo : INotificationRepository
{
    private readonly List<Notification> _items;
    public InMemoryNotificationRepo(params Notification[] items) => _items = items.ToList();
    public Task<IEnumerable<Notification>> GetByUserIdAsync(Guid userId) =>
        Task.FromResult<IEnumerable<Notification>>(_items.Where(n => n.UserId == userId).ToList());
    public Task<Notification?> GetByIdAsync(Guid id) => Task.FromResult(_items.FirstOrDefault(n => n.Id == id));
    public Task AddAsync(Notification notification) { _items.Add(notification); return Task.CompletedTask; }
    public Task UpdateAsync(Notification notification) => Task.CompletedTask;
    public Task DeleteAsync(Notification notification) { _items.Remove(notification); return Task.CompletedTask; }
    public Task MarkAllAsReadAsync(Guid userId)
    {
        foreach (var n in _items.Where(x => x.UserId == userId)) n.MarkAsRead();
        return Task.CompletedTask;
    }
}
