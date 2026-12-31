using System.Net;
using System.Security.Claims;
using DentalClinic.Api.Filters;
using DentalClinic.Api.Hubs;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Api.Middlewares;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Application.Services;
using DentalClinic.Core.Domain.Repositories;
using DentalClinic.Infrastructure.Persistence;
using DentalClinic.Infrastructure.Persistence.Repositories;
using DentalClinic.Infrastructure.Security;
using DentalClinic.Infrastructure.Storage;
using Microsoft.AspNetCore.Authentication.JwtBearer;
using Microsoft.AspNetCore.Diagnostics.HealthChecks;
using Microsoft.AspNetCore.HttpOverrides;
using Microsoft.EntityFrameworkCore;
using Microsoft.IdentityModel.Tokens;
using Microsoft.OpenApi.Models;
using Npgsql;
using Serilog;
using Serilog.Formatting.Compact;

var builder = WebApplication.CreateBuilder(args);

// 0. Logs estruturados com Serilog (enriquecimento por RequestId/TraceId via LogContext)
builder.Host.UseSerilog((context, services, configuration) =>
{
    configuration
        .ReadFrom.Configuration(context.Configuration)
        .ReadFrom.Services(services)
        .Enrich.FromLogContext()
        .WriteTo.Console(new RenderedCompactJsonFormatter());

    var logFilePath = context.Configuration["Logging:FilePath"];
    if (!string.IsNullOrWhiteSpace(logFilePath))
    {
        configuration.WriteTo.File(new RenderedCompactJsonFormatter(), logFilePath.Trim(), rollingInterval: RollingInterval.Day, retainedFileCountLimit: 30);
    }
});

// 1. Configuração do Banco de Dados com suporte a JSONB (trata CONNECTION_STRING vazia - HIGH-03)
var connectionString = JwtKeyResolver.ResolveConnectionString(builder.Configuration);
if (string.IsNullOrWhiteSpace(connectionString))
{
    throw new InvalidOperationException("ConnectionStrings:DefaultConnection (ou variável CONNECTION_STRING) não configurada.");
}

var dataSourceBuilder = new NpgsqlDataSourceBuilder(connectionString);
dataSourceBuilder.EnableDynamicJson();
var dataSource = dataSourceBuilder.Build();
builder.Services.AddSingleton(dataSource);

builder.Services.AddDbContext<ApplicationDbContext>(options =>
    options.UseNpgsql(dataSource, npgsql => npgsql.EnableRetryOnFailure(maxRetryCount: 3)));

builder.Services.AddMemoryCache(options => options.SizeLimit = 32);

// 2. Injeção de Dependências
builder.Services.AddScoped<IUserRepository, UserRepository>();
builder.Services.AddScoped<IPatientRepository, PatientRepository>();
builder.Services.AddScoped<IAppointmentRepository, AppointmentRepository>();
builder.Services.AddScoped<IClinicRepository, ClinicRepository>();
builder.Services.AddScoped<IProntuarioRepository, ProntuarioRepository>();
builder.Services.AddScoped<ITreatmentPlanRepository, TreatmentPlanRepository>();
builder.Services.AddScoped<IUserSessionRepository, UserSessionRepository>();
builder.Services.AddScoped<IReportRepository, ReportRepository>();
builder.Services.AddScoped<IWaitListRepository, WaitListRepository>();
builder.Services.AddScoped<INotificationRepository, NotificationRepository>();
builder.Services.AddScoped<IAnexoRepository, AnexoRepository>();
builder.Services.AddScoped<IPatientChangeLogRepository, PatientChangeLogRepository>();
builder.Services.AddScoped<ILogAuditoriaRepository, LogAuditoriaRepository>();
builder.Services.AddScoped<IProcedureRepository, ProcedureRepository>();
builder.Services.AddScoped<IAcademicRepository, AcademicRepository>();

builder.Services.AddScoped<IPasswordHasher, PasswordHasher>();
builder.Services.AddScoped<ITokenService>(sp =>
    new TokenService(sp.GetRequiredService<IConfiguration>(), builder.Environment.IsDevelopment()));
builder.Services.AddScoped<IAuthService, AuthService>();
builder.Services.AddScoped<IAppointmentService, AppointmentService>();

// Storage configurável: Local (padrão) ou S3/MinIO
var storageProvider = (builder.Configuration["Storage:Provider"] ?? "Local").Trim();
if (string.Equals(storageProvider, "S3", StringComparison.OrdinalIgnoreCase) ||
    string.Equals(storageProvider, "MinIO", StringComparison.OrdinalIgnoreCase))
{
    builder.Services.AddSingleton<IStorageService>(sp =>
        new S3CompatibleStorageService(sp.GetRequiredService<IConfiguration>()));
}
else
{
    builder.Services.AddSingleton<IStorageService>(sp =>
        new LocalStorageService(sp.GetRequiredService<IConfiguration>(), builder.Environment.ContentRootPath));
}

