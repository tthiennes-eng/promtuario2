using System;

namespace DentalClinic.Core.Domain.Entities;

/// <summary>
/// Representa uma evolução clínica (anotação de atendimento) no prontuário.
/// </summary>
public sealed class Evolution : Entity
{
    public Guid PatientId { get; private set; } // Alterado de int para Guid
    public Patient Patient { get; private set; } = null!;

    public Guid StudentId { get; private set; }
    public User Student { get; private set; } = null!;

    public Guid ProfessorId { get; private set; }
    public User Professor { get; private set; } = null!;

    public Guid ClinicId { get; private set; }
    public Clinic Clinic { get; private set; } = null!;

    public string Description { get; private set; } = string.Empty;
    public bool IsSignedByProfessor { get; private set; }
    public DateTime? SignedAt { get; private set; }
    public string? ResponsiblePair { get; private set; }

    private Evolution() { }

    public static Evolution Create(
        Guid patientId,
        Guid studentId,
        Guid professorId,
        Guid clinicId,
        string description,
        string? responsiblePair = null)
    {
        if (string.IsNullOrWhiteSpace(description))
            throw new InvalidOperationException("A descrição da evolução não pode ser vazia.");

        var normalizedPair = string.IsNullOrWhiteSpace(responsiblePair) ? null : responsiblePair.Trim();
        if (normalizedPair != null && normalizedPair.Length > 255)
            normalizedPair = normalizedPair[..255];

        return new Evolution
        {
            PatientId = patientId,
            StudentId = studentId,
            ProfessorId = professorId,
            ClinicId = clinicId,
            Description = description,
            ResponsiblePair = normalizedPair,
            IsSignedByProfessor = false
        };
    }

    public bool IsUnassignedStudentEvolution()
    {
        if (IsSignedByProfessor) return false;
        if (ProfessorId == Guid.Empty) return true;
        if (StudentId == Guid.Empty || ProfessorId != StudentId) return false;
        // Se o autor carregado tem papel docente/gestor (inclusive em conta multi-perfil), a evolução pertence a ele
        if (Student != null &&
            (Student.Role is UserRole.Professor or UserRole.Coordinator or UserRole.Admin ||
             Student.Roles.Any(r => r is UserRole.Professor or UserRole.Coordinator or UserRole.Admin)))
        {
            return false;
        }
        return true;
    }

    public void Sign(Guid professorId, bool allowOverride = false)
    {
        if (IsSignedByProfessor)
            throw new InvalidOperationException("Esta evolução já foi assinada digitalmente e não pode ser assinada novamente.");

        var isUnassigned = IsUnassignedStudentEvolution();
        if (!allowOverride && !isUnassigned && ProfessorId != professorId)
            throw new InvalidOperationException("Apenas o professor responsável pode assinar esta evolução.");

        if (professorId != Guid.Empty && (isUnassigned || allowOverride))
        {
            ProfessorId = professorId;
        }

        IsSignedByProfessor = true;
        SignedAt = DateTime.UtcNow;
        UpdatedAt = DateTime.UtcNow;
    }
}
