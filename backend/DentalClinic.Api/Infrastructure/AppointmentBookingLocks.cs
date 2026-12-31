using System.Data;
using System.Security.Cryptography;
using Npgsql;

namespace DentalClinic.Api.Infrastructure;

/// <summary>
/// Abstração injetável para travas determinísticas de agendamento e paciente.
/// Permite instâncias independentes (ex.: testes multi-instância) com semáforos isolados
/// compartilhando o mesmo PostgreSQL via <c>pg_advisory_lock</c>.
/// </summary>
public interface IAppointmentBookingLockProvider
{
    Task<IDisposable> AcquirePatientLockAsync(Guid patientId, CancellationToken cancellationToken = default);
    Task<IDisposable> AcquireDateLocksAsync(DateTime startTimeUtc, DateTime endTimeUtc, CancellationToken cancellationToken = default);
    Task<IDisposable> AcquireDateLocksAsync(IEnumerable<(DateTime StartUtc, DateTime EndUtc)> ranges, CancellationToken cancellationToken = default);
    Task<IDisposable> AcquirePatientAndDateLocksAsync(Guid patientId, DateTime startTimeUtc, DateTime endTimeUtc, CancellationToken cancellationToken = default);
    Task<IDisposable> AcquirePatientAndDateLocksAsync(Guid patientId, IEnumerable<(DateTime StartUtc, DateTime EndUtc)> ranges, CancellationToken cancellationToken = default);
}

/// <summary>
/// Implementação híbrida (SemaphoreSlim intra-processo + pg_advisory_lock distribuído no PostgreSQL)
/// com ordem global anti-deadlock (paciente SEMPRE antes de datas em ordem cronológica crescente)
/// e aquisição combinada em conexão única para evitar esgotamento do pool sob alta concorrência.
/// </summary>
public sealed class PostgreSqlAppointmentBookingLockProvider : IAppointmentBookingLockProvider
{
    private const int PatientLockStripeCount = 64;
    private const int BookingLockStripeCount = 64;
    private const int AdvisoryLockTimeoutSeconds = 30;

    private readonly SemaphoreSlim[] _patientLocks =
        Enumerable.Range(0, PatientLockStripeCount).Select(_ => new SemaphoreSlim(1, 1)).ToArray();

    private readonly SemaphoreSlim[] _dateLocks =
        Enumerable.Range(0, BookingLockStripeCount).Select(_ => new SemaphoreSlim(1, 1)).ToArray();

    private volatile NpgsqlDataSource? _dataSource;
    private volatile ILogger? _logger;

    public PostgreSqlAppointmentBookingLockProvider(NpgsqlDataSource? dataSource = null, ILogger? logger = null)
    {
        _dataSource = dataSource;
        _logger = logger;
    }

    public void ConfigurePostgreSqlDataSource(NpgsqlDataSource? dataSource, ILogger? logger = null)
    {
        _dataSource = dataSource;
        _logger = logger;
    }

    public Task<IDisposable> AcquirePatientLockAsync(Guid patientId, CancellationToken cancellationToken = default)
    {
        var advisoryKey = AppointmentBookingLocks.ComputePatientAdvisoryKey(patientId);
        var stripe = (int)((ulong)advisoryKey % (ulong)PatientLockStripeCount);
        return AcquireCoreAsync(
            patientStripe: stripe,
            dateStripes: Array.Empty<int>(),
            advisoryKeys: new[] { advisoryKey },
            cancellationToken);
    }

    public Task<IDisposable> AcquireDateLocksAsync(
        DateTime startTimeUtc,
        DateTime endTimeUtc,
        CancellationToken cancellationToken = default) =>
        AcquireDateLocksAsync(new[] { (startTimeUtc, endTimeUtc) }, cancellationToken);

    public Task<IDisposable> AcquireDateLocksAsync(
        IEnumerable<(DateTime StartUtc, DateTime EndUtc)> ranges,
        CancellationToken cancellationToken = default)
    {
        var sortedDates = AppointmentBookingLocks.ExpandSortedLockDates(ranges);
        var stripeIndices = new SortedSet<int>();
        var advisoryKeys = new List<long>(sortedDates.Count);
        foreach (var d in sortedDates)
        {
            var key = AppointmentBookingLocks.ComputeDateAdvisoryKey(d);
            advisoryKeys.Add(key);
            stripeIndices.Add((int)((ulong)key % (ulong)BookingLockStripeCount));
        }
        advisoryKeys.Sort();

        return AcquireCoreAsync(
            patientStripe: null,
            dateStripes: stripeIndices,
            advisoryKeys: advisoryKeys,
            cancellationToken);
    }

