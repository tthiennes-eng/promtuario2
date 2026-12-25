using DentalClinic.Core.Domain.Entities;

namespace DentalClinic.Core.Domain.Repositories;

public interface IAppointmentRepository
{
    Task<Appointment?> GetByIdAsync(Guid id);
    Task<Appointment?> GetByIdNoTrackingAsync(Guid id) => GetByIdAsync(id);
    Task<Appointment?> ReloadByIdAsync(Guid id) => GetByIdAsync(id);
    Task<bool> TryClaimAtomicAsync(Guid id, Guid studentId, string studentName, bool startImmediately, DateTime nowUtc)
        => Task.FromResult(false);
    Task<IEnumerable<Appointment>> GetByRangeAsync(DateTime start, DateTime end, Guid? clinicId);
    Task<IEnumerable<Appointment>> GetByPatientIdAsync(Guid patientId);
    Task<HashSet<Guid>> GetLinkedPatientIdsByStudentAsync(Guid studentId) => Task.FromResult(new HashSet<Guid>());
    Task AddAsync(Appointment appointment);
    Task UpdateAsync(Appointment appointment);
}
