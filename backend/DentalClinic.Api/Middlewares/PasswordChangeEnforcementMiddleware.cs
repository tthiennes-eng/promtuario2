using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Core.Domain.Repositories;

namespace DentalClinic.Api.Middlewares;

/// <summary>
/// Impede acesso a endpoints de negócio enquanto o usuário possuir MustChangePassword == true,
/// liberando apenas troca de senha, logout, consulta de perfil (/api/auth/me), refresh e health checks.
/// </summary>
public sealed class PasswordChangeEnforcementMiddleware
{
    private readonly RequestDelegate _next;

    public PasswordChangeEnforcementMiddleware(RequestDelegate next)
    {
        _next = next;
    }

    public async Task InvokeAsync(HttpContext context)
    {
        if (context.User?.Identity?.IsAuthenticated == true && !IsExemptPath(context.Request.Path))
        {
            bool? mustChangePassword = null;
            if (context.Items.TryGetValue(
                    DentalClinic.Api.Infrastructure.AuthTokenValidationService.MustChangePasswordItemKey,
                    out var cachedFlag) &&
                cachedFlag is bool validatedFlag)
            {
                mustChangePassword = validatedFlag;
            }
            else
            {
                var userIdRaw = context.User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
                if (Guid.TryParse(userIdRaw, out var userId) && userId != Guid.Empty)
                {
                    var userRepo = context.RequestServices.GetService<IUserRepository>();
                    if (userRepo != null)
                    {
                        var user = await userRepo.GetByIdAsync(userId);
                        mustChangePassword = user?.MustChangePassword;
                    }
                }
            }

            if (mustChangePassword == true)
            {
                context.Response.StatusCode = StatusCodes.Status403Forbidden;
                context.Response.ContentType = "application/json";
                var payload = JsonSerializer.Serialize(new
                {
                    code = "PASSWORD_CHANGE_REQUIRED",
                    message = "É obrigatório alterar sua senha temporária antes de acessar o sistema."
                });
                await context.Response.WriteAsync(payload);
                return;
            }
        }

        await _next(context);
    }

    private static bool IsExemptPath(PathString path)
    {
        return path.StartsWithSegments("/api/auth/change-password", StringComparison.OrdinalIgnoreCase)
            || path.StartsWithSegments("/api/auth/logout", StringComparison.OrdinalIgnoreCase)
            || path.StartsWithSegments("/api/auth/me", StringComparison.OrdinalIgnoreCase)
            || path.StartsWithSegments("/api/auth/refresh", StringComparison.OrdinalIgnoreCase)
            || path.StartsWithSegments("/health", StringComparison.OrdinalIgnoreCase);
    }
}
