using System.Collections.Concurrent;
using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Npgsql;

namespace DentalClinic.Api.Infrastructure;

public enum AuditPersistenceOutcome
{
    PersistedToDatabase = 1,
    QueuedToDiskOutbox = 2,
    QuarantinedToDeadLetter = 3,
    BufferedInMemoryAfterDiskFailure = 4,
    Dropped = 5
}

public sealed class AuditPersistenceException : Exception
{
    public Guid AuditId { get; }

    public AuditPersistenceException(Guid auditId, string message, Exception? innerException = null)
        : base(message, innerException)
    {
        AuditId = auditId;
    }
}

public sealed record AuditPipelineMetrics(
    long TotalPersisted,
    long TotalRetried,
    long TotalQueuedToOutbox,
    long TotalReplayedFromOutbox,
    long TotalFailedOutboxReplays,
    int PendingOutboxCount,
    DateTime? LastFailureUtc,
    string? LastFailureMessage,
    long TotalDeadLettered = 0,
    long TotalDiskWriteFailures = 0,
    int EmergencyBufferCount = 0,
    long TotalDroppedEvents = 0,
    DateTime? LastDiskFailureUtc = null,
    string? LastDiskFailureMessage = null,
    bool HasActiveDiskWriteFailure = false);

public interface IAuditPersistenceService
{
    Task PersistAsync(LogAuditoria entry, CancellationToken cancellationToken = default);
    Task<AuditPersistenceOutcome> PersistWithResultAsync(LogAuditoria entry, CancellationToken cancellationToken = default);
    Task<int> FlushOutboxAsync(CancellationToken cancellationToken = default);
    AuditPipelineMetrics GetMetrics();
}

/// <summary>
/// Persistência resiliente de trilha de auditoria clínica/LGPD (2.3):
/// - Executa retentativas controladas com backoff exponencial em escopos isolados.
/// - Garante idempotência (evita registros duplicados por Id primário em retries/replays).
/// - Em caso de indisponibilidade transitória do PostgreSQL, grava o evento em um Outbox
///   durável em disco (JSONL com fsync e permissão 0600 em POSIX) protegido por trava inter-processos
///   para reenvio automático em background e recuperação após crash/reinicialização.
/// - Em falha de gravação em disco (disco cheio / permissão negada), NUNCA trata silenciosamente como saudável:
///   registra métrica explícita, preserva em buffer emergencial em memória para recuperação posterior,
///   sinaliza HealthStatus.Unhealthy no HealthCheck e opcionalmente falha fechado (Audit:ThrowOnPersistenceFailure).
/// - Em violação de FK de usuário removido (23503), preserva o evento com UsuarioId = null (espelhando ON DELETE SET NULL).
/// - Em erros permanentes não transitórios (22001/22P02/23502/23514), isola a linha em dead-letter (.deadletter.jsonl)
///   para evitar bloqueio infinito do outbox (poison pill).
/// - Expõe métricas e HealthCheck (/health/ready -> "audit") para monitoramento operacional.
/// </summary>
public sealed class ResilientAuditService : IAuditPersistenceService
{
    private const int MaxEmergencyBufferSize = 1000;
    private const int InterProcessLockMaxAttempts = 100;

    private static readonly TimeSpan[] DefaultRetryDelays =
    {
        TimeSpan.FromMilliseconds(50),
        TimeSpan.FromMilliseconds(150)
    };

    private static readonly JsonSerializerOptions JsonOptions = new()
    {
        PropertyNamingPolicy = JsonNamingPolicy.CamelCase
    };

    private readonly IServiceScopeFactory _scopeFactory;
    private readonly ILogger<ResilientAuditService> _logger;
    private readonly string _outboxFilePath;
    private readonly string _deadLetterFilePath;
    private readonly string _lockFilePath;
    private readonly TimeSpan[] _retryDelays;
    private readonly bool _throwOnPersistenceFailure;
    private readonly SemaphoreSlim _outboxLock = new(1, 1);
    private readonly ConcurrentQueue<OutboxAuditRecord> _emergencyBuffer = new();

