using System;
using System.Collections.Generic;
using System.Linq;

namespace DentalClinic.Core.Domain.Entities;

/// <summary>
/// Representa o estado clínico da arcada dentária de um paciente.
/// </summary>
public sealed class Odontogram : Entity
{
    public Guid PatientId { get; private set; } // Alterado de int para Guid
    public Patient Patient { get; private set; } = null!;

    public List<ToothCondition> Teeth { get; private set; } = new();

    public Guid UpdatedBy { get; private set; }
    public string? ResponsiblePair { get; private set; }

    private Odontogram() { }

    public static Odontogram Create(Guid patientId, Guid userId, string? responsiblePair = null)
    {
        return new Odontogram
        {
            PatientId = patientId,
            UpdatedBy = userId,
            ResponsiblePair = NormalizePair(responsiblePair),
            Teeth = new List<ToothCondition>()
        };
    }

    public void UpdateTooth(int toothNumber, ConditionType condition, List<ToothSurface> surfaces, string? observation, Guid userId, string? responsiblePair = null)
    {
        var existing = Teeth.FirstOrDefault(t => t.ToothNumber == toothNumber);
        if (existing != null)
        {
            Teeth.Remove(existing);
        }

        Teeth.Add(new ToothCondition(toothNumber, surfaces, condition, observation));
        UpdatedBy = userId;
        if (!string.IsNullOrWhiteSpace(responsiblePair))
            ResponsiblePair = NormalizePair(responsiblePair);
        UpdatedAt = DateTime.UtcNow;
    }

    public void ReplaceTeeth(List<ToothCondition> teeth, Guid userId, string? responsiblePair = null)
    {
        Teeth = teeth ?? new List<ToothCondition>();
        UpdatedBy = userId;
        if (!string.IsNullOrWhiteSpace(responsiblePair))
            ResponsiblePair = NormalizePair(responsiblePair);
        UpdatedAt = DateTime.UtcNow;
    }

    private static string? NormalizePair(string? value)
    {
        if (string.IsNullOrWhiteSpace(value)) return null;
        var trimmed = value.Trim();
        return trimmed.Length > 255 ? trimmed[..255] : trimmed;
    }
}

public record ToothCondition(int ToothNumber, List<ToothSurface> Surfaces, ConditionType Condition, string? Observation);

public enum ToothSurface
{
    Mesial, Distal, Occlusal, Buccal, Lingual, Palatal, Root
}

public enum ConditionType
{
    Healthy, Decayed, Restored, Missing, Implant, Endodontic, Prosthesis, Extracted
}
