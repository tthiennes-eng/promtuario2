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
            .Include(p => p.CreatedBy)
            .Where(p => p.PatientId == patientId)
            .OrderByDescending(p => p.UpdatedAt ?? p.CreatedAt)
            .ToListAsync();
    }

    public async Task<IEnumerable<TreatmentPlan>> GetAllPlansAsync()
    {
        return await _context.Set<TreatmentPlan>()
            .AsNoTracking()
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
            .Where(p => p.Status == TreatmentPlanStatus.Draft)
            .OrderByDescending(p => p.CreatedAt)
            .ToListAsync();
    }

    public async Task<TreatmentPlan?> GetByIdAsync(Guid id)
    {
        return await _context.Set<TreatmentPlan>()
            .Include(p => p.Items)
            .FirstOrDefaultAsync(p => p.Id == id);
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

    public async Task AddAsync(TreatmentPlan plan)
    {
        await _context.Set<TreatmentPlan>().AddAsync(plan);
        await _context.SaveChangesAsync();
    }

    public async Task UpdateAsync(TreatmentPlan plan)
    {
        var existingItemIds = await _context.TreatmentItems
            .AsNoTracking()
            .Where(i => i.TreatmentPlanId == plan.Id)
            .Select(i => i.Id)
            .ToListAsync();
        var existingSet = existingItemIds.ToHashSet();

        var planEntry = _context.Entry(plan);
        if (planEntry.State == EntityState.Detached)
        {
            _context.Set<TreatmentPlan>().Attach(plan);
            planEntry.State = EntityState.Modified;
        }

        var seenIds = new HashSet<Guid>();
        foreach (var item in plan.Items)
        {
            if (!seenIds.Add(item.Id))
            {
                continue;
            }

            var conflictingEntry = _context.ChangeTracker.Entries<TreatmentItem>()
                .FirstOrDefault(e => e.Entity.Id == item.Id && !ReferenceEquals(e.Entity, item));
            if (conflictingEntry != null)
            {
                conflictingEntry.State = EntityState.Detached;
            }

            var itemEntry = _context.Entry(item);
            if (!existingSet.Contains(item.Id))
            {
                itemEntry.State = EntityState.Added;
            }
            else if (itemEntry.State == EntityState.Detached)
            {
                itemEntry.State = EntityState.Modified;
            }
        }

        await _context.SaveChangesAsync();
    }
}
