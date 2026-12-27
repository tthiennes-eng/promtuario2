using DentalClinic.Core.Domain.Entities;

namespace DentalClinic.Core.Domain.Repositories;

public interface IClinicRepository
{
    Task<IEnumerable<Clinic>> GetAllAsync(bool includeInactive = false);
    Task<Clinic?> GetByIdAsync(Guid id);
    Task<Clinic?> GetByIdNoTrackingAsync(Guid id) => GetByIdAsync(id);
    Task AddAsync(Clinic clinic);
    Task UpdateAsync(Clinic clinic);
}
