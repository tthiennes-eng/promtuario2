using System.Collections.Concurrent;
using System.Globalization;
using System.Net.Security;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using DentalClinic.Api.Hubs;
using Microsoft.AspNetCore.SignalR;

namespace DentalClinic.Api.Infrastructure;

public readonly record struct RateLimitDecision(bool Allowed, bool FirstThrottleHit, long CurrentCount);

/// <summary>
/// Abstração para controle de taxa (in-memory para instância única ou Redis distribuído para múltiplas réplicas).
/// </summary>
public interface IRateLimitStore
{
    Task<RateLimitDecision> IncrementWindowAsync(string key, int maxRequests, TimeSpan window, CancellationToken cancellationToken = default);
    Task<RateLimitDecision> TryConsumeCooldownAsync(string key, TimeSpan cooldown, CancellationToken cancellationToken = default);
    Task ResetAsync(string key, CancellationToken cancellationToken = default);
    Task<bool> CheckHealthAsync(CancellationToken cancellationToken = default);
}

/// <summary>
/// Implementação em memória com poda automática e limite rígido anti-OOM para deployments de instância única.
/// </summary>
public sealed class InMemoryRateLimitStore : IRateLimitStore
{
    private const int MaxEntries = 4096;
    private readonly ConcurrentDictionary<string, (long Count, DateTime WindowStart)> _windows = new(StringComparer.Ordinal);
    private readonly ConcurrentDictionary<string, (DateTime StartedAt, long ThrottledHits)> _cooldowns = new(StringComparer.Ordinal);

    public Task<RateLimitDecision> IncrementWindowAsync(string key, int maxRequests, TimeSpan window, CancellationToken cancellationToken = default)
    {
        var now = DateTime.UtcNow;
        PruneWindows(window, now);

        var state = _windows.AddOrUpdate(
            key,
            _ => (1L, now),
            (_, existing) => now - existing.WindowStart > window
                ? (1L, now)
                : (existing.Count + 1, existing.WindowStart));

        var allowed = state.Count <= maxRequests;
        var firstThrottle = state.Count == maxRequests + 1;
        return Task.FromResult(new RateLimitDecision(allowed, firstThrottle, state.Count));
    }

    public Task<RateLimitDecision> TryConsumeCooldownAsync(string key, TimeSpan cooldown, CancellationToken cancellationToken = default)
    {
        var now = DateTime.UtcNow;
        PruneCooldowns(cooldown, now);

        var state = _cooldowns.AddOrUpdate(
            key,
            _ => (now, 0L),
            (_, existing) => now - existing.StartedAt < cooldown
                ? (existing.StartedAt, existing.ThrottledHits + 1)
                : (now, 0L));

        if (state.ThrottledHits == 0)
            return Task.FromResult(new RateLimitDecision(true, false, 1));

        return Task.FromResult(new RateLimitDecision(false, state.ThrottledHits == 1, state.ThrottledHits + 1));
    }

    public Task ResetAsync(string key, CancellationToken cancellationToken = default)
    {
        _windows.TryRemove(key, out _);
        _cooldowns.TryRemove(key, out _);
        return Task.CompletedTask;
    }

    public Task<bool> CheckHealthAsync(CancellationToken cancellationToken = default) => Task.FromResult(true);

    private void PruneWindows(TimeSpan window, DateTime now)
    {
        if (_windows.Count <= MaxEntries) return;
        foreach (var kv in _windows)
        {
            if (now - kv.Value.WindowStart > window)
                _windows.TryRemove(kv.Key, out _);
        }
        if (_windows.Count > MaxEntries)
        {
            var excess = _windows.Count - (MaxEntries / 2);
            foreach (var k in _windows.OrderBy(e => e.Value.WindowStart).Take(excess).Select(e => e.Key).ToList())
                _windows.TryRemove(k, out _);
        }
    }

    private void PruneCooldowns(TimeSpan window, DateTime now)
    {
        if (_cooldowns.Count <= MaxEntries) return;
        foreach (var kv in _cooldowns)
        {
            if (now - kv.Value.StartedAt > window)
                _cooldowns.TryRemove(kv.Key, out _);
        }
        if (_cooldowns.Count > MaxEntries)
        {
            var excess = _cooldowns.Count - (MaxEntries / 2);
            foreach (var k in _cooldowns.OrderBy(e => e.Value.StartedAt).Take(excess).Select(e => e.Key).ToList())
                _cooldowns.TryRemove(k, out _);
        }
    }
}

