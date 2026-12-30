using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Common;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.Extensions.Configuration;
using Microsoft.Extensions.Logging;

namespace DentalClinic.Core.Application.Services;

public class AuthService : IAuthService
{
    // Hash BCrypt WorkFactor 12 pré-computado para equalização de tempo quando usuário não existe (HIGH-05)
    private static readonly Lazy<string> DummyPasswordHash = new(
        () => "enh$" + BCrypt.Net.BCrypt.EnhancedHashPassword("DummyTimingParityPassword!@#2026", 12));

    private readonly IUserRepository _userRepository;
    private readonly IUserSessionRepository _sessionRepository;
    private readonly ITokenService _tokenService;
    private readonly IPasswordHasher _passwordHasher;
    private readonly ILogger<AuthService> _logger;
    private readonly IConfiguration? _configuration;

    public AuthService(
        IUserRepository userRepository,
        IUserSessionRepository sessionRepository,
        ITokenService tokenService,
        IPasswordHasher passwordHasher,
        ILogger<AuthService> logger,
        IConfiguration? configuration = null)
    {
        _userRepository = userRepository;
        _sessionRepository = sessionRepository;
        _tokenService = tokenService;
        _passwordHasher = passwordHasher;
        _logger = logger;
        _configuration = configuration;
    }

    private int ResolveRefreshTokenExpirationDays()
    {
        var raw = _configuration?["Jwt:RefreshTokenExpirationDays"];
        if (int.TryParse(raw, out var days) && days > 0)
            return Math.Clamp(days, 1, 90);
        return 7;
    }

    public async Task<Result<TokenDto>> AuthenticateAsync(LoginDto loginDto, string? ipAddress = null)
    {
        var normalizedEmail = (loginDto.Email ?? string.Empty).Trim().ToLowerInvariant();
        _logger.LogInformation(
            "Tentativa de login registrada para: {EmailMasked} ({EmailHash})",
            PiiMasker.MaskEmail(normalizedEmail),
            PiiMasker.EmailFingerprint(normalizedEmail));

        if (string.IsNullOrWhiteSpace(normalizedEmail) || string.IsNullOrEmpty(loginDto.Password))
        {
            _passwordHasher.VerifyPassword(string.IsNullOrEmpty(loginDto.Password) ? "__dummy__" : loginDto.Password, DummyPasswordHash.Value);
            return Result<TokenDto>.Failure("Credenciais inválidas.");
        }

        var user = await _userRepository.GetByEmailAsync(normalizedEmail);

        if (user == null)
        {
            // Verificação dummy em tempo constante para evitar enumeração por timing (HIGH-05)
            _passwordHasher.VerifyPassword(loginDto.Password, DummyPasswordHash.Value);
            _logger.LogWarning("Falha de autenticação: credenciais inválidas.");
            return Result<TokenDto>.Failure("Credenciais inválidas.");
        }

        // Verifica bloqueio/inatividade sem revelar se a senha informada confere (evita password oracle e account state oracle)
        if (!user.IsActive || user.IsLockedOut)
        {
            // Executa verificação dummy/constante para mitigar timing side-channel
            _ = _passwordHasher.VerifyPassword(loginDto.Password, user.PasswordHash);
            if (!user.IsActive)
            {
                _logger.LogWarning("Falha de autenticação para usuário {UserId}: conta inativa.", user.Id);
            }
            else
            {
                var remaining = Math.Max(1, (int)Math.Ceiling((user.BlockedAt!.Value - DateTime.UtcNow).TotalMinutes));
                _logger.LogWarning("Falha de autenticação para usuário {UserId}: conta temporariamente bloqueada ({Remaining} min).", user.Id, remaining);
            }
            return Result<TokenDto>.Failure("Credenciais inválidas.");
        }

        var passwordMatches = _passwordHasher.VerifyPassword(loginDto.Password, user.PasswordHash);
        if (!passwordMatches)
        {
            _logger.LogWarning("Falha de autenticação para usuário {UserId}: senha incorreta.", user.Id);
            user.IncrementFailedLogin();
            await _userRepository.UpdateAsync(user);
            return Result<TokenDto>.Failure("Credenciais inválidas.");
        }

        var refreshToken = _tokenService.GenerateRefreshToken();

        var effectiveIp = string.IsNullOrWhiteSpace(ipAddress) ? "127.0.0.1" : ipAddress.Trim();
        if (effectiveIp.Length > 45) effectiveIp = effectiveIp[..45];

        var refreshDays = ResolveRefreshTokenExpirationDays();
        // UserSession.Create armazena o hash SHA-256 do refreshToken (HIGH-04)
        var session = UserSession.Create(user.Id, refreshToken, refreshDays, effectiveIp);
        await _sessionRepository.AddAsync(session);

        var accessToken = _tokenService.GenerateAccessToken(user, session.Id);

        try
        {
            await _sessionRepository.PruneExpiredSessionsAsync(DateTime.UtcNow);
        }
        catch (Exception ex)
        {
            _logger.LogDebug(ex, "Falha não crítica ao podar sessões expiradas.");
        }

        user.UpdateLoginInfo();
        user.ResetFailedLogin();
        await _userRepository.UpdateAsync(user);

        var userDto = new UserDto(user.Id, user.Name, user.EmailAddress.Value, user.Role.ToString().ToLowerInvariant(), user.IsActive, user.MustChangePassword);
        return Result<TokenDto>.Ok(new TokenDto(accessToken, refreshToken, userDto));
    }