    public Task<IDisposable> AcquirePatientAndDateLocksAsync(
        Guid patientId,
        DateTime startTimeUtc,
        DateTime endTimeUtc,
        CancellationToken cancellationToken = default) =>
        AcquirePatientAndDateLocksAsync(patientId, new[] { (startTimeUtc, endTimeUtc) }, cancellationToken);

    public Task<IDisposable> AcquirePatientAndDateLocksAsync(
        Guid patientId,
        IEnumerable<(DateTime StartUtc, DateTime EndUtc)> ranges,
        CancellationToken cancellationToken = default)
    {
        var patientKey = AppointmentBookingLocks.ComputePatientAdvisoryKey(patientId);
        var patientStripe = (int)((ulong)patientKey % (ulong)PatientLockStripeCount);

        var sortedDates = AppointmentBookingLocks.ExpandSortedLockDates(ranges);
        var dateStripes = new SortedSet<int>();
        var dateKeys = new List<long>(sortedDates.Count);
        foreach (var d in sortedDates)
        {
            var key = AppointmentBookingLocks.ComputeDateAdvisoryKey(d);
            dateKeys.Add(key);
            dateStripes.Add((int)((ulong)key % (ulong)BookingLockStripeCount));
        }
        dateKeys.Sort();

        // Ordem global anti-deadlock garantida em conexão única: chave de paciente (< 2^62) SEMPRE antes das chaves de data (>= 2^62)
        var combinedKeys = new List<long>(1 + dateKeys.Count) { patientKey };
        combinedKeys.AddRange(dateKeys);

        return AcquireCoreAsync(
            patientStripe: patientStripe,
            dateStripes: dateStripes,
            advisoryKeys: combinedKeys,
            cancellationToken);
    }

    private async Task<IDisposable> AcquireCoreAsync(
        int? patientStripe,
        IEnumerable<int> dateStripes,
        IReadOnlyList<long> advisoryKeys,
        CancellationToken cancellationToken)
    {
        var acquiredSemaphores = new List<SemaphoreSlim>(1 + advisoryKeys.Count);
        try
        {
            if (patientStripe.HasValue)
            {
                var gate = _patientLocks[patientStripe.Value];
                await gate.WaitAsync(cancellationToken);
                acquiredSemaphores.Add(gate);
            }

            foreach (var index in dateStripes)
            {
                var gate = _dateLocks[index];
                await gate.WaitAsync(cancellationToken);
                acquiredSemaphores.Add(gate);
            }

            var pgConn = await TryAcquirePostgreSqlAdvisoryLocksAsync(advisoryKeys, cancellationToken);
            return new HybridLockReleaser(acquiredSemaphores, pgConn, advisoryKeys, _logger);
        }
        catch
        {
            for (var i = acquiredSemaphores.Count - 1; i >= 0; i--)
            {
                acquiredSemaphores[i].Release();
            }
            throw;
        }
    }

    private async Task<NpgsqlConnection?> TryAcquirePostgreSqlAdvisoryLocksAsync(
        IReadOnlyList<long> sortedKeys,
        CancellationToken cancellationToken)
    {
        var ds = _dataSource;
        if (ds == null || sortedKeys.Count == 0)
            return null;

        NpgsqlConnection? conn = null;
        var acquiredAny = false;
        try
        {
            conn = await ds.OpenConnectionAsync(cancellationToken);
            foreach (var key in sortedKeys)
            {
                await using var cmd = conn.CreateCommand();
                cmd.CommandText = "SELECT pg_advisory_lock(@k);";
                cmd.Parameters.AddWithValue("k", key);
                cmd.CommandTimeout = AdvisoryLockTimeoutSeconds;
                await cmd.ExecuteNonQueryAsync(cancellationToken);
                acquiredAny = true;
            }
            return conn;
        }
        catch (Exception ex)
        {
            if (conn != null)
            {
                if (acquiredAny && conn.State == ConnectionState.Open)
                {
                    try
                    {
                        await using var unlockCmd = conn.CreateCommand();
                        unlockCmd.CommandText = "SELECT pg_advisory_unlock_all();";
                        unlockCmd.CommandTimeout = 3;
                        await unlockCmd.ExecuteNonQueryAsync(CancellationToken.None);
                    }
                    catch
                    {
                        try { NpgsqlConnection.ClearPool(conn); } catch { }
                    }
                }
                try { await conn.DisposeAsync(); } catch { }
            }
            _logger?.LogError(ex, "Falha ao adquirir pg_advisory_lock distribuído para {Count} chave(s).", sortedKeys.Count);
            throw;
        }
    }

