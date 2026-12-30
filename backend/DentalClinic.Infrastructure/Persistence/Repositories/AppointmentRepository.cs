using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

public class AppointmentRepository : IAppointmentRepository
{
    private readonly ApplicationDbContext _context;

    public AppointmentRepository(ApplicationDbContext context)
    {
        _context = context;
    }

    public async Task<Appointment?> GetByIdAsync(Guid id)
    {
        return await _context.Appointments
            .Include(a => a.Patient)
            .Include(a => a.Doctor)
            .FirstOrDefaultAsync(a => a.Id == id);
    }

    public async Task<Appointment?> GetByIdNoTrackingAsync(Guid id)
    {
        return await _context.Appointments
            .AsNoTracking()
            .Include(a => a.Patient)
            .Include(a => a.Doctor)
            .FirstOrDefaultAsync(a => a.Id == id);
    }

    public async Task<Appointment?> ReloadByIdAsync(Guid id)
    {
        var local = _context.Appointments.Local.FirstOrDefault(a => a.Id == id);
        if (local != null)
        {
            _context.Entry(local).State = EntityState.Detached;
        }
        return await GetByIdAsync(id);
    }

    public async Task<bool> TryClaimAtomicAsync(Guid id, Guid studentId, string studentName, bool startImmediately, DateTime nowUtc)
    {
        var trimmed = string.IsNullOrWhiteSpace(studentName) ? "Aluno" : studentName.Trim();
        if (trimmed.Length > 255) trimmed = trimmed[..255];

        if (_context.Database.IsRelational())
        {
            var affected = startImmediately
                ? await _context.Appointments
                    .Where(a => a.Id == id
                                && a.Status == AppointmentStatus.Arrived
                                && (a.StudentId == null || a.StudentId == Guid.Empty))
                    .ExecuteUpdateAsync(setters => setters
                        .SetProperty(a => a.StudentId, studentId)
                        .SetProperty(a => a.StudentName, trimmed)
                        .SetProperty(a => a.Status, AppointmentStatus.InProgress)
                        .SetProperty(a => a.ActualStartTime, a => a.ActualStartTime ?? nowUtc)
                        .SetProperty(a => a.UpdatedAt, nowUtc))
                : await _context.Appointments
                    .Where(a => a.Id == id
                                && a.Status == AppointmentStatus.Arrived
                                && (a.StudentId == null || a.StudentId == Guid.Empty))
                    .ExecuteUpdateAsync(setters => setters
                        .SetProperty(a => a.StudentId, studentId)
                        .SetProperty(a => a.StudentName, trimmed)
                        .SetProperty(a => a.UpdatedAt, nowUtc));

            var local = _context.Appointments.Local.FirstOrDefault(a => a.Id == id);
            if (local != null)
            {
                _context.Entry(local).State = EntityState.Detached;
            }
            return affected == 1;
        }

        var entity = await ReloadByIdAsync(id);
        if (entity == null
            || entity.Status != AppointmentStatus.Arrived
            || (entity.StudentId.HasValue && entity.StudentId.Value != Guid.Empty))
        {
            return false;
        }

        entity.AssignStudent(studentId, trimmed);
        if (startImmediately)
        {
            entity.RegisterStart();
        }
        await _context.SaveChangesAsync();
        return true;
    }

    private static DateTime NormalizeUtc(DateTime value) =>
        value.Kind == DateTimeKind.Utc
            ? value
            : value.Kind == DateTimeKind.Local
                ? value.ToUniversalTime()
                : DateTime.SpecifyKind(value, DateTimeKind.Utc);

    private IQueryable<Appointment> BuildRangeBaseQuery(DateTime start, DateTime end, Guid? clinicId)
    {
        var startUtc = NormalizeUtc(start);
        var endUtc = NormalizeUtc(end);

        var query = _context.Appointments
            .AsNoTracking()
            .Where(a => a.StartTime < endUtc && a.EndTime > startUtc);

        if (clinicId.HasValue)
        {
            query = query.Where(a => a.ClinicId == clinicId.Value);
        }

        return query;
    }

    public async Task<IEnumerable<Appointment>> GetByRangeAsync(DateTime start, DateTime end, Guid? clinicId)
    {
        return await BuildRangeBaseQuery(start, end, clinicId)
            .Include(a => a.Patient)
            .Include(a => a.Doctor)
            .OrderBy(a => a.StartTime)
            .ThenBy(a => a.Id)
            .ToListAsync();
    }