    private long _totalPersisted;
    private long _totalRetried;
    private long _totalQueuedToOutbox;
    private long _totalReplayedFromOutbox;
    private long _totalFailedOutboxReplays;
    private long _totalDeadLettered;
    private long _totalDiskWriteFailures;
    private long _totalDroppedEvents;
    private int _pendingOutboxCount;
    private int _hasActiveDiskWriteFailure;
    private DateTime? _lastFailureUtc;
    private string? _lastFailureMessage;
    private DateTime? _lastDiskFailureUtc;
    private string? _lastDiskFailureMessage;

    private sealed record OutboxAuditRecord(
        Guid Id,
        Guid? UsuarioId,
        string Acao,
        string? Recurso,
        string? Detalhes,
        string? IpAddress,
        string? UserAgent,
        DateTime DataHora);

    public ResilientAuditService(
        IServiceScopeFactory scopeFactory,
        IConfiguration configuration,
        IHostEnvironment environment,
        ILogger<ResilientAuditService> logger)
        : this(
            scopeFactory,
            ResolveOutboxPath(configuration, environment),
            logger,
            DefaultRetryDelays,
            configuration.GetValue<bool>("Audit:ThrowOnPersistenceFailure", false))
    {
    }

    public ResilientAuditService(
        IServiceScopeFactory scopeFactory,
        string outboxFilePath,
        ILogger<ResilientAuditService> logger,
        TimeSpan[]? retryDelays = null,
        bool throwOnPersistenceFailure = false)
    {
        _scopeFactory = scopeFactory;
        _outboxFilePath = outboxFilePath;
        _deadLetterFilePath = outboxFilePath + ".deadletter.jsonl";
        _lockFilePath = outboxFilePath + ".lock";
        _logger = logger;
        _retryDelays = retryDelays ?? DefaultRetryDelays;
        _throwOnPersistenceFailure = throwOnPersistenceFailure;
        _pendingOutboxCount = CountAllPendingOutboxLinesSafe();
    }

    private static string ResolveOutboxPath(IConfiguration configuration, IHostEnvironment environment)
    {
        var configured = configuration["Audit:OutboxPath"]?.Trim();
        if (!string.IsNullOrWhiteSpace(configured))
            return configured;

        return Path.Combine(environment.ContentRootPath, "App_Data", "audit_outbox.jsonl");
    }

    public async Task PersistAsync(LogAuditoria entry, CancellationToken cancellationToken = default)
    {
        await PersistWithResultAsync(entry, cancellationToken);
    }

    public async Task<AuditPersistenceOutcome> PersistWithResultAsync(LogAuditoria entry, CancellationToken cancellationToken = default)
    {
        if (entry == null) return AuditPersistenceOutcome.PersistedToDatabase;
        if (entry.Id == Guid.Empty)
            entry.Id = Guid.NewGuid();
        if (entry.DataHora == default)
            entry.DataHora = DateTime.UtcNow;

        Exception? lastException = null;
        var totalAttempts = _retryDelays.Length + 1;

        for (var attempt = 0; attempt < totalAttempts; attempt++)
        {
            try
            {
                await SaveEntryIdempotentAsync(entry, checkExistingFirst: attempt > 0, cancellationToken);
                Interlocked.Increment(ref _totalPersisted);
                return AuditPersistenceOutcome.PersistedToDatabase;
            }
            catch (Exception ex) when (!cancellationToken.IsCancellationRequested)
            {
                if (IsPermanentDataException(ex))
                {
                    _lastFailureUtc = DateTime.UtcNow;
                    _lastFailureMessage = ex.Message;
                    _logger.LogError(ex, "Erro permanente ao persistir auditoria {AuditId} ({Action}); enviando para dead-letter.", entry.Id, entry.Acao);
                    var quarantined = await QuarantineToDeadLetterAsync(
                        JsonSerializer.Serialize(ToOutboxRecord(entry), JsonOptions),
                        ex.Message,
                        cancellationToken);
                    if (quarantined)
                        return AuditPersistenceOutcome.QuarantinedToDeadLetter;

                    if (_throwOnPersistenceFailure)
                    {
                        throw new AuditPersistenceException(
                            entry.Id,
                            $"Falha ao gravar evento de auditoria {entry.Id} em dead-letter após erro permanente no banco.",
                            ex);
                    }
                    return AuditPersistenceOutcome.Dropped;
                }

                lastException = ex;
                if (attempt < _retryDelays.Length)
                {
                    Interlocked.Increment(ref _totalRetried);
                    var delay = _retryDelays[attempt];
                    if (delay > TimeSpan.Zero)
                    {
                        try { await Task.Delay(delay, cancellationToken); } catch (OperationCanceledException) { break; }
                    }
                }
            }
        }

        _lastFailureUtc = DateTime.UtcNow;
        _lastFailureMessage = lastException?.Message ?? "Falha desconhecida ao persistir auditoria.";

        _logger.LogError(
            lastException,
            "Falha ao persistir auditoria {AuditId} ({Action}) após {Attempts} tentativa(s); gravando no Outbox durável em disco.",
            entry.Id,
            entry.Acao,
            totalAttempts);

        var (queuedToDisk, diskEx) = await EnqueueToOutboxAsync(entry, cancellationToken);
        if (queuedToDisk)
            return AuditPersistenceOutcome.QueuedToDiskOutbox;

        var buffered = EnqueueToEmergencyBuffer(ToOutboxRecord(entry));
        if (_throwOnPersistenceFailure)
        {
            throw new AuditPersistenceException(
                entry.Id,
                $"Falha crítica dupla ao persistir auditoria {entry.Id}: banco indisponível e falha de escrita no Outbox em disco.",
                diskEx ?? lastException);
        }

        return buffered
            ? AuditPersistenceOutcome.BufferedInMemoryAfterDiskFailure
            : AuditPersistenceOutcome.Dropped;
    }

