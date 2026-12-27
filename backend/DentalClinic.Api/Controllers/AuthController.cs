using System.Collections.Concurrent;
using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Api.Hubs;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Services;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller responsável pela autenticação e gestão de tokens.
/// </summary>
[ApiController]
[Route("api/[controller]")]
public class AuthController : ControllerBase
{
    private readonly IAuthService _authService;
    private readonly IUserRepository _userRepository;
    private readonly ILogger<AuthController> _logger;
    private readonly INotificationRepository? _notificationRepository;
    private readonly IHubContext<ClinicHub>? _hubContext;
    private readonly ILogAuditoriaRepository? _auditRepository;

    public AuthController(
        IAuthService authService,
        IUserRepository userRepository,
        ILogger<AuthController> logger,
        INotificationRepository? notificationRepository = null,
        IHubContext<ClinicHub>? hubContext = null,
        ILogAuditoriaRepository? auditRepository = null)
    {
        _authService = authService;
        _userRepository = userRepository;
        _logger = logger;
        _notificationRepository = notificationRepository;
        _hubContext = hubContext;
        _auditRepository = auditRepository;
    }

    /// <summary>
    /// Retorna os dados do usuário autenticado pela sessão atual.
    /// </summary>
    [Authorize]
    [HttpGet("me")]
    [ProducesResponseType(typeof(UserDto), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<IActionResult> Me()
    {
        var userIdClaim = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdClaim) || !Guid.TryParse(userIdClaim, out var userId))
        {
            return Unauthorized();
        }

        var user = await _userRepository.GetByIdAsync(userId);
        if (user == null || !user.IsActive)
        {
            return Unauthorized();
        }

        var userDto = new UserDto(
            user.Id,
            user.Name,
            user.EmailAddress.Value,
            user.Role.ToString().ToLowerInvariant(),
            user.IsActive);

        return Ok(userDto);
    }

    private const int MaxRateLimitEntries = 4096;
    private static readonly ConcurrentDictionary<string, (DateTime StartedAt, int ThrottledHits)> ForgotPasswordEmailCooldown = new();
    private static readonly ConcurrentDictionary<string, (int Count, DateTime WindowStart)> ForgotPasswordIpRate = new();
    private static readonly ConcurrentDictionary<string, (int Count, DateTime WindowStart)> LoginIpRate = new();
    private static readonly ConcurrentDictionary<string, (int Count, DateTime WindowStart)> LoginAccountRate = new();
    private static readonly ConcurrentDictionary<string, (int Count, DateTime WindowStart)> RefreshIpRate = new();
    private static readonly TimeSpan ForgotEmailCooldownWindow = TimeSpan.FromMinutes(5);
    private static readonly TimeSpan ForgotIpWindow = TimeSpan.FromMinutes(10);
    private static readonly TimeSpan LoginRateWindow = TimeSpan.FromMinutes(5);
    private static readonly TimeSpan RefreshRateWindow = TimeSpan.FromMinutes(5);
    private const int ForgotIpMaxPerWindow = 5;
    private const int LoginIpMaxPerWindow = 30;
    private const int LoginAccountMaxPerWindow = 10;
    private const int RefreshIpMaxPerWindow = 30;

    /// <summary>
    /// Usa exclusivamente RemoteIpAddress já processado pelo ForwardedHeadersMiddleware confiável (HIGH-06).
    /// Nunca lê X-Forwarded-For diretamente de proxies não autorizados.
    /// </summary>
    private string? ResolveClientIp()
    {
        var ip = HttpContext?.Connection?.RemoteIpAddress?.ToString();
        if (string.IsNullOrWhiteSpace(ip)) return null;
        return ip.Length > 45 ? ip[..45] : ip;
    }

    private static string BuildLoginAccountKey(string clientIp, string normalizedEmail) =>
        $"{(string.IsNullOrWhiteSpace(clientIp) ? "unknown" : clientIp)}|{normalizedEmail}";

    private static void PruneWindowedDict(ConcurrentDictionary<string, (int Count, DateTime WindowStart)> dict, TimeSpan window, DateTime now)
    {
        if (dict.Count <= MaxRateLimitEntries) return;
        foreach (var kv in dict)
        {
            if (now - kv.Value.WindowStart > window)
                dict.TryRemove(kv.Key, out _);
        }
        // Evicção rígida caso ainda acima do teto (previne OOM sob flood de IPs forjados - HIGH-06)
        if (dict.Count > MaxRateLimitEntries)
        {
            var excess = dict.Count - (MaxRateLimitEntries / 2);
            foreach (var key in dict.OrderBy(k => k.Value.WindowStart).Take(excess).Select(k => k.Key).ToList())
            {
                dict.TryRemove(key, out _);
            }
        }
    }

