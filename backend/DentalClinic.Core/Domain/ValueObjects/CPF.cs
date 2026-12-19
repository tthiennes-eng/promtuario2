using System.Text.RegularExpressions;

namespace DentalClinic.Core.Domain.ValueObjects;

public record CPF
{
    public string Value { get; }

    private CPF(string value)
    {
        Value = value;
    }

    public static bool IsValid(string? value)
    {
        if (string.IsNullOrWhiteSpace(value))
            return false;

        var cleanCpf = Regex.Replace(value, @"[^\d]", "");
        if (cleanCpf.Length != 11)
            return false;

        // Rejeita CPFs com todos os dígitos iguais (ex.: 00000000000, 11111111111)
        if (cleanCpf.All(c => c == cleanCpf[0]))
            return false;

        var sum1 = 0;
        for (var i = 0; i < 9; i++)
            sum1 += (cleanCpf[i] - '0') * (10 - i);
        var rem1 = sum1 % 11;
        var digit1 = rem1 < 2 ? 0 : 11 - rem1;
        if ((cleanCpf[9] - '0') != digit1)
            return false;

        var sum2 = 0;
        for (var i = 0; i < 10; i++)
            sum2 += (cleanCpf[i] - '0') * (11 - i);
        var rem2 = sum2 % 11;
        var digit2 = rem2 < 2 ? 0 : 11 - rem2;
        return (cleanCpf[10] - '0') == digit2;
    }

    public static CPF Create(string value)
    {
        if (string.IsNullOrWhiteSpace(value))
            throw new InvalidOperationException("CPF não pode ser vazio.");

        var cleanCpf = Regex.Replace(value, @"[^\d]", "");

        if (cleanCpf.Length != 11)
            throw new InvalidOperationException("CPF deve conter 11 dígitos.");

        if (!IsValid(cleanCpf))
            throw new InvalidOperationException("CPF inválido (dígitos verificadores incorretos).");

        return new CPF(cleanCpf);
    }

    public string Formatado() => Regex.Replace(Value, @"(\d{3})(\d{3})(\d{3})(\d{2})", "$1.$2.$3-$4");

    public override string ToString() => Value;
}
