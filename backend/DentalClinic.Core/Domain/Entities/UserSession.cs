using System.Security.Cryptography;
using System.Text;

namespace DentalClinic.Core.Domain.Entities;

/// <summary>
/// Representa uma sessão ativa de um usuário para controle de Refresh Token.
/// O token persistido é sempre o hash SHA-256 em hexadecimal do refresh token bruto.
/// </summary>
public sealed class UserSession : Entity
{
    public Guid UserId { get; private set; }
    public string Token { get; private set; } = string.Empty;
    public DateTime ExpiryDate { get; private set; }
    public bool IsRevoked { get; private set; }
    public string CreatedByIp { get; private set; } = string.Empty;

    private UserSession() { }

    public static string HashToken(string rawToken)
    {
        if (string.IsNullOrWhiteSpace(rawToken))
            return string.Empty;

        var bytes = SHA256.HashData(Encoding.UTF8.GetBytes(rawToken.Trim()));
        return Convert.ToHexString(bytes);
    }

    public static UserSession Create(Guid userId, string rawOrHashedToken, int daysExpiry, string ipAddress, bool isAlreadyHashed = false)
    {
        var safeDays = Math.Clamp(daysExpiry, 1, 90);
        var storedToken = isAlreadyHashed ? rawOrHashedToken : HashToken(rawOrHashedToken);
        return new UserSession
        {
            UserId = userId,
            Token = storedToken,
            ExpiryDate = DateTime.UtcNow.AddDays(safeDays),
            CreatedByIp = string.IsNullOrWhiteSpace(ipAddress) ? "127.0.0.1" : (ipAddress.Length > 45 ? ipAddress[..45] : ipAddress),
            IsRevoked = false
        };
    }

    public void Revoke()
    {
        IsRevoked = true;
        UpdatedAt = DateTime.UtcNow;
    }

    public bool IsActive => !IsRevoked && DateTime.UtcNow < ExpiryDate;
}
