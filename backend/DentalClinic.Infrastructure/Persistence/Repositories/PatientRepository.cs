using System.Data;
using System.Data.Common;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Storage;
using Microsoft.Extensions.Logging;

namespace DentalClinic.Infrastructure.Persistence.Repositories;

public class PatientRepository : IPatientRepository
{
    private readonly ApplicationDbContext _context;
    private readonly IStorageService? _storageService;
    private readonly ILogger<PatientRepository>? _logger;

    private sealed record ForeignKeyEdge(
        string ChildTable,
        string ChildColumn,
        string ParentTable,
        string ParentColumn);

    public PatientRepository(
        ApplicationDbContext context,
        IStorageService? storageService = null,
        ILogger<PatientRepository>? logger = null)
    {
        _context = context;
        _storageService = storageService;
        _logger = logger;
    }

    public async Task<Patient?> GetByIdAsync(Guid id)
    {
        return await _context.Patients
            .FirstOrDefaultAsync(p => p.Id == id);
    }

    public async Task<Patient?> GetByIdNoTrackingAsync(Guid id)
    {
        return await _context.Patients
            .AsNoTracking()
            .FirstOrDefaultAsync(p => p.Id == id);
    }

    public async Task<Patient?> ReloadByIdAsync(Guid id)
    {
        var tracked = _context.Patients.Local.FirstOrDefault(p => p.Id == id);
        if (tracked != null)
        {
            await _context.Entry(tracked).ReloadAsync();
            return _context.Entry(tracked).State == EntityState.Detached ? null : tracked;
        }
        return await _context.Patients.FirstOrDefaultAsync(p => p.Id == id);
    }

    private static readonly SemaphoreSlim RegistrationOrderLock = new(1, 1);

    public Task<IEnumerable<Patient>> GetAllAsync(int page, int pageSize, string? searchTerm) =>
        GetAllWithCpfScopeAsync(page, pageSize, searchTerm, null);

    public async Task<IEnumerable<Patient>> GetAllWithCpfScopeAsync(
        int page,
        int pageSize,
        string? searchTerm,
        IReadOnlyCollection<Guid>? cpfAllowedPatientIds)
    {
        var safePage = Math.Max(1, page);
        var safePageSize = Math.Clamp(pageSize, 1, 500);
        var query = ApplySearchFilter(_context.Patients.AsNoTracking().Where(p => p.IsActive), searchTerm, cpfAllowedPatientIds);

        return await query
            .OrderByDescending(p => p.CreatedAt) // Mostra os mais recentes primeiro
            .ThenByDescending(p => p.Id)
            .Skip((safePage - 1) * safePageSize)
            .Take(safePageSize)
            .ToListAsync();
    }

    private static IQueryable<Patient> ApplySearchFilter(
        IQueryable<Patient> query,
        string? searchTerm,
        IReadOnlyCollection<Guid>? cpfAllowedPatientIds)
    {
        if (string.IsNullOrWhiteSpace(searchTerm))
            return query;

        var term = searchTerm.Trim().ToLowerInvariant();
        var hasLetters = term.Any(char.IsLetter);
        var digits = hasLetters ? string.Empty : new string(term.Where(char.IsDigit).ToArray());
        var alnum = new string(term.Where(char.IsLetterOrDigit).ToArray());

        if (cpfAllowedPatientIds == null)
        {
            return query.Where(p =>
                p.FullName.ToLower().Contains(term) ||
                (p.SocialName != null && p.SocialName.ToLower().Contains(term)) ||
                (p.ProntuarioCode != null && p.ProntuarioCode.ToLower().Contains(term)) ||
                (alnum.Length > 0 && p.ProntuarioCode != null && p.ProntuarioCode.Replace("-", "").ToLower().Contains(alnum)) ||
                p.CPF.Contains(term) ||
                (digits.Length > 0 && p.CPF.Contains(digits)));
        }

        if (cpfAllowedPatientIds.Count == 0)
        {
            return query.Where(p =>
                p.FullName.ToLower().Contains(term) ||
                (p.SocialName != null && p.SocialName.ToLower().Contains(term)) ||
                (p.ProntuarioCode != null && p.ProntuarioCode.ToLower().Contains(term)) ||
                (alnum.Length > 0 && p.ProntuarioCode != null && p.ProntuarioCode.Replace("-", "").ToLower().Contains(alnum)));
        }

        return query.Where(p =>
            p.FullName.ToLower().Contains(term) ||
            (p.SocialName != null && p.SocialName.ToLower().Contains(term)) ||
            (p.ProntuarioCode != null && p.ProntuarioCode.ToLower().Contains(term)) ||
            (alnum.Length > 0 && p.ProntuarioCode != null && p.ProntuarioCode.Replace("-", "").ToLower().Contains(alnum)) ||
            (cpfAllowedPatientIds.Contains(p.Id) && (p.CPF.Contains(term) || (digits.Length > 0 && p.CPF.Contains(digits)))));
    }

