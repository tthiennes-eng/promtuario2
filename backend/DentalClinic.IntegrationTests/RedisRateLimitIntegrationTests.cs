using DentalClinic.Api.Hubs;
using DentalClinic.Api.Infrastructure;
using Microsoft.Extensions.Logging.Abstractions;
using Testcontainers.Redis;
using Xunit;

namespace DentalClinic.IntegrationTests;

public sealed class RedisRateLimitIntegrationTests : IAsyncLifetime
{
    private RedisContainer? _redisContainer;
    private string _redisConnectionString = string.Empty;

    public async Task InitializeAsync()
    {
        var envRedis = Environment.GetEnvironmentVariable("TEST_REDIS_CONNECTION_STRING")?.Trim();
        if (!string.IsNullOrWhiteSpace(envRedis))
        {
            _redisConnectionString = envRedis;
            return;
        }

        _redisContainer = new RedisBuilder()
            .WithImage("redis:7-alpine")
            .Build();
        await _redisContainer.StartAsync();
        _redisConnectionString = _redisContainer.GetConnectionString();
    }

    public async Task DisposeAsync()
    {
        if (_redisContainer != null)
        {
            await _redisContainer.DisposeAsync();
        }
    }

    [Fact]
    public async Task MultiplexedRedisRateLimitStore_SharesQuotaAcrossTwoInstancesUnderConcurrency_AndResetsCleanly()
    {
        var prefix = $"it:rl:{Guid.NewGuid():N}:";
        using var instanceA = new RedisRateLimitStore(
            _redisConnectionString,
            new InMemoryRateLimitStore(),
            NullLogger<RedisRateLimitStore>.Instance,
            keyPrefix: prefix);
        using var instanceB = new RedisRateLimitStore(
            _redisConnectionString,
            new InMemoryRateLimitStore(),
            NullLogger<RedisRateLimitStore>.Instance,
            keyPrefix: prefix);

        Assert.True(await instanceA.CheckHealthAsync());
        Assert.True(await instanceB.CheckHealthAsync());
        Assert.True(instanceA.IsConnectionMultiplexedAndConnected);
        Assert.True(instanceB.IsConnectionMultiplexedAndConnected);

        const int maxRequests = 5;
        var key = "login:ip:203.0.113.10";
        var gate = new TaskCompletionSource(TaskCreationOptions.RunContinuationsAsynchronously);

        // 16 requisições concorrentes distribuídas entre 2 instâncias da API com limite global = 5
        var tasks = Enumerable.Range(0, 16).Select(i => Task.Run(async () =>
        {
            await gate.Task;
            var store = (i % 2 == 0) ? instanceA : instanceB;
            return await store.IncrementWindowAsync(key, maxRequests, TimeSpan.FromMinutes(1));
        })).ToArray();

        gate.SetResult();
        var decisions = await Task.WhenAll(tasks);

        Assert.Equal(maxRequests, decisions.Count(d => d.Allowed));
        Assert.Equal(16 - maxRequests, decisions.Count(d => !d.Allowed));
        Assert.Equal(1, decisions.Count(d => d.FirstThrottleHit));
        Assert.False(instanceA.IsDegraded);
        Assert.False(instanceB.IsDegraded);

        // Reset libera imediatamente a cota nas duas instâncias
        await instanceA.ResetAsync(key);
        var afterReset = await instanceB.IncrementWindowAsync(key, maxRequests, TimeSpan.FromMinutes(1));
        Assert.True(afterReset.Allowed);
        Assert.Equal(1, afterReset.CurrentCount);

        // Cooldown atômico distribuído
        var cdKey = "forgot:email:fp:test123";
        var cd1 = await instanceA.TryConsumeCooldownAsync(cdKey, TimeSpan.FromSeconds(30));
        var cd2 = await instanceB.TryConsumeCooldownAsync(cdKey, TimeSpan.FromSeconds(30));
        Assert.True(cd1.Allowed);
        Assert.False(cd2.Allowed);
        Assert.True(cd2.FirstThrottleHit);
    }

    [Fact]
    public async Task RedisSignalRBackplaneService_PropagatesAuthCacheInvalidationBetweenTwoInstances()
    {
        var userId = Guid.NewGuid();
        var invalidatedEvent = new TaskCompletionSource<Guid>(TaskCreationOptions.RunContinuationsAsynchronously);

        var receiverInvalidator = new TestAuthInvalidator(id => invalidatedEvent.TrySetResult(id));

        using var providerA = new SharedRedisMultiplexerProvider(RedisEndpointConfig.Parse(_redisConnectionString));
        using var providerB = new SharedRedisMultiplexerProvider(RedisEndpointConfig.Parse(_redisConnectionString));

        using var instanceA = new RedisSignalRBackplaneService(
            _redisConnectionString,
            hubContext: null!,
            NullLogger<RedisSignalRBackplaneService>.Instance,
            sharedConnectionProvider: providerA);

        using var instanceB = new RedisSignalRBackplaneService(
            _redisConnectionString,
            hubContext: null!,
            NullLogger<RedisSignalRBackplaneService>.Instance,
            sharedConnectionProvider: providerB,
            authCacheInvalidator: receiverInvalidator);

        using var cts = new CancellationTokenSource(TimeSpan.FromSeconds(15));
        await instanceB.StartAsync(cts.Token);
        await Task.Delay(300, cts.Token);

        await instanceA.PublishGroupEventAsync(
            "__control__",
            RedisSignalRBackplaneService.ControlInvalidateAuthUserMethod,
            new { userId },
            cts.Token);

        var completed = await Task.WhenAny(invalidatedEvent.Task, Task.Delay(TimeSpan.FromSeconds(5), cts.Token));
        Assert.Equal(invalidatedEvent.Task, completed);
        Assert.Equal(userId, await invalidatedEvent.Task);

        await instanceB.StopAsync(CancellationToken.None);
    }

    private sealed class TestAuthInvalidator : DentalClinic.Core.Application.Interfaces.IAuthValidationCacheInvalidator
    {
        private readonly Action<Guid> _onUserInvalidated;
        public TestAuthInvalidator(Action<Guid> onUserInvalidated) => _onUserInvalidated = onUserInvalidated;
        public void InvalidateUserLocal(Guid userId) => _onUserInvalidated(userId);
        public void InvalidateSessionLocal(Guid userId, Guid sessionId) => _onUserInvalidated(userId);
        public Task InvalidateUserAsync(Guid userId, CancellationToken cancellationToken = default) { _onUserInvalidated(userId); return Task.CompletedTask; }
        public Task InvalidateSessionAsync(Guid userId, Guid sessionId, CancellationToken cancellationToken = default) { _onUserInvalidated(userId); return Task.CompletedTask; }
    }
}
