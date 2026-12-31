using System.Security.Claims;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Infrastructure.Persistence;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;
using Npgsql;
using Testcontainers.PostgreSql;
using Xunit;

namespace DentalClinic.IntegrationTests;

/// <summary>
/// Fixture compartilhada que provisiona uma instância real e isolada do PostgreSQL 16
/// (via Testcontainers ou via TEST_POSTGRES_CONNECTION_STRING quando fornecida pelo CI),
/// executa automaticamente todas as migrations do EF Core e oferece isolamento/limpeza determinística.
/// </summary>
public sealed class PostgreSqlIntegrationFixture : IAsyncLifetime
{
    private PostgreSqlContainer? _container;
    private string _adminConnectionString = string.Empty;
    private string _baseConnectionString = string.Empty;
    private readonly List<string> _temporaryDatabases = new();

    public string ConnectionString => _baseConnectionString;

    public NpgsqlDataSource DataSource { get; private set; } = null!;

    public async Task InitializeAsync()
    {
        var envConn = Environment.GetEnvironmentVariable("TEST_POSTGRES_CONNECTION_STRING")?.Trim();
        if (!string.IsNullOrWhiteSpace(envConn))
        {
            _adminConnectionString = envConn;
            var isolatedDb = await CreateEmptyDatabaseInternalAsync("sigodonto_it_main");
            _baseConnectionString = isolatedDb.ConnectionString;
        }
        else
        {
            _container = new PostgreSqlBuilder()
                .WithImage("postgres:16-alpine")
                .WithDatabase("sigodonto_integration_test")
                .WithUsername("postgres")
                .WithPassword("postgres_integration_test_pwd")
                .Build();
            await _container.StartAsync();
            _baseConnectionString = _container.GetConnectionString();
            _adminConnectionString = _baseConnectionString;
        }

        var dsBuilder = new NpgsqlDataSourceBuilder(_baseConnectionString);
        dsBuilder.EnableDynamicJson();
        DataSource = dsBuilder.Build();

        await using var db = CreateDbContext();
        await db.Database.MigrateAsync();
    }

    public ApplicationDbContext CreateDbContext()
    {
        var options = new DbContextOptionsBuilder<ApplicationDbContext>()
            .UseNpgsql(DataSource)
            .Options;
        return new ApplicationDbContext(options);
    }

    public NpgsqlDataSource CreateIndependentDataSource(int maxPoolSize = 30)
    {
        var csb = new NpgsqlConnectionStringBuilder(_baseConnectionString)
        {
            MaxPoolSize = maxPoolSize
        };
        var builder = new NpgsqlDataSourceBuilder(csb.ConnectionString);
        builder.EnableDynamicJson();
        return builder.Build();
    }

    public ApplicationDbContext CreateDbContextWith(NpgsqlDataSource dataSource)
    {
        var options = new DbContextOptionsBuilder<ApplicationDbContext>()
            .UseNpgsql(dataSource)
            .Options;
        return new ApplicationDbContext(options);
    }

    /// <summary>
    /// Cria um banco de dados PostgreSQL completamente vazio e isolado dentro da mesma instância
    /// (ideal para validar execução completa de migrations, rollback Down() e bancos legados).
    /// </summary>
    public async Task<(string DatabaseName, string ConnectionString, NpgsqlDataSource DataSource)> CreateIsolatedEmptyDatabaseAsync(string prefix = "sigodonto_mig")
    {
        var created = await CreateEmptyDatabaseInternalAsync(prefix);
        var dsBuilder = new NpgsqlDataSourceBuilder(created.ConnectionString);
        dsBuilder.EnableDynamicJson();
        return (created.DatabaseName, created.ConnectionString, dsBuilder.Build());
    }

    private async Task<(string DatabaseName, string ConnectionString)> CreateEmptyDatabaseInternalAsync(string prefix)
    {
        var dbName = $"{prefix}_{Guid.NewGuid():N}"[..Math.Min(55, prefix.Length + 1 + 32)].ToLowerInvariant();
        var adminBuilder = new NpgsqlConnectionStringBuilder(_adminConnectionString);
        var targetBuilder = new NpgsqlConnectionStringBuilder(_adminConnectionString)
        {
            Database = dbName
        };

        await using var adminConn = new NpgsqlConnection(adminBuilder.ConnectionString);
        await adminConn.OpenAsync();
        await using (var cmd = adminConn.CreateCommand())
        {
            cmd.CommandText = $"CREATE DATABASE \"{dbName}\";";
            await cmd.ExecuteNonQueryAsync();
        }
        lock (_temporaryDatabases)
        {
            _temporaryDatabases.Add(dbName);
        }
        return (dbName, targetBuilder.ConnectionString);
    }