    public async Task<int> FlushOutboxAsync(CancellationToken cancellationToken = default)
    {
        var replayed = 0;

        // 1) Drena primeiro eventual buffer emergencial em memória (criado quando houve falha de disco)
        replayed += await DrainEmergencyBufferAsync(cancellationToken);

        // 2) Sob trava intra + inter-processo, move o outbox ativo para um spool exclusivo (.processing)
        //    e recolhe eventuais spools órfãos de processos encerrados abruptamente.
        //    Se não existe nenhum arquivo de outbox/spool em disco, evita tentar criar lock em diretório indisponível.
        List<string> spoolFiles;
        if (!HasAnyDiskOutboxFilesSafe())
        {
            RefreshPendingCountSafe();
            return replayed;
        }

        await _outboxLock.WaitAsync(cancellationToken);
        try
        {
            using var processLock = await TryAcquireInterProcessLockAsync(cancellationToken);
            spoolFiles = ClaimSpoolFilesLocked();
        }
        finally
        {
            _outboxLock.Release();
        }

        if (spoolFiles.Count == 0)
        {
            RefreshPendingCountSafe();
            return replayed;
        }

        var remainingLines = new List<string>();
        foreach (var spoolFile in spoolFiles)
        {
            string[] lines;
            try
            {
                lines = await File.ReadAllLinesAsync(spoolFile, Encoding.UTF8, cancellationToken);
            }
            catch (Exception readEx)
            {
                RecordDiskFailure(readEx, $"Falha ao ler arquivo spool de auditoria {spoolFile}.");
                continue;
            }

            var spoolRemaining = new List<string>();
            foreach (var line in lines)
            {
                if (string.IsNullOrWhiteSpace(line)) continue;

                OutboxAuditRecord? rec;
                try
                {
                    rec = JsonSerializer.Deserialize<OutboxAuditRecord>(line, JsonOptions);
                }
                catch (Exception parseEx)
                {
                    _logger.LogWarning(parseEx, "Linha corrompida movida para dead-letter no audit outbox.");
                    await QuarantineToDeadLetterAsync(line, $"JSON inválido: {parseEx.Message}", cancellationToken);
                    continue;
                }

                if (rec == null) continue;

                var entry = FromOutboxRecord(rec);
                try
                {
                    await SaveEntryIdempotentAsync(entry, checkExistingFirst: true, cancellationToken);
                    replayed++;
                    Interlocked.Increment(ref _totalReplayedFromOutbox);
                    Interlocked.Increment(ref _totalPersisted);
                }
                catch (Exception ex) when (IsPermanentDataException(ex))
                {
                    _lastFailureUtc = DateTime.UtcNow;
                    _lastFailureMessage = ex.Message;
                    _logger.LogError(
                        ex,
                        "Registro poison-pill detectado no audit outbox ({AuditId}); isolando em dead-letter para preservar o fluxo.",
                        entry.Id);
                    await QuarantineToDeadLetterAsync(line, ex.Message, cancellationToken);
                }
                catch (Exception ex)
                {
                    Interlocked.Increment(ref _totalFailedOutboxReplays);
                    _lastFailureUtc = DateTime.UtcNow;
                    _lastFailureMessage = ex.Message;
                    spoolRemaining.Add(line);
                }
            }

            if (spoolRemaining.Count == 0)
            {
                TryDeleteFile(spoolFile);
            }
            else
            {
                remainingLines.AddRange(spoolRemaining);
                // Reintegra no outbox ativo de forma durável antes de remover o spool
                var requeued = await AppendLinesDurableAsync(_outboxFilePath, spoolRemaining, cancellationToken);
                if (requeued)
                {
                    TryDeleteFile(spoolFile);
                }
                // Se o disco falhou ao reintegrar, mantém o spool em disco para não perder nenhum registro!
            }
        }

        RefreshPendingCountSafe();

        if (replayed > 0)
        {
            _logger.LogInformation(
                "Audit outbox reenviou {Replayed} evento(s) com sucesso ({Remaining} pendente(s)).",
                replayed,
                Volatile.Read(ref _pendingOutboxCount));
        }

        return replayed;
    }