/// <summary>
/// Opções de resiliência do rate limiting distribuído em Redis para ambientes multi-instância (2.4).
/// </summary>
public sealed class RedisRateLimitOptions
{
    /// <summary>Número estimado de réplicas da API usadas para dividir conservadoramente a cota em fallback local.</summary>
    public int EstimatedReplicas { get; init; } = 2;

    /// <summary>Duração em segundos de abertura do disjuntor (circuit breaker) após falhas consecutivas do Redis.</summary>
    public int CircuitBreakSeconds { get; init; } = 30;

    /// <summary>Número de falhas consecutivas necessárias para abrir o disjuntor e evitar tempestade de timeouts TCP.</summary>
    public int FailureThreshold { get; init; } = 3;

    /// <summary>Quando true, bloqueia chaves sensíveis de autenticação (login/refresh/forgot/changepwd) se o Redis estiver fora do ar.</summary>
    public bool FailClosedOnSensitiveAuth { get; init; } = false;

    /// <summary>Timeout de conexão/comando TCP com o Redis em milissegundos.</summary>
    public int ConnectTimeoutMs { get; init; } = 1500;

    internal int EffectiveReplicas => Math.Clamp(EstimatedReplicas, 1, 64);
    internal TimeSpan EffectiveCircuitBreak => TimeSpan.FromSeconds(Math.Clamp(CircuitBreakSeconds, 1, 300));
    internal int EffectiveFailureThreshold => Math.Clamp(FailureThreshold, 1, 20);
    internal TimeSpan EffectiveConnectTimeout => TimeSpan.FromMilliseconds(Math.Clamp(ConnectTimeoutMs, 100, 5000));
}

/// <summary>
/// Cliente Redis RESP2 leve (sem dependências externas) para Rate Limiting distribuído com:
/// - Disjuntor (circuit breaker) para evitar latência em cascata quando o Redis cai;
/// - Fallback local com cota dividida conservadoramente pelo número estimado de réplicas;
/// - Política opcional fail-closed para endpoints sensíveis de autenticação.
/// Aceita strings no formato "host:port", "host:port,password=secret" ou "redis://[:password@]host:port".
/// </summary>
public sealed class RedisRateLimitStore : IRateLimitStore
{
    private readonly RedisEndpointConfig _config;
    private readonly InMemoryRateLimitStore _fallback;
    private readonly ILogger<RedisRateLimitStore>? _logger;
    private readonly string _prefix;
    private readonly RedisRateLimitOptions _options;

    private int _consecutiveFailures;
    private long _circuitOpenUntilUtcTicks;
    private int _halfOpenProbeInFlight;

    public RedisRateLimitStore(
        string connectionString,
        InMemoryRateLimitStore fallback,
        ILogger<RedisRateLimitStore>? logger = null,
        string keyPrefix = "sigodonto:rl:",
        RedisRateLimitOptions? options = null)
    {
        _config = RedisEndpointConfig.Parse(connectionString);
        _fallback = fallback;
        _logger = logger;
        _prefix = keyPrefix;
        _options = options ?? new RedisRateLimitOptions();
    }

    public bool IsCircuitOpen => DateTime.UtcNow.Ticks < Interlocked.Read(ref _circuitOpenUntilUtcTicks);

    public bool IsDegraded => IsCircuitOpen || Volatile.Read(ref _consecutiveFailures) > 0;

    public int ConsecutiveFailures => Volatile.Read(ref _consecutiveFailures);

    private bool TryBeginRedisAttempt(out bool isHalfOpenProbe)
    {
        isHalfOpenProbe = false;
        if (IsCircuitOpen)
            return false;

        // Quando o disjuntor acaba de expirar (falhas >= threshold), permite apenas 1 sonda concorrente
        // (half-open) para evitar thundering herd de timeouts TCP caso o Redis continue indisponível.
        if (Volatile.Read(ref _consecutiveFailures) >= _options.EffectiveFailureThreshold)
        {
            if (Interlocked.CompareExchange(ref _halfOpenProbeInFlight, 1, 0) != 0)
                return false;
            isHalfOpenProbe = true;
        }
        return true;
    }

