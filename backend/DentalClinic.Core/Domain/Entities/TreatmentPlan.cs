using System;
using System.Collections.Generic;
using System.Text.Json.Serialization;

namespace DentalClinic.Core.Domain.Entities;

/// <summary>
/// Representa o Plano de Tratamento proposto para um paciente.
/// Contém uma lista de procedimentos a serem realizados.
/// </summary>
public sealed class TreatmentPlan : Entity
{
    public Guid PatientId { get; private set; }
    [JsonIgnore]
    public Patient Patient { get; private set; } = null!;

    public string Description { get; private set; } = string.Empty;

    public List<TreatmentItem> Items { get; private set; } = new();

    public Guid CreatedByUserId { get; private set; }
    [JsonIgnore]
    public User CreatedBy { get; private set; } = null!;

    public TreatmentPlanStatus Status { get; private set; }
    public string? ResponsiblePair { get; private set; }

    private TreatmentPlan() { }

    public static TreatmentPlan Create(
        Guid patientId,
        Guid createdByUserId,
        string description,
        string? responsiblePair = null)
    {
        return new TreatmentPlan
        {
            PatientId = patientId,
            CreatedByUserId = createdByUserId,
            Description = description,
            Status = TreatmentPlanStatus.Draft,
            ResponsiblePair = string.IsNullOrWhiteSpace(responsiblePair) ? null : responsiblePair.Trim()
        };
    }

    public void SetResponsiblePair(string? responsiblePair)
    {
        if (!string.IsNullOrWhiteSpace(responsiblePair))
        {
            ResponsiblePair = responsiblePair.Trim();
            UpdatedAt = DateTime.UtcNow;
        }
    }

    public void AddItem(Guid procedureId, string procedureName, decimal value, int? toothNumber, string? observation = null, Guid? itemId = null)
    {
        if (value < 0m)
            throw new InvalidOperationException("O valor do procedimento não pode ser negativo.");

        if (Status == TreatmentPlanStatus.Cancelled)
            throw new InvalidOperationException("Não é possível adicionar itens a um plano cancelado.");

        if (itemId.HasValue && itemId.Value != Guid.Empty && Items.Exists(i => i.Id == itemId.Value))
        {
            return;
        }

        Items.Add(TreatmentItem.Create(Id, procedureId, procedureName, value, toothNumber, observation, itemId));
        if (Status == TreatmentPlanStatus.Completed)
        {
            Status = TreatmentPlanStatus.InProgress;
        }
        UpdatedAt = DateTime.UtcNow;
    }

    public void RevertToDraft()
    {
        if (Status == TreatmentPlanStatus.Approved || Status == TreatmentPlanStatus.InProgress)
        {
            Status = TreatmentPlanStatus.Draft;
            UpdatedAt = DateTime.UtcNow;
        }
    }

    public bool UpdateItemStatus(Guid itemId, TreatmentItemStatus status)
    {
        var item = Items.Find(i => i.Id == itemId);
        if (item == null) return false;

        item.UpdateStatus(status);
        RecalculateStatusFromItems();
        UpdatedAt = DateTime.UtcNow;
        return true;
    }

    public bool RemoveItem(Guid itemId)
    {
        var item = Items.Find(i => i.Id == itemId);
        if (item == null) return false;
        Items.Remove(item);
        RecalculateStatusFromItems();
        UpdatedAt = DateTime.UtcNow;
        return true;
    }

    private void RecalculateStatusFromItems()
    {
        if (Items.Count == 0)
        {
            if (Status == TreatmentPlanStatus.InProgress || Status == TreatmentPlanStatus.Completed)
            {
                Status = TreatmentPlanStatus.Approved;
            }
            return;
        }

        var activeItems = Items.FindAll(i => i.Status != TreatmentItemStatus.Cancelled);
        if (activeItems.Count == 0)
        {
            Status = TreatmentPlanStatus.Cancelled;
            return;
        }

        // Plano em rascunho não pode avançar automaticamente para InProgress/Completed sem aprovação docente
        if (Status == TreatmentPlanStatus.Draft)
        {
            return;
        }

        // Se estava cancelado e um item foi reaberto (activeItems.Count > 0), recalcula o status ativo
        if (activeItems.TrueForAll(i => i.Status == TreatmentItemStatus.Completed))
        {
            Status = TreatmentPlanStatus.Completed;
        }
        else if (activeItems.Exists(i => i.Status == TreatmentItemStatus.InProgress || i.Status == TreatmentItemStatus.Completed))
        {
            Status = TreatmentPlanStatus.InProgress;
        }
        else
        {
            // Todos os itens ativos estão Pending -> retorna para Approved (saindo de Completed, InProgress ou Cancelled)
            Status = TreatmentPlanStatus.Approved;
        }
    }

    public void Approve()
    {
        if (Status == TreatmentPlanStatus.Completed || Status == TreatmentPlanStatus.Cancelled)
            throw new InvalidOperationException("Não é possível aprovar um plano já concluído ou cancelado.");

        Status = TreatmentPlanStatus.Approved;
        RecalculateStatusFromItems();
        UpdatedAt = DateTime.UtcNow;
    }

    public void Complete()
    {
        if (Status == TreatmentPlanStatus.Draft)
            throw new InvalidOperationException("Não é possível concluir um plano de tratamento ainda em rascunho (aguardando aprovação docente).");
        if (Status == TreatmentPlanStatus.Cancelled)
            throw new InvalidOperationException("Não é possível concluir um plano de tratamento cancelado.");

        Status = TreatmentPlanStatus.Completed;
        UpdatedAt = DateTime.UtcNow;
    }
}

public enum TreatmentPlanStatus
{
    Draft = 1,
    Approved = 2,
    InProgress = 3,
    Completed = 4,
    Cancelled = 5
}
