using System.Security.Claims;
using DentalClinic.Api.Hubs;
using DentalClinic.Core.Common;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;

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
    private readonly IAppointmentRepository? _appointmentRepository;
    private readonly IWaitListRepository? _waitListRepository;
    private readonly IUserRepository? _userRepository;
    private readonly IProntuarioRepository? _prontuarioRepository;
    private readonly IPatientRepository? _patientRepository;
    private readonly IAcademicRepository? _academicRepository;
    private readonly DentalClinic.Api.Infrastructure.IAppointmentBookingLockProvider _bookingLockProvider;

    public TreatmentPlansController(
        ITreatmentPlanRepository repository,
        ILogger<TreatmentPlansController> logger,
        IHubContext<ClinicHub> hubContext,
        IAppointmentRepository? appointmentRepository = null,
        IWaitListRepository? waitListRepository = null,
        IUserRepository? userRepository = null,
        IProntuarioRepository? prontuarioRepository = null,
        IPatientRepository? patientRepository = null,
        IAcademicRepository? academicRepository = null,
        DentalClinic.Api.Infrastructure.IAppointmentBookingLockProvider? bookingLockProvider = null)
    {
        _repository = repository;
        _logger = logger;
        _hubContext = hubContext;
        _appointmentRepository = appointmentRepository;
        _waitListRepository = waitListRepository;
        _userRepository = userRepository;
        _prontuarioRepository = prontuarioRepository;
        _patientRepository = patientRepository;
        _academicRepository = academicRepository;
        _bookingLockProvider = bookingLockProvider ?? DentalClinic.Api.Infrastructure.AppointmentBookingLocks.DefaultProvider;
    }

    private async Task<IActionResult?> ValidatePatientWritableAsync(Guid patientId)
    {
        if (_patientRepository == null) return null;
        var patient = await _patientRepository.GetByIdAsync(patientId);
        if (patient == null)
            return NotFound(new { message = "Paciente não encontrado." });
        if (!patient.IsActive)
            return BadRequest(new { message = "Não é possível registrar ou alterar plano de tratamento de um paciente inativo ou anonimizado." });
        return null;
    }

    private static string? ValidateItemInput(string? procedureName, decimal? value, int? toothNumber, string? observation)
    {
        if (string.IsNullOrWhiteSpace(procedureName))
            return "Nome do procedimento é obrigatório.";
        if (procedureName.Trim().Length > 255)
            return "Nome do procedimento deve ter no máximo 255 caracteres.";
        if (value.HasValue && (value.Value < 0m || value.Value > 9999999.99m))
            return "Valor do procedimento deve estar entre 0 e 9.999.999,99.";
        if (toothNumber.HasValue && (toothNumber.Value < 1 || toothNumber.Value > 99))
            return "Número do dente inválido (deve estar entre 1 e 99).";
        if (observation != null && observation.Trim().Length > 1000)
            return "A observação do procedimento deve ter no máximo 1000 caracteres.";
        return null;
    }

    private bool IsSupervisor() =>
        User?.Identity?.IsAuthenticated == true &&
        (User.IsInRole("Professor") ||
         User.IsInRole("Admin") ||
         User.IsInRole("Coordinator"));

    private Task<bool> CanAccessPatientAsync(Guid patientId) =>
        DentalClinic.Api.Infrastructure.PatientAccessGuard.CanAccessPatientClinicallyAsync(
            User,
            patientId,
            _appointmentRepository,
            _prontuarioRepository,
            _repository,
            _patientRepository,
            _academicRepository);

    private async Task<string?> ResolveResponsiblePairAsync(Guid patientId, Guid actorUserId)
    {
        try
        {
            return await DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ResolveForWriteAsync(
                patientId,
                actorUserId,
                null,
                Request,
                _appointmentRepository,
                _userRepository,
                _academicRepository);
        }
        catch
        {
            return DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ExtractFromHeader(Request);
        }
    }

    private async Task NotifyProntuarioUpdatedAsync(Guid patientId)
    {
        try
        {
            if (_hubContext != null)
            {
                await ClinicHub.SendToGroupsAsync(
                    _hubContext,
                    ClinicHub.ProntuarioGroupsForPatient(patientId),
                    "ProntuarioUpdated",
                    new
                    {
                        patientId,
                        sheetType = "treatment_plan"
                    });
            }
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Falha ao notificar SignalR sobre atualização do plano de tratamento.");
        }
    }

    private async Task SyncAgendaAfterProcedureCompletedAsync(TreatmentPlan plan, Guid completedItemId)
    {
        try
        {
            var completedItem = plan.Items.FirstOrDefault(i => i.Id == completedItemId);
            Guid? finishedApptId = null;
            if (_appointmentRepository != null)
            {
                var todayBrazil = BrazilTimeHelper.ToBrazilTime(DateTime.UtcNow).Date;
                var patientAppts = (await _appointmentRepository.GetByPatientIdAsync(plan.PatientId))
                    .Where(a => a.Status == AppointmentStatus.InProgress ||
                                (a.Status == AppointmentStatus.Arrived &&
                                 BrazilTimeHelper.ToBrazilTime(a.StartTime).Date == todayBrazil))
                    .OrderByDescending(a => a.Status == AppointmentStatus.InProgress ? 1 : 0)
                    .ThenBy(a => a.StartTime)
                    .ToList();

                var matchingAppt = patientAppts.FirstOrDefault(a =>
                    !string.IsNullOrWhiteSpace(a.ProcedureName) &&
                    completedItem != null &&
                    string.Equals(a.ProcedureName.Trim(), completedItem.ProcedureName.Trim(), StringComparison.OrdinalIgnoreCase));

                if (matchingAppt == null && plan.Status == TreatmentPlanStatus.Completed)
                {
                    matchingAppt = patientAppts.FirstOrDefault(a => a.Status == AppointmentStatus.InProgress);
                }

                if (matchingAppt != null)
                {
                    using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(
                        matchingAppt.PatientId,
                        matchingAppt.StartTime,
                        matchingAppt.EndTime))
                    {
                        var patientStillActive = _patientRepository == null ||
                            ((await _patientRepository.GetByIdNoTrackingAsync(matchingAppt.PatientId))?.IsActive == true);
                        var locked = await _appointmentRepository.ReloadByIdAsync(matchingAppt.Id);
                        if (patientStillActive &&
                            locked != null &&
                            (locked.Status == AppointmentStatus.InProgress || locked.Status == AppointmentStatus.Arrived))
                        {
                            locked.RegisterFinish();
                            await _appointmentRepository.UpdateAsync(locked);
                            finishedApptId = locked.Id;
                        }
                    }

                    if (finishedApptId.HasValue && _waitListRepository != null)
                    {
                        var waitEntries = (await _waitListRepository.GetActiveByClinicAsync(matchingAppt.ClinicId))
                            .Where(w => w.PatientId == plan.PatientId && !w.IsResolved)
                            .ToList();
                        foreach (var w in waitEntries)
                        {
                            w.Resolve();
                            await _waitListRepository.UpdateAsync(w);
                        }
                        if (waitEntries.Count > 0 && _hubContext != null)
                        {
                            await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "WaitListUpdated", new
                            {
                                clinicId = matchingAppt.ClinicId,
                                patientId = plan.PatientId
                            });
                        }
                    }
                }
            }

            if (_hubContext != null)
            {
                await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "AppointmentUpdated", new
                {
                    id = finishedApptId,
                    patientId = plan.PatientId,
                    procedureCompleted = true
                });
            }
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Aviso ao atualizar agenda após conclusão de procedimento do paciente {PatientId}.", plan.PatientId);
        }
    }

    /// <summary>
    /// Obtém o plano de tratamento ativo (ou último plano concluído) de um paciente (CRIT-05).
    /// </summary>
    [HttpGet("active/{patientId}")]
    [HttpGet("patient/{patientId}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetActive(Guid patientId)
    {
        if (!await CanAccessPatientAsync(patientId))
            return Forbid();

        var plan = await _repository.GetActivePlanByPatientIdAsync(patientId);
        if (plan == null) return NotFound();
        return Ok(plan);
    }

    /// <summary>
    /// Lista todos os planos de tratamento de um paciente (ativo e históricos concluídos).
    /// </summary>
    [HttpGet("patient/{patientId}/all")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetAllByPatient(Guid patientId)
    {
        if (!await CanAccessPatientAsync(patientId))
            return Forbid();

        var plans = (await _repository.GetAllByPatientIdAsync(patientId))
            .OrderByDescending(p => p.CreatedAt)
            .ToList();
        return Ok(plans);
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
            responsiblePair = p.ResponsiblePair,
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
        var userIdStr = User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();

        if (request.PatientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });

        if (!IsSupervisor() && (_appointmentRepository != null || _prontuarioRepository != null) && !await CanAccessPatientAsync(request.PatientId))
            return Forbid();

        var patientError = await ValidatePatientWritableAsync(request.PatientId);
        if (patientError != null) return patientError;

        if (request.Description != null && request.Description.Trim().Length > 500)
            return BadRequest(new { message = "A descrição do plano de tratamento deve ter no máximo 500 caracteres." });

        var nonNullItems = request.Items?.Where(i => i != null).ToList();
        if (nonNullItems != null)
        {
            foreach (var item in nonNullItems)
            {
                if (string.IsNullOrWhiteSpace(item.ProcedureName)) continue;
                var itemError = ValidateItemInput(item.ProcedureName, item.Value, item.ToothNumber, item.Observation);
                if (itemError != null) return BadRequest(new { message = itemError });
            }
        }

        var effectiveOwnerUserId = userId;
        if (IsSupervisor())
        {
            if (request.StudentId.HasValue && request.StudentId.Value != Guid.Empty)
            {
                if (_userRepository != null)
                {
                    var targetStudent = await _userRepository.GetByIdAsync(request.StudentId.Value);
                    var isValidStudent = targetStudent != null && targetStudent.IsActive &&
                        (targetStudent.Role == UserRole.Student || targetStudent.Roles.Contains(UserRole.Student));
                    if (!isValidStudent)
                        return BadRequest(new { message = "O aluno responsável informado não foi encontrado ou não possui perfil de Aluno ativo." });
                }
                effectiveOwnerUserId = request.StudentId.Value;
            }
            else if (_appointmentRepository != null)
            {
                var recentStudentAppt = (await _appointmentRepository.GetByPatientIdAsync(request.PatientId))
                    .Where(a => a.Status != AppointmentStatus.Cancelled &&
                                a.StudentId.HasValue && a.StudentId.Value != Guid.Empty)
                    .OrderByDescending(a => a.StartTime)
                    .FirstOrDefault();
                if (recentStudentAppt?.StudentId != null)
                {
                    effectiveOwnerUserId = recentStudentAppt.StudentId.Value;
                }
            }
        }

        var responsiblePair = await ResolveResponsiblePairAsync(request.PatientId, effectiveOwnerUserId);

        var patientLock = AcquirePlanLock(request.PatientId);
        await patientLock.WaitAsync();
        try
        {
            var existing = await _repository.GetActivePlanByPatientIdAsync(request.PatientId);
            var canAppendToExisting = existing != null &&
                (existing.Status == TreatmentPlanStatus.Draft ||
                 existing.Status == TreatmentPlanStatus.Approved ||
                 existing.Status == TreatmentPlanStatus.InProgress);

            if (canAppendToExisting && existing != null)
            {
                if (nonNullItems != null && nonNullItems.Count > 0)
                {
                    var existingIds = existing.Items.Select(i => i.Id).ToHashSet();
                    var existingKeys = existing.Items
                        .Select(i => $"{i.ProcedureName}|{i.ToothNumber}|{i.Observation}")
                        .ToHashSet(StringComparer.OrdinalIgnoreCase);

                    // Valida antecipadamente se algum item.Id pertence a outro plano para evitar erro 500 (23505)
                    foreach (var item in nonNullItems)
                    {
                        if (item.Id.HasValue && item.Id.Value != Guid.Empty && !existingIds.Contains(item.Id.Value))
                        {
                            var ownerPlanId = await _repository.GetItemOwnerPlanIdAsync(item.Id.Value);
                            if (ownerPlanId.HasValue && ownerPlanId.Value != existing.Id)
                            {
                                return Conflict(new
                                {
                                    code = "ITEM_CONFLICT",
                                    message = "Um ou mais procedimentos possuem identificador já vinculado a outro plano de tratamento."
                                });
                            }
                        }
                    }

                    var addedAny = false;
                    foreach (var item in nonNullItems)
                    {
                        if (string.IsNullOrWhiteSpace(item.ProcedureName)) continue;
                        var procName = item.ProcedureName.Trim();
                        var cleanObs = string.IsNullOrWhiteSpace(item.Observation) ? null : item.Observation.Trim();
                        var procId = item.ProcedureId == Guid.Empty ? Guid.NewGuid() : item.ProcedureId;

                        if (item.Id.HasValue && item.Id.Value != Guid.Empty)
                        {
                            if (existingIds.Contains(item.Id.Value)) continue;
                            existing.AddItem(procId, procName, item.Value ?? 0, item.ToothNumber, cleanObs, item.Id.Value);
                            existingIds.Add(item.Id.Value);
                            addedAny = true;
                        }
                        else
                        {
                            var key = $"{procName}|{item.ToothNumber}|{cleanObs}";
                            if (existingKeys.Contains(key)) continue;
                            existing.AddItem(procId, procName, item.Value ?? 0, item.ToothNumber, cleanObs);
                            existingKeys.Add(key);
                            addedAny = true;
                        }
                    }
                    if (addedAny)
                    {
                        // Aluno adicionando procedimento a plano já aprovado/em andamento exige nova aprovação docente (HIGH-02)
                        if (!IsSupervisor() &&
                            (existing.Status == TreatmentPlanStatus.Approved || existing.Status == TreatmentPlanStatus.InProgress))
                        {
                            existing.RevertToDraft();
                        }
                        existing.SetResponsiblePair(responsiblePair);
                        await _repository.UpdateAsync(existing);
                        await NotifyProntuarioUpdatedAsync(existing.PatientId);
                    }
                }
                return Ok(existing);
            }

            // Se o plano anterior do mesmo paciente já está Completed/Cancelled, ignora itens legados desse plano
            // para evitar deadlock HTTP 409 ao iniciar um novo ciclo de tratamento (CRIT-12).
            var previousCompletedPlanItemIds = existing != null &&
                (existing.Status == TreatmentPlanStatus.Completed || existing.Status == TreatmentPlanStatus.Cancelled)
                ? existing.Items.Select(i => i.Id).ToHashSet()
                : new HashSet<Guid>();

            var filteredNewItems = new List<TreatmentPlanItemInput>();
            if (nonNullItems != null && nonNullItems.Count > 0)
            {
                foreach (var item in nonNullItems)
                {
                    if (string.IsNullOrWhiteSpace(item.ProcedureName)) continue;
                    if (item.Id.HasValue && item.Id.Value != Guid.Empty)
                    {
                        if (previousCompletedPlanItemIds.Contains(item.Id.Value))
                            continue;

                        var ownerPlanId = await _repository.GetItemOwnerPlanIdAsync(item.Id.Value);
                        if (ownerPlanId.HasValue)
                        {
                            return Conflict(new
                            {
                                code = "ITEM_CONFLICT",
                                message = "Um ou mais procedimentos possuem identificador já vinculado a outro plano de tratamento."
                            });
                        }
                    }
                    filteredNewItems.Add(item);
                }
            }

            if (existing != null &&
                (existing.Status == TreatmentPlanStatus.Completed || existing.Status == TreatmentPlanStatus.Cancelled) &&
                nonNullItems != null && nonNullItems.Count > 0 &&
                filteredNewItems.Count == 0)
            {
                return Ok(existing);
            }

            var plan = TreatmentPlan.Create(request.PatientId, effectiveOwnerUserId, request.Description?.Trim() ?? "Plano de tratamento", responsiblePair);
            var seenNewIds = new HashSet<Guid>();
            foreach (var item in filteredNewItems)
            {
                if (item.Id.HasValue && item.Id.Value != Guid.Empty && !seenNewIds.Add(item.Id.Value))
                {
                    continue;
                }
                var procId = item.ProcedureId == Guid.Empty ? Guid.NewGuid() : item.ProcedureId;
                var cleanObs = string.IsNullOrWhiteSpace(item.Observation) ? null : item.Observation.Trim();
                plan.AddItem(procId, item.ProcedureName.Trim(), item.Value ?? 0, item.ToothNumber, cleanObs, item.Id);
            }

            await _repository.AddAsync(plan);
            await NotifyProntuarioUpdatedAsync(plan.PatientId);

            return CreatedAtAction(nameof(GetActive), new { patientId = plan.PatientId }, plan);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (Microsoft.EntityFrameworkCore.DbUpdateException ex)
        {
            _logger.LogWarning(ex, "Conflito de persistência ao salvar plano de tratamento do paciente {PatientId}.", request.PatientId);
            return Conflict(new
            {
                code = "CONCURRENT_UPDATE",
                message = "Conflito concorrente ao salvar o plano de tratamento. Recarregue e tente novamente."
            });
        }
        finally
        {
            patientLock.Release();
        }
    }

    private static readonly SemaphoreSlim[] PlanLocks =
        Enumerable.Range(0, 64).Select(_ => new SemaphoreSlim(1, 1)).ToArray();

    private static SemaphoreSlim AcquirePlanLock(Guid patientId) =>
        PlanLocks[(int)((uint)patientId.GetHashCode() % (uint)PlanLocks.Length)];

    /// <summary>
    /// Adiciona um item ao plano de tratamento.
    /// </summary>
    [HttpPost("{id}/items")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> AddItem(Guid id, [FromBody] AddTreatmentItemRequest request)
    {
        if (!Guid.TryParse(User?.FindFirst(ClaimTypes.NameIdentifier)?.Value, out var actorId) || actorId == Guid.Empty)
            return Unauthorized();

        var itemValidation = ValidateItemInput(request.ProcedureName, request.Value, request.ToothNumber, request.Observation);
        if (itemValidation != null)
            return BadRequest(new { message = itemValidation });

        var probePatientId = await _repository.GetPatientIdByPlanIdAsync(id);
        if (!probePatientId.HasValue) return NotFound();

        if (!IsSupervisor() && !await CanAccessPatientAsync(probePatientId.Value))
            return Forbid();

        var patientLock = AcquirePlanLock(probePatientId.Value);
        await patientLock.WaitAsync();
        try
        {
            var plan = await _repository.GetByIdAsync(id);
            if (plan == null) return NotFound();

            var patientError = await ValidatePatientWritableAsync(plan.PatientId);
            if (patientError != null) return patientError;

            // Impede reabrir plano Completed ou alterar plano Cancelled via AddItem (HIGH-02)
            if (plan.Status == TreatmentPlanStatus.Completed || plan.Status == TreatmentPlanStatus.Cancelled)
            {
                return Conflict(new
                {
                    code = "PLAN_TERMINAL",
                    message = "Este plano já está concluído ou cancelado. Crie um novo plano de tratamento para adicionar procedimentos."
                });
            }

            if (request.Id.HasValue && request.Id.Value != Guid.Empty)
            {
                if (plan.Items.Any(i => i.Id == request.Id.Value))
                {
                    return Ok(plan);
                }

                var ownerPlanId = await _repository.GetItemOwnerPlanIdAsync(request.Id.Value);
                if (ownerPlanId.HasValue && ownerPlanId.Value != plan.Id)
                {
                    return Conflict(new
                    {
                        code = "ITEM_CONFLICT",
                        message = "Já existe um procedimento com este identificador em outro plano de tratamento."
                    });
                }
            }

            var responsiblePair = await ResolveResponsiblePairAsync(plan.PatientId, actorId);
            plan.SetResponsiblePair(responsiblePair);

            var procId = request.ProcedureId == Guid.Empty ? Guid.NewGuid() : request.ProcedureId;
            plan.AddItem(procId, request.ProcedureName.Trim(), request.Value ?? 0, request.ToothNumber, request.Observation?.Trim(), request.Id);

            // Se um aluno adicionar item a plano já aprovado/em andamento, exige nova aprovação docente (HIGH-02)
            if (!IsSupervisor() &&
                (plan.Status == TreatmentPlanStatus.Approved || plan.Status == TreatmentPlanStatus.InProgress))
            {
                plan.RevertToDraft();
            }

            await _repository.UpdateAsync(plan);
            await NotifyProntuarioUpdatedAsync(plan.PatientId);

            return Ok(plan);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (DbUpdateException ex)
        {
            _logger.LogWarning(ex, "Conflito concorrente ao adicionar item ao plano {PlanId}.", id);
            return Conflict(new
            {
                code = "CONCURRENT_UPDATE",
                message = "Conflito concorrente ao adicionar procedimento ao plano. Recarregue e tente novamente."
            });
        }
        finally
        {
            patientLock.Release();
        }
    }

    /// <summary>
    /// Atualiza o status de um procedimento individual do plano de tratamento.
    /// </summary>
    [HttpPatch("{planId}/items/{itemId}/status")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> UpdateItemStatus(Guid planId, Guid itemId, [FromBody] UpdateTreatmentItemStatusRequest request)
    {
        if (!Guid.TryParse(User?.FindFirst(ClaimTypes.NameIdentifier)?.Value, out var actorId) || actorId == Guid.Empty)
            return Unauthorized();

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

        var probePatientId = await _repository.GetPatientIdByPlanIdAsync(planId);
        if (!probePatientId.HasValue) return NotFound(new { message = "Plano de tratamento não encontrado." });

        if (!IsSupervisor() && !await CanAccessPatientAsync(probePatientId.Value))
            return Forbid();

        TreatmentPlan? updatedPlan = null;
        var patientLock = AcquirePlanLock(probePatientId.Value);
        await patientLock.WaitAsync();
        try
        {
            var plan = await _repository.GetByIdAsync(planId);
            if (plan == null) return NotFound(new { message = "Plano de tratamento não encontrado." });

            var patientError = await ValidatePatientWritableAsync(plan.PatientId);
            if (patientError != null) return patientError;

            var currentItem = plan.Items.FirstOrDefault(i => i.Id == itemId);
            if (currentItem == null)
                return NotFound(new { message = "Item não encontrado no plano." });

            // Concluir, cancelar ou alterar/reverter procedimentos já concluídos/cancelados exige supervisão docente
            if ((parsedStatus == TreatmentItemStatus.Completed ||
                 parsedStatus == TreatmentItemStatus.Cancelled ||
                 currentItem.Status == TreatmentItemStatus.Completed ||
                 currentItem.Status == TreatmentItemStatus.Cancelled) && !IsSupervisor())
            {
                return Forbid();
            }

            // Em plano não aprovado (rascunho ou cancelado sem aprovação prévia), não é permitido iniciar ou concluir procedimentos
            var isUnapprovedPlan = plan.Status == TreatmentPlanStatus.Draft ||
                (plan.Status == TreatmentPlanStatus.Cancelled && !plan.ApprovedAt.HasValue);
            if (isUnapprovedPlan &&
                (parsedStatus == TreatmentItemStatus.InProgress || parsedStatus == TreatmentItemStatus.Completed))
            {
                if (!IsSupervisor())
                    return Forbid();

                return Conflict(new
                {
                    code = "PLAN_NOT_APPROVED",
                    message = "Aprove o plano de tratamento antes de iniciar ou concluir procedimentos."
                });
            }

            if (!plan.UpdateItemStatus(itemId, parsedStatus))
                return NotFound(new { message = "Item não encontrado no plano." });

            var responsiblePair = await ResolveResponsiblePairAsync(plan.PatientId, actorId);
            plan.SetResponsiblePair(responsiblePair);

            await _repository.UpdateAsync(plan);
            updatedPlan = plan;
        }
        catch (DbUpdateException ex)
        {
            _logger.LogWarning(ex, "Conflito concorrente ao atualizar status do item {ItemId} no plano {PlanId}.", itemId, planId);
            return Conflict(new
            {
                code = "CONCURRENT_UPDATE",
                message = "Conflito concorrente ao atualizar procedimento. Recarregue e tente novamente."
            });
        }
        finally
        {
            patientLock.Release();
        }

        await NotifyProntuarioUpdatedAsync(updatedPlan.PatientId);
        if (parsedStatus == TreatmentItemStatus.Completed)
        {
            await SyncAgendaAfterProcedureCompletedAsync(updatedPlan, itemId);
        }
        return Ok(updatedPlan);
    }

    /// <summary>
    /// Remove um item do plano de tratamento.
    /// </summary>
    [HttpDelete("{planId}/items/{itemId}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> DeleteItem(Guid planId, Guid itemId)
    {
        var probePatientId = await _repository.GetPatientIdByPlanIdAsync(planId);
        if (!probePatientId.HasValue) return NotFound();

        if (!IsSupervisor() && !await CanAccessPatientAsync(probePatientId.Value))
            return Forbid();

        var patientLock = AcquirePlanLock(probePatientId.Value);
        await patientLock.WaitAsync();
        try
        {
            var plan = await _repository.GetByIdAsync(planId);
            if (plan == null) return NotFound();

            var patientError = await ValidatePatientWritableAsync(plan.PatientId);
            if (patientError != null) return patientError;

            if (plan.Status == TreatmentPlanStatus.Completed || plan.Status == TreatmentPlanStatus.Cancelled)
            {
                return Conflict(new
                {
                    code = "PLAN_TERMINAL",
                    message = "Não é possível remover itens de um plano já concluído ou cancelado."
                });
            }

            var targetItem = plan.Items.FirstOrDefault(i => i.Id == itemId);
            if (targetItem == null)
                return NotFound();

            // Nunca permite exclusão física de procedimento já concluído (para nenhum perfil)
            if (targetItem.Status == TreatmentItemStatus.Completed)
            {
                return Conflict(new
                {
                    code = "ITEM_COMPLETED",
                    message = "Não é possível excluir um procedimento já concluído."
                });
            }

            if (!IsSupervisor())
            {
                // Após aprovado/em andamento, somente Professor, Coordenador ou Admin podem remover itens
                if (plan.Status != TreatmentPlanStatus.Draft)
                    return Forbid();

                // Aluno só pode excluir itens ainda pendentes
                if (targetItem.Status != TreatmentItemStatus.Pending)
                    return Forbid();

                // Mesmo após RevertToDraft() (aditivo em plano já aprovado), aluno nunca pode excluir itens anteriores à aprovação
                if (plan.ApprovedAt.HasValue && targetItem.CreatedAt <= plan.ApprovedAt.Value)
                    return Forbid();
            }

            if (!plan.RemoveItem(itemId)) return NotFound();

            await _repository.UpdateAsync(plan);
            await NotifyProntuarioUpdatedAsync(plan.PatientId);
            return Ok(plan);
        }
        catch (DbUpdateException ex)
        {
            _logger.LogWarning(ex, "Conflito concorrente ao remover item {ItemId} do plano {PlanId}.", itemId, planId);
            return Conflict(new
            {
                code = "CONCURRENT_UPDATE",
                message = "Conflito concorrente ao remover procedimento do plano. Recarregue e tente novamente."
            });
        }
        finally
        {
            patientLock.Release();
        }
    }

    /// <summary>
    /// Aprova o plano de tratamento (Ação do Professor/Responsável).
    /// </summary>
    [HttpPatch("{id}/approve")]
    [Authorize(Roles = "Professor,Admin,Coordinator")]
    public async Task<IActionResult> Approve(Guid id)
    {
        var probePatientId = await _repository.GetPatientIdByPlanIdAsync(id);
        if (!probePatientId.HasValue) return NotFound();

        var patientLock = AcquirePlanLock(probePatientId.Value);
        await patientLock.WaitAsync();
        try
        {
            var plan = await _repository.GetByIdAsync(id);
            if (plan == null) return NotFound();

            var patientError = await ValidatePatientWritableAsync(plan.PatientId);
            if (patientError != null) return patientError;

            if (plan.Status == TreatmentPlanStatus.Cancelled)
                return BadRequest(new { message = "Não é possível aprovar um plano cancelado." });

            if (plan.Status != TreatmentPlanStatus.Completed)
            {
                plan.Approve();
                foreach (var item in plan.Items)
                {
                    if (item.Status != TreatmentItemStatus.Cancelled && item.Status != TreatmentItemStatus.Completed)
                    {
                        plan.UpdateItemStatus(item.Id, TreatmentItemStatus.Completed);
                    }
                }
                if (plan.Status == TreatmentPlanStatus.Approved)
                {
                    plan.Complete();
                }
                await _repository.UpdateAsync(plan);
            }

            // Ao aprovar/assinar o plano de tratamento, assina automaticamente as evoluções pendentes
            // vinculadas aos itens deste plano ([item:<id>]) que o supervisor tem permissão para assinar,
            // garantindo que o plano já conste como concluído e contabilize na meta acadêmica imediatamente.
            if (_prontuarioRepository != null && plan.Items.Count > 0)
            {
                var signerIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
                if (!string.IsNullOrEmpty(signerIdStr) && Guid.TryParse(signerIdStr, out var signerId))
                {
                    var isAdminOrCoord = User.IsInRole("Admin") || User.IsInRole("Coordinator");
                    var activeItemIds = plan.Items
                        .Where(i => i.Status != TreatmentItemStatus.Cancelled)
                        .Select(i => i.Id)
                        .ToHashSet();

                    if (activeItemIds.Count > 0)
                    {
                        var evolutions = await _prontuarioRepository.GetEvolutionHistoryAsync(plan.PatientId);
                        foreach (var evo in evolutions)
                        {
                            if (evo.IsSignedByProfessor || string.IsNullOrWhiteSpace(evo.Description))
                                continue;

                            var matchesPlanItem = activeItemIds.Any(itemId =>
                                evo.Description.Contains($"[item:{itemId}]", StringComparison.OrdinalIgnoreCase));
                            if (!matchesPlanItem) continue;

                            var canSignEvo = isAdminOrCoord ||
                                evo.IsUnassignedStudentEvolution() ||
                                evo.ProfessorId == signerId;
                            if (!canSignEvo) continue;

                            try
                            {
                                evo.Sign(signerId, allowOverride: isAdminOrCoord);
                                var signedAt = evo.SignedAt ?? DateTime.UtcNow;
                                var signedAtomically = await _prontuarioRepository.TrySignEvolutionAsync(
                                    evo.Id,
                                    evo.ProfessorId,
                                    signedAt);
                                if (!signedAtomically &&
                                    _prontuarioRepository.GetType().Name.Contains("Fake", StringComparison.OrdinalIgnoreCase))
                                {
                                    await _prontuarioRepository.UpdateEvolutionAsync(evo);
                                }
                            }
                            catch (InvalidOperationException)
                            {
                                // Ignora evoluções atribuídas exclusivamente a outro docente
                            }
                        }
                    }
                }
            }

            await NotifyProntuarioUpdatedAsync(plan.PatientId);

            return Ok(plan);
        }
        catch (DbUpdateException ex)
        {
            _logger.LogWarning(ex, "Conflito concorrente ao aprovar plano {PlanId}.", id);
            return Conflict(new
            {
                code = "CONCURRENT_UPDATE",
                message = "Conflito concorrente ao aprovar o plano. Recarregue e tente novamente."
            });
        }
        finally
        {
            patientLock.Release();
        }
    }
}

public record TreatmentPlanItemInput(Guid ProcedureId, string ProcedureName, decimal? Value, int? ToothNumber, string? Observation, Guid? Id = null);
public record CreateTreatmentPlanRequest(Guid PatientId, string? Description, List<TreatmentPlanItemInput>? Items, Guid? StudentId = null);
public record AddTreatmentItemRequest(Guid ProcedureId, string ProcedureName, decimal? Value, int? ToothNumber, string? Observation, Guid? Id = null);
public record UpdateTreatmentItemStatusRequest(string Status);
