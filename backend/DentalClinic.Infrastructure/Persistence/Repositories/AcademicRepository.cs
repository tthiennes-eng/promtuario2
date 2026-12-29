using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

public class AcademicRepository : IAcademicRepository
{
    private readonly ApplicationDbContext _context;

    public AcademicRepository(ApplicationDbContext context)
    {
        _context = context;
    }

    public async Task<IEnumerable<AcademicSemester>> GetSemestersAsync()
    {
        return await _context.AcademicSemesters
            .AsNoTracking()
            .OrderByDescending(s => s.IsActive)
            .ThenByDescending(s => s.StartDate)
            .ToListAsync();
    }

    public async Task<AcademicSemester?> GetSemesterByIdAsync(Guid id)
    {
        return await _context.AcademicSemesters.FirstOrDefaultAsync(s => s.Id == id);
    }

    public async Task<AcademicSemester?> GetActiveSemesterAsync()
    {
        return await _context.AcademicSemesters
            .AsNoTracking()
            .FirstOrDefaultAsync(s => s.IsActive);
    }

    public async Task AddSemesterAsync(AcademicSemester semester)
    {
        if (semester.IsActive)
        {
            var currentActives = await _context.AcademicSemesters.Where(s => s.IsActive).ToListAsync();
            foreach (var active in currentActives)
            {
                active.Deactivate();
            }
        }
        await _context.AcademicSemesters.AddAsync(semester);
        await _context.SaveChangesAsync();
    }

    public async Task UpdateSemesterAsync(AcademicSemester semester)
    {
        var entry = _context.Entry(semester);
        if (entry.State == EntityState.Detached)
            entry.State = EntityState.Modified;
        await _context.SaveChangesAsync();
    }

    public async Task SetActiveSemesterAsync(Guid semesterId)
    {
        var all = await _context.AcademicSemesters.ToListAsync();
        var target = all.FirstOrDefault(s => s.Id == semesterId)
            ?? throw new InvalidOperationException("Semestre letivo não encontrado.");

        foreach (var s in all)
        {
            if (s.Id == semesterId)
                s.Activate();
            else if (s.IsActive)
                s.Deactivate();
        }
        await _context.SaveChangesAsync();
    }

    public async Task<(int PairsCount, int GoalsCount)> CountSemesterDependenciesAsync(Guid semesterId)
    {
        if (semesterId == Guid.Empty) return (0, 0);
        var pairsCount = await _context.StudentPairs
            .AsNoTracking()
            .CountAsync(p => p.SemesterId == semesterId);
        var goalsCount = await _context.AcademicGoals
            .AsNoTracking()
            .CountAsync(g => g.SemesterId == semesterId);
        return (pairsCount, goalsCount);
    }

    public async Task DeleteSemesterAsync(AcademicSemester semester)
    {
        _context.AcademicSemesters.Remove(semester);
        await _context.SaveChangesAsync();
    }

    public async Task<IEnumerable<StudentPair>> GetPairsAsync(Guid? semesterId = null, Guid? clinicId = null, bool includeInactive = false)
    {
        var query = _context.StudentPairs
            .AsNoTracking()
            .Include(p => p.Semester)
            .Include(p => p.Clinic)
            .Include(p => p.StudentA)
            .Include(p => p.StudentB)
            .AsQueryable();

        if (!includeInactive)
            query = query.Where(p => p.IsActive);
        if (semesterId.HasValue && semesterId.Value != Guid.Empty)
            query = query.Where(p => p.SemesterId == semesterId.Value);
        if (clinicId.HasValue && clinicId.Value != Guid.Empty)
            query = query.Where(p => p.ClinicId == clinicId.Value);

        return await query
            .OrderBy(p => p.ClassGroup)
            .ThenBy(p => p.DisplayName)
            .ToListAsync();
    }

    public async Task<StudentPair?> GetPairByIdAsync(Guid id)
    {
        return await _context.StudentPairs
            .Include(p => p.Semester)
            .Include(p => p.Clinic)
            .Include(p => p.StudentA)
            .Include(p => p.StudentB)
            .FirstOrDefaultAsync(p => p.Id == id);
    }