    public AuditPipelineMetrics GetMetrics() => new(
        TotalPersisted: Interlocked.Read(ref _totalPersisted),
        TotalRetried: Interlocked.Read(ref _totalRetried),
        TotalQueuedToOutbox: Interlocked.Read(ref _totalQueuedToOutbox),
        TotalReplayedFromOutbox: Interlocked.Read(ref _totalReplayedFromOutbox),
        TotalFailedOutboxReplays: Interlocked.Read(ref _totalFailedOutboxReplays),
        PendingOutboxCount: Volatile.Read(ref _pendingOutboxCount),
        LastFailureUtc: _lastFailureUtc,
        LastFailureMessage: _lastFailureMessage,
        TotalDeadLettered: Interlocked.Read(ref _totalDeadLettered),
        TotalDiskWriteFailures: Interlocked.Read(ref _totalDiskWriteFailures),
        EmergencyBufferCount: _emergencyBuffer.Count,
        TotalDroppedEvents: Interlocked.Read(ref _totalDroppedEvents),
        LastDiskFailureUtc: _lastDiskFailureUtc,
        LastDiskFailureMessage: _lastDiskFailureMessage,
        HasActiveDiskWriteFailure: Volatile.Read(ref _hasActiveDiskWriteFailure) != 0);

    private static OutboxAuditRecord ToOutboxRecord(LogAuditoria entry) => new(
        entry.Id,
        entry.UsuarioId,
        entry.Acao,
        entry.Recurso,
        entry.Detalhes,
        entry.IpAddress,
        entry.UserAgent,
        entry.DataHora);

    private static LogAuditoria FromOutboxRecord(OutboxAuditRecord rec) => new()
    {
        Id = rec.Id == Guid.Empty ? Guid.NewGuid() : rec.Id,
        UsuarioId = rec.UsuarioId,
        Acao = rec.Acao,
        Recurso = rec.Recurso,
        Detalhes = rec.Detalhes,
        IpAddress = rec.IpAddress,
        UserAgent = rec.UserAgent,
        DataHora = rec.DataHora == default ? DateTime.UtcNow : rec.DataHora
    };

    private bool EnqueueToEmergencyBuffer(OutboxAuditRecord record)
    {
        if (_emergencyBuffer.Count >= MaxEmergencyBufferSize)
        {
            // Descarta o mais antigo somente se o buffer de emergência saturar, registrando perda explicitamente
            if (_emergencyBuffer.TryDequeue(out var dropped))
            {
                Interlocked.Increment(ref _totalDroppedEvents);
                _logger.LogCritical(
                    "CRÍTICO: Buffer emergencial de auditoria saturado ({Max}). Evento antigo {DroppedId} descartado para preservar novos registros.",
                    MaxEmergencyBufferSize,
                    dropped.Id);
            }
        }
        _emergencyBuffer.Enqueue(record);
        return true;
    }

