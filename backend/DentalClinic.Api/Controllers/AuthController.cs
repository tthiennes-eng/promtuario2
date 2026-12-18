using System.Security.Claims;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Services;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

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

    public AuthController(
        IAuthService authService,
        IUserRepository userRepository,
        ILogger<AuthController> logger,
        INotificationRepository? notificationRepository = null)
    {
        _authService = authService;
        _userRepository = userRepository;
        _logger = logger;
        _notificationRepository = notificationRepository;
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
            user.Role.ToString().ToLower(),
            user.IsActive);

        return Ok(userDto);
    }

    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, DateTime> ForgotPasswordEmailCooldown = new();
    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, (int Count, DateTime WindowStart)> ForgotPasswordIpRate = new();
    private static readonly TimeSpan ForgotEmailCooldownWindow = TimeSpan.FromMinutes(5);
    private static readonly TimeSpan ForgotIpWindow = TimeSpan.FromMinutes(10);
    private const int ForgotIpMaxPerWindow = 5;

    private static bool IsTrustedProxyIp(System.Net.IPAddress? ip)
    {
        if (ip == null) return false;
        if (System.Net.IPAddress.IsLoopback(ip)) return true;
        if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
        var bytes = ip.GetAddressBytes();
        if (bytes.Length == 4)
        {
            // RFC1918 private ranges: 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16
            return bytes[0] == 10 ||
                   (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31) ||
                   (bytes[0] == 192 && bytes[1] == 168);
        }
        return ip.IsIPv6LinkLocal || ip.IsIPv6SiteLocal;
    }

    private string? ResolveClientIp()
    {
        var remoteIp = HttpContext?.Connection?.RemoteIpAddress;
        if (IsTrustedProxyIp(remoteIp))
        {
            var forwarded = HttpContext?.Request?.Headers["X-Forwarded-For"].FirstOrDefault();
            if (!string.IsNullOrWhiteSpace(forwarded))
            {
                var first = forwarded.Split(',')[0].Trim();
                if (System.Net.IPAddress.TryParse(first, out var parsed))
                {
                    return parsed.ToString();
                }
            }
        }
        return remoteIp?.ToString();
    }

    private static bool TryConsumeForgotPasswordQuota(string normalizedEmail, string clientIp)
    {
        var now = DateTime.UtcNow;

        if (ForgotPasswordEmailCooldown.Count > 2000)
        {
            foreach (var kv in ForgotPasswordEmailCooldown)
            {
                if (now - kv.Value > ForgotEmailCooldownWindow)
                    ForgotPasswordEmailCooldown.TryRemove(kv.Key, out _);
            }
        }
        if (ForgotPasswordIpRate.Count > 2000)
        {
            foreach (var kv in ForgotPasswordIpRate)
            {
                if (now - kv.Value.WindowStart > ForgotIpWindow)
                    ForgotPasswordIpRate.TryRemove(kv.Key, out _);
            }
        }

        if (!string.IsNullOrWhiteSpace(clientIp))
        {
            var ipState = ForgotPasswordIpRate.AddOrUpdate(
                clientIp,
                _ => (1, now),
                (_, existing) => now - existing.WindowStart > ForgotIpWindow
                    ? (1, now)
                    : (existing.Count + 1, existing.WindowStart));
            if (ipState.Count > ForgotIpMaxPerWindow)
                return false;
        }

        if (ForgotPasswordEmailCooldown.TryGetValue(normalizedEmail, out var lastSent) &&
            now - lastSent < ForgotEmailCooldownWindow)
        {
            return false;
        }

        ForgotPasswordEmailCooldown[normalizedEmail] = now;
        return true;
    }

    /// <summary>
    /// Realiza o login do usuário.
    /// </summary>
    [HttpPost("login")]
    [AllowAnonymous]
    [ProducesResponseType(typeof(TokenDto), StatusCodes.Status200OK)]
    [ProducesResponseType(StatusCodes.Status401Unauthorized)]
    public async Task<IActionResult> Login([FromBody] LoginDto loginDto)
    {
        _logger.LogInformation("Tentativa de login para: {Email}", loginDto.Email);

        var result = await _authService.AuthenticateAsync(loginDto, ResolveClientIp());

        if (!result.Success)
        {
            return Unauthorized(new { message = result.Message });
        }

        return Ok(result.Data);
    }

    /// <summary>
    /// Renova o access token utilizando um refresh token.
    /// </summary>
    [HttpPost("refresh")]
    [AllowAnonymous]
    public async Task<IActionResult> Refresh([FromBody] RefreshTokenRequest request)
    {
        var result = await _authService.RefreshTokenAsync(request);

        if (!result.Success)
        {
            return BadRequest(new { message = result.Message });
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
        if (string.IsNullOrWhiteSpace(request.Email) || !request.Email.Contains('@'))
        {
            return BadRequest(new { message = "Informe um e-mail institucional válido." });
        }

        var normalizedEmail = request.Email.Trim().ToLowerInvariant();
        var clientIp = ResolveClientIp() ?? string.Empty;
        var allowed = TryConsumeForgotPasswordQuota(normalizedEmail, clientIp);

        if (allowed)
        {
            var user = await _userRepository.GetByEmailAsync(normalizedEmail);
            _logger.LogInformation(
                "Solicitação de recuperação de senha registrada para {Email} (usuário encontrado: {Found}).",
                normalizedEmail,
                user != null);

            if (user != null && _notificationRepository != null)
            {
                try
                {
                    var admins = await _userRepository.GetAllAsync(UserRole.Admin);
                    var coordinators = await _userRepository.GetAllAsync(UserRole.Coordinator);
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
        }

        return Ok(new
        {
            message = "Se o e-mail estiver cadastrado, a solicitação de redefinição de senha foi registrada e enviada à coordenação/administrador."
        });
    }
}

public record ForgotPasswordRequest(string Email);