    public async Task<(IReadOnlyList<Appointment> Items, int TotalCount)> GetByRangePagedAsync(
        DateTime start,
        DateTime end,
        Guid? clinicId,
        int page,
        int pageSize)
    {
        var safePage = Math.Max(1, page);
        var safePageSize = Math.Clamp(pageSize, 1, 500);

        var baseQuery = BuildRangeBaseQuery(start, end, clinicId);
        var totalCount = await baseQuery.CountAsync();
        if (totalCount == 0)
        {
            return (Array.Empty<Appointment>(), 0);
        }

        var items = await baseQuery
            .Include(a => a.Patient)
            .Include(a => a.Doctor)
            .OrderBy(a => a.StartTime)
            .ThenBy(a => a.Id)
            .Skip((safePage - 1) * safePageSize)
            .Take(safePageSize)
            .ToListAsync();

        return (items, totalCount);
    }

    public async Task<IEnumerable<Appointment>> GetByPatientIdAsync(Guid patientId)
    {
        return await _context.Appointments
            .AsNoTracking()
            .Include(a => a.Patient)
            .Include(a => a.Doctor)
            .Where(a => a.PatientId == patientId)
            .OrderByDescending(a => a.StartTime)
            .ThenByDescending(a => a.Id)
            .ToListAsync();
    }

    public async Task<IEnumerable<Appointment>> GetByPatientIdsAsync(IReadOnlyCollection<Guid> patientIds)
    {
        if (patientIds == null || patientIds.Count == 0)
            return Array.Empty<Appointment>();

        return await _context.Appointments
            .AsNoTracking()
            .Where(a => patientIds.Contains(a.PatientId))
            .OrderBy(a => a.StartTime)
            .ThenBy(a => a.Id)
            .ToListAsync();
    }

    public async Task<HashSet<Guid>> GetUnassignedArrivedPatientIdsAsync(Guid? clinicId = null)
    {
        var query = _context.Appointments
            .AsNoTracking()
            .Where(a => a.Status == AppointmentStatus.Arrived &&
                        (a.StudentId == null || a.StudentId == Guid.Empty));
        if (clinicId.HasValue)
        {
            query = query.Where(a => a.ClinicId == clinicId.Value);
        }
        var ids = await query.Select(a => a.PatientId).Distinct().ToListAsync();
        return ids.ToHashSet();
    }

    public async Task<HashSet<Guid>> GetPatientIdsOnlyInOtherClinicsAsync(Guid clinicId)
    {
        var inThisClinic = (await _context.Appointments
            .AsNoTracking()
            .Where(a => a.ClinicId == clinicId)
            .Select(a => a.PatientId)
            .Distinct()
            .ToListAsync()).ToHashSet();

        var elsewhereNonCancelled = await _context.Appointments
            .AsNoTracking()
            .Where(a => a.ClinicId != clinicId && a.Status != AppointmentStatus.Cancelled)
            .Select(a => a.PatientId)
            .Distinct()
            .ToListAsync();

        var excluded = new HashSet<Guid>();
        foreach (var pid in elsewhereNonCancelled)
        {
            if (!inThisClinic.Contains(pid))
            {
                excluded.Add(pid);
            }
        }
        return excluded;
    }

    public async Task<HashSet<Guid>> GetLinkedPatientIdsByStudentAsync(Guid studentId)
    {
        var ids = await _context.Appointments
            .AsNoTracking()
            .Where(a => a.StudentId == studentId &&
                        a.Status != AppointmentStatus.Cancelled &&
                        a.Status != AppointmentStatus.NoShow &&
                        a.Status != AppointmentStatus.Missed)
            .Select(a => a.PatientId)
            .Distinct()
            .ToListAsync();
        return ids.ToHashSet();
    }

    public async Task AddAsync(Appointment appointment)
    {
        await _context.Appointments.AddAsync(appointment);
        await _context.SaveChangesAsync();
    }

    public async Task UpdateAsync(Appointment appointment)
    {
        // Nunca usar DbSet.Update(entity) com navegações carregadas (Patient/Doctor),
        // pois marca todo o grafo como Modified causando lost-update concorrente (HIGH-12).
        var entry = _context.Entry(appointment);
        if (entry.State == EntityState.Detached)
        {
            var existingLocal = _context.Appointments.Local.FirstOrDefault(a => a.Id == appointment.Id);
            if (existingLocal != null && !ReferenceEquals(existingLocal, appointment))
            {
                _context.Entry(existingLocal).State = EntityState.Detached;
            }
            entry.State = EntityState.Modified;
        }
        await _context.SaveChangesAsync();
    }
}
