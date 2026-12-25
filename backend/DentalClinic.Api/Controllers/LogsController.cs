using System.Security.Claims;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para visualização de logs de auditoria e conformidade LGPD.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class LogsController : ControllerBase
{
    private readonly ILogAuditoriaRepository _repository;
    private readonly ILogger<LogsController> _logger;

    public LogsController(ILogAuditoriaRepository repository, ILogger<LogsController> logger)
    {
        _repository = repository;
        _logger = logger;
    }

    /// <summary>
    /// Lista os logs de auditoria de forma paginada (restrito a Administradores).
    /// </summary>
    [HttpGet]
    [Authorize(Roles = "Admin")]
    public async Task<IActionResult> Get(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50,
        [FromQuery] Guid? userId = null,
        [FromQuery] string? action = null,
        [FromQuery] string? resourceId = null)
    {
        try
        {
            var safePage = Math.Max(1, page);
            var safePageSize = Math.Clamp(pageSize, 1, 200);
            var (items, total) = await _repository.GetPagedAsync(safePage, safePageSize, userId, action, resourceId);

            return Ok(new
            {
                Items = items,
                Total = total,
                Page = safePage,
                PageSize = safePageSize
            });
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Erro ao recuperar logs de auditoria.");
            return StatusCode(500, "Erro interno ao processar logs.");
        }
    }

    private static readonly HashSet<string> AllowedClientAuditActions = new(StringComparer.OrdinalIgnoreCase)
    {
        "ACCESS",
        "VIEW_PATIENT",
        "VIEW_PRONTUARIO",
        "VIEW_REPORT",
        "OPEN_ATTACHMENT",
        "EXPORT_PDF",
        "EXPORT_CSV",
        "PRINT_DOCUMENT",
        "LOGOUT",
        "SYNC_MANUAL"
    };

    /// <summary>
    /// Registra um evento explícito de acesso/auditoria enviado pelo cliente autenticado
    /// (validado contra allowlist para evitar falsificação de trilha - HIGH-11).
    /// </summary>
    [HttpPost("access")]
    public async Task<IActionResult> RegisterAccess([FromBody] RegisterAuditAccessRequest request)
    {
        var userIdClaim = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdClaim) || !Guid.TryParse(userIdClaim, out var userId))
            return Unauthorized();

        var rawAction = string.IsNullOrWhiteSpace(request.Action) ? "ACCESS" : request.Action.Trim().ToUpperInvariant();
        if (!AllowedClientAuditActions.Contains(rawAction))
        {
            return BadRequest(new { message = "Ação de auditoria não permitida." });
        }

        var rawResource = string.IsNullOrWhiteSpace(request.ResourceId) ? "APP" : request.ResourceId.Trim();
        var safeResource = rawResource.Length > 100 ? rawResource[..100] : rawResource;
        var nowUtc = DateTime.UtcNow;
        var eventTimeUtc = nowUtc;
        if (request.OccurredAt.HasValue)
        {
            var candidate = request.OccurredAt.Value.Kind == DateTimeKind.Utc
                ? request.OccurredAt.Value
                : request.OccurredAt.Value.Kind == DateTimeKind.Local
                    ? request.OccurredAt.Value.ToUniversalTime()
                    : DateTime.SpecifyKind(request.OccurredAt.Value, DateTimeKind.Utc);

            // Aceita timestamps offline reais dentro de uma janela segura (até 90 dias atrás e sem futuro > 5 min)
            if (candidate <= nowUtc.AddMinutes(5) && candidate >= nowUtc.AddDays(-90))
            {
                eventTimeUtc = candidate;
            }
        }

        var ua = Request?.Headers.UserAgent.ToString();
        var rawIp = HttpContext?.Connection.RemoteIpAddress?.ToString() ?? "127.0.0.1";
        var safeIp = rawIp.Length > 45 ? rawIp[..45] : rawIp;
        var entry = new LogAuditoria
        {
            UsuarioId = userId,
            Acao = rawAction.Length > 100 ? rawAction[..100] : rawAction,
            Recurso = safeResource,
            IpAddress = safeIp,
            UserAgent = string.IsNullOrWhiteSpace(ua) ? null : (ua.Length > 500 ? ua[..500] : ua),
            DataHora = eventTimeUtc,
            Detalhes = System.Text.Json.JsonSerializer.Serialize(new
            {
                resourceId = safeResource,
                syncedAtUtc = nowUtc
            })
        };

        await _repository.CreateAsync(entry);
        await _repository.SaveChangesAsync();
        if (HttpContext != null) HttpContext.Items["AuditLogged"] = true;
        return StatusCode(201, entry);
    }
}

public record RegisterAuditAccessRequest(string? ResourceId, string? Action, DateTime? OccurredAt = null);
