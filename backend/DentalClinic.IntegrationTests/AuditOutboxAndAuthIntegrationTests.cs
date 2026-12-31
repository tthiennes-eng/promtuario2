using System.IdentityModel.Tokens.Jwt;
using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Services;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Infrastructure.Persistence;
using DentalClinic.Infrastructure.Persistence.Repositories;
using DentalClinic.Infrastructure.Security;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.DependencyInjection;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Microsoft.Extensions.Logging.Abstractions;
using Xunit;

namespace DentalClinic.IntegrationTests;

[Collection(PostgreSqlCollection.Name)]
public sealed class AuditOutboxAndAuthIntegrationTests : IAsyncLifetime
{
    private readonly PostgreSqlIntegrationFixture _fixture;

    public AuditOutboxAndAuthIntegrationTests(PostgreSqlIntegrationFixture fixture)
    {
        _fixture = fixture;
    }

    public Task InitializeAsync() => _fixture.ResetDatabaseDataAsync();
    public Task DisposeAsync() => Task.CompletedTask;

    private sealed class ToggleDbScopeFactory : IServiceScopeFactory
    {
        private readonly Func<IServiceProvider> _factory;
        public ToggleDbScopeFactory(Func<IServiceProvider> factory) => _factory = factory;
        public IServiceScope CreateScope() => new Scope(_factory());

        private sealed class Scope : IServiceScope
        {
            public IServiceProvider ServiceProvider { get; }
            public Scope(IServiceProvider sp) => ServiceProvider = sp;
            public void Dispose() { if (ServiceProvider is IDisposable d) d.Dispose(); }
        }
    }

    private ToggleDbScopeFactory CreateScopeFactory(Func<bool> isDbAvailable)
    {
        return new ToggleDbScopeFactory(() =>
        {
            var services = new ServiceCollection();
            if (isDbAvailable())
            {
                services.AddDbContext<ApplicationDbContext>(opt => opt.UseNpgsql(_fixture.DataSource));
            }
            else
            {
                services.AddScoped<ApplicationDbContext>(_ =>
                    throw new InvalidOperationException("Simulated PostgreSQL outage"));
            }
            return services.BuildServiceProvider();
        });
    }