    private void EndRedisAttempt(bool isHalfOpenProbe)
    {
        if (isHalfOpenProbe)
        {
            Volatile.Write(ref _halfOpenProbeInFlight, 0);
        }
    }

    public static bool IsSensitiveAuthKey(string key) =>
        !string.IsNullOrEmpty(key) && (
            key.StartsWith("login:", StringComparison.OrdinalIgnoreCase) ||
            key.StartsWith("refresh:", StringComparison.OrdinalIgnoreCase) ||
            key.StartsWith("forgot:", StringComparison.OrdinalIgnoreCase) ||
            key.StartsWith("changepwd:", StringComparison.OrdinalIgnoreCase));

    public static int ComputeDegradedMaxRequests(int maxRequests, int estimatedReplicas)
    {
        var safeMax = Math.Max(1, maxRequests);
        var safeReplicas = Math.Clamp(estimatedReplicas, 1, 64);
        return Math.Max(1, (int)Math.Ceiling((double)safeMax / safeReplicas));
    }

    private void RecordRedisSuccess()
    {
        var prevFailures = Interlocked.Exchange(ref _consecutiveFailures, 0);
        var prevOpenUntil = Interlocked.Exchange(ref _circuitOpenUntilUtcTicks, 0);
        if (prevFailures > 0 || prevOpenUntil > 0)
        {
            _logger?.LogInformation("Conexão com Redis restabelecida; rate limiting distribuído voltou ao modo normal.");
        }
    }

    private void RecordRedisFailure(Exception ex, string operation, string key)
    {
        var failures = Interlocked.Increment(ref _consecutiveFailures);
        if (failures >= _options.EffectiveFailureThreshold)
        {
            var openUntil = DateTime.UtcNow.Add(_options.EffectiveCircuitBreak).Ticks;
            Interlocked.Exchange(ref _circuitOpenUntilUtcTicks, openUntil);
            _logger?.LogError(
                ex,
                "Disjuntor Redis ABERTO por {Seconds}s após {Failures} falhas consecutivas ({Operation} em {Key}); operando em fallback conservador ({Replicas} réplicas estimadas, failClosedAuth={FailClosed}).",
                _options.EffectiveCircuitBreak.TotalSeconds,
                failures,
                operation,
                key,
                _options.EffectiveReplicas,
                _options.FailClosedOnSensitiveAuth);
        }
        else
        {
            _logger?.LogWarning(
                ex,
                "Redis indisponível ({Failures}/{Threshold}) ao executar {Operation} ({Key}); aplicando fallback conservador.",
                failures,
                _options.EffectiveFailureThreshold,
                operation,
                key);
        }
    }

    private Task<RateLimitDecision> ApplyDegradedWindowFallbackAsync(
        string key,
        int maxRequests,
        TimeSpan window,
        CancellationToken cancellationToken)
    {
        if (_options.FailClosedOnSensitiveAuth && IsSensitiveAuthKey(key))
        {
            _logger?.LogWarning("Fail-closed ativo: bloqueando operação sensível de autenticação ({Key}) enquanto Redis está indisponível.", key);
            return Task.FromResult(new RateLimitDecision(Allowed: false, FirstThrottleHit: true, CurrentCount: maxRequests + 1));
        }

        var conservativeMax = ComputeDegradedMaxRequests(maxRequests, _options.EffectiveReplicas);
        return _fallback.IncrementWindowAsync(key, conservativeMax, window, cancellationToken);
    }

    private Task<RateLimitDecision> ApplyDegradedCooldownFallbackAsync(
        string key,
        TimeSpan cooldown,
        CancellationToken cancellationToken)
    {
        if (_options.FailClosedOnSensitiveAuth && IsSensitiveAuthKey(key))
        {
            _logger?.LogWarning("Fail-closed ativo: bloqueando cooldown sensível ({Key}) enquanto Redis está indisponível.", key);
            return Task.FromResult(new RateLimitDecision(Allowed: false, FirstThrottleHit: true, CurrentCount: 2));
        }

        var conservativeCooldown = TimeSpan.FromMilliseconds(
            cooldown.TotalMilliseconds * Math.Min(4, _options.EffectiveReplicas));
        return _fallback.TryConsumeCooldownAsync(key, conservativeCooldown, cancellationToken);
    }