    public async Task<IEnumerable<StudentPair>> GetActivePairsForStudentAsync(Guid studentId, Guid? clinicId = null)
    {
        if (studentId == Guid.Empty)
            return Array.Empty<StudentPair>();

        var query = _context.StudentPairs
            .AsNoTracking()
            .Include(p => p.Semester)
            .Include(p => p.Clinic)
            .Where(p => p.IsActive &&
                        (p.StudentAId == studentId || p.StudentBId == studentId) &&
                        (p.Semester == null || p.Semester.IsActive));

        if (clinicId.HasValue && clinicId.Value != Guid.Empty)
            query = query.Where(p => p.ClinicId == clinicId.Value);

        return await query
            .OrderByDescending(p => p.UpdatedAt ?? p.CreatedAt)
            .ToListAsync();
    }

    public async Task<HashSet<Guid>> GetActivePartnerStudentIdsAsync(Guid studentId)
    {
        var partners = new HashSet<Guid>();
        if (studentId == Guid.Empty) return partners;

        var pairs = await _context.StudentPairs
            .AsNoTracking()
            .Include(p => p.Semester)
            .Where(p => p.IsActive &&
                        (p.StudentAId == studentId || p.StudentBId == studentId) &&
                        (p.Semester == null || p.Semester.IsActive))
            .Select(p => new { p.StudentAId, p.StudentBId })
            .ToListAsync();

        foreach (var pair in pairs)
        {
            if (pair.StudentAId != Guid.Empty && pair.StudentAId != studentId)
                partners.Add(pair.StudentAId);
            if (pair.StudentBId.HasValue && pair.StudentBId.Value != Guid.Empty && pair.StudentBId.Value != studentId)
                partners.Add(pair.StudentBId.Value);
        }
        return partners;
    }

    public async Task AddPairAsync(StudentPair pair)
    {
        await _context.StudentPairs.AddAsync(pair);
        await _context.SaveChangesAsync();
    }

    public async Task UpdatePairAsync(StudentPair pair)
    {
        var entry = _context.Entry(pair);
        if (entry.State == EntityState.Detached)
            entry.State = EntityState.Modified;
        await _context.SaveChangesAsync();
    }

    public async Task DeletePairAsync(StudentPair pair)
    {
        var entity = pair;
        if (_context.Entry(pair).State == EntityState.Detached)
        {
            var tracked = await _context.StudentPairs.FindAsync(pair.Id);
            if (tracked == null) return;
            entity = tracked;
        }
        _context.StudentPairs.Remove(entity);
        await _context.SaveChangesAsync();
    }

    public async Task<IEnumerable<AcademicGoal>> GetGoalsAsync(Guid? semesterId = null, Guid? clinicId = null, Guid? studentId = null)
    {
        var query = _context.AcademicGoals
            .AsNoTracking()
            .Include(g => g.Semester)
            .Include(g => g.Clinic)
            .Include(g => g.Student)
            .AsQueryable();

        if (semesterId.HasValue && semesterId.Value != Guid.Empty)
            query = query.Where(g => g.SemesterId == semesterId.Value);
        if (clinicId.HasValue && clinicId.Value != Guid.Empty)
            query = query.Where(g => g.ClinicId == clinicId.Value);
        if (studentId.HasValue && studentId.Value != Guid.Empty)
            query = query.Where(g => g.StudentId == studentId.Value);

        return await query
            .OrderBy(g => g.Student != null ? g.Student.Name : string.Empty)
            .ThenBy(g => g.ProcedureName)
            .ToListAsync();
    }

    public async Task<AcademicGoal?> GetGoalByIdAsync(Guid id)
    {
        return await _context.AcademicGoals
            .Include(g => g.Semester)
            .Include(g => g.Clinic)
            .Include(g => g.Student)
            .FirstOrDefaultAsync(g => g.Id == id);
    }

    public async Task AddGoalAsync(AcademicGoal goal)
    {
        await _context.AcademicGoals.AddAsync(goal);
        await _context.SaveChangesAsync();
    }

    public async Task UpdateGoalAsync(AcademicGoal goal)
    {
        var entry = _context.Entry(goal);
        if (entry.State == EntityState.Detached)
            entry.State = EntityState.Modified;
        await _context.SaveChangesAsync();
    }

    public async Task DeleteGoalAsync(AcademicGoal goal)
    {
        var entity = goal;
        if (_context.Entry(goal).State == EntityState.Detached)
        {
            var tracked = await _context.AcademicGoals.FindAsync(goal.Id);
            if (tracked == null) return;
            entity = tracked;
        }
        _context.AcademicGoals.Remove(entity);
        await _context.SaveChangesAsync();
    }
}
