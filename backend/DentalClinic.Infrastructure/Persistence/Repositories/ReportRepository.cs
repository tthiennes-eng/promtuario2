using System.Globalization;
using System.Text.Json;
using System.Text.RegularExpressions;
using DentalClinic.Core.Common;
using DentalClinic.Core.Domain.Repositories;
using DentalClinic.Core.Domain.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Caching.Memory;
using Microsoft.Extensions.Logging;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

/// <summary>
/// Implementação do repositório de relatórios e indicadores utilizando dados reais do Banco de Dados.
/// </summary>
public class ReportRepository : IReportRepository
{
    private readonly ApplicationDbContext _context;
    private readonly IMemoryCache? _cache;
    private readonly ILogger<ReportRepository>? _logger;

    public ReportRepository(
        ApplicationDbContext context,
        IMemoryCache? cache = null,
        ILogger<ReportRepository>? logger = null)
    {
        _context = context;
        _cache = cache;
        _logger = logger;
    }

    /// <summary>
    /// Normaliza um intervalo de datas para consulta em UTC de forma inclusiva no dia final
    /// quando o horário final for 00:00:00 (UTC ou horário de Brasília) ou igual ao início,
    /// sem expandir indevidamente para +1 mês.
    /// </summary>
    public static (DateTime StartUtc, DateTime EndUtc, bool IsEmpty) NormalizeInclusiveRange(DateTime start, DateTime end)
    {
        var startUtc = NormalizeUtc(start);
        var endUtc = NormalizeUtc(end);

        if (BrazilTimeHelper.IsBrazilMidnight(endUtc) && endUtc >= startUtc)
        {
            var endBrazilDate = BrazilTimeHelper.ToBrazilTime(endUtc).Date;
            endUtc = BrazilTimeHelper.BrazilDateToUtcEndInclusive(endBrazilDate);
        }
        else if (endUtc.TimeOfDay == TimeSpan.Zero && endUtc.Date >= startUtc.Date)
        {
            endUtc = endUtc.Date.AddDays(1).AddTicks(-1);
        }
        else if (endUtc == startUtc)
        {
            endUtc = endUtc.Date.AddDays(1).AddTicks(-1);
        }

        if (endUtc < startUtc)
        {
            return (startUtc, endUtc, true);
        }

        return (startUtc, endUtc, false);
    }

    public async Task<DashboardStats> GetDashboardStatsAsync()
    {
        var totalPatients = await _context.Patients.AsNoTracking().CountAsync(p => p.IsActive);

        var todayBrazil = BrazilTimeHelper.ToBrazilTime(DateTime.UtcNow).Date;
        var todayStartUtc = BrazilTimeHelper.BrazilDateToUtcStart(todayBrazil);
        var tomorrowStartUtc = BrazilTimeHelper.BrazilDateToUtcStart(todayBrazil.AddDays(1));
        var firstDayOfMonthUtc = BrazilTimeHelper.BrazilDateToUtcStart(new DateTime(todayBrazil.Year, todayBrazil.Month, 1));

        var appointmentsToday = await _context.Appointments
            .AsNoTracking()
            .CountAsync(a => a.StartTime >= todayStartUtc && a.StartTime < tomorrowStartUtc
                && a.Status != AppointmentStatus.Cancelled
                && a.Status != AppointmentStatus.NoShow
                && a.Status != AppointmentStatus.Missed);

        var proceduresThisMonth = await _context.Set<TreatmentItem>()
            .AsNoTracking()
            .CountAsync(i => i.Status == TreatmentItemStatus.Completed && (i.UpdatedAt ?? i.CreatedAt) >= firstDayOfMonthUtc);

        var pendingAlerts = await _context.Evolutions
            .AsNoTracking()
            .CountAsync(e => !e.IsSignedByProfessor && e.Patient != null && e.Patient.IsActive);

        // Consulta única dos últimos 6 meses em vez de 6 CountAsync sequenciais (LOW-02)
        var firstMonthBrazil = new DateTime(todayBrazil.Year, todayBrazil.Month, 1).AddMonths(-5);
        var rangeStartUtc = BrazilTimeHelper.BrazilDateToUtcStart(firstMonthBrazil);
        var rangeEndUtc = BrazilTimeHelper.BrazilDateToUtcStart(new DateTime(todayBrazil.Year, todayBrazil.Month, 1).AddMonths(1));

        var completedStartTimes = await _context.Appointments
            .AsNoTracking()
            .Where(a => a.StartTime >= rangeStartUtc && a.StartTime < rangeEndUtc && a.Status == AppointmentStatus.Completed)
            .Select(a => a.StartTime)
            .ToListAsync();

        var monthCounts = completedStartTimes
            .Select(t => BrazilTimeHelper.ToBrazilTime(t))
            .GroupBy(b => (b.Year, b.Month))
            .ToDictionary(g => g.Key, g => g.Count());

        var growthData = new List<MonthlyGrowth>(6);
        for (int i = 5; i >= 0; i--)
        {
            var monthDate = new DateTime(todayBrazil.Year, todayBrazil.Month, 1).AddMonths(-i);
            var count = monthCounts.GetValueOrDefault((monthDate.Year, monthDate.Month), 0);
            growthData.Add(new MonthlyGrowth(monthDate.ToString("MMM", CultureInfo.GetCultureInfo("pt-BR")), count));
        }

        return new DashboardStats(
            totalPatients,
            appointmentsToday,
            proceduresThisMonth,
            pendingAlerts,
            growthData
        );
    }

    public async Task<IEnumerable<ProductionReport>> GetProductionByProfessionalAsync(DateTime start, DateTime end)
    {
        var (startUtc, endUtc, isEmpty) = NormalizeInclusiveRange(start, end);
        if (isEmpty) return Array.Empty<ProductionReport>();

        // Agrupa por ProfessorId + Nome para não mesclar docentes homônimos (LOW-02)
        var report = await _context.Evolutions
            .AsNoTracking()
            .Where(e => e.CreatedAt >= startUtc && e.CreatedAt <= endUtc && e.IsSignedByProfessor)
            .GroupBy(e => new { e.ProfessorId, Name = e.Professor.Name })
            .Select(g => new ProductionReport(
                g.Key.Name,
                "Professor",
                g.Count(),
                0
            ))
            .ToListAsync();

        return report;
    }

    public async Task<ClinicMetricsReport> GetClinicMetricsAsync(DateTime start, DateTime end, Guid? clinicId)
    {
        var (startUtc, endUtc, isEmpty) = NormalizeInclusiveRange(start, end);
        if (isEmpty)
        {
            return new ClinicMetricsReport(0, 0.0, 0.0, new List<SpecialtyProductionDto>());
        }

        var apptsQuery = _context.Appointments
            .AsNoTracking()
            .Where(a => a.StartTime >= startUtc && a.StartTime <= endUtc);

        if (clinicId.HasValue && clinicId.Value != Guid.Empty)
            apptsQuery = apptsQuery.Where(a => a.ClinicId == clinicId.Value);

        var appointments = await apptsQuery.ToListAsync();
        var clinics = await _context.Clinics.AsNoTracking().ToListAsync();
        var clinicMap = clinics.ToDictionary(c => c.Id, c => c.Name);

        var totalAppointments = appointments.Count;
        var effectiveAppointments = appointments.Count(a => a.Status != AppointmentStatus.Cancelled);
        var completed = appointments.Count(a => a.Status == AppointmentStatus.Completed);
        var absent = appointments.Count(a => a.Status == AppointmentStatus.NoShow || a.Status == AppointmentStatus.Missed);

        // Exclui cancelados do denominador da taxa de ocupação/efetivação (MED-07)
        var occupancyRate = effectiveAppointments > 0 ? Math.Round(completed * 100.0 / effectiveAppointments, 1) : 0.0;
        var absenceRate = effectiveAppointments > 0 ? Math.Round(absent * 100.0 / effectiveAppointments, 1) : 0.0;

        var byClinic = appointments
            .GroupBy(a => a.ClinicId)
            .Select(g =>
            {
                var groupTotal = g.Count();
                var groupEffective = g.Count(a => a.Status != AppointmentStatus.Cancelled);
                var groupCompleted = g.Count(a => a.Status == AppointmentStatus.Completed);
                var name = clinicMap.TryGetValue(g.Key, out var n) ? n : "Clínica Geral";
                return new SpecialtyProductionDto(
                    name,
                    groupTotal,
                    groupEffective > 0 ? Math.Round(groupCompleted * 100.0 / groupEffective, 1) : 0.0
                );
            })
            .OrderByDescending(s => s.AppointmentCount)
            .ToList();

        int completedItems;
        if (clinicId.HasValue && clinicId.Value != Guid.Empty)
        {
            // Quando filtrado por clínica, contabiliza procedimentos/evoluções concluídas na própria clínica (MED-07)
            var clinicEvolutions = await _context.Evolutions
                .AsNoTracking()
                .CountAsync(e => e.ClinicId == clinicId.Value && e.CreatedAt >= startUtc && e.CreatedAt <= endUtc);
            completedItems = Math.Max(completed, clinicEvolutions);
        }
        else
        {
            completedItems = await _context.Set<TreatmentItem>()
                .AsNoTracking()
                .CountAsync(i =>
                    i.Status == TreatmentItemStatus.Completed &&
                    (i.UpdatedAt ?? i.CreatedAt) >= startUtc &&
                    (i.UpdatedAt ?? i.CreatedAt) <= endUtc);
        }

        return new ClinicMetricsReport(
            completedItems > 0 ? completedItems : completed,
            occupancyRate,
            absenceRate,
            byClinic
        );
    }

    public async Task<List<AcademicProductionItemDto>> GetAcademicProductionAsync(DateTime start, DateTime end, Guid? clinicId)
    {
        var (startUtc, endUtc, isEmpty) = NormalizeInclusiveRange(start, end);
        if (isEmpty)
        {
            return new List<AcademicProductionItemDto>();
        }

        var apptsQuery = _context.Appointments
            .AsNoTracking()
            .Where(a => a.StartTime >= startUtc && a.StartTime <= endUtc);
        if (clinicId.HasValue && clinicId.Value != Guid.Empty)
            apptsQuery = apptsQuery.Where(a => a.ClinicId == clinicId.Value);

        var appointments = await SafeLoadAsync(() => apptsQuery.ToListAsync());

        var evosQuery = _context.Evolutions
            .AsNoTracking()
            .Include(e => e.Student)
            .Include(e => e.Professor)
            .Where(e => e.CreatedAt >= startUtc && e.CreatedAt <= endUtc);
        if (clinicId.HasValue && clinicId.Value != Guid.Empty)
            evosQuery = evosQuery.Where(e => e.ClinicId == clinicId.Value);

        var evolutions = await SafeLoadAsync(() => evosQuery.ToListAsync());

        var buckets = new Dictionary<string, (string Name, string Role, int TotalAppts, int DoneAppts, int SignedEvos, int PendingEvos, int DoneProcs)>(
            StringComparer.OrdinalIgnoreCase);

        void AddEntry(string? rawName, string role, int totalAppt = 0, int doneAppt = 0, int signedEvo = 0, int pendingEvo = 0, int doneProc = 0)
        {
            var name = rawName?.Trim();
            if (string.IsNullOrWhiteSpace(name) ||
                string.Equals(name, "Não informado", StringComparison.OrdinalIgnoreCase) ||
                string.Equals(name, "Não atribuído", StringComparison.OrdinalIgnoreCase))
            {
                return;
            }
            var key = $"{role}:{name}";
            buckets.TryGetValue(key, out var cur);
            if (string.IsNullOrEmpty(cur.Name)) cur.Name = name;
            cur.Role = role;
            cur.TotalAppts += totalAppt;
            cur.DoneAppts += doneAppt;
            cur.SignedEvos += signedEvo;
            cur.PendingEvos += pendingEvo;
            cur.DoneProcs += doneProc;
            buckets[key] = cur;
        }

        foreach (var appt in appointments)
        {
            var isCompleted = appt.Status == AppointmentStatus.Completed;
            var procCount = isCompleted && !string.IsNullOrWhiteSpace(appt.ProcedureName) ? 1 : 0;
            AddEntry(appt.StudentName, "Aluno", totalAppt: 1, doneAppt: isCompleted ? 1 : 0, doneProc: procCount);
            AddEntry(appt.ProfessorName, "Professor", totalAppt: 1, doneAppt: isCompleted ? 1 : 0, doneProc: procCount);
        }

        static bool IsStudentUser(User? user) =>
            user != null && ((user.Roles != null && user.Roles.Contains(UserRole.Student)) || user.Role == UserRole.Student);

        static bool IsSupervisorUser(User? user) =>
            user != null &&
            ((user.Roles != null && user.Roles.Any(r => r is UserRole.Professor or UserRole.Coordinator or UserRole.Admin))
             || user.Role is UserRole.Professor or UserRole.Coordinator or UserRole.Admin);

        static bool IsUnassignedStudentEvolution(Evolution evo) =>
            !evo.IsSignedByProfessor &&
            (evo.ProfessorId == Guid.Empty || (evo.ProfessorId == evo.StudentId && !IsSupervisorUser(evo.Student)));

        foreach (var evo in evolutions)
        {
            var signed = evo.IsSignedByProfessor ? 1 : 0;
            var pending = evo.IsSignedByProfessor ? 0 : 1;
            if (evo.Student != null && IsStudentUser(evo.Student))
            {
                var studentLabel = !string.IsNullOrWhiteSpace(evo.ResponsiblePair)
                    ? evo.ResponsiblePair
                    : evo.Student.Name;
                AddEntry(studentLabel, "Aluno", signedEvo: signed, pendingEvo: pending);
            }
            if (evo.Professor != null && !IsUnassignedStudentEvolution(evo))
            {
                AddEntry(evo.Professor.Name, "Professor", signedEvo: signed, pendingEvo: pending);
            }
        }

        return buckets.Values
            .Select(v => new AcademicProductionItemDto(
                v.Name,
                v.Role,
                v.TotalAppts,
                v.DoneAppts,
                v.SignedEvos,
                v.PendingEvos,
                v.DoneProcs > 0 ? v.DoneProcs : v.SignedEvos))
            .OrderByDescending(x => x.CompletedAppointments + x.SignedEvolutions)
            .ThenBy(x => x.PersonName)
            .ToList();
    }

    private const int StatsLockStripeCount = 16;
    private static readonly SemaphoreSlim[] StatsLoadLocks =
        Enumerable.Range(0, StatsLockStripeCount).Select(_ => new SemaphoreSlim(1, 1)).ToArray();

    private static SemaphoreSlim GetStatsLock(string key) =>
        StatsLoadLocks[(int)((uint)StringComparer.Ordinal.GetHashCode(key) % StatsLockStripeCount)];

    public async Task<Dictionary<string, object>> GetStatisticalStudiesAsync(DateTime? start, DateTime? end, Guid? clinicId)
    {
        DateTime? startUtc = start.HasValue ? NormalizeUtc(start.Value) : null;
        DateTime? endUtc = end.HasValue ? NormalizeUtc(end.Value) : null;
        if (endUtc.HasValue)
        {
            if (BrazilTimeHelper.IsBrazilMidnight(endUtc.Value) && (!startUtc.HasValue || endUtc.Value >= startUtc.Value))
            {
                var endBrazilDate = BrazilTimeHelper.ToBrazilTime(endUtc.Value).Date;
                endUtc = BrazilTimeHelper.BrazilDateToUtcEndInclusive(endBrazilDate);
            }
            else if (endUtc.Value.TimeOfDay == TimeSpan.Zero && (!startUtc.HasValue || endUtc.Value.Date >= startUtc.Value.Date))
            {
                endUtc = endUtc.Value.Date.AddDays(1).AddTicks(-1);
            }
        }

        // Precisão até segundos em UTC evita colisão entre janelas de fuso Brasília (ex.: 02:59:59Z) e UTC (23:59:59Z)
        var cacheKey = $"stats:v5:{startUtc?.ToString("yyyyMMddHHmmss") ?? "all"}:{endUtc?.ToString("yyyyMMddHHmmss") ?? "all"}:{clinicId?.ToString() ?? "all"}";
        if (_cache != null && _cache.TryGetValue(cacheKey, out Dictionary<string, object>? cached) && cached != null)
        {
            return cached;
        }

        var statsLock = GetStatsLock(cacheKey);
        await statsLock.WaitAsync();
        try
        {
            if (_cache != null && _cache.TryGetValue(cacheKey, out cached) && cached != null)
            {
                return cached;
            }
            return await ComputeStatisticalStudiesInternalAsync(startUtc, endUtc, clinicId, cacheKey);
        }
        finally
        {
            statsLock.Release();
        }
    }

