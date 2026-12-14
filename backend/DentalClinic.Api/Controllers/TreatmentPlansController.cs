using System.Security.Claims;
using DentalClinic.Api.Hubs;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para gestão dos Planos de Tratamento dos pacientes.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class TreatmentPlansController : ControllerBase
{
    private readonly ITreatmentPlanRepository _repository;
    private readonly ILogger<TreatmentPlansController> _logger;
    private readonly IHubContext<ClinicHub> _hubContext;

    public TreatmentPlansController(
        ITreatmentPlanRepository repository,
        ILogger<TreatmentPlansController> logger,
        IHubContext<ClinicHub> hubContext)
    {
        _repository = repository;
        _logger = logger;
        _hubContext = hubContext;
    }

    private bool IsSupervisor() =>
        User.IsInRole("Professor") || User.IsInRole("Admin") || User.IsInRole("Coordinator");

    private async Task NotifyProntuarioUpdatedAsync(Guid patientId)
    {
        try
        {
            await _hubContext.Clients.All.SendAsync("ProntuarioUpdated", new
            {
                patientId,
                sheetType = "treatment_plan"
            });
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Falha ao notificar SignalR sobre atualização do plano de tratamento.");
        }
    }

    /// <summary>
    /// Obtém o plano de tratamento ativo de um paciente.
    /// </summary>
    [HttpGet("active/{patientId}")]
    public async Task<IActionResult> GetActive(Guid patientId)
    {
        var plan = await _repository.GetActivePlanByPatientIdAsync(patientId);
        if (plan == null) return NotFound();
        return Ok(plan);
    }

    /// <summary>
    /// Lista planos de tratamento em rascunho aguardando aprovação docente.
    /// </summary>
    [HttpGet("pending")]
    [Authorize(Roles = "Professor,Admin,Coordinator")]
    public async Task<IActionResult> GetPending()
    {
        var plans = await _repository.GetPendingApprovalPlansAsync();
        return Ok(plans.Select(p => new
        {
            id = p.Id,
            patientId = p.PatientId,
            patientName = p.Patient?.FullName ?? "Paciente",
            description = p.Description,
            status = p.Status.ToString(),
            createdByUserId = p.CreatedByUserId,
            createdByName = p.CreatedBy?.Name ?? "Aluno",
            createdAt = p.CreatedAt,
            updatedAt = p.UpdatedAt,
            itemsCount = p.Items.Count,
            totalValue = p.Items.Sum(i => i.Value),
            items = p.Items.Select(i => new
            {
                id = i.Id,
                procedureId = i.ProcedureId,
                procedureName = i.ProcedureName,
                toothNumber = i.ToothNumber,
                value = i.Value,
                status = i.Status.ToString(),
                observation = i.Observation
            })
        }));
    }

    /// <summary>
    /// Cria um novo plano de tratamento ou adiciona itens ao plano ativo existente.
    /// </summary>
    [HttpPost]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> Create([FromBody] CreateTreatmentPlanRequest request)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();

        if (request.PatientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });

        var existing = await _repository.GetActivePlanByPatientIdAsync(request.PatientId);
        if (existing != null)
        {
            if (request.Items != null && request.Items.Count > 0)
            {
                var existingIds = existing.Items.Select(i => i.Id).ToHashSet();
                var existingKeys = existing.Items
                    .Select(i => $"{i.ProcedureName}|{i.ToothNumber}|{i.Observation}")
                    .ToHashSet(StringComparer.OrdinalIgnoreCase);
                var addedAny = false;

                foreach (var item in request.Items)
                {
                    if (string.IsNullOrWhiteSpace(item.ProcedureName)) continue;
                    var procName = item.ProcedureName.Trim();
                    var procId = item.ProcedureId == Guid.Empty ? Guid.NewGuid() : item.ProcedureId;

                    if (item.Id.HasValue && item.Id.Value != Guid.Empty)
                    {
                        if (existingIds.Contains(item.Id.Value)) continue;
                        existing.AddItem(procId, procName, item.Value ?? 0, item.ToothNumber, item.Observation, item.Id.Value);
                        existingIds.Add(item.Id.Value);
                        addedAny = true;
                    }
                    else
                    {
                        var key = $"{procName}|{item.ToothNumber}|{item.Observation}";
                        if (existingKeys.Contains(key)) continue;
                        existing.AddItem(procId, procName, item.Value ?? 0, item.ToothNumber, item.Observation);
                        existingKeys.Add(key);
                        addedAny = true;
                    }
                }
                if (addedAny)
                {
                    await _repository.UpdateAsync(existing);
                    await NotifyProntuarioUpdatedAsync(existing.PatientId);
                }
            }
            return Ok(existing);
        }

        var plan = TreatmentPlan.Create(request.PatientId, userId, request.Description ?? "Plano de tratamento");
        if (request.Items != null)
        {
            foreach (var item in request.Items)
            {
                if (string.IsNullOrWhiteSpace(item.ProcedureName)) continue;
                var procId = item.ProcedureId == Guid.Empty ? Guid.NewGuid() : item.ProcedureId;
                plan.AddItem(procId, item.ProcedureName.Trim(), item.Value ?? 0, item.ToothNumber, item.Observation, item.Id);
            }
        }
        await _repository.AddAsync(plan);
        await NotifyProntuarioUpdatedAsync(plan.PatientId);

        return CreatedAtAction(nameof(GetActive), new { patientId = plan.PatientId }, plan);
    }

    /// <summary>
    /// Adiciona um item ao plano de tratamento.
    /// </summary>
    [HttpPost("{id}/items")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> AddItem(Guid id, [FromBody] AddTreatmentItemRequest request)
    {
        if (string.IsNullOrWhiteSpace(request.ProcedureName))
            return BadRequest(new { message = "Nome do procedimento é obrigatório." });

        var plan = await _repository.GetByIdAsync(id);
        if (plan == null) return NotFound();

        var procId = request.ProcedureId == Guid.Empty ? Guid.NewGuid() : request.ProcedureId;
        plan.AddItem(procId, request.ProcedureName.Trim(), request.Value ?? 0, request.ToothNumber, request.Observation, request.Id);
        await _repository.UpdateAsync(plan);
        await NotifyProntuarioUpdatedAsync(plan.PatientId);

        return Ok(plan);
    }

    /// <summary>
    /// Atualiza o status de um procedimento individual do plano de tratamento.
    /// </summary>
    [HttpPatch("{planId}/items/{itemId}/status")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> UpdateItemStatus(Guid planId, Guid itemId, [FromBody] UpdateTreatmentItemStatusRequest request)
    {
        var plan = await _repository.GetByIdAsync(planId);
        if (plan == null) return NotFound(new { message = "Plano de tratamento não encontrado." });

        var raw = request.Status?.Trim() ?? string.Empty;
        TreatmentItemStatus parsedStatus;
        if (string.Equals(raw, "canceled", StringComparison.OrdinalIgnoreCase))
        {
            parsedStatus = TreatmentItemStatus.Cancelled;
        }
        else if (!Enum.TryParse(raw, true, out parsedStatus) || !Enum.IsDefined(typeof(TreatmentItemStatus), parsedStatus))
        {
            return BadRequest(new { message = $"Status inválido: {request.Status}" });
        }

        // Concluir ou cancelar procedimentos exige supervisão (Professor, Coordenador ou Admin)
        if ((parsedStatus == TreatmentItemStatus.Completed || parsedStatus == TreatmentItemStatus.Cancelled) && !IsSupervisor())
        {
            return Forbid();
        }

        if (!plan.UpdateItemStatus(itemId, parsedStatus))
            return NotFound(new { message = "Item não encontrado no plano." });

        await _repository.UpdateAsync(plan);
        await NotifyProntuarioUpdatedAsync(plan.PatientId);
        return Ok(plan);
    }

    /// <summary>
    /// Remove um item do plano de tratamento.
    /// </summary>
    [HttpDelete("{planId}/items/{itemId}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> DeleteItem(Guid planId, Guid itemId)
    {
        var plan = await _repository.GetByIdAsync(planId);
        if (plan == null) return NotFound();

        // Após aprovado/em andamento/concluído, somente Professor, Coordenador ou Admin podem remover itens
        if (plan.Status != TreatmentPlanStatus.Draft && !IsSupervisor())
            return Forbid();

        if (!plan.RemoveItem(itemId)) return NotFound();

        await _repository.UpdateAsync(plan);
        await NotifyProntuarioUpdatedAsync(plan.PatientId);
        return Ok(plan);
    }

    /// <summary>
    /// Aprova o plano de tratamento (Ação do Professor/Responsável).
    /// </summary>
    [HttpPatch("{id}/approve")]
    [Authorize(Roles = "Professor,Admin,Coordinator")]
    public async Task<IActionResult> Approve(Guid id)
    {
        var plan = await _repository.GetByIdAsync(id);
        if (plan == null) return NotFound();

        if (plan.Status == TreatmentPlanStatus.Completed || plan.Status == TreatmentPlanStatus.Cancelled)
            return BadRequest(new { message = "Não é possível aprovar um plano já concluído ou cancelado." });

        plan.Approve();
        await _repository.UpdateAsync(plan);
        await NotifyProntuarioUpdatedAsync(plan.PatientId);

        return Ok(plan);
    }
}

public record TreatmentPlanItemInput(Guid ProcedureId, string ProcedureName, decimal? Value, int? ToothNumber, string? Observation, Guid? Id = null);
public record CreateTreatmentPlanRequest(Guid PatientId, string? Description, List<TreatmentPlanItemInput>? Items);
public record AddTreatmentItemRequest(Guid ProcedureId, string ProcedureName, decimal? Value, int? ToothNumber, string? Observation, Guid? Id = null);
public record UpdateTreatmentItemStatusRequest(string Status);
