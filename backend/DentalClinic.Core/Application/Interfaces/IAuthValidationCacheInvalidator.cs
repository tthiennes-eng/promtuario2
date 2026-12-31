namespace DentalClinic.Core.Application.Interfaces;

/// <summary>
/// Contrato de invalidação imediata do cache de validação de sessão/permissões JWT
/// (local e distribuído via backplane Redis quando configurado).
/// </summary>
public interface IAuthValidationCacheInvalidator
{
    void InvalidateUserLocal(Guid userId);
    void InvalidateSessionLocal(Guid userId, Guid sessionId);
    Task InvalidateUserAsync(Guid userId, CancellationToken cancellationToken = default);
    Task InvalidateSessionAsync(Guid userId, Guid sessionId, CancellationToken cancellationToken = default);
}
