using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.Mvc.Filters;
using Microsoft.AspNetCore.Mvc.Infrastructure;
using System.Security.Claims;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Infrastructure.Persistence;
using System.Text.Json;

namespace DentalClinic.Api.Filters;

/// <summary>
/// Filtro global de auditoria para conformidade com a LGPD.
/// </summary>
public class AuditFilter : IAsyncActionFilter
{
    private readonly IServiceScopeFactory _scopeFactory;
    private readonly ILogger<AuditFilter> _logger;
    private readonly IAuditPersistenceService? _auditPersistence;

    public AuditFilter(
        IServiceScopeFactory scopeFactory,
        ILogger<AuditFilter> logger,
        IAuditPersistenceService? auditPersistence = null)
    {
        _scopeFactory = scopeFactory;
        _logger = logger;
        _auditPersistence = auditPersistence;
    }

    public async Task OnActionExecutionAsync(ActionExecutingContext context, ActionExecutionDelegate next)
    {
        var resultContext = await next();

        var userIdClaim = context.HttpContext.User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdClaim) || !Guid.TryParse(userIdClaim, out var userId))
            return;

        if (context.HttpContext.Items.ContainsKey("AuditLogged"))
            return;

        var path = context.HttpContext.Request.Path.ToString();
        if (path.StartsWith("/api/logs", StringComparison.OrdinalIgnoreCase))
            return;
        var method = context.HttpContext.Request.Method;
        var isSensitiveRead = method == "GET" && (
            path.Contains("/prontuario", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/odontogram", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/patients", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/appointments", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/waitlist", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/anexos", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/documentos", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/treatmentplans", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/evolutions", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/reports", StringComparison.OrdinalIgnoreCase)
            || path.Contains("/users", StringComparison.OrdinalIgnoreCase));

        // Registra ações de escrita, autenticação e leituras de dados clínicos/LGPD (HIGH-11)
        if (method != "GET" || isSensitiveRead)
        {
            var statusCode = resultContext.Exception != null && !resultContext.ExceptionHandled
                ? 500
                : resultContext.Result switch
                {
                    ForbidResult => StatusCodes.Status403Forbidden,
                    ChallengeResult => StatusCodes.Status401Unauthorized,
                    IStatusCodeActionResult s when s.StatusCode.HasValue => s.StatusCode.Value,
                    _ => context.HttpContext.Response.StatusCode
                };

            var rawAcao = $"{method} {path}";
            var acao = rawAcao.Length > 100 ? rawAcao[..100] : rawAcao;

            var rawRecurso = path.Split('/').Skip(2).FirstOrDefault() ?? "API";
            var recurso = rawRecurso.Length > 100 ? rawRecurso[..100] : rawRecurso;
            var userAgent = context.HttpContext.Request.Headers.UserAgent.ToString();
            var rawIp = context.HttpContext.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
            var safeIp = rawIp.Length > 45 ? rawIp[..45] : rawIp;

            var sanitizedQuery = SanitizeQueryString(context.HttpContext.Request.Query);
            var auditId = Guid.NewGuid();
            var auditLog = new LogAuditoria
            {
                Id = auditId,
                UsuarioId = userId,
                Acao = acao,
                Recurso = recurso,
                IpAddress = safeIp,
                UserAgent = string.IsNullOrWhiteSpace(userAgent) ? null : (userAgent.Length > 500 ? userAgent[..500] : userAgent),
                DataHora = DateTime.UtcNow,
                Detalhes = JsonSerializer.Serialize(new
                {
                    AuditEventId = auditId,
                    RequestId = context.HttpContext.TraceIdentifier,
                    StatusCode = statusCode,
                    Path = path,
                    Query = sanitizedQuery
                })
            };

            if (_auditPersistence != null)
            {
                await _auditPersistence.PersistAsync(auditLog, CancellationToken.None);
            }
            else
            {
                try
                {
                    using var scope = _scopeFactory.CreateScope();
                    var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();
                    db.LogsAuditoria.Add(auditLog);
                    await db.SaveChangesAsync();
                }
                catch (Exception ex)
                {
                    _logger.LogError(ex, "Falha ao gravar auditoria sem IAuditPersistenceService configurado ({AuditId}).", auditId);
                }
            }
        }
    }

    private static readonly HashSet<string> SensitiveQueryKeys = new(StringComparer.OrdinalIgnoreCase)
    {
        "search", "cpf", "email", "phone", "sus", "token", "access_token", "password", "query", "q"
    };

    private static string SanitizeQueryString(IQueryCollection query)
    {
        if (query == null || query.Count == 0) return string.Empty;
        var parts = new List<string>(query.Count);
        foreach (var kv in query)
        {
            var key = kv.Key;
            var value = SensitiveQueryKeys.Contains(key)
                ? "[REDACTED]"
                : kv.Value.ToString();
            parts.Add($"{key}={value}");
        }
        return "?" + string.Join("&", parts);
    }
}