    /// <summary>
    /// Limpa todos os dados sintéticos entre testes preservando o schema migrado e a sequência de ordem de cadastro.
    /// </summary>
    public async Task ResetDatabaseDataAsync()
    {
        await using var conn = await DataSource.OpenConnectionAsync();
        await using var cmd = conn.CreateCommand();
        cmd.CommandText = @"
            TRUNCATE TABLE
                public.agendamentos,
                public.evolucoes,
                public.anamneses,
                public.odontogramas,
                public.anexos,
                public.receitas,
                public.atestados,
                public.""TreatmentItems"",
                public.""TreatmentPlans"",
                public.lista_espera,
                public.patient_change_logs,
                public.prontuario_fichas,
                public.notificacoes,
                public.logs_auditoria,
                public.""UserSessions"",
                public.""Attachments"",
                public.""MedicalRecords"",
                public.duplas_academicas,
                public.metas_academicas,
                public.semestres_letivos,
                public.procedimentos,
                public.pacientes,
                public.clinicas,
                public.usuarios
            RESTART IDENTITY CASCADE;
            SELECT setval('public.pacientes_ordem_cadastro_seq', 1, false);
            SELECT setval('public.lista_espera_senha_seq', 1, false);
        ";
        await cmd.ExecuteNonQueryAsync();
    }

    public async Task DisposeAsync()
    {
        if (DataSource != null)
        {
            await DataSource.DisposeAsync();
        }

        if (_container != null)
        {
            await _container.DisposeAsync();
        }
        else if (!string.IsNullOrWhiteSpace(_adminConnectionString) && _temporaryDatabases.Count > 0)
        {
            try
            {
                await using var adminConn = new NpgsqlConnection(_adminConnectionString);
                await adminConn.OpenAsync();
                foreach (var dbName in _temporaryDatabases)
                {
                    try
                    {
                        await using var termCmd = adminConn.CreateCommand();
                        termCmd.CommandText = @"
                            SELECT pg_terminate_backend(pid)
                            FROM pg_stat_activity
                            WHERE datname = @db AND pid <> pg_backend_pid();";
                        termCmd.Parameters.AddWithValue("db", dbName);
                        await termCmd.ExecuteNonQueryAsync();

                        await using var dropCmd = adminConn.CreateCommand();
                        dropCmd.CommandText = $"DROP DATABASE IF EXISTS \"{dbName}\";";
                        await dropCmd.ExecuteNonQueryAsync();
                    }
                    catch { }
                }
            }
            catch { }
        }
    }
}

[CollectionDefinition(Name)]
public sealed class PostgreSqlCollection : ICollectionFixture<PostgreSqlIntegrationFixture>
{
    public const string Name = "PostgreSqlIntegration";
}

internal static class IntegrationTestHelpers
{
    public static TController WithUser<TController>(this TController controller, string role, Guid userId, string? name = null)
        where TController : ControllerBase
    {
        var claims = new List<Claim>
        {
            new(ClaimTypes.NameIdentifier, userId.ToString("D")),
            new(ClaimTypes.Role, role),
            new(ClaimTypes.Name, name ?? $"SynthUser-{role}")
        };
        var httpContext = new DefaultHttpContext
        {
            User = new ClaimsPrincipal(new ClaimsIdentity(claims, "Bearer"))
        };
        controller.ControllerContext = new ControllerContext { HttpContext = httpContext };
        return controller;
    }

    /// <summary>
    /// Gera CPF matematicamente válido porém puramente sintético (nunca usa dados reais de pacientes).
    /// </summary>
    public static string GenerateSyntheticValidCpf(int seed)
    {
        var baseNumber = 100_000_000L + (Math.Abs(seed) % 800_000_000L);
        var digits = baseNumber.ToString("D9").Select(c => c - '0').ToArray();
        // Evita sequência repetida inválida (ex.: 111111111)
        if (digits.Distinct().Count() == 1)
            digits[8] = (digits[8] + 1) % 10;

        var sum1 = 0;
        for (var i = 0; i < 9; i++) sum1 += digits[i] * (10 - i);
        var rem1 = sum1 % 11;
        var d1 = rem1 < 2 ? 0 : 11 - rem1;

        var sum2 = 0;
        for (var i = 0; i < 9; i++) sum2 += digits[i] * (11 - i);
        sum2 += d1 * 2;
        var rem2 = sum2 % 11;
        var d2 = rem2 < 2 ? 0 : 11 - rem2;

        return string.Concat(digits.Select(d => d.ToString())) + d1 + d2;
    }

    public static User CreateSyntheticUser(string name, string emailPrefix, UserRole role)
    {
        var u = User.Create(
            name,
            $"{emailPrefix}.{Guid.NewGuid():N}@synthetic.test",
            string.Empty,
            null,
            null,
            null,
            role);
        u.SetPasswordHash("enh$" + BCrypt.Net.BCrypt.EnhancedHashPassword("SynthPass!2026", 4));
        u.ConfirmEmail();
        u.Activate();
        return u;
    }

    public static Patient CreateSyntheticPatient(string label, int cpfSeed) => new()
    {
        Id = Guid.NewGuid(),
        FullName = $"Paciente Sintetico {label}",
        CPF = GenerateSyntheticValidCpf(cpfSeed),
        BirthDate = new DateTime(1992, 4, 15, 0, 0, 0, DateTimeKind.Utc),
        IsActive = true,
        LgpdConsent = true
    };
}