    private async Task<int> DrainEmergencyBufferAsync(CancellationToken cancellationToken)
    {
        var count = _emergencyBuffer.Count;
        if (count == 0) return 0;

        var replayed = 0;
        var stillPending = new List<OutboxAuditRecord>();

        for (var i = 0; i < count && _emergencyBuffer.TryDequeue(out var rec); i++)
        {
            var entry = FromOutboxRecord(rec);
            try
            {
                await SaveEntryIdempotentAsync(entry, checkExistingFirst: true, cancellationToken);
                replayed++;
                Interlocked.Increment(ref _totalReplayedFromOutbox);
                Interlocked.Increment(ref _totalPersisted);
            }
            catch (Exception ex) when (IsPermanentDataException(ex))
            {
                await QuarantineToDeadLetterAsync(JsonSerializer.Serialize(rec, JsonOptions), ex.Message, cancellationToken);
            }
            catch
            {
                stillPending.Add(rec);
            }
        }

        if (stillPending.Count > 0)
        {
            // Tenta persistir em disco caso o disco tenha se recuperado antes do banco
            var lines = stillPending.Select(r => JsonSerializer.Serialize(r, JsonOptions)).ToList();
            var persistedToDisk = await AppendLinesDurableAsync(_outboxFilePath, lines, cancellationToken);
            if (!persistedToDisk)
            {
                foreach (var rec in stillPending)
                {
                    EnqueueToEmergencyBuffer(rec);
                }
            }
            else
            {
                Interlocked.Add(ref _totalQueuedToOutbox, stillPending.Count);
            }
        }

        if (_emergencyBuffer.IsEmpty && replayed > 0)
        {
            Interlocked.Exchange(ref _hasActiveDiskWriteFailure, 0);
        }

        return replayed;
    }

    private List<string> ClaimSpoolFilesLocked()
    {
        var spools = new List<string>();
        var dir = Path.GetDirectoryName(_outboxFilePath);
        var fileName = Path.GetFileName(_outboxFilePath);

        // 1) Recupera arquivos .processing remanescentes de eventual encerramento inesperado anterior
        if (!string.IsNullOrWhiteSpace(dir) && Directory.Exists(dir))
        {
            try
            {
                var pattern = $"{fileName}.*.processing";
                var orphans = Directory.GetFiles(dir, pattern).OrderBy(p => p, StringComparer.Ordinal).ToList();
                spools.AddRange(orphans);
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Falha ao listar arquivos spool órfãos de auditoria em {Dir}.", dir);
            }
        }

        // 2) Move atomicamente o outbox ativo para um arquivo .processing exclusivo deste ciclo
        if (File.Exists(_outboxFilePath))
        {
            var info = new FileInfo(_outboxFilePath);
            if (info.Length == 0)
            {
                TryDeleteFile(_outboxFilePath);
            }
            else
            {
                var spoolPath = $"{_outboxFilePath}.{Environment.ProcessId}.{Guid.NewGuid():N}.processing";
                try
                {
                    File.Move(_outboxFilePath, spoolPath, overwrite: false);
                    RestrictPosixFileMode(spoolPath);
                    spools.Add(spoolPath);
                }
                catch (Exception ex)
                {
                    RecordDiskFailure(ex, $"Falha ao mover outbox {_outboxFilePath} para spool {spoolPath}.");
                }
            }
        }

        return spools;
    }

    private async Task<bool> AppendLinesDurableAsync(string targetPath, IReadOnlyList<string> lines, CancellationToken cancellationToken)
    {
        if (lines.Count == 0) return true;

        await _outboxLock.WaitAsync(cancellationToken);
        try
        {
            using var processLock = await TryAcquireInterProcessLockAsync(cancellationToken);
            WriteAppendDurableUnlocked(targetPath, lines);
            Interlocked.Exchange(ref _hasActiveDiskWriteFailure, 0);
            return true;
        }
        catch (Exception ex)
        {
            RecordDiskFailure(ex, $"Falha ao gravar {lines.Count} linha(s) duráveis em {targetPath}.");
            return false;
        }
        finally
        {
            _outboxLock.Release();
        }
    }

