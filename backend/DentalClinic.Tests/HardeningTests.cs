using DentalClinic.Api.Controllers;
using DentalClinic.Api.Hubs;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.ValueObjects;
using DentalClinic.Infrastructure.Persistence.Repositories;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Logging.Abstractions;
using Npgsql;
using Xunit;

namespace DentalClinic.Tests;

public class HardeningTests
{
    [Fact]
    public void AppointmentBookingLocks_AdvisoryKeys_AreDeterministicAndDisjointBetweenNamespaces()
    {
        var patientId = Guid.Parse("11111111-2222-3333-4444-555555555555");
        var key1 = AppointmentBookingLocks.ComputePatientAdvisoryKey(patientId);
        var key2 = AppointmentBookingLocks.ComputePatientAdvisoryKey(patientId);

        Assert.Equal(key1, key2);
        Assert.True(key1 > 0);
        Assert.True(key1 < 0x4000_0000_0000_0000L);

        var d1 = AppointmentBookingLocks.ComputeDateAdvisoryKey(new DateOnly(2026, 12, 29));
        var d2 = AppointmentBookingLocks.ComputeDateAdvisoryKey(new DateOnly(2026, 12, 30));
        Assert.True(d1 >= 0x4000_0000_0000_0000L);
        Assert.True(d2 > d1);
        Assert.NotEqual(key1, d1);
    }

    [Fact]
    public void AppointmentBookingLocks_ExpandSortedLockDates_ReturnsStrictlyAscendingUniqueDates()
    {
        var ranges = new[]
        {
            (new DateTime(2026, 12, 31, 10, 0, 0, DateTimeKind.Utc), new DateTime(2026, 12, 31, 11, 0, 0, DateTimeKind.Utc)),
            (new DateTime(2026, 12, 28, 22, 0, 0, DateTimeKind.Utc), new DateTime(2026, 12, 30, 2, 0, 0, DateTimeKind.Utc)),
        };

        var dates = AppointmentBookingLocks.ExpandSortedLockDates(ranges);
        Assert.Equal(
            new[]
            {
                new DateOnly(2026, 12, 28),
                new DateOnly(2026, 12, 29),
                new DateOnly(2026, 12, 30),
                new DateOnly(2026, 12, 31),
            },
            dates);
    }

    [Fact]
    public void AppointmentsController_IsSchedulingConflictDbException_DetectsExclusionAndSerializationFailures()
    {
        var exclusionEx = new DbUpdateException(
            "Exclusion failed",
            new PostgresException("conflict", "ERROR", "ERROR", PostgresErrorCodes.ExclusionViolation));
        var serializationEx = new DbUpdateException(
            "Serialization failed",
            new PostgresException("retry", "ERROR", "ERROR", PostgresErrorCodes.SerializationFailure));
        var deadlockEx = new DbUpdateException(
            "Deadlock",
            new PostgresException("deadlock", "ERROR", "ERROR", PostgresErrorCodes.DeadlockDetected));
        var unrelatedEx = new DbUpdateException(
            "Undefined table",
            new PostgresException("missing", "ERROR", "ERROR", PostgresErrorCodes.UndefinedTable));

        Assert.True(AppointmentsController.IsSchedulingConflictDbException(exclusionEx));
        Assert.True(AppointmentsController.IsSchedulingConflictDbException(serializationEx));
        Assert.True(AppointmentsController.IsSchedulingConflictDbException(deadlockEx));
        Assert.False(AppointmentsController.IsSchedulingConflictDbException(unrelatedEx));
    }

    [Fact]
    public async Task AppointmentsController_ConcurrentBookings_AllowsOnlyOneAndReturnsConflictForOthers()
    {
        var dbName = $"hardening_conc_{Guid.NewGuid():N}";
        Guid patientId;
        Guid clinicId;
        Guid doctorId;

        using (var seedDb = TestHelpers.CreateInMemoryDb(dbName))
        {
            var doctor = User.Create("Dr. Concorrência", "dr.conc@ufma.br", "", null, null, null, UserRole.Professor);
            doctor.Activate();
            var patient = new Patient
            {
                FullName = "Paciente Concorrência",
                CPF = "52998224725",
                BirthDate = new DateTime(1990, 5, 10, 0, 0, 0, DateTimeKind.Utc),
                IsActive = true
            };
            var clinic = Clinic.CreateBasic("Clínica I", "Sala 1", 1, 8, 18);
            seedDb.Users.Add(doctor);
            seedDb.Patients.Add(patient);
            seedDb.Clinics.Add(clinic);
            await seedDb.SaveChangesAsync();
            patientId = patient.Id;
            clinicId = clinic.Id;
            doctorId = doctor.Id;
        }

        var start = new DateTime(2027, 2, 10, 14, 0, 0, DateTimeKind.Utc);
        var end = start.AddHours(1);

        var tasks = Enumerable.Range(0, 6).Select(_ => Task.Run(async () =>
        {
            using var db = TestHelpers.CreateInMemoryDb(dbName);
            var controller = new AppointmentsController(
                new AppointmentRepository(db),
                new UserRepository(db),
                new PatientRepository(db),
                new ClinicRepository(db),
                NullLogger<AppointmentsController>.Instance,
                hubContext: null!).WithUser("Admin", doctorId);

            return await controller.Create(new CreateAppointmentRequest(
                PatientId: patientId,
                DoctorId: doctorId,
                ClinicId: clinicId,
                StartTime: start,
                EndTime: end,
                ProcedureName: "Restauração",
                Notes: null,
                StudentId: null,
                StudentName: null,
                ProfessorId: null,
                ProfessorName: null,
                ClinicName: null));
        })).ToArray();

        var results = await Task.WhenAll(tasks);

        var createdCount = results.Count(r => r is ObjectResult o && o.StatusCode == 201);
        var conflictCount = results.Count(r => r is ConflictObjectResult);

        Assert.Equal(1, createdCount);
        Assert.Equal(5, conflictCount);
    }

