namespace DentalClinic.Core.Domain.Repositories;

/// <summary>
/// Interface para geração de indicadores e relatórios gerenciais.
/// </summary>
public interface IReportRepository
{
    Task<DashboardStats> GetDashboardStatsAsync();
    Task<IEnumerable<ProductionReport>> GetProductionByProfessionalAsync(DateTime start, DateTime end);
    Task<ClinicMetricsReport> GetClinicMetricsAsync(DateTime start, DateTime end, Guid? clinicId);
    Task<List<AcademicProductionItemDto>> GetAcademicProductionAsync(DateTime start, DateTime end, Guid? clinicId);
    Task<Dictionary<string, object>> GetStatisticalStudiesAsync(DateTime? start, DateTime? end, Guid? clinicId);
}

public record DashboardStats(
    int TotalPatients,
    int AppointmentsToday,
    int ProceduresThisMonth,
    int PendingAlerts,
    List<MonthlyGrowth> GrowthData
);

public record MonthlyGrowth(string Month, int Count);
public record ProductionReport(string ProfessionalName, string Role, int TotalProcedures, decimal TotalValue);
public record SpecialtyProductionDto(string Specialty, int AppointmentCount, double EfficiencyRate);
public record AcademicProductionItemDto(
    string PersonName,
    string Role,
    int TotalAppointments,
    int CompletedAppointments,
    int SignedEvolutions,
    int PendingEvolutions,
    int CompletedProcedures
);
public record ClinicMetricsReport(
    int TotalProceduresThisMonth,
    double OccupancyRate,
    double AbsenceRate,
    List<SpecialtyProductionDto> SpecialtyProduction
);