    private sealed class HybridLockReleaser : IDisposable, IAsyncDisposable
    {
        private readonly List<SemaphoreSlim> _semaphores;
        private readonly NpgsqlConnection? _pgConnection;
        private readonly IReadOnlyList<long> _advisoryKeys;
        private readonly ILogger? _logger;
        private int _disposed;

        public HybridLockReleaser(
            List<SemaphoreSlim> semaphores,
            NpgsqlConnection? pgConnection,
            IReadOnlyList<long> advisoryKeys,
            ILogger? logger)
        {
            _semaphores = semaphores;
            _pgConnection = pgConnection;
            _advisoryKeys = advisoryKeys;
            _logger = logger;
        }

        public void Dispose()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
            try
            {
                if (_pgConnection != null)
                {
                    try
                    {
                        if (_pgConnection.State == ConnectionState.Open && _advisoryKeys.Count > 0)
                        {
                            using var cmd = _pgConnection.CreateCommand();
                            cmd.CommandText = "SELECT pg_advisory_unlock_all();";
                            cmd.CommandTimeout = 5;
                            cmd.ExecuteNonQuery();
                        }
                    }
                    catch (Exception ex)
                    {
                        _logger?.LogWarning(ex, "Falha ao liberar pg_advisory_lock; invalidando pool da conexão para evitar retenção de lock.");
                        try { NpgsqlConnection.ClearPool(_pgConnection); } catch { }
                    }
                    finally
                    {
                        _pgConnection.Dispose();
                    }
                }
            }
            finally
            {
                for (var i = _semaphores.Count - 1; i >= 0; i--)
                {
                    _semaphores[i].Release();
                }
            }
        }

        public async ValueTask DisposeAsync()
        {
            if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
            try
            {
                if (_pgConnection != null)
                {
                    try
                    {
                        if (_pgConnection.State == ConnectionState.Open && _advisoryKeys.Count > 0)
                        {
                            await using var cmd = _pgConnection.CreateCommand();
                            cmd.CommandText = "SELECT pg_advisory_unlock_all();";
                            cmd.CommandTimeout = 5;
                            await cmd.ExecuteNonQueryAsync(CancellationToken.None);
                        }
                    }
                    catch (Exception ex)
                    {
                        _logger?.LogWarning(ex, "Falha ao liberar pg_advisory_lock assincronamente; invalidando pool da conexão.");
                        try { NpgsqlConnection.ClearPool(_pgConnection); } catch { }
                    }
                    finally
                    {
                        await _pgConnection.DisposeAsync();
                    }
                }
            }
            finally
            {
                for (var i = _semaphores.Count - 1; i >= 0; i--)
                {
                    _semaphores[i].Release();
                }
            }
        }
    }
}

/// <summary>
/// Travas determinísticas por paciente e por data de agendamento compartilhadas entre
/// <c>AppointmentsController</c>, <c>PatientsController</c>, <c>WaitListController</c> e <c>TreatmentPlansController</c>.
///
/// Proteção híbrida multi-instância (2.1):
/// 1) Trava intra-processo via <see cref="SemaphoreSlim"/> (fast-path local e compatibilidade com testes InMemory).
/// 2) Quando o PostgreSQL está configurado (<see cref="ConfigurePostgreSqlDataSource"/>), adquire também
///    <c>pg_advisory_lock</c> distribuído em conexão dedicada única do pool com chaves 64-bit determinísticas
///    (independentes de <c>GetHashCode()</c> por processo), serializando reservas conflitantes entre múltiplas réplicas da API.
///
/// Regra global anti-deadlock: adquirir SEMPRE o lock de paciente ANTES dos locks de data,
/// e múltiplos locks de data SEMPRE em ordem cronológica estritamente crescente.
/// </summary>
public static class AppointmentBookingLocks
{
    private const int MaxDaysPerRangeLock = 14;

    public static PostgreSqlAppointmentBookingLockProvider DefaultProvider { get; } = new();

    /// <summary>
    /// Configura o <see cref="NpgsqlDataSource"/> usado para locks distribuídos (<c>pg_advisory_lock</c>)
    /// no PostgreSQL em ambientes com uma ou múltiplas réplicas.
    /// </summary>
    public static void ConfigurePostgreSqlDataSource(NpgsqlDataSource? dataSource, ILogger? logger = null) =>
        DefaultProvider.ConfigurePostgreSqlDataSource(dataSource, logger);

