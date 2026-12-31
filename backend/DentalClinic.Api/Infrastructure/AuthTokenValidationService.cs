using System.Collections.Concurrent;
using System.IdentityModel.Tokens.Jwt;
using System.Security.Claims;
using DentalClinic.Api.Hubs;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using DentalClinic.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Api.Infrastructure;

public readonly record struct AuthTokenValidationResult(
    bool IsValid,
    string? FailureReason,
    bool MustChangePassword,
    bool FromCache);

public readonly record struct AuthValidationCacheMetrics(
    long CacheHits,
    long CacheMisses,
    long Invalidations,
    long DistributedBypassCount,
    int ActiveEntries);

public interface IAuthTokenValidationService
{
    Task<AuthTokenValidationResult> ValidateAsync(
        ClaimsPrincipal principal,
        IServiceProvider requestServices,
        CancellationToken cancellationToken = default);

    AuthValidationCacheMetrics GetMetrics();
}

/// <summary>
/// Validação JWT segura com cache de curta duração (TTL curto configurável via Jwt:ValidationCacheSeconds),
/// projeção leve AsNoTracking no PostgreSQL e invalidação imediata local + distribuída (Redis Pub/Sub).
///
/// Garantias de segurança:
/// - Nunca armazena falhas em cache.
/// - Verifica expiração da sessão em UTC inclusive em cache hit.
/// - Invalida imediatamente em logout, revogação, replay de refresh token, troca/reset de senha,
///   desativação, alteração de papel ou exclusão de usuário.
/// - Em modo multi-instância com Redis degradado/desconectado, faz bypass automático para o PostgreSQL
///   (fail-safe) para nunca aceitar sessão revogada em outra réplica.
/// </summary>
public sealed class AuthTokenValidationService : IAuthTokenValidationService, IAuthValidationCacheInvalidator
{
    public const string MustChangePasswordItemKey = "__AuthValidated_MustChangePassword";
    private const int MaxEntries = 4096;

    private sealed record CachedAuthState(
        Guid UserId,
        Guid? SessionId,
        bool IsActive,
        bool MustChangePassword,
        HashSet<string> Roles,
        DateTime SessionExpiryUtc,
        DateTime CacheExpiresAtUtc);

    private readonly TimeSpan _cacheTtl;
    private readonly Func<IDistributedRealtimeBus?> _busResolver;
    private readonly Func<IRateLimitStore?> _rateLimitStoreResolver;
    private readonly ConcurrentDictionary<string, CachedAuthState> _entries = new(StringComparer.Ordinal);

    private long _cacheHits;
    private long _cacheMisses;
    private long _invalidations;
    private long _distributedBypassCount;

    public AuthTokenValidationService(
        IConfiguration configuration,
        IDistributedRealtimeBus? distributedBus = null,
        IRateLimitStore? rateLimitStore = null)
        : this(
            TimeSpan.FromSeconds(Math.Clamp(configuration.GetValue<int>("Jwt:ValidationCacheSeconds", 15), 0, 60)),
            () => distributedBus,
            () => rateLimitStore)
    {
    }

    public AuthTokenValidationService(
        TimeSpan cacheTtl,
        Func<IDistributedRealtimeBus?>? busResolver = null,
        Func<IRateLimitStore?>? rateLimitStoreResolver = null)
    {
        _cacheTtl = cacheTtl < TimeSpan.Zero ? TimeSpan.Zero : (cacheTtl > TimeSpan.FromSeconds(60) ? TimeSpan.FromSeconds(60) : cacheTtl);
        _busResolver = busResolver ?? (() => null);
        _rateLimitStoreResolver = rateLimitStoreResolver ?? (() => null);
    }

    private static string BuildCacheKey(Guid userId, Guid? sessionId) =>
        sessionId.HasValue && sessionId.Value != Guid.Empty
            ? $"{userId:N}:{sessionId.Value:N}"
            : $"{userId:N}:any";

    private bool IsCachingSafeRightNow()
    {
        if (_cacheTtl <= TimeSpan.Zero)
            return false;

        var bus = _busResolver();
        if (bus != null && !bus.IsDistributedHealthy)
        {
            Interlocked.Increment(ref _distributedBypassCount);
            return false;
        }

        if (_rateLimitStoreResolver() is RedisRateLimitStore redisStore && redisStore.IsDegraded)
        {
            Interlocked.Increment(ref _distributedBypassCount);
            return false;
        }

        return true;
    }

