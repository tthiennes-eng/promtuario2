using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

public class ProntuarioRepository : IProntuarioRepository
{
    private const int LockStripeCount = 256;
    private static readonly SemaphoreSlim[] WriteLocks =
        Enumerable.Range(0, LockStripeCount).Select(_ => new SemaphoreSlim(1, 1)).ToArray();

    private readonly ApplicationDbContext _context;

    public ProntuarioRepository(ApplicationDbContext context)
    {
        _context = context;
    }

    private static SemaphoreSlim GetWriteLock(string key)
    {
        var idx = (int)((uint)StringComparer.Ordinal.GetHashCode(key) % (uint)LockStripeCount);
        return WriteLocks[idx];
    }

    public async Task<Odontogram?> GetOdontogramByPatientIdAsync(Guid patientId)
    {
        return await _context.Odontograms
            .FirstOrDefaultAsync(o => o.PatientId == patientId);
    }

    public async Task SaveOdontogramAsync(Odontogram odontogram)
    {
        var gate = GetWriteLock($"odontogram:{odontogram.PatientId:N}");
        await gate.WaitAsync();
        try
        {
            var existing = await GetOdontogramByPatientIdAsync(odontogram.PatientId);
            if (existing == null)
            {
                _context.Odontograms.Add(odontogram);
            }
            else
            {
                existing.ReplaceTeeth(odontogram.Teeth, odontogram.UpdatedBy, odontogram.ResponsiblePair);
            }

            await _context.SaveChangesAsync();
        }
        finally
        {
            gate.Release();
        }
    }

    public async Task<Evolution> AddEvolutionAsync(Guid patientId, string description, Guid professorId, Guid studentId, Guid? clinicId = null, string? responsiblePair = null)
    {
        Guid resolvedClinicId = Guid.Empty;
        if (clinicId.HasValue && clinicId.Value != Guid.Empty)
        {
            var clinicActive = await _context.Clinics.AsNoTracking().AnyAsync(c => c.Id == clinicId.Value && c.IsActive);
            if (!clinicActive)
            {
                throw new InvalidOperationException("Clínica informada não foi encontrada ou está inativa.");
            }
            resolvedClinicId = clinicId.Value;
        }
        else
        {
            var clinic = await _context.Clinics
                .AsNoTracking()
                .Where(c => c.IsActive)
                .OrderBy(c => c.CreatedAt)
                .FirstOrDefaultAsync();
            if (clinic == null)
            {
                throw new InvalidOperationException("Nenhuma clínica ativa cadastrada para registrar a evolução.");
            }
            resolvedClinicId = clinic.Id;
        }

        var resolvedProfessorId = professorId == Guid.Empty ? studentId : professorId;

        var evolution = Evolution.Create(
            patientId,
            studentId,
            resolvedProfessorId,
            resolvedClinicId,
            description,
            responsiblePair
        );

        _context.Evolutions.Add(evolution);
        await _context.SaveChangesAsync();

        return await _context.Evolutions
            .Include(e => e.Professor)
            .Include(e => e.Student)
            .Include(e => e.Clinic)
            .FirstAsync(e => e.Id == evolution.Id);
    }

    public async Task<IEnumerable<Evolution>> GetEvolutionHistoryAsync(Guid patientId)
    {
        return await _context.Evolutions
            .AsNoTracking()
            .Include(e => e.Professor)
            .Include(e => e.Student)
            .Include(e => e.Clinic)
            .Where(e => e.PatientId == patientId)
            .OrderByDescending(e => e.CreatedAt)
            .ToListAsync();
    }

    public async Task<IEnumerable<Evolution>> GetPendingEvolutionsAsync(Guid? clinicId = null)
    {
        var query = _context.Evolutions
            .AsNoTracking()
            .Include(e => e.Patient)
            .Include(e => e.Professor)
            .Include(e => e.Student)
            .Include(e => e.Clinic)
            .Where(e => !e.IsSignedByProfessor && e.Patient != null && e.Patient.IsActive);

        if (clinicId.HasValue && clinicId.Value != Guid.Empty)
        {
            query = query.Where(e => e.ClinicId == clinicId.Value);
        }

        return await query
            .OrderByDescending(e => e.CreatedAt)
            .ToListAsync();
    }

