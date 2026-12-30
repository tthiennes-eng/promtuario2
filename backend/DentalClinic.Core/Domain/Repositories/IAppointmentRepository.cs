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
    async Task<(IReadOnlyList<Appointment> Items, int TotalCount)> GetByRangePagedAsync(
        DateTime start,
        DateTime end,
        Guid? clinicId,
        int page,
        int pageSize)
    {
        var safePage = Math.Max(1, page);
        var safePageSize = Math.Clamp(pageSize, 1, 500);
        var all = (await GetByRangeAsync(start, end, clinicId))
            .OrderBy(a => a.StartTime)
            .ThenBy(a => a.Id)
            .ToList();
        var items = all
            .Skip((safePage - 1) * safePageSize)
            .Take(safePageSize)
            .ToList();
        return (items, all.Count);
    }
    Task<IEnumerable<Appointment>> GetByPatientIdAsync(Guid patientId);
    Task<IEnumerable<Appointment>> GetByPatientIdsAsync(IReadOnlyCollection<Guid> patientIds)
        => Task.FromResult<IEnumerable<Appointment>>(Array.Empty<Appointment>());
    Task<HashSet<Guid>> GetUnassignedArrivedPatientIdsAsync(Guid? clinicId = null)
        => Task.FromResult(new HashSet<Guid>());
    Task<HashSet<Guid>> GetPatientIdsOnlyInOtherClinicsAsync(Guid clinicId)
        => Task.FromResult(new HashSet<Guid>());
    Task<HashSet<Guid>> GetLinkedPatientIdsByStudentAsync(Guid studentId) => Task.FromResult(new HashSet<Guid>());
    Task AddAsync(Appointment appointment);
    Task UpdateAsync(Appointment appointment);
}
