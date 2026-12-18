using System.Security.Cryptography;

namespace DentalClinic.Core.Common;

/// <summary>
/// Gera e valida códigos alfanuméricos únicos para prontuários (sempre contendo letras e números).
/// Formato: PR-LNLNLN (ex.: PR-A7K9M2), evitando caracteres visualmente ambíguos (0, 1, I, L, O).
/// </summary>
public static class ProntuarioCodeGenerator
{
    private const string Letters = "ABCDEFGHJKMNPQRSTUVWXYZ";
    private const string Digits = "23456789";

    public static string GenerateRandom()
    {
        Span<byte> bytes = stackalloc byte[6];
        RandomNumberGenerator.Fill(bytes);
        return BuildCodeFromBytes(bytes);
    }

    /// <summary>
    /// Gera um código alfanumérico determinístico (letras + números) a partir do Guid do paciente
    /// e um sal opcional (para desempate em caso raro de colisão).
    /// </summary>
    public static string GenerateDeterministic(Guid patientId, int salt = 0)
    {
        var input = salt == 0
            ? patientId.ToByteArray()
            : System.Text.Encoding.UTF8.GetBytes($"{patientId:N}:{salt}");
        var hash = SHA256.HashData(input);
        return BuildCodeFromBytes(hash.AsSpan(0, 6));
    }

    public static bool IsValid(string? code)
    {
        if (string.IsNullOrWhiteSpace(code)) return false;
        var trimmed = code.Trim();
        if (trimmed.Length < 4 || trimmed.Length > 20) return false;

        var hasLetter = false;
        var hasDigit = false;
        foreach (var ch in trimmed)
        {
            if (char.IsAsciiLetter(ch)) hasLetter = true;
            else if (char.IsAsciiDigit(ch)) hasDigit = true;
            else if (ch != '-') return false;
        }
        return hasLetter && hasDigit;
    }

    public static string Normalize(string code) => code.Trim().ToUpperInvariant();

    private static string BuildCodeFromBytes(ReadOnlySpan<byte> bytes)
    {
        Span<char> chars = stackalloc char[9];
        chars[0] = 'P';
        chars[1] = 'R';
        chars[2] = '-';
        chars[3] = Letters[bytes[0] % Letters.Length];
        chars[4] = Digits[bytes[1] % Digits.Length];
        chars[5] = Letters[bytes[2] % Letters.Length];
        chars[6] = Digits[bytes[3] % Digits.Length];
        chars[7] = Letters[bytes[4] % Letters.Length];
        chars[8] = Digits[bytes[5] % Digits.Length];
        return new string(chars);
    }
}
