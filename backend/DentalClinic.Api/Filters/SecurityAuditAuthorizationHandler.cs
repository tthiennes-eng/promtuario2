using System.Collections.Concurrent;
using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Authorization.Policy;

namespace DentalClinic.Api.Filters;

/// <summary>
/// Intercepta rejeições de autorização (HTTP 401/403) emitidas pelo middleware [Authorize]
/// antes da execução dos controllers, garantindo trilha de auditoria completa na tabela logs_auditoria
/// sem permitir amplificação de escrita (DoS) por requisições 401 anônimas.
/// </summary>
public sealed class SecurityAuditAuthorizationHandler : IAuthorizationMiddlewareResultHandler
{
    private const int MaxUnauthorizedAuditsPerIpPerMinute = 20;
    private const int MaxTrackedIps = 4096;

    private readonly AuthorizationMiddlewareResultHandler _defaultHandler = new();
    private readonly ConcurrentDictionary<string, (DateTime WindowStartUtc, int Count)> _unauthorizedRateByIp = new();

    private bool TryConsumeUnauthorizedAuditBudget(string ip)
    {
        var now = DateTime.UtcNow;
        if (_unauthorizedRateByIp.Count > MaxTrackedIps)
        {
            foreach (var kv in _unauthorizedRateByIp)
            {
                if (now - kv.Value.WindowStartUtc > TimeSpan.FromMinutes(1))
                {
                    _unauthorizedRateByIp.TryRemove(kv.Key, out _);
                }
            }
            if (_unauthorizedRateByIp.Count > MaxTrackedIps)
            {
                var toRemove = _unauthorizedRateByIp
                    .OrderBy(kv => kv.Value.WindowStartUtc)
                    .Take(_unauthorizedRateByIp.Count / 2)
                    .Select(kv => kv.Key)
                    .ToList();
                foreach (var key in toRemove)
                {
                    _unauthorizedRateByIp.TryRemove(key, out _);
                }
            }
        }

        var updated = _unauthorizedRateByIp.AddOrUpdate(
            ip,
            _ => (now, 1),
            (_, existing) =>
            {
                if (now - existing.WindowStartUtc >= TimeSpan.FromMinutes(1))
                {
                    return (now, 1);
                }
                if (existing.Count > MaxUnauthorizedAuditsPerIpPerMinute)
                {
                    return existing;
                }
                return (existing.WindowStartUtc, existing.Count + 1);
            });
        return updated.Count <= MaxUnauthorizedAuditsPerIpPerMinute;
    }

    public async Task HandleAsync(
        RequestDelegate next,
        HttpContext context,
        AuthorizationPolicy policy,
        PolicyAuthorizationResult authorizeResult)
    {
        await _defaultHandler.HandleAsync(next, context, policy, authorizeResult);

        if (!authorizeResult.Forbidden && !authorizeResult.Challenged)
            return;

        try
        {
            var ip = context.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
            if (ip.Length > 45) ip = ip[..45];

            // Limita escrita de 401 anônimos por IP para evitar DoS na tabela logs_auditoria;
            // rejeições autenticadas 403 (AUTH_FORBIDDEN) são sempre registradas.
            if (!authorizeResult.Forbidden && !TryConsumeUnauthorizedAuditBudget(ip))
                return;

            var userIdStr = context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
            Guid? userId = Guid.TryParse(userIdStr, out var parsed) && parsed != Guid.Empty ? parsed : null;

            var path = context.Request.Path.Value ?? "/";
            if (path.Length > 100) path = path[..100];

            var action = authorizeResult.Forbidden ? "AUTH_FORBIDDEN" : "AUTH_UNAUTHORIZED";
            var details = JsonSerializer.Serialize(new
            {
                method = context.Request.Method,
                path,
                statusCode = context.Response.StatusCode
            });

            var logEntry = new LogAuditoria
            {
                UsuarioId = userId,
                Acao = action,
                Recurso = path,
                IpAddress = ip,
                DataHora = DateTime.UtcNow,
                Detalhes = details
            };

            var auditPersistence = context.RequestServices.GetService<DentalClinic.Api.Infrastructure.IAuditPersistenceService>();
            if (auditPersistence != null)
            {
                await auditPersistence.PersistAsync(logEntry, CancellationToken.None);
            }
            else if (context.RequestServices.GetService<IServiceScopeFactory>() is { } scopeFactory)
            {
                using var scope = scopeFactory.CreateScope();
                var auditRepo = scope.ServiceProvider.GetService<ILogAuditoriaRepository>();
                if (auditRepo == null) return;
                await auditRepo.CreateAsync(logEntry);
                await auditRepo.SaveChangesAsync();
            }
            else
            {
                var auditRepo = context.RequestServices.GetService<ILogAuditoriaRepository>();
                if (auditRepo == null) return;
                await auditRepo.CreateAsync(logEntry);
                await auditRepo.SaveChangesAsync();
            }
        }
        catch
        {
            // Falha de auditoria nunca sobrescreve a resposta 401/403
        }
    }
}