    private sealed class SwitchableScopeFactory : IServiceScopeFactory
    {
        private readonly Func<IServiceProvider> _providerFactory;
        public SwitchableScopeFactory(Func<IServiceProvider> providerFactory) => _providerFactory = providerFactory;
        public IServiceScope CreateScope() => new SimpleScope(_providerFactory());

        private sealed class SimpleScope : IServiceScope
        {
            public IServiceProvider ServiceProvider { get; }
            public SimpleScope(IServiceProvider sp) => ServiceProvider = sp;
            public void Dispose() { if (ServiceProvider is IDisposable d) d.Dispose(); }
        }
    }

    [Fact]
    public async Task ResilientAuditService_OutageQueuesToDiskOutbox_ReplaysIdempotentlyOnRecovery_AndUpdatesHealthCheck()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"sigodonto_audit_test_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        var outboxPath = Path.Combine(tempDir, "audit_outbox.jsonl");
        var dbName = $"audit_outbox_{Guid.NewGuid():N}";
        var dbAvailable = false;

        try
        {
            var scopeFactory = new SwitchableScopeFactory(() =>
            {
                var services = new Microsoft.Extensions.DependencyInjection.ServiceCollection();
                if (dbAvailable)
                {
                    services.AddDbContext<DentalClinic.Infrastructure.Persistence.ApplicationDbContext>(opt =>
                        opt.UseInMemoryDatabase(dbName));
                }
                else
                {
                    // Simula indisponibilidade do ApplicationDbContext / PostgreSQL
                    services.AddScoped<DentalClinic.Infrastructure.Persistence.ApplicationDbContext>(_ =>
                        throw new InvalidOperationException("Simulated PostgreSQL outage"));
                }
                return services.BuildServiceProvider();
            });

            var auditService = new ResilientAuditService(
                scopeFactory,
                outboxPath,
                NullLogger<ResilientAuditService>.Instance,
                retryDelays: new[] { TimeSpan.Zero, TimeSpan.Zero, TimeSpan.Zero });
            var healthCheck = new AuditPipelineHealthCheck(auditService);

            var eventId = Guid.NewGuid();
            var entry = new LogAuditoria
            {
                Id = eventId,
                UsuarioId = Guid.NewGuid(),
                Acao = "POST /api/prontuario/evolutions",
                Recurso = "prontuario",
                IpAddress = "127.0.0.1",
                DataHora = DateTime.UtcNow,
                Detalhes = "{\"statusCode\":201}"
            };

            // 1) Durante queda do banco, realiza retries e persiste no Outbox em disco sem perder o evento
            await auditService.PersistAsync(entry);
            var degradedMetrics = auditService.GetMetrics();
            Assert.Equal(1, degradedMetrics.PendingOutboxCount);
            Assert.Equal(1, degradedMetrics.TotalQueuedToOutbox);
            Assert.True(degradedMetrics.TotalRetried >= 2);
            Assert.True(File.Exists(outboxPath));

            var degradedHealth = await healthCheck.CheckHealthAsync(new Microsoft.Extensions.Diagnostics.HealthChecks.HealthCheckContext());
            Assert.Equal(Microsoft.Extensions.Diagnostics.HealthChecks.HealthStatus.Degraded, degradedHealth.Status);

            // 2) Banco volta online -> FlushOutboxAsync reenvia exatamente 1 registro e limpa o outbox
            dbAvailable = true;
            var replayed = await auditService.FlushOutboxAsync();
            Assert.Equal(1, replayed);
            Assert.False(File.Exists(outboxPath));

            var healthyMetrics = auditService.GetMetrics();
            Assert.Equal(0, healthyMetrics.PendingOutboxCount);
            Assert.Equal(1, healthyMetrics.TotalReplayedFromOutbox);

            var healthyCheck = await healthCheck.CheckHealthAsync(new Microsoft.Extensions.Diagnostics.HealthChecks.HealthCheckContext());
            Assert.Equal(Microsoft.Extensions.Diagnostics.HealthChecks.HealthStatus.Healthy, healthyCheck.Status);

            // 3) Re-persistir o mesmo EventId após flush é idempotente (não gera duplicata na tabela)
            await File.WriteAllTextAsync(outboxPath, System.Text.Json.JsonSerializer.Serialize(new
            {
                id = eventId,
                usuarioId = entry.UsuarioId,
                acao = entry.Acao,
                recurso = entry.Recurso,
                detalhes = entry.Detalhes,
                ipAddress = entry.IpAddress,
                userAgent = entry.UserAgent,
                dataHora = entry.DataHora
            }) + Environment.NewLine);
            await auditService.FlushOutboxAsync();

            using var verifyDb = TestHelpers.CreateInMemoryDb(dbName);
            var persistedCount = await verifyDb.LogsAuditoria.CountAsync(l => l.Id == eventId);
            Assert.Equal(1, persistedCount);
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }

    [Fact]
    public async Task RedisRateLimitStore_OpensCircuitOnOutage_ScalesFallbackConservatively_AndSupportsFailClosedSensitiveAuth()
    {
        // Porta local fechada (connection refused rápido)
        var deadEndpoint = "127.0.0.1:1";
        var fallback = new InMemoryRateLimitStore();
        var store = new RedisRateLimitStore(
            deadEndpoint,
            fallback,
            options: new RedisRateLimitOptions
            {
                EstimatedReplicas = 2,
                FailureThreshold = 2,
                CircuitBreakSeconds = 30,
                FailClosedOnSensitiveAuth = false,
                ConnectTimeoutMs = 200
            });

        // maxRequests=6 dividido por 2 réplicas -> fallback local permite 3 e bloqueia a 4ª
        var d1 = await store.IncrementWindowAsync("login:ip:1.2.3.4", 6, TimeSpan.FromMinutes(1));
        var d2 = await store.IncrementWindowAsync("login:ip:1.2.3.4", 6, TimeSpan.FromMinutes(1));
        Assert.True(d1.Allowed);
        Assert.True(d2.Allowed);
        Assert.True(store.IsCircuitOpen);
        Assert.True(store.IsDegraded);

        var d3 = await store.IncrementWindowAsync("login:ip:1.2.3.4", 6, TimeSpan.FromMinutes(1));
        var d4 = await store.IncrementWindowAsync("login:ip:1.2.3.4", 6, TimeSpan.FromMinutes(1));
        Assert.True(d3.Allowed);
        Assert.False(d4.Allowed);
        Assert.True(d4.FirstThrottleHit);

        // Modo FailClosedOnSensitiveAuth=true bloqueia imediatamente chaves sensíveis quando Redis está indisponível,
        // mas continua degradando graciosamente para chaves não-sensíveis
        var strictStore = new RedisRateLimitStore(
            deadEndpoint,
            new InMemoryRateLimitStore(),
            options: new RedisRateLimitOptions
            {
                EstimatedReplicas = 2,
                FailureThreshold = 1,
                CircuitBreakSeconds = 30,
                FailClosedOnSensitiveAuth = true,
                ConnectTimeoutMs = 200
            });

        var authBlocked = await strictStore.IncrementWindowAsync("login:acct:1.2.3.4|user@ufma.br", 10, TimeSpan.FromMinutes(1));
        var refreshBlocked = await strictStore.IncrementWindowAsync("refresh:ip:1.2.3.4", 10, TimeSpan.FromMinutes(1));
        var nonAuthAllowed = await strictStore.IncrementWindowAsync("reports:export:1.2.3.4", 10, TimeSpan.FromMinutes(1));

        Assert.False(authBlocked.Allowed);
        Assert.False(refreshBlocked.Allowed);
        Assert.True(nonAuthAllowed.Allowed);
    }

    private sealed class CapturingLogger<T> : Microsoft.Extensions.Logging.ILogger<T>
    {
        public List<string> Messages { get; } = new();
        public IDisposable? BeginScope<TState>(TState state) where TState : notnull => null;
        public bool IsEnabled(Microsoft.Extensions.Logging.LogLevel logLevel) => true;
        public void Log<TState>(
            Microsoft.Extensions.Logging.LogLevel logLevel,
            Microsoft.Extensions.Logging.EventId eventId,
            TState state,
            Exception? exception,
            Func<TState, Exception?, string> formatter)
        {
            Messages.Add(formatter(state, exception));
        }
    }