// Rate Limiting, Backplane SignalR e Validação JWT segura (InMemory ou Redis multiplexado compartilhado)
var redisConnStr = builder.Configuration["Redis:ConnectionString"]?.Trim();
var inMemoryRateLimiter = new InMemoryRateLimitStore();
builder.Services.AddSingleton(inMemoryRateLimiter);
builder.Services.AddSingleton<IAppointmentBookingLockProvider>(_ => AppointmentBookingLocks.DefaultProvider);

if (!string.IsNullOrWhiteSpace(redisConnStr))
{
    var redisRateOptions = new RedisRateLimitOptions
    {
        EstimatedReplicas = builder.Configuration.GetValue<int>("Redis:EstimatedReplicas", 2),
        CircuitBreakSeconds = builder.Configuration.GetValue<int>("Redis:CircuitBreakSeconds", 30),
        FailureThreshold = builder.Configuration.GetValue<int>("Redis:FailureThreshold", 3),
        FailClosedOnSensitiveAuth = builder.Configuration.GetValue<bool>("Redis:FailClosedOnSensitiveAuth", false),
        ConnectTimeoutMs = builder.Configuration.GetValue<int>("Redis:ConnectTimeoutMs", 1500),
    };
    var sharedRedisProvider = new SharedRedisMultiplexerProvider(
        RedisEndpointConfig.Parse(redisConnStr),
        redisRateOptions.ConnectTimeoutMs);
    builder.Services.AddSingleton(sharedRedisProvider);
    builder.Services.AddSingleton<IRateLimitStore>(sp =>
        new RedisRateLimitStore(
            redisConnStr,
            sp.GetRequiredService<InMemoryRateLimitStore>(),
            sp.GetService<ILogger<RedisRateLimitStore>>(),
            options: redisRateOptions,
            sharedConnectionProvider: sp.GetRequiredService<SharedRedisMultiplexerProvider>()));
    builder.Services.AddSingleton<AuthTokenValidationService>(sp =>
        new AuthTokenValidationService(
            TimeSpan.FromSeconds(Math.Clamp(sp.GetRequiredService<IConfiguration>().GetValue<int>("Jwt:ValidationCacheSeconds", 15), 0, 60)),
            busResolver: () => sp.GetService<IDistributedRealtimeBus>(),
            rateLimitStoreResolver: () => sp.GetService<IRateLimitStore>()));
    builder.Services.AddSingleton<IAuthTokenValidationService>(sp => sp.GetRequiredService<AuthTokenValidationService>());
    builder.Services.AddSingleton<IAuthValidationCacheInvalidator>(sp => sp.GetRequiredService<AuthTokenValidationService>());
    builder.Services.AddSingleton(sp =>
        new RedisSignalRBackplaneService(
            redisConnStr,
            sp.GetRequiredService<Microsoft.AspNetCore.SignalR.IHubContext<ClinicHub>>(),
            sp.GetRequiredService<ILogger<RedisSignalRBackplaneService>>(),
            sharedConnectionProvider: sp.GetRequiredService<SharedRedisMultiplexerProvider>(),
            authCacheInvalidator: sp.GetRequiredService<IAuthValidationCacheInvalidator>()));
    builder.Services.AddSingleton<IDistributedRealtimeBus>(sp => sp.GetRequiredService<RedisSignalRBackplaneService>());
    builder.Services.AddHostedService(sp => sp.GetRequiredService<RedisSignalRBackplaneService>());
}
else
{
    builder.Services.AddSingleton<IRateLimitStore>(inMemoryRateLimiter);
    builder.Services.AddSingleton<IDistributedRealtimeBus, NoOpDistributedRealtimeBus>();
    builder.Services.AddSingleton<AuthTokenValidationService>(sp =>
        new AuthTokenValidationService(
            TimeSpan.FromSeconds(Math.Clamp(sp.GetRequiredService<IConfiguration>().GetValue<int>("Jwt:ValidationCacheSeconds", 15), 0, 60)),
            busResolver: () => sp.GetService<IDistributedRealtimeBus>(),
            rateLimitStoreResolver: () => sp.GetService<IRateLimitStore>()));
    builder.Services.AddSingleton<IAuthTokenValidationService>(sp => sp.GetRequiredService<AuthTokenValidationService>());
    builder.Services.AddSingleton<IAuthValidationCacheInvalidator>(sp => sp.GetRequiredService<AuthTokenValidationService>());
}