    public async Task<RateLimitDecision> IncrementWindowAsync(string key, int maxRequests, TimeSpan window, CancellationToken cancellationToken = default)
    {
        if (!TryBeginRedisAttempt(out var isHalfOpenProbe))
        {
            return await ApplyDegradedWindowFallbackAsync(key, maxRequests, window, cancellationToken);
        }

        try
        {
            var redisKey = _prefix + key;
            var windowMs = Math.Max(1000L, (long)window.TotalMilliseconds);
            var count = await ExecuteIncrWithTtlAsync(redisKey, windowMs, cancellationToken);
            RecordRedisSuccess();
            return new RateLimitDecision(count <= maxRequests, count == maxRequests + 1, count);
        }
        catch (Exception ex)
        {
            RecordRedisFailure(ex, "IncrementWindow", key);
            return await ApplyDegradedWindowFallbackAsync(key, maxRequests, window, cancellationToken);
        }
        finally
        {
            EndRedisAttempt(isHalfOpenProbe);
        }
    }

    public async Task<RateLimitDecision> TryConsumeCooldownAsync(string key, TimeSpan cooldown, CancellationToken cancellationToken = default)
    {
        if (!TryBeginRedisAttempt(out var isHalfOpenProbe))
        {
            return await ApplyDegradedCooldownFallbackAsync(key, cooldown, cancellationToken);
        }

        try
        {
            var redisKey = _prefix + "cd:" + key;
            var windowMs = Math.Max(1000L, (long)cooldown.TotalMilliseconds);
            var count = await ExecuteIncrWithTtlAsync(redisKey, windowMs, cancellationToken);
            RecordRedisSuccess();
            if (count == 1)
                return new RateLimitDecision(true, false, 1);
            return new RateLimitDecision(false, count == 2, count);
        }
        catch (Exception ex)
        {
            RecordRedisFailure(ex, "TryConsumeCooldown", key);
            return await ApplyDegradedCooldownFallbackAsync(key, cooldown, cancellationToken);
        }
        finally
        {
            EndRedisAttempt(isHalfOpenProbe);
        }
    }

    public async Task ResetAsync(string key, CancellationToken cancellationToken = default)
    {
        await _fallback.ResetAsync(key, cancellationToken);
        if (!TryBeginRedisAttempt(out var isHalfOpenProbe)) return;
        try
        {
            await SendRedisCommandAsync(new[] { "DEL", _prefix + key, _prefix + "cd:" + key }, cancellationToken);
            RecordRedisSuccess();
        }
        catch (Exception ex)
        {
            _logger?.LogDebug(ex, "Falha não crítica ao limpar chave Redis {Key}.", key);
        }
        finally
        {
            EndRedisAttempt(isHalfOpenProbe);
        }
    }

    public async Task<bool> CheckHealthAsync(CancellationToken cancellationToken = default)
    {
        try
        {
            var resp = await SendRedisCommandAsync(new[] { "PING" }, cancellationToken);
            var ok = string.Equals(resp, "PONG", StringComparison.OrdinalIgnoreCase);
            if (ok) RecordRedisSuccess();
            return ok;
        }
        catch
        {
            return false;
        }
    }

    private const string AtomicIncrExpireLua =
        "local c = redis.call('INCR', KEYS[1]); if c == 1 or redis.call('PTTL', KEYS[1]) < 0 then redis.call('PEXPIRE', KEYS[1], ARGV[1]) end; return c";

    public static string[]? BuildAuthCommand(RedisEndpointConfig config)
    {
        if (string.IsNullOrEmpty(config.Password)) return null;
        return !string.IsNullOrEmpty(config.Username)
            ? new[] { "AUTH", config.Username, config.Password }
            : new[] { "AUTH", config.Password };
    }

