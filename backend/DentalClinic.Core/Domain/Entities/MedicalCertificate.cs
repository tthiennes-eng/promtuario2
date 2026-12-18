using System;

namespace DentalClinic.Core.Domain.Entities;

/// <summary>
/// Representa um atestado médico ou odontológico emitido pelo sistema.
/// </summary>
public sealed class MedicalCertificate : Entity
{
    public Guid PatientId { get; private set; } // Alterado de int para Guid
    public Patient Patient { get; private set; } = null!;

    public Guid DoctorId { get; private set; }
    public User Doctor { get; private set; } = null!;

    public string Content { get; private set; } = string.Empty;
    public int DaysOfRest { get; private set; }
    public string CID { get; private set; } = string.Empty;
    public Guid ClinicId { get; private set; }
    public string? ResponsiblePair { get; private set; }

    private MedicalCertificate() { }

    public static MedicalCertificate Create(
        Guid patientId,
        Guid doctorId,
        Guid clinicId,
        string content,
        int daysOfRest,
        string cid,
        string? responsiblePair = null)
    {
        if (string.IsNullOrWhiteSpace(content))
            throw new InvalidOperationException("O conteúdo do atestado não pode ser vazio.");

        var normalizedPair = string.IsNullOrWhiteSpace(responsiblePair) ? null : responsiblePair.Trim();
        if (normalizedPair != null && normalizedPair.Length > 255)
            normalizedPair = normalizedPair[..255];

        return new MedicalCertificate
        {
            PatientId = patientId,
            DoctorId = doctorId,
            ClinicId = clinicId,
            Content = content,
            DaysOfRest = daysOfRest,
            CID = cid,
            ResponsiblePair = normalizedPair
        };
    }
}
