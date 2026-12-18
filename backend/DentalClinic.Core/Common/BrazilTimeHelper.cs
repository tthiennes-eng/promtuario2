namespace DentalClinic.Core.Common;

/// <summary>
/// Utilitário de conversão de fuso horário para o horário oficial de Brasília (America/Sao_Paulo),
/// garantindo consistência em métricas e regras de negócio independentemente do fuso do servidor.
/// </summary>
public static class BrazilTimeHelper
{
    private static readonly TimeZoneInfo BrazilTimeZone = ResolveBrazilTimeZone();

    private static TimeZoneInfo ResolveBrazilTimeZone()
    {
        foreach (var id in new[] { "America/Sao_Paulo", "E. South America Standard Time" })
        {
            try
            {
                return TimeZoneInfo.FindSystemTimeZoneById(id);
            }
            catch
            {
                // Fallback para o próximo identificador de fuso horário
            }
        }

        return TimeZoneInfo.CreateCustomTimeZone(
            "BRT",
            TimeSpan.FromHours(-3),
            "Brasilia Time",
            "Brasilia Standard Time");
    }

    public static DateTime NormalizeUtc(DateTime dt) =>
        dt.Kind == DateTimeKind.Utc
            ? dt
            : dt.Kind == DateTimeKind.Local
                ? dt.ToUniversalTime()
                : DateTime.SpecifyKind(dt, DateTimeKind.Utc);

    public static DateTime ToBrazilTime(DateTime dt)
    {
        var utc = NormalizeUtc(dt);
        return TimeZoneInfo.ConvertTimeFromUtc(utc, BrazilTimeZone);
    }

    public static DateTime BrazilDateToUtcStart(DateTime brazilDate)
    {
        var localMidnight = DateTime.SpecifyKind(brazilDate.Date, DateTimeKind.Unspecified);
        return TimeZoneInfo.ConvertTimeToUtc(localMidnight, BrazilTimeZone);
    }
}
