using DentalClinic.Core.Domain.Entities;

namespace DentalClinic.Core.Domain.Repositories;

public interface ITreatmentPlanRepository
{
    Task<TreatmentPlan?> GetActivePlanByPatientIdAsync(Guid patientId);
    Task<IEnumerable<TreatmentPlan>> GetAllByPatientIdAsync(Guid patientId);
    Task<IEnumerable<TreatmentPlan>> GetByPatientIdsAsync(IReadOnlyCollection<Guid> patientIds)
        => Task.FromResult<IEnumerable<TreatmentPlan>>(Array.Empty<TreatmentPlan>());
    Task<IEnumerable<TreatmentPlan>> GetAllPlansAsync();
    Task<IEnumerable<TreatmentPlan>> GetPendingApprovalPlansAsync();
    Task<TreatmentPlan?> GetByIdAsync(Guid id);
    async Task<Guid?> GetPatientIdByPlanIdAsync(Guid planId) => (await GetByIdAsync(planId))?.PatientId;
    Task<Guid?> GetItemOwnerPlanIdAsync(Guid itemId) => Task.FromResult<Guid?>(null);
    Task<HashSet<Guid>> GetLinkedPatientIdsByStudentAsync(Guid studentId) => Task.FromResult(new HashSet<Guid>());
    Task AddAsync(TreatmentPlan plan);
    Task UpdateAsync(TreatmentPlan plan);
}