    private static void WriteAppendDurableUnlocked(string targetPath, IReadOnlyList<string> lines)
    {
        var dir = Path.GetDirectoryName(targetPath);
        if (!string.IsNullOrWhiteSpace(dir))
        {
            Directory.CreateDirectory(dir);
        }

        var sb = new StringBuilder();
        foreach (var line in lines)
        {
            sb.Append(line).Append(Environment.NewLine);
        }
        var bytes = Encoding.UTF8.GetBytes(sb.ToString());

        using (var fs = new FileStream(
                   targetPath,
                   FileMode.Append,
                   FileAccess.Write,
                   FileShare.Read,
                   bufferSize: 4096,
                   FileOptions.WriteThrough))
        {
            fs.Write(bytes, 0, bytes.Length);
            fs.Flush(flushToDisk: true);
        }

        RestrictPosixFileMode(targetPath);
    }

    private async Task<FileStream?> TryAcquireInterProcessLockAsync(CancellationToken cancellationToken)
    {
        var dir = Path.GetDirectoryName(_lockFilePath);
        if (!string.IsNullOrWhiteSpace(dir))
        {
            Directory.CreateDirectory(dir);
        }

        for (var attempt = 0; attempt < InterProcessLockMaxAttempts; attempt++)
        {
            try
            {
                var fs = new FileStream(
                    _lockFilePath,
                    FileMode.OpenOrCreate,
                    FileAccess.ReadWrite,
                    FileShare.None);
                RestrictPosixFileMode(_lockFilePath);
                return fs;
            }
            catch (IOException) when (attempt < InterProcessLockMaxAttempts - 1)
            {
                await Task.Delay(TimeSpan.FromMilliseconds(Math.Min(100, 10 + attempt * 5)), cancellationToken);
            }
        }

        // Em último caso lança IOException para não operar sem exclusão mútua sobre o arquivo compartilhado
        return new FileStream(_lockFilePath, FileMode.OpenOrCreate, FileAccess.ReadWrite, FileShare.None);
    }

    private void RecordDiskFailure(Exception ex, string contextMessage)
    {
        Interlocked.Increment(ref _totalDiskWriteFailures);
        Interlocked.Exchange(ref _hasActiveDiskWriteFailure, 1);
        _lastDiskFailureUtc = DateTime.UtcNow;
        _lastDiskFailureMessage = ex.Message;
        _logger.LogCritical(ex, "CRÍTICO (Auditoria/Disco): {Context}", contextMessage);
    }

    private async Task SaveEntryIdempotentAsync(
        LogAuditoria entry,
        bool checkExistingFirst,
        CancellationToken cancellationToken)
    {
        try
        {
            await SaveEntryCoreAsync(entry, checkExistingFirst, cancellationToken);
        }
        catch (DbUpdateException ex) when (entry.UsuarioId.HasValue && IsForeignKeyViolation(ex))
        {
            // Espelha ON DELETE SET NULL quando o usuário foi excluído antes do replay do outbox,
            // preservando a trilha de auditoria sem perder o evento nem travar o outbox.
            var detached = new LogAuditoria
            {
                Id = entry.Id,
                UsuarioId = null,
                Acao = entry.Acao,
                Recurso = entry.Recurso,
                Detalhes = entry.Detalhes,
                IpAddress = entry.IpAddress,
                UserAgent = entry.UserAgent,
                DataHora = entry.DataHora
            };
            await SaveEntryCoreAsync(detached, checkExistingFirst: true, cancellationToken);
        }
    }

    private async Task SaveEntryCoreAsync(
        LogAuditoria entry,
        bool checkExistingFirst,
        CancellationToken cancellationToken)
    {
        using var scope = _scopeFactory.CreateScope();
        var db = scope.ServiceProvider.GetRequiredService<ApplicationDbContext>();

        if (checkExistingFirst)
        {
            var exists = await db.LogsAuditoria.AsNoTracking()
                .AnyAsync(l => l.Id == entry.Id, cancellationToken);
            if (exists)
                return;
        }

        var clone = new LogAuditoria
        {
            Id = entry.Id,
            UsuarioId = entry.UsuarioId,
            Acao = entry.Acao,
            Recurso = entry.Recurso,
            Detalhes = entry.Detalhes,
            IpAddress = entry.IpAddress,
            UserAgent = entry.UserAgent,
            DataHora = entry.DataHora
        };

        try
        {
            db.LogsAuditoria.Add(clone);
            await db.SaveChangesAsync(cancellationToken);
        }
        catch (DbUpdateException ex) when (IsUniqueKeyViolation(ex))
        {
            // Já persistido em tentativa anterior (idempotente)
        }
    }