    /// <summary>
    /// Calcula uma chave 64-bit determinística entre processos/réplicas para lock de paciente no PostgreSQL.
    /// Usa SHA-256 nos 16 bytes do GUID com prefixo de namespace fixo ('PAT1'), evitando a randomização
    /// de <c>GetHashCode()</c> do .NET.
    /// </summary>
    public static long ComputePatientAdvisoryKey(Guid patientId)
    {
        Span<byte> input = stackalloc byte[20];
        input[0] = (byte)'P';
        input[1] = (byte)'A';
        input[2] = (byte)'T';
        input[3] = (byte)'1';
        patientId.TryWriteBytes(input[4..]);
        Span<byte> hash = stackalloc byte[32];
        SHA256.HashData(input, hash);
        // Garante bit de sinal positivo no namespace de paciente (faixa 0x0000_0000_0000_0001 .. 0x3FFF_FFFF_FFFF_FFFF)
        var raw = BitConverter.ToInt64(hash[..8]) & 0x3FFF_FFFF_FFFF_FFFFL;
        return raw == 0 ? 1L : raw;
    }

    /// <summary>
    /// Calcula uma chave 64-bit determinística e estritamente crescente por data civil UTC para lock de agenda.
    /// Namespace disjunto do lock de paciente (bit 62 ligado: faixa 0x4000_0000_0000_0000 ..).
    /// </summary>
    public static long ComputeDateAdvisoryKey(DateOnly dateUtc)
    {
        long yyyymmdd = (long)dateUtc.Year * 10000L + dateUtc.Month * 100L + dateUtc.Day;
        return 0x4000_0000_0000_0000L | yyyymmdd;
    }

    private static DateTime NormalizeUtc(DateTime value) =>
        value.Kind == DateTimeKind.Utc
            ? value
            : value.Kind == DateTimeKind.Local
                ? value.ToUniversalTime()
                : DateTime.SpecifyKind(value, DateTimeKind.Utc);

    /// <summary>
    /// Expande os intervalos UTC em chaves ordenadas crescentemente (anti-deadlock).
    /// </summary>
    public static IReadOnlyList<DateOnly> ExpandSortedLockDates(IEnumerable<(DateTime StartUtc, DateTime EndUtc)> ranges)
    {
        var dates = new SortedSet<DateOnly>();
        foreach (var (rawStart, rawEnd) in ranges)
        {
            var startTimeUtc = NormalizeUtc(rawStart);
            var endTimeUtc = NormalizeUtc(rawEnd);

            var startDate = DateOnly.FromDateTime(startTimeUtc.Date);
            var endDate = endTimeUtc > startTimeUtc
                ? DateOnly.FromDateTime(endTimeUtc.AddTicks(-1).Date)
                : startDate;

            dates.Add(startDate);
            dates.Add(endDate);

            var cursor = startDate.AddDays(1);
            var steps = 0;
            while (cursor < endDate && steps < MaxDaysPerRangeLock)
            {
                dates.Add(cursor);
                cursor = cursor.AddDays(1);
                steps++;
            }
        }
        return dates.ToList();
    }

    public static Task<IDisposable> AcquirePatientLockAsync(Guid patientId) =>
        DefaultProvider.AcquirePatientLockAsync(patientId, CancellationToken.None);

    public static Task<IDisposable> AcquirePatientLockWithCancellationAsync(Guid patientId, CancellationToken cancellationToken) =>
        DefaultProvider.AcquirePatientLockAsync(patientId, cancellationToken);

    public static Task<IDisposable> AcquireDateLocksAsync(
        DateTime startTimeUtc,
        DateTime endTimeUtc,
        CancellationToken cancellationToken = default) =>
        DefaultProvider.AcquireDateLocksAsync(startTimeUtc, endTimeUtc, cancellationToken);

    public static Task<IDisposable> AcquireDateLocksAsync(
        IEnumerable<(DateTime StartUtc, DateTime EndUtc)> ranges,
        CancellationToken cancellationToken = default) =>
        DefaultProvider.AcquireDateLocksAsync(ranges, cancellationToken);

    public static Task<IDisposable> AcquirePatientAndDateLocksAsync(
        Guid patientId,
        DateTime startTimeUtc,
        DateTime endTimeUtc,
        CancellationToken cancellationToken = default) =>
        DefaultProvider.AcquirePatientAndDateLocksAsync(patientId, startTimeUtc, endTimeUtc, cancellationToken);

    public static Task<IDisposable> AcquirePatientAndDateLocksAsync(
        Guid patientId,
        IEnumerable<(DateTime StartUtc, DateTime EndUtc)> ranges,
        CancellationToken cancellationToken = default) =>
        DefaultProvider.AcquirePatientAndDateLocksAsync(patientId, ranges, cancellationToken);
}
