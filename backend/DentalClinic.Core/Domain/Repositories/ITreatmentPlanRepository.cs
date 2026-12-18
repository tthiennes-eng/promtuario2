using DentalClinic.Core.Domain.Entities;

namespace DentalClinic.Core.Domain.Repositories;

public interface ITreatmentPlanRepository
{
    Task<TreatmentPlan?> GetActivePlanByPatientIdAsync(Guid patientId);
    Task<IEnumerable<TreatmentPlan>> GetAllByPatientIdAsync(Guid patientId);
    Task<IEnumerable<TreatmentPlan>> GetAllPlansAsync();
    Task<IEnumerable<TreatmentPlan>> GetPendingApprovalPlansAsync();
    Task<TreatmentPlan?> GetByIdAsync(Guid id);
    Task AddAsync(TreatmentPlan plan);
    Task UpdateAsync(TreatmentPlan plan);
}
