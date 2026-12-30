using System.Runtime.InteropServices;
using System.Text;
using System.Text.Json;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;
using Microsoft.Extensions.Diagnostics.HealthChecks;
using Npgsql;

namespace DentalClinic.Api.Infrastructure;

public sealed record AuditPipelineMetrics(
    long TotalPersisted,
    long TotalRetried,
    long TotalQueuedToOutbox,
    long TotalReplayedFromOutbox,
    long TotalFailedOutboxReplays,
    int PendingOutboxCount,
    DateTime? LastFailureUtc,
    string? LastFailureMessage,
    long TotalDeadLettered = 0);

public interface IAuditPersistenceService
{
    Task PersistAsync(LogAuditoria entry, CancellationToken cancellationToken = default);
    Task<int> FlushOutboxAsync(CancellationToken cancellationToken = default);
    AuditPipelineMetrics GetMetrics();
}

/// <summary>
/// Persistência resiliente de trilha de auditoria clínica/LGPD (2.3):
/// - Executa retentativas controladas com backoff exponencial em escopos isolados.
/// - Garante idempotência (evita registros duplicados por Id primário em retries/replays).
/// - Em caso de indisponibilidade transitória do PostgreSQL, grava o evento em um Outbox
///   durável em disco (JSONL com permissão 0600 em POSIX) para reenvio automático em background.
/// - Em violação de FK de usuário removido (23503), preserva o evento com UsuarioId = null (espelhando ON DELETE SET NULL).
/// - Em erros permanentes não transitórios (22001/22P02/23502/23514), isola a linha em dead-letter (.deadletter.jsonl)
///   para evitar bloqueio infinito do outbox (poison pill).
/// - Expõe métricas e HealthCheck (/health/ready -> "audit") para monitoramento operacional.
/// </summary>
public sealed class ResilientAuditService : IAuditPersistenceService
{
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
    private readonly TimeSpan[] _retryDelays;
    private readonly SemaphoreSlim _outboxLock = new(1, 1);

