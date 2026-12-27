using DentalClinic.Core.Domain.Entities;

namespace DentalClinic.Core.Domain.Repositories;

/// <summary>
/// Interface para persistência de pacientes.
/// </summary>
public interface IPatientRepository
{
    Task<Patient?> GetByIdAsync(Guid id);
    Task<Patient?> GetByIdNoTrackingAsync(Guid id) => GetByIdAsync(id);
    Task<Patient?> ReloadByIdAsync(Guid id) => GetByIdAsync(id);
    Task<IEnumerable<Patient>> GetAllAsync(int page, int pageSize, string? searchTerm);
    Task<IEnumerable<Patient>> GetAllWithCpfScopeAsync(int page, int pageSize, string? searchTerm, IReadOnlyCollection<Guid>? cpfAllowedPatientIds)
        => GetAllAsync(page, pageSize, searchTerm);
    Task AddAsync(Patient patient);
    Task UpdateAsync(Patient patient);
    Task DeleteAsync(Guid id);
    Task<int> CountAsync(string? searchTerm);
    Task<int> CountWithCpfScopeAsync(string? searchTerm, IReadOnlyCollection<Guid>? cpfAllowedPatientIds)
        => CountAsync(searchTerm);

    /// <summary>
    /// Anonimiza os dados pessoais do paciente conforme a LGPD.
    /// </summary>
    Task AnonymizeAsync(Guid id);
    
    /// <summary>
    /// Busca pacientes modificados após uma data específica (usado para sincronização entre dispositivos).
    /// </summary>
    Task<IEnumerable<Patient>> GetModifiedSinceAsync(DateTime since, int page = 1, int pageSize = 50);
    Task<int> CountModifiedSinceAsync(DateTime since);

    Task<bool> ExistsProntuarioCodeAsync(string code, Guid? excludePatientId = null);
    Task<IEnumerable<Patient>> GetAllOrderedByRegistrationAsync();
}
