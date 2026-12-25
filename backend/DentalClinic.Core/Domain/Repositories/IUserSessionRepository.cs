using DentalClinic.Core.Domain.Entities;

namespace DentalClinic.Core.Domain.Repositories;

/// <summary>
/// Interface para persistência de sessões de usuário (Refresh Tokens).
/// </summary>
public interface IUserSessionRepository
{
    Task<UserSession?> GetByTokenAsync(string token);
    Task<bool> HasActiveSessionAsync(Guid userId);
    Task<bool> IsSessionActiveAsync(Guid sessionId, Guid userId) => HasActiveSessionAsync(userId);
    Task AddAsync(UserSession session);
    Task UpdateAsync(UserSession session);
    Task<bool> TryRevokeAsync(Guid sessionId);
    Task RevokeAllUserSessionsAsync(Guid userId);
    Task<int> PruneExpiredSessionsAsync(DateTime utcNow);
}