    public async Task<Evolution?> GetEvolutionByIdAsync(Guid id)
    {
        return await _context.Evolutions
            .Include(e => e.Professor)
            .Include(e => e.Student)
            .Include(e => e.Clinic)
            .FirstOrDefaultAsync(e => e.Id == id);
    }

    public async Task UpdateEvolutionAsync(Evolution evolution)
    {
        // Evita DbSet.Update(evolution), que marca Professor/Student/Clinic/Patient como Modified (HIGH-12)
        var entry = _context.Entry(evolution);
        if (entry.State == EntityState.Detached)
        {
            entry.State = EntityState.Modified;
        }
        await _context.SaveChangesAsync();
    }

    public async Task<bool> TrySignEvolutionAsync(Guid evolutionId, Guid professorId, DateTime signedAt)
    {
        var nowUtc = DateTime.UtcNow;
        if (_context.Database.IsRelational())
        {
            var affected = await _context.Evolutions
                .Where(e => e.Id == evolutionId && !e.IsSignedByProfessor)
                .ExecuteUpdateAsync(setters => setters
                    .SetProperty(e => e.ProfessorId, professorId)
                    .SetProperty(e => e.IsSignedByProfessor, true)
                    .SetProperty(e => e.SignedAt, signedAt)
                    .SetProperty(e => e.UpdatedAt, nowUtc));
            return affected > 0;
        }

        // Fallback para provedor InMemory (testes unitários): verifica valor original no ChangeTracker antes de persistir
        var existing = await _context.Evolutions.FirstOrDefaultAsync(e => e.Id == evolutionId);
        if (existing == null)
            return false;

        var wasAlreadySigned = _context.Entry(existing)
            .OriginalValues
            .GetValue<bool>(nameof(Evolution.IsSignedByProfessor));
        if (wasAlreadySigned)
            return false;

        if (!existing.IsSignedByProfessor)
        {
            existing.Sign(professorId, allowOverride: true);
        }
        await _context.SaveChangesAsync();
        return true;
    }

    public async Task<bool> TryDeleteUnsignedEvolutionAsync(Guid evolutionId)
    {
        if (_context.Database.IsRelational())
        {
            var affected = await _context.Evolutions
                .Where(e => e.Id == evolutionId && !e.IsSignedByProfessor)
                .ExecuteDeleteAsync();
            return affected > 0;
        }

        var existing = await _context.Evolutions.FirstOrDefaultAsync(e => e.Id == evolutionId);
        if (existing == null || existing.IsSignedByProfessor)
            return false;

        _context.Evolutions.Remove(existing);
        await _context.SaveChangesAsync();
        return true;
    }

    public async Task DeleteEvolutionAsync(Evolution evolution)
    {
        _context.Evolutions.Remove(evolution);
        await _context.SaveChangesAsync();
    }

    public async Task<Prescription> CreatePrescriptionAsync(Prescription prescription)
    {
        _context.Prescriptions.Add(prescription);
        await _context.SaveChangesAsync();
        return await _context.Prescriptions
            .Include(p => p.Doctor)
            .FirstAsync(p => p.Id == prescription.Id);
    }

    public async Task<IEnumerable<Prescription>> GetPrescriptionHistoryAsync(Guid patientId)
    {
        return await _context.Prescriptions
            .AsNoTracking()
            .Include(p => p.Doctor)
            .Where(p => p.PatientId == patientId)
            .OrderByDescending(p => p.CreatedAt)
            .ToListAsync();
    }

    public async Task<MedicalCertificate> CreateCertificateAsync(MedicalCertificate certificate)
    {
        _context.Certificates.Add(certificate);
        await _context.SaveChangesAsync();
        return await _context.Certificates
            .Include(c => c.Doctor)
            .FirstAsync(c => c.Id == certificate.Id);
    }

    public async Task<IEnumerable<MedicalCertificate>> GetCertificateHistoryAsync(Guid patientId)
    {
        return await _context.Certificates
            .AsNoTracking()
            .Include(c => c.Doctor)
            .Where(c => c.PatientId == patientId)
            .OrderByDescending(c => c.CreatedAt)
            .ToListAsync();
    }

    public async Task<Anamnese?> GetAnamneseByPatientIdAsync(Guid patientId)
    {
        return await _context.Anamneses
            .FirstOrDefaultAsync(a => a.PatientId == patientId);
    }

