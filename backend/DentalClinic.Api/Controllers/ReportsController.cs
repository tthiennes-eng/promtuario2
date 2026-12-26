using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para fornecer dados estatísticos e relatórios gerenciais.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class ReportsController : ControllerBase
{
    private readonly IReportRepository _reportRepository;
    private readonly IClinicRepository _clinicRepository;
    private readonly ILogger<ReportsController> _logger;

    private static readonly Dictionary<Guid, string> LegacyDeterministicClinicNames = new()
    {
        [Guid.Parse("d502762e-ea17-58c8-a6f1-c6411b2fc980")] = "Clinica I",
        [Guid.Parse("60a9416e-1abd-57d5-9f47-fa96c248e9b8")] = "Clinica II",
        [Guid.Parse("290d2cd7-1c89-573b-a963-22a7ab246a4d")] = "Clinica III",
        [Guid.Parse("6b26aa0d-aa35-5ce6-af4b-425473ad9cae")] = "Clinica IV",
        [Guid.Parse("d4d1d4be-420e-5e7e-aa97-3e0f3a10dbfd")] = "Clinica V",
        [Guid.Parse("5b634cc2-2e86-5dd6-8087-65083457185a")] = "Clinica Integrada Infantil",
        [Guid.Parse("4c63ead2-3450-5e19-abe9-d4bfd2cbc048")] = "Clinica de Emergência",
        [Guid.Parse("5c2d2861-af19-5b42-960b-e733383c2005")] = "Clinica Integrada Adulto I",
        [Guid.Parse("c51bd540-63b7-55ac-a5b3-3dff10456bc7")] = "Clinica Integrada Adulto II",
        [Guid.Parse("a1c3ab4d-0cc3-57c4-8959-5104e5265ec1")] = "Clinica de DTM",
        [Guid.Parse("c4a77fa1-57e0-5685-b28c-a0ef2193f222")] = "Clinica de Odontopediatria"
    };

    public ReportsController(
        IReportRepository reportRepository,
        IClinicRepository clinicRepository,
        ILogger<ReportsController> logger)
    {
        _reportRepository = reportRepository;
        _clinicRepository = clinicRepository;
        _logger = logger;
    }

    private static string NormalizeName(string? name)
    {
        if (string.IsNullOrWhiteSpace(name)) return string.Empty;
        var decomposed = name.Trim().Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(decomposed.Length);
        foreach (var ch in decomposed)
        {
            if (CharUnicodeInfo.GetUnicodeCategory(ch) != UnicodeCategory.NonSpacingMark)
            {
                sb.Append(char.ToLowerInvariant(ch));
            }
        }
        return Regex.Replace(sb.ToString(), @"\s+", " ");
    }

    private async Task<Guid?> ResolveClinicIdAsync(Guid? clinicId)
    {
        if (!clinicId.HasValue || clinicId.Value == Guid.Empty) return null;
        if (!LegacyDeterministicClinicNames.TryGetValue(clinicId.Value, out var mappedName))
            return clinicId;

        try
        {
            var clinics = (await _clinicRepository.GetAllAsync(includeInactive: true)).ToList();
            if (clinics.Any(c => c.Id == clinicId.Value)) return clinicId;
            var target = NormalizeName(mappedName);
            var matched = clinics.FirstOrDefault(c => NormalizeName(c.Name) == target);
            return matched?.Id ?? clinicId;
        }
        catch
        {
            return clinicId;
        }
    }

    /// <summary>
    /// Obtém as estatísticas principais para o Dashboard.
    /// </summary>
    [HttpGet("dashboard-stats")]
    public async Task<IActionResult> GetDashboardStats()
    {
        try
        {
            var stats = await _reportRepository.GetDashboardStatsAsync();
            return Ok(stats);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Erro ao obter estatísticas do dashboard.");
            return StatusCode(500, "Erro interno ao processar estatísticas.");
        }
    }

    /// <summary>
    /// Obtém o relatório de produção por clínica/especialidade em um período.
    /// </summary>
    [HttpGet("production")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> GetProductionReport(
        [FromQuery] DateTime? start,
        [FromQuery] DateTime? end,
        [FromQuery] DateTime? startDate,
        [FromQuery] DateTime? endDate,
        [FromQuery] Guid? clinicId = null)
    {
        var effectiveStart = start ?? startDate ?? DateTime.UtcNow.AddMonths(-1);
        var effectiveEnd = end ?? endDate ?? DateTime.UtcNow;
        var resolvedClinicId = await ResolveClinicIdAsync(clinicId);
        var metrics = await _reportRepository.GetClinicMetricsAsync(effectiveStart, effectiveEnd, resolvedClinicId);
        return Ok(metrics.SpecialtyProduction);
    }

    private static DateTime CurrentBrazilMonthStartUtc()
    {
        var nowBrt = DentalClinic.Core.Common.BrazilTimeHelper.ToBrazilTime(DateTime.UtcNow);
        return DentalClinic.Core.Common.BrazilTimeHelper.BrazilDateToUtcStart(new DateTime(nowBrt.Year, nowBrt.Month, 1));
    }

    private const int StatisticalKAnonymityThreshold = 5;

    private static int ExtractTotalPatients(Dictionary<string, object> payload)
    {
        if (payload.TryGetValue("epidemiological", out var rawEpi) &&
            rawEpi is Dictionary<string, object> epi &&
            epi.TryGetValue("totalPatients", out var rawTotal))
        {
            if (rawTotal is int i) return i;
            if (rawTotal is long l) return (int)l;
            if (int.TryParse(rawTotal?.ToString(), out var parsed)) return parsed;
        }
        return 0;
    }

    /// <summary>
    /// Obtém métricas gerenciais de ocupação, absenteísmo e produção por clínica/especialidade.
    /// </summary>
    [HttpGet("metrics")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> GetClinicMetrics(
        [FromQuery] DateTime? startDate,
        [FromQuery] DateTime? endDate,
        [FromQuery] DateTime? start,
        [FromQuery] DateTime? end,
        [FromQuery] Guid? clinicId)
    {
        var effectiveStart = startDate ?? start ?? CurrentBrazilMonthStartUtc();
        var effectiveEnd = endDate ?? end ?? DateTime.UtcNow;
        var resolvedClinicId = await ResolveClinicIdAsync(clinicId);
        var metrics = await _reportRepository.GetClinicMetricsAsync(effectiveStart, effectiveEnd, resolvedClinicId);
        return Ok(metrics);
    }

    /// <summary>
    /// Obtém relatório de produção acadêmica agrupada por aluno e professor supervisor.
    /// </summary>
    [HttpGet("academic-production")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> GetAcademicProduction(
        [FromQuery] DateTime? startDate,
        [FromQuery] DateTime? endDate,
        [FromQuery] DateTime? start,
        [FromQuery] DateTime? end,
        [FromQuery] Guid? clinicId)
    {
        var effectiveStart = startDate ?? start ?? CurrentBrazilMonthStartUtc();
        var effectiveEnd = endDate ?? end ?? DateTime.UtcNow;
        var resolvedClinicId = await ResolveClinicIdAsync(clinicId);
        var items = await _reportRepository.GetAcademicProductionAsync(effectiveStart, effectiveEnd, resolvedClinicId);
        return Ok(items);
    }

    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, Queue<DateTime>> StatsRateWindows = new();
    private const int StatsNonPrivilegedMaxPerMinute = 20;

    private static bool IsStatsRateLimited(string callerKey)
    {
        var now = DateTime.UtcNow;
        var cutoff = now.AddMinutes(-1);
        var queue = StatsRateWindows.GetOrAdd(callerKey, _ => new Queue<DateTime>());
        lock (queue)
        {
            while (queue.Count > 0 && queue.Peek() < cutoff)
                queue.Dequeue();
            if (queue.Count >= StatsNonPrivilegedMaxPerMinute)
                return true;
            queue.Enqueue(now);
            return false;
        }
    }

    /// <summary>
    /// Consolida todos os indicadores dos 5 grupos de estudos estatísticos (Epidemiológico,
    /// Associações/Risco, Longitudinal, Gestão/Fluxo e Qualidade/LGPD) + base anonimizada.
    /// </summary>
    [HttpGet("statistical-studies")]
    public async Task<IActionResult> GetStatisticalStudies(
        [FromQuery] DateTime? start,
        [FromQuery] DateTime? end,
        [FromQuery] Guid? clinicId)
    {
        try
        {
            var isPrivileged = User?.Identity?.IsAuthenticated == true &&
                               (User.IsInRole("Admin") ||
                                User.IsInRole("Coordinator") ||
                                User.IsInRole("Professor"));

            if (!isPrivileged)
            {
                var callerId = User?.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier)?.Value
                    ?? HttpContext?.Connection?.RemoteIpAddress?.ToString()
                    ?? "anon";
                if (IsStatsRateLimited(callerId))
                {
                    return StatusCode(429, new { message = "Muitas consultas estatísticas em sequência. Aguarde um momento e tente novamente." });
                }
            }

            var resolvedClinicId = await ResolveClinicIdAsync(clinicId);
            var payload = await _reportRepository.GetStatisticalStudiesAsync(start, end, resolvedClinicId);

            if (!isPrivileged && payload != null)
            {
                var totalPatients = ExtractTotalPatients(payload);
                var redacted = new Dictionary<string, object>(payload)
                {
                    ["patientDataset"] = new List<Dictionary<string, object?>>()
                };

                // k-anonimato LGPD: suprime blocos clínicos/diagnósticos/completude/encaminhamentos sensíveis quando a amostra < 5 pacientes
                var isKAnonSuppressed = totalPatients < StatisticalKAnonymityThreshold;
                if (isKAnonSuppressed)
                {
                    redacted["kAnonymitySuppressed"] = true;
                    redacted["kAnonymityThreshold"] = StatisticalKAnonymityThreshold;
                    redacted["epidemiological"] = new Dictionary<string, object>
                    {
                        ["totalPatients"] = totalPatients,
                        ["suppressed"] = true,
                        ["comorbidities"] = new Dictionary<string, int>()
                    };
                    if (redacted.ContainsKey("clinicalAssociations"))
                    {
                        redacted["clinicalAssociations"] = new Dictionary<string, object> { ["suppressed"] = true };
                    }
                    if (redacted.ContainsKey("longitudinal"))
                    {
                        redacted["longitudinal"] = new Dictionary<string, object> { ["suppressed"] = true };
                    }
                }

                if (redacted.TryGetValue("management", out var rawMgmt) &&
                    rawMgmt is Dictionary<string, object> mgmt)
                {
                    var mgmtCopy = new Dictionary<string, object>(mgmt)
                    {
                        ["productivityByStudent"] = new List<Dictionary<string, object>>(),
                        ["productivityByProfessor"] = new List<Dictionary<string, object>>()
                    };
                    if (isKAnonSuppressed && mgmtCopy.ContainsKey("referrals"))
                    {
                        mgmtCopy["referrals"] = new Dictionary<string, object> { ["suppressed"] = true };
                    }
                    redacted["management"] = mgmtCopy;
                }

                if (redacted.TryGetValue("quality", out var rawQuality) &&
                    rawQuality is Dictionary<string, object> quality)
                {
                    var qualityCopy = new Dictionary<string, object>(quality);
                    if (isKAnonSuppressed)
                    {
                        if (qualityCopy.ContainsKey("completeness"))
                            qualityCopy["completeness"] = new Dictionary<string, object> { ["suppressed"] = true };
                        if (qualityCopy.ContainsKey("lgpd"))
                            qualityCopy["lgpd"] = new Dictionary<string, object> { ["suppressed"] = true };
                        if (qualityCopy.ContainsKey("attachments"))
                            qualityCopy["attachments"] = new Dictionary<string, object> { ["suppressed"] = true };
                    }
                    if (qualityCopy.TryGetValue("audit", out var rawAudit) &&
                        rawAudit is Dictionary<string, object> audit)
                    {
                        qualityCopy["audit"] = new Dictionary<string, object>(audit)
                        {
                            ["topEditors"] = new List<Dictionary<string, object>>()
                        };
                    }
                    redacted["quality"] = qualityCopy;
                }

                return Ok(redacted);
            }

            return Ok(payload);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Erro ao processar estudos estatísticos.");
            return StatusCode(500, new { message = "Erro ao processar estudos estatísticos." });
        }
    }
}