    internal static async Task<Stream> OpenStreamAsync(TcpClient client, RedisEndpointConfig config, CancellationToken ct)
    {
        Stream stream = client.GetStream();
        if (!config.UseTls)
            return stream;

        var sslStream = new SslStream(stream, leaveInnerStreamOpen: false);
        try
        {
            await sslStream.AuthenticateAsClientAsync(
                new SslClientAuthenticationOptions { TargetHost = config.Host },
                ct);
            return sslStream;
        }
        catch
        {
            await sslStream.DisposeAsync();
            throw;
        }
    }

    private async Task<long> ExecuteIncrWithTtlAsync(string redisKey, long windowMs, CancellationToken cancellationToken)
    {
        using var client = new TcpClient();
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutCts.CancelAfter(_options.EffectiveConnectTimeout);
        await client.ConnectAsync(_config.Host, _config.Port, timeoutCts.Token);

        await using var stream = await OpenStreamAsync(client, _config, timeoutCts.Token);
        var authCmd = BuildAuthCommand(_config);
        if (authCmd != null)
        {
            await WriteRespCommandAsync(stream, authCmd, timeoutCts.Token);
            _ = await ReadRespLineAsync(stream, timeoutCts.Token);
        }

        await WriteRespCommandAsync(
            stream,
            new[] { "EVAL", AtomicIncrExpireLua, "1", redisKey, windowMs.ToString(CultureInfo.InvariantCulture) },
            timeoutCts.Token);
        var incrReply = await ReadRespLineAsync(stream, timeoutCts.Token);
        if (incrReply == null || !long.TryParse(incrReply, NumberStyles.Integer, CultureInfo.InvariantCulture, out var count))
            throw new InvalidOperationException($"Resposta Redis inesperada para EVAL/INCR: {incrReply ?? "<EOF>"}");

        return count;
    }

    private async Task<string?> SendRedisCommandAsync(string[] args, CancellationToken cancellationToken)
    {
        using var client = new TcpClient();
        using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
        timeoutCts.CancelAfter(_options.EffectiveConnectTimeout);
        await client.ConnectAsync(_config.Host, _config.Port, timeoutCts.Token);

        await using var stream = await OpenStreamAsync(client, _config, timeoutCts.Token);
        var authCmd = BuildAuthCommand(_config);
        if (authCmd != null)
        {
            await WriteRespCommandAsync(stream, authCmd, timeoutCts.Token);
            _ = await ReadRespLineAsync(stream, timeoutCts.Token);
        }

        await WriteRespCommandAsync(stream, args, timeoutCts.Token);
        return await ReadRespLineAsync(stream, timeoutCts.Token);
    }

    internal static async Task WriteRespCommandAsync(Stream stream, string[] args, CancellationToken ct)
    {
        var sb = new StringBuilder();
        sb.Append('*').Append(args.Length).Append("\r\n");
        foreach (var arg in args)
        {
            var bytes = Encoding.UTF8.GetBytes(arg);
            sb.Append('$').Append(bytes.Length).Append("\r\n").Append(arg).Append("\r\n");
        }
        var payload = Encoding.UTF8.GetBytes(sb.ToString());
        await stream.WriteAsync(payload, ct);
        await stream.FlushAsync(ct);
    }

    public static async Task<string?> ReadRespLineAsync(Stream stream, CancellationToken ct)
    {
        var line = await ReadRawLineAsync(stream, ct);
        if (line == null) return null;
        if (line.Length == 0) return string.Empty;
        return line[0] switch
        {
            '+' or ':' => line[1..],
            '-' => throw new InvalidOperationException($"Erro Redis: {line[1..]}"),
            '$' => await ReadBulkStringAsync(stream, line[1..], ct),
            _ => line
        };
    }

    private static async Task<string?> ReadBulkStringAsync(Stream stream, string lenStr, CancellationToken ct)
    {
        if (!int.TryParse(lenStr, out var len) || len < 0) return string.Empty;
        var buf = new byte[len + 2];
        var offset = 0;
        while (offset < buf.Length)
        {
            var n = await stream.ReadAsync(buf.AsMemory(offset, buf.Length - offset), ct);
            if (n == 0) return null;
            offset += n;
        }
        return Encoding.UTF8.GetString(buf, 0, len);
    }

