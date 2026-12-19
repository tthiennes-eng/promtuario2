using System.Security.Cryptography;
using System.Text;
using Microsoft.Extensions.Configuration;

namespace DentalClinic.Infrastructure.Security;

/// <summary>
/// Fonte única de verdade para resolução da chave simétrica JWT entre
/// o emissor (TokenService) e o validador (JwtBearer em Program.cs).
/// </summary>
public static class JwtKeyResolver
{
    // Chave efêmera de processo usada apenas em Development quando nenhuma chave
    // foi fornecida via JWT_SECRET_KEY ou Jwt:Key — evita segredos hardcoded no repositório
    // e garante que emissor e validador usem exatamente a mesma chave no processo.
    private static readonly Lazy<byte[]> EphemeralDevKey = new(() => RandomNumberGenerator.GetBytes(64));

    public static bool IsDevelopmentEnvironment(bool? explicitIsDevelopment = null)
    {
        if (explicitIsDevelopment.HasValue)
            return explicitIsDevelopment.Value;

        var env = Environment.GetEnvironmentVariable("ASPNETCORE_ENVIRONMENT")
                  ?? Environment.GetEnvironmentVariable("DOTNET_ENVIRONMENT");
        return string.Equals(env, "Development", StringComparison.OrdinalIgnoreCase);
    }

    public static byte[] ResolveJwtKeyBytes(IConfiguration configuration, bool? isDevelopment = null)
    {
        var secret = Environment.GetEnvironmentVariable("JWT_SECRET_KEY");
        if (string.IsNullOrWhiteSpace(secret))
        {
            secret = configuration["Jwt:Key"];
        }

        if (!string.IsNullOrWhiteSpace(secret))
        {
            secret = secret.Trim();
            if (secret.Length < 32)
            {
                throw new InvalidOperationException(
                    "JWT Key configurada é muito curta (mínimo de 32 caracteres). Defina JWT_SECRET_KEY ou Jwt:Key.");
            }
            return Encoding.UTF8.GetBytes(secret);
        }

        if (IsDevelopmentEnvironment(isDevelopment))
        {
            return EphemeralDevKey.Value;
        }

        throw new InvalidOperationException(
            "JWT Key não configurada (mínimo de 32 caracteres). Defina a variável de ambiente JWT_SECRET_KEY ou Jwt:Key.");
    }

    public static string? ResolveConnectionString(IConfiguration configuration)
    {
        var fromEnv = Environment.GetEnvironmentVariable("CONNECTION_STRING");
        if (!string.IsNullOrWhiteSpace(fromEnv))
            return fromEnv.Trim();

        var fromConfig = configuration.GetConnectionString("DefaultConnection");
        if (!string.IsNullOrWhiteSpace(fromConfig))
            return fromConfig.Trim();

        return null;
    }
}
