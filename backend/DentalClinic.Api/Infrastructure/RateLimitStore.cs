using System.Collections.Concurrent;
using System.Globalization;
using System.Net.Security;
using System.Net.Sockets;
using System.Text;
using System.Text.Json;
using DentalClinic.Api.Hubs;
using DentalClinic.Core.Application.Interfaces;
using Microsoft.AspNetCore.SignalR;
using StackExchange.Redis;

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

    /// <summary>Quando true, bloqueia chaves sensíveis de autenticação (login/refresh/forgot/changepw) se o Redis estiver fora do ar.</summary>
    public bool FailClosedOnSensitiveAuth { get; init; } = false;

    /// <summary>Timeout de conexão/comando TCP com o Redis em milissegundos.</summary>
    public int ConnectTimeoutMs { get; init; } = 1500;

    internal int EffectiveReplicas => Math.Clamp(EstimatedReplicas, 1, 64);
    internal TimeSpan EffectiveCircuitBreak => TimeSpan.FromSeconds(Math.Clamp(CircuitBreakSeconds, 1, 300));
    internal int EffectiveFailureThreshold => Math.Clamp(FailureThreshold, 1, 20);
    internal TimeSpan EffectiveConnectTimeout => TimeSpan.FromMilliseconds(Math.Clamp(ConnectTimeoutMs, 100, 5000));
}

/// <summary>
/// Gerenciador thread-safe de conexão persistente e multiplexada (<see cref="IConnectionMultiplexer"/>)
/// compartilhável entre <see cref="RedisRateLimitStore"/> e <see cref="RedisSignalRBackplaneService"/>,
/// eliminando abertura de conexões TCP/TLS/AUTH a cada requisição.
/// </summary>
public sealed class SharedRedisMultiplexerProvider : IDisposable
{
    private readonly RedisEndpointConfig _config;
    private readonly int _connectTimeoutMs;
    private readonly SemaphoreSlim _connectLock = new(1, 1);
    private volatile IConnectionMultiplexer? _multiplexer;
    private int _disposed;

    public SharedRedisMultiplexerProvider(RedisEndpointConfig config, int connectTimeoutMs = 1500)
    {
        _config = config;
        _connectTimeoutMs = Math.Clamp(connectTimeoutMs, 100, 5000);
    }

    public bool IsConnected => _multiplexer is { IsConnected: true };

    public ConfigurationOptions BuildConfigurationOptions()
    {
        var opts = new ConfigurationOptions
        {
            AbortOnConnectFail = true,
            ConnectTimeout = _connectTimeoutMs,
            SyncTimeout = _connectTimeoutMs,
            AsyncTimeout = _connectTimeoutMs,
            ConnectRetry = 1,
            KeepAlive = 30,
            Ssl = _config.UseTls,
            SslHost = _config.UseTls ? _config.Host : null
        };
        opts.EndPoints.Add(_config.Host, _config.Port);
        if (!string.IsNullOrEmpty(_config.Username))
            opts.User = _config.Username;
        if (!string.IsNullOrEmpty(_config.Password))
            opts.Password = _config.Password;
        return opts;
    }

    public async Task<IConnectionMultiplexer> GetMultiplexerAsync(CancellationToken cancellationToken = default)
    {
        ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);

        var current = _multiplexer;
        if (current != null && current.IsConnected)
            return current;

        await _connectLock.WaitAsync(cancellationToken);
        try
        {
            ObjectDisposedException.ThrowIf(Volatile.Read(ref _disposed) != 0, this);

            current = _multiplexer;
            if (current != null && current.IsConnected)
                return current;

            if (current != null)
            {
                try { current.Dispose(); } catch { }
                _multiplexer = null;
            }

            var options = BuildConfigurationOptions();
            var connectTask = ConnectionMultiplexer.ConnectAsync(options);
            var completed = await Task.WhenAny(
                connectTask,
                Task.Delay(TimeSpan.FromMilliseconds(_connectTimeoutMs + 250), cancellationToken));

            if (completed != connectTask)
            {
                _ = connectTask.ContinueWith(t =>
                {
                    if (t.IsCompletedSuccessfully)
                    {
                        try { t.Result.Dispose(); } catch { }
                    }
                }, TaskScheduler.Default);
                throw new TimeoutException($"Timeout ({_connectTimeoutMs}ms) ao conectar ao Redis em {_config.Host}:{_config.Port}.");
            }

            var mux = await connectTask;
            _multiplexer = mux;
            return mux;
        }
        finally
        {
            _connectLock.Release();
        }
    }

    public void Dispose()
    {
        if (Interlocked.Exchange(ref _disposed, 1) != 0) return;
        var current = Interlocked.Exchange(ref _multiplexer, null);
        if (current != null)
        {
            try { current.Dispose(); } catch { }
        }
        _connectLock.Dispose();
    }
}

