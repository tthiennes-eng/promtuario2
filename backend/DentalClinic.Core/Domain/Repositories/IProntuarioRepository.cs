using DentalClinic.Core.Domain.Entities;

namespace DentalClinic.Core.Domain.Repositories;

public interface IProntuarioRepository
{
    // Odontograma
    Task<Odontogram?> GetOdontogramByPatientIdAsync(Guid patientId);
    Task SaveOdontogramAsync(Odontogram odontogram);

    // Evoluções
    Task<Evolution> AddEvolutionAsync(Guid patientId, string description, Guid professorId, Guid studentId, Guid? clinicId = null, string? responsiblePair = null);
    Task<IEnumerable<Evolution>> GetEvolutionHistoryAsync(Guid patientId);
    Task<IEnumerable<Evolution>> GetPendingEvolutionsAsync(Guid? clinicId = null);
    Task<Evolution?> GetEvolutionByIdAsync(Guid id);
    Task UpdateEvolutionAsync(Evolution evolution);
    Task<bool> TrySignEvolutionAsync(Guid evolutionId, Guid professorId, DateTime signedAt) =>
        Task.FromResult(false);
    Task<bool> TryDeleteUnsignedEvolutionAsync(Guid evolutionId) =>
        Task.FromResult(false);
    Task DeleteEvolutionAsync(Evolution evolution);

    // Documentos
    Task<Prescription> CreatePrescriptionAsync(Prescription prescription);
    Task<IEnumerable<Prescription>> GetPrescriptionHistoryAsync(Guid patientId);
    Task<MedicalCertificate> CreateCertificateAsync(MedicalCertificate certificate);
    Task<IEnumerable<MedicalCertificate>> GetCertificateHistoryAsync(Guid patientId);

    // Anamnese
    Task<Anamnese?> GetAnamneseByPatientIdAsync(Guid patientId);
    Task SaveAnamneseAsync(Anamnese anamnese);
    Task<ClinicalSheetRecord> SaveAnamneseWithSheetAsync(Guid patientId, string respostasJson, Guid userId, string? responsiblePair = null);

    // Fichas Clínicas Versionadas (anamnese, extraoral, intraoral, periograma, endodontia, ppr, tcle)
    Task<ClinicalSheetRecord?> GetLatestClinicalSheetAsync(Guid patientId, string sheetType);
    Task<ClinicalSheetRecord> SaveClinicalSheetAsync(Guid patientId, string sheetType, string dataJson, Guid userId, string? responsiblePair = null);
    Task<IEnumerable<ClinicalSheetRecord>> GetClinicalSheetHistoryAsync(Guid patientId, string sheetType);
    Task<IEnumerable<ClinicalSheetRecord>> GetAllLatestClinicalSheetsAsync(Guid patientId);
    Task<IEnumerable<ClinicalSheetRecord>> GetAllClinicalSheetVersionsAsync(Guid patientId);
    Task<IEnumerable<ClinicalSheetVersionMetadata>> GetAllClinicalSheetVersionMetadataAsync(Guid patientId) =>
        GetAllClinicalSheetVersionsAsync(patientId).ContinueWith(t =>
            t.Result.Select(s => new ClinicalSheetVersionMetadata(
                s.Id, s.PatientId, s.SheetType, s.Version, s.CreatedByUserId, s.ResponsiblePair, s.CreatedAt)));
    Task<HashSet<Guid>> GetLinkedPatientIdsByStudentAsync(Guid studentId) => Task.FromResult(new HashSet<Guid>());
}

public record ClinicalSheetVersionMetadata(
    Guid Id,
    Guid PatientId,
    string SheetType,
    int Version,
    Guid CreatedByUserId,
    string? ResponsiblePair,
    DateTime CreatedAt);