    private static void PruneCooldownDict(ConcurrentDictionary<string, (DateTime StartedAt, int ThrottledHits)> dict, TimeSpan window, DateTime now)
    {
        if (dict.Count <= MaxRateLimitEntries) return;
        foreach (var kv in dict)
        {
            if (now - kv.Value.StartedAt > window)
                dict.TryRemove(kv.Key, out _);
        }
        if (dict.Count > MaxRateLimitEntries)
        {
            var excess = dict.Count - (MaxRateLimitEntries / 2);
            foreach (var key in dict.OrderBy(k => k.Value.StartedAt).Take(excess).Select(k => k.Key).ToList())
            {
                dict.TryRemove(key, out _);
            }
        }
    }

    private static (bool Allowed, bool FirstThrottleHit) TryConsumeLoginQuota(string normalizedEmail, string clientIp)
    {
        var now = DateTime.UtcNow;
        PruneWindowedDict(LoginIpRate, LoginRateWindow, now);
        PruneWindowedDict(LoginAccountRate, LoginRateWindow, now);

        if (!string.IsNullOrWhiteSpace(clientIp))
        {
            var ipState = LoginIpRate.AddOrUpdate(
                clientIp,
                _ => (1, now),
                (_, existing) => now - existing.WindowStart > LoginRateWindow
                    ? (1, now)
                    : (existing.Count + 1, existing.WindowStart));
            if (ipState.Count > LoginIpMaxPerWindow)
                return (false, ipState.Count == LoginIpMaxPerWindow + 1);
        }

        if (!string.IsNullOrWhiteSpace(normalizedEmail))
        {
            var accountKey = BuildLoginAccountKey(clientIp, normalizedEmail);
            var acctState = LoginAccountRate.AddOrUpdate(
                accountKey,
                _ => (1, now),
                (_, existing) => now - existing.WindowStart > LoginRateWindow
                    ? (1, now)
                    : (existing.Count + 1, existing.WindowStart));
            if (acctState.Count > LoginAccountMaxPerWindow)
                return (false, acctState.Count == LoginAccountMaxPerWindow + 1);
        }

        return (true, false);
    }

    private static bool TryConsumeRefreshQuota(string clientIp)
    {
        var now = DateTime.UtcNow;
        PruneWindowedDict(RefreshIpRate, RefreshRateWindow, now);
        var key = string.IsNullOrWhiteSpace(clientIp) ? "unknown" : clientIp;
        var state = RefreshIpRate.AddOrUpdate(
            key,
            _ => (1, now),
            (_, existing) => now - existing.WindowStart > RefreshRateWindow
                ? (1, now)
                : (existing.Count + 1, existing.WindowStart));
        return state.Count <= RefreshIpMaxPerWindow;
    }

    private static (bool Allowed, bool FirstThrottleHit) TryConsumeForgotPasswordQuota(string normalizedEmail, string clientIp)
    {
        var now = DateTime.UtcNow;
        PruneCooldownDict(ForgotPasswordEmailCooldown, ForgotEmailCooldownWindow, now);
        PruneWindowedDict(ForgotPasswordIpRate, ForgotIpWindow, now);

        if (!string.IsNullOrWhiteSpace(clientIp))
        {
            var ipState = ForgotPasswordIpRate.AddOrUpdate(
                clientIp,
                _ => (1, now),
                (_, existing) => now - existing.WindowStart > ForgotIpWindow
                    ? (1, now)
                    : (existing.Count + 1, existing.WindowStart));
            if (ipState.Count > ForgotIpMaxPerWindow)
                return (false, ipState.Count == ForgotIpMaxPerWindow + 1);
        }

        var emailState = ForgotPasswordEmailCooldown.AddOrUpdate(
            normalizedEmail,
            _ => (now, 0),
            (_, existing) => now - existing.StartedAt < ForgotEmailCooldownWindow
                ? (existing.StartedAt, existing.ThrottledHits + 1)
                : (now, 0));

        if (emailState.ThrottledHits == 0)
            return (true, false);

        return (false, emailState.ThrottledHits == 1);
    }