// Auditoria resiliente com retry controlado + Outbox durável em disco com trava inter-processo (2.3)
builder.Services.AddSingleton<IAuditPersistenceService, ResilientAuditService>();
builder.Services.AddHostedService<AuditOutboxBackgroundService>();

// Health Checks (/health/live e /health/ready)
var healthChecksBuilder = builder.Services.AddHealthChecks()
    .AddCheck<DatabaseHealthCheck>("postgresql", tags: new[] { "ready" })
    .AddCheck<StorageHealthCheck>("storage", tags: new[] { "ready" })
    .AddCheck<AuditPipelineHealthCheck>("audit", tags: new[] { "ready" });
if (!string.IsNullOrWhiteSpace(redisConnStr))
{
    healthChecksBuilder.AddCheck<RedisHealthCheck>("redis", tags: new[] { "ready" });
}

// Forwarded Headers confiáveis (somente proxies/redes CIDR explicitamente configurados - HIGH-06, HIGH-11, 2.5)
builder.Services.Configure<ForwardedHeadersOptions>(options =>
{
    options.ForwardedHeaders = ForwardedHeaders.XForwardedFor | ForwardedHeaders.XForwardedProto;
    options.ForwardLimit = 1;
    var knownProxies = builder.Configuration.GetSection("ForwardedHeaders:KnownProxies").Get<string[]>() ?? Array.Empty<string>();
    foreach (var proxy in knownProxies)
    {
        if (IPAddress.TryParse(proxy?.Trim(), out var ip))
        {
            options.KnownProxies.Add(ip);
        }
    }

    var knownNetworks = builder.Configuration.GetSection("ForwardedHeaders:KnownNetworks").Get<string[]>() ?? Array.Empty<string>();
    foreach (var cidr in knownNetworks)
    {
        var parts = cidr?.Trim().Split('/', StringSplitOptions.RemoveEmptyEntries);
        if (parts is { Length: 2 } &&
            IPAddress.TryParse(parts[0].Trim(), out var prefixIp) &&
            int.TryParse(parts[1].Trim(), out var prefixLen) &&
            prefixLen >= 0 &&
            prefixLen <= (prefixIp.AddressFamily == System.Net.Sockets.AddressFamily.InterNetwork ? 32 : 128))
        {
            options.KnownNetworks.Add(new Microsoft.AspNetCore.HttpOverrides.IPNetwork(prefixIp, prefixLen));
        }
    }
});

builder.Services.AddSignalR(options =>
{
    // Acomoda payloads clínicos de até 64 KB (ClinicHub.MaxOdontogramPayloadBytes) + envelope JSON do SignalR
    options.MaximumReceiveMessageSize = 96 * 1024;
});
builder.Services.AddSingleton<Microsoft.AspNetCore.Authorization.IAuthorizationMiddlewareResultHandler, SecurityAuditAuthorizationHandler>();

builder.Services.AddControllers(options =>
{
    options.Filters.Add<AuditFilter>();
}).AddJsonOptions(options =>
{
    options.JsonSerializerOptions.ReferenceHandler = System.Text.Json.Serialization.ReferenceHandler.IgnoreCycles;
    options.JsonSerializerOptions.PropertyNamingPolicy = System.Text.Json.JsonNamingPolicy.CamelCase;
});

// 3. Configuração JWT via JwtKeyResolver compartilhado (elimina divergência e segredo hardcoded - CRIT-06, HIGH-03)
var jwtSettings = builder.Configuration.GetSection("Jwt");
var key = JwtKeyResolver.ResolveJwtKeyBytes(builder.Configuration, builder.Environment.IsDevelopment());

