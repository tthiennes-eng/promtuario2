using System.Security.Cryptography;
using System.Text;

namespace DentalClinic.Core.Common;

/// <summary>
/// Utilitário de mascaramento e pseudonimização de PII (endereços de e-mail) para logs
/// operacionais e auditoria (LGPD / 2.7), preservando capacidade de correlação de incidentes
/// sem expor dados pessoais em texto claro.
/// </summary>
public static class PiiMasker
{
    public static string MaskEmail(string? email)
    {
        if (string.IsNullOrWhiteSpace(email))
            return "[empty]";

        var trimmed = email.Trim().ToLowerInvariant();
        var atIndex = trimmed.IndexOf('@');
        if (atIndex <= 0 || atIndex == trimmed.Length - 1)
        {
            var visible = trimmed.Length <= 2 ? trimmed[..1] : trimmed[..2];
            return $"{visible}***";
        }

        var local = trimmed[..atIndex];
        var domain = trimmed[(atIndex + 1)..];
        var prefix = local.Length <= 2 ? local[..1] : local[..2];
        return $"{prefix}***@{domain}";
    }

    /// <summary>
    /// Gera uma impressão digital determinística (12 hex chars de SHA-256) do e-mail normalizado
    /// para correlação de investigações de segurança sem registrar o endereço original.
    /// </summary>
    public static string EmailFingerprint(string? email)
    {
        if (string.IsNullOrWhiteSpace(email))
            return "none";

        var normalized = email.Trim().ToLowerInvariant();
        var hash = SHA256.HashData(Encoding.UTF8.GetBytes(normalized));
        return "fp:" + Convert.ToHexString(hash, 0, 6).ToLowerInvariant();
    }

    public static string FormatEmailForLog(string? email)
    {
        if (string.IsNullOrWhiteSpace(email))
            return "[empty]";
        return $"{MaskEmail(email)} ({EmailFingerprint(email)})";
    }
}
