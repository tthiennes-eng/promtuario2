using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

/// <summary>
/// Implementação do repositório de clínicas.
/// </summary>
public class ClinicRepository : IClinicRepository
{
    private readonly ApplicationDbContext _context;

    private static readonly Dictionary<string, int> RomanOrder = new(StringComparer.OrdinalIgnoreCase)
    {
        ["i"] = 1,
        ["ii"] = 2,
        ["iii"] = 3,
        ["iv"] = 4,
        ["v"] = 5,
        ["vi"] = 6,
        ["vii"] = 7,
        ["viii"] = 8,
        ["ix"] = 9,
        ["x"] = 10
    };

    private static readonly Regex NumberedClinicPattern = new(
        @"^clinica\s+(i|ii|iii|iv|v|vi|vii|viii|ix|x|\d+)$",
        RegexOptions.Compiled | RegexOptions.IgnoreCase);

    public ClinicRepository(ApplicationDbContext context)
    {
        _context = context;
    }

    private static bool IsMissingColumnError(Exception ex)
    {
        for (var cur = ex; cur != null; cur = cur.InnerException)
        {
            if (cur is OperationCanceledException) return false;
            if (cur.Message.Contains("42703", StringComparison.Ordinal))
                return true;
        }
        return false;
    }

    public async Task<IEnumerable<Clinic>> GetAllAsync(bool includeInactive = false)
    {
        List<Clinic> clinics;
        try
        {
            var query = _context.Set<Clinic>().AsNoTracking().AsQueryable();
            if (!includeInactive)
            {
                query = query.Where(c => c.IsActive);
            }

            clinics = await query.ToListAsync();
        }
        catch (Exception ex) when (IsMissingColumnError(ex))
        {
            Console.WriteLine($">>> AVISO em ClinicRepository.GetAllAsync (auto-corrigindo schema 42703): {ex.Message}");
            await EnsureClinicColumnsAsync();
            try
            {
                var retryQuery = _context.Set<Clinic>().AsNoTracking().AsQueryable();
                if (!includeInactive)
                {
                    retryQuery = retryQuery.Where(c => c.IsActive);
                }
                clinics = await retryQuery.ToListAsync();
            }
            catch
            {
                clinics = await ReadClinicsSchemaSafeAsync(includeInactive);
            }
        }

        return clinics
            .OrderBy(c => GetSequenceNumber(c.Name).HasValue ? 0 : 1)
            .ThenBy(c => GetSequenceNumber(c.Name) ?? int.MaxValue)
            .ThenBy(c => NormalizeName(c.Name), StringComparer.Ordinal)
            .ThenBy(c => c.CreatedAt)
            .GroupBy(c => NormalizeName(c.Name), StringComparer.Ordinal)
            .Select(g => g.First())
            .ToList();
    }

