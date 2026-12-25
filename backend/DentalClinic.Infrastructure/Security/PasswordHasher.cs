using DentalClinic.Core.Application.Interfaces;
using BCrypt.Net;

namespace DentalClinic.Infrastructure.Security;

/// <summary>
/// Implementação de hashing de senhas utilizando BCrypt com WorkFactor 12.
/// </summary>
public class PasswordHasher : IPasswordHasher
{
    private const int WorkFactor = 12;
    private const string EnhancedPrefix = "enh$";

    public string HashPassword(string password)
    {
        if (string.IsNullOrEmpty(password))
        {
            throw new ArgumentException("A senha não pode ser vazia.", nameof(password));
        }

        return EnhancedPrefix + BCrypt.Net.BCrypt.EnhancedHashPassword(password, WorkFactor);
    }

    public bool VerifyPassword(string password, string passwordHash)
    {
        if (string.IsNullOrEmpty(password) || string.IsNullOrWhiteSpace(passwordHash))
        {
            return false;
        }

        try
        {
            if (passwordHash.StartsWith(EnhancedPrefix, StringComparison.Ordinal))
            {
                return BCrypt.Net.BCrypt.EnhancedVerify(password, passwordHash[EnhancedPrefix.Length..]);
            }

            if (BCrypt.Net.BCrypt.EnhancedVerify(password, passwordHash))
            {
                return true;
            }

            // Compatibilidade retroativa com hashes BCrypt legados (não-Enhanced) já persistidos
            return BCrypt.Net.BCrypt.Verify(password, passwordHash);
        }
        catch (SaltParseException)
        {
            return false;
        }
        catch (ArgumentException)
        {
            return false;
        }
    }
}