    private async Task<int> AllocateNextRegistrationOrderAsync()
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
                    // nextval é atômico no PostgreSQL entre múltiplas instâncias (MED-01)
                    cmd.CommandText = "SELECT nextval('public.pacientes_ordem_cadastro_seq')";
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

        var fallbackMax = await _context.Patients
            .Select(p => (int?)p.RegistrationOrder)
            .MaxAsync() ?? 0;
        return fallbackMax + 1;
    }

    public async Task AddAsync(Patient patient)
    {
        // Se o Id vier vazio do Flutter (improvável), gera um novo
        if (patient.Id == Guid.Empty)
        {
            patient.Id = Guid.NewGuid();
        }

        await RegistrationOrderLock.WaitAsync();
        try
        {
            if (!DentalClinic.Core.Common.ProntuarioCodeGenerator.IsValid(patient.ProntuarioCode) ||
                await ExistsProntuarioCodeAsync(DentalClinic.Core.Common.ProntuarioCodeGenerator.Normalize(patient.ProntuarioCode!), patient.Id))
            {
                string candidate;
                var attempts = 0;
                do
                {
                    candidate = attempts < 8
                        ? DentalClinic.Core.Common.ProntuarioCodeGenerator.GenerateRandom()
                        : DentalClinic.Core.Common.ProntuarioCodeGenerator.GenerateDeterministic(patient.Id, attempts);
                    attempts++;
                } while (await ExistsProntuarioCodeAsync(candidate, patient.Id) && attempts < 32);

                patient.ProntuarioCode = candidate;
            }
            else
            {
                patient.ProntuarioCode = DentalClinic.Core.Common.ProntuarioCodeGenerator.Normalize(patient.ProntuarioCode!);
            }

            for (var attempt = 0; attempt < 3; attempt++)
            {
                if (patient.RegistrationOrder <= 0 || attempt > 0)
                {
                    patient.RegistrationOrder = await AllocateNextRegistrationOrderAsync();
                }

                if (_context.Entry(patient).State == EntityState.Detached)
                {
                    await _context.Patients.AddAsync(patient);
                }

                try
                {
                    await _context.SaveChangesAsync();
                    return;
                }
                catch (DbUpdateException ex) when (
                    attempt < 2 &&
                    (ex.InnerException?.Message.Contains("ordem_cadastro", StringComparison.OrdinalIgnoreCase) ?? false))
                {
                    _context.Entry(patient).State = EntityState.Detached;
                }
            }
        }
        finally
        {
            RegistrationOrderLock.Release();
        }
    }

    public async Task UpdateAsync(Patient patient)
    {
        var entry = _context.Entry(patient);
        if (entry.State == EntityState.Detached)
        {
            _context.Patients.Update(patient);
        }
        await _context.SaveChangesAsync();
    }

    private async Task<List<string>> CollectPatientFileUrlsAsync(Guid patientId)
    {
        var urls = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        try
        {
            var anexoUrls = await _context.Anexos
                .AsNoTracking()
                .Where(a => a.PacienteId == patientId && a.Url != null && a.Url != "")
                .Select(a => a.Url)
                .ToListAsync();
            foreach (var u in anexoUrls)
            {
                if (!string.IsNullOrWhiteSpace(u)) urls.Add(u);
            }
        }
        catch (Exception ex)
        {
            _logger?.LogWarning(ex, "Aviso ao coletar URLs de anexos do paciente {PatientId} antes da exclusão.", patientId);
        }

        try
        {
            var attachmentUrls = await _context.Attachments
                .AsNoTracking()
                .Where(a => a.PatientId == patientId && a.Url != null && a.Url != "")
                .Select(a => a.Url)
                .ToListAsync();
            foreach (var u in attachmentUrls)
            {
                if (!string.IsNullOrWhiteSpace(u)) urls.Add(u);
            }
        }
        catch (Exception ex)
        {
            _logger?.LogWarning(ex, "Aviso ao coletar URLs de attachments legados do paciente {PatientId} antes da exclusão.", patientId);
        }

        return urls.ToList();
    }

    private async Task DeletePhysicalFilesAsync(Guid patientId, IEnumerable<string> fileUrls)
    {
        if (_storageService == null) return;
        foreach (var url in fileUrls)
        {
            if (string.IsNullOrWhiteSpace(url)) continue;
            try
            {
                await _storageService.DeleteFileAsync(url);
            }
            catch (Exception ex)
            {
                _logger?.LogWarning(ex, "Falha ao remover arquivo físico {Url} após exclusão do paciente {PatientId}.", url, patientId);
            }
        }
    }

    public async Task DeleteAsync(Guid id)
    {
        var fileUrls = await CollectPatientFileUrlsAsync(id);

        if (!_context.Database.IsRelational())
        {
            await DeleteViaEfCoreAsync(id);
            await DeletePhysicalFilesAsync(id, fileUrls);
            return;
        }

        var strategy = _context.Database.CreateExecutionStrategy();
        await strategy.ExecuteAsync(async () =>
        {
            await using var transaction = await _context.Database.BeginTransactionAsync();
            var connection = _context.Database.GetDbConnection();
            if (connection.State != ConnectionState.Open)
            {
                await connection.OpenAsync();
            }
            var dbTransaction = transaction.GetDbTransaction();

            var edges = await LoadForeignKeyEdgesAsync(connection, dbTransaction);
            var directPatientColumns = await LoadDirectPatientColumnsAsync(connection, dbTransaction);

            foreach (var (tableName, columnName) in directPatientColumns)
            {
                var alreadyTracked = edges.Any(e =>
                    e.ChildTable == tableName &&
                    e.ChildColumn == columnName &&
                    e.ParentTable == "pacientes");

                if (!alreadyTracked)
                {
                    edges.Add(new ForeignKeyEdge(tableName, columnName, "pacientes", "id"));
                }
            }

            // Garante remoção de TreatmentItems mesmo em bancos criados pelo bootstrap sem FK explícita para TreatmentPlans
            var hasTreatmentItemsEdge = edges.Any(e =>
                e.ChildTable == "TreatmentItems" &&
                e.ChildColumn == "TreatmentPlanId" &&
                e.ParentTable == "TreatmentPlans");
            if (!hasTreatmentItemsEdge &&
                await TableColumnExistsAsync(connection, dbTransaction, "TreatmentItems", "TreatmentPlanId") &&
                await TableColumnExistsAsync(connection, dbTransaction, "TreatmentPlans", "Id"))
            {
                edges.Add(new ForeignKeyEdge("TreatmentItems", "TreatmentPlanId", "TreatmentPlans", "Id"));
            }

            var edgesByParent = edges
                .GroupBy(e => e.ParentTable)
                .ToDictionary(g => g.Key, g => g.ToList());

            await DeleteRowsMatchingColumnAsync(
                connection,
                dbTransaction,
                tableName: "pacientes",
                filterColumn: "id",
                filterValues: new List<object> { id },
                edgesByParent: edgesByParent,
                activePath: new HashSet<string>(),
                depth: 0);

            await transaction.CommitAsync();
            _context.ChangeTracker.Clear();
        });

        await DeletePhysicalFilesAsync(id, fileUrls);
    }

    private async Task DeleteViaEfCoreAsync(Guid id)
    {
        var patient = await _context.Patients.FirstOrDefaultAsync(p => p.Id == id);
        if (patient == null) return;

        var appointments = await _context.Appointments.Where(a => a.PatientId == id).ToListAsync();
        if (appointments.Count > 0) _context.Appointments.RemoveRange(appointments);

        var waitList = await _context.WaitListEntries.Where(w => w.PatientId == id).ToListAsync();
        if (waitList.Count > 0) _context.WaitListEntries.RemoveRange(waitList);

        var changeLogs = await _context.PatientChangeLogs.Where(l => l.PatientId == id).ToListAsync();
        if (changeLogs.Count > 0) _context.PatientChangeLogs.RemoveRange(changeLogs);

        var anamneses = await _context.Anamneses.Where(a => a.PatientId == id).ToListAsync();
        if (anamneses.Count > 0) _context.Anamneses.RemoveRange(anamneses);

        var anexos = await _context.Anexos.Where(a => a.PacienteId == id).ToListAsync();
        if (anexos.Count > 0) _context.Anexos.RemoveRange(anexos);

        var attachments = await _context.Attachments.Where(a => a.PatientId == id).ToListAsync();
        if (attachments.Count > 0) _context.Attachments.RemoveRange(attachments);

        var evolutions = await _context.Evolutions.Where(e => e.PatientId == id).ToListAsync();
        if (evolutions.Count > 0) _context.Evolutions.RemoveRange(evolutions);

        var certificates = await _context.Certificates.Where(c => c.PatientId == id).ToListAsync();
        if (certificates.Count > 0) _context.Certificates.RemoveRange(certificates);

        var odontograms = await _context.Odontograms.Where(o => o.PatientId == id).ToListAsync();
        if (odontograms.Count > 0) _context.Odontograms.RemoveRange(odontograms);

        var prescriptions = await _context.Prescriptions.Where(p => p.PatientId == id).ToListAsync();
        if (prescriptions.Count > 0) _context.Prescriptions.RemoveRange(prescriptions);

        var records = await _context.MedicalRecords.Where(r => r.PatientId == id).ToListAsync();
        if (records.Count > 0) _context.MedicalRecords.RemoveRange(records);

        var plans = await _context.TreatmentPlans.Include(p => p.Items).Where(p => p.PatientId == id).ToListAsync();
        if (plans.Count > 0)
        {
            var planItems = plans.SelectMany(p => p.Items).ToList();
            if (planItems.Count > 0) _context.TreatmentItems.RemoveRange(planItems);
            _context.TreatmentPlans.RemoveRange(plans);
        }

        var sheets = await _context.ClinicalSheets.Where(s => s.PatientId == id).ToListAsync();
        if (sheets.Count > 0) _context.ClinicalSheets.RemoveRange(sheets);

        _context.Patients.Remove(patient);
        await _context.SaveChangesAsync();
    }

    private static async Task<List<ForeignKeyEdge>> LoadForeignKeyEdgesAsync(
        DbConnection connection,
        DbTransaction transaction)
    {
        var edges = new List<ForeignKeyEdge>();
        await using var cmd = connection.CreateCommand();
        cmd.Transaction = transaction;
        cmd.CommandText = @"
            SELECT
                child_cls.relname AS child_table,
                child_att.attname AS child_column,
                parent_cls.relname AS parent_table,
                parent_att.attname AS parent_column
            FROM pg_constraint con
            JOIN pg_class child_cls ON child_cls.oid = con.conrelid
            JOIN pg_namespace child_ns ON child_ns.oid = child_cls.relnamespace
            JOIN pg_class parent_cls ON parent_cls.oid = con.confrelid
            JOIN pg_namespace parent_ns ON parent_ns.oid = parent_cls.relnamespace
            JOIN pg_attribute child_att ON child_att.attrelid = con.conrelid AND child_att.attnum = con.conkey[1]
            JOIN pg_attribute parent_att ON parent_att.attrelid = con.confrelid AND parent_att.attnum = con.confkey[1]
            WHERE con.contype = 'f'
              AND array_length(con.conkey, 1) = 1
              AND child_ns.nspname = 'public'
              AND parent_ns.nspname = 'public';";

        await using var reader = await cmd.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            edges.Add(new ForeignKeyEdge(
                reader.GetString(0),
                reader.GetString(1),
                reader.GetString(2),
                reader.GetString(3)));
        }

        return edges;
    }

    private static async Task<List<(string TableName, string ColumnName)>> LoadDirectPatientColumnsAsync(
        DbConnection connection,
        DbTransaction transaction)
    {
        var result = new List<(string, string)>();
        await using var cmd = connection.CreateCommand();
        cmd.Transaction = transaction;
        cmd.CommandText = @"
            SELECT table_name, column_name
            FROM information_schema.columns
            WHERE table_schema = 'public'
              AND table_name <> 'pacientes'
              AND data_type = 'uuid'
              AND (
                    lower(column_name) IN ('paciente_id', 'pacienteid', 'patient_id', 'patientid')
                    OR (table_name = 'evolucoes' AND lower(column_name) = 'prontuario_id')
                  );";

        await using var reader = await cmd.ExecuteReaderAsync();
        while (await reader.ReadAsync())
        {
            result.Add((reader.GetString(0), reader.GetString(1)));
        }

        return result;
    }

    private static async Task<bool> TableColumnExistsAsync(
        DbConnection connection,
        DbTransaction transaction,
        string tableName,
        string columnName)
    {
        await using var cmd = connection.CreateCommand();
        cmd.Transaction = transaction;
        var pTable = cmd.CreateParameter();
        pTable.ParameterName = "@table";
        pTable.Value = tableName;
        cmd.Parameters.Add(pTable);
        var pCol = cmd.CreateParameter();
        pCol.ParameterName = "@col";
        pCol.Value = columnName;
        cmd.Parameters.Add(pCol);
        cmd.CommandText = @"
            SELECT EXISTS (
                SELECT 1
                FROM information_schema.columns
                WHERE table_schema = 'public'
                  AND table_name = @table
                  AND column_name = @col
            );";
        var result = await cmd.ExecuteScalarAsync();
        return result is bool exists && exists;
    }

    private static async Task DeleteRowsMatchingColumnAsync(
        DbConnection connection,
        DbTransaction transaction,
        string tableName,
        string filterColumn,
        List<object> filterValues,
        Dictionary<string, List<ForeignKeyEdge>> edgesByParent,
        HashSet<string> activePath,
        int depth)
    {
        if (filterValues.Count == 0 || depth > 8)
        {
            return;
        }

        var pathKey = $"{tableName}.{filterColumn}";
        if (!activePath.Add(pathKey))
        {
            return;
        }

        try
        {
            var distinctValues = filterValues.Distinct().ToList();

            if (edgesByParent.TryGetValue(tableName, out var childEdges))
            {
                foreach (var parentColumnGroup in childEdges.GroupBy(e => e.ParentColumn))
                {
                    var parentValues = await SelectDistinctColumnValuesAsync(
                        connection,
                        transaction,
                        tableName,
                        parentColumnGroup.Key,
                        filterColumn,
                        distinctValues);

                    if (parentValues.Count == 0)
                    {
                        continue;
                    }

                    foreach (var edge in parentColumnGroup)
                    {
                        await DeleteRowsMatchingColumnAsync(
                            connection,
                            transaction,
                            edge.ChildTable,
                            edge.ChildColumn,
                            parentValues,
                            edgesByParent,
                            activePath,
                            depth + 1);
                    }
                }
            }

            const int chunkSize = 500;
            for (var offset = 0; offset < distinctValues.Count; offset += chunkSize)
            {
                var chunk = distinctValues.Skip(offset).Take(chunkSize).ToList();
                await using var deleteCmd = connection.CreateCommand();
                deleteCmd.Transaction = transaction;

                var paramNames = new List<string>(chunk.Count);
                for (var i = 0; i < chunk.Count; i++)
                {
                    var paramName = $"@p{i}";
                    paramNames.Add(paramName);
                    var param = deleteCmd.CreateParameter();
                    param.ParameterName = paramName;
                    param.Value = chunk[i];
                    deleteCmd.Parameters.Add(param);
                }

                deleteCmd.CommandText =
                    $"DELETE FROM \"public\".{QuoteIdentifier(tableName)} " +
                    $"WHERE {QuoteIdentifier(filterColumn)} IN ({string.Join(", ", paramNames)});";

                await deleteCmd.ExecuteNonQueryAsync();
            }
        }
        finally
        {
            activePath.Remove(pathKey);
        }
    }

    private static async Task<List<object>> SelectDistinctColumnValuesAsync(
        DbConnection connection,
        DbTransaction transaction,
        string tableName,
        string selectColumn,
        string filterColumn,
        List<object> filterValues)
    {
        var results = new List<object>();
        const int chunkSize = 500;

        for (var offset = 0; offset < filterValues.Count; offset += chunkSize)
        {
            var chunk = filterValues.Skip(offset).Take(chunkSize).ToList();
            await using var cmd = connection.CreateCommand();
            cmd.Transaction = transaction;

            var paramNames = new List<string>(chunk.Count);
            for (var i = 0; i < chunk.Count; i++)
            {
                var paramName = $"@p{i}";
                paramNames.Add(paramName);
                var param = cmd.CreateParameter();
                param.ParameterName = paramName;
                param.Value = chunk[i];
                cmd.Parameters.Add(param);
            }

            cmd.CommandText =
                $"SELECT DISTINCT {QuoteIdentifier(selectColumn)} " +
                $"FROM \"public\".{QuoteIdentifier(tableName)} " +
                $"WHERE {QuoteIdentifier(filterColumn)} IN ({string.Join(", ", paramNames)}) " +
                $"AND {QuoteIdentifier(selectColumn)} IS NOT NULL;";

            await using var reader = await cmd.ExecuteReaderAsync();
            while (await reader.ReadAsync())
            {
                var value = reader.GetValue(0);
                if (value != null && value != DBNull.Value)
                {
                    results.Add(value);
                }
            }
        }

        return results.Distinct().ToList();
    }

    private static string QuoteIdentifier(string identifier) =>
        "\"" + identifier.Replace("\"", "\"\"") + "\"";

    public Task<int> CountAsync(string? searchTerm) =>
        CountWithCpfScopeAsync(searchTerm, null);

    public async Task<int> CountWithCpfScopeAsync(string? searchTerm, IReadOnlyCollection<Guid>? cpfAllowedPatientIds)
    {
        var query = ApplySearchFilter(_context.Patients.AsNoTracking().Where(p => p.IsActive), searchTerm, cpfAllowedPatientIds);
        return await query.CountAsync();
    }

    public async Task<bool> ExistsProntuarioCodeAsync(string code, Guid? excludePatientId = null)
    {
        if (string.IsNullOrWhiteSpace(code)) return false;
        var normalized = code.Trim().ToUpperInvariant();
        var query = _context.Patients.AsNoTracking()
            .Where(p => p.ProntuarioCode != null && p.ProntuarioCode.ToUpper() == normalized);
        if (excludePatientId.HasValue && excludePatientId.Value != Guid.Empty)
        {
            query = query.Where(p => p.Id != excludePatientId.Value);
        }
        return await query.AnyAsync();
    }

    public async Task<IEnumerable<Patient>> GetAllOrderedByRegistrationAsync()
    {
        return await _context.Patients
            .AsNoTracking()
            .Where(p => p.IsActive)
            .OrderBy(p => p.RegistrationOrder > 0 ? 0 : 1)
            .ThenBy(p => p.RegistrationOrder)
            .ThenBy(p => p.CreatedAt)
            .ThenBy(p => p.Id)
            .ToListAsync();
    }

    public async Task AnonymizeAsync(Guid id)
    {
        var patient = await GetByIdAsync(id);
        if (patient != null)
        {
            patient.FullName = "PACIENTE ANONIMIZADO (LGPD)";
            patient.SocialName = null;
            patient.SusNumber = null;
            patient.ProntuarioCode = null;
            // Mantém unicidade no índice UNIQUE de CPF (máx 14 chars) sem expor dados reais
            patient.CPF = "A" + patient.Id.ToString("N")[..13];
            patient.BirthDate = new DateTime(1900, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            patient.Gender = null;
            patient.Email = null;
            patient.Phone = null;
            patient.Address = null;
            patient.LgpdConsent = false;
            patient.IsActive = false;
            patient.LastModifiedAt = DateTime.UtcNow;

            // Expurga histórico de alterações cadastrais contendo PII anterior (MED-05)
            var changeLogs = await _context.PatientChangeLogs
                .Where(l => l.PatientId == id)
                .ToListAsync();
            if (changeLogs.Count > 0)
            {
                _context.PatientChangeLogs.RemoveRange(changeLogs);
            }

            // Cancela agendamentos ativos/futuros para não bloquear cadeiras nem conceder acesso clínico após anonimização
            var activeAppointments = await _context.Appointments
                .Where(a => a.PatientId == id &&
                            (a.Status == AppointmentStatus.Scheduled ||
                             a.Status == AppointmentStatus.Confirmed ||
                             a.Status == AppointmentStatus.Arrived ||
                             a.Status == AppointmentStatus.InProgress))
                .ToListAsync();
            foreach (var appt in activeAppointments)
            {
                appt.UpdateStatus(AppointmentStatus.Cancelled);
            }

            // Encerra entradas pendentes na fila de espera do paciente anonimizado
            var activeWaitList = await _context.WaitListEntries
                .Where(w => w.PatientId == id && !w.IsResolved)
                .ToListAsync();
            foreach (var entry in activeWaitList)
            {
                entry.Resolve();
            }

            await UpdateAsync(patient);
        }
    }

    private static DateTime NormalizeUtc(DateTime value) =>
        value.Kind == DateTimeKind.Utc
            ? value
            : value.Kind == DateTimeKind.Local
                ? value.ToUniversalTime()
                : DateTime.SpecifyKind(value, DateTimeKind.Utc);

    public async Task<IEnumerable<Patient>> GetModifiedSinceAsync(DateTime since, int page = 1, int pageSize = 50)
    {
        var sinceUtc = NormalizeUtc(since);
        var safePage = Math.Max(1, page);
        var safePageSize = Math.Clamp(pageSize, 1, 200);
        return await _context.Patients
            .AsNoTracking()
            .Where(p => p.LastModifiedAt > sinceUtc)
            .OrderByDescending(p => p.LastModifiedAt)
            .ThenByDescending(p => p.Id)
            .Skip((safePage - 1) * safePageSize)
            .Take(safePageSize)
            .ToListAsync();
    }

    public async Task<int> CountModifiedSinceAsync(DateTime since)
    {
        var sinceUtc = NormalizeUtc(since);
        return await _context.Patients
            .AsNoTracking()
            .Where(p => p.LastModifiedAt > sinceUtc)
            .CountAsync();
    }
}