    private async Task<List<Clinic>> ReadClinicsSchemaSafeAsync(bool includeInactive)
    {
        var result = new List<Clinic>();
        var conn = _context.Database.GetDbConnection();
        var shouldClose = conn.State != System.Data.ConnectionState.Open;
        if (shouldClose)
        {
            await conn.OpenAsync();
        }

        try
        {
            var cols = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            await using (var metaCmd = conn.CreateCommand())
            {
                metaCmd.CommandText = @"
                    SELECT column_name
                    FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = 'clinicas';";
                await using var reader = await metaCmd.ExecuteReaderAsync();
                while (await reader.ReadAsync())
                {
                    cols.Add(reader.GetString(0));
                }
            }

            if (cols.Count == 0) return result;

            string Pick(string preferred, string fallback, string sqlDefault)
            {
                if (cols.Contains(preferred)) return $"\"{preferred}\"";
                if (cols.Contains(fallback)) return $"\"{fallback}\"";
                return sqlDefault;
            }

            var idExpr = Pick("id", "Id", "NULL::uuid");
            var nameExpr = Pick("nome", "Name", "''");
            var descExpr = Pick("descricao", "Description", "''");
            var specExpr = Pick("especialidade", "Specialty", "8");
            var locExpr = Pick("localizacao", "Location", "''");
            var capExpr = Pick("capacidade", "MaxCapacity", "1");
            var openExpr = Pick("horario_abertura", "OpeningTime", "'08:00'");
            var closeExpr = Pick("horario_fechamento", "ClosingTime", "'18:00'");
            var slotExpr = Pick("duracao_slot_minutos", "SlotDurationMinutes", "60");
            var activeExpr = Pick("ativo", "IsActive", "true");
            var createdExpr = Pick("criado_em", "CreatedAt", "now()");
            var updatedExpr = Pick("atualizado_em", "UpdatedAt", "NULL");
            var metaExpr = Pick("metadata_json", "MetadataJson", "NULL");

            await using var cmd = conn.CreateCommand();
            cmd.CommandText = $@"
                SELECT
                    {idExpr}::text,
                    COALESCE({nameExpr}::text, ''),
                    COALESCE({descExpr}::text, ''),
                    COALESCE({specExpr}::text, '8'),
                    COALESCE({locExpr}::text, ''),
                    COALESCE({capExpr}::text, '1'),
                    COALESCE({openExpr}::text, '08:00'),
                    COALESCE({closeExpr}::text, '18:00'),
                    COALESCE({slotExpr}::text, '60'),
                    COALESCE({activeExpr}::text, 'true'),
                    {createdExpr},
                    {updatedExpr},
                    {metaExpr}::text
                FROM public.clinicas;";

            await using var r = await cmd.ExecuteReaderAsync();
            while (await r.ReadAsync())
            {
                if (!Guid.TryParse(r.IsDBNull(0) ? null : r.GetString(0), out var id)) continue;
                var name = (r.IsDBNull(1) ? string.Empty : r.GetString(1)).Trim();
                if (name.Length < 3) continue;
                var desc = r.IsDBNull(2) ? string.Empty : r.GetString(2);
                var rawSpec = int.TryParse(r.IsDBNull(3) ? "8" : r.GetString(3), out var parsedSpec) ? parsedSpec : (int)Specialty.IntegratedClinic;
                var specialty = Enum.IsDefined(typeof(Specialty), rawSpec) ? (Specialty)rawSpec : Specialty.IntegratedClinic;
                var loc = r.IsDBNull(4) ? string.Empty : r.GetString(4);
                var cap = int.TryParse(r.IsDBNull(5) ? "1" : r.GetString(5), out var parsedCap) && parsedCap > 0 ? parsedCap : 1;
                var openTime = NormalizeTimeString(r.IsDBNull(6) ? "08:00" : r.GetString(6), "08:00");
                var closeTime = NormalizeTimeString(r.IsDBNull(7) ? "18:00" : r.GetString(7), "18:00");
                if (TimeSpan.TryParse(openTime, out var ot) && TimeSpan.TryParse(closeTime, out var ct) && ct <= ot)
                {
                    openTime = "08:00";
                    closeTime = "18:00";
                }
                var slot = int.TryParse(r.IsDBNull(8) ? "60" : r.GetString(8), out var parsedSlot) && parsedSlot > 0 ? parsedSlot : 60;
                var rawActive = (r.IsDBNull(9) ? "true" : r.GetString(9)).Trim().ToLowerInvariant();
                var isActive = rawActive is "true" or "t" or "1" or "yes";

                if (!includeInactive && !isActive) continue;

                var createdAt = !r.IsDBNull(10) && r.GetValue(10) is DateTime cdt
                    ? DateTime.SpecifyKind(cdt, DateTimeKind.Utc)
                    : DateTime.UtcNow;
                DateTime? updatedAt = !r.IsDBNull(11) && r.GetValue(11) is DateTime udt
                    ? DateTime.SpecifyKind(udt, DateTimeKind.Utc)
                    : null;
                var metadataJson = r.IsDBNull(12) ? null : r.GetString(12);

                var clinic = Clinic.Restore(
                    id,
                    name,
                    desc,
                    specialty,
                    cap,
                    openTime,
                    closeTime,
                    isActive,
                    loc,
                    slot,
                    createdAt,
                    updatedAt,
                    metadataJson);
                result.Add(clinic);
            }
        }
        finally
        {
            if (shouldClose && conn.State == System.Data.ConnectionState.Open)
            {
                await conn.CloseAsync();
            }
        }

        return result;
    }

    private static string NormalizeTimeString(string? raw, string fallback)
    {
        if (string.IsNullOrWhiteSpace(raw)) return fallback;
        var trimmed = raw.Trim();
        if (TimeSpan.TryParse(trimmed, out var ts))
            return $"{Math.Clamp(ts.Hours, 0, 23):00}:{Math.Clamp(ts.Minutes, 0, 59):00}";
        if (int.TryParse(trimmed, out var h))
            return $"{Math.Clamp(h, 0, 23):00}:00";
        return fallback;
    }