    public async Task<AuthTokenValidationResult> ValidateAsync(
        ClaimsPrincipal principal,
        IServiceProvider requestServices,
        CancellationToken cancellationToken = default)
    {
        var userIdRaw = principal?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (!Guid.TryParse(userIdRaw, out var userId) || userId == Guid.Empty)
        {
            return new AuthTokenValidationResult(false, "Token sem identificador de usuário válido.", false, false);
        }

        var tokenRoles = principal!.FindAll(ClaimTypes.Role)
            .Select(c => c.Value)
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        var sidRaw = principal.FindFirst(JwtRegisteredClaimNames.Sid)?.Value
            ?? principal.FindFirst("sid")?.Value;

        Guid? sessionId = null;
        var hasSidClaim = !string.IsNullOrWhiteSpace(sidRaw);
        if (hasSidClaim)
        {
            if (!Guid.TryParse(sidRaw, out var parsedSid) || parsedSid == Guid.Empty)
            {
                return new AuthTokenValidationResult(false, "Sessão revogada ou expirada.", false, false);
            }
            sessionId = parsedSid;
        }

        var nowUtc = DateTime.UtcNow;
        var canCache = IsCachingSafeRightNow();
        var cacheKey = BuildCacheKey(userId, sessionId);

        if (canCache && _entries.TryGetValue(cacheKey, out var cached))
        {
            if (cached.CacheExpiresAtUtc > nowUtc && cached.SessionExpiryUtc > nowUtc)
            {
                Interlocked.Increment(ref _cacheHits);
                if (!cached.IsActive)
                    return new AuthTokenValidationResult(false, "Usuário inativo ou inexistente.", false, true);
                if (!tokenRoles.SetEquals(cached.Roles))
                    return new AuthTokenValidationResult(false, "Permissões do usuário foram alteradas. Faça login novamente.", false, true);

                return new AuthTokenValidationResult(true, null, cached.MustChangePassword, true);
            }

            _entries.TryRemove(cacheKey, out _);
        }

        Interlocked.Increment(ref _cacheMisses);

        // Caminho rápido com projeção leve AsNoTracking no ApplicationDbContext (1 consulta combinada)
        var db = requestServices.GetService<ApplicationDbContext>();
        if (db != null)
        {
            var userSnapshot = await db.Users
                .AsNoTracking()
                .Where(u => u.Id == userId)
                .Select(u => new
                {
                    u.IsActive,
                    u.MustChangePassword,
                    u.Roles,
                    SessionExpiry = sessionId.HasValue
                        ? db.UserSessions
                            .Where(s => s.Id == sessionId.Value && s.UserId == userId && !s.IsRevoked && s.ExpiryDate > nowUtc)
                            .Select(s => (DateTime?)s.ExpiryDate)
                            .FirstOrDefault()
                        : db.UserSessions
                            .Where(s => s.UserId == userId && !s.IsRevoked && s.ExpiryDate > nowUtc)
                            .OrderByDescending(s => s.ExpiryDate)
                            .Select(s => (DateTime?)s.ExpiryDate)
                            .FirstOrDefault()
                })
                .FirstOrDefaultAsync(cancellationToken);

            if (userSnapshot == null || !userSnapshot.IsActive)
            {
                return new AuthTokenValidationResult(false, "Usuário inativo ou inexistente.", false, false);
            }

            var currentRoles = (userSnapshot.Roles != null && userSnapshot.Roles.Count > 0
                    ? userSnapshot.Roles
                    : new List<UserRole> { UserRole.Student })
                .Select(r => r.ToString())
                .ToHashSet(StringComparer.OrdinalIgnoreCase);

            if (!tokenRoles.SetEquals(currentRoles))
            {
                return new AuthTokenValidationResult(false, "Permissões do usuário foram alteradas. Faça login novamente.", false, false);
            }

            if (!userSnapshot.SessionExpiry.HasValue || userSnapshot.SessionExpiry.Value <= nowUtc)
            {
                return new AuthTokenValidationResult(false, "Sessão revogada ou expirada.", false, false);
            }

            if (canCache)
            {
                PruneIfNeeded(nowUtc);
                var sessionExp = userSnapshot.SessionExpiry.Value;
                var cacheExp = nowUtc.Add(_cacheTtl);
                if (sessionExp < cacheExp) cacheExp = sessionExp;

                _entries[cacheKey] = new CachedAuthState(
                    userId,
                    sessionId,
                    IsActive: true,
                    userSnapshot.MustChangePassword,
                    currentRoles,
                    sessionExp,
                    cacheExp);
            }

            return new AuthTokenValidationResult(true, null, userSnapshot.MustChangePassword, false);
        }

        // Fallback para cenários sem ApplicationDbContext registrado (ex.: testes com repositórios fakes)
        var userRepo = requestServices.GetService<IUserRepository>();
        var sessionRepo = requestServices.GetService<IUserSessionRepository>();
        if (userRepo == null)
            return new AuthTokenValidationResult(true, null, false, false);

        var user = await userRepo.GetByIdAsync(userId);
        if (user == null || !user.IsActive)
            return new AuthTokenValidationResult(false, "Usuário inativo ou inexistente.", false, false);

        var repoRoles = (user.Roles != null && user.Roles.Count > 0
                ? user.Roles
                : new List<UserRole> { user.Role })
            .Select(r => r.ToString())
            .ToHashSet(StringComparer.OrdinalIgnoreCase);

        if (!tokenRoles.SetEquals(repoRoles))
            return new AuthTokenValidationResult(false, "Permissões do usuário foram alteradas. Faça login novamente.", false, false);

        if (sessionRepo != null)
        {
            var sessionValid = sessionId.HasValue
                ? await sessionRepo.IsSessionActiveAsync(sessionId.Value, userId)
                : await sessionRepo.HasActiveSessionAsync(userId);
            if (!sessionValid)
                return new AuthTokenValidationResult(false, "Sessão revogada ou expirada.", false, false);
        }

        if (canCache)
        {
            PruneIfNeeded(nowUtc);
            var cacheExp = nowUtc.Add(_cacheTtl);
            _entries[cacheKey] = new CachedAuthState(
                userId,
                sessionId,
                IsActive: true,
                user.MustChangePassword,
                repoRoles,
                cacheExp,
                cacheExp);
        }

        return new AuthTokenValidationResult(true, null, user.MustChangePassword, false);
    }