    public async Task<Result<TokenDto>> RefreshTokenAsync(RefreshTokenRequest request)
    {
        if (string.IsNullOrWhiteSpace(request.RefreshToken))
            return Result<TokenDto>.Failure("Sessão inválida.");

        var session = await _sessionRepository.GetByTokenAsync(request.RefreshToken);

        if (session == null)
            return Result<TokenDto>.Failure("Sessão inválida.");

        // Detecção de reuso/replay de refresh token já rotacionado/revogado (HIGH-04)
        if (session.IsRevoked)
        {
            _logger.LogCritical(
                "ALERTA DE SEGURANÇA: Reuso de refresh token revogado detectado para usuário {UserId}. Revogando todas as sessões ativas.",
                session.UserId);
            await _sessionRepository.RevokeAllUserSessionsAsync(session.UserId);
            return Result<TokenDto>.SecurityFailure("Sessão inválida ou reutilizada. Faça login novamente.", session.UserId);
        }

        if (!session.IsActive)
            return Result<TokenDto>.Failure("Sessão expirada.");

        var user = await _userRepository.GetByIdAsync(session.UserId);
        if (user == null || !user.IsActive)
            return Result<TokenDto>.Failure("Usuário inválido.");

        var revoked = await _sessionRepository.TryRevokeAsync(session.Id);
        if (!revoked)
        {
            // Concorrência / possível reuso simultâneo
            _logger.LogWarning("Tentativa concorrente de revogação da sessão {SessionId} para usuário {UserId}.", session.Id, session.UserId);
            return Result<TokenDto>.Failure("Sessão inválida ou já utilizada.");
        }

        var newRefreshToken = _tokenService.GenerateRefreshToken();
        var refreshDays = ResolveRefreshTokenExpirationDays();

        var newSession = UserSession.Create(user.Id, newRefreshToken, refreshDays, session.CreatedByIp);
        await _sessionRepository.AddAsync(newSession);

        var newAccessToken = _tokenService.GenerateAccessToken(user, newSession.Id);

        try
        {
            await _sessionRepository.PruneExpiredSessionsAsync(DateTime.UtcNow);
        }
        catch (Exception ex)
        {
            _logger.LogDebug(ex, "Falha não crítica ao podar sessões expiradas.");
        }

        var userDto = new UserDto(user.Id, user.Name, user.EmailAddress.Value, user.Role.ToString().ToLowerInvariant(), user.IsActive, user.MustChangePassword);
        return Result<TokenDto>.Ok(new TokenDto(newAccessToken, newRefreshToken, userDto));
    }

    public async Task RevokeTokenAsync(string userId)
    {
        if (Guid.TryParse(userId, out var userGuid))
        {
            await _sessionRepository.RevokeAllUserSessionsAsync(userGuid);
        }
    }

    public async Task<Result<TokenDto>> ChangePasswordAsync(
        Guid userId,
        string currentPassword,
        string newPassword,
        string? ipAddress = null)
    {
        if (userId == Guid.Empty)
            return Result<TokenDto>.Failure("Usuário inválido.");

        if (string.IsNullOrEmpty(currentPassword) || string.IsNullOrEmpty(newPassword))
            return Result<TokenDto>.Failure("Informe a senha atual e a nova senha.");

        if (newPassword.Length < 8 || newPassword.Length > 256)
            return Result<TokenDto>.Failure("A nova senha deve ter entre 8 e 256 caracteres.");

        if (string.Equals(currentPassword, newPassword, StringComparison.Ordinal))
            return Result<TokenDto>.Failure("A nova senha deve ser diferente da senha atual.");

        var user = await _userRepository.GetByIdAsync(userId);
        if (user == null || !user.IsActive)
            return Result<TokenDto>.Failure("Usuário inativo ou inexistente.");

        if (!_passwordHasher.VerifyPassword(currentPassword, user.PasswordHash))
            return Result<TokenDto>.Failure("A senha atual está incorreta.");

        var newHash = _passwordHasher.HashPassword(newPassword);
        user.CompletePasswordChange(newHash);
        await _userRepository.UpdateAsync(user);

        // Revoga todas as sessões anteriores antes de emitir uma nova sessão autenticada
        await _sessionRepository.RevokeAllUserSessionsAsync(user.Id);

        var effectiveIp = string.IsNullOrWhiteSpace(ipAddress) ? "127.0.0.1" : ipAddress.Trim();
        if (effectiveIp.Length > 45) effectiveIp = effectiveIp[..45];

        var refreshToken = _tokenService.GenerateRefreshToken();
        var refreshDays = ResolveRefreshTokenExpirationDays();
        var session = UserSession.Create(user.Id, refreshToken, refreshDays, effectiveIp);
        await _sessionRepository.AddAsync(session);

        var accessToken = _tokenService.GenerateAccessToken(user, session.Id);
        var userDto = new UserDto(user.Id, user.Name, user.EmailAddress.Value, user.Role.ToString().ToLowerInvariant(), user.IsActive, user.MustChangePassword);
        return Result<TokenDto>.Ok(new TokenDto(accessToken, refreshToken, userDto));
    }
}