    private static int? GetSequenceNumber(string? name)
    {
        if (string.IsNullOrWhiteSpace(name)) return null;
        var match = NumberedClinicPattern.Match(NormalizeName(name));
        if (!match.Success) return null;
        var token = match.Groups[1].Value;
        if (RomanOrder.TryGetValue(token, out var roman)) return roman;
        return int.TryParse(token, out var numeric) ? numeric : null;
    }

    private static string NormalizeName(string? name)
    {
        if (string.IsNullOrWhiteSpace(name)) return string.Empty;
        var decomposed = name.Trim().Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(decomposed.Length);
        foreach (var ch in decomposed)
        {
            if (CharUnicodeInfo.GetUnicodeCategory(ch) != UnicodeCategory.NonSpacingMark)
            {
                sb.Append(char.ToLowerInvariant(ch));
            }
        }
        return Regex.Replace(sb.ToString(), @"\s+", " ");
    }

    public async Task<Clinic?> GetByIdAsync(Guid id)
    {
        try
        {
            return await _context.Set<Clinic>().FindAsync(id);
        }
        catch (Exception ex) when (IsMissingColumnError(ex))
        {
            Console.WriteLine($">>> AVISO em ClinicRepository.GetByIdAsync (auto-corrigindo schema 42703): {ex.Message}");
            await EnsureClinicColumnsAsync();
            try
            {
                return await _context.Set<Clinic>().FindAsync(id);
            }
            catch
            {
                var all = await ReadClinicsSchemaSafeAsync(includeInactive: true);
                return all.FirstOrDefault(c => c.Id == id);
            }
        }
    }

    public async Task<Clinic?> GetByIdNoTrackingAsync(Guid id)
    {
        try
        {
            return await _context.Set<Clinic>()
                .AsNoTracking()
                .FirstOrDefaultAsync(c => c.Id == id);
        }
        catch (Exception ex) when (IsMissingColumnError(ex))
        {
            Console.WriteLine($">>> AVISO em ClinicRepository.GetByIdNoTrackingAsync (auto-corrigindo schema 42703): {ex.Message}");
            await EnsureClinicColumnsAsync();
            try
            {
                return await _context.Set<Clinic>()
                    .AsNoTracking()
                    .FirstOrDefaultAsync(c => c.Id == id);
            }
            catch
            {
                var all = await ReadClinicsSchemaSafeAsync(includeInactive: true);
                return all.FirstOrDefault(c => c.Id == id);
            }
        }
    }

    public async Task AddAsync(Clinic clinic)
    {
        try
        {
            await _context.Set<Clinic>().AddAsync(clinic);
            await _context.SaveChangesAsync();
        }
        catch (Exception ex) when (IsMissingColumnError(ex))
        {
            await EnsureClinicColumnsAsync();
            await _context.SaveChangesAsync();
        }
        catch
        {
            var entry = _context.Entry(clinic);
            if (entry.State == EntityState.Added)
            {
                entry.State = EntityState.Detached;
            }
            throw;
        }
    }

    public async Task UpdateAsync(Clinic clinic)
    {
        try
        {
            var entry = _context.Entry(clinic);
            if (entry.State == EntityState.Detached)
            {
                entry.State = EntityState.Modified;
            }
            await _context.SaveChangesAsync();
        }
        catch (Exception ex) when (IsMissingColumnError(ex))
        {
            await EnsureClinicColumnsAsync();
            await _context.SaveChangesAsync();
        }
    }

    private async Task EnsureClinicColumnsAsync()
    {
        var statements = new[]
        {
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS descricao text NOT NULL DEFAULT '';",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS especialidade integer NOT NULL DEFAULT 8;",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS localizacao character varying(255) NOT NULL DEFAULT '';",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS capacidade integer NOT NULL DEFAULT 1;",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS horario_abertura character varying(10) NOT NULL DEFAULT '08:00';",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS horario_fechamento character varying(10) NOT NULL DEFAULT '18:00';",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS duracao_slot_minutos integer NOT NULL DEFAULT 60;",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS metadata_json jsonb NULL;",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS ativo boolean NOT NULL DEFAULT true;",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS criado_em timestamp with time zone NOT NULL DEFAULT now();",
            "ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS atualizado_em timestamp with time zone NULL;"
        };

        foreach (var sql in statements)
        {
            try
            {
                await _context.Database.ExecuteSqlRawAsync(sql);
            }
            catch
            {
                // Continua aplicando as demais colunas mesmo se uma já existir ou tiver tipo legado
            }
        }
    }
}
