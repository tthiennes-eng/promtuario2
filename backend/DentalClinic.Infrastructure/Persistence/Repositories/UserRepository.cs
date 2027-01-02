using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

/// <summary>
/// Implementação do repositório de usuários utilizando Entity Framework Core.
/// Sincronizado com o esquema PostgreSQL (usuarios).
/// </summary>
public class UserRepository : IUserRepository
{
    private readonly ApplicationDbContext _context;
    private readonly IAuthValidationCacheInvalidator? _authCacheInvalidator;

    public UserRepository(
        ApplicationDbContext context,
        IAuthValidationCacheInvalidator? authCacheInvalidator = null)
    {
        _context = context;
        _authCacheInvalidator = authCacheInvalidator;
    }

    public async Task<User?> GetByEmailAsync(string email)
    {
        if (string.IsNullOrWhiteSpace(email)) return null;
        var normalized = email.Trim().ToLowerInvariant();
        return await _context.Users
            .FirstOrDefaultAsync(u => u.EmailAddress.Value == normalized);
    }

    public async Task<User?> GetByIdAsync(Guid id)
    {
        return await _context.Users.FindAsync(id);
    }

    public async Task<IEnumerable<User>> GetAllAsync(
        DentalClinic.Core.Domain.Entities.UserRole? role = null,
        string? search = null,
        bool includeEmailSearch = true)
    {
        var query = _context.Users.AsNoTracking().AsQueryable();

        if (!string.IsNullOrWhiteSpace(search))
        {
            var term = search.Trim().ToLowerInvariant();
            if (includeEmailSearch)
            {
                query = query.Where(u =>
                    u.Name.ToLower().Contains(term) ||
                    u.EmailAddress.Value.ToLower().Contains(term));
            }
            else
            {
                query = query.Where(u => u.Name.ToLower().Contains(term));
            }
        }

        var users = await query
            .OrderBy(u => u.Name)
            .ToListAsync();

        if (role.HasValue)
        {
            // Filtra após materialização para evitar erro Npgsql 42846 ("cannot cast type integer[] to jsonb")
            // na coluna JSONB perfis_json ao traduzir List<UserRole>.Contains(...) para SQL.
            var targetRole = role.Value;
            users = users
                .Where(u => (u.Roles != null && u.Roles.Contains(targetRole)) || u.Role == targetRole)
                .ToList();
        }

        return users;
    }

    public async Task<IEnumerable<User>> GetByIdsAsync(IEnumerable<Guid> ids)
    {
        var idList = ids?.Where(id => id != Guid.Empty).Distinct().ToList() ?? new List<Guid>();
        if (idList.Count == 0)
            return Array.Empty<User>();

        return await _context.Users
            .AsNoTracking()
            .Where(u => idList.Contains(u.Id))
            .ToListAsync();
    }

    public async Task AddAsync(User user)
    {
        await _context.Users.AddAsync(user);
        await _context.SaveChangesAsync();
    }

    public async Task UpdateAsync(User user)
    {
        var entry = _context.Entry(user);
        if (entry.State == EntityState.Detached)
        {
            entry.State = EntityState.Modified;
        }
        await _context.SaveChangesAsync();
        if (_authCacheInvalidator != null)
        {
            await _authCacheInvalidator.InvalidateUserAsync(user.Id);
        }
    }

    public async Task<bool> HasClinicalOrAcademicReferencesAsync(Guid userId)
    {
        if (userId == Guid.Empty) return false;

        if (await _context.Appointments.AsNoTracking().AnyAsync(a =>
                a.DoctorId == userId || a.StudentId == userId || a.ProfessorId == userId))
            return true;

        if (await _context.Evolutions.AsNoTracking().AnyAsync(e =>
                e.StudentId == userId || e.ProfessorId == userId))
            return true;

        if (await _context.TreatmentPlans.AsNoTracking().AnyAsync(p =>
                p.CreatedByUserId == userId))
            return true;

        if (await _context.Anamneses.AsNoTracking().AnyAsync(a => a.CriadoPorId == userId))
            return true;

        if (await _context.Odontograms.AsNoTracking().AnyAsync(o => o.UpdatedBy == userId))
            return true;

        if (await _context.ClinicalSheets.AsNoTracking().AnyAsync(s => s.CreatedByUserId == userId))
            return true;

        if (await _context.Prescriptions.AsNoTracking().AnyAsync(p => p.DoctorId == userId))
            return true;

        if (await _context.Certificates.AsNoTracking().AnyAsync(c => c.DoctorId == userId))
            return true;

        if (await _context.Anexos.AsNoTracking().AnyAsync(a => a.CriadoPorId == userId))
            return true;

        if (await _context.StudentPairs.AsNoTracking().AnyAsync(p =>
                p.StudentAId == userId || p.StudentBId == userId))
            return true;

        if (await _context.AcademicGoals.AsNoTracking().AnyAsync(g => g.StudentId == userId))
            return true;

        if (await _context.Attachments.AsNoTracking().AnyAsync(a => a.UploadedByUserId == userId))
            return true;

        if (await _context.PatientChangeLogs.AsNoTracking().AnyAsync(l => l.UserId == userId))
            return true;

        return false;
    }

    public async Task DeleteAsync(User user)
    {
        var sessions = await _context.UserSessions.Where(s => s.UserId == user.Id).ToListAsync();
        if (sessions.Count > 0)
            _context.UserSessions.RemoveRange(sessions);

        var notifications = await _context.Notifications.Where(n => n.UserId == user.Id).ToListAsync();
        if (notifications.Count > 0)
            _context.Notifications.RemoveRange(notifications);

        // Preserva registros de auditoria LGPD desvinculando apenas a FK opcional do usuário excluído
        var auditLogs = await _context.LogsAuditoria.Where(l => l.UsuarioId == user.Id).ToListAsync();
        foreach (var log in auditLogs)
        {
            log.UsuarioId = null;
        }

        _context.Users.Remove(user);
        await _context.SaveChangesAsync();
        if (_authCacheInvalidator != null)
        {
            await _authCacheInvalidator.InvalidateUserAsync(user.Id);
        }
    }
}