    public static bool IsForeignKeyViolation(Exception ex)
    {
        for (var cur = (Exception?)ex; cur != null; cur = cur.InnerException)
        {
            if (cur is PostgresException pg && pg.SqlState == PostgresErrorCodes.ForeignKeyViolation)
                return true;
        }
        return false;
    }

    public static bool IsPermanentDataException(Exception ex)
    {
        for (var cur = (Exception?)ex; cur != null; cur = cur.InnerException)
        {
            if (cur is PostgresException pg &&
                (pg.SqlState == PostgresErrorCodes.StringDataRightTruncation ||
                 pg.SqlState == PostgresErrorCodes.InvalidTextRepresentation ||
                 pg.SqlState == PostgresErrorCodes.NotNullViolation ||
                 pg.SqlState == PostgresErrorCodes.CheckViolation ||
                 pg.SqlState == PostgresErrorCodes.ForeignKeyViolation))
            {
                return true;
            }
        }
        return false;
    }

    private async Task<bool> QuarantineToDeadLetterAsync(string rawPayload, string reason, CancellationToken cancellationToken)
    {
        await _outboxLock.WaitAsync(cancellationToken);
        try
        {
            using var processLock = await TryAcquireInterProcessLockAsync(cancellationToken);
            var dlLine = JsonSerializer.Serialize(new
            {
                quarantinedAtUtc = DateTime.UtcNow,
                reason,
                payload = rawPayload
            }, JsonOptions);
            WriteAppendDurableUnlocked(_deadLetterFilePath, new[] { dlLine });
            Interlocked.Increment(ref _totalDeadLettered);
            return true;
        }
        catch (Exception dlEx)
        {
            RecordDiskFailure(dlEx, "Falha ao gravar registro poison-pill em dead-letter.");
            return false;
        }
        finally
        {
            _outboxLock.Release();
        }
    }

    private static bool IsUniqueKeyViolation(DbUpdateException ex)
    {
        for (var cur = (Exception?)ex; cur != null; cur = cur.InnerException)
        {
            if (cur is PostgresException pg && pg.SqlState == PostgresErrorCodes.UniqueViolation)
                return true;
        }
        return false;
    }

    private async Task<(bool Success, Exception? Error)> EnqueueToOutboxAsync(LogAuditoria entry, CancellationToken cancellationToken)
    {
        await _outboxLock.WaitAsync(cancellationToken);
        try
        {
            using var processLock = await TryAcquireInterProcessLockAsync(cancellationToken);
            var rec = ToOutboxRecord(entry);
            var jsonLine = JsonSerializer.Serialize(rec, JsonOptions);
            WriteAppendDurableUnlocked(_outboxFilePath, new[] { jsonLine });

            Interlocked.Increment(ref _totalQueuedToOutbox);
            Interlocked.Increment(ref _pendingOutboxCount);
            Interlocked.Exchange(ref _hasActiveDiskWriteFailure, 0);
            return (true, null);
        }
        catch (Exception ioEx)
        {
            RecordDiskFailure(ioEx, $"Falha ao gravar evento de auditoria {entry.Id} no Outbox em disco ({_outboxFilePath}).");
            return (false, ioEx);
        }
        finally
        {
            _outboxLock.Release();
        }
    }

    private void RefreshPendingCountSafe()
    {
        Volatile.Write(ref _pendingOutboxCount, CountAllPendingOutboxLinesSafe());
    }

    private bool HasAnyDiskOutboxFilesSafe()
    {
        try
        {
            if (File.Exists(_outboxFilePath))
                return true;
            var dir = Path.GetDirectoryName(_outboxFilePath);
            var fileName = Path.GetFileName(_outboxFilePath);
            if (!string.IsNullOrWhiteSpace(dir) && Directory.Exists(dir))
            {
                return Directory.EnumerateFiles(dir, $"{fileName}.*.processing").Any();
            }
        }
        catch
        {
        }
        return false;
    }

