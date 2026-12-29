using DentalClinic.Core.Application.Interfaces;
using Microsoft.Extensions.Configuration;

namespace DentalClinic.Infrastructure.Storage;

/// <summary>
/// Implementação de armazenamento local para desenvolvimento e produção inicial.
/// Pode ser facilmente substituída por S3 ou Azure Blob Storage implementando IStorageService.
/// </summary>
public class LocalStorageService : IStorageService
{
    private const long DefaultMaxFileSizeBytes = 20L * 1024 * 1024; // 20 MB

    private static readonly HashSet<string> AllowedExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".pdf", ".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".heic", ".tif", ".tiff",
        ".dcm", ".dicom", ".txt", ".md", ".csv", ".json", ".log", ".rtf",
        ".doc", ".docx", ".xls", ".xlsx", ".xml"
    };

    private readonly string _storagePath;
    private readonly string _storageRootWithSep;
    private readonly string _baseUrl;
    private readonly long _maxFileSizeBytes;

    public LocalStorageService(IConfiguration configuration, string? contentRootPath = null)
    {
        var configuredPath = configuration["Storage:LocalPath"];
        var baseDir = !string.IsNullOrWhiteSpace(contentRootPath)
            ? contentRootPath
            : Directory.GetCurrentDirectory();

        var rawPath = !string.IsNullOrWhiteSpace(configuredPath)
            ? configuredPath.Trim()
            : Path.Combine(baseDir, "wwwroot", "uploads");

        _storagePath = Path.GetFullPath(rawPath);
        _storageRootWithSep = _storagePath.EndsWith(Path.DirectorySeparatorChar)
            ? _storagePath
            : _storagePath + Path.DirectorySeparatorChar;
        _baseUrl = (configuration["Storage:BaseUrl"] ?? "/uploads").TrimEnd('/');

        _maxFileSizeBytes = long.TryParse(configuration["Storage:MaxFileSizeBytes"], out var parsedMax) && parsedMax > 0
            ? parsedMax
            : DefaultMaxFileSizeBytes;

        if (!Directory.Exists(_storagePath))
        {
            Directory.CreateDirectory(_storagePath);
        }
    }

    public string StoragePath => _storagePath;

    public async Task<string> UploadFileAsync(Stream fileStream, string fileName, string contentType)
    {
        if (fileStream == null)
            throw new ArgumentNullException(nameof(fileStream));

        var fileExtension = Path.GetExtension(fileName ?? string.Empty)?.Trim().ToLowerInvariant() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(fileExtension) || !AllowedExtensions.Contains(fileExtension))
        {
            throw new InvalidOperationException($"Extensão de arquivo não permitida: '{fileExtension}'.");
        }

        if (fileStream.CanSeek && fileStream.Length > _maxFileSizeBytes)
        {
            throw new InvalidOperationException($"Arquivo excede o limite máximo de {_maxFileSizeBytes / (1024 * 1024)} MB.");
        }

        var uniqueFileName = $"{Guid.NewGuid():N}{fileExtension}";
        var filePath = Path.GetFullPath(Path.Combine(_storagePath, uniqueFileName));
        if (!filePath.StartsWith(_storageRootWithSep, StringComparison.OrdinalIgnoreCase))
        {
            throw new InvalidOperationException("Caminho de destino inválido.");
        }

        try
        {
            await using var stream = new FileStream(filePath, FileMode.CreateNew, FileAccess.Write, FileShare.None, 81920, useAsync: true);
            var buffer = new byte[81920];
            long totalBytes = 0;
            int read;
            while ((read = await fileStream.ReadAsync(buffer.AsMemory(0, buffer.Length))) > 0)
            {
                totalBytes += read;
                if (totalBytes > _maxFileSizeBytes)
                {
                    throw new InvalidOperationException($"Arquivo excede o limite máximo de {_maxFileSizeBytes / (1024 * 1024)} MB.");
                }
                await stream.WriteAsync(buffer.AsMemory(0, read));
            }
        }
        catch
        {
            try
            {
                if (File.Exists(filePath))
                    File.Delete(filePath);
            }
            catch
            {
                // Melhor esforço na limpeza de arquivo parcial
            }
            throw;
        }

        return $"{_baseUrl}/{uniqueFileName}";
    }

    public Task DeleteFileAsync(string fileUrl)
    {
        if (string.IsNullOrWhiteSpace(fileUrl))
            return Task.CompletedTask;

        var trimmed = fileUrl.Trim();
        var slashIdx = trimmed.LastIndexOfAny(new[] { '/', '\\' });
        var fileName = slashIdx >= 0 ? trimmed[(slashIdx + 1)..] : trimmed;

        if (string.IsNullOrWhiteSpace(fileName)
            || fileName.Contains("..", StringComparison.Ordinal)
            || fileName.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
        {
            return Task.CompletedTask;
        }

        var filePath = Path.GetFullPath(Path.Combine(_storagePath, fileName));
        if (!filePath.StartsWith(_storageRootWithSep, StringComparison.OrdinalIgnoreCase))
        {
            return Task.CompletedTask;
        }

        if (File.Exists(filePath))
        {
            File.Delete(filePath);
        }

        return Task.CompletedTask;
    }

    public Task<Stream?> OpenReadAsync(string fileUrl, CancellationToken cancellationToken = default)
    {
        if (string.IsNullOrWhiteSpace(fileUrl))
            return Task.FromResult<Stream?>(null);

        var trimmed = fileUrl.Trim();
        var slashIdx = trimmed.LastIndexOfAny(new[] { '/', '\\' });
        var fileName = slashIdx >= 0 ? trimmed[(slashIdx + 1)..] : trimmed;

        if (string.IsNullOrWhiteSpace(fileName)
            || fileName.Contains("..", StringComparison.Ordinal)
            || fileName.IndexOfAny(Path.GetInvalidFileNameChars()) >= 0)
        {
            return Task.FromResult<Stream?>(null);
        }

        var filePath = Path.GetFullPath(Path.Combine(_storagePath, fileName));
        if (!filePath.StartsWith(_storageRootWithSep, StringComparison.OrdinalIgnoreCase) || !File.Exists(filePath))
        {
            return Task.FromResult<Stream?>(null);
        }

        Stream stream = new FileStream(filePath, FileMode.Open, FileAccess.Read, FileShare.Read, 81920, useAsync: true);
        return Task.FromResult<Stream?>(stream);
    }

    public async Task<bool> CheckHealthAsync(CancellationToken cancellationToken = default)
    {
        try
        {
            Directory.CreateDirectory(_storagePath);
            var probePath = Path.Combine(_storagePath, $".health_probe_{Guid.NewGuid():N}.tmp");
            await File.WriteAllTextAsync(probePath, "ok", cancellationToken);
            if (File.Exists(probePath))
            {
                File.Delete(probePath);
            }
            return true;
        }
        catch
        {
            return false;
        }
    }
}