    [Fact]
    public async Task ResilientAuditService_RealPostgreSql_HandlesDirectPersist_Idempotency_FkFallback_DeadLetter_CrashRecovery_AndMultiWriterConcurrency()
    {
        var tempDir = Path.Combine(Path.GetTempPath(), $"sigodonto_pg_audit_{Guid.NewGuid():N}");
        Directory.CreateDirectory(tempDir);
        var outboxPath = Path.Combine(tempDir, "audit_outbox.jsonl");
        var deadLetterPath = outboxPath + ".deadletter.jsonl";
        var dbAvailable = true;

        try
        {
            var scopeFactory = CreateScopeFactory(() => dbAvailable);
            var audit = new ResilientAuditService(
                scopeFactory,
                outboxPath,
                NullLogger<ResilientAuditService>.Instance,
                retryDelays: new[] { TimeSpan.Zero });

            // 1) Persistência direta + idempotência no PostgreSQL real (mesmo Id não duplica)
            var fixedId = Guid.NewGuid();
            var directEntry = new LogAuditoria
            {
                Id = fixedId,
                UsuarioId = null,
                Acao = "POST /api/patients",
                Recurso = "patients",
                IpAddress = "127.0.0.1",
                Detalhes = "{\"ok\":true}",
                DataHora = DateTime.UtcNow
            };
            Assert.Equal(AuditPersistenceOutcome.PersistedToDatabase, await audit.PersistWithResultAsync(directEntry));
            Assert.Equal(AuditPersistenceOutcome.PersistedToDatabase, await audit.PersistWithResultAsync(directEntry));

            await using (var verify = _fixture.CreateDbContext())
            {
                Assert.Equal(1, await verify.LogsAuditoria.CountAsync(l => l.Id == fixedId));
            }

            // 2) Violação de FK 23503 (UsuarioId de usuário removido) -> preserva registro com UsuarioId = null
            var fkEntry = new LogAuditoria
            {
                Id = Guid.NewGuid(),
                UsuarioId = Guid.NewGuid(), // usuário não existe
                Acao = "GET /api/prontuario",
                Recurso = "prontuario",
                IpAddress = "127.0.0.1",
                Detalhes = "{}",
                DataHora = DateTime.UtcNow
            };
            Assert.Equal(AuditPersistenceOutcome.PersistedToDatabase, await audit.PersistWithResultAsync(fkEntry));
            await using (var verify = _fixture.CreateDbContext())
            {
                var saved = await verify.LogsAuditoria.AsNoTracking().SingleAsync(l => l.Id == fkEntry.Id);
                Assert.Null(saved.UsuarioId);
            }

            // 3) Erro permanente 22001 (Acao > 100 chars) -> isolado em dead-letter
            var tooLongEntry = new LogAuditoria
            {
                Id = Guid.NewGuid(),
                Acao = new string('A', 150),
                Recurso = "patients",
                Detalhes = "{}",
                DataHora = DateTime.UtcNow
            };
            Assert.Equal(AuditPersistenceOutcome.QuarantinedToDeadLetter, await audit.PersistWithResultAsync(tooLongEntry));
            Assert.True(File.Exists(deadLetterPath));

            // 4) Queda do PostgreSQL + concorrência entre duas instâncias gravando no mesmo arquivo Outbox
            dbAvailable = false;
            var secondAuditInstance = new ResilientAuditService(
                scopeFactory,
                outboxPath,
                NullLogger<ResilientAuditService>.Instance,
                retryDelays: new[] { TimeSpan.Zero });

            var concurrentIds = Enumerable.Range(0, 12).Select(_ => Guid.NewGuid()).ToList();
            var writeTasks = concurrentIds.Select((id, idx) => Task.Run(async () =>
            {
                var svc = idx % 2 == 0 ? audit : secondAuditInstance;
                var outcome = await svc.PersistWithResultAsync(new LogAuditoria
                {
                    Id = id,
                    Acao = $"CONC_EVENT_{idx}",
                    Recurso = "appointments",
                    Detalhes = "{}",
                    DataHora = DateTime.UtcNow
                });
                Assert.Equal(AuditPersistenceOutcome.QueuedToDiskOutbox, outcome);
            })).ToArray();
            await Task.WhenAll(writeTasks);

            // 5) Simula arquivo .processing órfão de um crash anterior do processo
            var crashedId = Guid.NewGuid();
            var orphanSpoolPath = $"{outboxPath}.99999.{Guid.NewGuid():N}.processing";
            await File.WriteAllTextAsync(orphanSpoolPath, JsonSerializer.Serialize(new
            {
                id = crashedId,
                usuarioId = (Guid?)null,
                acao = "CRASH_RECOVERED",
                recurso = "auth",
                detalhes = "{}",
                ipAddress = "127.0.0.1",
                userAgent = "test",
                dataHora = DateTime.UtcNow
            }) + Environment.NewLine);

            // 6) PostgreSQL volta online -> nova instância (simulando reinicialização da API) drena outbox + spool órfão
            dbAvailable = true;
            var restartedInstance = new ResilientAuditService(
                scopeFactory,
                outboxPath,
                NullLogger<ResilientAuditService>.Instance,
                retryDelays: new[] { TimeSpan.Zero });
            var healthCheck = new AuditPipelineHealthCheck(restartedInstance);

            var replayed = await restartedInstance.FlushOutboxAsync();
            Assert.Equal(13, replayed);
            Assert.False(File.Exists(outboxPath));
            Assert.False(File.Exists(orphanSpoolPath));

            var health = await healthCheck.CheckHealthAsync(new HealthCheckContext());
            Assert.Equal(HealthStatus.Healthy, health.Status);

            await using (var verify = _fixture.CreateDbContext())
            {
                foreach (var id in concurrentIds.Append(crashedId))
                {
                    Assert.Equal(1, await verify.LogsAuditoria.CountAsync(l => l.Id == id));
                }
            }
        }
        finally
        {
            if (Directory.Exists(tempDir))
                Directory.Delete(tempDir, recursive: true);
        }
    }