    private static async Task<string?> ReadRawLineAsync(Stream stream, CancellationToken ct)
    {
        var bytes = new List<byte>(64);
        var single = new byte[1];
        while (true)
        {
            var n = await stream.ReadAsync(single.AsMemory(0, 1), ct);
            if (n == 0)
            {
                return bytes.Count == 0 ? null : Encoding.UTF8.GetString(bytes.ToArray());
            }
            if (single[0] == '\n')
            {
                if (bytes.Count > 0 && bytes[^1] == '\r')
                    bytes.RemoveAt(bytes.Count - 1);
                break;
            }
            bytes.Add(single[0]);
        }
        return Encoding.UTF8.GetString(bytes.ToArray());
    }
}

public sealed record RedisEndpointConfig(string Host, int Port, string? Password, string? Username = null, bool UseTls = false)
{
    public static RedisEndpointConfig Parse(string connectionString)
    {
        var trimmed = connectionString.Trim();
        var isRedisUri = trimmed.StartsWith("redis://", StringComparison.OrdinalIgnoreCase);
        var isRedissUri = trimmed.StartsWith("rediss://", StringComparison.OrdinalIgnoreCase);
        if ((isRedisUri || isRedissUri) && Uri.TryCreate(trimmed, UriKind.Absolute, out var uri))
        {
            string? user = null;
            string? pass = null;
            if (!string.IsNullOrEmpty(uri.UserInfo))
            {
                var idx = uri.UserInfo.IndexOf(':');
                if (idx >= 0)
                {
                    var rawUser = uri.UserInfo[..idx];
                    if (!string.IsNullOrEmpty(rawUser))
                        user = Uri.UnescapeDataString(rawUser);
                    pass = Uri.UnescapeDataString(uri.UserInfo[(idx + 1)..]);
                }
                else
                {
                    pass = Uri.UnescapeDataString(uri.UserInfo);
                }
            }
            var useTls = isRedissUri ||
                uri.Query.Contains("ssl=true", StringComparison.OrdinalIgnoreCase) ||
                uri.Query.Contains("tls=true", StringComparison.OrdinalIgnoreCase);
            return new RedisEndpointConfig(uri.Host, uri.Port > 0 ? uri.Port : 6379, pass, user, useTls);
        }

        var parts = trimmed.Split(',', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        var hostPort = parts[0];
        string? username = null;
        string? password = null;
        var tlsFlag = false;
        for (var i = 1; i < parts.Length; i++)
        {
            if (parts[i].StartsWith("password=", StringComparison.OrdinalIgnoreCase))
                password = parts[i]["password=".Length..];
            else if (parts[i].StartsWith("user=", StringComparison.OrdinalIgnoreCase))
                username = parts[i]["user=".Length..];
            else if (parts[i].StartsWith("username=", StringComparison.OrdinalIgnoreCase))
                username = parts[i]["username=".Length..];
            else if (parts[i].StartsWith("ssl=", StringComparison.OrdinalIgnoreCase))
                tlsFlag = string.Equals(parts[i]["ssl=".Length..], "true", StringComparison.OrdinalIgnoreCase);
            else if (parts[i].StartsWith("tls=", StringComparison.OrdinalIgnoreCase))
                tlsFlag = string.Equals(parts[i]["tls=".Length..], "true", StringComparison.OrdinalIgnoreCase);
        }

        var colonIdx = hostPort.LastIndexOf(':');
        if (colonIdx > 0 && int.TryParse(hostPort[(colonIdx + 1)..], out var parsedPort))
        {
            return new RedisEndpointConfig(hostPort[..colonIdx], parsedPort, password, username, tlsFlag);
        }
        return new RedisEndpointConfig(hostPort, 6379, password, username, tlsFlag);
    }
}

/// <summary>
/// Backplane leve via Redis Pub/Sub para replicar eventos SignalR entre múltiplas instâncias da API
/// quando Redis:ConnectionString estiver configurado.
/// </summary>
public interface IDistributedRealtimeBus
{
    Task PublishGroupEventAsync(string groupName, string method, object payload, CancellationToken cancellationToken = default);
}

public sealed class NoOpDistributedRealtimeBus : IDistributedRealtimeBus
{
    public Task PublishGroupEventAsync(string groupName, string method, object payload, CancellationToken cancellationToken = default) =>
        Task.CompletedTask;
}

public sealed class RedisSignalRBackplaneService : BackgroundService, IDistributedRealtimeBus
{
    private const string ChannelName = "sigodonto:signalr:events";
    private const int PublishFailureThreshold = 3;
    private static readonly TimeSpan PublishCircuitBreakDuration = TimeSpan.FromSeconds(30);

