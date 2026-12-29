using System.Globalization;
using System.Net;
using System.Net.Http.Headers;
using System.Security.Cryptography;
using System.Text;
using DentalClinic.Core.Application.Interfaces;
using Microsoft.Extensions.Configuration;

namespace DentalClinic.Infrastructure.Storage;

/// <summary>
/// Implementação de IStorageService compatível com AWS S3 e MinIO usando assinatura AWS Signature V4
/// sobre HttpClient padrão (sem dependências externas pesadas).
/// </summary>
public sealed class S3CompatibleStorageService : IStorageService
{
    private const long DefaultMaxFileSizeBytes = 20L * 1024 * 1024; // 20 MB

    private static readonly HashSet<string> AllowedExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".pdf", ".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".heic", ".tif", ".tiff",
        ".dcm", ".dicom", ".txt", ".md", ".csv", ".json", ".log", ".rtf",
        ".doc", ".docx", ".xls", ".xlsx", ".xml"
    };

    private readonly HttpClient _httpClient;
    private readonly Uri _endpointUri;
    private readonly string _bucket;
    private readonly string _region;
    private readonly string _accessKey;
    private readonly string _secretKey;
    private readonly string _keyPrefix;
    private readonly bool _forcePathStyle;
    private readonly long _maxFileSizeBytes;

    public S3CompatibleStorageService(IConfiguration configuration, HttpClient? httpClient = null)
    {
        var endpoint = configuration["Storage:S3:Endpoint"]?.Trim();
        _bucket = configuration["Storage:S3:Bucket"]?.Trim() ?? string.Empty;
        _region = string.IsNullOrWhiteSpace(configuration["Storage:S3:Region"])
            ? "us-east-1"
            : configuration["Storage:S3:Region"]!.Trim();
        _accessKey = configuration["Storage:S3:AccessKey"]?.Trim() ?? string.Empty;
        _secretKey = configuration["Storage:S3:SecretKey"]?.Trim() ?? string.Empty;
        _keyPrefix = (configuration["Storage:S3:KeyPrefix"] ?? "anexos").Trim().Trim('/');
        _forcePathStyle = !bool.TryParse(configuration["Storage:S3:ForcePathStyle"], out var pathStyle) || pathStyle;

        if (string.IsNullOrWhiteSpace(endpoint) || !Uri.TryCreate(endpoint, UriKind.Absolute, out var parsedEndpoint))
            throw new InvalidOperationException("Storage:S3:Endpoint deve ser uma URL absoluta válida (ex.: https://minio.clinica.local:9000).");
        if (string.IsNullOrWhiteSpace(_bucket))
            throw new InvalidOperationException("Storage:S3:Bucket é obrigatório quando Storage:Provider é S3/MinIO.");
        if (string.IsNullOrWhiteSpace(_accessKey) || string.IsNullOrWhiteSpace(_secretKey))
            throw new InvalidOperationException("Storage:S3:AccessKey e Storage:S3:SecretKey são obrigatórios.");

        _endpointUri = parsedEndpoint;
        _maxFileSizeBytes = long.TryParse(configuration["Storage:MaxFileSizeBytes"], out var parsedMax) && parsedMax > 0
            ? parsedMax
            : DefaultMaxFileSizeBytes;

        _httpClient = httpClient ?? new HttpClient { Timeout = TimeSpan.FromSeconds(30) };
    }

    public async Task<string> UploadFileAsync(Stream fileStream, string fileName, string contentType)
    {
        if (fileStream == null)
            throw new ArgumentNullException(nameof(fileStream));

        var fileExtension = Path.GetExtension(fileName ?? string.Empty)?.Trim().ToLowerInvariant() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(fileExtension) || !AllowedExtensions.Contains(fileExtension))
            throw new InvalidOperationException($"Extensão de arquivo não permitida: '{fileExtension}'.");

        using var buffer = new MemoryStream();
        var chunk = new byte[81920];
        int read;
        while ((read = await fileStream.ReadAsync(chunk.AsMemory(0, chunk.Length))) > 0)
        {
            if (buffer.Length + read > _maxFileSizeBytes)
                throw new InvalidOperationException($"Arquivo excede o limite máximo de {_maxFileSizeBytes / (1024 * 1024)} MB.");
            await buffer.WriteAsync(chunk.AsMemory(0, read));
        }

        var payload = buffer.ToArray();
        var objectName = $"{Guid.NewGuid():N}{fileExtension}";
        var objectKey = string.IsNullOrEmpty(_keyPrefix) ? objectName : $"{_keyPrefix}/{objectName}";

        var requestUri = BuildObjectUri(objectKey);
        using var request = new HttpRequestMessage(HttpMethod.Put, requestUri)
        {
            Content = new ByteArrayContent(payload)
        };
        request.Content.Headers.ContentType =
            MediaTypeHeaderValue.TryParse(contentType, out var parsedContentType)
                ? parsedContentType
                : new MediaTypeHeaderValue("application/octet-stream");

        SignRequestV4(request, payload, DateTime.UtcNow);
        using var response = await _httpClient.SendAsync(request);
        if (!response.IsSuccessStatusCode)
        {
            throw new InvalidOperationException($"Falha ao enviar arquivo ao storage S3/MinIO (HTTP {(int)response.StatusCode}).");
        }

        return $"s3://{_bucket}/{objectKey}";
    }

    public async Task DeleteFileAsync(string fileUrl)
    {
        var objectKey = ExtractObjectKey(fileUrl);
        if (string.IsNullOrWhiteSpace(objectKey))
            return;

        var requestUri = BuildObjectUri(objectKey);
        using var request = new HttpRequestMessage(HttpMethod.Delete, requestUri);
        SignRequestV4(request, Array.Empty<byte>(), DateTime.UtcNow);
        using var response = await _httpClient.SendAsync(request);
        if (!response.IsSuccessStatusCode && response.StatusCode != HttpStatusCode.NotFound)
        {
            throw new InvalidOperationException($"Falha ao remover objeto do storage S3/MinIO (HTTP {(int)response.StatusCode}).");
        }
    }

    public async Task<Stream?> OpenReadAsync(string fileUrl, CancellationToken cancellationToken = default)
    {
        var objectKey = ExtractObjectKey(fileUrl);
        if (string.IsNullOrWhiteSpace(objectKey))
            return null;

        var requestUri = BuildObjectUri(objectKey);
        using var request = new HttpRequestMessage(HttpMethod.Get, requestUri);
        SignRequestV4(request, Array.Empty<byte>(), DateTime.UtcNow);
        var response = await _httpClient.SendAsync(request, HttpCompletionOption.ResponseHeadersRead, cancellationToken);
        if (response.StatusCode == HttpStatusCode.NotFound)
        {
            response.Dispose();
            return null;
        }
        if (!response.IsSuccessStatusCode)
        {
            response.Dispose();
            throw new InvalidOperationException($"Falha ao ler objeto do storage S3/MinIO (HTTP {(int)response.StatusCode}).");
        }

        var contentStream = await response.Content.ReadAsStreamAsync(cancellationToken);
        return new ResponseOwningStream(contentStream, response);
    }

    public async Task<bool> CheckHealthAsync(CancellationToken cancellationToken = default)
    {
        try
        {
            var bucketUri = BuildObjectUri(string.Empty);
            using var request = new HttpRequestMessage(HttpMethod.Head, bucketUri);
            SignRequestV4(request, Array.Empty<byte>(), DateTime.UtcNow);
            using var response = await _httpClient.SendAsync(request, cancellationToken);
            return response.IsSuccessStatusCode;
        }
        catch
        {
            return false;
        }
    }

    private string ExtractObjectKey(string fileUrl)
    {
        if (string.IsNullOrWhiteSpace(fileUrl)) return string.Empty;
        var trimmed = fileUrl.Trim();
        var s3Prefix = $"s3://{_bucket}/";
        if (trimmed.StartsWith(s3Prefix, StringComparison.OrdinalIgnoreCase))
        {
            return trimmed[s3Prefix.Length..].TrimStart('/');
        }
        if (trimmed.StartsWith("s3://", StringComparison.OrdinalIgnoreCase))
        {
            var idx = trimmed.IndexOf('/', 5);
            return idx > 0 ? trimmed[(idx + 1)..].TrimStart('/') : string.Empty;
        }
        var fileName = Path.GetFileName(trimmed);
        if (string.IsNullOrWhiteSpace(fileName) || fileName.Contains("..", StringComparison.Ordinal))
            return string.Empty;
        return string.IsNullOrEmpty(_keyPrefix) ? fileName : $"{_keyPrefix}/{fileName}";
    }

    private Uri BuildObjectUri(string objectKey)
    {
        var baseUrl = _endpointUri.ToString().TrimEnd('/');
        var encodedKey = string.Join("/",
            objectKey.Split('/', StringSplitOptions.RemoveEmptyEntries).Select(Uri.EscapeDataString));

        if (_forcePathStyle)
        {
            return string.IsNullOrEmpty(encodedKey)
                ? new Uri($"{baseUrl}/{Uri.EscapeDataString(_bucket)}")
                : new Uri($"{baseUrl}/{Uri.EscapeDataString(_bucket)}/{encodedKey}");
        }

        var builder = new UriBuilder(_endpointUri)
        {
            Host = $"{_bucket}.{_endpointUri.Host}",
            Path = string.IsNullOrEmpty(encodedKey) ? "/" : $"/{encodedKey}"
        };
        return builder.Uri;
    }

    internal void SignRequestV4(HttpRequestMessage request, byte[] payload, DateTime utcNow)
    {
        var uri = request.RequestUri!;
        var amzDate = utcNow.ToString("yyyyMMddTHHmmssZ", CultureInfo.InvariantCulture);
        var dateStamp = utcNow.ToString("yyyyMMdd", CultureInfo.InvariantCulture);
        var payloadHash = ToHex(SHA256.HashData(payload));

        var hostHeader = uri.IsDefaultPort ? uri.Host : $"{uri.Host}:{uri.Port}";
        request.Headers.Host = hostHeader;
        request.Headers.Remove("x-amz-date");
        request.Headers.TryAddWithoutValidation("x-amz-date", amzDate);
        request.Headers.Remove("x-amz-content-sha256");
        request.Headers.TryAddWithoutValidation("x-amz-content-sha256", payloadHash);

        var canonicalUri = string.IsNullOrEmpty(uri.AbsolutePath) ? "/" : uri.AbsolutePath;
        var canonicalQuery = uri.Query.TrimStart('?');
        var canonicalHeaders = $"host:{hostHeader}\nx-amz-content-sha256:{payloadHash}\nx-amz-date:{amzDate}\n";
        const string signedHeaders = "host;x-amz-content-sha256;x-amz-date";

        var canonicalRequest = string.Join("\n",
            request.Method.Method,
            canonicalUri,
            canonicalQuery,
            canonicalHeaders,
            signedHeaders,
            payloadHash);

        var credentialScope = $"{dateStamp}/{_region}/s3/aws4_request";
        var stringToSign = string.Join("\n",
            "AWS4-HMAC-SHA256",
            amzDate,
            credentialScope,
            ToHex(SHA256.HashData(Encoding.UTF8.GetBytes(canonicalRequest))));

        var signingKey = DeriveSigningKey(_secretKey, dateStamp, _region, "s3");
        var signature = ToHex(HmacSha256(signingKey, stringToSign));

        request.Headers.TryAddWithoutValidation(
            "Authorization",
            $"AWS4-HMAC-SHA256 Credential={_accessKey}/{credentialScope}, SignedHeaders={signedHeaders}, Signature={signature}");
    }

    private static byte[] DeriveSigningKey(string secretKey, string dateStamp, string region, string service)
    {
        var kDate = HmacSha256(Encoding.UTF8.GetBytes("AWS4" + secretKey), dateStamp);
        var kRegion = HmacSha256(kDate, region);
        var kService = HmacSha256(kRegion, service);
        return HmacSha256(kService, "aws4_request");
    }

    private static byte[] HmacSha256(byte[] key, string data)
    {
        using var hmac = new HMACSHA256(key);
        return hmac.ComputeHash(Encoding.UTF8.GetBytes(data));
    }

    private static string ToHex(byte[] bytes) => Convert.ToHexString(bytes).ToLowerInvariant();

    private sealed class ResponseOwningStream : Stream
    {
        private readonly Stream _inner;
        private readonly HttpResponseMessage _response;

        public ResponseOwningStream(Stream inner, HttpResponseMessage response)
        {
            _inner = inner;
            _response = response;
        }

        public override bool CanRead => _inner.CanRead;
        public override bool CanSeek => _inner.CanSeek;
        public override bool CanWrite => false;
        public override long Length => _inner.Length;
        public override long Position { get => _inner.Position; set => _inner.Position = value; }
        public override void Flush() => _inner.Flush();
        public override int Read(byte[] buffer, int offset, int count) => _inner.Read(buffer, offset, count);
        public override Task<int> ReadAsync(byte[] buffer, int offset, int count, CancellationToken cancellationToken) => _inner.ReadAsync(buffer, offset, count, cancellationToken);
        public override ValueTask<int> ReadAsync(Memory<byte> buffer, CancellationToken cancellationToken = default) => _inner.ReadAsync(buffer, cancellationToken);
        public override Task CopyToAsync(Stream destination, int bufferSize, CancellationToken cancellationToken) => _inner.CopyToAsync(destination, bufferSize, cancellationToken);
        public override long Seek(long offset, SeekOrigin origin) => _inner.Seek(offset, origin);
        public override void SetLength(long value) => _inner.SetLength(value);
        public override void Write(byte[] buffer, int offset, int count) => throw new NotSupportedException();

        protected override void Dispose(bool disposing)
        {
            if (disposing)
            {
                _inner.Dispose();
                _response.Dispose();
            }
            base.Dispose(disposing);
        }

        public override async ValueTask DisposeAsync()
        {
            await _inner.DisposeAsync();
            _response.Dispose();
            await base.DisposeAsync();
        }
    }
}