builder.Services.AddAuthentication(x =>
{
    x.DefaultAuthenticateScheme = JwtBearerDefaults.AuthenticationScheme;
    x.DefaultChallengeScheme = JwtBearerDefaults.AuthenticationScheme;
})
.AddJwtBearer(x =>
{
    x.RequireHttpsMetadata = !builder.Environment.IsDevelopment();
    x.SaveToken = true;
    x.TokenValidationParameters = new TokenValidationParameters
    {
        ValidateIssuerSigningKey = true,
        IssuerSigningKey = new SymmetricSecurityKey(key),
        ValidateIssuer = true,
        ValidIssuer = jwtSettings["Issuer"],
        ValidateAudience = true,
        ValidAudience = jwtSettings["Audience"],
        ValidateLifetime = true,
        ClockSkew = TimeSpan.Zero
    };
    x.Events = new JwtBearerEvents
    {
        OnMessageReceived = context =>
        {
            var accessToken = context.Request.Query["access_token"];
            var path = context.HttpContext.Request.Path;
            if (!string.IsNullOrEmpty(accessToken) && path.StartsWithSegments("/hubs/clinic"))
            {
                context.Token = accessToken;
            }
            return Task.CompletedTask;
        },
        OnTokenValidated = async context =>
        {
            // Valida status ativo, revogação de sessão e sincronia de perfis com projeção leve
            // e cache seguro de curta duração invalidado imediatamente em revogação/alteração (HIGH-03 / 3.7)
            var validator = context.HttpContext.RequestServices.GetService<IAuthTokenValidationService>();
            if (validator != null && context.Principal != null)
            {
                var validation = await validator.ValidateAsync(
                    context.Principal,
                    context.HttpContext.RequestServices,
                    context.HttpContext.RequestAborted);
                if (!validation.IsValid)
                {
                    context.Fail(validation.FailureReason ?? "Sessão inválida.");
                    return;
                }
                context.HttpContext.Items[AuthTokenValidationService.MustChangePasswordItemKey] = validation.MustChangePassword;
                return;
            }

            var userIdRaw = context.Principal?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
            if (!Guid.TryParse(userIdRaw, out var userId) || userId == Guid.Empty)
            {
                context.Fail("Token sem identificador de usuário válido.");
                return;
            }

            var userRepo = context.HttpContext.RequestServices.GetService<IUserRepository>();
            var sessionRepo = context.HttpContext.RequestServices.GetService<IUserSessionRepository>();
            if (userRepo == null) return;

            var user = await userRepo.GetByIdAsync(userId);
            if (user == null || !user.IsActive)
            {
                context.Fail("Usuário inativo ou inexistente.");
                return;
            }

            var tokenRoles = context.Principal!.FindAll(ClaimTypes.Role)
                .Select(c => c.Value)
                .ToHashSet(StringComparer.OrdinalIgnoreCase);
            var currentRoles = (user.Roles != null && user.Roles.Count > 0
                    ? user.Roles
                    : new List<DentalClinic.Core.Domain.Entities.UserRole> { user.Role })
                .Select(r => r.ToString())
                .ToHashSet(StringComparer.OrdinalIgnoreCase);

            if (!tokenRoles.SetEquals(currentRoles))
            {
                context.Fail("Permissões do usuário foram alteradas. Faça login novamente.");
                return;
            }

            if (sessionRepo != null)
            {
                var sidRaw = context.Principal!.FindFirst(System.IdentityModel.Tokens.Jwt.JwtRegisteredClaimNames.Sid)?.Value
                    ?? context.Principal!.FindFirst("sid")?.Value;

                bool sessionValid;
                if (!string.IsNullOrWhiteSpace(sidRaw))
                {
                    sessionValid = Guid.TryParse(sidRaw, out var sid)
                        && sid != Guid.Empty
                        && await sessionRepo.IsSessionActiveAsync(sid, userId);
                }
                else
                {
                    sessionValid = await sessionRepo.HasActiveSessionAsync(userId);
                }

                if (!sessionValid)
                {
                    context.Fail("Sessão revogada ou expirada.");
                    return;
                }
            }

            context.HttpContext.Items[AuthTokenValidationService.MustChangePasswordItemKey] = user.MustChangePassword;
        }
    };
});

// 4. CORS configurável (valida IPs RFC1918 reais em Dev em vez de prefixo string - HIGH-08)
var allowedOrigins = builder.Configuration.GetSection("Cors:AllowedOrigins").Get<string[]>() ?? Array.Empty<string>();
var allowLanInDev = builder.Configuration.GetValue<bool>("Cors:AllowPrivateLanInDev", true);

static bool IsSafeDevOrigin(string origin, bool allowPrivateLan)
{
    if (!Uri.TryCreate(origin, UriKind.Absolute, out var uri)) return false;
    if (uri.Scheme is not ("http" or "https")) return false;
    if (uri.IsLoopback) return true;
    if (!allowPrivateLan) return false;

    if (!IPAddress.TryParse(uri.Host, out var ip)) return false;
    if (ip.IsIPv4MappedToIPv6) ip = ip.MapToIPv4();
    if (ip.AddressFamily != System.Net.Sockets.AddressFamily.InterNetwork) return false;

    var bytes = ip.GetAddressBytes();
    // Permite somente redes locais típicas de clínica (192.168.0.0/16 e 172.16.0.0/12), não 10.0.0.0/8 amplo
    return (bytes[0] == 192 && bytes[1] == 168)
           || (bytes[0] == 172 && bytes[1] >= 16 && bytes[1] <= 31);
}

