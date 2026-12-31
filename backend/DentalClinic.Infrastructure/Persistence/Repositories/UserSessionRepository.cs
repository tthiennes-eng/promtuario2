using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

public class UserSessionRepository : IUserSessionRepository
{
    private readonly ApplicationDbContext _context;
    private readonly IAuthValidationCacheInvalidator? _authCacheInvalidator;

    public UserSessionRepository(
        ApplicationDbContext context,
        IAuthValidationCacheInvalidator? authCacheInvalidator = null)
    {
        _context = context;
        _authCacheInvalidator = authCacheInvalidator;
    }

    public async Task<UserSession?> GetByTokenAsync(string token)
    {
        if (string.IsNullOrWhiteSpace(token))
            return null;

        var raw = token.Trim();
        var hashed = UserSession.HashToken(raw);

        // Retorna também sessões revogadas para detecção de reuso/replay (HIGH-04).
        // Compara exclusivamente contra o hash SHA-256 para impedir ataques Pass-the-Hash caso hashes vazem do banco.
        return await _context.UserSessions
            .FirstOrDefaultAsync(s => s.Token == hashed);
    }

    public async Task<bool> HasActiveSessionAsync(Guid userId)
    {
        var now = DateTime.UtcNow;
        return await _context.UserSessions
            .AsNoTracking()
            .AnyAsync(s => s.UserId == userId && !s.IsRevoked && s.ExpiryDate > now);
    }

    public async Task<bool> IsSessionActiveAsync(Guid sessionId, Guid userId)
    {
        if (sessionId == Guid.Empty) return false;
        var now = DateTime.UtcNow;
        return await _context.UserSessions
            .AsNoTracking()
            .AnyAsync(s => s.Id == sessionId && s.UserId == userId && !s.IsRevoked && s.ExpiryDate > now);
    }

    public async Task AddAsync(UserSession session)
    {
        await _context.UserSessions.AddAsync(session);
        await _context.SaveChangesAsync();
    }

    public async Task UpdateAsync(UserSession session)
    {
        var entry = _context.Entry(session);
        if (entry.State == EntityState.Detached)
        {
            entry.State = EntityState.Modified;
        }
        await _context.SaveChangesAsync();
        if (session.IsRevoked && _authCacheInvalidator != null)
        {
            await _authCacheInvalidator.InvalidateSessionAsync(session.UserId, session.Id);
        }
    }

    public async Task<bool> TryRevokeAsync(Guid sessionId)
    {
        var now = DateTime.UtcNow;
        if (_context.Database.IsRelational())
        {
            Guid? ownerUserId = null;
            if (_authCacheInvalidator != null)
            {
                ownerUserId = await _context.UserSessions
                    .AsNoTracking()
                    .Where(s => s.Id == sessionId)
                    .Select(s => (Guid?)s.UserId)
                    .FirstOrDefaultAsync();
            }

            var affected = await _context.UserSessions
                .Where(s => s.Id == sessionId && !s.IsRevoked && s.ExpiryDate > now)
                .ExecuteUpdateAsync(setters => setters
                    .SetProperty(s => s.IsRevoked, true)
                    .SetProperty(s => s.UpdatedAt, now));

            if (affected == 1 && ownerUserId.HasValue && _authCacheInvalidator != null)
            {
                await _authCacheInvalidator.InvalidateSessionAsync(ownerUserId.Value, sessionId);
            }
            return affected == 1;
        }

        var session = await _context.UserSessions
            .FirstOrDefaultAsync(s => s.Id == sessionId && !s.IsRevoked && s.ExpiryDate > now);
        if (session == null) return false;
        session.Revoke();
        await _context.SaveChangesAsync();
        if (_authCacheInvalidator != null)
        {
            await _authCacheInvalidator.InvalidateSessionAsync(session.UserId, session.Id);
        }
        return true;
    }

    public async Task RevokeAllUserSessionsAsync(Guid userId)
    {
        var now = DateTime.UtcNow;
        if (_context.Database.IsRelational())
        {
            await _context.UserSessions
                .Where(s => s.UserId == userId && !s.IsRevoked)
                .ExecuteUpdateAsync(setters => setters
                    .SetProperty(s => s.IsRevoked, true)
                    .SetProperty(s => s.UpdatedAt, now));
            if (_authCacheInvalidator != null)
            {
                await _authCacheInvalidator.InvalidateUserAsync(userId);
            }
            return;
        }

        var sessions = await _context.UserSessions
            .Where(s => s.UserId == userId && !s.IsRevoked)
            .ToListAsync();

        foreach (var session in sessions)
        {
            session.Revoke();
        }

        await _context.SaveChangesAsync();
        if (_authCacheInvalidator != null)
        {
            await _authCacheInvalidator.InvalidateUserAsync(userId);
        }
    }

    public async Task<int> PruneExpiredSessionsAsync(DateTime utcNow)
    {
        var cutoff = utcNow.Kind == DateTimeKind.Utc ? utcNow : utcNow.ToUniversalTime();
        if (_context.Database.IsRelational())
        {
            return await _context.UserSessions
                .Where(s => s.ExpiryDate <= cutoff)
                .ExecuteDeleteAsync();
        }

        var expired = await _context.UserSessions
            .Where(s => s.ExpiryDate <= cutoff)
            .ToListAsync();
        if (expired.Count == 0)
            return 0;

        _context.UserSessions.RemoveRange(expired);
        await _context.SaveChangesAsync();
        return expired.Count;
    }
}