    [Fact]
    public async Task PiiMasker_And_AuthService_NeverLogRawEmailAddresses()
    {
        var rawEmail = "joao.silva@odontoclinica.edu.br";
        var masked = DentalClinic.Core.Common.PiiMasker.MaskEmail(rawEmail);
        var fp1 = DentalClinic.Core.Common.PiiMasker.EmailFingerprint(rawEmail);
        var fp2 = DentalClinic.Core.Common.PiiMasker.EmailFingerprint("  JOAO.SILVA@ODONTOCLINICA.EDU.BR ");

        Assert.Equal("jo***@odontoclinica.edu.br", masked);
        Assert.Equal(fp1, fp2);
        Assert.StartsWith("fp:", fp1);
        Assert.DoesNotContain("joao.silva", masked);

        using var db = TestHelpers.CreateInMemoryDb();
        var cfg = new Microsoft.Extensions.Configuration.ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "TestSecretKeyWithMoreThan32Characters123456!",
                ["Jwt:Issuer"] = "DentalClinic.Api",
                ["Jwt:Audience"] = "DentalClinic.App"
            })
            .Build();
        var logger = new CapturingLogger<DentalClinic.Core.Application.Services.AuthService>();
        var authService = new DentalClinic.Core.Application.Services.AuthService(
            new UserRepository(db),
            new UserSessionRepository(db),
            new DentalClinic.Infrastructure.Security.TokenService(cfg),
            new DentalClinic.Infrastructure.Security.PasswordHasher(),
            logger,
            cfg);

        await authService.AuthenticateAsync(new DentalClinic.Core.Application.DTOs.LoginDto(rawEmail, "WrongPass123!"), "127.0.0.1");

        Assert.NotEmpty(logger.Messages);
        Assert.All(logger.Messages, msg => Assert.DoesNotContain(rawEmail, msg, StringComparison.OrdinalIgnoreCase));
        Assert.Contains(logger.Messages, msg => msg.Contains(masked) && msg.Contains(fp1));
    }

    [Fact]
    public async Task ProductionHttpsMiddleware_BlocksPlainHttpInProduction_AllowsHealthProbesAndHttps_AndPreservesDev()
    {
        var nextCalled = false;
        var prodMiddleware = new DentalClinic.Api.Middlewares.ProductionHttpsAndSecurityHeadersMiddleware(
            _ => { nextCalled = true; return Task.CompletedTask; },
            enforceHttps: true,
            enableHsts: true,
            redirectGetToHttps: false);

        // 1) HTTP simples em produção em endpoint da API -> 426 Upgrade Required
        var plainApiCtx = new Microsoft.AspNetCore.Http.DefaultHttpContext();
        plainApiCtx.Request.Scheme = "http";
        plainApiCtx.Request.Method = "POST";
        plainApiCtx.Request.Path = "/api/auth/login";
        plainApiCtx.Response.Body = new MemoryStream();
        await prodMiddleware.InvokeAsync(plainApiCtx);
        Assert.False(nextCalled);
        Assert.Equal(Microsoft.AspNetCore.Http.StatusCodes.Status426UpgradeRequired, plainApiCtx.Response.StatusCode);

        // 2) Health probes continuam acessíveis internamente por HTTP
        nextCalled = false;
        var healthCtx = new Microsoft.AspNetCore.Http.DefaultHttpContext();
        healthCtx.Request.Scheme = "http";
        healthCtx.Request.Method = "GET";
        healthCtx.Request.Path = "/health/live";
        await prodMiddleware.InvokeAsync(healthCtx);
        Assert.True(nextCalled);

        // 3) HTTPS em produção passa normalmente
        nextCalled = false;
        var httpsCtx = new Microsoft.AspNetCore.Http.DefaultHttpContext();
        httpsCtx.Request.Scheme = "https";
        httpsCtx.Request.Method = "POST";
        httpsCtx.Request.Path = "/api/auth/login";
        await prodMiddleware.InvokeAsync(httpsCtx);
        Assert.True(nextCalled);

        // 4) Ambiente Development (enforceHttps=false) preserva HTTP local na porta 5000
        nextCalled = false;
        var devMiddleware = new DentalClinic.Api.Middlewares.ProductionHttpsAndSecurityHeadersMiddleware(
            _ => { nextCalled = true; return Task.CompletedTask; },
            enforceHttps: false,
            enableHsts: false);
        var devHttpCtx = new Microsoft.AspNetCore.Http.DefaultHttpContext();
        devHttpCtx.Request.Scheme = "http";
        devHttpCtx.Request.Method = "POST";
        devHttpCtx.Request.Path = "/api/auth/login";
        await devMiddleware.InvokeAsync(devHttpCtx);
        Assert.True(nextCalled);
    }

    [Fact]
    public async Task AppointmentsController_GetByRange_PaginatesDeterministicallyWithoutSilentTruncation()
    {
        using var db = TestHelpers.CreateInMemoryDb();
        var doctor = User.Create("Prof. Paginação", "prof.pag@ufma.br", "", null, null, null, UserRole.Professor);
        doctor.Activate();
        var clinic = Clinic.CreateBasic("Clínica Paginação", "", 20, 8, 18);
        db.Users.Add(doctor);
        db.Clinics.Add(clinic);

        var baseStart = new DateTime(2027, 3, 1, 10, 0, 0, DateTimeKind.Utc);
        var createdIds = new List<Guid>();
        for (var i = 0; i < 7; i++)
        {
            var p = new Patient
            {
                FullName = $"Paciente {i}",
                CPF = $"{10000000000 + i}",
                BirthDate = new DateTime(1990, 1, 1, 0, 0, 0, DateTimeKind.Utc),
                IsActive = true
            };
            db.Patients.Add(p);
            // Mesmo StartTime para os 3 primeiros -> valida desempate determinístico por Id
            var slotStart = i < 3 ? baseStart : baseStart.AddHours(i);
            var appt = Appointment.Create(p.Id, doctor.Id, slotStart, slotStart.AddMinutes(30), clinic.Id);
            db.Appointments.Add(appt);
            createdIds.Add(appt.Id);
        }
        await db.SaveChangesAsync();

        var repo = new AppointmentRepository(db);
        var controller = new AppointmentsController(
            repo,
            new UserRepository(db),
            new PatientRepository(db),
            new ClinicRepository(db),
            NullLogger<AppointmentsController>.Instance,
            hubContext: null!).WithUser("Admin", doctor.Id);

        // 1) Sem paginação -> retorna todos os 7 registros ordenados deterministicamente por (StartTime, Id)
        var allResult = Assert.IsType<OkObjectResult>(
            await controller.GetByRange(baseStart.AddHours(-1), baseStart.AddDays(2), clinic.Id));
        var allItems = Assert.IsAssignableFrom<IEnumerable<AppointmentResponse>>(allResult.Value).ToList();
        Assert.Equal(7, allItems.Count);
        Assert.Equal("7", controller.Response.Headers["X-Total-Count"].ToString());

        // 2) Paginado (pageSize=3) -> páginas 1, 2 e 3 particionam exatamente os 7 registros na mesma ordem determinística
        var p1Res = Assert.IsType<OkObjectResult>(await controller.GetByRange(baseStart.AddHours(-1), baseStart.AddDays(2), clinic.Id, page: 1, pageSize: 3));
        var p1 = Assert.IsAssignableFrom<IEnumerable<AppointmentResponse>>(p1Res.Value).ToList();
        Assert.Equal("7", controller.Response.Headers["X-Total-Count"].ToString());
        Assert.Equal("1", controller.Response.Headers["X-Page"].ToString());
        Assert.Equal("3", controller.Response.Headers["X-Page-Size"].ToString());

        var p2Res = Assert.IsType<OkObjectResult>(await controller.GetByRange(baseStart.AddHours(-1), baseStart.AddDays(2), clinic.Id, page: 2, pageSize: 3));
        var p2 = Assert.IsAssignableFrom<IEnumerable<AppointmentResponse>>(p2Res.Value).ToList();

        var p3Res = Assert.IsType<OkObjectResult>(await controller.GetByRange(baseStart.AddHours(-1), baseStart.AddDays(2), clinic.Id, page: 3, pageSize: 3));
        var p3 = Assert.IsAssignableFrom<IEnumerable<AppointmentResponse>>(p3Res.Value).ToList();

        Assert.Equal(3, p1.Count);
        Assert.Equal(3, p2.Count);
        Assert.Single(p3);

        var combinedIds = p1.Concat(p2).Concat(p3).Select(x => x.Id).ToList();
        Assert.Equal(allItems.Select(x => x.Id).ToList(), combinedIds);
        Assert.Equal(7, combinedIds.Distinct().Count());
    }

    [Fact]
    public async Task ResilientAuditService_QuarantinesCorruptedAndPermanentPoisonPillsToDeadLetter()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"sigodonto_audit_dl_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        var outboxPath = Path.Combine(tempDir, "audit_outbox.jsonl");
        var deadLetterPath = outboxPath + ".deadletter.jsonl";

        try
        {
            var scopeFactory = new SwitchableScopeFactory(() =>
            {
                var services = new ServiceCollection();
                services.AddScoped<DentalClinic.Infrastructure.Persistence.ApplicationDbContext>(_ =>
                    throw new DbUpdateException(
                        "value too long",
                        new PostgresException("too long", "ERROR", "ERROR", PostgresErrorCodes.StringDataRightTruncation)));
                return services.BuildServiceProvider();
            });

            var auditService = new ResilientAuditService(
                scopeFactory,
                outboxPath,
                NullLogger<ResilientAuditService>.Instance,
                retryDelays: new[] { TimeSpan.Zero, TimeSpan.Zero });
            var healthCheck = new AuditPipelineHealthCheck(auditService);

            // Escreve uma linha JSON corrompida + uma linha válida que dispara 22001 permanente
            var validJson = System.Text.Json.JsonSerializer.Serialize(new
            {
                id = Guid.NewGuid(),
                usuarioId = (Guid?)null,
                acao = "POST /api/test",
                recurso = "test",
                detalhes = "{}",
                ipAddress = "127.0.0.1",
                userAgent = "test",
                dataHora = DateTime.UtcNow
            });
            await File.WriteAllLinesAsync(outboxPath, new[] { "{CORRUPTED_JSON", validJson });

            await auditService.FlushOutboxAsync();

            var metrics = auditService.GetMetrics();
            Assert.Equal(0, metrics.PendingOutboxCount);
            Assert.Equal(2, metrics.TotalDeadLettered);
            Assert.False(File.Exists(outboxPath));
            Assert.True(File.Exists(deadLetterPath));

            var health = await healthCheck.CheckHealthAsync(new Microsoft.Extensions.Diagnostics.HealthChecks.HealthCheckContext());
            Assert.Equal(Microsoft.Extensions.Diagnostics.HealthChecks.HealthStatus.Healthy, health.Status);
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }

    [Fact]
    public async Task ProductionHttpsMiddleware_BlocksHostHeaderOpenRedirect_UsesCanonicalHost_AndBracketsIpv6()
    {
        // 1) Sem CanonicalHttpsHost e AllowedHosts="*" -> não confia em Host: evil.com, retorna 426 em vez de Open Redirect 308
        var wildcardMiddleware = new DentalClinic.Api.Middlewares.ProductionHttpsAndSecurityHeadersMiddleware(
            _ => Task.CompletedTask,
            enforceHttps: true,
            enableHsts: true,
            redirectGetToHttps: true,
            canonicalHttpsHost: null,
            hasExplicitAllowedHosts: false);
        var spoofCtx = new Microsoft.AspNetCore.Http.DefaultHttpContext();
        spoofCtx.Request.Scheme = "http";
        spoofCtx.Request.Method = "GET";
        spoofCtx.Request.Host = new Microsoft.AspNetCore.Http.HostString("evil.com");
        spoofCtx.Request.Path = "/api/clinics";
        spoofCtx.Response.Body = new MemoryStream();
        await wildcardMiddleware.InvokeAsync(spoofCtx);
        Assert.Equal(Microsoft.AspNetCore.Http.StatusCodes.Status426UpgradeRequired, spoofCtx.Response.StatusCode);

        // 2) Com CanonicalHttpsHost configurado -> redireciona sempre para o host canônico ignorando Host forjado
        var canonicalMiddleware = new DentalClinic.Api.Middlewares.ProductionHttpsAndSecurityHeadersMiddleware(
            _ => Task.CompletedTask,
            enforceHttps: true,
            enableHsts: true,
            redirectGetToHttps: true,
            canonicalHttpsHost: "sigodonto.ufma.br");
        var canonCtx = new Microsoft.AspNetCore.Http.DefaultHttpContext();
        canonCtx.Request.Scheme = "http";
        canonCtx.Request.Method = "GET";
        canonCtx.Request.Host = new Microsoft.AspNetCore.Http.HostString("evil.com");
        canonCtx.Request.Path = "/api/clinics";
        await canonicalMiddleware.InvokeAsync(canonCtx);
        Assert.Equal(Microsoft.AspNetCore.Http.StatusCodes.Status308PermanentRedirect, canonCtx.Response.StatusCode);
        Assert.Equal("https://sigodonto.ufma.br/api/clinics", canonCtx.Response.Headers.Location.ToString());

        // 3) Host IPv6 literal com AllowedHosts explícito -> colchetes preservados na URI
        var ipv6Middleware = new DentalClinic.Api.Middlewares.ProductionHttpsAndSecurityHeadersMiddleware(
            _ => Task.CompletedTask,
            enforceHttps: true,
            enableHsts: true,
            redirectGetToHttps: true,
            httpsRedirectPort: 8443,
            canonicalHttpsHost: "::1");
        var ipv6Ctx = new Microsoft.AspNetCore.Http.DefaultHttpContext();
        ipv6Ctx.Request.Scheme = "http";
        ipv6Ctx.Request.Method = "GET";
        ipv6Ctx.Request.Path = "/api/clinics";
        await ipv6Middleware.InvokeAsync(ipv6Ctx);
        Assert.Equal(Microsoft.AspNetCore.Http.StatusCodes.Status308PermanentRedirect, ipv6Ctx.Response.StatusCode);
        Assert.Equal("https://[::1]:8443/api/clinics", ipv6Ctx.Response.Headers.Location.ToString());
    }

    [Fact]
    public async Task RedisSignalRBackplaneService_OpensPublishCircuitAfterConsecutiveFailures()
    {
        var backplane = new RedisSignalRBackplaneService(
            "127.0.0.1:1",
            hubContext: null!,
            NullLogger<RedisSignalRBackplaneService>.Instance);

        Assert.False(backplane.IsPublishCircuitOpen);
        for (var i = 0; i < 3; i++)
        {
            await backplane.PublishGroupEventAsync("schedule", "AppointmentUpdated", new { id = Guid.NewGuid() });
        }
        Assert.True(backplane.IsPublishCircuitOpen);
    }

    [Fact]
    public void RedisRateLimitStore_IsSensitiveAuthKey_MatchesChangePwAndChangePwdPrefixes()
    {
        Assert.True(RedisRateLimitStore.IsSensitiveAuthKey("changepw:user:11111111-1111-1111-1111-111111111111"));
        Assert.True(RedisRateLimitStore.IsSensitiveAuthKey("changepwd:user:11111111-1111-1111-1111-111111111111"));
        Assert.True(RedisRateLimitStore.IsSensitiveAuthKey("login:ip:1.2.3.4"));
        Assert.True(RedisRateLimitStore.IsSensitiveAuthKey("refresh:ip:1.2.3.4"));
        Assert.True(RedisRateLimitStore.IsSensitiveAuthKey("forgot:ip:1.2.3.4"));
        Assert.False(RedisRateLimitStore.IsSensitiveAuthKey("reports:export:1.2.3.4"));
    }

    [Fact]
    public async Task ResilientAuditService_DiskWriteFailure_ReportsUnhealthy_BuffersInMemory_AndRecoversOnDbRestore()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"sigodonto_audit_diskfail_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        // Cria um arquivo comum no lugar do diretório pai do outbox para provocar IOException determinística
        // em qualquer SO/usuário (inclusive root) sem depender de chmod.
        var blockingFile = Path.Combine(tempDir, "not_a_directory");
        await File.WriteAllTextAsync(blockingFile, "block");
        var unwritableOutboxPath = Path.Combine(blockingFile, "audit_outbox.jsonl");
        var dbName = $"audit_diskfail_{Guid.NewGuid():N}";
        var dbAvailable = false;

        try
        {
            var scopeFactory = new SwitchableScopeFactory(() =>
            {
                var services = new ServiceCollection();
                if (dbAvailable)
                {
                    services.AddDbContext<DentalClinic.Infrastructure.Persistence.ApplicationDbContext>(opt =>
                        opt.UseInMemoryDatabase(dbName));
                }
                else
                {
                    services.AddScoped<DentalClinic.Infrastructure.Persistence.ApplicationDbContext>(_ =>
                        throw new InvalidOperationException("Simulated DB outage"));
                }
                return services.BuildServiceProvider();
            });

            var auditService = new ResilientAuditService(
                scopeFactory,
                unwritableOutboxPath,
                NullLogger<ResilientAuditService>.Instance,
                retryDelays: new[] { TimeSpan.Zero });
            var healthCheck = new AuditPipelineHealthCheck(auditService);

            var entry = new LogAuditoria
            {
                Id = Guid.NewGuid(),
                Acao = "POST /api/patients",
                Recurso = "patients",
                IpAddress = "127.0.0.1",
                DataHora = DateTime.UtcNow,
                Detalhes = "{}"
            };

            var outcome = await auditService.PersistWithResultAsync(entry);
            Assert.Equal(AuditPersistenceOutcome.BufferedInMemoryAfterDiskFailure, outcome);

            var metrics = auditService.GetMetrics();
            Assert.True(metrics.TotalDiskWriteFailures >= 1);
            Assert.Equal(1, metrics.EmergencyBufferCount);
            Assert.True(metrics.HasActiveDiskWriteFailure);

            var health = await healthCheck.CheckHealthAsync(new Microsoft.Extensions.Diagnostics.HealthChecks.HealthCheckContext());
            Assert.Equal(Microsoft.Extensions.Diagnostics.HealthChecks.HealthStatus.Unhealthy, health.Status);

            // Modo estrito (ThrowOnPersistenceFailure = true) nunca silencia falha dupla
            var strictAudit = new ResilientAuditService(
                scopeFactory,
                unwritableOutboxPath,
                NullLogger<ResilientAuditService>.Instance,
                retryDelays: new[] { TimeSpan.Zero },
                throwOnPersistenceFailure: true);
            await Assert.ThrowsAsync<AuditPersistenceException>(() => strictAudit.PersistAsync(new LogAuditoria
            {
                Id = Guid.NewGuid(),
                Acao = "DELETE /api/patients/1",
                Recurso = "patients"
            }));

            // Quando o banco retorna, FlushOutboxAsync drena o buffer emergencial e restaura saúde
            dbAvailable = true;
            var replayed = await auditService.FlushOutboxAsync();
            Assert.Equal(1, replayed);

            var recoveredMetrics = auditService.GetMetrics();
            Assert.Equal(0, recoveredMetrics.EmergencyBufferCount);
            Assert.False(recoveredMetrics.HasActiveDiskWriteFailure);

            var recoveredHealth = await healthCheck.CheckHealthAsync(new Microsoft.Extensions.Diagnostics.HealthChecks.HealthCheckContext());
            Assert.Equal(Microsoft.Extensions.Diagnostics.HealthChecks.HealthStatus.Healthy, recoveredHealth.Status);

            using var verifyDb = TestHelpers.CreateInMemoryDb(dbName);
            Assert.Equal(1, await verifyDb.LogsAuditoria.CountAsync(l => l.Id == entry.Id));
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }

    private sealed class ToggleDistributedBus : IDistributedRealtimeBus
    {
        public bool IsDistributedHealthy { get; set; } = true;
        public List<(string Group, string Method)> Published { get; } = new();
        public Task PublishGroupEventAsync(string groupName, string method, object payload, CancellationToken cancellationToken = default)
        {
            Published.Add((groupName, method));
            return Task.CompletedTask;
        }
    }

    [Fact]
    public async Task AuthTokenValidationService_CachesValidToken_InvalidatesImmediatelyOnRevocation_AndBypassesWhenBusDegraded()
    {
        var dbName = $"auth_cache_{Guid.NewGuid():N}";
        var bus = new ToggleDistributedBus { IsDistributedHealthy = true };
        var validator = new AuthTokenValidationService(
            TimeSpan.FromSeconds(30),
            busResolver: () => bus);

        Guid userId;
        Guid sessionId;
        using (var db = TestHelpers.CreateInMemoryDb(dbName))
        {
            var user = User.Create("Prof. Cache", "prof.cache@ufma.br", "", null, null, null, UserRole.Professor);
            user.Activate();
            var session = UserSession.Create(user.Id, "refresh-token-1234567890", 7, "127.0.0.1");
            db.Users.Add(user);
            db.UserSessions.Add(session);
            await db.SaveChangesAsync();
            userId = user.Id;
            sessionId = session.Id;
        }

        var principal = new System.Security.Claims.ClaimsPrincipal(new System.Security.Claims.ClaimsIdentity(new[]
        {
            new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.NameIdentifier, userId.ToString("D")),
            new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.Role, UserRole.Professor.ToString()),
            new System.Security.Claims.Claim(System.IdentityModel.Tokens.Jwt.JwtRegisteredClaimNames.Sid, sessionId.ToString("D"))
        }, "Bearer"));

        var sp = new ServiceCollection()
            .AddDbContext<DentalClinic.Infrastructure.Persistence.ApplicationDbContext>(opt => opt.UseInMemoryDatabase(dbName))
            .BuildServiceProvider();

        // 1) Primeira validação -> miss (consulta banco)
        using (var scope = sp.CreateScope())
        {
            var r1 = await validator.ValidateAsync(principal, scope.ServiceProvider);
            Assert.True(r1.IsValid);
            Assert.False(r1.FromCache);
        }

        // 2) Segunda validação -> hit em cache (sem consultar banco)
        using (var scope = sp.CreateScope())
        {
            var r2 = await validator.ValidateAsync(principal, scope.ServiceProvider);
            Assert.True(r2.IsValid);
            Assert.True(r2.FromCache);
        }

        // 3) Revogação via UserSessionRepository com invalidator -> invalida imediatamente e falha na próxima chamada
        using (var revokeDb = TestHelpers.CreateInMemoryDb(dbName))
        {
            var sessionRepo = new UserSessionRepository(revokeDb, validator);
            await sessionRepo.RevokeAllUserSessionsAsync(userId);
        }

        using (var scope = sp.CreateScope())
        {
            var r3 = await validator.ValidateAsync(principal, scope.ServiceProvider);
            Assert.False(r3.IsValid);
            Assert.False(r3.FromCache);
        }

        Assert.Contains(bus.Published, p => p.Method == RedisSignalRBackplaneService.ControlInvalidateAuthUserMethod);

        // 4) Quando o backplane distribuído fica degradado, faz bypass automático do cache (fail-safe)
        using (var reactivateDb = TestHelpers.CreateInMemoryDb(dbName))
        {
            var newSession = UserSession.Create(userId, "refresh-token-new-123456", 7, "127.0.0.1");
            reactivateDb.UserSessions.Add(newSession);
            await reactivateDb.SaveChangesAsync();
            sessionId = newSession.Id;
        }
        var newPrincipal = new System.Security.Claims.ClaimsPrincipal(new System.Security.Claims.ClaimsIdentity(new[]
        {
            new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.NameIdentifier, userId.ToString("D")),
            new System.Security.Claims.Claim(System.Security.Claims.ClaimTypes.Role, UserRole.Professor.ToString()),
            new System.Security.Claims.Claim(System.IdentityModel.Tokens.Jwt.JwtRegisteredClaimNames.Sid, sessionId.ToString("D"))
        }, "Bearer"));

        bus.IsDistributedHealthy = false;
        using (var scope = sp.CreateScope())
        {
            var r4 = await validator.ValidateAsync(newPrincipal, scope.ServiceProvider);
            var r5 = await validator.ValidateAsync(newPrincipal, scope.ServiceProvider);
            Assert.True(r4.IsValid);
            Assert.True(r5.IsValid);
            Assert.False(r4.FromCache);
            Assert.False(r5.FromCache);
            Assert.True(validator.GetMetrics().DistributedBypassCount >= 2);
        }
    }

    [Fact]
    public void AppointmentsController_ResolveSchedulingConflictMessage_DistinguishesStudentProfessorAndPatientConstraints()
    {
        var studentEx = new PostgresException("conflict", "ERROR", "ERROR", PostgresErrorCodes.ExclusionViolation, constraintName: "uq_agendamentos_student_active_overlap");
        var profEx = new PostgresException("conflict", "ERROR", "ERROR", PostgresErrorCodes.ExclusionViolation, constraintName: "uq_agendamentos_professor_cross_clinic_overlap");
        var patEx = new PostgresException("conflict", "ERROR", "ERROR", PostgresErrorCodes.ExclusionViolation, constraintName: "uq_agendamentos_patient_active_overlap");

        Assert.Contains("dupla/aluno", AppointmentsController.ResolveSchedulingConflictMessage(studentEx, "default"), StringComparison.OrdinalIgnoreCase);
        Assert.Contains("professor", AppointmentsController.ResolveSchedulingConflictMessage(profEx, "default"), StringComparison.OrdinalIgnoreCase);
        Assert.Contains("paciente", AppointmentsController.ResolveSchedulingConflictMessage(patEx, "default"), StringComparison.OrdinalIgnoreCase);
    }
}