    private readonly string _instanceId = Guid.NewGuid().ToString("N");
    private readonly RedisEndpointConfig _config;
    private readonly IHubContext<ClinicHub> _hubContext;
    private readonly ILogger<RedisSignalRBackplaneService> _logger;
    private int _consecutivePublishFailures;
    private long _publishCircuitOpenUntilTicks;
    private int _publishHalfOpenInFlight;

    public bool IsPublishCircuitOpen => DateTime.UtcNow.Ticks < Interlocked.Read(ref _publishCircuitOpenUntilTicks);

    public RedisSignalRBackplaneService(
        string connectionString,
        IHubContext<ClinicHub> hubContext,
        ILogger<RedisSignalRBackplaneService> logger)
    {
        _config = RedisEndpointConfig.Parse(connectionString);
        _hubContext = hubContext;
        _logger = logger;
    }

    public async Task PublishGroupEventAsync(string groupName, string method, object payload, CancellationToken cancellationToken = default)
    {
        if (IsPublishCircuitOpen) return;

        var isHalfOpenProbe = false;
        if (Volatile.Read(ref _consecutivePublishFailures) >= PublishFailureThreshold)
        {
            if (Interlocked.CompareExchange(ref _publishHalfOpenInFlight, 1, 0) != 0)
                return;
            isHalfOpenProbe = true;
        }

        try
        {
            var envelope = JsonSerializer.Serialize(new BackplaneMessage(_instanceId, groupName, method, JsonSerializer.SerializeToElement(payload)));
            using var client = new TcpClient();
            using var timeoutCts = CancellationTokenSource.CreateLinkedTokenSource(cancellationToken);
            timeoutCts.CancelAfter(TimeSpan.FromMilliseconds(1500));
            await client.ConnectAsync(_config.Host, _config.Port, timeoutCts.Token);
            await using var stream = await RedisRateLimitStore.OpenStreamAsync(client, _config, timeoutCts.Token);
            var authCmd = RedisRateLimitStore.BuildAuthCommand(_config);
            if (authCmd != null)
            {
                await RedisRateLimitStore.WriteRespCommandAsync(stream, authCmd, timeoutCts.Token);
                _ = await RedisRateLimitStore.ReadRespLineAsync(stream, timeoutCts.Token);
            }
            await RedisRateLimitStore.WriteRespCommandAsync(stream, new[] { "PUBLISH", ChannelName, envelope }, timeoutCts.Token);
            _ = await RedisRateLimitStore.ReadRespLineAsync(stream, timeoutCts.Token);
            Interlocked.Exchange(ref _consecutivePublishFailures, 0);
            Interlocked.Exchange(ref _publishCircuitOpenUntilTicks, 0);
        }
        catch (Exception ex)
        {
            var failures = Interlocked.Increment(ref _consecutivePublishFailures);
            if (failures >= PublishFailureThreshold)
            {
                Interlocked.Exchange(ref _publishCircuitOpenUntilTicks, DateTime.UtcNow.Add(PublishCircuitBreakDuration).Ticks);
                _logger.LogWarning(ex, "Disjuntor do backplane Redis SignalR aberto por {Seconds}s após {Failures} falhas de publicação.", PublishCircuitBreakDuration.TotalSeconds, failures);
            }
            else
            {
                _logger.LogDebug(ex, "Falha não crítica ao publicar evento SignalR no backplane Redis.");
            }
        }
        finally
        {
            if (isHalfOpenProbe)
                Volatile.Write(ref _publishHalfOpenInFlight, 0);
        }
    }