    private int CountAllPendingOutboxLinesSafe()
    {
        var total = 0;
        try
        {
            if (File.Exists(_outboxFilePath))
            {
                total += File.ReadLines(_outboxFilePath).Count(l => !string.IsNullOrWhiteSpace(l));
            }
            var dir = Path.GetDirectoryName(_outboxFilePath);
            var fileName = Path.GetFileName(_outboxFilePath);
            if (!string.IsNullOrWhiteSpace(dir) && Directory.Exists(dir))
            {
                foreach (var spool in Directory.GetFiles(dir, $"{fileName}.*.processing"))
                {
                    total += File.ReadLines(spool).Count(l => !string.IsNullOrWhiteSpace(l));
                }
            }
        }
        catch
        {
            // Mantém contagem segura sem derrubar construtor/healthcheck
        }
        return total;
    }

    private static void TryDeleteFile(string path)
    {
        try
        {
            if (File.Exists(path)) File.Delete(path);
        }
        catch { }
    }

    private static void RestrictPosixFileMode(string path)
    {
        if (RuntimeInformation.IsOSPlatform(OSPlatform.Windows)) return;
        try
        {
            File.SetUnixFileMode(path, UnixFileMode.UserRead | UnixFileMode.UserWrite);
        }
        catch { }
    }
}

public sealed class AuditOutboxBackgroundService : BackgroundService
{
    private readonly IAuditPersistenceService _auditService;
    private readonly ILogger<AuditOutboxBackgroundService> _logger;
    private readonly TimeSpan _interval;

    public AuditOutboxBackgroundService(
        IAuditPersistenceService auditService,
        IConfiguration configuration,
        ILogger<AuditOutboxBackgroundService> logger)
    {
        _auditService = auditService;
        _logger = logger;
        var seconds = configuration.GetValue<int>("Audit:OutboxFlushIntervalSeconds", 15);
        _interval = TimeSpan.FromSeconds(Math.Clamp(seconds, 5, 300));
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        // Tenta drenar eventual backlog restante de execuções anteriores (incluindo spools órfãos) logo no boot
        await TryFlushSafeAsync(stoppingToken);

        using var timer = new PeriodicTimer(_interval);
        while (!stoppingToken.IsCancellationRequested && await timer.WaitForNextTickAsync(stoppingToken))
        {
            var metrics = _auditService.GetMetrics();
            if (metrics.PendingOutboxCount > 0 || metrics.EmergencyBufferCount > 0)
            {
                await TryFlushSafeAsync(stoppingToken);
            }
        }
    }

    private async Task TryFlushSafeAsync(CancellationToken ct)
    {
        try
        {
            await _auditService.FlushOutboxAsync(ct);
        }
        catch (OperationCanceledException) when (ct.IsCancellationRequested) { }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Falha ao drenar audit outbox em background; nova tentativa no próximo ciclo.");
        }
    }
}

public sealed class AuditPipelineHealthCheck : IHealthCheck
{
    private readonly IAuditPersistenceService _auditService;

    public AuditPipelineHealthCheck(IAuditPersistenceService auditService)
    {
        _auditService = auditService;
    }

    public Task<HealthCheckResult> CheckHealthAsync(
        HealthCheckContext context,
        CancellationToken cancellationToken = default)
    {
        var metrics = _auditService.GetMetrics();

        if (metrics.TotalDroppedEvents > 0 || metrics.EmergencyBufferCount > 0 || metrics.HasActiveDiskWriteFailure)
        {
            return Task.FromResult(HealthCheckResult.Unhealthy(
                $"Pipeline de auditoria em estado CRÍTICO: falhas de disco={metrics.TotalDiskWriteFailures}, buffer emergencial={metrics.EmergencyBufferCount}, descartados={metrics.TotalDroppedEvents} (última falha disco UTC: {metrics.LastDiskFailureUtc:O} - {metrics.LastDiskFailureMessage})."));
        }

        if (metrics.PendingOutboxCount == 0)
        {
            return Task.FromResult(HealthCheckResult.Healthy(
                $"Pipeline de auditoria operacional ({metrics.TotalPersisted} persistido(s), 0 pendente(s) no outbox)."));
        }

        return Task.FromResult(HealthCheckResult.Degraded(
            $"Pipeline de auditoria degradado: {metrics.PendingOutboxCount} evento(s) aguardando reenvio no outbox em disco (última falha UTC: {metrics.LastFailureUtc:O})."));
    }
}
