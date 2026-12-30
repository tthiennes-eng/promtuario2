using System.Text.Json;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Infrastructure.Persistence;
using Microsoft.Extensions.Diagnostics.HealthChecks;

namespace DentalClinic.Api.Infrastructure;

public sealed class DatabaseHealthCheck : IHealthCheck
{
    private readonly ApplicationDbContext _dbContext;

    public DatabaseHealthCheck(ApplicationDbContext dbContext)
    {
        _dbContext = dbContext;
    }

    public async Task<HealthCheckResult> CheckHealthAsync(
        HealthCheckContext context,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var canConnect = await _dbContext.Database.CanConnectAsync(cancellationToken);
            return canConnect
                ? HealthCheckResult.Healthy("PostgreSQL conectado.")
                : HealthCheckResult.Unhealthy("Não foi possível conectar ao PostgreSQL.");
        }
        catch (Exception ex)
        {
            return HealthCheckResult.Unhealthy("Erro ao verificar conectividade com o banco de dados.", ex);
        }
    }
}

public sealed class StorageHealthCheck : IHealthCheck
{
    private readonly IStorageService _storageService;

    public StorageHealthCheck(IStorageService storageService)
    {
        _storageService = storageService;
    }

    public async Task<HealthCheckResult> CheckHealthAsync(
        HealthCheckContext context,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var ok = await _storageService.CheckHealthAsync(cancellationToken);
            return ok
                ? HealthCheckResult.Healthy($"Storage ({_storageService.GetType().Name}) operacional.")
                : HealthCheckResult.Unhealthy($"Storage ({_storageService.GetType().Name}) sem permissão de leitura/escrita.");
        }
        catch (Exception ex)
        {
            return HealthCheckResult.Unhealthy("Erro ao verificar storage de anexos.", ex);
        }
    }
}

public sealed class RedisHealthCheck : IHealthCheck
{
    private readonly IRateLimitStore _rateLimitStore;

    public RedisHealthCheck(IRateLimitStore rateLimitStore)
    {
        _rateLimitStore = rateLimitStore;
    }

    public async Task<HealthCheckResult> CheckHealthAsync(
        HealthCheckContext context,
        CancellationToken cancellationToken = default)
    {
        try
        {
            var ok = await _rateLimitStore.CheckHealthAsync(cancellationToken);
            if (ok)
                return HealthCheckResult.Healthy("RateLimit/Redis operacional.");

            if (_rateLimitStore is RedisRateLimitStore redisStore)
            {
                return HealthCheckResult.Degraded(
                    $"Redis indisponível (circuitOpen={redisStore.IsCircuitOpen}, consecutiveFailures={redisStore.ConsecutiveFailures}); operando em fallback local com cota conservadora por réplica.");
            }
            return HealthCheckResult.Degraded("Redis indisponível; operando em fallback local em memória.");
        }
        catch (Exception ex)
        {
            return HealthCheckResult.Degraded("Erro ao consultar Redis; fallback local conservador ativo.", ex);
        }
    }
}

public static class HealthCheckResponseWriter
{
    public static Task WriteJsonResponseAsync(HttpContext context, HealthReport report)
    {
        context.Response.ContentType = "application/json; charset=utf-8";
        var payload = new
        {
            status = report.Status.ToString(),
            totalDurationMs = Math.Round(report.TotalDuration.TotalMilliseconds, 2),
            requestId = context.TraceIdentifier,
            timestampUtc = DateTime.UtcNow,
            checks = report.Entries.ToDictionary(
                kv => kv.Key,
                kv => new
                {
                    status = kv.Value.Status.ToString(),
                    description = kv.Value.Description,
                    durationMs = Math.Round(kv.Value.Duration.TotalMilliseconds, 2)
                })
        };

        return context.Response.WriteAsync(JsonSerializer.Serialize(payload, new JsonSerializerOptions
        {
            PropertyNamingPolicy = JsonNamingPolicy.CamelCase
        }));
    }
}
