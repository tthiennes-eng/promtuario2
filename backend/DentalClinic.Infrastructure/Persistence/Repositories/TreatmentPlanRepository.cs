using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

public class TreatmentPlanRepository : ITreatmentPlanRepository
{
    private readonly ApplicationDbContext _context;

    public TreatmentPlanRepository(ApplicationDbContext context)
    {
        _context = context;
    }

    public async Task<TreatmentPlan?> GetActivePlanByPatientIdAsync(Guid patientId)
    {
        var active = await _context.Set<TreatmentPlan>()
            .Include(p => p.Items)
            .Where(p => p.PatientId == patientId &&
                        (p.Status == TreatmentPlanStatus.Draft ||
                         p.Status == TreatmentPlanStatus.Approved ||
                         p.Status == TreatmentPlanStatus.InProgress))
            .OrderByDescending(p => p.UpdatedAt ?? p.CreatedAt)
            .FirstOrDefaultAsync();

        if (active != null) return active;

        return await _context.Set<TreatmentPlan>()
            .Include(p => p.Items)
            .Where(p => p.PatientId == patientId &&
                        p.Status == TreatmentPlanStatus.Completed)
            .OrderByDescending(p => p.UpdatedAt ?? p.CreatedAt)
            .FirstOrDefaultAsync();
    }

    public async Task<IEnumerable<TreatmentPlan>> GetAllByPatientIdAsync(Guid patientId)
    {
        return await _context.Set<TreatmentPlan>()
            .AsNoTracking()
            .Include(p => p.Items)
            .Where(p => p.PatientId == patientId)
            .OrderByDescending(p => p.UpdatedAt ?? p.CreatedAt)
            .ToListAsync();
    }

    public async Task<IEnumerable<TreatmentPlan>> GetByPatientIdsAsync(IReadOnlyCollection<Guid> patientIds)
    {
        if (patientIds == null || patientIds.Count == 0)
            return Array.Empty<TreatmentPlan>();

        return await _context.Set<TreatmentPlan>()
            .AsNoTracking()
            .Include(p => p.Items)
            .Where(p => patientIds.Contains(p.PatientId))
            .OrderByDescending(p => p.UpdatedAt ?? p.CreatedAt)
            .ToListAsync();
    }

    public async Task<IEnumerable<TreatmentPlan>> GetAllPlansAsync()
    {
        return await _context.Set<TreatmentPlan>()
            .AsNoTracking()
            .Include(p => p.Patient)
            .Include(p => p.Items)
            .OrderByDescending(p => p.UpdatedAt ?? p.CreatedAt)
            .ToListAsync();
    }

    public async Task<IEnumerable<TreatmentPlan>> GetPendingApprovalPlansAsync()
    {
        return await _context.Set<TreatmentPlan>()
            .AsNoTracking()
            .Include(p => p.Patient)
            .Include(p => p.CreatedBy)
            .Include(p => p.Items)
            .Where(p => p.Status == TreatmentPlanStatus.Draft && p.Patient != null && p.Patient.IsActive)
            .OrderByDescending(p => p.CreatedAt)
            .ToListAsync();
    }

    public async Task<TreatmentPlan?> GetByIdAsync(Guid id)
    {
        return await _context.Set<TreatmentPlan>()
            .Include(p => p.Items)
            .FirstOrDefaultAsync(p => p.Id == id);
    }

    public async Task<Guid?> GetPatientIdByPlanIdAsync(Guid planId)
    {
        if (planId == Guid.Empty) return null;
        return await _context.Set<TreatmentPlan>()
            .AsNoTracking()
            .Where(p => p.Id == planId)
            .Select(p => (Guid?)p.PatientId)
            .FirstOrDefaultAsync();
    }

    public async Task<Guid?> GetItemOwnerPlanIdAsync(Guid itemId)
    {
        if (itemId == Guid.Empty) return null;
        return await _context.TreatmentItems
            .AsNoTracking()
            .Where(i => i.Id == itemId)
            .Select(i => (Guid?)i.TreatmentPlanId)
            .FirstOrDefaultAsync();
    }

    public async Task<HashSet<Guid>> GetLinkedPatientIdsByStudentAsync(Guid studentId)
    {
        var ids = await _context.Set<TreatmentPlan>()
            .AsNoTracking()
            .Where(p => p.CreatedByUserId == studentId)
            .Select(p => p.PatientId)
            .Distinct()
            .ToListAsync();
        return ids.ToHashSet();
    }

    public async Task AddAsync(TreatmentPlan plan)
    {
        await _context.Set<TreatmentPlan>().AddAsync(plan);
        await _context.SaveChangesAsync();
    }

    public async Task UpdateAsync(TreatmentPlan plan)
    {
        var existingDbItems = await _context.TreatmentItems
            .Where(i => i.TreatmentPlanId == plan.Id)
            .ToListAsync();
        var existingById = existingDbItems.ToDictionary(i => i.Id);
        var incomingIds = plan.Items.Select(i => i.Id).ToHashSet();

        // Remove itens que foram excluídos da coleção do plano
        foreach (var dbItem in existingDbItems)
        {
            if (!incomingIds.Contains(dbItem.Id))
            {
                _context.TreatmentItems.Remove(dbItem);
            }
        }

        var planEntry = _context.Entry(plan);
        var wasPlanDetached = planEntry.State == EntityState.Detached;
        if (wasPlanDetached)
        {
            var trackedPlan = _context.Set<TreatmentPlan>().Local.FirstOrDefault(p => p.Id == plan.Id);
            if (trackedPlan != null && !ReferenceEquals(trackedPlan, plan))
            {
                _context.Entry(trackedPlan).CurrentValues.SetValues(plan);
                _context.Entry(trackedPlan).State = EntityState.Modified;
            }
            else
            {
                planEntry.State = EntityState.Modified;
            }
        }

        var seenIds = new HashSet<Guid>();
        foreach (var item in plan.Items)
        {
            if (!seenIds.Add(item.Id))
                continue;

            if (existingById.TryGetValue(item.Id, out var trackedExisting))
            {
                if (!ReferenceEquals(trackedExisting, item))
                {
                    _context.Entry(trackedExisting).CurrentValues.SetValues(item);
                    _context.Entry(trackedExisting).State = EntityState.Modified;
                }
                else if (wasPlanDetached || _context.Entry(item).State == EntityState.Detached)
                {
                    _context.Entry(item).State = EntityState.Modified;
                }
            }
            else
            {
                var itemEntry = _context.Entry(item);
                if (itemEntry.State != EntityState.Added)
                {
                    itemEntry.State = EntityState.Added;
                }
            }
        }

        await _context.SaveChangesAsync();
    }
}