    private long _totalPersisted;
    private long _totalRetried;
    private long _totalQueuedToOutbox;
    private long _totalReplayedFromOutbox;
    private long _totalFailedOutboxReplays;
    private long _totalDeadLettered;
    private int _pendingOutboxCount;
    private DateTime? _lastFailureUtc;
    private string? _lastFailureMessage;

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
            DefaultRetryDelays)
    {
    }

    public ResilientAuditService(
        IServiceScopeFactory scopeFactory,
        string outboxFilePath,
        ILogger<ResilientAuditService> logger,
        TimeSpan[]? retryDelays = null)
    {
        _scopeFactory = scopeFactory;
        _outboxFilePath = outboxFilePath;
        _deadLetterFilePath = outboxFilePath + ".deadletter.jsonl";
        _logger = logger;
        _retryDelays = retryDelays ?? DefaultRetryDelays;
        _pendingOutboxCount = CountOutboxLinesSafe();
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
        if (entry == null) return;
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
                return;
            }
            catch (Exception ex) when (!cancellationToken.IsCancellationRequested)
            {
                if (IsPermanentDataException(ex))
                {
                    _lastFailureUtc = DateTime.UtcNow;
                    _lastFailureMessage = ex.Message;
                    _logger.LogError(ex, "Erro permanente ao persistir auditoria {AuditId} ({Action}); enviando para dead-letter.", entry.Id, entry.Acao);
                    await QuarantineToDeadLetterAsync(JsonSerializer.Serialize(ToOutboxRecord(entry), JsonOptions), ex.Message, cancellationToken);
                    return;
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

        await EnqueueToOutboxAsync(entry, cancellationToken);
    }

    public async Task<int> FlushOutboxAsync(CancellationToken cancellationToken = default)
    {
        await _outboxLock.WaitAsync(cancellationToken);
        try
        {
            if (!File.Exists(_outboxFilePath))
            {
                Volatile.Write(ref _pendingOutboxCount, 0);
                return 0;
            }

            var lines = await File.ReadAllLinesAsync(_outboxFilePath, Encoding.UTF8, cancellationToken);
            var nonEmpty = lines.Where(l => !string.IsNullOrWhiteSpace(l)).ToList();
            if (nonEmpty.Count == 0)
            {
                TryDeleteFile(_outboxFilePath);
                Volatile.Write(ref _pendingOutboxCount, 0);
                return 0;
            }

            var remainingLines = new List<string>();
            var replayed = 0;

            foreach (var line in nonEmpty)
            {
                OutboxAuditRecord? rec;
                try
                {
                    rec = JsonSerializer.Deserialize<OutboxAuditRecord>(line, JsonOptions);
                }
                catch (Exception parseEx)
                {
                    _logger.LogWarning(parseEx, "Linha corrompida movida para dead-letter no audit outbox.");
                    await QuarantineToDeadLetterUnlockedAsync(line, $"JSON inválido: {parseEx.Message}", cancellationToken);
                    continue;
                }

                if (rec == null) continue;

                var entry = new LogAuditoria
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
                    await QuarantineToDeadLetterUnlockedAsync(line, ex.Message, cancellationToken);
                }
                catch (Exception ex)
                {
                    Interlocked.Increment(ref _totalFailedOutboxReplays);
                    _lastFailureUtc = DateTime.UtcNow;
                    _lastFailureMessage = ex.Message;
                    remainingLines.Add(line);
                }
            }

            if (remainingLines.Count == 0)
            {
                TryDeleteFile(_outboxFilePath);
            }
            else
            {
                var tmpPath = _outboxFilePath + ".tmp";
                await File.WriteAllLinesAsync(tmpPath, remainingLines, Encoding.UTF8, cancellationToken);
                RestrictPosixFileMode(tmpPath);
                File.Move(tmpPath, _outboxFilePath, overwrite: true);
                RestrictPosixFileMode(_outboxFilePath);
            }

            Volatile.Write(ref _pendingOutboxCount, remainingLines.Count);
            if (replayed > 0)
            {
                _logger.LogInformation(
                    "Audit outbox reenviou {Replayed} evento(s) com sucesso ({Remaining} pendente(s)).",
                    replayed,
                    remainingLines.Count);
            }
            return replayed;
        }
        finally
        {
            _outboxLock.Release();
        }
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
        TotalDeadLettered: Interlocked.Read(ref _totalDeadLettered));

    private static OutboxAuditRecord ToOutboxRecord(LogAuditoria entry) => new(
        entry.Id,
        entry.UsuarioId,
        entry.Acao,
        entry.Recurso,
        entry.Detalhes,
        entry.IpAddress,
        entry.UserAgent,
        entry.DataHora);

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

    private async Task QuarantineToDeadLetterAsync(string rawPayload, string reason, CancellationToken cancellationToken)
    {
        await _outboxLock.WaitAsync(cancellationToken);
        try
        {
            await QuarantineToDeadLetterUnlockedAsync(rawPayload, reason, cancellationToken);
        }
        finally
        {
            _outboxLock.Release();
        }
    }

    private async Task QuarantineToDeadLetterUnlockedAsync(string rawPayload, string reason, CancellationToken cancellationToken)
    {
        try
        {
            var dir = Path.GetDirectoryName(_deadLetterFilePath);
            if (!string.IsNullOrWhiteSpace(dir))
            {
                Directory.CreateDirectory(dir);
            }
            var dlLine = JsonSerializer.Serialize(new
            {
                quarantinedAtUtc = DateTime.UtcNow,
                reason,
                payload = rawPayload
            }, JsonOptions) + Environment.NewLine;
            await File.AppendAllTextAsync(_deadLetterFilePath, dlLine, Encoding.UTF8, cancellationToken);
            RestrictPosixFileMode(_deadLetterFilePath);
            Interlocked.Increment(ref _totalDeadLettered);
        }
        catch (Exception dlEx)
        {
            _logger.LogCritical(dlEx, "Falha ao gravar registro poison-pill em dead-letter.");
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

    private async Task EnqueueToOutboxAsync(LogAuditoria entry, CancellationToken cancellationToken)
    {
        await _outboxLock.WaitAsync(cancellationToken);
        try
        {
            var dir = Path.GetDirectoryName(_outboxFilePath);
            if (!string.IsNullOrWhiteSpace(dir))
            {
                Directory.CreateDirectory(dir);
            }

            var rec = new OutboxAuditRecord(
                entry.Id,
                entry.UsuarioId,
                entry.Acao,
                entry.Recurso,
                entry.Detalhes,
                entry.IpAddress,
                entry.UserAgent,
                entry.DataHora);

            var jsonLine = JsonSerializer.Serialize(rec, JsonOptions) + Environment.NewLine;
            await File.AppendAllTextAsync(_outboxFilePath, jsonLine, Encoding.UTF8, cancellationToken);
            RestrictPosixFileMode(_outboxFilePath);

            Interlocked.Increment(ref _totalQueuedToOutbox);
            Interlocked.Increment(ref _pendingOutboxCount);
        }
        catch (Exception ioEx)
        {
            _logger.LogCritical(ioEx, "CRÍTICO: Falha ao gravar evento de auditoria {AuditId} no Outbox em disco.", entry.Id);
        }
        finally
        {
            _outboxLock.Release();
        }
    }

    private int CountOutboxLinesSafe()
    {
        try
        {
            if (!File.Exists(_outboxFilePath)) return 0;
            return File.ReadLines(_outboxFilePath).Count(l => !string.IsNullOrWhiteSpace(l));
        }
        catch
        {
            return 0;
        }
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
        // Tenta drenar eventual backlog restante de execuções anteriores logo no boot
        await TryFlushSafeAsync(stoppingToken);

        using var timer = new PeriodicTimer(_interval);
        while (!stoppingToken.IsCancellationRequested && await timer.WaitForNextTickAsync(stoppingToken))
        {
            if (_auditService.GetMetrics().PendingOutboxCount > 0)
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
        if (metrics.PendingOutboxCount == 0)
        {
            return Task.FromResult(HealthCheckResult.Healthy(
                $"Pipeline de auditoria operacional ({metrics.TotalPersisted} persistido(s), 0 pendente(s) no outbox)."));
        }

        return Task.FromResult(HealthCheckResult.Degraded(
            $"Pipeline de auditoria degradado: {metrics.PendingOutboxCount} evento(s) aguardando reenvio no outbox em disco (última falha UTC: {metrics.LastFailureUtc:O})."));
    }
}
