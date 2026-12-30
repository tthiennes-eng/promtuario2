using System.Text.Json;

namespace DentalClinic.Api.Middlewares;

/// <summary>
/// Middleware de segurança de transporte e cabeçalhos defensivos (2.5):
/// - Aplica cabeçalhos HTTP de segurança em todas as respostas (nosniff, X-Frame-Options, Referrer-Policy).
/// - Em produção (quando <c>Security:EnforceHttpsInProduction</c> está ativo, padrão <c>true</c> fora de Development),
///   exige <see cref="HttpRequest.IsHttps"/> (seja TLS direto ou via proxy reverso confiável validado por ForwardedHeaders),
///   mantendo <c>/health/live</c> e <c>/health/ready</c> acessíveis para sondas internas do orquestrador.
/// - Preserva integralmente o ambiente de desenvolvimento local em HTTP (porta 5000).
/// </summary>
public sealed class ProductionHttpsAndSecurityHeadersMiddleware
{
    private readonly RequestDelegate _next;
    private readonly bool _enforceHttps;
    private readonly bool _enableHsts;
    private readonly bool _redirectGetToHttps;
    private readonly int? _httpsRedirectPort;
    private readonly string? _canonicalHttpsHost;
    private readonly bool _hasExplicitAllowedHosts;

    public ProductionHttpsAndSecurityHeadersMiddleware(
        RequestDelegate next,
        IConfiguration configuration,
        IHostEnvironment environment)
        : this(
            next,
            enforceHttps: !environment.IsDevelopment() &&
                          configuration.GetValue<bool>("Security:EnforceHttpsInProduction", true),
            enableHsts: !environment.IsDevelopment() &&
                        configuration.GetValue<bool>("Security:EnableHsts", true),
            redirectGetToHttps: configuration.GetValue<bool>("Security:RedirectHttpGetToHttps", false),
            httpsRedirectPort: configuration.GetValue<int?>("Security:HttpsRedirectPort"),
            canonicalHttpsHost: configuration["Security:CanonicalHttpsHost"],
            hasExplicitAllowedHosts: HasExplicitAllowedHostsConfig(configuration["AllowedHosts"]))
    {
    }

    public ProductionHttpsAndSecurityHeadersMiddleware(
        RequestDelegate next,
        bool enforceHttps,
        bool enableHsts,
        bool redirectGetToHttps = false,
        int? httpsRedirectPort = null,
        string? canonicalHttpsHost = null,
        bool hasExplicitAllowedHosts = false)
    {
        _next = next;
        _enforceHttps = enforceHttps;
        _enableHsts = enableHsts;
        _redirectGetToHttps = redirectGetToHttps;
        _httpsRedirectPort = httpsRedirectPort is > 0 and <= 65535 ? httpsRedirectPort : null;
        _canonicalHttpsHost = NormalizeSafeHost(canonicalHttpsHost);
        _hasExplicitAllowedHosts = hasExplicitAllowedHosts;
    }

    private static bool HasExplicitAllowedHostsConfig(string? allowedHosts)
    {
        if (string.IsNullOrWhiteSpace(allowedHosts)) return false;
        var tokens = allowedHosts.Split(';', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
        return tokens.Length > 0 && tokens.All(t => t != "*");
    }

    private static string? NormalizeSafeHost(string? rawHost)
    {
        if (string.IsNullOrWhiteSpace(rawHost)) return null;
        var trimmed = rawHost.Trim();
        if (trimmed.Contains('/') || trimmed.Contains('\\') || trimmed.Contains('@') || trimmed.Any(char.IsWhiteSpace))
            return null;
        return trimmed.Contains(':') && !trimmed.StartsWith('[')
            ? $"[{trimmed}]"
            : trimmed;
    }

    public async Task InvokeAsync(HttpContext context)
    {
        context.Response.OnStarting(() =>
        {
            var headers = context.Response.Headers;
            headers.TryAdd("X-Content-Type-Options", "nosniff");
            headers.TryAdd("X-Frame-Options", "DENY");
            headers.TryAdd("Referrer-Policy", "no-referrer");
            if (_enableHsts && context.Request.IsHttps)
            {
                headers.TryAdd("Strict-Transport-Security", "max-age=31536000; includeSubDomains");
            }
            return Task.CompletedTask;
        });

        if (_enforceHttps && !context.Request.IsHttps && !IsHealthProbePath(context.Request.Path))
        {
            var method = context.Request.Method;
            if (_redirectGetToHttps && (HttpMethods.IsGet(method) || HttpMethods.IsHead(method)))
            {
                // Só redireciona para host confiável (CanonicalHttpsHost ou AllowedHosts restrito),
                // prevenindo Open Redirect por Host Header Injection quando AllowedHosts == "*".
                var safeHost = _canonicalHttpsHost
                    ?? (_hasExplicitAllowedHosts && context.Request.Host.HasValue
                        ? NormalizeSafeHost(context.Request.Host.Host)
                        : null);

                if (safeHost != null)
                {
                    var portPart = _httpsRedirectPort.HasValue && _httpsRedirectPort.Value != 443
                        ? $":{_httpsRedirectPort.Value}"
                        : string.Empty;
                    var target = $"https://{safeHost}{portPart}{context.Request.PathBase}{context.Request.Path}{context.Request.QueryString}";
                    context.Response.StatusCode = StatusCodes.Status308PermanentRedirect;
                    context.Response.Headers.Location = target;
                    return;
                }
            }

            context.Response.StatusCode = StatusCodes.Status426UpgradeRequired;
            context.Response.Headers.Upgrade = "TLS/1.2";
            context.Response.ContentType = "application/json; charset=utf-8";
            await context.Response.WriteAsync(JsonSerializer.Serialize(new
            {
                message = "Conexão HTTPS obrigatória neste ambiente. Configure TLS direto ou proxy reverso confiável."
            }));
            return;
        }

        await _next(context);
    }

    public static bool IsHealthProbePath(PathString path) =>
        path.StartsWithSegments("/health/live", StringComparison.OrdinalIgnoreCase) ||
        path.StartsWithSegments("/health/ready", StringComparison.OrdinalIgnoreCase);
}