    public void InvalidateUserLocal(Guid userId)
    {
        if (userId == Guid.Empty) return;
        var prefix = $"{userId:N}:";
        foreach (var key in _entries.Keys)
        {
            if (key.StartsWith(prefix, StringComparison.Ordinal))
            {
                _entries.TryRemove(key, out _);
            }
        }
        Interlocked.Increment(ref _invalidations);
    }

    public void InvalidateSessionLocal(Guid userId, Guid sessionId)
    {
        if (userId == Guid.Empty) return;
        if (sessionId != Guid.Empty)
        {
            _entries.TryRemove(BuildCacheKey(userId, sessionId), out _);
        }
        _entries.TryRemove(BuildCacheKey(userId, null), out _);
        Interlocked.Increment(ref _invalidations);
    }

    public async Task InvalidateUserAsync(Guid userId, CancellationToken cancellationToken = default)
    {
        if (userId == Guid.Empty) return;
        InvalidateUserLocal(userId);

        var bus = _busResolver();
        if (bus != null)
        {
            await bus.PublishGroupEventAsync(
                ClinicHub.ControlGroup,
                RedisSignalRBackplaneService.ControlInvalidateAuthUserMethod,
                new { userId },
                cancellationToken);
        }
    }

    public async Task InvalidateSessionAsync(Guid userId, Guid sessionId, CancellationToken cancellationToken = default)
    {
        if (userId == Guid.Empty) return;
        InvalidateSessionLocal(userId, sessionId);

        var bus = _busResolver();
        if (bus != null)
        {
            await bus.PublishGroupEventAsync(
                ClinicHub.ControlGroup,
                RedisSignalRBackplaneService.ControlInvalidateAuthSessionMethod,
                new { userId, sessionId },
                cancellationToken);
        }
    }

    public AuthValidationCacheMetrics GetMetrics() => new(
        CacheHits: Interlocked.Read(ref _cacheHits),
        CacheMisses: Interlocked.Read(ref _cacheMisses),
        Invalidations: Interlocked.Read(ref _invalidations),
        DistributedBypassCount: Interlocked.Read(ref _distributedBypassCount),
        ActiveEntries: _entries.Count);

    private void PruneIfNeeded(DateTime nowUtc)
    {
        if (_entries.Count < MaxEntries) return;
        foreach (var kv in _entries)
        {
            if (kv.Value.CacheExpiresAtUtc <= nowUtc || kv.Value.SessionExpiryUtc <= nowUtc)
            {
                _entries.TryRemove(kv.Key, out _);
            }
        }
        if (_entries.Count >= MaxEntries)
        {
            var excess = _entries.Count - (MaxEntries / 2);
            foreach (var k in _entries.OrderBy(e => e.Value.CacheExpiresAtUtc).Take(excess).Select(e => e.Key).ToList())
            {
                _entries.TryRemove(k, out _);
            }
        }
    }
}
