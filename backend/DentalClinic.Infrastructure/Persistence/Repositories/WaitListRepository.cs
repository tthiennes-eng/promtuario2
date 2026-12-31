using System.Data;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

public class WaitListRepository : IWaitListRepository
{
    private static readonly SemaphoreSlim QueueNumberLock = new(1, 1);
    private readonly ApplicationDbContext _context;

    public WaitListRepository(ApplicationDbContext context)
    {
        _context = context;
    }

    public async Task<IEnumerable<WaitListEntry>> GetActiveByClinicAsync(Guid clinicId)
    {
        return await _context.WaitListEntries
            .Include(w => w.Patient)
            .Where(w => w.ClinicId == clinicId && !w.IsResolved && (w.Patient == null || w.Patient.IsActive))
            .OrderBy(w => w.CreatedAt)
            .ThenBy(w => w.QueueNumber)
            .ToListAsync();
    }

    public async Task<IEnumerable<WaitListEntry>> GetAllActiveAsync()
    {
        return await _context.WaitListEntries
            .Include(w => w.Patient)
            .Where(w => !w.IsResolved && (w.Patient == null || w.Patient.IsActive))
            .OrderBy(w => w.CreatedAt)
            .ThenBy(w => w.QueueNumber)
            .ToListAsync();
    }

    public async Task<IEnumerable<WaitListEntry>> GetActiveBySpecialtyAsync(Specialty specialty)
    {
        return await _context.WaitListEntries
            .Include(w => w.Patient)
            .Where(w => w.Specialty == specialty && !w.IsResolved && (w.Patient == null || w.Patient.IsActive))
            .OrderBy(w => w.CreatedAt)
            .ThenBy(w => w.QueueNumber)
            .ToListAsync();
    }

    public async Task<WaitListEntry?> GetByIdAsync(Guid id)
    {
        return await _context.WaitListEntries
            .Include(w => w.Patient)
            .FirstOrDefaultAsync(w => w.Id == id);
    }

    private async Task<int> AllocateNextQueueNumberAsync()
    {
        if (_context.Database.IsNpgsql())
        {
            try
            {
                var connection = _context.Database.GetDbConnection();
                var shouldClose = connection.State != ConnectionState.Open;
                if (shouldClose) await connection.OpenAsync();
                try
                {
                    await using var cmd = connection.CreateCommand();
                    cmd.Transaction = _context.Database.CurrentTransaction?.GetDbTransaction();
                    cmd.CommandText = "SELECT nextval('public.lista_espera_senha_seq')";
                    var raw = await cmd.ExecuteScalarAsync();
                    if (raw != null && raw != DBNull.Value)
                    {
                        return Convert.ToInt32(raw);
                    }
                }
                finally
                {
                    if (shouldClose && connection.State == ConnectionState.Open)
                        await connection.CloseAsync();
                }
            }
            catch
            {
                // Fallback seguro caso a sequência ainda não exista ou o provider não seja PostgreSQL
            }
        }

        var fallbackMax = await _context.WaitListEntries
            .Select(w => (int?)w.QueueNumber)
            .MaxAsync() ?? 0;
        return fallbackMax + 1;
    }

    public async Task AddAsync(WaitListEntry entry)
    {
        await QueueNumberLock.WaitAsync();
        try
        {
            if (entry.QueueNumber <= 0)
            {
                var nextNumber = await AllocateNextQueueNumberAsync();
                entry.SetQueueNumber(nextNumber);
            }

            await _context.WaitListEntries.AddAsync(entry);
            await _context.SaveChangesAsync();
        }
        finally
        {
            QueueNumberLock.Release();
        }
    }

    public async Task UpdateAsync(WaitListEntry entry)
    {
        var dbEntry = _context.Entry(entry);
        if (dbEntry.State == EntityState.Detached)
        {
            dbEntry.State = EntityState.Modified;
        }
        await _context.SaveChangesAsync();
    }

    public async Task ResolveEntryAsync(Guid entryId)
    {
        var entry = await _context.WaitListEntries.FindAsync(entryId);
        if (entry != null)
        {
            entry.Resolve();
            await _context.SaveChangesAsync();
        }
    }
}