    private async Task TryWriteAuthAuditAsync(Guid? userId, string action, string detailsJson)
    {
        if (_auditRepository == null) return;
        try
        {
            var ua = HttpContext?.Request?.Headers.UserAgent.ToString();
            var ip = ResolveClientIp() ?? "127.0.0.1";
            await _auditRepository.CreateAsync(new LogAuditoria
            {
                UsuarioId = userId,
                Acao = action,
                Recurso = "Auth",
                IpAddress = ip.Length > 45 ? ip[..45] : ip,
                UserAgent = string.IsNullOrWhiteSpace(ua) ? null : (ua.Length > 500 ? ua[..500] : ua),
                DataHora = DateTime.UtcNow,
                Detalhes = detailsJson
            });
            await _auditRepository.SaveChangesAsync();
            if (HttpContext != null) HttpContext.Items["AuditLogged"] = true;
        }
        catch (Exception ex)
        {
            _logger.LogDebug(ex, "Falha não crítica ao gravar log de auditoria de autenticação.");
        }
    }

    /// <summary>
    /// Realiza o login do usuário.
    /// </summary>
    [HttpPost("login")]
    [AllowAnonymous]
    [ProducesResponseType(typeof(TokenDto), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    [ProducesResponseType(StatusCodes.Status429TooManyRequests)]
    public async Task<IActionResult> Login([FromBody] LoginDto loginDto)
    {
        var rawEmail = (loginDto.Email ?? string.Empty).Trim();
        if (rawEmail.Length > 254 || (loginDto.Password != null && loginDto.Password.Length > 256))
        {
            return Unauthorized(new { message = "Credenciais inválidas." });
        }
        var normalizedEmail = rawEmail.ToLowerInvariant();
        var clientIp = ResolveClientIp() ?? string.Empty;

        var (loginAllowed, firstLoginThrottle) = TryConsumeLoginQuota(normalizedEmail, clientIp);
        if (!loginAllowed)
        {
            _logger.LogWarning("Login throttled para {Email} (IP: {Ip}).", normalizedEmail, clientIp);
            if (firstLoginThrottle)
            {
                await TryWriteAuthAuditAsync(null, "LOGIN_THROTTLED", JsonSerializer.Serialize(new { email = normalizedEmail }));
            }
            return StatusCode(StatusCodes.Status429TooManyRequests, new { message = "Muitas tentativas de login. Aguarde alguns minutos e tente novamente." });
        }

        _logger.LogInformation("Tentativa de login para: {Email}", normalizedEmail);

        var result = await _authService.AuthenticateAsync(loginDto, clientIp);

        if (!result.Success)
        {
            await TryWriteAuthAuditAsync(null, "LOGIN_FAILED", JsonSerializer.Serialize(new { email = normalizedEmail }));
            return Unauthorized(new { message = result.Message });
        }

        if (!string.IsNullOrWhiteSpace(normalizedEmail))
        {
            LoginAccountRate.TryRemove(BuildLoginAccountKey(clientIp, normalizedEmail), out _);
        }

        await TryWriteAuthAuditAsync(result.Data?.User?.Id, "LOGIN_SUCCESS", JsonSerializer.Serialize(new { email = normalizedEmail }));
        return Ok(result.Data);
    }

    /// <summary>
    /// Renova o access token utilizando um refresh token.
    /// </summary>
    [HttpPost("refresh")]
    [AllowAnonymous]
    public async Task<IActionResult> Refresh([FromBody] RefreshTokenRequest request)
    {
        var clientIp = ResolveClientIp() ?? string.Empty;
        if (!TryConsumeRefreshQuota(clientIp))
        {
            _logger.LogWarning("Refresh throttled (IP: {Ip}).", clientIp);
            return StatusCode(StatusCodes.Status429TooManyRequests, new { message = "Muitas tentativas de renovação de sessão. Aguarde alguns minutos." });
        }

        var result = await _authService.RefreshTokenAsync(request);

        if (!result.Success)
        {
            // Derruba conexões SignalR somente quando AuthService confirmou replay real de token revogado,
            // evitando desconectar usuário legítimo em corrida benigna de refresh paralelo.
            if (result.SecurityRevokedUserId.HasValue)
            {
                await ClinicHub.RevokeUserConnectionsAsync(_hubContext, result.SecurityRevokedUserId.Value);
            }
            await TryWriteAuthAuditAsync(
                result.SecurityRevokedUserId,
                result.SecurityRevokedUserId.HasValue ? "REFRESH_REPLAY_DETECTED" : "REFRESH_FAILED",
                JsonSerializer.Serialize(new { reason = result.Message }));
            return Unauthorized(new { message = result.Message });
        }

        return Ok(result.Data);
    }

    /// <summary>
    /// Encerra a sessão do usuário.
    /// </summary>
    [Authorize]
    [HttpPost("logout")]
    public async Task<IActionResult> Logout()
    {
        var userId = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (userId != null)
        {
            await _authService.RevokeTokenAsync(userId);
            if (Guid.TryParse(userId, out var parsedId))
            {
                await ClinicHub.RevokeUserConnectionsAsync(_hubContext, parsedId);
                await TryWriteAuthAuditAsync(parsedId, "LOGOUT", JsonSerializer.Serialize(new { userId = parsedId }));
            }
        }
        return NoContent();
    }

    /// <summary>
    /// Registra uma solicitação de recuperação de senha sem expor se o e-mail existe na base
    /// e notifica Administradores e Coordenadores ativos no sistema (com controle de taxa).
    /// </summary>
    [HttpPost("forgot-password")]
    [AllowAnonymous]
    public async Task<IActionResult> ForgotPassword([FromBody] ForgotPasswordRequest request)
    {
        var rawEmail = request?.Email?.Trim() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(rawEmail) || rawEmail.Length > 254 || !rawEmail.Contains('@'))
        {
            return BadRequest(new { message = "Informe um e-mail institucional válido." });
        }

        var normalizedEmail = rawEmail.ToLowerInvariant();
        var clientIp = ResolveClientIp() ?? string.Empty;
        var (allowed, firstForgotThrottle) = TryConsumeForgotPasswordQuota(normalizedEmail, clientIp);

        if (allowed)
        {
            var user = await _userRepository.GetByEmailAsync(normalizedEmail);
            _logger.LogInformation(
                "Solicitação de recuperação de senha registrada para {Email} (usuário encontrado: {Found}).",
                normalizedEmail,
                user != null);

            await TryWriteAuthAuditAsync(
                user?.Id,
                "FORGOT_PASSWORD_REQUESTED",
                JsonSerializer.Serialize(new { email = normalizedEmail, userFound = user != null }));

            if (_notificationRepository != null)
            {
                try
                {
                    // Consulta destinatários em ambos os casos para reduzir discrepância de latência (timing oracle)
                    var admins = await _userRepository.GetAllAsync(UserRole.Admin);
                    var coordinators = await _userRepository.GetAllAsync(UserRole.Coordinator);
                    if (user != null)
                    {
                        var recipients = admins
                            .Concat(coordinators)
                            .Where(u => u.IsActive && u.Id != user.Id)
                            .GroupBy(u => u.Id)
                            .Select(g => g.First());

                        foreach (var recipient in recipients)
                        {
                            var notification = Notification.Create(
                                recipient.Id,
                                "Solicitação de Redefinição de Senha",
                                $"O usuário {user.Name} ({user.EmailAddress.Value}) solicitou redefinição de senha.",
                                NotificationType.SystemAlert,
                                user.Id.ToString());
                            await _notificationRepository.AddAsync(notification);
                            if (_hubContext != null)
                            {
                                await _hubContext.Clients
                                    .Group(ClinicHub.UserGroup(recipient.Id))
                                    .SendAsync("ReceiveNotification", notification);
                            }
                        }
                    }
                }
                catch (Exception ex)
                {
                    _logger.LogWarning(ex, "Falha ao notificar administradores sobre solicitação de recuperação de senha.");
                }
            }
        }
        else
        {
            _logger.LogWarning("Solicitação de recuperação de senha throttled para {Email} (IP: {Ip}).", normalizedEmail, clientIp);
            if (firstForgotThrottle)
            {
                await TryWriteAuthAuditAsync(null, "FORGOT_PASSWORD_THROTTLED", JsonSerializer.Serialize(new { email = normalizedEmail }));
            }
        }

        return Ok(new
        {
            message = "Se o e-mail estiver cadastrado, a solicitação de redefinição de senha foi registrada e enviada à coordenação/administrador."
        });
    }
}

public record ForgotPasswordRequest(string Email);