    protected override async Task ExecuteAsync(CancellationToken stoppingToken)
    {
        while (!stoppingToken.IsCancellationRequested)
        {
            try
            {
                using var client = new TcpClient();
                await client.ConnectAsync(_config.Host, _config.Port, stoppingToken);
                await using var stream = await RedisRateLimitStore.OpenStreamAsync(client, _config, stoppingToken);
                var authCmd = RedisRateLimitStore.BuildAuthCommand(_config);
                if (authCmd != null)
                {
                    await RedisRateLimitStore.WriteRespCommandAsync(stream, authCmd, stoppingToken);
                    _ = await RedisRateLimitStore.ReadRespLineAsync(stream, stoppingToken);
                }

                await RedisRateLimitStore.WriteRespCommandAsync(stream, new[] { "SUBSCRIBE", ChannelName }, stoppingToken);
                _logger.LogInformation("Backplane SignalR via Redis inscrito no canal {Channel}.", ChannelName);

                while (!stoppingToken.IsCancellationRequested && client.Connected)
                {
                    var line = await RedisRateLimitStore.ReadRespLineAsync(stream, stoppingToken);
                    if (line == null)
                    {
                        // Conexão TCP encerrada pelo servidor Redis: força reconexão limpa em vez de busy-loop
                        throw new IOException("Conexão Redis Pub/Sub encerrada pelo servidor (EOF).");
                    }
                    if (string.IsNullOrWhiteSpace(line) || !line.StartsWith("{", StringComparison.Ordinal))
                        continue;

                    BackplaneMessage? msg;
                    try
                    {
                        msg = JsonSerializer.Deserialize<BackplaneMessage>(line);
                    }
                    catch (JsonException ex)
                    {
                        _logger.LogWarning(ex, "Mensagem JSON inválida ignorada no canal Redis Pub/Sub {Channel}.", ChannelName);
                        continue;
                    }

                    if (msg == null || msg.InstanceId == _instanceId || string.IsNullOrWhiteSpace(msg.GroupName))
                        continue;

                    await DispatchBackplaneMessageAsync(_hubContext, msg.GroupName, msg.Method, msg.Payload, stoppingToken);
                }
            }
            catch (OperationCanceledException) when (stoppingToken.IsCancellationRequested)
            {
                break;
            }
            catch (Exception ex)
            {
                _logger.LogWarning(ex, "Conexão com backplane Redis SignalR interrompida; reconectando em 5s.");
                try { await Task.Delay(TimeSpan.FromSeconds(5), stoppingToken); } catch { break; }
            }
        }
    }

    public static async Task DispatchBackplaneMessageAsync(
        IHubContext<ClinicHub>? hubContext,
        string groupName,
        string method,
        JsonElement payload,
        CancellationToken cancellationToken = default)
    {
        if (string.Equals(groupName, ClinicHub.ControlGroup, StringComparison.Ordinal))
        {
            switch (method)
            {
                case ClinicHub.ControlRevokeUserMethod:
                    if (payload.ValueKind == JsonValueKind.Object &&
                        payload.TryGetProperty("userId", out var uidProp) &&
                        uidProp.TryGetGuid(out var revokeUserId))
                    {
                        await ClinicHub.RevokeUserConnectionsLocalAsync(hubContext, revokeUserId);
                    }
                    return;

                case ClinicHub.ControlRevokePatientUserMethod:
                    if (payload.ValueKind == JsonValueKind.Object &&
                        payload.TryGetProperty("userId", out var pUidProp) &&
                        payload.TryGetProperty("patientId", out var pPidProp) &&
                        pUidProp.TryGetGuid(out var targetUserId) &&
                        pPidProp.TryGetGuid(out var targetPatientId))
                    {
                        await ClinicHub.RevokePatientGroupForUserLocalAsync(hubContext, targetUserId, targetPatientId);
                    }
                    return;

                case ClinicHub.ControlRevokePatientAllMethod:
                    if (payload.ValueKind == JsonValueKind.Object &&
                        payload.TryGetProperty("patientId", out var allPidProp) &&
                        allPidProp.TryGetGuid(out var allPatientId))
                    {
                        await ClinicHub.RevokePatientGroupAllLocalAsync(hubContext, allPatientId);
                    }
                    return;
            }
            return;
        }

        if (hubContext != null)
        {
            await hubContext.Clients.Group(groupName).SendAsync(method, payload, cancellationToken);
        }
    }

    private sealed record BackplaneMessage(string InstanceId, string GroupName, string Method, JsonElement Payload);
}