/// <summary>
/// Cliente Redis persistente e multiplexado (via StackExchange.Redis) para Rate Limiting distribuído com:
/// - Conexão TCP/TLS persistente multiplexada (elimina handshakes por requisição);
/// - Disjuntor (circuit breaker) com sonda half-open única para evitar latência em cascata quando o Redis cai;
/// - Fallback local com cota dividida conservadoramente pelo número estimado de réplicas;
/// - Política opcional fail-closed para endpoints sensíveis de autenticação (login/refresh/forgot/changepw).
/// Aceita strings no formato "host:port", "host:port,password=secret" ou "redis[s]://[[user]:password@]host:port".
/// </summary>
public sealed class RedisRateLimitStore : IRateLimitStore, IDisposable
{
    private readonly RedisEndpointConfig _config;
    private readonly InMemoryRateLimitStore _fallback;
    private readonly ILogger<RedisRateLimitStore>? _logger;
    private readonly string _prefix;
    private readonly RedisRateLimitOptions _options;
    private readonly SharedRedisMultiplexerProvider _connectionProvider;
    private readonly bool _ownsConnectionProvider;

    private int _consecutiveFailures;
    private long _circuitOpenUntilUtcTicks;
    private int _halfOpenProbeInFlight;

    public RedisRateLimitStore(
        string connectionString,
        InMemoryRateLimitStore fallback,
        ILogger<RedisRateLimitStore>? logger = null,
        string keyPrefix = "sigodonto:rl:",
        RedisRateLimitOptions? options = null,
        SharedRedisMultiplexerProvider? sharedConnectionProvider = null)
    {
        _config = RedisEndpointConfig.Parse(connectionString);
        _fallback = fallback;
        _logger = logger;
        _prefix = keyPrefix;
        _options = options ?? new RedisRateLimitOptions();
        if (sharedConnectionProvider != null)
        {
            _connectionProvider = sharedConnectionProvider;
            _ownsConnectionProvider = false;
        }
        else
        {
            _connectionProvider = new SharedRedisMultiplexerProvider(_config, (int)_options.EffectiveConnectTimeout.TotalMilliseconds);
            _ownsConnectionProvider = true;
        }
    }

    public bool IsCircuitOpen => DateTime.UtcNow.Ticks < Interlocked.Read(ref _circuitOpenUntilUtcTicks);

    public bool IsDegraded => IsCircuitOpen || Volatile.Read(ref _consecutiveFailures) > 0;

    public int ConsecutiveFailures => Volatile.Read(ref _consecutiveFailures);

    public bool IsConnectionMultiplexedAndConnected => _connectionProvider.IsConnected;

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
            key.StartsWith("changepw:", StringComparison.OrdinalIgnoreCase) ||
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
            _logger?.LogInformation("Conexão multiplexada com Redis restabelecida; rate limiting distribuído voltou ao modo normal.");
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
            var mux = await _connectionProvider.GetMultiplexerAsync(cancellationToken);
            var db = mux.GetDatabase();
            await db.KeyDeleteAsync(new RedisKey[] { _prefix + key, _prefix + "cd:" + key });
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
            var mux = await _connectionProvider.GetMultiplexerAsync(cancellationToken);
            var latency = await mux.GetDatabase().PingAsync();
            var ok = latency >= TimeSpan.Zero;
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

    private async Task<long> ExecuteIncrWithTtlAsync(string redisKey, long windowMs, CancellationToken cancellationToken)
    {
        var mux = await _connectionProvider.GetMultiplexerAsync(cancellationToken);
        var db = mux.GetDatabase();
        var result = await db.ScriptEvaluateAsync(
            AtomicIncrExpireLua,
            new RedisKey[] { redisKey },
            new RedisValue[] { windowMs });
        return (long)result;
    }

    public void Dispose()
    {
        if (_ownsConnectionProvider)
        {
            _connectionProvider.Dispose();
        }
    }

    // Helpers RESP2 preservados para compatibilidade com testes unitários existentes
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
/// Backplane via Redis Pub/Sub (multiplexado) para replicar eventos SignalR e invalidações de segurança
/// entre múltiplas instâncias da API quando Redis:ConnectionString estiver configurado.
/// </summary>
public interface IDistributedRealtimeBus
{
    bool IsDistributedHealthy => true;
    Task PublishGroupEventAsync(string groupName, string method, object payload, CancellationToken cancellationToken = default);
}

public sealed class NoOpDistributedRealtimeBus : IDistributedRealtimeBus
{
    public bool IsDistributedHealthy => true;