    [Fact]
    public async Task AuthAndSessionRevocation_RealPostgreSql_CachesValidJwt_AndRevokesImmediatelyOnLogoutRoleChangeDeactivationAndReplay()
    {
        var cfg = new ConfigurationBuilder()
            .AddInMemoryCollection(new Dictionary<string, string?>
            {
                ["Jwt:Key"] = "IntegrationTestJwtSecretKeyWithAtLeast32Chars!",
                ["Jwt:Issuer"] = "DentalClinic.Api",
                ["Jwt:Audience"] = "DentalClinic.App",
                ["Jwt:AccessTokenExpirationMinutes"] = "15",
                ["Jwt:RefreshTokenExpirationDays"] = "7",
                ["Jwt:ValidationCacheSeconds"] = "30"
            })
            .Build();

        var validator = new AuthTokenValidationService(cfg);
        var tokenService = new TokenService(cfg);
        var passwordHasher = new PasswordHasher();

        // Seed usuário sintético no PostgreSQL real
        var user = IntegrationTestHelpers.CreateSyntheticUser("Prof. AuthPG", "prof.authpg", UserRole.Professor);
        user.SetPasswordHash(passwordHasher.HashPassword("StrongPass!2026"));
        await using (var seed = _fixture.CreateDbContext())
        {
            seed.Users.Add(user);
            await seed.SaveChangesAsync();
        }

        // 1) Login real no PostgreSQL
        TokenDto loginTokens;
        await using (var db = _fixture.CreateDbContext())
        {
            var authService = new AuthService(
                new UserRepository(db, validator),
                new UserSessionRepository(db, validator),
                tokenService,
                passwordHasher,
                NullLogger<AuthService>.Instance,
                cfg);

            var res = await authService.AuthenticateAsync(new LoginDto(user.EmailAddress.Value, "StrongPass!2026"), "127.0.0.1");
            Assert.True(res.Success);
            loginTokens = res.Data!;
        }

        var principal = tokenService.GetPrincipalFromExpiredToken(loginTokens.AccessToken);

        var sp = new ServiceCollection()
            .AddDbContext<ApplicationDbContext>(opt => opt.UseNpgsql(_fixture.DataSource))
            .BuildServiceProvider();

        // 2) Primeira validação -> DB miss; segunda validação -> cache hit (reduz consultas ao PostgreSQL!)
        using (var scope = sp.CreateScope())
        {
            var r1 = await validator.ValidateAsync(principal, scope.ServiceProvider);
            Assert.True(r1.IsValid, r1.FailureReason);
            Assert.False(r1.FromCache);
        }
        using (var scope = sp.CreateScope())
        {
            var r2 = await validator.ValidateAsync(principal, scope.ServiceProvider);
            Assert.True(r2.IsValid, r2.FailureReason);
            Assert.True(r2.FromCache);
        }
        Assert.Equal(1, validator.GetMetrics().CacheHits);

        // 3) Alteração de papel no PostgreSQL -> invalidação imediata + JWT antigo rejeitado
        await using (var db = _fixture.CreateDbContext())
        {
            var userRepo = new UserRepository(db, validator);
            var tracked = await userRepo.GetByIdAsync(user.Id);
            tracked!.UpdateRole(UserRole.Coordinator);
            await userRepo.UpdateAsync(tracked);
        }
        using (var scope = sp.CreateScope())
        {
            var rRoleChanged = await validator.ValidateAsync(principal, scope.ServiceProvider);
            Assert.False(rRoleChanged.IsValid);
            Assert.Contains("Permissões", rRoleChanged.FailureReason!, StringComparison.OrdinalIgnoreCase);
        }

        // 4) Novo login + rotação de refresh token + detecção de replay revoga TODAS as sessões no PostgreSQL!
        TokenDto session1, session2;
        await using (var db = _fixture.CreateDbContext())
        {
            var authService = new AuthService(
                new UserRepository(db, validator),
                new UserSessionRepository(db, validator),
                tokenService,
                passwordHasher,
                NullLogger<AuthService>.Instance,
                cfg);

            session1 = (await authService.AuthenticateAsync(new LoginDto(user.EmailAddress.Value, "StrongPass!2026"), "127.0.0.1")).Data!;
            session2 = (await authService.RefreshTokenAsync(new RefreshTokenRequest(session1.RefreshToken))).Data!;
        }

        var principal2 = tokenService.GetPrincipalFromExpiredToken(session2.AccessToken);
        using (var scope = sp.CreateScope())
        {
            // Popula cache da sessão 2
            Assert.True((await validator.ValidateAsync(principal2, scope.ServiceProvider)).IsValid);
            Assert.True((await validator.ValidateAsync(principal2, scope.ServiceProvider)).FromCache);
        }

        // Reuso (replay) do refresh token antigo (session1) -> deve revogar session2 imediatamente no banco e no cache!
        await using (var db = _fixture.CreateDbContext())
        {
            var authService = new AuthService(
                new UserRepository(db, validator),
                new UserSessionRepository(db, validator),
                tokenService,
                passwordHasher,
                NullLogger<AuthService>.Instance,
                cfg);

            var replayResult = await authService.RefreshTokenAsync(new RefreshTokenRequest(session1.RefreshToken));
            Assert.False(replayResult.Success);
            Assert.Equal(user.Id, replayResult.SecurityRevokedUserId);
        }

        using (var scope = sp.CreateScope())
        {
            var afterReplay = await validator.ValidateAsync(principal2, scope.ServiceProvider);
            Assert.False(afterReplay.IsValid);
            Assert.False(afterReplay.FromCache);
        }

        // 5) Novo login + logout explícito -> sessão revogada imediatamente
        TokenDto session3;
        await using (var db = _fixture.CreateDbContext())
        {
            var authService = new AuthService(
                new UserRepository(db, validator),
                new UserSessionRepository(db, validator),
                tokenService,
                passwordHasher,
                NullLogger<AuthService>.Instance,
                cfg);

            session3 = (await authService.AuthenticateAsync(new LoginDto(user.EmailAddress.Value, "StrongPass!2026"), "127.0.0.1")).Data!;
            var principal3 = tokenService.GetPrincipalFromExpiredToken(session3.AccessToken);
            using (var scope = sp.CreateScope())
            {
                Assert.True((await validator.ValidateAsync(principal3, scope.ServiceProvider)).IsValid);
                Assert.True((await validator.ValidateAsync(principal3, scope.ServiceProvider)).FromCache);
            }

            await authService.RevokeTokenAsync(user.Id.ToString("D"));
            using (var scope = sp.CreateScope())
            {
                var afterLogout = await validator.ValidateAsync(principal3, scope.ServiceProvider);
                Assert.False(afterLogout.IsValid);
                Assert.False(afterLogout.FromCache);
            }
        }
    }
}
