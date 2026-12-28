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

    private static readonly DateTime MinAllowedReportDateUtc = new(1900, 1, 1, 0, 0, 0, DateTimeKind.Utc);
    private static readonly DateTime MaxAllowedReportDateUtc = new(2100, 12, 31, 23, 59, 59, DateTimeKind.Utc);

    private static string? ValidateReportDateRange(DateTime? start, DateTime? end)
    {
        if (start.HasValue && (start.Value < MinAllowedReportDateUtc || start.Value > MaxAllowedReportDateUtc))
            return "A data inicial informada está fora do intervalo permitido (1900-01-01 a 2100-12-31).";
        if (end.HasValue && (end.Value < MinAllowedReportDateUtc || end.Value > MaxAllowedReportDateUtc))
            return "A data final informada está fora do intervalo permitido (1900-01-01 a 2100-12-31).";
        return null;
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
        var rawStart = start ?? startDate;
        var rawEnd = end ?? endDate;
        var dateError = ValidateReportDateRange(rawStart, rawEnd);
        if (dateError != null) return BadRequest(new { message = dateError });

        var effectiveStart = rawStart ?? DateTime.UtcNow.AddMonths(-1);
        var effectiveEnd = rawEnd ?? DateTime.UtcNow;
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
        var rawStart = startDate ?? start;
        var rawEnd = endDate ?? end;
        var dateError = ValidateReportDateRange(rawStart, rawEnd);
        if (dateError != null) return BadRequest(new { message = dateError });

        var effectiveStart = rawStart ?? CurrentBrazilMonthStartUtc();
        var effectiveEnd = rawEnd ?? DateTime.UtcNow;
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
        var rawStart = startDate ?? start;
        var rawEnd = endDate ?? end;
        var dateError = ValidateReportDateRange(rawStart, rawEnd);
        if (dateError != null) return BadRequest(new { message = dateError });

        var effectiveStart = rawStart ?? CurrentBrazilMonthStartUtc();
        var effectiveEnd = rawEnd ?? DateTime.UtcNow;
        var resolvedClinicId = await ResolveClinicIdAsync(clinicId);
        var items = await _reportRepository.GetAcademicProductionAsync(effectiveStart, effectiveEnd, resolvedClinicId);
        return Ok(items);
    }

    private static readonly System.Collections.Concurrent.ConcurrentDictionary<string, Queue<DateTime>> StatsRateWindows = new();
    private const int StatsNonPrivilegedMaxPerMinute = 20;
    private const int MaxStatsRateEntries = 4096;

    private static void PruneStatsRateWindows(DateTime cutoff)
    {
        if (StatsRateWindows.Count <= MaxStatsRateEntries) return;
        foreach (var kv in StatsRateWindows)
        {
            bool empty;
            lock (kv.Value)
            {
                while (kv.Value.Count > 0 && kv.Value.Peek() < cutoff)
                    kv.Value.Dequeue();
                empty = kv.Value.Count == 0;
            }
            if (empty)
            {
                StatsRateWindows.TryRemove(kv.Key, out _);
            }
        }
        if (StatsRateWindows.Count > MaxStatsRateEntries)
        {
            var excess = StatsRateWindows.Count - (MaxStatsRateEntries / 2);
            var oldestKeys = StatsRateWindows
                .Select(kv =>
                {
                    DateTime oldest;
                    lock (kv.Value)
                    {
                        oldest = kv.Value.Count > 0 ? kv.Value.Peek() : DateTime.MinValue;
                    }
                    return (kv.Key, oldest);
                })
                .OrderBy(x => x.oldest)
                .Take(excess)
                .Select(x => x.Key)
                .ToList();
            foreach (var key in oldestKeys)
            {
                StatsRateWindows.TryRemove(key, out _);
            }
        }
    }

    private static bool IsStatsRateLimited(string callerKey)
    {
        var now = DateTime.UtcNow;
        var cutoff = now.AddMinutes(-1);
        PruneStatsRateWindows(cutoff);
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

    private static DateTime QuantizeStartToMonthBoundaryUtc(DateTime start)
    {
        var brt = DentalClinic.Core.Common.BrazilTimeHelper.ToBrazilTime(start);
        return DentalClinic.Core.Common.BrazilTimeHelper.BrazilDateToUtcStart(new DateTime(brt.Year, brt.Month, 1));
    }

    private static DateTime QuantizeEndToMonthBoundaryUtc(DateTime end)
    {
        var brt = DentalClinic.Core.Common.BrazilTimeHelper.ToBrazilTime(end);
        var lastDay = DateTime.DaysInMonth(brt.Year, brt.Month);
        return DentalClinic.Core.Common.BrazilTimeHelper.BrazilDateToUtcEndInclusive(new DateTime(brt.Year, brt.Month, lastDay));
    }

    private static bool TryExtractIntCount(object? raw, out int count)
    {
        switch (raw)
        {
            case int i:
                count = i;
                return true;
            case long l:
                count = (int)l;
                return true;
            case short s:
                count = s;
                return true;
            default:
                count = 0;
                return false;
        }
    }

    private static readonly HashSet<string> ExhaustivePartitionMapKeys = new(StringComparer.Ordinal)
    {
        "genderDistribution",
        "ageGroups"
    };

    private static Dictionary<string, int> SuppressSmallCountMap(
        IDictionary<string, int> source,
        int threshold,
        bool applyComplementSuppression = false,
        int? knownTotal = null)
    {
        var filtered = new Dictionary<string, int>();
        var rawSum = 0;
        foreach (var kv in source)
        {
            rawSum += Math.Max(0, kv.Value);
            if (kv.Value >= threshold)
            {
                filtered[kv.Key] = kv.Value;
            }
        }

        if (applyComplementSuppression && filtered.Count > 0)
        {
            var total = knownTotal.HasValue && knownTotal.Value > rawSum ? knownTotal.Value : rawSum;
            var remainingSum = filtered.Values.Sum();
            var hidden = total - remainingSum;
            if (hidden > 0 && hidden < threshold)
            {
                // Supressão secundária para impedir inferência exata do complemento (total - soma) em 1..(threshold-1)
                while (filtered.Count > 0)
                {
                    var smallest = filtered.OrderBy(kv => kv.Value).First();
                    filtered.Remove(smallest.Key);
                    remainingSum -= smallest.Value;
                    hidden = total - remainingSum;
                    if (hidden == 0 || hidden >= threshold)
                        break;
                }
            }
        }

        return filtered;
    }

    private static readonly HashSet<string> CohortSizeKeys = new(StringComparer.Ordinal)
    {
        "evaluatedPatients",
        "evaluatedSheets",
        "pairedPatients",
        "samples",
        "patientsWithFiles",
        "count",
        "total",
        "totalPatients"
    };

    private static bool IsComplementSmall(int total, int part, int threshold)
    {
        var diff = total - part;
        return diff > 0 && diff < threshold;
    }

    private static Dictionary<string, object> SuppressSmallCellsDeep(
        IDictionary<string, object> source,
        int threshold,
        int parentTotalPatients = 0)
    {
        // Detecta sub-coortes cuja amostra < threshold (ou complemento < threshold em completeness)
        var hasSmallCohort = false;
        foreach (var cohortKey in CohortSizeKeys)
        {
            if (source.TryGetValue(cohortKey, out var rawCohort) &&
                TryExtractIntCount(rawCohort, out var cohortVal) &&
                cohortVal < threshold)
            {
                hasSmallCohort = true;
                break;
            }
        }

        if (!hasSmallCohort &&
            parentTotalPatients > 0 &&
            source.TryGetValue("count", out var compCountRaw) &&
            source.ContainsKey("percent") &&
            TryExtractIntCount(compCountRaw, out var compCountVal) &&
            IsComplementSmall(parentTotalPatients, compCountVal, threshold))
        {
            hasSmallCohort = true;
        }

        if (hasSmallCohort)
        {
            // Suprime integralmente o sub-bloco: zera todos os inteiros (inclusive >= threshold como totalReadings/totalFiles/totalCanalsTreated),
            // zera todos os doubles e limpa mapas/listas aninhados preservando compatibilidade de chaves.
            var suppressed = new Dictionary<string, object>(source.Count + 1);
            foreach (var kv in source)
            {
                if (kv.Value is IDictionary<string, int>)
                {
                    suppressed[kv.Key] = new Dictionary<string, int>();
                }
                else if (kv.Value is IDictionary<string, Dictionary<string, int>>)
                {
                    suppressed[kv.Key] = new Dictionary<string, Dictionary<string, int>>();
                }
                else if (kv.Value is IDictionary<string, object> nestedObj)
                {
                    suppressed[kv.Key] = SuppressSmallCellsDeep(nestedObj, threshold, parentTotalPatients);
                }
                else if (kv.Value is List<Dictionary<string, object>>)
                {
                    suppressed[kv.Key] = new List<Dictionary<string, object>>();
                }
                else if (TryExtractIntCount(kv.Value, out _))
                {
                    suppressed[kv.Key] = 0;
                }
                else if (kv.Value is double or float or decimal)
                {
                    suppressed[kv.Key] = 0.0;
                }
                else
                {
                    suppressed[kv.Key] = kv.Value;
                }
            }
            suppressed["suppressed"] = true;
            return suppressed;
        }

        // Chaves específicas (inteiros e doubles) dependentes de numeradores/complementos no mesmo dicionário
        var suppressedIntKeys = new HashSet<string>(StringComparer.Ordinal);
        var suppressedDoubleKeys = new HashSet<string>(StringComparer.Ordinal);

        // Se bloodPressureStats tiver evaluatedPatients < threshold, também suprime bloodPressureReadingsTotal no nível pai
        if (source.TryGetValue("bloodPressureStats", out var bpRaw) &&
            bpRaw is IDictionary<string, object> bpDict &&
            bpDict.TryGetValue("evaluatedPatients", out var bpEvalRaw) &&
            TryExtractIntCount(bpEvalRaw, out var bpEvalCnt) &&
            bpEvalCnt < threshold)
        {
            suppressedIntKeys.Add("bloodPressureReadingsTotal");
        }

        if (source.TryGetValue("hasCurrentPain", out var painRaw) && TryExtractIntCount(painRaw, out var painCnt) && painCnt < threshold)
        {
            suppressedDoubleKeys.Add("avgPainIntensity");
        }
        if (source.TryGetValue("totalCertificates", out var certRaw) && TryExtractIntCount(certRaw, out var certCnt) && certCnt < threshold)
        {
            suppressedDoubleKeys.Add("avgRestDays");
        }
        if (source.TryGetValue("totalPlans", out var plansRaw) && TryExtractIntCount(plansRaw, out var plansCnt))
        {
            var compPlansCnt = 0;
            var hasCompletedPlans = source.TryGetValue("completedPlans", out var compPlansRaw) && TryExtractIntCount(compPlansRaw, out compPlansCnt);
            if (plansCnt < threshold ||
                (hasCompletedPlans && ((compPlansCnt > 0 && compPlansCnt < threshold) || IsComplementSmall(plansCnt, compPlansCnt, threshold))))
            {
                suppressedIntKeys.Add("completedPlans");
                suppressedDoubleKeys.Add("completionRate");
            }
            if (!hasCompletedPlans || compPlansCnt < threshold)
            {
                suppressedDoubleKeys.Add("avgDaysToComplete");
            }
            if (source.TryGetValue("approvedPlans", out var appPlansRaw) &&
                TryExtractIntCount(appPlansRaw, out var appPlansCnt) &&
                IsComplementSmall(plansCnt, appPlansCnt, threshold))
            {
                suppressedIntKeys.Add("approvedPlans");
            }
        }
        if (source.TryGetValue("totalAppointments", out var apptsRaw) && TryExtractIntCount(apptsRaw, out var apptsCnt))
        {
            if (source.TryGetValue("missedAppointments", out var missedApptsRaw) && TryExtractIntCount(missedApptsRaw, out var missedApptsCnt))
            {
                if (apptsCnt < threshold || (missedApptsCnt > 0 && missedApptsCnt < threshold) || IsComplementSmall(apptsCnt, missedApptsCnt, threshold))
                {
                    suppressedIntKeys.Add("missedAppointments");
                    suppressedDoubleKeys.Add("absenteeismRate");
                }
            }
            if (source.TryGetValue("completedAppointments", out var compApptsRaw) && TryExtractIntCount(compApptsRaw, out var compApptsCnt))
            {
                if (apptsCnt < threshold || (compApptsCnt > 0 && compApptsCnt < threshold) || IsComplementSmall(apptsCnt, compApptsCnt, threshold))
                {
                    suppressedIntKeys.Add("completedAppointments");
                    suppressedDoubleKeys.Add("completionRate");
                }
            }
            if (source.TryGetValue("cancelledAppointments", out var cancApptsRaw) &&
                TryExtractIntCount(cancApptsRaw, out var cancApptsCnt) &&
                IsComplementSmall(apptsCnt, cancApptsCnt, threshold))
            {
                suppressedIntKeys.Add("cancelledAppointments");
            }
        }
        if (source.TryGetValue("missed", out var missedRaw) && TryExtractIntCount(missedRaw, out var missedCnt))
        {
            var rowTotal = 0;
            var hasRowTotal = source.TryGetValue("total", out var rowTotalRaw) && TryExtractIntCount(rowTotalRaw, out rowTotal);
            if ((missedCnt > 0 && missedCnt < threshold) || (hasRowTotal && IsComplementSmall(rowTotal, missedCnt, threshold)))
            {
                suppressedIntKeys.Add("missed");
                suppressedDoubleKeys.Add("rate");
                suppressedDoubleKeys.Add("absenteeismRate");
            }
        }
        if (source.TryGetValue("totalEvolutions", out var evosRaw) && TryExtractIntCount(evosRaw, out var evosCnt))
        {
            var signedCnt = 0;
            var hasSigned = source.TryGetValue("signedEvolutions", out var signedRaw) && TryExtractIntCount(signedRaw, out signedCnt);
            if (evosCnt < threshold ||
                (hasSigned && ((signedCnt > 0 && signedCnt < threshold) || IsComplementSmall(evosCnt, signedCnt, threshold))))
            {
                suppressedIntKeys.Add("signedEvolutions");
                suppressedIntKeys.Add("pendingSignatures");
                suppressedDoubleKeys.Add("signedRate");
                suppressedDoubleKeys.Add("avgHoursToSign");
            }
            else if (!hasSigned || signedCnt < threshold)
            {
                suppressedDoubleKeys.Add("avgHoursToSign");
            }
        }
        if (source.TryGetValue("adherentPatients", out var adhRaw) && TryExtractIntCount(adhRaw, out var adhCnt))
        {
            var complementSmall = source.TryGetValue("totalPatients", out var totRaw) &&
                TryExtractIntCount(totRaw, out var totCnt) &&
                IsComplementSmall(totCnt, adhCnt, threshold);
            if ((adhCnt > 0 && adhCnt < threshold) || complementSmall)
            {
                suppressedIntKeys.Add("adherentPatients");
                suppressedDoubleKeys.Add("adherenceRate");
            }
        }

        var localTotalPatients = parentTotalPatients;
        if (source.TryGetValue("totalPatients", out var localTotRaw) && TryExtractIntCount(localTotRaw, out var localTotVal) && localTotVal > 0)
        {
            localTotalPatients = localTotVal;
        }

        var copy = new Dictionary<string, object>(source.Count);
        foreach (var kv in source)
        {
            if (kv.Value is IDictionary<string, int> intMap)
            {
                var isExhaustive = ExhaustivePartitionMapKeys.Contains(kv.Key);
                copy[kv.Key] = SuppressSmallCountMap(
                    intMap,
                    threshold,
                    applyComplementSuppression: isExhaustive,
                    knownTotal: isExhaustive && localTotalPatients > 0 ? localTotalPatients : null);
            }
            else if (kv.Value is IDictionary<string, Dictionary<string, int>> nestedIntMaps)
            {
                copy[kv.Key] = nestedIntMaps.ToDictionary(
                    outer => outer.Key,
                    outer => SuppressSmallCountMap(outer.Value, threshold));
            }
            else if (kv.Value is IDictionary<string, object> nestedObj)
            {
                copy[kv.Key] = SuppressSmallCellsDeep(nestedObj, threshold, localTotalPatients);
            }
            else if (kv.Value is List<Dictionary<string, object>> dictList)
            {
                copy[kv.Key] = SuppressSmallCountList(dictList, threshold, localTotalPatients);
            }
            else if (TryExtractIntCount(kv.Value, out var intVal))
            {
                var shouldZero = suppressedIntKeys.Contains(kv.Key) ||
                    (!string.Equals(kv.Key, "kAnonymityThreshold", StringComparison.Ordinal) && intVal > 0 && intVal < threshold);
                copy[kv.Key] = shouldZero ? 0 : kv.Value;
            }
            else if (kv.Value is double or float or decimal)
            {
                copy[kv.Key] = suppressedDoubleKeys.Contains(kv.Key) ? 0.0 : kv.Value;
            }
            else
            {
                copy[kv.Key] = kv.Value;
            }
        }
        return copy;
    }

    private static List<Dictionary<string, object>> SuppressSmallCountList(
        List<Dictionary<string, object>> source,
        int threshold,
        int parentTotalPatients = 0)
    {
        var result = new List<Dictionary<string, object>>(source.Count);
        foreach (var item in source)
        {
            if (item.TryGetValue("count", out var countObj) && TryExtractIntCount(countObj, out var countVal))
            {
                if (countVal < threshold) continue;
            }
            else if (item.TryGetValue("total", out var totalObj) && TryExtractIntCount(totalObj, out var totalVal))
            {
                if (totalVal < threshold) continue;
            }

            result.Add(SuppressSmallCellsDeep(item, threshold, parentTotalPatients));
        }
        return result;
    }

    /// <summary>
    /// Consolida todos os indicadores dos 5 grupos de estudos estatísticos (Epidemiológico,
    /// Associações/Risco, Longitudinal, Gestão/Fluxo e Qualidade/LGPD) + base anonimizada.
    /// </summary>
    [HttpGet("statistical-studies")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetStatisticalStudies(
        [FromQuery] DateTime? start,
        [FromQuery] DateTime? end,
        [FromQuery] Guid? clinicId)
    {
        try
        {
            if (User?.Identity?.IsAuthenticated == true &&
                !DentalClinic.Api.Infrastructure.PatientAccessGuard.IsClinicalRole(User))
            {
                return Forbid();
            }

            var dateError = ValidateReportDateRange(start, end);
            if (dateError != null) return BadRequest(new { message = dateError });

            var isPrivileged = User?.Identity?.IsAuthenticated == true &&
                               (User.IsInRole("Admin") ||
                                User.IsInRole("Coordinator") ||
                                User.IsInRole("Professor"));

            DateTime? effectiveStart = start;
            DateTime? effectiveEnd = end;
            if (!isPrivileged)
            {
                var callerId = User?.FindFirst(System.Security.Claims.ClaimTypes.NameIdentifier)?.Value
                    ?? HttpContext?.Connection?.RemoteIpAddress?.ToString()
                    ?? "anon";
                if (IsStatsRateLimited(callerId))
                {
                    return StatusCode(429, new { message = "Muitas consultas estatísticas em sequência. Aguarde um momento e tente novamente." });
                }

                // Quantiza janelas de data para meses calendário fechados para impedir ataques de diferenciação temporal
                if (effectiveStart.HasValue)
                    effectiveStart = QuantizeStartToMonthBoundaryUtc(effectiveStart.Value);
                if (effectiveEnd.HasValue)
                    effectiveEnd = QuantizeEndToMonthBoundaryUtc(effectiveEnd.Value);
            }

            var resolvedClinicId = await ResolveClinicIdAsync(clinicId);
            var payload = await _reportRepository.GetStatisticalStudiesAsync(effectiveStart, effectiveEnd, resolvedClinicId);

            if (!isPrivileged && payload != null)
            {
                var totalPatients = ExtractTotalPatients(payload);
                var redacted = new Dictionary<string, object>(payload)
                {
                    ["patientDataset"] = new List<Dictionary<string, object?>>()
                };

                // k-anonimato LGPD: quando a amostra < 5 pacientes, suprime TODOS os blocos (incluindo métricas por evento e contagem exata 1..4)
                var isKAnonSuppressed = totalPatients < StatisticalKAnonymityThreshold;
                if (isKAnonSuppressed)
                {
                    redacted["kAnonymitySuppressed"] = true;
                    redacted["kAnonymityThreshold"] = StatisticalKAnonymityThreshold;
                    redacted["epidemiological"] = new Dictionary<string, object>
                    {
                        ["totalPatients"] = 0,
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
                    if (redacted.ContainsKey("management"))
                    {
                        redacted["management"] = new Dictionary<string, object>
                        {
                            ["suppressed"] = true,
                            ["productivityByStudent"] = new List<Dictionary<string, object>>(),
                            ["productivityByProfessor"] = new List<Dictionary<string, object>>(),
                            ["referrals"] = new Dictionary<string, object> { ["suppressed"] = true }
                        };
                    }
                    if (redacted.ContainsKey("quality"))
                    {
                        redacted["quality"] = new Dictionary<string, object>
                        {
                            ["suppressed"] = true,
                            ["completeness"] = new Dictionary<string, object> { ["suppressed"] = true },
                            ["governance"] = new Dictionary<string, object> { ["suppressed"] = true },
                            ["lgpd"] = new Dictionary<string, object> { ["suppressed"] = true },
                            ["attachments"] = new Dictionary<string, object> { ["suppressed"] = true },
                            ["audit"] = new Dictionary<string, object>
                            {
                                ["suppressed"] = true,
                                ["topEditors"] = new List<Dictionary<string, object>>()
                            }
                        };
                    }
                }
                else
                {
                    // Mesmo com amostra >= 5, aplica supressão profunda de células pequenas (< 5) e supressão complementar
                    redacted["kAnonymityThreshold"] = StatisticalKAnonymityThreshold;
                    if (redacted.TryGetValue("epidemiological", out var rawEpi) &&
                        rawEpi is IDictionary<string, object> epiDict)
                    {
                        redacted["epidemiological"] = SuppressSmallCellsDeep(epiDict, StatisticalKAnonymityThreshold, totalPatients);
                    }
                    if (redacted.TryGetValue("clinicalAssociations", out var rawAssoc) &&
                        rawAssoc is IDictionary<string, object> assocDict)
                    {
                        redacted["clinicalAssociations"] = SuppressSmallCellsDeep(assocDict, StatisticalKAnonymityThreshold, totalPatients);
                    }
                    if (redacted.TryGetValue("longitudinal", out var rawLong) &&
                        rawLong is IDictionary<string, object> longDict)
                    {
                        redacted["longitudinal"] = SuppressSmallCellsDeep(longDict, StatisticalKAnonymityThreshold, totalPatients);
                    }
                    if (redacted.TryGetValue("management", out var rawMgmt) &&
                        rawMgmt is IDictionary<string, object> mgmt)
                    {
                        var mgmtCopy = new Dictionary<string, object>(mgmt)
                        {
                            ["productivityByStudent"] = new List<Dictionary<string, object>>(),
                            ["productivityByProfessor"] = new List<Dictionary<string, object>>()
                        };
                        redacted["management"] = SuppressSmallCellsDeep(mgmtCopy, StatisticalKAnonymityThreshold, totalPatients);
                    }
                    if (redacted.TryGetValue("quality", out var rawQuality) &&
                        rawQuality is IDictionary<string, object> quality)
                    {
                        var qualityCopy = new Dictionary<string, object>(quality);
                        if (qualityCopy.TryGetValue("audit", out var rawAudit) &&
                            rawAudit is IDictionary<string, object> audit)
                        {
                            qualityCopy["audit"] = new Dictionary<string, object>(audit)
                            {
                                ["topEditors"] = new List<Dictionary<string, object>>()
                            };
                        }
                        redacted["quality"] = SuppressSmallCellsDeep(qualityCopy, StatisticalKAnonymityThreshold, totalPatients);
                    }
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