    public async Task SaveAnamneseAsync(Anamnese anamnese)
    {
        var gate = GetWriteLock($"anamnese:{anamnese.PatientId:N}");
        await gate.WaitAsync();
        try
        {
            var existing = await GetAnamneseByPatientIdAsync(anamnese.PatientId);
            if (existing == null)
                _context.Anamneses.Add(anamnese);
            else
                existing.Update(anamnese.RespostasJson, anamnese.CriadoPorId);

            await _context.SaveChangesAsync();
        }
        finally
        {
            gate.Release();
        }
    }

    private static bool IsUniqueViolation(DbUpdateException ex)
    {
        Exception? cur = ex;
        while (cur != null)
        {
            if (cur is Npgsql.PostgresException pg)
                return pg.SqlState == "23505";
            if (cur.Message.Contains("23503", StringComparison.OrdinalIgnoreCase) ||
                cur.Message.Contains("foreign key", StringComparison.OrdinalIgnoreCase))
            {
                return false;
            }
            if (cur.Message.Contains("23505", StringComparison.OrdinalIgnoreCase) ||
                cur.Message.Contains("duplicate key", StringComparison.OrdinalIgnoreCase) ||
                cur.Message.Contains("UNIQUE constraint", StringComparison.OrdinalIgnoreCase) ||
                cur.Message.Contains("version conflict", StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
            cur = cur.InnerException;
        }
        return false;
    }

    public async Task<ClinicalSheetRecord> SaveAnamneseWithSheetAsync(
        Guid patientId,
        string respostasJson,
        Guid userId,
        string? responsiblePair = null)
    {
        var gate = GetWriteLock($"anamnese:{patientId:N}");
        await gate.WaitAsync();
        try
        {
            var isRelational = _context.Database.IsRelational();
            var strategy = _context.Database.CreateExecutionStrategy();

            for (var attempt = 0; attempt < 3; attempt++)
            {
                try
                {
                    return await strategy.ExecuteAsync(async () =>
                    {
                        await using var tx = isRelational
                            ? await _context.Database.BeginTransactionAsync()
                            : null;
                        Anamnese? existingAnamnese = null;
                        Anamnese? createdAnamnese = null;
                        ClinicalSheetRecord? record = null;
                        try
                        {
                            existingAnamnese = await GetAnamneseByPatientIdAsync(patientId);
                            if (existingAnamnese == null)
                            {
                                createdAnamnese = Anamnese.Create(patientId, respostasJson, userId);
                                _context.Anamneses.Add(createdAnamnese);
                            }
                            else
                            {
                                existingAnamnese.Update(respostasJson, userId);
                            }

                            var latestVersion = await _context.ClinicalSheets
                                .Where(s => s.PatientId == patientId && s.SheetType == "anamnese")
                                .Select(s => (int?)s.Version)
                                .MaxAsync() ?? 0;

                            record = ClinicalSheetRecord.Create(
                                patientId,
                                "anamnese",
                                respostasJson,
                                latestVersion + 1,
                                userId,
                                responsiblePair);
                            _context.ClinicalSheets.Add(record);

                            await _context.SaveChangesAsync();
                            if (tx != null)
                                await tx.CommitAsync();
                            return record;
                        }
                        catch
                        {
                            if (tx != null)
                            {
                                try { await tx.RollbackAsync(); } catch { }
                            }
                            if (record != null)
                                _context.Entry(record).State = EntityState.Detached;
                            if (createdAnamnese != null)
                                _context.Entry(createdAnamnese).State = EntityState.Detached;
                            if (existingAnamnese != null)
                                _context.Entry(existingAnamnese).State = EntityState.Detached;
                            throw;
                        }
                    });
                }
                catch (DbUpdateException ex) when (IsUniqueViolation(ex) && attempt < 2)
                {
                    // Conflito de versão concorrente: tenta novamente com nova leitura de latestVersion
                }
            }

            throw new InvalidOperationException("Não foi possível salvar a anamnese devido a conflito concorrente de versão.");
        }
        finally
        {
            gate.Release();
        }
    }

    public async Task<ClinicalSheetRecord?> GetLatestClinicalSheetAsync(Guid patientId, string sheetType)
    {
        var normalized = sheetType.Trim().ToLowerInvariant();
        return await _context.ClinicalSheets
            .AsNoTracking()
            .Where(s => s.PatientId == patientId && s.SheetType == normalized)
            .OrderByDescending(s => s.Version)
            .ThenByDescending(s => s.CreatedAt)
            .FirstOrDefaultAsync();
    }

    public async Task<ClinicalSheetRecord> SaveClinicalSheetAsync(Guid patientId, string sheetType, string dataJson, Guid userId, string? responsiblePair = null)
    {
        var normalized = sheetType.Trim().ToLowerInvariant();
        var gate = GetWriteLock($"sheet:{patientId:N}:{normalized}");
        await gate.WaitAsync();
        try
        {
            for (var attempt = 0; attempt < 3; attempt++)
            {
                var latestVersion = await _context.ClinicalSheets
                    .Where(s => s.PatientId == patientId && s.SheetType == normalized)
                    .Select(s => (int?)s.Version)
                    .MaxAsync() ?? 0;

                var record = ClinicalSheetRecord.Create(patientId, normalized, dataJson, latestVersion + 1, userId, responsiblePair);
                _context.ClinicalSheets.Add(record);
                try
                {
                    await _context.SaveChangesAsync();
                    return record;
                }
                catch (DbUpdateException ex) when (IsUniqueViolation(ex) && attempt < 2)
                {
                    _context.Entry(record).State = EntityState.Detached;
                }
            }

            throw new InvalidOperationException($"Conflito de versão ao salvar ficha '{normalized}'.");
        }
        finally
        {
            gate.Release();
        }
    }

    public async Task<IEnumerable<ClinicalSheetRecord>> GetClinicalSheetHistoryAsync(Guid patientId, string sheetType)
    {
        var normalized = sheetType.Trim().ToLowerInvariant();
        return await _context.ClinicalSheets
            .AsNoTracking()
            .Where(s => s.PatientId == patientId && s.SheetType == normalized)
            .OrderByDescending(s => s.Version)
            .ThenByDescending(s => s.CreatedAt)
            .ToListAsync();
    }

    public async Task<IEnumerable<ClinicalSheetRecord>> GetAllLatestClinicalSheetsAsync(Guid patientId)
    {
        if (_context.Database.IsNpgsql())
        {
            // Usa DISTINCT ON no PostgreSQL para evitar carregar todas as versões JSONB históricas em RAM (MED-04)
            return await _context.ClinicalSheets
                .FromSqlInterpolated(
                    $"SELECT DISTINCT ON (tipo) * FROM prontuario_fichas WHERE paciente_id = {patientId} ORDER BY tipo, versao DESC, criado_em DESC")
                .AsNoTracking()
                .ToListAsync();
        }

        var latestIds = await _context.ClinicalSheets
            .AsNoTracking()
            .Where(s => s.PatientId == patientId)
            .GroupBy(s => s.SheetType)
            .Select(g => g.OrderByDescending(s => s.Version).ThenByDescending(s => s.CreatedAt).Select(s => s.Id).First())
            .ToListAsync();

        if (latestIds.Count == 0)
            return Array.Empty<ClinicalSheetRecord>();

        return await _context.ClinicalSheets
            .AsNoTracking()
            .Where(s => latestIds.Contains(s.Id))
            .ToListAsync();
    }

    public async Task<IEnumerable<ClinicalSheetRecord>> GetAllClinicalSheetVersionsAsync(Guid patientId)
    {
        return await _context.ClinicalSheets
            .AsNoTracking()
            .Where(s => s.PatientId == patientId)
            .OrderByDescending(s => s.CreatedAt)
            .ToListAsync();
    }

    public async Task<IEnumerable<ClinicalSheetVersionMetadata>> GetAllClinicalSheetVersionMetadataAsync(Guid patientId)
    {
        return await _context.ClinicalSheets
            .AsNoTracking()
            .Where(s => s.PatientId == patientId)
            .OrderByDescending(s => s.CreatedAt)
            .Select(s => new ClinicalSheetVersionMetadata(
                s.Id,
                s.PatientId,
                s.SheetType,
                s.Version,
                s.CreatedByUserId,
                s.ResponsiblePair,
                s.CreatedAt))
            .ToListAsync();
    }

    public async Task<HashSet<Guid>> GetLinkedPatientIdsByStudentAsync(Guid studentId)
    {
        var ids = await _context.Evolutions
            .AsNoTracking()
            .Where(e => e.StudentId == studentId)
            .Select(e => e.PatientId)
            .Distinct()
            .ToListAsync();
        return ids.ToHashSet();
    }
}