    public Task PublishGroupEventAsync(string groupName, string method, object payload, CancellationToken cancellationToken = default) =>
        Task.CompletedTask;
}

public sealed class RedisSignalRBackplaneService : BackgroundService, IDistributedRealtimeBus
{
    private const string ChannelName = "sigodonto:signalr:events";
    private const int PublishFailureThreshold = 3;
    private static readonly TimeSpan PublishCircuitBreakDuration = TimeSpan.FromSeconds(30);

    public const string ControlInvalidateAuthUserMethod = "__invalidate_auth_user";
    public const string ControlInvalidateAuthSessionMethod = "__invalidate_auth_session";

    private readonly string _instanceId = Guid.NewGuid().ToString("N");
    private readonly RedisEndpointConfig _config;
    private readonly IHubContext<ClinicHub> _hubContext;
    private readonly ILogger<RedisSignalRBackplaneService> _logger;
    private readonly SharedRedisMultiplexerProvider _connectionProvider;
    private readonly bool _ownsConnectionProvider;
    private readonly IAuthValidationCacheInvalidator? _authCacheInvalidator;
    private int _consecutivePublishFailures;
    private long _publishCircuitOpenUntilTicks;
    private int _publishHalfOpenInFlight;

    public bool IsPublishCircuitOpen => DateTime.UtcNow.Ticks < Interlocked.Read(ref _publishCircuitOpenUntilTicks);

    public bool IsDistributedHealthy => !IsPublishCircuitOpen && _connectionProvider.IsConnected;

    public RedisSignalRBackplaneService(
        string connectionString,
        IHubContext<ClinicHub> hubContext,
        ILogger<RedisSignalRBackplaneService> logger,
        SharedRedisMultiplexerProvider? sharedConnectionProvider = null,
        IAuthValidationCacheInvalidator? authCacheInvalidator = null)
    {
        _config = RedisEndpointConfig.Parse(connectionString);
        _hubContext = hubContext;
        _logger = logger;
        _authCacheInvalidator = authCacheInvalidator;
        if (sharedConnectionProvider != null)
        {
            _connectionProvider = sharedConnectionProvider;
            _ownsConnectionProvider = false;
        }
        else
        {
            _connectionProvider = new SharedRedisMultiplexerProvider(_config, connectTimeoutMs: 1500);
            _ownsConnectionProvider = true;
        }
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
            var mux = await _connectionProvider.GetMultiplexerAsync(cancellationToken);
            var subscriber = mux.GetSubscriber();
            await subscriber.PublishAsync(RedisChannel.Literal(ChannelName), envelope);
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
            ChannelMessageQueue? queue = null;
            try
            {
                var mux = await _connectionProvider.GetMultiplexerAsync(stoppingToken);
                var subscriber = mux.GetSubscriber();
                queue = await subscriber.SubscribeAsync(RedisChannel.Literal(ChannelName));
                _logger.LogInformation("Backplane SignalR multiplexado via Redis inscrito no canal {Channel}.", ChannelName);

                await foreach (var item in queue.WithCancellation(stoppingToken))
                {
                    var line = item.Message.ToString();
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

                    await DispatchBackplaneMessageAsync(_hubContext, msg.GroupName, msg.Method, msg.Payload, stoppingToken, _authCacheInvalidator);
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
            finally
            {
                if (queue != null)
                {
                    try { await queue.UnsubscribeAsync(); } catch { }
                }
            }
        }
    }

    public override void Dispose()
    {
        base.Dispose();
        if (_ownsConnectionProvider)
        {
            _connectionProvider.Dispose();
        }
    }

    public static async Task DispatchBackplaneMessageAsync(
        IHubContext<ClinicHub>? hubContext,
        string groupName,
        string method,
        JsonElement payload,
        CancellationToken cancellationToken = default,
        IAuthValidationCacheInvalidator? authCacheInvalidator = null)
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
                        authCacheInvalidator?.InvalidateUserLocal(revokeUserId);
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

                case ControlInvalidateAuthUserMethod:
                    if (payload.ValueKind == JsonValueKind.Object &&
                        payload.TryGetProperty("userId", out var invUidProp) &&
                        invUidProp.TryGetGuid(out var invUserId))
                    {
                        authCacheInvalidator?.InvalidateUserLocal(invUserId);
                    }
                    return;

                case ControlInvalidateAuthSessionMethod:
                    if (payload.ValueKind == JsonValueKind.Object &&
                        payload.TryGetProperty("userId", out var invSUidProp) &&
                        payload.TryGetProperty("sessionId", out var invSidProp) &&
                        invSUidProp.TryGetGuid(out var invSUserId) &&
                        invSidProp.TryGetGuid(out var invSessionId))
                    {
                        authCacheInvalidator?.InvalidateSessionLocal(invSUserId, invSessionId);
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
