namespace DentalClinic.Core.Application.Interfaces;

/// <summary>
/// Interface para armazenamento de arquivos (Radiografias, Fotos, Documentos).
/// Segue os requisitos de não armazenar binários no banco de dados.
/// </summary>
public interface IStorageService
{
    /// <summary>
    /// Faz o upload de um arquivo e retorna a URL pública ou caminho interno.
    /// </summary>
    Task<string> UploadFileAsync(Stream fileStream, string fileName, string contentType);

    /// <summary>
    /// Remove um arquivo do armazenamento.
    /// </summary>
    Task DeleteFileAsync(string fileUrl);

    /// <summary>
    /// Abre um stream somente leitura para o arquivo armazenado (usado por provedores externos como S3/MinIO).
    /// Retorna null se o arquivo não existir.
    /// </summary>
    Task<Stream?> OpenReadAsync(string fileUrl, CancellationToken cancellationToken = default) =>
        Task.FromResult<Stream?>(null);

    /// <summary>
    /// Verifica se o backend de armazenamento está acessível e com permissão de escrita/leitura.
    /// </summary>
    Task<bool> CheckHealthAsync(CancellationToken cancellationToken = default) =>
        Task.FromResult(true);
}
