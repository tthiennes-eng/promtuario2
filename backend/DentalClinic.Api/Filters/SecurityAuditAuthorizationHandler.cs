using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Authorization.Policy;

namespace DentalClinic.Api.Filters;

/// <summary>
/// Intercepta rejeições de autorização (HTTP 401/403) emitidas pelo middleware [Authorize]
/// antes da execução dos controllers, garantindo trilha de auditoria completa na tabela logs_auditoria.
/// </summary>
public sealed class SecurityAuditAuthorizationHandler : IAuthorizationMiddlewareResultHandler
{
    private readonly AuthorizationMiddlewareResultHandler _defaultHandler = new();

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
            var auditRepo = context.RequestServices.GetService<ILogAuditoriaRepository>();
            if (auditRepo == null) return;

            var userIdStr = context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
            Guid? userId = Guid.TryParse(userIdStr, out var parsed) && parsed != Guid.Empty ? parsed : null;

            var ip = context.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
            if (ip.Length > 45) ip = ip[..45];

            var path = context.Request.Path.Value ?? "/";
            if (path.Length > 100) path = path[..100];

            var action = authorizeResult.Forbidden ? "AUTH_FORBIDDEN" : "AUTH_UNAUTHORIZED";
            var details = JsonSerializer.Serialize(new
            {
                method = context.Request.Method,
                path,
                statusCode = context.Response.StatusCode
            });

            await auditRepo.CreateAsync(new LogAuditoria
            {
                UsuarioId = userId,
                Acao = action,
                Recurso = path,
                IpAddress = ip,
                DataHora = DateTime.UtcNow,
                Detalhes = details
            });
            await auditRepo.SaveChangesAsync();
        }
        catch
        {
            // Falha de auditoria nunca sobrescreve a resposta 401/403
        }
    }
}
