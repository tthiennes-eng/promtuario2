using System.Collections.Concurrent;
using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Api.Hubs;
using DentalClinic.Api.Infrastructure;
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
    private readonly DentalClinic.Api.Infrastructure.IRateLimitStore _rateLimitStore;
    private static readonly DentalClinic.Api.Infrastructure.InMemoryRateLimitStore DefaultInMemoryRateLimitStore = new();

    public AuthController(
        IAuthService authService,
        IUserRepository userRepository,
        ILogger<AuthController> logger,
        INotificationRepository? notificationRepository = null,
        IHubContext<ClinicHub>? hubContext = null,
        ILogAuditoriaRepository? auditRepository = null,
        DentalClinic.Api.Infrastructure.IRateLimitStore? rateLimitStore = null)
    {
        _authService = authService;
        _userRepository = userRepository;
        _logger = logger;
        _notificationRepository = notificationRepository;
        _hubContext = hubContext;
        _auditRepository = auditRepository;
        _rateLimitStore = rateLimitStore ?? DefaultInMemoryRateLimitStore;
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
            user.IsActive,
            user.MustChangePassword);

        return Ok(userDto);
    }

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
        $"login:acct:{(string.IsNullOrWhiteSpace(clientIp) ? "unknown" : clientIp)}|{DentalClinic.Core.Common.PiiMasker.EmailFingerprint(normalizedEmail)}";

    private async Task<(bool Allowed, bool FirstThrottleHit)> TryConsumeLoginQuotaAsync(string normalizedEmail, string clientIp)
    {
        if (!string.IsNullOrWhiteSpace(clientIp))
        {
            var ipDecision = await _rateLimitStore.IncrementWindowAsync($"login:ip:{clientIp}", LoginIpMaxPerWindow, LoginRateWindow);
            if (!ipDecision.Allowed)
                return (false, ipDecision.FirstThrottleHit);
        }

        if (!string.IsNullOrWhiteSpace(normalizedEmail))
        {
            var acctDecision = await _rateLimitStore.IncrementWindowAsync(BuildLoginAccountKey(clientIp, normalizedEmail), LoginAccountMaxPerWindow, LoginRateWindow);
            if (!acctDecision.Allowed)
                return (false, acctDecision.FirstThrottleHit);
        }

        return (true, false);
    }

    private async Task<bool> TryConsumeRefreshQuotaAsync(string clientIp)
    {
        var key = $"refresh:ip:{(string.IsNullOrWhiteSpace(clientIp) ? "unknown" : clientIp)}";
        var decision = await _rateLimitStore.IncrementWindowAsync(key, RefreshIpMaxPerWindow, RefreshRateWindow);
        return decision.Allowed;
    }

    private async Task<(bool Allowed, bool FirstThrottleHit)> TryConsumeForgotPasswordQuotaAsync(string normalizedEmail, string clientIp)
    {
        if (!string.IsNullOrWhiteSpace(clientIp))
        {
            var ipDecision = await _rateLimitStore.IncrementWindowAsync($"forgot:ip:{clientIp}", ForgotIpMaxPerWindow, ForgotIpWindow);
            if (!ipDecision.Allowed)
                return (false, ipDecision.FirstThrottleHit);
        }

        var emailDecision = await _rateLimitStore.TryConsumeCooldownAsync(
            $"forgot:email:{DentalClinic.Core.Common.PiiMasker.EmailFingerprint(normalizedEmail)}",
            ForgotEmailCooldownWindow);
        return (emailDecision.Allowed, emailDecision.FirstThrottleHit);
    }

    private async Task TryWriteAuthAuditAsync(Guid? userId, string action, string detailsJson)
    {
        var auditPersistence = HttpContext?.RequestServices?.GetService<IAuditPersistenceService>();
        if (auditPersistence == null && _auditRepository == null) return;
        try
        {
            var ua = HttpContext?.Request?.Headers.UserAgent.ToString();
            var ip = ResolveClientIp() ?? "127.0.0.1";
            var entry = new LogAuditoria
            {
                Id = Guid.NewGuid(),
                UsuarioId = userId,
                Acao = action,
                Recurso = "Auth",
                IpAddress = ip.Length > 45 ? ip[..45] : ip,
                UserAgent = string.IsNullOrWhiteSpace(ua) ? null : (ua.Length > 500 ? ua[..500] : ua),
                DataHora = DateTime.UtcNow,
                Detalhes = detailsJson
            };

            if (auditPersistence != null)
            {
                await auditPersistence.PersistAsync(entry, CancellationToken.None);
            }
            else
            {
                await _auditRepository!.CreateAsync(entry);
                await _auditRepository.SaveChangesAsync();
            }
            if (HttpContext != null) HttpContext.Items["AuditLogged"] = true;
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Falha ao gravar log de auditoria de autenticação ({Action}).", action);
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

        var maskedEmail = DentalClinic.Core.Common.PiiMasker.MaskEmail(normalizedEmail);
        var emailHash = DentalClinic.Core.Common.PiiMasker.EmailFingerprint(normalizedEmail);
        var (loginAllowed, firstLoginThrottle) = await TryConsumeLoginQuotaAsync(normalizedEmail, clientIp);
        if (!loginAllowed)
        {
            _logger.LogWarning("Login throttled para {EmailMasked} ({EmailHash}, IP: {Ip}).", maskedEmail, emailHash, clientIp);
            if (firstLoginThrottle)
            {
                await TryWriteAuthAuditAsync(null, "LOGIN_THROTTLED", JsonSerializer.Serialize(new { emailMasked = maskedEmail, emailHash }));
            }
            return StatusCode(StatusCodes.Status429TooManyRequests, new { message = "Muitas tentativas de login. Aguarde alguns minutos e tente novamente." });
        }

        _logger.LogInformation("Tentativa de login para: {EmailMasked} ({EmailHash})", maskedEmail, emailHash);

        var result = await _authService.AuthenticateAsync(loginDto, clientIp);

        if (!result.Success)
        {
            await TryWriteAuthAuditAsync(null, "LOGIN_FAILED", JsonSerializer.Serialize(new { emailMasked = maskedEmail, emailHash }));
            return Unauthorized(new { message = result.Message });
        }

        if (!string.IsNullOrWhiteSpace(normalizedEmail))
        {
            await _rateLimitStore.ResetAsync(BuildLoginAccountKey(clientIp, normalizedEmail));
        }

        await TryWriteAuthAuditAsync(result.Data?.User?.Id, "LOGIN_SUCCESS", JsonSerializer.Serialize(new { emailMasked = maskedEmail, emailHash }));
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
        if (!await TryConsumeRefreshQuotaAsync(clientIp))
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

    private static readonly TimeSpan ChangePasswordRateWindow = TimeSpan.FromMinutes(15);
    private const int ChangePasswordMaxPerWindow = 10;

    /// <summary>
    /// Permite ao usuário autenticado alterar a própria senha, revogando todas as sessões antigas
    /// e retornando novos tokens de sessão ativa (com controle de taxa por usuário).
    /// </summary>
    [Authorize]
    [HttpPost("change-password")]
    [ProducesResponseType(typeof(TokenDto), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status400BadRequest)]
    [ProducesResponseType(StatusCodes.Status429TooManyRequests)]
    public async Task<IActionResult> ChangePassword([FromBody] ChangePasswordRequest request)
    {
        var userIdClaim = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdClaim) || !Guid.TryParse(userIdClaim, out var userId))
            return Unauthorized();

        var rateKey = $"changepw:user:{userId:D}";
        var quota = await _rateLimitStore.IncrementWindowAsync(rateKey, ChangePasswordMaxPerWindow, ChangePasswordRateWindow);
        if (!quota.Allowed)
        {
            if (quota.FirstThrottleHit)
            {
                await TryWriteAuthAuditAsync(userId, "PASSWORD_CHANGE_THROTTLED", JsonSerializer.Serialize(new { userId }));
            }
            return StatusCode(
                StatusCodes.Status429TooManyRequests,
                new { message = "Muitas tentativas de alteração de senha. Aguarde alguns minutos e tente novamente." });
        }

        var clientIp = ResolveClientIp();
        var result = await _authService.ChangePasswordAsync(
            userId,
            request?.CurrentPassword ?? string.Empty,
            request?.NewPassword ?? string.Empty,
            clientIp);

        if (!result.Success)
        {
            await TryWriteAuthAuditAsync(userId, "PASSWORD_CHANGE_FAILED", JsonSerializer.Serialize(new { reason = result.Message }));
            return BadRequest(new { message = result.Message });
        }

        await _rateLimitStore.ResetAsync(rateKey);
        await ClinicHub.RevokeUserConnectionsAsync(_hubContext, userId);
        await TryWriteAuthAuditAsync(userId, "PASSWORD_CHANGED", JsonSerializer.Serialize(new { userId }));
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
    /// e notifica exclusivamente Administradores ativos no sistema (com controle de taxa).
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
        var maskedEmail = DentalClinic.Core.Common.PiiMasker.MaskEmail(normalizedEmail);
        var emailHash = DentalClinic.Core.Common.PiiMasker.EmailFingerprint(normalizedEmail);
        var clientIp = ResolveClientIp() ?? string.Empty;
        var (allowed, firstForgotThrottle) = await TryConsumeForgotPasswordQuotaAsync(normalizedEmail, clientIp);

        if (allowed)
        {
            var user = await _userRepository.GetByEmailAsync(normalizedEmail);
            _logger.LogInformation(
                "Solicitação de recuperação de senha registrada para {EmailMasked} ({EmailHash}, usuário encontrado: {Found}).",
                maskedEmail,
                emailHash,
                user != null);

            await TryWriteAuthAuditAsync(
                user?.Id,
                "FORGOT_PASSWORD_REQUESTED",
                JsonSerializer.Serialize(new { emailMasked = maskedEmail, emailHash, userFound = user != null }));

            if (_notificationRepository != null)
            {
                try
                {
                    // Consulta administradores em ambos os casos para reduzir discrepância de latência (timing oracle).
                    // Somente usuários com perfil Administrador devem receber notificações de troca/redefinição de senha.
                    var admins = await _userRepository.GetAllAsync(UserRole.Admin);
                    if (user != null)
                    {
                        var recipients = admins
                            .Where(u => u.IsActive && u.Id != user.Id && (u.Roles.Contains(UserRole.Admin) || u.Role == UserRole.Admin))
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
                            await ClinicHub.SendToGroupAsync(
                                _hubContext,
                                ClinicHub.UserGroup(recipient.Id),
                                "ReceiveNotification",
                                notification);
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
            _logger.LogWarning("Solicitação de recuperação de senha throttled para {EmailMasked} ({EmailHash}, IP: {Ip}).", maskedEmail, emailHash, clientIp);
            if (firstForgotThrottle)
            {
                await TryWriteAuthAuditAsync(null, "FORGOT_PASSWORD_THROTTLED", JsonSerializer.Serialize(new { emailMasked = maskedEmail, emailHash }));
            }
        }

        return Ok(new
        {
            message = "Se o e-mail estiver cadastrado, a solicitação de redefinição de senha foi registrada e enviada ao administrador."
        });
    }
}

public record ForgotPasswordRequest(string Email);