    private async Task<Dictionary<string, object>> ComputeStatisticalStudiesInternalAsync(
        DateTime? startUtc,
        DateTime? endUtc,
        Guid? clinicId,
        string cacheKey)
    {
        var hadLoadError = false;
        void MarkLoadError() => hadLoadError = true;

        var clinics = await SafeLoadAsync(() => _context.Clinics.AsNoTracking().ToListAsync(), MarkLoadError);

        // Aplica filtros de data e clínica diretamente no SQL antes de materializar
        var filteredAppointments = await SafeLoadAsync(() =>
        {
            var q = _context.Appointments.AsNoTracking().AsQueryable();
            if (startUtc.HasValue) q = q.Where(a => a.StartTime >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(a => a.StartTime <= endUtc.Value);
            if (clinicId.HasValue) q = q.Where(a => a.ClinicId == clinicId.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        var filteredEvolutions = await SafeLoadAsync(() =>
        {
            var q = _context.Evolutions.AsNoTracking()
                .Include(e => e.Student)
                .Include(e => e.Professor)
                .Include(e => e.Clinic)
                .AsQueryable();
            if (startUtc.HasValue) q = q.Where(e => e.CreatedAt >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(e => e.CreatedAt <= endUtc.Value);
            if (clinicId.HasValue) q = q.Where(e => e.ClinicId == clinicId.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        var filteredPrescriptions = await SafeLoadAsync(() =>
        {
            var q = _context.Prescriptions.AsNoTracking().AsQueryable();
            if (startUtc.HasValue) q = q.Where(p => p.CreatedAt >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(p => p.CreatedAt <= endUtc.Value);
            if (clinicId.HasValue) q = q.Where(p => p.ClinicId == clinicId.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        var filteredCertificates = await SafeLoadAsync(() =>
        {
            var q = _context.Certificates.AsNoTracking().AsQueryable();
            if (startUtc.HasValue) q = q.Where(c => c.CreatedAt >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(c => c.CreatedAt <= endUtc.Value);
            if (clinicId.HasValue) q = q.Where(c => c.ClinicId == clinicId.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        var filteredWaitList = await SafeLoadAsync(() =>
        {
            var q = _context.WaitListEntries.AsNoTracking().AsQueryable();
            if (startUtc.HasValue) q = q.Where(w => w.CreatedAt >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(w => w.CreatedAt <= endUtc.Value);
            if (clinicId.HasValue) q = q.Where(w => w.ClinicId == clinicId.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        // Quando filtrado por clínica, restringe os IDs de pacientes ANTES de consultar as demais tabelas (HIGH-15)
        List<Guid>? clinicScopedIds = null;
        if (clinicId.HasValue)
        {
            clinicScopedIds = filteredAppointments.Select(a => a.PatientId)
                .Concat(filteredEvolutions.Select(e => e.PatientId))
                .Concat(filteredPrescriptions.Select(p => p.PatientId))
                .Concat(filteredCertificates.Select(c => c.PatientId))
                .Concat(filteredWaitList.Select(w => w.PatientId))
                .Distinct()
                .ToList();
        }

        var periodPlans = await SafeLoadAsync(() =>
        {
            if (clinicScopedIds != null && clinicScopedIds.Count == 0)
                return Task.FromResult(new List<TreatmentPlan>());
            var q = _context.TreatmentPlans.AsNoTracking().Include(p => p.Items).AsQueryable();
            if (clinicScopedIds != null) q = q.Where(p => clinicScopedIds.Contains(p.PatientId));
            if (startUtc.HasValue) q = q.Where(p => p.CreatedAt >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(p => p.CreatedAt <= endUtc.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        var periodOdontograms = await SafeLoadAsync(() =>
        {
            if (clinicScopedIds != null && clinicScopedIds.Count == 0)
                return Task.FromResult(new List<Odontogram>());
            var q = _context.Odontograms.AsNoTracking().AsQueryable();
            if (clinicScopedIds != null) q = q.Where(o => clinicScopedIds.Contains(o.PatientId));
            if (startUtc.HasValue) q = q.Where(o => (o.UpdatedAt ?? o.CreatedAt) >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(o => (o.UpdatedAt ?? o.CreatedAt) <= endUtc.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        var periodClinicalSheets = await SafeLoadAsync(async () =>
        {
            if (clinicScopedIds != null && clinicScopedIds.Count == 0)
                return new List<ClinicalSheetRecord>();

            if (_context.Database.IsNpgsql())
            {
                // Carrega apenas a 1ª e a última versão por (paciente_id, tipo) no período para evitar OOM com JSONB histórico (HIGH-15)
                var sqlQuery = _context.ClinicalSheets
                    .FromSqlInterpolated($@"
                        SELECT id, paciente_id, tipo, dados_json, versao, criado_por, dupla_responsavel, criado_em, atualizado_em
                        FROM (
                            SELECT f.*,
                                   ROW_NUMBER() OVER (PARTITION BY f.paciente_id, LOWER(TRIM(f.tipo)) ORDER BY f.versao ASC, f.criado_em ASC) AS rn_asc,
                                   ROW_NUMBER() OVER (PARTITION BY f.paciente_id, LOWER(TRIM(f.tipo)) ORDER BY f.versao DESC, f.criado_em DESC) AS rn_desc
                            FROM prontuario_fichas f
                            WHERE ({startUtc}::timestamptz IS NULL OR f.criado_em >= {startUtc})
                              AND ({endUtc}::timestamptz IS NULL OR f.criado_em <= {endUtc})
                        ) sub
                        WHERE rn_asc = 1 OR rn_desc = 1")
                    .AsNoTracking();
                if (clinicScopedIds != null)
                {
                    sqlQuery = sqlQuery.Where(s => clinicScopedIds.Contains(s.PatientId));
                }
                return await sqlQuery.OrderBy(s => s.Version).ThenBy(s => s.CreatedAt).ToListAsync();
            }

            var q = _context.ClinicalSheets.AsNoTracking().AsQueryable();
            if (clinicScopedIds != null) q = q.Where(s => clinicScopedIds.Contains(s.PatientId));
            if (startUtc.HasValue) q = q.Where(s => s.CreatedAt >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(s => s.CreatedAt <= endUtc.Value);
            return await q.OrderBy(s => s.Version).ThenBy(s => s.CreatedAt).ToListAsync();
        }, MarkLoadError);

        var periodLegacyAnamneses = await SafeLoadAsync(() =>
        {
            if (clinicScopedIds != null && clinicScopedIds.Count == 0)
                return Task.FromResult(new List<Anamnese>());
            var q = _context.Anamneses.AsNoTracking().AsQueryable();
            if (clinicScopedIds != null) q = q.Where(a => clinicScopedIds.Contains(a.PatientId));
            if (startUtc.HasValue) q = q.Where(a => a.CreatedAt >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(a => a.CreatedAt <= endUtc.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        var periodAnexos = await SafeLoadAsync(() =>
        {
            if (clinicScopedIds != null && clinicScopedIds.Count == 0)
                return Task.FromResult(new List<Anexo>());
            var q = _context.Anexos.AsNoTracking().AsQueryable();
            if (clinicScopedIds != null) q = q.Where(a => clinicScopedIds.Contains(a.PacienteId));
            if (startUtc.HasValue) q = q.Where(a => a.CreatedAt >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(a => a.CreatedAt <= endUtc.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        var periodAttachments = await SafeLoadAsync(() =>
        {
            if (clinicScopedIds != null && clinicScopedIds.Count == 0)
                return Task.FromResult(new List<Attachment>());
            var q = _context.Attachments.AsNoTracking().AsQueryable();
            if (clinicScopedIds != null) q = q.Where(a => clinicScopedIds.Contains(a.PatientId));
            if (startUtc.HasValue) q = q.Where(a => a.UploadDate >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(a => a.UploadDate <= endUtc.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        var periodChangeLogs = await SafeLoadAsync(() =>
        {
            if (clinicScopedIds != null && clinicScopedIds.Count == 0)
                return Task.FromResult(new List<PatientChangeLog>());
            var q = _context.PatientChangeLogs.AsNoTracking().AsQueryable();
            if (clinicScopedIds != null) q = q.Where(l => clinicScopedIds.Contains(l.PatientId));
            if (startUtc.HasValue) q = q.Where(l => l.Timestamp >= startUtc.Value);
            if (endUtc.HasValue) q = q.Where(l => l.Timestamp <= endUtc.Value);
            return q.ToListAsync();
        }, MarkLoadError);

        // Escopo de pacientes: respeita clínica e/ou período selecionado (exclui pacientes inativos/anonimizados)
        var patients = await SafeLoadAsync(() =>
        {
            if (clinicScopedIds != null)
            {
                if (clinicScopedIds.Count == 0)
                    return Task.FromResult(new List<Patient>());
                return _context.Patients.AsNoTracking().Where(p => p.IsActive && clinicScopedIds.Contains(p.Id)).ToListAsync();
            }

            if (startUtc.HasValue || endUtc.HasValue)
            {
                var activeIds = filteredAppointments.Select(a => a.PatientId)
                    .Concat(filteredEvolutions.Select(e => e.PatientId))
                    .Concat(filteredPrescriptions.Select(p => p.PatientId))
                    .Concat(filteredCertificates.Select(c => c.PatientId))
                    .Concat(filteredWaitList.Select(w => w.PatientId))
                    .Concat(periodPlans.Select(p => p.PatientId))
                    .Concat(periodOdontograms.Select(o => o.PatientId))
                    .Concat(periodClinicalSheets.Select(s => s.PatientId))
                    .Concat(periodLegacyAnamneses.Select(a => a.PatientId))
                    .Concat(periodAnexos.Select(a => a.PacienteId))
                    .Concat(periodAttachments.Select(a => a.PatientId))
                    .Distinct()
                    .ToList();

                return _context.Patients.AsNoTracking().Where(p =>
                    p.IsActive &&
                    (activeIds.Contains(p.Id) ||
                     ((!startUtc.HasValue || p.CreatedAt >= startUtc.Value) &&
                      (!endUtc.HasValue || p.CreatedAt <= endUtc.Value)))
                ).ToListAsync();
            }

            return _context.Patients.AsNoTracking().Where(p => p.IsActive).ToListAsync();
        }, MarkLoadError);

        var scopedPatientIds = patients.Select(p => p.Id).ToHashSet();
        var scopedPatients = patients;

        // Exclui registros de pacientes inativos/anonimizados das 5 coleções carregadas antes do escopo de pacientes
        filteredAppointments = filteredAppointments.Where(a => scopedPatientIds.Contains(a.PatientId)).ToList();
        filteredEvolutions = filteredEvolutions.Where(e => scopedPatientIds.Contains(e.PatientId)).ToList();
        filteredPrescriptions = filteredPrescriptions.Where(p => scopedPatientIds.Contains(p.PatientId)).ToList();
        filteredCertificates = filteredCertificates.Where(c => scopedPatientIds.Contains(c.PatientId)).ToList();
        filteredWaitList = filteredWaitList.Where(w => scopedPatientIds.Contains(w.PatientId)).ToList();

        var filteredPlans = periodPlans.Where(p => scopedPatientIds.Contains(p.PatientId)).ToList();
        var odontograms = periodOdontograms.Where(o => scopedPatientIds.Contains(o.PatientId)).ToList();
        var clinicalSheets = periodClinicalSheets.Where(s => scopedPatientIds.Contains(s.PatientId)).ToList();
        var legacyAnamneses = periodLegacyAnamneses.Where(a => scopedPatientIds.Contains(a.PatientId)).ToList();
        var filteredAnexos = periodAnexos.Where(a => scopedPatientIds.Contains(a.PacienteId)).ToList();
        var filteredAttachments = periodAttachments.Where(a => scopedPatientIds.Contains(a.PatientId)).ToList();
        var filteredChangeLogs = periodChangeLogs.Where(l => scopedPatientIds.Contains(l.PatientId)).ToList();

        var clinicNames = clinics.ToDictionary(c => c.Id, c => c.Name);

        // Agrupa fichas clínicas por paciente e tipo
        var sheetsByPatientAndType = clinicalSheets
            .GroupBy(s => (s.PatientId, Type: s.SheetType.Trim().ToLowerInvariant()))
            .ToDictionary(g => g.Key, g => g.OrderBy(x => x.Version).ThenBy(x => x.CreatedAt).ToList());

        var legacyAnamneseByPatient = legacyAnamneses
            .GroupBy(a => a.PatientId)
            .ToDictionary(g => g.Key, g => g.OrderByDescending(x => x.CreatedAt).First());

        var latestOdontogramByPatient = odontograms
            .GroupBy(o => o.PatientId)
            .ToDictionary(g => g.Key, g => g.OrderByDescending(x => x.UpdatedAt ?? x.CreatedAt).First());

        var attachmentsCountByPatient = new Dictionary<Guid, int>();
        var attachmentsByType = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        foreach (var a in filteredAnexos)
        {
            attachmentsCountByPatient[a.PacienteId] = attachmentsCountByPatient.GetValueOrDefault(a.PacienteId) + 1;
            var t = string.IsNullOrWhiteSpace(a.Tipo) ? "Outro" : a.Tipo.Trim();
            attachmentsByType[t] = attachmentsByType.GetValueOrDefault(t) + 1;
        }
        foreach (var a in filteredAttachments)
        {
            attachmentsCountByPatient[a.PatientId] = attachmentsCountByPatient.GetValueOrDefault(a.PatientId) + 1;
            var t = string.IsNullOrWhiteSpace(a.FileType) ? "Outro" : a.FileType.Trim();
            attachmentsByType[t] = attachmentsByType.GetValueOrDefault(t) + 1;
        }

        // =========================================================================
        // 1. ESTUDO EPIDEMIOLÓGICO DESCRITIVO
        // =========================================================================
        var now = DateTime.UtcNow;
        var ages = new List<double>();
        var ageGroups = new Dictionary<string, int>
        {
            ["0-5 anos"] = 0,
            ["6-11 anos"] = 0,
            ["12-17 anos"] = 0,
            ["18-29 anos"] = 0,
            ["30-49 anos"] = 0,
            ["50-64 anos"] = 0,
            ["65+ anos"] = 0,
        };
        var genderDistribution = new Dictionary<string, int>();
        var cityDistribution = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

        foreach (var p in scopedPatients)
        {
            var age = ComputeAge(p.BirthDate, now);
            if (age >= 0 && age <= 120)
            {
                ages.Add(age);
                var group = AgeGroupLabel(age);
                ageGroups[group] = ageGroups.GetValueOrDefault(group) + 1;
            }

            var gLabel = NormalizeGender(p.Gender);
            genderDistribution[gLabel] = genderDistribution.GetValueOrDefault(gLabel) + 1;

            var city = string.IsNullOrWhiteSpace(p.Address?.City) ? "Não informada" : p.Address!.City.Trim();
            cityDistribution[city] = cityDistribution.GetValueOrDefault(city) + 1;
        }

        // Odontograma / CPO-D (critério OMS: no máximo 1 contagem por dente único por paciente)
        var conditionCounts = new Dictionary<string, int>();
        var toothCounts = new Dictionary<int, int>();
        var cpodValues = new List<double>();

        // Acumuladores de todas as fichas clínicas
        var comorbiditiesCount = new Dictionary<string, int>();
        var odontogramAdditionalFindings = new Dictionary<string, int>();
        var occlusalFindings = new Dictionary<string, int>();
        var extraoralFindings = new Dictionary<string, int>();
        var intraoralSoftTissue = new Dictionary<string, int>();
        var intraoralDental = new Dictionary<string, int>();
        var intraoralPocketDepths = new List<double>();
        int intraoralEvaluatedPatients = 0;

        // Pressão Arterial detalhada
        int totalBloodPressureReadings = 0;
        int bpEvaluatedPatients = 0;
        int bpNormalReadings = 0;
        int bpElevatedReadings = 0;
        int bpHypertensivePatients = 0;
        var bpSystolicValues = new List<double>();
        var bpDiastolicValues = new List<double>();
        var bpPulseValues = new List<double>();

        // Perfil estendido da Anamnese
        int anamUsesContMed = 0;
        int anamUsesNonContMed = 0;
        int anamUnderMedTreat = 0;
        int anamStressPatients = 0;
        int anamPainPatients = 0;
        int anamDryMouthPatients = 0;
        var anamPainIntensities = new List<double>();
        var anamPainTypes = new Dictionary<string, int>();
        var anamDentalGingival = new Dictionary<string, int>();
        var anamPlaqueRetention = new Dictionary<string, int>();
        var anamOralHygiene = new Dictionary<string, int>();
        var anamApplianceProsthesis = new Dictionary<string, int>();
        var anamStressSymptoms = new Dictionary<string, int>();

        // Periograma estendido (além de IPV/ISG)
        int perioEvaluatedPatients = 0;
        var perioExamTypes = new Dictionary<string, int>();
        var perioProbingDepths = new List<double>();
        var perioMaxProbingDepths = new List<double>();
        var perioRecessions = new List<double>();
        var perioNicValues = new List<double>();
        int perioPockets4mm = 0;
        int perioPockets6mm = 0;
        int perioSuppurationPatients = 0;
        int perioMobilityPatients = 0;
        var perioMobilityBreakdown = new Dictionary<string, int>();
        int perioFurcationPatients = 0;
        var perioFurcationBreakdown = new Dictionary<string, int>();

        // Endodontia
        int endoEvaluatedPatients = 0;
        var endoPulpar = new Dictionary<string, int>();
        var endoPeriapical = new Dictionary<string, int>();
        var endoIndicated = new Dictionary<string, int>();
        var endoRadiographic = new Dictionary<string, int>();
        var endoVitality = new Dictionary<string, int>();
        int endoTotalCanals = 0;
        int endoTotalInterventions = 0;

        // PPR
        int pprEvaluatedPatients = 0;
        var pprKennedy = new Dictionary<string, int>();
        var pprArches = new Dictionary<string, int>();
        var pprPreparations = new Dictionary<string, int>();
        int pprDirectRetainers = 0;
        int pprIndirectRetainers = 0;
        int pprGuidePlanes = 0;

        // DTM riscos + tratamentos + cor
        var dtmRisks = new Dictionary<string, Dictionary<string, int>>
        {
            ["carie"] = new() { ["baixo"] = 0, ["moderado"] = 0, ["alto"] = 0 },
            ["oclusal"] = new() { ["baixo"] = 0, ["moderado"] = 0, ["alto"] = 0 },
            ["dtm"] = new() { ["baixo"] = 0, ["moderado"] = 0, ["alto"] = 0 },
        };
        int dtmEvaluatedPatients = 0;
        int dtmTotalTreatments = 0;
        int dtmPatientsWithTreatment = 0;
        var dtmTopTreatments = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        int dtmPatientsWithShade = 0;
        int dtmPatientsWithWhitening = 0;

        // Odontopediatria estendida + IPV/ISG
        var ipvValues = new List<double>();
        var isgValues = new List<double>();
        var angleOcclusionCounts = new Dictionary<string, int>();
        var facialProfileCounts = new Dictionary<string, int>();
        var cariesProfileCounts = new Dictionary<string, int>();
        var pedRxFindings = new Dictionary<string, int>();
        var pedAnomalies = new Dictionary<string, int>();
        var pedInvasiveProcs = new Dictionary<string, int>();
        var pedPrePostHygiene = new Dictionary<string, int>();
        var pedBehavior = new Dictionary<string, int>();
        var pedMotherEdu = new Dictionary<string, int>();
        var pedDentitionClass = new Dictionary<string, int>();
        int uniquePedOrPeriPatients = 0;

        // Encaminhamentos internos
        int totalReferrals = 0;
        int patientsReferred = 0;
        var referralsByDestination = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        var referralsByOrigin = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        var referralsBySpecialty = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);
        var referralsByPriority = new Dictionary<string, int>(StringComparer.OrdinalIgnoreCase);

        // Evolução longitudinal de IPV/ISG (v1 -> vN) considerando Odontopediatria e Periograma
        var ipvV1List = new List<double>();
        var ipvVNList = new List<double>();
        var isgV1List = new List<double>();
        var isgVNList = new List<double>();

        var sheetTypes = new[]
        {
            "anamnese", "extraoral", "intraoral", "oclusal", "periograma",
            "endodontia", "ppr", "dtm", "odontopediatria", "tcle", "encaminhamentos"
        };
        var sheetPatientCounts = sheetTypes.ToDictionary(t => t, _ => 0);

        // Dataset anonimizado para cruzamentos 2x2, correlações contínuas e exportação CSV
        var patientDataset = new List<Dictionary<string, object?>>();
        var appointmentsByPatient = filteredAppointments.GroupBy(a => a.PatientId).ToDictionary(g => g.Key, g => g.ToList());
        var plansByPatient = filteredPlans.GroupBy(p => p.PatientId).ToDictionary(g => g.Key, g => g.ToList());
        var evolutionsByPatient = filteredEvolutions.GroupBy(e => e.PatientId).ToDictionary(g => g.Key, g => g.ToList());

        int pIndex = 1;
        foreach (var p in scopedPatients.OrderBy(x => x.CreatedAt))
        {
            var age = ComputeAge(p.BirthDate, now);
            var gLabel = NormalizeGender(p.Gender);
            var city = string.IsNullOrWhiteSpace(p.Address?.City) ? "Não informada" : p.Address!.City.Trim();

            // Deduplicação por paciente de comorbidades/hábitos entre Anamnese e Odontopediatria
            var patientComorbSet = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            bool hasComorbidity = false;
            bool hasHypertension = false;
            bool hasDiabetes = false;
            bool isSmoker = false;
            bool usesAlcohol = false;
            bool usesContinuousMedication = false;
            bool hasStressSymptoms = false;
            bool hasPoorHygiene = false;
            bool hasCurrentPain = false;
            bool usesProsthesisOrAppliance = false;
            bool hasAllergy = false;
            bool hasSugaryDiet = false;
            bool hasDeleteriousHabit = false;
            bool hasMalocclusion = false;
            bool hasCaries = false;
            bool highDtmRisk = false;
            bool hasExtraoralFindings = false;
            bool hasIntraoralFindings = false;
            bool hasOdontogramFindings = false;
            bool hasDentalAnomaly = false;
            bool hasPeriodontalPocket = false;
            bool hasSeverePeriodontitis = false;
            bool hasToothMobility = false;
            bool hasSuppuration = false;
            bool hasFurcation = false;
            bool hasExtractionOrEndo = false;
            int patientBpReadings = 0;
            double? latestIpv = null;
            double? latestIsg = null;
            double? patientMaxPd = null;

            foreach (var st in sheetTypes)
            {
                bool present = sheetsByPatientAndType.ContainsKey((p.Id, st)) ||
                    (st == "anamnese" && legacyAnamneseByPatient.ContainsKey(p.Id));
                if (present) sheetPatientCounts[st]++;
            }

            // 1) Analisa Anamnese (prontuario_fichas ou legada)
            string? anamneseJson = sheetsByPatientAndType.TryGetValue((p.Id, "anamnese"), out var anamList)
                ? anamList.Last().DataJson
                : (legacyAnamneseByPatient.TryGetValue(p.Id, out var legAnam) ? legAnam.RespostasJson : null);

            if (!string.IsNullOrWhiteSpace(anamneseJson))
            {
                var anamRes = ParseAnamnese(
                    anamneseJson,
                    patientComorbSet,
                    comorbiditiesCount,
                    bpSystolicValues,
                    bpDiastolicValues,
                    bpPulseValues,
                    anamPainIntensities,
                    anamPainTypes,
                    anamDentalGingival,
                    anamPlaqueRetention,
                    anamOralHygiene,
                    anamApplianceProsthesis,
                    anamStressSymptoms);

                if (anamRes.HasComorbidity) hasComorbidity = true;
                if (anamRes.HasHypertension) { hasHypertension = true; bpHypertensivePatients++; }
                if (anamRes.HasDiabetes) hasDiabetes = true;
                if (anamRes.IsSmoker) isSmoker = true;
                if (anamRes.UsesAlcohol) usesAlcohol = true;
                if (anamRes.UsesContinuousMedication) { usesContinuousMedication = true; anamUsesContMed++; }
                if (anamRes.UsesNonContinuousMedication) anamUsesNonContMed++;
                if (anamRes.UnderMedicalTreatment) anamUnderMedTreat++;
                if (anamRes.HasStressSymptoms) { hasStressSymptoms = true; anamStressPatients++; }
                if (anamRes.HasPoorHygiene) hasPoorHygiene = true;
                if (anamRes.HasCurrentPain) { hasCurrentPain = true; anamPainPatients++; }
                if (anamRes.HasDryMouth) anamDryMouthPatients++;
                if (anamRes.UsesProsthesisOrAppliance) usesProsthesisOrAppliance = true;
                if (anamRes.HasAllergy) hasAllergy = true;
                if (anamRes.HasDeleteriousHabit) hasDeleteriousHabit = true;
                if (anamRes.HasToothMobility) hasToothMobility = true;

                patientBpReadings += anamRes.BloodPressureReadings;
                totalBloodPressureReadings += anamRes.BloodPressureReadings;
                if (anamRes.BloodPressureReadings > 0) bpEvaluatedPatients++;
                bpNormalReadings += anamRes.NormalBpReadings;
                bpElevatedReadings += anamRes.ElevatedBpReadings;
            }

            // 2) Analisa Exame Extraoral
            bool hasExtraoralSheet = sheetsByPatientAndType.TryGetValue((p.Id, "extraoral"), out var extraList) && extraList.Count > 0;
            if (hasExtraoralSheet)
            {
                if (ParseExameExtraoral(extraList!.Last().DataJson, extraoralFindings))
                    hasExtraoralFindings = true;
            }

            // 3) Analisa Exame Intraoral
            bool hasIntraoralSheet = sheetsByPatientAndType.TryGetValue((p.Id, "intraoral"), out var intraList) && intraList.Count > 0;
            if (hasIntraoralSheet)
            {
                intraoralEvaluatedPatients++;
                var intraRes = ParseExameIntraoral(
                    intraList!.Last().DataJson,
                    intraoralSoftTissue,
                    intraoralDental,
                    intraoralPocketDepths);
                if (intraRes.HasAnyFinding) hasIntraoralFindings = true;
                if (intraRes.HasCaries) hasCaries = true;
                if (intraRes.HasPulpExposure) hasExtractionOrEndo = true;
                if (intraRes.HasPocket4mm) hasPeriodontalPocket = true;
                if (intraRes.HasMobility) hasToothMobility = true;
                if (intraRes.HasMalocclusion) hasMalocclusion = true;
                if (intraRes.PocketDepthMm.HasValue && (!patientMaxPd.HasValue || intraRes.PocketDepthMm.Value > patientMaxPd.Value))
                    patientMaxPd = intraRes.PocketDepthMm.Value;
            }

            // 4) Analisa DTM (riscos + tratamentos realizados + escala de cor)
            bool hasDtmSheet = sheetsByPatientAndType.TryGetValue((p.Id, "dtm"), out var dtmList) && dtmList.Count > 0;
            if (hasDtmSheet)
            {
                dtmEvaluatedPatients++;
                var dtmRes = ParseDtm(dtmList!.Last().DataJson, dtmRisks, dtmTopTreatments);
                if (dtmRes.HighRisk) highDtmRisk = true;
                dtmTotalTreatments += dtmRes.TreatmentCount;
                if (dtmRes.TreatmentCount > 0) dtmPatientsWithTreatment++;
                if (dtmRes.HasShadeRecord) dtmPatientsWithShade++;
                if (dtmRes.HasWhitening) dtmPatientsWithWhitening++;
            }

            // 5) Analisa Exame Oclusal
            bool hasOclusalSheet = sheetsByPatientAndType.TryGetValue((p.Id, "oclusal"), out var oclusalList) && oclusalList.Count > 0;
            if (hasOclusalSheet)
            {
                ParseExameOclusal(oclusalList!.Last().DataJson, occlusalFindings, ref hasMalocclusion);
            }

            // 6) Analisa Endodontia
            bool hasEndoSheet = sheetsByPatientAndType.TryGetValue((p.Id, "endodontia"), out var endoList) && endoList.Count > 0;
            if (hasEndoSheet)
            {
                endoEvaluatedPatients++;
                var endoRes = ParseEndodontia(
                    endoList!.Last().DataJson,
                    endoPulpar,
                    endoPeriapical,
                    endoIndicated,
                    endoRadiographic,
                    endoVitality);
                endoTotalCanals += endoRes.CanalsCount;
                endoTotalInterventions += endoRes.InterventionsCount;
                hasExtractionOrEndo = true;
            }

            // 7) Analisa PPR
            bool hasPprSheet = sheetsByPatientAndType.TryGetValue((p.Id, "ppr"), out var pprList) && pprList.Count > 0;
            if (hasPprSheet)
            {
                pprEvaluatedPatients++;
                var pprRes = ParsePpr(
                    pprList!.Last().DataJson,
                    pprKennedy,
                    pprArches,
                    pprPreparations);
                pprDirectRetainers += pprRes.DirectRetainers;
                pprIndirectRetainers += pprRes.IndirectRetainers;
                pprGuidePlanes += pprRes.GuidePlanes;
            }

            // 8) Analisa Odontopediatria (versão inicial vs mais recente + T2/T4/T5/T8/T9/T10)
            double? pedIpv = null;
            double? pedIsg = null;
            DateTime? pedDate = null;
            bool pairedIpvAdded = false;
            bool pairedIsgAdded = false;
            bool hasPedSheet = sheetsByPatientAndType.TryGetValue((p.Id, "odontopediatria"), out var pedList) && pedList.Count > 0;

            if (hasPedSheet && pedList != null)
            {
                var latestPed = pedList.Last().DataJson;
                pedDate = pedList.Last().CreatedAt;
                var pedRes = ParseOdontopediatria(
                    latestPed,
                    patientComorbSet,
                    comorbiditiesCount,
                    angleOcclusionCounts,
                    facialProfileCounts,
                    cariesProfileCounts,
                    pedRxFindings,
                    pedAnomalies,
                    pedInvasiveProcs,
                    pedPrePostHygiene,
                    pedBehavior,
                    pedMotherEdu,
                    pedDentitionClass);

                pedIpv = pedRes.IpvPercent;
                pedIsg = pedRes.IsgPercent;
                if (pedRes.HasComorbidity) hasComorbidity = true;
                if (pedRes.HasDiabetes) hasDiabetes = true;
                if (pedRes.HasAllergy) hasAllergy = true;
                if (pedRes.HasSugaryDiet) hasSugaryDiet = true;
                if (pedRes.HasDeleteriousHabit) hasDeleteriousHabit = true;
                if (pedRes.HasMalocclusion) hasMalocclusion = true;
                if (pedRes.HasCaries) hasCaries = true;
                if (pedRes.HasExtractionOrEndo) hasExtractionOrEndo = true;
                if (pedRes.HasDentalAnomaly) hasDentalAnomaly = true;
                if (pedRes.HasPeriodontalAlteration) hasPeriodontalPocket = true;
                if (pedRes.UsesContinuousMedication) usesContinuousMedication = true;

                if (pedList.Count >= 2)
                {
                    var firstIpv = ComputeBinaryGridPercent(pedList.First().DataJson, "t7_ipv_grid");
                    var lastIpv = ComputeBinaryGridPercent(pedList.Last().DataJson, "t7_ipv_grid");
                    if (firstIpv.HasValue && lastIpv.HasValue)
                    {
                        ipvV1List.Add(firstIpv.Value);
                        ipvVNList.Add(lastIpv.Value);
                        pairedIpvAdded = true;
                    }

                    var firstIsg = ComputeBinaryGridPercent(pedList.First().DataJson, "t7_isg_grid");
                    var lastIsg = ComputeBinaryGridPercent(pedList.Last().DataJson, "t7_isg_grid");
                    if (firstIsg.HasValue && lastIsg.HasValue)
                    {
                        isgV1List.Add(firstIsg.Value);
                        isgVNList.Add(lastIsg.Value);
                        pairedIsgAdded = true;
                    }
                }
            }

            // 9) Analisa Periograma completo (IPV, ISG, PS, MG, NIC, supuração, mobilidade, furca + longitudinal)
            double? periIpv = null;
            double? periIsg = null;
            DateTime? periDate = null;
            bool hasPeriSheet = sheetsByPatientAndType.TryGetValue((p.Id, "periograma"), out var periList) && periList.Count > 0;
            if (hasPeriSheet && periList != null)
            {
                perioEvaluatedPatients++;
                periDate = periList.Last().CreatedAt;
                var periMetrics = ComputePeriogramaMetrics(
                    periList.Last().DataJson,
                    perioExamTypes,
                    perioProbingDepths,
                    perioRecessions,
                    perioNicValues,
                    perioMobilityBreakdown,
                    perioFurcationBreakdown);

                periIpv = periMetrics.Ipv;
                periIsg = periMetrics.Isg;
                if (periMetrics.MaxProbingDepth.HasValue)
                {
                    perioMaxProbingDepths.Add(periMetrics.MaxProbingDepth.Value);
                    if (!patientMaxPd.HasValue || periMetrics.MaxProbingDepth.Value > patientMaxPd.Value)
                        patientMaxPd = periMetrics.MaxProbingDepth.Value;
                }
                if (periMetrics.HasPocket4mm) { perioPockets4mm++; hasPeriodontalPocket = true; }
                if (periMetrics.HasPocket6mm) { perioPockets6mm++; hasSeverePeriodontitis = true; }
                if (periMetrics.HasSuppuration) { perioSuppurationPatients++; hasSuppuration = true; }
                if (periMetrics.HasMobility) { perioMobilityPatients++; hasToothMobility = true; }
                if (periMetrics.HasSevereMobility) hasSeverePeriodontitis = true;
                if (periMetrics.HasFurcation) { perioFurcationPatients++; hasFurcation = true; }
                if (periMetrics.HasSevereFurcation) hasSeverePeriodontitis = true;

                if (periList.Count >= 2)
                {
                    var (firstPeriIpv, firstPeriIsg) = ComputePeriogramaIpvIsg(periList.First().DataJson);
                    var (lastPeriIpv, lastPeriIsg) = ComputePeriogramaIpvIsg(periList.Last().DataJson);
                    if (!pairedIpvAdded && firstPeriIpv.HasValue && lastPeriIpv.HasValue)
                    {
                        ipvV1List.Add(firstPeriIpv.Value);
                        ipvVNList.Add(lastPeriIpv.Value);
                    }
                    if (!pairedIsgAdded && firstPeriIsg.HasValue && lastPeriIsg.HasValue)
                    {
                        isgV1List.Add(firstPeriIsg.Value);
                        isgVNList.Add(lastPeriIsg.Value);
                    }
                }
            }

            if (hasPedSheet || hasPeriSheet) uniquePedOrPeriPatients++;

            // Consolida IPV e ISG entre Periograma e Odontopediatria (prioriza o mais recente quando ambos existem)
            bool preferPeri = periDate.HasValue && (!pedDate.HasValue || periDate.Value >= pedDate.Value);
            latestIpv = preferPeri ? (periIpv ?? pedIpv) : (pedIpv ?? periIpv);
            latestIsg = preferPeri ? (periIsg ?? pedIsg) : (pedIsg ?? periIsg);
            if (latestIpv.HasValue) ipvValues.Add(latestIpv.Value);
            if (latestIsg.HasValue) isgValues.Add(latestIsg.Value);

            // 10) Odontograma (CPO-D por dente único - critério OMS) + perguntas adicionais (odontograma_dentes)
            int patientCpod = 0;
            if (latestOdontogramByPatient.TryGetValue(p.Id, out var pOdo))
            {
                var teethByNumber = new Dictionary<int, HashSet<ConditionType>>();
                foreach (var t in pOdo.Teeth)
                {
                    if (t.ToothNumber <= 0) continue;
                    if (!teethByNumber.TryGetValue(t.ToothNumber, out var set))
                    {
                        set = new HashSet<ConditionType>();
                        teethByNumber[t.ToothNumber] = set;
                    }
                    set.Add(t.Condition);
                }

                foreach (var (toothNumber, conds) in teethByNumber)
                {
                    foreach (var cond in conds)
                    {
                        var condKey = cond.ToString();
                        conditionCounts[condKey] = conditionCounts.GetValueOrDefault(condKey) + 1;
                    }

                    if (conds.Any(c => c != ConditionType.Healthy))
                    {
                        toothCounts[toothNumber] = toothCounts.GetValueOrDefault(toothNumber) + 1;
                    }

                    // Critério OMS de CPO-D: cada dente conta no máximo 1 vez (Cariado > Extraído/Ausente > Restaurado)
                    if (conds.Contains(ConditionType.Decayed))
                    {
                        patientCpod++;
                        hasCaries = true;
                    }
                    else if (conds.Contains(ConditionType.Extracted) || conds.Contains(ConditionType.Missing))
                    {
                        patientCpod++;
                    }
                    else if (conds.Contains(ConditionType.Restored))
                    {
                        patientCpod++;
                    }

                    if (conds.Contains(ConditionType.Missing) ||
                        conds.Contains(ConditionType.Extracted) ||
                        conds.Contains(ConditionType.Endodontic))
                    {
                        hasExtractionOrEndo = true;
                    }
                }

                if (teethByNumber.Count > 0)
                {
                    cpodValues.Add(patientCpod);
                }
            }

            if (sheetsByPatientAndType.TryGetValue((p.Id, "odontograma_dentes"), out var odoNotesList) && odoNotesList.Count > 0)
            {
                ParseOdontogramAdditionalFields(
                    odoNotesList.Last().DataJson,
                    odontogramAdditionalFindings,
                    ref hasOdontogramFindings,
                    ref hasToothMobility);
            }

            // 11) Encaminhamentos Internos
            int patientReferralsCount = 0;
            if (sheetsByPatientAndType.TryGetValue((p.Id, "encaminhamentos"), out var encList) && encList.Count > 0)
            {
                patientReferralsCount = ParseEncaminhamentos(
                    encList.Last().DataJson,
                    referralsByDestination,
                    referralsByOrigin,
                    referralsBySpecialty,
                    referralsByPriority);
                if (patientReferralsCount > 0)
                {
                    totalReferrals += patientReferralsCount;
                    patientsReferred++;
                }
            }

            // 12) Planos de tratamento do paciente
            int completedProcs = 0;
            bool hasTreatmentPlan = false;
            if (plansByPatient.TryGetValue(p.Id, out var pPlans))
            {
                hasTreatmentPlan = pPlans.Count > 0;
                foreach (var plan in pPlans)
                {
                    foreach (var item in plan.Items)
                    {
                        if (item.Status == TreatmentItemStatus.Completed) completedProcs++;
                        var pn = (item.ProcedureName ?? "").ToLowerInvariant();
                        if (pn.Contains("exodontia") || pn.Contains("canal") || pn.Contains("endod"))
                            hasExtractionOrEndo = true;
                    }
                }
            }

            // 13) Agendamentos do paciente
            bool hasMissed = false;
            int totalApptsPatient = 0;
            if (appointmentsByPatient.TryGetValue(p.Id, out var pAppts))
            {
                totalApptsPatient = pAppts.Count;
                hasMissed = pAppts.Any(a => a.Status is AppointmentStatus.NoShow or AppointmentStatus.Missed);
            }

            int patientAttachments = attachmentsCountByPatient.GetValueOrDefault(p.Id);
            bool hasTcleSigned = p.LgpdConsent ||
                (sheetsByPatientAndType.TryGetValue((p.Id, "tcle"), out var tcleList) && IsTcleAccepted(tcleList.Last().DataJson));

            patientDataset.Add(new Dictionary<string, object?>
            {
                ["code"] = $"P{pIndex:000}",
                ["age"] = age,
                ["ageGroup"] = AgeGroupLabel(age),
                ["gender"] = gLabel,
                ["city"] = city,
                ["cpod"] = patientCpod,
                ["hasHighCpod"] = patientCpod >= 4,
                ["hasCaries"] = hasCaries,
                ["hasExtractionOrEndo"] = hasExtractionOrEndo,
                ["hasComorbidity"] = hasComorbidity,
                ["hasHypertension"] = hasHypertension,
                ["hasDiabetes"] = hasDiabetes,
                ["isSmoker"] = isSmoker,
                ["usesAlcohol"] = usesAlcohol,
                ["usesContinuousMedication"] = usesContinuousMedication,
                ["hasStressSymptoms"] = hasStressSymptoms,
                ["hasPoorHygiene"] = hasPoorHygiene,
                ["hasCurrentPain"] = hasCurrentPain,
                ["usesProsthesisOrAppliance"] = usesProsthesisOrAppliance,
                ["hasAllergy"] = hasAllergy,
                ["hasSugaryDiet"] = hasSugaryDiet,
                ["hasDeleteriousHabit"] = hasDeleteriousHabit,
                ["hasMalocclusion"] = hasMalocclusion,
                ["ipvPercent"] = latestIpv.HasValue ? Math.Round(latestIpv.Value, 1) : null,
                ["isgPercent"] = latestIsg.HasValue ? Math.Round(latestIsg.Value, 1) : null,
                ["highIpv"] = latestIpv.HasValue && latestIpv.Value >= 20.0,
                ["highIsg"] = latestIsg.HasValue && latestIsg.Value >= 10.0,
                ["maxProbingDepthMm"] = patientMaxPd.HasValue ? Math.Round(patientMaxPd.Value, 1) : null,
                ["hasPeriodontalPocket"] = hasPeriodontalPocket,
                ["hasSeverePeriodontitis"] = hasSeverePeriodontitis,
                ["hasToothMobility"] = hasToothMobility,
                ["hasSuppuration"] = hasSuppuration,
                ["hasFurcation"] = hasFurcation,
                ["highDtmRisk"] = highDtmRisk,
                ["hasExtraoralFindings"] = hasExtraoralFindings,
                ["hasIntraoralFindings"] = hasIntraoralFindings,
                ["hasOdontogramFindings"] = hasOdontogramFindings,
                ["hasDentalAnomaly"] = hasDentalAnomaly,
                ["hasMissedAppointment"] = hasMissed,
                ["totalAppointments"] = totalApptsPatient,
                ["completedProcedures"] = completedProcs,
                ["bloodPressureReadings"] = patientBpReadings,
                ["attachmentsCount"] = patientAttachments,
                ["referralsCount"] = patientReferralsCount,
                ["isFemale"] = gLabel == "Feminino",
                ["isChildOrTeen"] = age < 18,
                ["isElderly"] = age >= 60,
                ["hasAnamnese"] = !string.IsNullOrWhiteSpace(anamneseJson),
                ["hasOdontogram"] = latestOdontogramByPatient.ContainsKey(p.Id) || hasOdontogramFindings,
                ["hasOclusal"] = hasOclusalSheet,
                ["hasExtraoral"] = hasExtraoralSheet,
                ["hasIntraoral"] = hasIntraoralSheet,
                ["hasPeriograma"] = hasPeriSheet,
                ["hasEndodontia"] = hasEndoSheet,
                ["hasPpr"] = hasPprSheet,
                ["hasDtm"] = hasDtmSheet,
                ["hasOdontopediatria"] = hasPedSheet,
                ["hasTreatmentPlan"] = hasTreatmentPlan,
                ["hasEvolution"] = evolutionsByPatient.ContainsKey(p.Id),
                ["hasAttachments"] = patientAttachments > 0,
                ["hasReferral"] = patientReferralsCount > 0,
                ["hasLgpdConsent"] = hasTcleSigned,
            });
            pIndex++;
        }

        // =========================================================================
        // 3. ESTUDO LONGITUDINAL E EFETIVIDADE CLÍNICA
        // =========================================================================
        int totalPlans = filteredPlans.Count;
        int approvedPlans = filteredPlans.Count(p => p.Status is TreatmentPlanStatus.Approved or TreatmentPlanStatus.InProgress or TreatmentPlanStatus.Completed);
        int completedPlans = filteredPlans.Count(p => p.Status == TreatmentPlanStatus.Completed);
        var planCompletionDays = filteredPlans
            .Where(p => p.Status == TreatmentPlanStatus.Completed && p.UpdatedAt.HasValue)
            .Select(p => Math.Max(0, (p.UpdatedAt!.Value - p.CreatedAt).TotalDays))
            .ToList();

        var procedureBreakdown = filteredPlans
            .SelectMany(p => p.Items)
            .GroupBy(i => string.IsNullOrWhiteSpace(i.ProcedureName) ? "Não especificado" : i.ProcedureName.Trim())
            .Select(g => new Dictionary<string, object>
            {
                ["procedure"] = g.Key,
                ["total"] = g.Count(),
                ["completed"] = g.Count(i => i.Status == TreatmentItemStatus.Completed),
                ["inProgress"] = g.Count(i => i.Status == TreatmentItemStatus.InProgress),
                ["pending"] = g.Count(i => i.Status == TreatmentItemStatus.Pending),
                ["cancelled"] = g.Count(i => i.Status == TreatmentItemStatus.Cancelled),
            })
            .OrderByDescending(x => (int)x["total"])
            .Take(15)
            .ToList();

        var topMedications = filteredPrescriptions
            .SelectMany(p => p.Items)
            .Where(i => !string.IsNullOrWhiteSpace(i.MedicineName))
            .GroupBy(i => i.MedicineName.Trim(), StringComparer.OrdinalIgnoreCase)
            .Select(g => new Dictionary<string, object> { ["name"] = g.First().MedicineName.Trim(), ["count"] = g.Count() })
            .OrderByDescending(x => (int)x["count"])
            .Take(10)
            .ToList();

        var topCids = filteredCertificates
            .Where(c => !string.IsNullOrWhiteSpace(c.CID))
            .GroupBy(c => c.CID.Trim().ToUpperInvariant())
            .Select(g => new Dictionary<string, object> { ["cid"] = g.Key, ["count"] = g.Count() })
            .OrderByDescending(x => (int)x["count"])
            .Take(10)
            .ToList();

        var avgRestDays = filteredCertificates.Count > 0
            ? Math.Round(filteredCertificates.Average(c => c.DaysOfRest), 1)
            : 0.0;

        // Série mensal (últimos 6 meses no fuso de Brasília - MED-07)
        var monthlyTrend = new List<Dictionary<string, object>>();
        var nowBrazil = BrazilTimeHelper.ToBrazilTime(now);
        var currentMonthStartBrazil = new DateTime(nowBrazil.Year, nowBrazil.Month, 1);
        for (int i = 5; i >= 0; i--)
        {
            var mRefBrazil = currentMonthStartBrazil.AddMonths(-i);
            var mStart = BrazilTimeHelper.BrazilDateToUtcStart(mRefBrazil);
            var mEnd = BrazilTimeHelper.BrazilDateToUtcStart(mRefBrazil.AddMonths(1));

            var mAppts = filteredAppointments.Where(a => a.StartTime >= mStart && a.StartTime < mEnd).ToList();
            var mEvos = filteredEvolutions.Count(e => e.CreatedAt >= mStart && e.CreatedAt < mEnd);
            var mCompletedProcs = filteredPlans
                .SelectMany(p => p.Items)
                .Count(it => it.Status == TreatmentItemStatus.Completed && (it.UpdatedAt ?? it.CreatedAt) >= mStart && (it.UpdatedAt ?? it.CreatedAt) < mEnd);

            monthlyTrend.Add(new Dictionary<string, object>
            {
                ["month"] = mRefBrazil.ToString("MM/yyyy"),
                ["appointments"] = mAppts.Count,
                ["completed"] = mAppts.Count(a => a.Status == AppointmentStatus.Completed),
                ["missed"] = mAppts.Count(a => a.Status is AppointmentStatus.NoShow or AppointmentStatus.Missed),
                ["evolutions"] = mEvos,
                ["proceduresCompleted"] = mCompletedProcs,
            });
        }

        // =========================================================================
        // 4. ESTUDO DE GESTÃO, PRODUTIVIDADE E FLUXO ASSISTENCIAL
        // =========================================================================
        var statusBreakdown = filteredAppointments
            .GroupBy(a => a.Status.ToString())
            .ToDictionary(g => g.Key, g => g.Count());

        int totalAppts = filteredAppointments.Count;
        int missedAppts = filteredAppointments.Count(a => a.Status is AppointmentStatus.NoShow or AppointmentStatus.Missed);
        int cancelledAppts = filteredAppointments.Count(a => a.Status == AppointmentStatus.Cancelled);
        int completedAppts = filteredAppointments.Count(a => a.Status == AppointmentStatus.Completed);

        var absenteeismByClinic = filteredAppointments
            .GroupBy(a => clinicNames.TryGetValue(a.ClinicId, out var cn) ? cn : "Clínica Geral")
            .Select(g =>
            {
                int total = g.Count();
                int missed = g.Count(a => a.Status is AppointmentStatus.NoShow or AppointmentStatus.Missed);
                int cancelled = g.Count(a => a.Status == AppointmentStatus.Cancelled);
                int completed = g.Count(a => a.Status == AppointmentStatus.Completed);
                return new Dictionary<string, object>
                {
                    ["clinic"] = g.Key,
                    ["total"] = total,
                    ["completed"] = completed,
                    ["missed"] = missed,
                    ["cancelled"] = cancelled,
                    ["absenteeismRate"] = total > 0 ? Math.Round((double)missed / total * 100.0, 1) : 0.0,
                };
            })
            .OrderByDescending(x => (int)x["total"])
            .ToList();

        var weekdayOrder = new[]
        {
            (DayOfWeek.Monday, "Seg"),
            (DayOfWeek.Tuesday, "Ter"),
            (DayOfWeek.Wednesday, "Qua"),
            (DayOfWeek.Thursday, "Qui"),
            (DayOfWeek.Friday, "Sex"),
            (DayOfWeek.Saturday, "Sáb"),
            (DayOfWeek.Sunday, "Dom"),
        };

        var absenteeismByWeekday = weekdayOrder.Select(w =>
        {
            var list = filteredAppointments.Where(a => BrazilTimeHelper.ToBrazilTime(a.StartTime).DayOfWeek == w.Item1).ToList();
            int missed = list.Count(a => a.Status is AppointmentStatus.NoShow or AppointmentStatus.Missed);
            return new Dictionary<string, object>
            {
                ["day"] = w.Item2,
                ["total"] = list.Count,
                ["missed"] = missed,
                ["rate"] = list.Count > 0 ? Math.Round((double)missed / list.Count * 100.0, 1) : 0.0,
            };
        }).ToList();

        var periods = new[] { ("Manhã (07h–12h)", 0, 12), ("Tarde (12h–18h)", 12, 18), ("Noite (18h+)", 18, 24) };
        var absenteeismByPeriod = periods.Select(per =>
        {
            var list = filteredAppointments.Where(a =>
            {
                var h = BrazilTimeHelper.ToBrazilTime(a.StartTime).Hour;
                return h >= per.Item2 && h < per.Item3;
            }).ToList();
            int missed = list.Count(a => a.Status is AppointmentStatus.NoShow or AppointmentStatus.Missed);
            return new Dictionary<string, object>
            {
                ["period"] = per.Item1,
                ["total"] = list.Count,
                ["missed"] = missed,
                ["rate"] = list.Count > 0 ? Math.Round((double)missed / list.Count * 100.0, 1) : 0.0,
            };
        }).ToList();

        var waitMinutes = filteredAppointments
            .Where(a => a.ArrivalTime.HasValue && a.ActualStartTime.HasValue)
            .Select(a => Math.Max(0, (a.ActualStartTime!.Value - a.ArrivalTime!.Value).TotalMinutes))
            .ToList();
        var delayMinutes = filteredAppointments
            .Where(a => a.ActualStartTime.HasValue)
            .Select(a => (a.ActualStartTime!.Value - a.StartTime).TotalMinutes)
            .ToList();
        var durationMinutes = filteredAppointments
            .Where(a => a.ActualStartTime.HasValue && a.ActualEndTime.HasValue)
            .Select(a => Math.Max(0, (a.ActualEndTime!.Value - a.ActualStartTime!.Value).TotalMinutes))
            .ToList();

        static bool IsStudentAccount(User? user) =>
            user != null && ((user.Roles != null && user.Roles.Contains(UserRole.Student)) || user.Role == UserRole.Student);

        static bool IsSupervisorAccount(User? user) =>
            user != null &&
            ((user.Roles != null && user.Roles.Any(r => r is UserRole.Professor or UserRole.Coordinator or UserRole.Admin))
             || user.Role is UserRole.Professor or UserRole.Coordinator or UserRole.Admin);

        static bool IsUnassignedStudentEvo(Evolution evo) =>
            !evo.IsSignedByProfessor &&
            (evo.ProfessorId == Guid.Empty || (evo.ProfessorId == evo.StudentId && !IsSupervisorAccount(evo.Student)));

        var productivityByStudent = filteredEvolutions
            .Where(e => IsStudentAccount(e.Student))
            .GroupBy(e => string.IsNullOrWhiteSpace(e.Student?.Name) ? "Não informado" : e.Student!.Name.Trim())
            .Select(g => new Dictionary<string, object>
            {
                ["name"] = g.Key,
                ["evolutions"] = g.Count(),
                ["signed"] = g.Count(e => e.IsSignedByProfessor),
            })
            .OrderByDescending(x => (int)x["evolutions"])
            .Take(10)
            .ToList();

        var productivityByProfessor = filteredEvolutions
            .Where(e => !IsUnassignedStudentEvo(e) && e.Professor != null)
            .GroupBy(e => string.IsNullOrWhiteSpace(e.Professor?.Name) ? "Não informado" : e.Professor!.Name.Trim())
            .Select(g => new Dictionary<string, object>
            {
                ["name"] = g.Key,
                ["evolutions"] = g.Count(),
                ["signed"] = g.Count(e => e.IsSignedByProfessor),
            })
            .OrderByDescending(x => (int)x["evolutions"])
            .Take(10)
            .ToList();

        var waitDaysList = filteredWaitList
            .Select(w => Math.Max(0, ((w.IsResolved ? (w.UpdatedAt ?? now) : now) - w.CreatedAt).TotalDays))
            .ToList();

        // =========================================================================
        // 5. QUALIDADE DO PRONTUÁRIO, AUDITORIA, ANEXOS E LGPD
        // =========================================================================
        int totalEvos = filteredEvolutions.Count;
        int signedEvos = filteredEvolutions.Count(e => e.IsSignedByProfessor);
        var signHours = filteredEvolutions
            .Where(e => e.IsSignedByProfessor && e.SignedAt.HasValue)
            .Select(e => Math.Max(0, (e.SignedAt!.Value - e.CreatedAt).TotalHours))
            .ToList();

        int lgpdAdherent = patientDataset.Count(r => r["hasLgpdConsent"] is true);
        int scopedCount = scopedPatients.Count;
        int patientsWithAttachments = attachmentsCountByPatient.Count(kv => kv.Value > 0);
        int totalAttachmentFiles = filteredAnexos.Count + filteredAttachments.Count;

        var auditCutoff30d = now.AddDays(-30);
        var auditTopEditors = filteredChangeLogs
            .GroupBy(l => string.IsNullOrWhiteSpace(l.UserName) ? "Sistema" : l.UserName.Trim())
            .Select(g => new Dictionary<string, object> { ["name"] = g.Key, ["changes"] = g.Count() })
            .OrderByDescending(x => (int)x["changes"])
            .Take(10)
            .ToList();

        double Pct(int num, int den) => den > 0 ? Math.Round((double)num / den * 100.0, 1) : 0.0;
        Dictionary<string, int> TopDict(Dictionary<string, int> src, int take = 15) =>
            src.Where(kv => kv.Value > 0)
               .OrderByDescending(kv => kv.Value)
               .Take(take)
               .ToDictionary(kv => kv.Key, kv => kv.Value);

        var odontogramEvaluatedCount = patientDataset.Count(r => r["hasOdontogram"] is true);

        var completeness = new Dictionary<string, object>
        {
            ["anamnese"] = new Dictionary<string, object> { ["count"] = sheetPatientCounts["anamnese"], ["percent"] = Pct(sheetPatientCounts["anamnese"], scopedCount) },
            ["odontograma"] = new Dictionary<string, object> { ["count"] = odontogramEvaluatedCount, ["percent"] = Pct(odontogramEvaluatedCount, scopedCount) },
            ["planoTratamento"] = new Dictionary<string, object> { ["count"] = patientDataset.Count(r => r["hasTreatmentPlan"] is true), ["percent"] = Pct(patientDataset.Count(r => r["hasTreatmentPlan"] is true), scopedCount) },
            ["evolucao"] = new Dictionary<string, object> { ["count"] = patientDataset.Count(r => r["hasEvolution"] is true), ["percent"] = Pct(patientDataset.Count(r => r["hasEvolution"] is true), scopedCount) },
            ["tcleLgpd"] = new Dictionary<string, object> { ["count"] = lgpdAdherent, ["percent"] = Pct(lgpdAdherent, scopedCount) },
            ["extraoral"] = new Dictionary<string, object> { ["count"] = sheetPatientCounts["extraoral"], ["percent"] = Pct(sheetPatientCounts["extraoral"], scopedCount) },
            ["intraoral"] = new Dictionary<string, object> { ["count"] = sheetPatientCounts["intraoral"], ["percent"] = Pct(sheetPatientCounts["intraoral"], scopedCount) },
            ["oclusal"] = new Dictionary<string, object> { ["count"] = sheetPatientCounts["oclusal"], ["percent"] = Pct(sheetPatientCounts["oclusal"], scopedCount) },
            ["periograma"] = new Dictionary<string, object> { ["count"] = sheetPatientCounts["periograma"], ["percent"] = Pct(sheetPatientCounts["periograma"], scopedCount) },
            ["endodontia"] = new Dictionary<string, object> { ["count"] = sheetPatientCounts["endodontia"], ["percent"] = Pct(sheetPatientCounts["endodontia"], scopedCount) },
            ["ppr"] = new Dictionary<string, object> { ["count"] = sheetPatientCounts["ppr"], ["percent"] = Pct(sheetPatientCounts["ppr"], scopedCount) },
            ["dtm"] = new Dictionary<string, object> { ["count"] = sheetPatientCounts["dtm"], ["percent"] = Pct(sheetPatientCounts["dtm"], scopedCount) },
            ["odontopediatria"] = new Dictionary<string, object> { ["count"] = sheetPatientCounts["odontopediatria"], ["percent"] = Pct(sheetPatientCounts["odontopediatria"], scopedCount) },
            ["anexos"] = new Dictionary<string, object> { ["count"] = patientsWithAttachments, ["percent"] = Pct(patientsWithAttachments, scopedCount) },
            ["encaminhamentos"] = new Dictionary<string, object> { ["count"] = patientsReferred, ["percent"] = Pct(patientsReferred, scopedCount) },
        };

        var payload = new Dictionary<string, object>
        {
            ["generatedAt"] = DateTime.UtcNow,
            ["source"] = "postgresql",
            ["epidemiological"] = new Dictionary<string, object>
            {
                ["totalPatients"] = scopedCount,
                ["averageAge"] = Mean(ages),
                ["medianAge"] = Median(ages),
                ["stdDevAge"] = StdDev(ages),
                ["ageGroups"] = ageGroups,
                ["genderDistribution"] = genderDistribution,
                ["cityDistribution"] = TopDict(cityDistribution, 10),
                ["odontogram"] = new Dictionary<string, object>
                {
                    ["evaluatedPatients"] = odontogramEvaluatedCount,
                    ["cpodMean"] = Mean(cpodValues),
                    ["cpodMedian"] = Median(cpodValues),
                    ["conditions"] = conditionCounts,
                    ["additionalFindings"] = TopDict(odontogramAdditionalFindings),
                    ["topAffectedTeeth"] = toothCounts
                        .OrderByDescending(kv => kv.Value)
                        .Take(10)
                        .Select(kv => new Dictionary<string, object> { ["tooth"] = kv.Key, ["count"] = kv.Value })
                        .ToList(),
                },
                ["comorbidities"] = TopDict(comorbiditiesCount, 30),
                ["occlusalFindings"] = TopDict(occlusalFindings),
                ["bloodPressureReadingsTotal"] = totalBloodPressureReadings,
                ["bloodPressureStats"] = new Dictionary<string, object>
                {
                    ["totalReadings"] = totalBloodPressureReadings,
                    ["evaluatedPatients"] = bpEvaluatedPatients,
                    ["avgSystolic"] = Mean(bpSystolicValues),
                    ["avgDiastolic"] = Mean(bpDiastolicValues),
                    ["avgPulse"] = Mean(bpPulseValues),
                    ["normalReadings"] = bpNormalReadings,
                    ["elevatedReadings"] = bpElevatedReadings,
                    ["hypertensivePatients"] = bpHypertensivePatients,
                },
                ["anamneseProfile"] = new Dictionary<string, object>
                {
                    ["usesContinuousMedication"] = anamUsesContMed,
                    ["usesNonContinuousMedication"] = anamUsesNonContMed,
                    ["underMedicalTreatment"] = anamUnderMedTreat,
                    ["hasStressSymptoms"] = anamStressPatients,
                    ["hasCurrentPain"] = anamPainPatients,
                    ["avgPainIntensity"] = Mean(anamPainIntensities),
                    ["painTypes"] = TopDict(anamPainTypes),
                    ["dryMouthOrBurning"] = anamDryMouthPatients,
                    ["dentalGingivalFindings"] = TopDict(anamDentalGingival),
                    ["plaqueRetentionFactors"] = TopDict(anamPlaqueRetention),
                    ["oralHygiene"] = TopDict(anamOralHygiene),
                    ["applianceOrProsthesis"] = TopDict(anamApplianceProsthesis),
                    ["stressSymptoms"] = TopDict(anamStressSymptoms),
                },
                ["extraoralFindings"] = TopDict(extraoralFindings),
                ["intraoral"] = new Dictionary<string, object>
                {
                    ["evaluatedPatients"] = intraoralEvaluatedPatients,
                    ["softTissue"] = TopDict(intraoralSoftTissue),
                    ["dental"] = TopDict(intraoralDental),
                    ["avgPocketDepthMm"] = Mean(intraoralPocketDepths),
                },
                ["periodontal"] = new Dictionary<string, object>
                {
                    ["evaluatedPatients"] = perioEvaluatedPatients,
                    ["examTypes"] = TopDict(perioExamTypes),
                    ["avgProbingDepthMm"] = Mean(perioProbingDepths),
                    ["avgMaxProbingDepthMm"] = Mean(perioMaxProbingDepths),
                    ["avgRecessionMm"] = Mean(perioRecessions),
                    ["avgClinicalAttachmentLossMm"] = Mean(perioNicValues),
                    ["patientsWithPockets4mm"] = perioPockets4mm,
                    ["patientsWithPockets6mm"] = perioPockets6mm,
                    ["patientsWithSuppuration"] = perioSuppurationPatients,
                    ["patientsWithMobility"] = perioMobilityPatients,
                    ["mobilityBreakdown"] = TopDict(perioMobilityBreakdown),
                    ["patientsWithFurcation"] = perioFurcationPatients,
                    ["furcationBreakdown"] = TopDict(perioFurcationBreakdown),
                },
                ["endodontia"] = new Dictionary<string, object>
                {
                    ["evaluatedPatients"] = endoEvaluatedPatients,
                    ["pulparDiagnoses"] = TopDict(endoPulpar),
                    ["periapicalDiagnoses"] = TopDict(endoPeriapical),
                    ["indicatedTreatments"] = TopDict(endoIndicated),
                    ["radiographicFindings"] = TopDict(endoRadiographic),
                    ["vitalityTests"] = TopDict(endoVitality),
                    ["totalCanalsTreated"] = endoTotalCanals,
                    ["totalInterventions"] = endoTotalInterventions,
                },
                ["ppr"] = new Dictionary<string, object>
                {
                    ["evaluatedPatients"] = pprEvaluatedPatients,
                    ["kennedyClasses"] = TopDict(pprKennedy),
                    ["arches"] = TopDict(pprArches),
                    ["preparations"] = TopDict(pprPreparations),
                    ["totalDirectRetainers"] = pprDirectRetainers,
                    ["totalIndirectRetainers"] = pprIndirectRetainers,
                    ["totalGuidePlanes"] = pprGuidePlanes,
                },
                ["dtmRisks"] = dtmRisks,
                ["dtmDetails"] = new Dictionary<string, object>
                {
                    ["evaluatedPatients"] = dtmEvaluatedPatients,
                    ["totalTreatments"] = dtmTotalTreatments,
                    ["patientsWithTreatment"] = dtmPatientsWithTreatment,
                    ["topTreatments"] = TopDict(dtmTopTreatments, 10),
                    ["patientsWithShadeRecord"] = dtmPatientsWithShade,
                    ["patientsWithWhitening"] = dtmPatientsWithWhitening,
                },
                ["pediatric"] = new Dictionary<string, object>
                {
                    ["evaluatedSheets"] = uniquePedOrPeriPatients,
                    ["odontopediatriaPatients"] = sheetPatientCounts["odontopediatria"],
                    ["periogramaPatients"] = sheetPatientCounts["periograma"],
                    ["ipvMean"] = Mean(ipvValues),
                    ["ipvMedian"] = Median(ipvValues),
                    ["isgMean"] = Mean(isgValues),
                    ["isgMedian"] = Median(isgValues),
                    ["angleOcclusion"] = angleOcclusionCounts,
                    ["facialProfile"] = facialProfileCounts,
                    ["cariesProfile"] = cariesProfileCounts,
                    ["radiographicFindings"] = TopDict(pedRxFindings),
                    ["dentalAnomalies"] = TopDict(pedAnomalies),
                    ["invasiveProcedures"] = TopDict(pedInvasiveProcs),
                    ["prePostNatalAndHygiene"] = TopDict(pedPrePostHygiene),
                    ["behaviorProfile"] = TopDict(pedBehavior),
                    ["motherEducation"] = TopDict(pedMotherEdu),
                    ["dentitionClassification"] = TopDict(pedDentitionClass),
                },
                ["sheetCounts"] = sheetPatientCounts,
            },
            ["longitudinal"] = new Dictionary<string, object>
            {
                ["ipvEvolution"] = new Dictionary<string, object>
                {
                    ["pairedPatients"] = ipvV1List.Count,
                    ["meanV1"] = Mean(ipvV1List),
                    ["meanLatest"] = Mean(ipvVNList),
                    ["delta"] = Math.Round(Mean(ipvVNList) - Mean(ipvV1List), 1),
                },
                ["isgEvolution"] = new Dictionary<string, object>
                {
                    ["pairedPatients"] = isgV1List.Count,
                    ["meanV1"] = Mean(isgV1List),
                    ["meanLatest"] = Mean(isgVNList),
                    ["delta"] = Math.Round(Mean(isgVNList) - Mean(isgV1List), 1),
                },
                ["treatmentPlans"] = new Dictionary<string, object>
                {
                    ["totalPlans"] = totalPlans,
                    ["approvedPlans"] = approvedPlans,
                    ["completedPlans"] = completedPlans,
                    ["completionRate"] = Pct(completedPlans, totalPlans),
                    ["avgDaysToComplete"] = Mean(planCompletionDays),
                    ["procedures"] = procedureBreakdown,
                },
                ["prescriptionsAndCertificates"] = new Dictionary<string, object>
                {
                    ["totalPrescriptions"] = filteredPrescriptions.Count,
                    ["topMedications"] = topMedications,
                    ["totalCertificates"] = filteredCertificates.Count,
                    ["avgRestDays"] = avgRestDays,
                    ["topCids"] = topCids,
                },
                ["monthlyTrend"] = monthlyTrend,
            },
            ["management"] = new Dictionary<string, object>
            {
                ["totalAppointments"] = totalAppts,
                ["completedAppointments"] = completedAppts,
                ["missedAppointments"] = missedAppts,
                ["cancelledAppointments"] = cancelledAppts,
                ["absenteeismRate"] = Pct(missedAppts, totalAppts),
                ["completionRate"] = Pct(completedAppts, totalAppts),
                ["statusBreakdown"] = statusBreakdown,
                ["absenteeismByClinic"] = absenteeismByClinic,
                ["absenteeismByWeekday"] = absenteeismByWeekday,
                ["absenteeismByPeriod"] = absenteeismByPeriod,
                ["timing"] = new Dictionary<string, object>
                {
                    ["avgWaitMinutes"] = Mean(waitMinutes),
                    ["avgDelayMinutes"] = Mean(delayMinutes),
                    ["avgDurationMinutes"] = Mean(durationMinutes),
                    ["samples"] = durationMinutes.Count,
                },
                ["productivityByStudent"] = productivityByStudent,
                ["productivityByProfessor"] = productivityByProfessor,
                ["waitList"] = new Dictionary<string, object>
                {
                    ["total"] = filteredWaitList.Count,
                    ["pending"] = filteredWaitList.Count(w => !w.IsResolved),
                    ["resolved"] = filteredWaitList.Count(w => w.IsResolved),
                    ["avgWaitDays"] = Mean(waitDaysList),
                },
                ["referrals"] = new Dictionary<string, object>
                {
                    ["totalReferrals"] = totalReferrals,
                    ["patientsReferred"] = patientsReferred,
                    ["byDestination"] = TopDict(referralsByDestination, 10),
                    ["byOrigin"] = TopDict(referralsByOrigin, 10),
                    ["bySpecialty"] = TopDict(referralsBySpecialty, 10),
                    ["byPriority"] = TopDict(referralsByPriority, 10),
                },
            },
            ["quality"] = new Dictionary<string, object>
            {
                ["completeness"] = completeness,
                ["governance"] = new Dictionary<string, object>
                {
                    ["totalEvolutions"] = totalEvos,
                    ["signedEvolutions"] = signedEvos,
                    ["pendingSignatures"] = totalEvos - signedEvos,
                    ["signedRate"] = Pct(signedEvos, totalEvos),
                    ["avgHoursToSign"] = Mean(signHours),
                },
                ["lgpd"] = new Dictionary<string, object>
                {
                    ["adherentPatients"] = lgpdAdherent,
                    ["totalPatients"] = scopedCount,
                    ["adherenceRate"] = Pct(lgpdAdherent, scopedCount),
                },
                ["attachments"] = new Dictionary<string, object>
                {
                    ["totalFiles"] = totalAttachmentFiles,
                    ["patientsWithFiles"] = patientsWithAttachments,
                    ["avgPerPatient"] = patientsWithAttachments > 0 ? Math.Round((double)totalAttachmentFiles / patientsWithAttachments, 1) : 0.0,
                    ["byType"] = TopDict(attachmentsByType, 10),
                },
                ["audit"] = new Dictionary<string, object>
                {
                    ["totalChangeLogs"] = filteredChangeLogs.Count,
                    ["patientsWithChanges"] = filteredChangeLogs.Select(l => l.PatientId).Distinct().Count(),
                    ["recentChanges30d"] = filteredChangeLogs.Count(l => l.Timestamp >= auditCutoff30d),
                    ["topEditors"] = auditTopEditors,
                },
            },
            ["patientDataset"] = patientDataset,
        };

        if (hadLoadError)
        {
            payload["partialData"] = true;
        }
        else
        {
            _cache?.Set(cacheKey, payload, new MemoryCacheEntryOptions
            {
                AbsoluteExpirationRelativeToNow = TimeSpan.FromSeconds(30),
                Size = 1
            });
        }
        return payload;
    }

    private static DateTime NormalizeUtc(DateTime dt) =>
        dt.Kind == DateTimeKind.Utc
            ? dt
            : dt.Kind == DateTimeKind.Local
                ? dt.ToUniversalTime()
                : DateTime.SpecifyKind(dt, DateTimeKind.Utc);

    private static bool IsMissingSchemaError(Exception ex)
    {
        Exception? cur = ex;
        while (cur != null)
        {
            if (cur is Npgsql.PostgresException pg &&
                (pg.SqlState == "42P01" || pg.SqlState == "42703"))
            {
                return true;
            }
            cur = cur.InnerException;
        }
        return false;
    }

    private async Task<List<T>> SafeLoadAsync<T>(Func<Task<List<T>>> loader, Action? onError = null)
    {
        try
        {
            return await loader();
        }
        catch (Exception ex) when (IsMissingSchemaError(ex))
        {
            onError?.Invoke();
            _logger?.LogWarning(ex, "Tabela ou coluna ausente ao carregar dados de {EntityType} para relatório (SqlState 42P01/42703).", typeof(T).Name);
            return new List<T>();
        }
    }

    private static string SafeJsonString(JsonElement el) => el.ValueKind switch
    {
        JsonValueKind.String => (el.GetString() ?? string.Empty).Trim(),
        JsonValueKind.Number => el.GetRawText().Trim(),
        JsonValueKind.True => "true",
        JsonValueKind.False => "false",
        _ => string.Empty,
    };

    private static int ComputeAge(DateTime birthDate, DateTime now)
    {
        var age = now.Year - birthDate.Year;
        if (birthDate.Date > now.Date.AddYears(-age)) age--;
        return Math.Max(0, age);
    }

    private static string AgeGroupLabel(int age) => age switch
    {
        <= 5 => "0-5 anos",
        <= 11 => "6-11 anos",
        <= 17 => "12-17 anos",
        <= 29 => "18-29 anos",
        <= 49 => "30-49 anos",
        <= 64 => "50-64 anos",
        _ => "65+ anos",
    };

    private static string NormalizeGender(string? g)
    {
        var s = (g ?? "").Trim().ToUpperInvariant();
        if (s.StartsWith("M")) return "Masculino";
        if (s.StartsWith("F")) return "Feminino";
        return "Não informado / Outro";
    }

    private static double Mean(List<double> values) =>
        values.Count == 0 ? 0.0 : Math.Round(values.Average(), 1);

    private static double Median(List<double> values)
    {
        if (values.Count == 0) return 0.0;
        var sorted = values.OrderBy(v => v).ToList();
        int mid = sorted.Count / 2;
        double med = sorted.Count % 2 == 0 ? (sorted[mid - 1] + sorted[mid]) / 2.0 : sorted[mid];
        return Math.Round(med, 1);
    }

    private static double StdDev(List<double> values)
    {
        if (values.Count <= 1) return 0.0;
        double avg = values.Average();
        double sumSq = values.Sum(v => Math.Pow(v - avg, 2));
        return Math.Round(Math.Sqrt(sumSq / (values.Count - 1)), 1);
    }

    private static bool IsTruthyJson(JsonElement el) =>
        el.ValueKind == JsonValueKind.True ||
        (el.ValueKind == JsonValueKind.String &&
         (el.GetString()?.Trim().Equals("true", StringComparison.OrdinalIgnoreCase) == true ||
          el.GetString()?.Trim().Equals("sim", StringComparison.OrdinalIgnoreCase) == true ||
          el.GetString()?.Trim() == "1"));

    private static bool IsPositiveTestResult(string? raw)
    {
        var norm = (raw ?? "").Trim().ToLowerInvariant();
        if (string.IsNullOrEmpty(norm)) return false;
        if (norm.Contains("negativ") || norm.Contains("não reag") || norm.Contains("nao reag") || norm == "não" || norm == "nao")
            return false;
        return norm.Contains("positiv") || norm.Contains("reagent") || norm.Contains('+') || norm == "sim";
    }

    private static (double? Systolic, double? Diastolic) TryParseBloodPressure(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return (null, null);
        var match = Regex.Match(raw, @"(\d{1,3})\s*[/xX\-]\s*(\d{1,3})");
        if (!match.Success) return (null, null);
        if (!double.TryParse(match.Groups[1].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var sys) ||
            !double.TryParse(match.Groups[2].Value, NumberStyles.Integer, CultureInfo.InvariantCulture, out var dia))
        {
            return (null, null);
        }
        // Converte notação abreviada brasileira (ex.: 12/8 -> 120/80, 14/9 -> 140/90)
        if (sys is >= 5 and <= 30 && dia is >= 3 and <= 20)
        {
            sys *= 10;
            dia *= 10;
        }
        if (sys is >= 50 and <= 300 && dia is >= 30 and <= 200)
            return (sys, dia);
        return (null, null);
    }

    private static double? TryParseFirstDouble(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        var match = Regex.Match(raw, @"\d+(?:[.,]\d+)?");
        if (!match.Success) return null;
        var norm = match.Value.Replace(',', '.');
        return double.TryParse(norm, NumberStyles.Float, CultureInfo.InvariantCulture, out var v) ? v : null;
    }

    private static void RecordUniqueComorb(
        HashSet<string> patientSet,
        Dictionary<string, int> comorbiditiesCount,
        string label)
    {
        if (patientSet.Add(label))
        {
            comorbiditiesCount[label] = comorbiditiesCount.GetValueOrDefault(label) + 1;
        }
    }

    private sealed class AnamneseParseResult
    {
        public bool HasComorbidity;
        public bool HasHypertension;
        public bool HasDiabetes;
        public bool IsSmoker;
        public bool UsesAlcohol;
        public bool UsesContinuousMedication;
        public bool UsesNonContinuousMedication;
        public bool UnderMedicalTreatment;
        public bool HasStressSymptoms;
        public bool HasPoorHygiene;
        public bool HasCurrentPain;
        public bool HasDryMouth;
        public bool UsesProsthesisOrAppliance;
        public bool HasAllergy;
        public bool HasDeleteriousHabit;
        public bool HasToothMobility;
        public int BloodPressureReadings;
        public int NormalBpReadings;
        public int ElevatedBpReadings;
    }

    private static AnamneseParseResult ParseAnamnese(
        string json,
        HashSet<string> patientComorbSet,
        Dictionary<string, int> comorbiditiesCount,
        List<double> bpSystolicValues,
        List<double> bpDiastolicValues,
        List<double> bpPulseValues,
        List<double> painIntensities,
        Dictionary<string, int> painTypes,
        Dictionary<string, int> dentalGingivalFindings,
        Dictionary<string, int> plaqueRetentionFactors,
        Dictionary<string, int> oralHygieneCounts,
        Dictionary<string, int> applianceProsthesisCounts,
        Dictionary<string, int> stressSymptomsCounts)
    {
        var result = new AnamneseParseResult();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return result;

            void RecordComorb(string label, bool isAllergy = false)
            {
                RecordUniqueComorb(patientComorbSet, comorbiditiesCount, label);
                if (isAllergy) result.HasAllergy = true;
                else result.HasComorbidity = true;
            }

            // Cuidado médico e medicamentos
            if (root.TryGetProperty("tratamentoMedico", out var tm) && tm.ValueKind == JsonValueKind.Object &&
                tm.TryGetProperty("sim", out var tms) && IsTruthyJson(tms))
            {
                result.UnderMedicalTreatment = true;
            }

            bool usaMedsFlag = root.TryGetProperty("usaMedicamentos", out var umEl) && IsTruthyJson(umEl);
            bool hasMedText = root.TryGetProperty("medicamentosAtuais", out var maEl) &&
                maEl.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(maEl.GetString());
            if (usaMedsFlag || hasMedText)
            {
                result.UsesContinuousMedication = true;
            }

            if (root.TryGetProperty("medicamentosNaoContinuos", out var mncEl) &&
                mncEl.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(mncEl.GetString()))
            {
                result.UsesNonContinuousMedication = true;
            }

            if (root.TryGetProperty("sistemico", out var sis) && sis.ValueKind == JsonValueKind.Object)
            {
                bool CheckFlag(string prop, string label, bool isAllergy = false)
                {
                    if (sis.TryGetProperty(prop, out var node) && node.ValueKind == JsonValueKind.Object &&
                        node.TryGetProperty("sim", out var simVal) && IsTruthyJson(simVal))
                    {
                        RecordComorb(label, isAllergy);
                        return true;
                    }
                    return false;
                }

                CheckFlag("cardiacos", "Problemas Cardíacos");
                CheckFlag("marcapassoValvula", "Marca-passo / Válvula Cardíaca");
                CheckFlag("febreReumatica", "Febre Reumática");
                if (CheckFlag("diabetes", "Diabetes")) result.HasDiabetes = true;
                CheckFlag("alergia", "Alergias", isAllergy: true);
                CheckFlag("problemasAnestesicos", "Problemas com Anestésicos", isAllergy: true);
                CheckFlag("digestivos", "Problemas Digestivos");
                CheckFlag("figado", "Problemas Hepáticos");
                CheckFlag("renais", "Problemas Renais");
                CheckFlag("respiratorios", "Distúrbios Respiratórios");
                CheckFlag("sinusite", "Sinusite");
                CheckFlag("neurologicos", "Problemas Neurológicos");
                CheckFlag("coagulacao", "Distúrbios de Coagulação");
                CheckFlag("hemorragia", "História de Hemorragia");
                CheckFlag("cirurgias", "Cirurgias / Enfermidade Grave");
                CheckFlag("osteoporose", "Osteoporose");
                CheckFlag("doencaVenerea", "Doença Venérea (IST)");
                CheckFlag("tuberculoseHanseniase", "Tuberculose / Hanseníase");

                if (sis.TryGetProperty("inflamatorias", out var inf) && inf.ValueKind == JsonValueKind.Object)
                {
                    bool sim = inf.TryGetProperty("sim", out var s) && IsTruthyJson(s);
                    bool reum = inf.TryGetProperty("reumatismo", out var r) && IsTruthyJson(r);
                    bool artr = inf.TryGetProperty("artriteReumatoide", out var a) && IsTruthyJson(a);
                    bool qual = inf.TryGetProperty("qual", out var q) && q.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(q.GetString());
                    if (sim || reum || artr || qual) RecordComorb("Enfermidades Inflamatórias");
                }

                if (sis.TryGetProperty("gravidez", out var grav) && grav.ValueKind == JsonValueKind.Object)
                {
                    if (grav.TryGetProperty("sim", out var gs) && IsTruthyJson(gs)) RecordComorb("Gestante");
                    if (grav.TryGetProperty("amamentando", out var ga) && IsTruthyJson(ga)) RecordComorb("Amamentando");
                }

                if (sis.TryGetProperty("hepatite", out var hep) && hep.ValueKind == JsonValueKind.Object)
                {
                    bool sim = hep.TryGetProperty("sim", out var hs) && IsTruthyJson(hs);
                    string? res = hep.TryGetProperty("resultado", out var hr) && hr.ValueKind == JsonValueKind.String ? hr.GetString() : null;
                    if (sim || IsPositiveTestResult(res)) RecordComorb("Hepatite");
                }

                if (sis.TryGetProperty("hiv", out var hiv) && hiv.ValueKind == JsonValueKind.Object)
                {
                    bool sim = hiv.TryGetProperty("sim", out var hs) && IsTruthyJson(hs);
                    string? res = hiv.TryGetProperty("resultado", out var hr) && hr.ValueKind == JsonValueKind.String ? hr.GetString() : null;
                    if (sim || IsPositiveTestResult(res)) RecordComorb("HIV / AIDS");
                }

                // Pressão Arterial: evita falso positivo quando aferição é normal e hipertensão = Não
                if (sis.TryGetProperty("pressao", out var pr) && pr.ValueKind == JsonValueKind.Object)
                {
                    bool sim = pr.TryGetProperty("sim", out var ps) && IsTruthyJson(ps);
                    bool usaMeds = pr.TryGetProperty("usaMeds", out var um) && IsTruthyJson(um);
                    string qualStr = pr.TryGetProperty("qual", out var q) && q.ValueKind == JsonValueKind.String ? (q.GetString() ?? "").Trim() : "";
                    string pulsoStr = pr.TryGetProperty("pulso", out var pl) && pl.ValueKind == JsonValueKind.String ? (pl.GetString() ?? "").Trim() : "";
                    string tipo = pr.TryGetProperty("tipoPressao", out var tp) && tp.ValueKind == JsonValueKind.String ? (tp.GetString() ?? "").Trim() : "";
                    bool tipoAlta = tipo.Contains("alta", StringComparison.OrdinalIgnoreCase) || tipo.Contains("hipert", StringComparison.OrdinalIgnoreCase);
                    bool tipoBaixa = tipo.Contains("baixa", StringComparison.OrdinalIgnoreCase) || tipo.Contains("hipot", StringComparison.OrdinalIgnoreCase);
                    bool tipoAlterado = !string.IsNullOrEmpty(tipo) && !tipo.Equals("normal", StringComparison.OrdinalIgnoreCase);

                    bool hasElevatedReading = false;
                    bool hasLowReading = false;
                    int afericoesCount = 0;

                    void InspectReading(string? bpRaw, string? pulseRaw)
                    {
                        bool anyVal = !string.IsNullOrWhiteSpace(bpRaw) || !string.IsNullOrWhiteSpace(pulseRaw);
                        if (!anyVal) return;
                        afericoesCount++;

                        var (sys, dia) = TryParseBloodPressure(bpRaw);
                        if (sys.HasValue && dia.HasValue)
                        {
                            bpSystolicValues.Add(sys.Value);
                            bpDiastolicValues.Add(dia.Value);
                            if (sys.Value >= 140 || dia.Value >= 90)
                            {
                                hasElevatedReading = true;
                                result.ElevatedBpReadings++;
                            }
                            else if (sys.Value < 90 || dia.Value < 60)
                            {
                                hasLowReading = true;
                            }
                            else
                            {
                                result.NormalBpReadings++;
                            }
                        }

                        var pulse = TryParseFirstDouble(pulseRaw);
                        if (pulse.HasValue && pulse.Value is >= 30 and <= 250)
                        {
                            bpPulseValues.Add(pulse.Value);
                        }
                    }

                    if (pr.TryGetProperty("afericoes", out var afArr) && afArr.ValueKind == JsonValueKind.Array && afArr.GetArrayLength() > 0)
                    {
                        foreach (var item in afArr.EnumerateArray())
                        {
                            if (item.ValueKind != JsonValueKind.Object) continue;
                            string? bpVal = item.TryGetProperty("qual", out var iq) && iq.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(iq.GetString())
                                ? iq.GetString()
                                : (item.TryGetProperty("pressure", out var ip) && ip.ValueKind == JsonValueKind.String ? ip.GetString() : null);
                            string? pVal = item.TryGetProperty("pulso", out var ipu) && ipu.ValueKind == JsonValueKind.String ? ipu.GetString() : null;
                            InspectReading(bpVal, pVal);
                        }
                    }
                    else if (!string.IsNullOrWhiteSpace(qualStr) || !string.IsNullOrWhiteSpace(pulsoStr))
                    {
                        InspectReading(qualStr, pulsoStr);
                    }

                    result.BloodPressureReadings += afericoesCount;

                    // Só classifica como Hipertensão / P.A. alterada se houver indicação clínica ou valor alterado (≥140/90)
                    if (sim || usaMeds || tipoAlta || (tipoAlterado && !tipoBaixa) || hasElevatedReading)
                    {
                        RecordComorb("Hipertensão / Pressão Arterial");
                        result.HasHypertension = true;
                    }
                    else if (tipoBaixa || hasLowReading)
                    {
                        RecordComorb("Hipotensão Arterial");
                    }
                }
            }

            if (root.TryGetProperty("radiacaoQuimio", out var rq) && rq.ValueKind == JsonValueKind.Object &&
                rq.TryGetProperty("sim", out var rqs) && IsTruthyJson(rqs))
                RecordComorb("Radiação / Quimioterapia");

            if (root.TryGetProperty("tratamentoPsiquiatrico", out var psi) && psi.ValueKind == JsonValueKind.Object &&
                psi.TryGetProperty("sim", out var psis) && IsTruthyJson(psis))
                RecordComorb("Tratamento Psiquiátrico");

            if (root.TryGetProperty("substanciasControladas", out var sc) && sc.ValueKind == JsonValueKind.Object &&
                sc.TryGetProperty("sim", out var scs) && IsTruthyJson(scs))
                RecordComorb("Substâncias Controladas");

            if (root.TryGetProperty("clinica2Comorbidades", out var c2) && c2.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in c2.EnumerateArray())
                {
                    if (item.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(item.GetString()))
                        RecordComorb(item.GetString()!.Trim());
                }
            }

            if (root.TryGetProperty("cefaleiaEnxaqueca", out var cef) && cef.ValueKind == JsonValueKind.Object)
            {
                if (cef.TryGetProperty("cefaleiaSim", out var cs) && IsTruthyJson(cs)) RecordComorb("Cefaleia");
                if (cef.TryGetProperty("tratamentoEnxaqueca", out var te) && IsTruthyJson(te)) RecordComorb("Enxaqueca");
            }

            if (root.TryGetProperty("tabagismo", out var tab) && tab.ValueKind == JsonValueKind.Object)
            {
                if (tab.TryGetProperty("fumante", out var tf) && IsTruthyJson(tf))
                {
                    RecordUniqueComorb(patientComorbSet, comorbiditiesCount, "Tabagismo (Fumante)");
                    result.IsSmoker = true;
                    result.HasDeleteriousHabit = true;
                }
                if (tab.TryGetProperty("exFumante", out var tef) && IsTruthyJson(tef))
                {
                    RecordUniqueComorb(patientComorbSet, comorbiditiesCount, "Ex-fumante");
                }
            }

            if (root.TryGetProperty("alcool", out var alc) && alc.ValueKind == JsonValueKind.Object &&
                alc.TryGetProperty("sim", out var asim) && IsTruthyJson(asim))
            {
                RecordUniqueComorb(patientComorbSet, comorbiditiesCount, "Etilismo / Álcool");
                result.UsesAlcohol = true;
                result.HasDeleteriousHabit = true;
            }

            if (root.TryGetProperty("drogas", out var drg) && drg.ValueKind == JsonValueKind.Object &&
                drg.TryGetProperty("sim", out var dsim) && IsTruthyJson(dsim))
            {
                RecordUniqueComorb(patientComorbSet, comorbiditiesCount, "Uso de Drogas");
                result.HasDeleteriousHabit = true;
            }

            // Estresse
            if (root.TryGetProperty("estresse", out var est) && est.ValueKind == JsonValueKind.Object)
            {
                bool hasAnyStress = false;
                if (est.TryGetProperty("sintomas", out var sArr) && sArr.ValueKind == JsonValueKind.Array)
                {
                    foreach (var s in sArr.EnumerateArray())
                    {
                        var label = s.ValueKind == JsonValueKind.String ? (s.GetString() ?? "").Trim() : "";
                        if (!string.IsNullOrEmpty(label))
                        {
                            stressSymptomsCounts[label] = stressSymptomsCounts.GetValueOrDefault(label) + 1;
                            hasAnyStress = true;
                        }
                    }
                }
                if (est.TryGetProperty("desordemQual", out var dq) && dq.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(dq.GetString()))
                    hasAnyStress = true;
                if (hasAnyStress) result.HasStressSymptoms = true;
            }

            // Boca seca / ardor
            if (root.TryGetProperty("sintomasBocaSecaArdor", out var bsa) && bsa.ValueKind == JsonValueKind.Object &&
                bsa.TryGetProperty("sim", out var bsas) && IsTruthyJson(bsas))
            {
                result.HasDryMouth = true;
            }

            // História Dental / Gengival
            if (root.TryGetProperty("dentalGengival", out var dg) && dg.ValueKind == JsonValueKind.Object)
            {
                var dgMap = new (string Key, string Label)[]
                {
                    ("doencaGengival", "Doença gengival"),
                    ("tratamentoGengival", "Tratamento gengival prévio"),
                    ("sangraFacil", "Sangramento gengival fácil"),
                    ("mobilidade", "Mobilidade dentária relatada"),
                    ("dentesDoem", "Dor nos dentes"),
                    ("halitose", "Halitose"),
                    ("alimentosPrendem", "Impactação alimentar"),
                };
                foreach (var (k, label) in dgMap)
                {
                    if (dg.TryGetProperty(k, out var val) && IsTruthyJson(val))
                    {
                        dentalGingivalFindings[label] = dentalGingivalFindings.GetValueOrDefault(label) + 1;
                        if (k == "mobilidade") result.HasToothMobility = true;
                    }
                }
            }

            // Fatores Retentivos de Placa
            if (root.TryGetProperty("fatoresRetentivosPlaca", out var frp) && frp.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in frp.EnumerateArray())
                {
                    var label = item.ValueKind == JsonValueKind.String ? (item.GetString() ?? "").Trim() : "";
                    if (!string.IsNullOrEmpty(label))
                        plaqueRetentionFactors[label] = plaqueRetentionFactors.GetValueOrDefault(label) + 1;
                }
            }

            // Hábitos Bucais
            if (root.TryGetProperty("habitosBucais", out var hb) && hb.ValueKind == JsonValueKind.Object)
            {
                if (hb.TryGetProperty("respiradorBucal", out var rb) && IsTruthyJson(rb))
                {
                    RecordUniqueComorb(patientComorbSet, comorbiditiesCount, "Respiração Bucal");
                    result.HasDeleteriousHabit = true;
                }
                foreach (var hKey in new[] { "bruxismo", "apertaDia", "apertaNoite", "roerUnhas", "chuparDedo", "morderObjetos" })
                {
                    if (hb.TryGetProperty(hKey, out var hv) && IsTruthyJson(hv)) result.HasDeleteriousHabit = true;
                }
            }

            // Aparelho e Prótese
            if (root.TryGetProperty("aparelhoProtese", out var ap) && ap.ValueKind == JsonValueKind.Object)
            {
                if (ap.TryGetProperty("aparelhoSim", out var a1) && IsTruthyJson(a1))
                {
                    applianceProsthesisCounts["Usa aparelho ortodôntico"] = applianceProsthesisCounts.GetValueOrDefault("Usa aparelho ortodôntico") + 1;
                    result.UsesProsthesisOrAppliance = true;
                }
                if (ap.TryGetProperty("aparelhoJaUsou", out var a2) && IsTruthyJson(a2))
                {
                    applianceProsthesisCounts["Já usou aparelho ortodôntico"] = applianceProsthesisCounts.GetValueOrDefault("Já usou aparelho ortodôntico") + 1;
                }
                if (ap.TryGetProperty("usaProtese", out var a3) && IsTruthyJson(a3))
                {
                    applianceProsthesisCounts["Usa prótese dentária"] = applianceProsthesisCounts.GetValueOrDefault("Usa prótese dentária") + 1;
                    result.UsesProsthesisOrAppliance = true;
                }
            }

            // Higiene Bucal / Controle de Placa (Clínicas II, IV e V)
            if (root.TryGetProperty("higiene", out var hig) && hig.ValueKind == JsonValueKind.Object)
            {
                string cond4 = hig.TryGetProperty("condicaoClinica4", out var c4) && c4.ValueKind == JsonValueKind.String ? (c4.GetString() ?? "").Trim() : "";
                if (!string.IsNullOrEmpty(cond4))
                {
                    var lbl = $"Condição: {cond4}";
                    oralHygieneCounts[lbl] = oralHygieneCounts.GetValueOrDefault(lbl) + 1;
                    if (cond4.Equals("Deficiente", StringComparison.OrdinalIgnoreCase)) result.HasPoorHygiene = true;
                }

                string adeq = hig.TryGetProperty("consideraAdequada", out var ad) && ad.ValueKind == JsonValueKind.String ? (ad.GetString() ?? "").Trim() : "";
                if (adeq.Equals("Não", StringComparison.OrdinalIgnoreCase) || adeq.Equals("Nao", StringComparison.OrdinalIgnoreCase))
                {
                    oralHygieneCounts["Higiene inadequada (autorrelato)"] = oralHygieneCounts.GetValueOrDefault("Higiene inadequada (autorrelato)") + 1;
                    result.HasPoorHygiene = true;
                }
                else if (adeq.Equals("Sim", StringComparison.OrdinalIgnoreCase))
                {
                    oralHygieneCounts["Higiene adequada (autorrelato)"] = oralHygieneCounts.GetValueOrDefault("Higiene adequada (autorrelato)") + 1;
                }

                if (hig.TryGetProperty("usaFio", out var uf) && IsTruthyJson(uf))
                    oralHygieneCounts["Usa fio dental"] = oralHygieneCounts.GetValueOrDefault("Usa fio dental") + 1;
                if (hig.TryGetProperty("usaBochecho", out var ub) && IsTruthyJson(ub))
                    oralHygieneCounts["Usa enxaguante / bochecho"] = oralHygieneCounts.GetValueOrDefault("Usa enxaguante / bochecho") + 1;
            }

            // Avaliação da Dor (Clínica II e legada)
            string dorStatus = root.TryGetProperty("dor", out var dorEl) && dorEl.ValueKind == JsonValueKind.String ? (dorEl.GetString() ?? "").Trim() : "";
            double? painScale = root.TryGetProperty("dorIntensidadeEscala", out var scaleEl)
                ? TryParseFirstDouble(SafeJsonString(scaleEl))
                : null;
            bool hasPainTypes = false;
            if (root.TryGetProperty("dorTipos", out var dtArr) && dtArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in dtArr.EnumerateArray())
                {
                    var lbl = item.ValueKind == JsonValueKind.String ? (item.GetString() ?? "").Trim() : "";
                    if (!string.IsNullOrEmpty(lbl))
                    {
                        painTypes[lbl] = painTypes.GetValueOrDefault(lbl) + 1;
                        hasPainTypes = true;
                    }
                }
            }
            if (painScale.HasValue && painScale.Value >= 1 && painScale.Value <= 10)
            {
                painIntensities.Add(painScale.Value);
            }
            if (dorStatus.Equals("Presente", StringComparison.OrdinalIgnoreCase) ||
                dorStatus.Equals("Sim", StringComparison.OrdinalIgnoreCase) ||
                (painScale.HasValue && painScale.Value > 0) ||
                hasPainTypes)
            {
                result.HasCurrentPain = true;
            }
        }
        catch { }
        return result;
    }

    private static bool ParseExameExtraoral(string json, Dictionary<string, int> extraoralFindings)
    {
        bool any = false;
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return false;

            foreach (var prop in root.EnumerateObject())
            {
                if (IsTruthyJson(prop.Value))
                {
                    var label = prop.Name.Trim();
                    if (!string.IsNullOrEmpty(label))
                    {
                        extraoralFindings[label] = extraoralFindings.GetValueOrDefault(label) + 1;
                        any = true;
                    }
                }
            }
        }
        catch { }
        return any;
    }

    private sealed class IntraoralParseResult
    {
        public bool HasAnyFinding;
        public bool HasCaries;
        public bool HasPulpExposure;
        public bool HasPocket4mm;
        public bool HasMobility;
        public bool HasMalocclusion;
        public double? PocketDepthMm;
    }

    private static IntraoralParseResult ParseExameIntraoral(
        string json,
        Dictionary<string, int> softTissueCounts,
        Dictionary<string, int> dentalCounts,
        List<double> pocketDepths)
    {
        var result = new IntraoralParseResult();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return result;

            if (root.TryGetProperty("moles", out var moles) && moles.ValueKind == JsonValueKind.Object)
            {
                foreach (var prop in moles.EnumerateObject())
                {
                    if (!IsTruthyJson(prop.Value)) continue;
                    var label = prop.Name.Trim();
                    if (string.IsNullOrEmpty(label)) continue;
                    softTissueCounts[label] = softTissueCounts.GetValueOrDefault(label) + 1;
                    result.HasAnyFinding = true;
                    if (label.Contains("Bolsa", StringComparison.OrdinalIgnoreCase))
                        result.HasPocket4mm = true;
                }
            }

            if (root.TryGetProperty("profundidade", out var profEl))
            {
                var raw = SafeJsonString(profEl);
                var depth = TryParseFirstDouble(raw);
                if (depth.HasValue && depth.Value > 0 && depth.Value <= 25)
                {
                    pocketDepths.Add(depth.Value);
                    result.PocketDepthMm = depth.Value;
                    if (depth.Value >= 4)
                    {
                        result.HasPocket4mm = true;
                        result.HasAnyFinding = true;
                    }
                }
            }

            if (root.TryGetProperty("dentais", out var dentais) && dentais.ValueKind == JsonValueKind.Object)
            {
                foreach (var prop in dentais.EnumerateObject())
                {
                    if (!IsTruthyJson(prop.Value)) continue;
                    var label = prop.Name.Trim();
                    if (string.IsNullOrEmpty(label)) continue;
                    dentalCounts[label] = dentalCounts.GetValueOrDefault(label) + 1;
                    result.HasAnyFinding = true;
                    var low = label.ToLowerInvariant();
                    if (low.Contains("cárie") || low.Contains("carie")) result.HasCaries = true;
                    if (low.Contains("exposição pulpar") || low.Contains("exposicao pulpar")) result.HasPulpExposure = true;
                    if (low.Contains("mobilidade")) result.HasMobility = true;
                    if (low.Contains("infra-oclus") || low.Contains("sobre-oclus")) result.HasMalocclusion = true;
                }
            }
        }
        catch { }
        return result;
    }

    private sealed class PeriogramaParseResult
    {
        public double? Ipv;
        public double? Isg;
        public double? MaxProbingDepth;
        public bool HasPocket4mm;
        public bool HasPocket6mm;
        public bool HasSuppuration;
        public bool HasMobility;
        public bool HasSevereMobility;
        public bool HasFurcation;
        public bool HasSevereFurcation;
    }

    private static PeriogramaParseResult ComputePeriogramaMetrics(
        string json,
        Dictionary<string, int> examTypes,
        List<double> allProbingDepths,
        List<double> allRecessions,
        List<double> allNicValues,
        Dictionary<string, int> mobilityBreakdown,
        Dictionary<string, int> furcationBreakdown)
    {
        var result = new PeriogramaParseResult();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;

            string rawTipo = (root.TryGetProperty("tipo", out var tEl) || root.TryGetProperty("Tipo", out tEl)) && tEl.ValueKind == JsonValueKind.String
                ? (tEl.GetString() ?? "").Trim().ToLowerInvariant()
                : "";
            if (!string.IsNullOrEmpty(rawTipo))
            {
                var tipoLabel = rawTipo switch
                {
                    "primeiro" => "Primeiro Exame",
                    "reavaliacao" => "Reavaliação",
                    "manutencao" => "Manutenção",
                    _ => rawTipo,
                };
                examTypes[tipoLabel] = examTypes.GetValueOrDefault(tipoLabel) + 1;
            }

            if (!root.TryGetProperty("dentes", out var dentes) && !root.TryGetProperty("Dentes", out dentes))
                return result;
            if (dentes.ValueKind != JsonValueKind.Array) return result;

            int totalSites = 0;
            int plaqueSites = 0;
            int bleedingSites = 0;
            double maxPd = 0;
            int maxMobility = 0;
            var furcationFound = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

            foreach (var tooth in dentes.EnumerateArray())
            {
                if (tooth.ValueKind != JsonValueKind.Object) continue;
                if (!tooth.TryGetProperty("pontos", out var pontos) && !tooth.TryGetProperty("Pontos", out pontos))
                    continue;
                if (pontos.ValueKind != JsonValueKind.Array) continue;

                int mob = TryReadJsonDouble(tooth, "mobilidade", out var mobVal) ? (int)Math.Round(mobVal) : 0;
                string furca = tooth.TryGetProperty("furca", out var fEl) && fEl.ValueKind == JsonValueKind.String ? (fEl.GetString() ?? "N/A").Trim() : "N/A";
                bool hasFurca = !string.IsNullOrEmpty(furca) && !furca.Equals("N/A", StringComparison.OrdinalIgnoreCase);
                bool toothEvaluated = mob > 0 || hasFurca;

                if (mob > maxMobility) maxMobility = mob;
                if (hasFurca)
                {
                    furcationFound.Add(furca.ToUpperInvariant());
                    result.HasFurcation = true;
                    if (furca.Equals("II", StringComparison.OrdinalIgnoreCase) || furca.Equals("III", StringComparison.OrdinalIgnoreCase))
                        result.HasSevereFurcation = true;
                }

                int toothSites = 0;
                int toothPlaque = 0;
                int toothBleeding = 0;

                foreach (var site in pontos.EnumerateArray())
                {
                    if (site.ValueKind != JsonValueKind.Object) continue;
                    toothSites++;

                    double prof = TryReadJsonDouble(site, "profundidade", out var pVal) ? pVal : 0;
                    double rec = TryReadJsonDouble(site, "recessao", out var rVal) ? rVal : 0;
                    double nic = TryReadJsonDouble(site, "nivelInsercao", out var nVal) ? nVal : (prof + rec);
                    bool pl = site.TryGetProperty("placa", out var plEl) && IsTruthyJson(plEl);
                    bool ss = site.TryGetProperty("sangramento", out var ssEl) && IsTruthyJson(ssEl);
                    bool sup = site.TryGetProperty("supuracao", out var supEl) && IsTruthyJson(supEl);

                    if (prof > 0 || rec != 0 || pl || ss || sup) toothEvaluated = true;
                    if (pl) toothPlaque++;
                    if (ss) toothBleeding++;
                    if (sup) result.HasSuppuration = true;
                    if (prof > 0)
                    {
                        allProbingDepths.Add(prof);
                        if (prof > maxPd) maxPd = prof;
                        if (prof >= 4.0) result.HasPocket4mm = true;
                        if (prof >= 6.0) result.HasPocket6mm = true;
                    }
                    if (rec != 0) allRecessions.Add(rec);
                    if (prof > 0 || rec != 0) allNicValues.Add(nic);
                }

                if (toothEvaluated && toothSites > 0)
                {
                    totalSites += toothSites;
                    plaqueSites += toothPlaque;
                    bleedingSites += toothBleeding;
                }
            }

            if (maxPd > 0) result.MaxProbingDepth = maxPd;
            if (maxMobility > 0)
            {
                result.HasMobility = true;
                if (maxMobility >= 2) result.HasSevereMobility = true;
                var mobLabel = $"Grau {maxMobility}";
                mobilityBreakdown[mobLabel] = mobilityBreakdown.GetValueOrDefault(mobLabel) + 1;
            }
            foreach (var f in furcationFound)
            {
                var fLabel = $"Furca Grau {f}";
                furcationBreakdown[fLabel] = furcationBreakdown.GetValueOrDefault(fLabel) + 1;
            }

            if (totalSites > 0)
            {
                result.Ipv = (double)plaqueSites / totalSites * 100.0;
                result.Isg = (double)bleedingSites / totalSites * 100.0;
            }
        }
        catch { }
        return result;
    }

    private static bool TryReadJsonDouble(JsonElement obj, string propertyName, out double value)
    {
        value = 0;
        if (!obj.TryGetProperty(propertyName, out var el))
            return false;

        if (el.ValueKind == JsonValueKind.Number)
        {
            if (el.TryGetDouble(out value) && !double.IsNaN(value) && !double.IsInfinity(value))
                return true;
            if (el.TryGetDecimal(out var dec))
            {
                value = (double)dec;
                return true;
            }
            return false;
        }

        if (el.ValueKind == JsonValueKind.String)
        {
            var raw = el.GetString()?.Trim();
            if (string.IsNullOrEmpty(raw)) return false;
            var normalized = raw.Replace(',', '.');
            return double.TryParse(normalized, NumberStyles.Float, CultureInfo.InvariantCulture, out value)
                && !double.IsNaN(value) && !double.IsInfinity(value);
        }

        return false;
    }

    public static (double? Ipv, double? Isg, double? MaxProbingDepth, bool HasPocket4mm, bool HasPocket6mm) ParsePeriogramaSummary(string json)
    {
        var r = ComputePeriogramaMetrics(
            json,
            new Dictionary<string, int>(),
            new List<double>(),
            new List<double>(),
            new List<double>(),
            new Dictionary<string, int>(),
            new Dictionary<string, int>());
        return (r.Ipv, r.Isg, r.MaxProbingDepth, r.HasPocket4mm, r.HasPocket6mm);
    }

    private static (double? Ipv, double? Isg) ComputePeriogramaIpvIsg(string json)
    {
        var r = ComputePeriogramaMetrics(
            json,
            new Dictionary<string, int>(),
            new List<double>(),
            new List<double>(),
            new List<double>(),
            new Dictionary<string, int>(),
            new Dictionary<string, int>());
        return (r.Ipv, r.Isg);
    }

    private sealed class EndodontiaParseResult
    {
        public int CanalsCount;
        public int InterventionsCount;
    }

    private static EndodontiaParseResult ParseEndodontia(
        string json,
        Dictionary<string, int> pulparCounts,
        Dictionary<string, int> periapicalCounts,
        Dictionary<string, int> indicatedCounts,
        Dictionary<string, int> radiographicCounts,
        Dictionary<string, int> vitalityCounts)
    {
        var result = new EndodontiaParseResult();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return result;

            if (root.TryGetProperty("vitalidade", out var vit) && vit.ValueKind == JsonValueKind.Object)
            {
                if (vit.TryGetProperty("suspeitoPositivo", out var sp) && IsTruthyJson(sp))
                    vitalityCounts["Teste térmico positivo (dente suspeito)"] = vitalityCounts.GetValueOrDefault("Teste térmico positivo (dente suspeito)") + 1;
                if (vit.TryGetProperty("percussaoVPositiva", out var pv) && IsTruthyJson(pv))
                    vitalityCounts["Percussão vertical positiva"] = vitalityCounts.GetValueOrDefault("Percussão vertical positiva") + 1;
                if (vit.TryGetProperty("percussaoHPositiva", out var ph) && IsTruthyJson(ph))
                    vitalityCounts["Percussão horizontal positiva"] = vitalityCounts.GetValueOrDefault("Percussão horizontal positiva") + 1;
                if (vit.TryGetProperty("palpacaoPositiva", out var pp) && IsTruthyJson(pp))
                    vitalityCounts["Palpação apical positiva"] = vitalityCounts.GetValueOrDefault("Palpação apical positiva") + 1;
            }

            if (root.TryGetProperty("radiografico", out var rad) && rad.ValueKind == JsonValueKind.Object)
            {
                void ReadGroup(string groupKey, string prefix, bool skipNormal)
                {
                    if (!rad.TryGetProperty(groupKey, out var grp) || grp.ValueKind != JsonValueKind.Object) return;
                    foreach (var prop in grp.EnumerateObject())
                    {
                        if (!IsTruthyJson(prop.Value)) continue;
                        var name = prop.Name.Trim();
                        if (skipNormal && name.Equals("Normal", StringComparison.OrdinalIgnoreCase)) continue;
                        var label = $"{prefix}: {name}";
                        radiographicCounts[label] = radiographicCounts.GetValueOrDefault(label) + 1;
                    }
                }

                ReadGroup("camara", "Câmara", skipNormal: true);
                ReadGroup("canal", "Canal", skipNormal: false);
                ReadGroup("pericemento", "Pericemento", skipNormal: true);
                ReadGroup("periapice", "Periápice", skipNormal: false);
            }

            if (root.TryGetProperty("diagnostico", out var diag) && diag.ValueKind == JsonValueKind.Object)
            {
                void ReadList(string key, Dictionary<string, int> target)
                {
                    if (!diag.TryGetProperty(key, out var arr) || arr.ValueKind != JsonValueKind.Array) return;
                    foreach (var item in arr.EnumerateArray())
                    {
                        var val = item.ValueKind == JsonValueKind.String ? (item.GetString() ?? "").Trim() : "";
                        if (!string.IsNullOrEmpty(val))
                            target[val] = target.GetValueOrDefault(val) + 1;
                    }
                }

                ReadList("pulpar", pulparCounts);
                ReadList("periapical", periapicalCounts);
                ReadList("indicado", indicatedCounts);
            }

            if (root.TryGetProperty("canais", out var canais) && canais.ValueKind == JsonValueKind.Array)
            {
                foreach (var c in canais.EnumerateArray())
                {
                    if (c.ValueKind != JsonValueKind.Object) continue;
                    bool filled = false;
                    foreach (var k in new[] { "canal", "cad", "cpt", "crd", "crt", "iai", "iaf" })
                    {
                        if (c.TryGetProperty(k, out var el) && el.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(el.GetString()))
                        {
                            filled = true;
                            break;
                        }
                    }
                    if (filled) result.CanalsCount++;
                }
            }

            if (root.TryGetProperty("historico", out var hist) && hist.ValueKind == JsonValueKind.Array)
            {
                foreach (var h in hist.EnumerateArray())
                {
                    if (h.ValueKind != JsonValueKind.Object) continue;
                    if (h.TryGetProperty("intervencao", out var iv) && iv.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(iv.GetString()))
                        result.InterventionsCount++;
                }
            }
        }
        catch { }
        return result;
    }

    private sealed class PprParseResult
    {
        public int DirectRetainers;
        public int IndirectRetainers;
        public int GuidePlanes;
    }

    private static PprParseResult ParsePpr(
        string json,
        Dictionary<string, int> kennedyCounts,
        Dictionary<string, int> archCounts,
        Dictionary<string, int> preparationCounts)
    {
        var result = new PprParseResult();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return result;

            bool maxila = root.TryGetProperty("maxila", out var mx) && IsTruthyJson(mx);
            bool mandibula = root.TryGetProperty("mandibula", out var md) && IsTruthyJson(md);
            if (maxila && mandibula)
                archCounts["Bimaxilar (Maxila + Mandíbula)"] = archCounts.GetValueOrDefault("Bimaxilar (Maxila + Mandíbula)") + 1;
            else if (maxila)
                archCounts["Maxila"] = archCounts.GetValueOrDefault("Maxila") + 1;
            else if (mandibula)
                archCounts["Mandíbula"] = archCounts.GetValueOrDefault("Mandíbula") + 1;

            if (root.TryGetProperty("classificacaoKennedy", out var ck) && ck.ValueKind == JsonValueKind.String)
            {
                var val = (ck.GetString() ?? "").Trim();
                if (!string.IsNullOrEmpty(val))
                    kennedyCounts[val] = kennedyCounts.GetValueOrDefault(val) + 1;
            }

            int CountFilledRows(string key, string[] fields)
            {
                if (!root.TryGetProperty(key, out var arr) || arr.ValueKind != JsonValueKind.Array) return 0;
                int cnt = 0;
                foreach (var row in arr.EnumerateArray())
                {
                    if (row.ValueKind != JsonValueKind.Object) continue;
                    if (fields.Any(f => row.TryGetProperty(f, out var el) && el.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(el.GetString())))
                        cnt++;
                }
                return cnt;
            }

            result.DirectRetainers = CountFilledRows("retentoresDiretos", new[] { "dente", "apoio", "grampos" });
            result.IndirectRetainers = CountFilledRows("retentoresIndiretos", new[] { "dente", "tipo" });
            result.GuidePlanes = CountFilledRows("planoGuia", new[] { "dente", "local", "trajetoria1" });

            if (root.TryGetProperty("preparos", out var prep) && prep.ValueKind == JsonValueKind.Object)
            {
                foreach (var prop in prep.EnumerateObject())
                {
                    if (prop.Value.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(prop.Value.GetString()))
                    {
                        var label = prop.Name.Trim();
                        preparationCounts[label] = preparationCounts.GetValueOrDefault(label) + 1;
                    }
                }
            }
        }
        catch { }
        return result;
    }

    private static int ParseEncaminhamentos(
        string json,
        Dictionary<string, int> byDestination,
        Dictionary<string, int> byOrigin,
        Dictionary<string, int> bySpecialty,
        Dictionary<string, int> byPriority)
    {
        int count = 0;
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object ||
                !root.TryGetProperty("registros", out var regs) ||
                regs.ValueKind != JsonValueKind.Array)
            {
                return 0;
            }

            foreach (var item in regs.EnumerateArray())
            {
                if (item.ValueKind != JsonValueKind.Object) continue;
                count++;

                string ReadStr(string k, string fallback) =>
                    item.TryGetProperty(k, out var el) && el.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(el.GetString())
                        ? el.GetString()!.Trim()
                        : fallback;

                var dest = ReadStr("destino", "Não informada");
                var orig = ReadStr("origem", "Não informada");
                var spec = ReadStr("especialidade", "Não informada");
                var prio = ReadStr("prioridade", "Normal");

                byDestination[dest] = byDestination.GetValueOrDefault(dest) + 1;
                byOrigin[orig] = byOrigin.GetValueOrDefault(orig) + 1;
                bySpecialty[spec] = bySpecialty.GetValueOrDefault(spec) + 1;
                byPriority[prio] = byPriority.GetValueOrDefault(prio) + 1;
            }
        }
        catch { }
        return count;
    }

    private static void ParseExameOclusal(
        string json,
        Dictionary<string, int> occlusalFindings,
        ref bool hasMalocclusion)
    {
        bool localMalocclusion = hasMalocclusion;
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return;

            string GetVal(string key) =>
                root.TryGetProperty(key, out var el) && el.ValueKind == JsonValueKind.String
                    ? (el.GetString() ?? "").Trim().ToLowerInvariant()
                    : "";

            void Record(string label)
            {
                occlusalFindings[label] = occlusalFindings.GetValueOrDefault(label) + 1;
                localMalocclusion = true;
            }

            if (GetVal("curvaSpee") == "alterada") Record("Curva de Spee Alterada");
            if (GetVal("estabilidadeMandibular") == "nao") Record("Sem Estabilidade Mandibular");
            var dvo = GetVal("dimensaoVerticalOclusao");
            if (dvo is "diminuida" or "aumentada") Record("DVO Alterada");
            if (GetVal("mordidaAbertaAnterior") == "presente") Record("Mordida Aberta Anterior");
            var mc = GetVal("mordidaCruzada");
            if (mc is "anterior" or "posterior") Record("Mordida Cruzada");
            if (GetVal("oclusaoAtipica") == "presente") Record("Oclusão Atípica");
            if (GetVal("colapsoOclusal") == "presente") Record("Colapso Oclusal");
            if (GetVal("contatoPrematuro") == "sim") Record("Contato Prematuro");
            var prot = GetVal("protrusao");
            if (prot is "anteriores_com_interferencia" or "somente_posteriores") Record("Interferência em Protrusão");
            if (GetVal("latDireitaInterfTrabalho") == "sim" ||
                GetVal("latDireitaInterfBalanceio") == "sim" ||
                GetVal("latEsquerdaInterfTrabalho") == "sim" ||
                GetVal("latEsquerdaInterfBalanceio") == "sim")
            {
                Record("Interferência em Lateralidade");
            }
        }
        catch { }
        hasMalocclusion = localMalocclusion;
    }

    private static void ParseOdontogramAdditionalFields(
        string json,
        Dictionary<string, int> additionalFindings,
        ref bool hasAnyFinding,
        ref bool hasToothMobility)
    {
        bool localHasAny = hasAnyFinding;
        bool localMob = hasToothMobility;
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return;

            var fields = new (string Key, string Label)[]
            {
                ("dentesExtruidos", "Dentes extruídos"),
                ("abfracoes", "Abfrações"),
                ("facetasDesgaste", "Facetas de desgaste"),
                ("diastemas", "Diastemas"),
                ("fraturasTraumas", "Fraturas (Traumas)"),
                ("mobilidade", "Mobilidade"),
                ("apinhamento", "Apinhamento"),
            };

            foreach (var (key, label) in fields)
            {
                if (root.TryGetProperty(key, out var el) &&
                    el.ValueKind == JsonValueKind.String &&
                    !string.IsNullOrWhiteSpace(el.GetString()))
                {
                    additionalFindings[label] = additionalFindings.GetValueOrDefault(label) + 1;
                    localHasAny = true;
                    if (key == "mobilidade") localMob = true;
                }
            }
        }
        catch { }
        hasAnyFinding = localHasAny;
        hasToothMobility = localMob;
    }

    private sealed class DtmParseResult
    {
        public bool HighRisk;
        public int TreatmentCount;
        public bool HasShadeRecord;
        public bool HasWhitening;
    }

    private static DtmParseResult ParseDtm(
        string json,
        Dictionary<string, Dictionary<string, int>> dtmRisks,
        Dictionary<string, int> topTreatments)
    {
        var result = new DtmParseResult();
        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return result;

            void RecordRisk(string prop, string bucket)
            {
                if (!root.TryGetProperty(prop, out var el) || el.ValueKind != JsonValueKind.String) return;
                var val = (el.GetString() ?? "").Trim().ToLowerInvariant();
                if (dtmRisks[bucket].ContainsKey(val))
                {
                    dtmRisks[bucket][val]++;
                    if (val == "alto") result.HighRisk = true;
                }
            }

            RecordRisk("riscoCarie", "carie");
            RecordRisk("riscoOclusal", "oclusal");
            RecordRisk("riscoDtm", "dtm");

            if (root.TryGetProperty("tratamentos", out var trArr) && trArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in trArr.EnumerateArray())
                {
                    if (item.ValueKind != JsonValueKind.Object) continue;
                    var tr = item.TryGetProperty("tratamentoRealizado", out var trEl) && trEl.ValueKind == JsonValueKind.String
                        ? (trEl.GetString() ?? "").Trim()
                        : "";
                    if (!string.IsNullOrEmpty(tr))
                    {
                        result.TreatmentCount++;
                        topTreatments[tr] = topTreatments.GetValueOrDefault(tr) + 1;
                    }
                }
            }

            bool HasAnyShade(string key)
            {
                if (!root.TryGetProperty(key, out var obj) || obj.ValueKind != JsonValueKind.Object) return false;
                return new[] { "anterior", "canino", "posterior" }.Any(k =>
                    obj.TryGetProperty(k, out var el) && el.ValueKind == JsonValueKind.String && !string.IsNullOrWhiteSpace(el.GetString()));
            }

            if (HasAnyShade("corAtual") || HasAnyShade("corPorcelanaResina")) result.HasShadeRecord = true;
            if (HasAnyShade("aposClareamento"))
            {
                result.HasShadeRecord = true;
                result.HasWhitening = true;
            }
        }
        catch { }
        return result;
    }

    private static double? ComputeBinaryGridPercent(string json, string gridKey)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            if (!doc.RootElement.TryGetProperty(gridKey, out var grid) || grid.ValueKind != JsonValueKind.Object)
                return null;
            int total = 0;
            int positive = 0;
            foreach (var tooth in grid.EnumerateObject())
            {
                if (tooth.Value.ValueKind != JsonValueKind.Object) continue;
                foreach (var surf in tooth.Value.EnumerateObject())
                {
                    var v = SafeJsonString(surf.Value);
                    if (v == "0" || v == "1")
                    {
                        total++;
                        if (v == "1") positive++;
                    }
                }
            }
            return total == 0 ? null : (double)positive / total * 100.0;
        }
        catch
        {
            return null;
        }
    }

    private sealed class OdontopediatriaParseResult
    {
        public double? IpvPercent;
        public double? IsgPercent;
        public bool HasComorbidity;
        public bool HasDiabetes;
        public bool HasAllergy;
        public bool HasSugaryDiet;
        public bool HasDeleteriousHabit;
        public bool HasMalocclusion;
        public bool HasCaries;
        public bool HasExtractionOrEndo;
        public bool HasDentalAnomaly;
        public bool HasPeriodontalAlteration;
        public bool UsesContinuousMedication;
    }

    private static OdontopediatriaParseResult ParseOdontopediatria(
        string json,
        HashSet<string> patientComorbSet,
        Dictionary<string, int> comorbiditiesCount,
        Dictionary<string, int> angleOcclusionCounts,
        Dictionary<string, int> facialProfileCounts,
        Dictionary<string, int> cariesProfileCounts,
        Dictionary<string, int> rxFindingsCounts,
        Dictionary<string, int> dentalAnomaliesCounts,
        Dictionary<string, int> invasiveProcsCounts,
        Dictionary<string, int> prePostHygieneCounts,
        Dictionary<string, int> behaviorCounts,
        Dictionary<string, int> motherEducationCounts,
        Dictionary<string, int> dentitionCounts)
    {
        var result = new OdontopediatriaParseResult
        {
            IpvPercent = ComputeBinaryGridPercent(json, "t7_ipv_grid"),
            IsgPercent = ComputeBinaryGridPercent(json, "t7_isg_grid"),
        };

        try
        {
            using var doc = JsonDocument.Parse(json);
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return result;

            string GetStr(string key) =>
                root.TryGetProperty(key, out var v) && v.ValueKind == JsonValueKind.String
                    ? (v.GetString() ?? "").Trim()
                    : "";

            // Tópico 2 — Escolaridade da mãe
            var instrMae = GetStr("t2_q1_instrucao_mae");
            if (!string.IsNullOrEmpty(instrMae))
                motherEducationCounts[instrMae] = motherEducationCounts.GetValueOrDefault(instrMae) + 1;

            // Tópico 3 e 6 — Dieta açucarada
            if (GetStr("t3_q1_liquidos_acucar").Contains("Sim") ||
                GetStr("t3_q2_refrigerantes").Contains("Sim") ||
                GetStr("t3_q5_doces").Contains("Sim") ||
                GetStr("t6_2m_bebidas_adocadas") == "Sim" ||
                GetStr("t6_2m_doces_guloseimas") == "Sim" ||
                GetStr("t6_6a23_bebidas_adocadas") == "Sim" ||
                GetStr("t6_6a23_doces_guloseimas") == "Sim")
            {
                result.HasSugaryDiet = true;
            }

            // Tópico 4 — Pré/Pós-natal e Higiene Infantil
            if (GetStr("t4_pn_q1_gestacao").Contains("Problemática"))
                prePostHygieneCounts["Gestação com complicações"] = prePostHygieneCounts.GetValueOrDefault("Gestação com complicações") + 1;
            if (GetStr("t4_pn_q3_prematura").Contains("Sim"))
                prePostHygieneCounts["Nascimento prematuro"] = prePostHygieneCounts.GetValueOrDefault("Nascimento prematuro") + 1;
            if (GetStr("t4_pn_q13_acorda_noite").Contains("Sim") || GetStr("t4_pn_q14_dorme_mamando").Contains("Sim"))
                prePostHygieneCounts["Aleitamento noturno / dorme mamando"] = prePostHygieneCounts.GetValueOrDefault("Aleitamento noturno / dorme mamando") + 1;
            if (GetStr("t4_hb_q7_tem_fluor").Contains("Sim"))
                prePostHygieneCounts["Usa creme dental fluoretado"] = prePostHygieneCounts.GetValueOrDefault("Usa creme dental fluoretado") + 1;
            if (GetStr("t4_hb_q17_alergia_anestesico").Contains("Sim"))
            {
                result.HasAllergy = true;
                RecordUniqueComorb(patientComorbSet, comorbiditiesCount, "Problemas com Anestésicos");
            }

            // Tópico 5 — Doenças de infância, alergias, medicação, comportamento e hábitos deletérios
            if (root.TryGetProperty("t5_hma_doencas_infancia", out var diArr) && diArr.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in diArr.EnumerateArray())
                {
                    var label = item.ValueKind == JsonValueKind.String ? (item.GetString() ?? "").Trim() : "";
                    if (string.IsNullOrEmpty(label) || label.Contains("Nenhuma", StringComparison.OrdinalIgnoreCase)) continue;
                    RecordUniqueComorb(patientComorbSet, comorbiditiesCount, label);
                    result.HasComorbidity = true;
                    if (label.Contains("Diabetes", StringComparison.OrdinalIgnoreCase)) result.HasDiabetes = true;
                }
            }
            if (GetStr("t5_hma_medicamento_atual").Contains("Sim") || !string.IsNullOrEmpty(GetStr("t5_hmat_uso_meds")))
                result.UsesContinuousMedication = true;

            if (GetStr("t5_hma_alergia").Contains("Sim") || !string.IsNullOrEmpty(GetStr("t5_hmat_tipo_alergia")))
            {
                result.HasAllergy = true;
                RecordUniqueComorb(patientComorbSet, comorbiditiesCount, "Alergias");
            }

            var psicoEsc = GetStr("t5_psico_escolar");
            if (!string.IsNullOrEmpty(psicoEsc) && !psicoEsc.Contains("Normal"))
                behaviorCounts[$"Escolar: {psicoEsc}"] = behaviorCounts.GetValueOrDefault($"Escolar: {psicoEsc}") + 1;
            var psicoFam = GetStr("t5_psico_familiar");
            if (!string.IsNullOrEmpty(psicoFam) && !psicoFam.Contains("Normal"))
                behaviorCounts[$"Familiar: {psicoFam}"] = behaviorCounts.GetValueOrDefault($"Familiar: {psicoFam}") + 1;
            var psicoSono = GetStr("t5_psico_sono");
            if (!string.IsNullOrEmpty(psicoSono) && !psicoSono.Contains("Tranquilo"))
                behaviorCounts[$"Sono: {psicoSono}"] = behaviorCounts.GetValueOrDefault($"Sono: {psicoSono}") + 1;

            if (GetStr("t5_hd_chupeta").Contains("Sim") ||
                GetStr("t5_hd_dedo").Contains("Sim") ||
                GetStr("t5_hd_outros").Contains("Sim") ||
                GetStr("t5_hd_bruxismo").Contains("Sim") ||
                GetStr("t5_hmat_respiracao").Contains("Bucal"))
            {
                result.HasDeleteriousHabit = true;
            }

            if (GetStr("t5_hmat_respiracao").Contains("Bucal"))
            {
                RecordUniqueComorb(patientComorbSet, comorbiditiesCount, "Respiração Bucal");
            }

            // Tópico 8 — Perfil de cárie, exame clínico e exame radiográfico (t8_rx_grid)
            if (root.TryGetProperty("t8_perfil_carie", out var pc) && pc.ValueKind == JsonValueKind.Array)
            {
                foreach (var item in pc.EnumerateArray())
                {
                    var label = item.ValueKind == JsonValueKind.String ? (item.GetString() ?? "").Trim() : "";
                    if (string.IsNullOrEmpty(label)) continue;
                    cariesProfileCounts[label] = cariesProfileCounts.GetValueOrDefault(label) + 1;
                    if (label.Contains("Com experiência de Cárie", StringComparison.OrdinalIgnoreCase))
                        result.HasCaries = true;
                }
            }

            if (root.TryGetProperty("t8_clinico_grid", out var cg) && cg.ValueKind == JsonValueKind.Object)
            {
                foreach (var tooth in cg.EnumerateObject())
                {
                    if (tooth.Value.ValueKind != JsonValueKind.Object) continue;
                    foreach (var surf in tooth.Value.EnumerateObject())
                    {
                        var code = SafeJsonString(surf.Value);
                        if (code is "1" or "3" or "8" or "9" or "10") result.HasCaries = true;
                        if (code is "9" or "10") result.HasExtractionOrEndo = true;
                    }
                }
            }

            if (root.TryGetProperty("t8_rx_grid", out var rxg) && rxg.ValueKind == JsonValueKind.Object)
            {
                var rxSeen = new HashSet<string>();
                foreach (var tooth in rxg.EnumerateObject())
                {
                    if (tooth.Value.ValueKind != JsonValueKind.Object) continue;
                    foreach (var surf in tooth.Value.EnumerateObject())
                    {
                        var code = SafeJsonString(surf.Value);
                        var label = code switch
                        {
                            "1" or "2" => "Lesão em esmalte (RX)",
                            "3" or "4" => "Lesão em dentina (RX)",
                            "5" => "Comunicação pulpar (RX)",
                            "6" => "Rarefação apical/furca (RX)",
                            "7" => "Rarefação crista óssea (RX)",
                            _ => "",
                        };
                        if (string.IsNullOrEmpty(label)) continue;
                        rxSeen.Add(label);
                        if (code is "1" or "2" or "3" or "4") result.HasCaries = true;
                        if (code is "5" or "6") result.HasExtractionOrEndo = true;
                        if (code == "7") result.HasPeriodontalAlteration = true;
                    }
                }
                foreach (var lbl in rxSeen)
                    rxFindingsCounts[lbl] = rxFindingsCounts.GetValueOrDefault(lbl) + 1;
            }

            // Tópico 9 — Anomalias dentárias, Oclusão, Dentição, Perfil Facial e Endodontia jovem
            void RecordAnomaly(string label)
            {
                dentalAnomaliesCounts[label] = dentalAnomaliesCounts.GetValueOrDefault(label) + 1;
                result.HasDentalAnomaly = true;
            }

            if (!string.IsNullOrEmpty(GetStr("t9_anodontia"))) RecordAnomaly("Anodontia");
            if (!string.IsNullOrEmpty(GetStr("t9_supranumerarios"))) RecordAnomaly("Supranumerários");
            if (!string.IsNullOrEmpty(GetStr("t9_hipoplasia_esmalte"))) RecordAnomaly("Hipoplasia de Esmalte");
            if (!string.IsNullOrEmpty(GetStr("t9_hipoplasia_dentina"))) RecordAnomaly("Hipoplasia de Dentina");
            if (!string.IsNullOrEmpty(GetStr("t9_amelogenese"))) RecordAnomaly("Amelogênese");
            if (GetStr("t9_outras_anomalias").Contains("Sim")) RecordAnomaly("Outras Anomalias Dentárias");
            if (GetStr("t9_anquilosados").Contains("Sim")) RecordAnomaly("Dentes Decíduos Anquilosados");
            if (GetStr("t9_seq_erupcao").Contains("Sim")) RecordAnomaly("Alteração de Erupção/Esfoliação");
            if (!string.IsNullOrEmpty(GetStr("t9_perda_precoce"))) RecordAnomaly("Perda Precoce de Decíduos");

            var oclusao = GetStr("t9_mp_oclusao");
            if (!string.IsNullOrEmpty(oclusao))
            {
                angleOcclusionCounts[oclusao] = angleOcclusionCounts.GetValueOrDefault(oclusao) + 1;
                if (oclusao != "Normal") result.HasMalocclusion = true;
            }

            var denticao = GetStr("t9_mp_denticao");
            if (!string.IsNullOrEmpty(denticao))
                dentitionCounts[denticao] = dentitionCounts.GetValueOrDefault(denticao) + 1;

            var transv = GetStr("t9_orto_q7_transversal");
            var vert = GetStr("t9_orto_q8_vertical");
            if ((!string.IsNullOrEmpty(transv) && !transv.Contains("Normal")) ||
                (!string.IsNullOrEmpty(vert) && (vert.Contains("aberta") || vert.Contains("Topo"))))
            {
                result.HasMalocclusion = true;
            }

            var perfil = GetStr("t9_facial_perfil");
            if (!string.IsNullOrEmpty(perfil))
                facialProfileCounts[perfil] = facialProfileCounts.GetValueOrDefault(perfil) + 1;

            if (!string.IsNullOrEmpty(GetStr("t9_endo_sup_dentes")) || !string.IsNullOrEmpty(GetStr("t9_endo_inf_dentes")))
                result.HasExtractionOrEndo = true;

            // Tópico 10 — Procedimentos invasivos planejados por dente (t10_inv_*)
            foreach (var prop in root.EnumerateObject())
            {
                if (!prop.Name.StartsWith("t10_inv_", StringComparison.OrdinalIgnoreCase)) continue;
                var val = prop.Value.ValueKind == JsonValueKind.String ? (prop.Value.GetString() ?? "").Trim() : "";
                if (string.IsNullOrEmpty(val)) continue;
                var low = val.ToLowerInvariant();
                string category = low.Contains("exo") || low.Contains("extra") ? "Exodontia"
                    : low.Contains("endo") || low.Contains("pulpo") || low.Contains("canal") ? "Endodontia / Pulpotomia"
                    : low.Contains("rest") || low.Contains("resina") || low.Contains("civ") || low.Contains("ionôm") ? "Dentística / Restauração"
                    : low.Contains("selante") ? "Selante"
                    : val;
                invasiveProcsCounts[category] = invasiveProcsCounts.GetValueOrDefault(category) + 1;
                if (category is "Exodontia" or "Endodontia / Pulpotomia")
                    result.HasExtractionOrEndo = true;
            }
        }
        catch { }
        return result;
    }

    private static bool IsTcleAccepted(string json)
    {
        try
        {
            using var doc = JsonDocument.Parse(json);
            return doc.RootElement.TryGetProperty("accepted", out var acc) && acc.ValueKind == JsonValueKind.True;
        }
        catch
        {
            return false;
        }
    }
}
