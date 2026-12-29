using System.Diagnostics;
using Serilog.Context;

namespace DentalClinic.Api.Middlewares;

/// <summary>
/// Middleware de correlação e observabilidade:
/// garante cabeçalho X-Request-Id em todas as requisições/respostas,
/// propaga W3C TraceId (compatível com OpenTelemetry) e enriquece o contexto estruturado do Serilog.
/// </summary>
public sealed class RequestCorrelationMiddleware
{
    public const string HeaderName = "X-Request-Id";
    private static readonly ActivitySource ActivitySource = new("DentalClinic.Api");

    private readonly RequestDelegate _next;
    private readonly ILogger<RequestCorrelationMiddleware> _logger;

    public RequestCorrelationMiddleware(RequestDelegate next, ILogger<RequestCorrelationMiddleware> logger)
    {
        _next = next;
        _logger = logger;
    }

    public async Task InvokeAsync(HttpContext context)
    {
        var incomingId = context.Request.Headers[HeaderName].FirstOrDefault()?.Trim();
        var requestId = IsSafeRequestId(incomingId) ? incomingId! : Guid.NewGuid().ToString("N");

        context.TraceIdentifier = requestId;
        context.Items["RequestId"] = requestId;
        context.Response.Headers[HeaderName] = requestId;
        context.Response.OnStarting(() =>
        {
            context.Response.Headers[HeaderName] = requestId;
            return Task.CompletedTask;
        });

        using var activity = Activity.Current == null
            ? ActivitySource.StartActivity($"{context.Request.Method} {context.Request.Path}", ActivityKind.Server)
            : null;
        var traceId = Activity.Current?.TraceId.ToString() ?? requestId;
        Activity.Current?.SetTag("http.request_id", requestId);

        using (LogContext.PushProperty("RequestId", requestId))
        using (LogContext.PushProperty("TraceId", traceId))
        using (_logger.BeginScope(new Dictionary<string, object>
        {
            ["RequestId"] = requestId,
            ["TraceId"] = traceId
        }))
        {
            var sw = Stopwatch.StartNew();
            await _next(context);
            sw.Stop();

            if (!context.Request.Path.StartsWithSegments("/health", StringComparison.OrdinalIgnoreCase))
            {
                _logger.LogInformation(
                    "HTTP {Method} {Path} responded {StatusCode} in {ElapsedMs}ms (RequestId: {RequestId})",
                    context.Request.Method,
                    context.Request.Path.Value,
                    context.Response.StatusCode,
                    sw.ElapsedMilliseconds,
                    requestId);
            }
        }
    }

    private static bool IsSafeRequestId(string? value)
    {
        if (string.IsNullOrWhiteSpace(value) || value.Length > 64)
            return false;
        foreach (var ch in value)
        {
            if (!(char.IsLetterOrDigit(ch) || ch == '-' || ch == '_' || ch == '.'))
                return false;
        }
        return true;
    }
}
