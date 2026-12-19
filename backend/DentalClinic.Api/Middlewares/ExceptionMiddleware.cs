using System.Net;
using System.Text.Json;
using DentalClinic.Core.Common;

namespace DentalClinic.Api.Middlewares;

/// <summary>
/// Middleware global para tratamento de exceções.
/// Garante que o sistema nunca retorne um stack trace para o cliente em produção (LGPD/Segurança).
/// </summary>
public class ExceptionMiddleware
{
    private readonly RequestDelegate _next;
    private readonly ILogger<ExceptionMiddleware> _logger;
    private readonly IHostEnvironment _env;

    public ExceptionMiddleware(RequestDelegate next, ILogger<ExceptionMiddleware> logger, IHostEnvironment env)
    {
        _next = next;
        _logger = logger;
        _env = env;
    }

    public async Task InvokeAsync(HttpContext context)
    {
        try
        {
            await _next(context);
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Ocorreu uma exceção não tratada: {Message}", ex.Message);
            await HandleExceptionAsync(context, ex);
        }
    }

    private async Task HandleExceptionAsync(HttpContext context, Exception exception)
    {
        if (context.Response.HasStarted)
        {
            _logger.LogWarning("A resposta HTTP já foi iniciada; não é possível escrever o corpo de erro.");
            return;
        }

        context.Response.ContentType = "application/json";
        context.Response.StatusCode = (int)HttpStatusCode.InternalServerError;

        if (_env.IsDevelopment())
        {
            var root = exception;
            while (root.InnerException != null) root = root.InnerException;
            var devMessage = ReferenceEquals(root, exception)
                ? exception.Message
                : $"{exception.Message} ({root.Message})";
            var response = new { StatusCode = context.Response.StatusCode, Message = devMessage, StackTrace = exception.StackTrace };
            var options = new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
            var json = JsonSerializer.Serialize(response, options);
            await context.Response.WriteAsync(json);
        }
        else
        {
            var response = new { StatusCode = context.Response.StatusCode, Message = "Ocorreu um erro interno no servidor. Por favor, tente novamente mais tarde." };
            var options = new JsonSerializerOptions { PropertyNamingPolicy = JsonNamingPolicy.CamelCase };
            var json = JsonSerializer.Serialize(response, options);
            await context.Response.WriteAsync(json);
        }
    }
}