builder.Services.AddCors(options =>
{
    options.AddPolicy("AllowFlutter", policy =>
    {
        if (allowedOrigins.Length > 0)
        {
            policy.WithOrigins(allowedOrigins)
                .AllowAnyMethod()
                .AllowAnyHeader()
                .WithExposedHeaders("X-Total-Count", "X-Page", "X-Page-Size", RequestCorrelationMiddleware.HeaderName)
                .AllowCredentials();
        }
        else if (builder.Environment.IsDevelopment())
        {
            policy.SetIsOriginAllowed(origin => IsSafeDevOrigin(origin, allowLanInDev))
                .AllowAnyMethod()
                .AllowAnyHeader()
                .WithExposedHeaders("X-Total-Count", "X-Page", "X-Page-Size", RequestCorrelationMiddleware.HeaderName)
                .AllowCredentials();
        }
        else
        {
            policy.WithOrigins("https://localhost")
                .AllowAnyMethod()
                .AllowAnyHeader()
                .WithExposedHeaders("X-Total-Count", "X-Page", "X-Page-Size", RequestCorrelationMiddleware.HeaderName);
        }
    });
});

builder.Services.AddEndpointsApiExplorer();
builder.Services.AddSwaggerGen(c =>
{
    c.SwaggerDoc("v1", new OpenApiInfo { Title = "SIGOdonto API", Version = "v1" });
    c.AddSecurityDefinition("Bearer", new OpenApiSecurityScheme
    {
        Description = "JWT Authorization header. Example: \"Bearer {token}\"",
        Name = "Authorization",
        In = ParameterLocation.Header,
        Type = SecuritySchemeType.ApiKey,
        Scheme = "Bearer"
    });
    c.AddSecurityRequirement(new OpenApiSecurityRequirement
    {
        {
            new OpenApiSecurityScheme
            {
                Reference = new OpenApiReference { Type = ReferenceType.SecurityScheme, Id = "Bearer" }
            },
            Array.Empty<string>()
        }
    });
});

var app = builder.Build();
AppointmentBookingLocks.ConfigurePostgreSqlDataSource(
    dataSource,
    app.Services.GetRequiredService<ILoggerFactory>().CreateLogger("AppointmentBookingLocks"));
ClinicHub.ConfigureDistributedBus(app.Services.GetRequiredService<IDistributedRealtimeBus>());

app.UseForwardedHeaders();
app.UseMiddleware<RequestCorrelationMiddleware>();
app.UseMiddleware<ProductionHttpsAndSecurityHeadersMiddleware>();
app.UseMiddleware<ExceptionMiddleware>();

if (app.Environment.IsDevelopment())
{
    app.UseSwagger();
    app.UseSwaggerUI(c =>
    {
        c.SwaggerEndpoint("/swagger/v1/swagger.json", "SIGOdonto API V1");
    });
}

// Garante existência da pasta de uploads quando usando storage local
if (!string.Equals(storageProvider, "S3", StringComparison.OrdinalIgnoreCase) &&
    !string.Equals(storageProvider, "MinIO", StringComparison.OrdinalIgnoreCase))
{
    var configuredUploadsDir = builder.Configuration["Storage:LocalPath"];
    var uploadsDir = string.IsNullOrWhiteSpace(configuredUploadsDir)
        ? Path.Combine(builder.Environment.ContentRootPath, "wwwroot", "uploads")
        : configuredUploadsDir.Trim();
    Directory.CreateDirectory(uploadsDir);
}

app.UseCors("AllowFlutter");
app.UseAuthentication();
app.UseAuthorization();
app.UseMiddleware<PasswordChangeEnforcementMiddleware>();

// Health Checks públicos para orchestrators/load balancers
app.MapHealthChecks("/health/live", new HealthCheckOptions
{
    Predicate = _ => false,
    ResponseWriter = HealthCheckResponseWriter.WriteJsonResponseAsync
}).AllowAnonymous();

app.MapHealthChecks("/health/ready", new HealthCheckOptions
{
    Predicate = check => check.Tags.Contains("ready"),
    ResponseWriter = HealthCheckResponseWriter.WriteJsonResponseAsync
}).AllowAnonymous();

app.MapControllers();
app.MapHub<ClinicHub>("/hubs/clinic");

// 5. Inicialização do Banco de Dados (DDL idempotente, migrações legadas e seed seguro)
await DatabaseBootstrap.InitializeAsync(app);

app.Run();
