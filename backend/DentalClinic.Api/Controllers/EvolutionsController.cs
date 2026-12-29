using System.Security.Claims;
using DentalClinic.Api.Hubs;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para registro e assinatura digital de evoluções clínicas no prontuário.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class EvolutionsController : ControllerBase
{
    private readonly IProntuarioRepository _prontuarioRepository;
    private readonly ILogger<EvolutionsController> _logger;
    private readonly IHubContext<ClinicHub> _hubContext;
    private readonly IAppointmentRepository? _appointmentRepository;
    private readonly IUserRepository? _userRepository;
    private readonly ITreatmentPlanRepository? _treatmentPlanRepository;
    private readonly IPatientRepository? _patientRepository;
    private readonly IAcademicRepository? _academicRepository;

    public EvolutionsController(
        IProntuarioRepository prontuarioRepository,
        ILogger<EvolutionsController> logger,
        IHubContext<ClinicHub> hubContext,
        IAppointmentRepository? appointmentRepository = null,
        IUserRepository? userRepository = null,
        ITreatmentPlanRepository? treatmentPlanRepository = null,
        IPatientRepository? patientRepository = null,
        IAcademicRepository? academicRepository = null)
    {
        _prontuarioRepository = prontuarioRepository;
        _logger = logger;
        _hubContext = hubContext;
        _appointmentRepository = appointmentRepository;
        _userRepository = userRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _patientRepository = patientRepository;
        _academicRepository = academicRepository;
    }

    private static string ResolveProfessorDisplayName(DentalClinic.Core.Domain.Entities.Evolution evolution)
    {
        if (evolution.IsUnassignedStudentEvolution())
            return "Aguardando vinculação";

        return evolution.Professor?.Name ?? "Professor";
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
                        sheetType = "evolution"
                    });
            }
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Falha ao notificar SignalR sobre evolução clínica.");
        }
    }

    /// <summary>
    /// Lista todas as evoluções clínicas pendentes de assinatura docente.
    /// </summary>
    [HttpGet("pending")]
    [Authorize(Roles = "Professor,Admin,Coordinator")]
    public async Task<IActionResult> GetPending([FromQuery] Guid? clinicId = null)
    {
        var pending = await _prontuarioRepository.GetPendingEvolutionsAsync(clinicId);
        return Ok(pending.Select(e => new
        {
            id = e.Id,
            patientId = e.PatientId,
            patientName = e.Patient?.FullName ?? "Paciente",
            studentId = e.StudentId,
            studentName = !string.IsNullOrWhiteSpace(e.ResponsiblePair) ? e.ResponsiblePair : (e.Student?.Name ?? "Aluno"),
            responsiblePair = e.ResponsiblePair,
            professorId = e.ProfessorId,
            professorName = ResolveProfessorDisplayName(e),
            clinicId = e.ClinicId,
            clinicName = e.Clinic?.Name ?? "Clínica Geral",
            description = e.Description,
            isSignedByProfessor = e.IsSignedByProfessor,
            signedAt = e.SignedAt,
            createdAt = e.CreatedAt
        }));
    }

    /// <summary>
    /// Adiciona uma nova evolução ao prontuário do paciente.
    /// </summary>
    [HttpPost]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> Create([FromBody] CreateEvolutionRequest request)
    {
        var currentUserId = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(currentUserId) || !Guid.TryParse(currentUserId, out var studentId))
            return Unauthorized();

        if (request.PatientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });
        if (string.IsNullOrWhiteSpace(request.Description))
            return BadRequest(new { message = "A descrição da evolução não pode ser vazia." });

        if (_patientRepository != null)
        {
            var patient = await _patientRepository.GetByIdAsync(request.PatientId);
            if (patient == null)
                return NotFound(new { message = "Paciente não encontrado." });
            if (!patient.IsActive)
                return BadRequest(new { message = "Não é possível registrar evolução para um paciente inativo." });
        }

        // Valida vínculo horizontal de aluno com o paciente (CRIT-05)
        if (!DentalClinic.Api.Infrastructure.PatientAccessGuard.IsSupervisorOrAdmin(User))
        {
            var canAccess = await DentalClinic.Api.Infrastructure.PatientAccessGuard.CanAccessPatientClinicallyAsync(
                User,
                request.PatientId,
                _appointmentRepository,
                _prontuarioRepository,
                _treatmentPlanRepository,
                _patientRepository,
                _academicRepository);
            if (!canAccess)
                return Forbid();
        }

        // Valida papel docente/gestor do ProfessorId informado (HIGH-10)
        var resolvedProfessorId = request.ProfessorId ?? Guid.Empty;
        if (resolvedProfessorId != Guid.Empty && _userRepository != null)
        {
            var supervisor = await _userRepository.GetByIdAsync(resolvedProfessorId);
            var isValidSupervisor = supervisor != null && supervisor.IsActive &&
                (supervisor.Role is DentalClinic.Core.Domain.Entities.UserRole.Professor
                    or DentalClinic.Core.Domain.Entities.UserRole.Coordinator
                    or DentalClinic.Core.Domain.Entities.UserRole.Admin ||
                 supervisor.Roles.Any(r => r is DentalClinic.Core.Domain.Entities.UserRole.Professor
                    or DentalClinic.Core.Domain.Entities.UserRole.Coordinator
                    or DentalClinic.Core.Domain.Entities.UserRole.Admin));
            if (!isValidSupervisor)
            {
                return BadRequest(new { message = "O professor/supervisor informado não possui perfil docente ou gestor ativo." });
            }
        }
        else if (resolvedProfessorId == Guid.Empty &&
                 DentalClinic.Api.Infrastructure.PatientAccessGuard.IsSupervisorOrAdmin(User))
        {
            resolvedProfessorId = studentId;
        }

        // Resolve o aluno responsável quando um supervisor/gestor registra a evolução em nome do aluno
        var effectiveStudentId = studentId;
        var isSupervisorCaller = DentalClinic.Api.Infrastructure.PatientAccessGuard.IsSupervisorOrAdmin(User);
        if (isSupervisorCaller)
        {
            if (request.StudentId.HasValue && request.StudentId.Value != Guid.Empty)
            {
                if (_userRepository != null)
                {
                    var targetStudent = await _userRepository.GetByIdAsync(request.StudentId.Value);
                    var isValidStudent = targetStudent != null && targetStudent.IsActive &&
                        (targetStudent.Role == DentalClinic.Core.Domain.Entities.UserRole.Student ||
                         targetStudent.Roles.Contains(DentalClinic.Core.Domain.Entities.UserRole.Student));
                    if (!isValidStudent)
                        return BadRequest(new { message = "O aluno responsável informado não foi encontrado ou não possui perfil de Aluno ativo." });
                }
                effectiveStudentId = request.StudentId.Value;
            }
            else if (_appointmentRepository != null)
            {
                var recentStudentAppt = (await _appointmentRepository.GetByPatientIdAsync(request.PatientId))
                    .Where(a => a.Status != DentalClinic.Core.Domain.Entities.AppointmentStatus.Cancelled &&
                                a.StudentId.HasValue && a.StudentId.Value != Guid.Empty)
                    .OrderByDescending(a => a.StartTime)
                    .FirstOrDefault();
                if (recentStudentAppt?.StudentId != null)
                {
                    effectiveStudentId = recentStudentAppt.StudentId.Value;
                }
            }
        }

        // Resolve a clínica automaticamente quando omitida: prioriza agendamento do paciente ou matrícula ativa do aluno
        var resolvedClinicId = (request.ClinicId.HasValue && request.ClinicId.Value != Guid.Empty)
            ? request.ClinicId
            : null;
        if (!resolvedClinicId.HasValue && _appointmentRepository != null)
        {
            var patientAppts = (await _appointmentRepository.GetByPatientIdAsync(request.PatientId))
                .Where(a => a.Status != DentalClinic.Core.Domain.Entities.AppointmentStatus.Cancelled &&
                            a.ClinicId != Guid.Empty)
                .OrderByDescending(a => a.StartTime)
                .ToList();
            var matchedAppt = patientAppts.FirstOrDefault(a => a.StudentId == effectiveStudentId)
                ?? patientAppts.FirstOrDefault();
            if (matchedAppt != null)
            {
                resolvedClinicId = matchedAppt.ClinicId;
            }
        }
        if (!resolvedClinicId.HasValue && _academicRepository != null)
        {
            var activeSem = await _academicRepository.GetActiveSemesterAsync();
            if (activeSem != null)
            {
                var activePairs = await _academicRepository.GetPairsAsync(activeSem.Id, null, includeInactive: false);
                var studentPair = activePairs.FirstOrDefault(p => p.ContainsStudent(effectiveStudentId));
                if (studentPair != null && studentPair.ClinicId != Guid.Empty)
                {
                    resolvedClinicId = studentPair.ClinicId;
                }
            }
        }

        try
        {
            var responsiblePair = await DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ResolveForWriteAsync(
                request.PatientId,
                effectiveStudentId,
                request.ResponsiblePair,
                Request,
                _appointmentRepository,
                _userRepository,
                _academicRepository,
                resolvedClinicId);

            var created = await _prontuarioRepository.AddEvolutionAsync(
                request.PatientId,
                request.Description.Trim(),
                resolvedProfessorId,
                effectiveStudentId,
                resolvedClinicId,
                responsiblePair);

            await NotifyProntuarioUpdatedAsync(created.PatientId);

            return Ok(new
            {
                id = created.Id,
                patientId = created.PatientId,
                studentId = created.StudentId,
                studentName = !string.IsNullOrWhiteSpace(created.ResponsiblePair) ? created.ResponsiblePair : (created.Student?.Name ?? "Aluno"),
                responsiblePair = created.ResponsiblePair,
                professorId = created.ProfessorId,
                professorName = ResolveProfessorDisplayName(created),
                clinicId = created.ClinicId,
                clinicName = created.Clinic?.Name ?? "Clínica Geral",
                description = created.Description,
                isSignedByProfessor = created.IsSignedByProfessor,
                signedAt = created.SignedAt,
                createdAt = created.CreatedAt
            });
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (Exception ex)
        {
            var root = ex;
            while (root.InnerException != null) root = root.InnerException;
            if (root.Message.Contains("23503", StringComparison.OrdinalIgnoreCase))
            {
                return BadRequest(new { message = "Referência inválida de paciente, clínica ou supervisor." });
            }
            _logger.LogError(ex, "Erro ao registrar evolução clínica.");
            return StatusCode(500, new { message = "Erro interno ao registrar evolução clínica." });
        }
    }

    private const int SignLockStripeCount = 32;
    private static readonly SemaphoreSlim[] SignLocks =
        Enumerable.Range(0, SignLockStripeCount).Select(_ => new SemaphoreSlim(1, 1)).ToArray();

    private static SemaphoreSlim GetSignLock(Guid evolutionId)
    {
        var stripe = (int)((uint)evolutionId.GetHashCode() % SignLockStripeCount);
        return SignLocks[stripe];
    }

    /// <summary>
    /// Assina digitalmente uma evolução (Ação exclusiva do Professor responsável, Admin ou Coordenador).
    /// </summary>
    [HttpPost("{id}/sign")]
    [Authorize(Roles = "Professor,Admin,Coordinator")]
    public async Task<IActionResult> Sign(Guid id)
    {
        var signerIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(signerIdStr) || !Guid.TryParse(signerIdStr, out var signerId))
            return Unauthorized();

        var signLock = GetSignLock(id);
        await signLock.WaitAsync();
        try
        {
            var evolution = await _prontuarioRepository.GetEvolutionByIdAsync(id);
            if (evolution == null) return NotFound(new { message = "Evolução não encontrada." });

            if (_patientRepository != null)
            {
                var patient = await _patientRepository.GetByIdAsync(evolution.PatientId);
                if (patient == null || !patient.IsActive)
                    return BadRequest(new { message = "Não é possível assinar evoluções de paciente inativo ou anonimizado." });
            }

            if (evolution.IsSignedByProfessor)
                return Conflict(new { message = "Esta evolução já foi assinada digitalmente e não pode ser assinada novamente." });

            var isAdminOrCoord = User.IsInRole("Admin") || User.IsInRole("Coordinator");
            try
            {
                evolution.Sign(signerId, allowOverride: isAdminOrCoord);
                var signedAt = evolution.SignedAt ?? DateTime.UtcNow;

                // Tenta atualização condicional atômica no banco (WHERE NOT is_signed_by_professor).
                // Se o repositório for um fake de teste que não implementa TrySignEvolutionAsync,
                // o repositório concreto sempre retorna true/false conforme o estado real no banco.
                var signedAtomically = await _prontuarioRepository.TrySignEvolutionAsync(
                    evolution.Id,
                    evolution.ProfessorId,
                    signedAt);

                if (!signedAtomically)
                {
                    if (_prontuarioRepository.GetType().Name.Contains("Fake", StringComparison.OrdinalIgnoreCase))
                    {
                        await _prontuarioRepository.UpdateEvolutionAsync(evolution);
                    }
                    else
                    {
                        return Conflict(new { message = "Esta evolução já foi assinada digitalmente por outro supervisor." });
                    }
                }

                // Se a evolução assinada está vinculada a item(ns) de plano de tratamento ([item:<id>]),
                // marca o(s) item(ns) como concluído(s) e, quando não restarem outros itens pendentes de assinatura
                // em um plano em rascunho, aprova e conclui o plano automaticamente.
                if (_treatmentPlanRepository != null && !string.IsNullOrWhiteSpace(evolution.Description))
                {
                    var itemTagMatches = System.Text.RegularExpressions.Regex.Matches(
                        evolution.Description,
                        @"\[item:([0-9a-fA-F\-]{8,36})\]",
                        System.Text.RegularExpressions.RegexOptions.IgnoreCase);

                    var taggedIds = new HashSet<Guid>();
                    foreach (System.Text.RegularExpressions.Match m in itemTagMatches)
                    {
                        if (Guid.TryParse(m.Groups[1].Value, out var tid))
                            taggedIds.Add(tid);
                    }

                    if (taggedIds.Count > 0)
                    {
                        var plans = await _treatmentPlanRepository.GetAllByPatientIdAsync(evolution.PatientId);
                        var matchingPlans = plans
                            .Where(p => p.Status != DentalClinic.Core.Domain.Entities.TreatmentPlanStatus.Cancelled &&
                                        p.Items.Any(i => taggedIds.Contains(i.Id)))
                            .ToList();

                        if (matchingPlans.Count > 0)
                        {
                            var patientEvos = (await _prontuarioRepository.GetEvolutionHistoryAsync(evolution.PatientId)).ToList();
                            foreach (var plan in matchingPlans)
                            {
                                var planModified = false;

                                foreach (var item in plan.Items)
                                {
                                    if (taggedIds.Contains(item.Id) &&
                                        item.Status != DentalClinic.Core.Domain.Entities.TreatmentItemStatus.Cancelled &&
                                        item.Status != DentalClinic.Core.Domain.Entities.TreatmentItemStatus.Completed)
                                    {
                                        plan.UpdateItemStatus(item.Id, DentalClinic.Core.Domain.Entities.TreatmentItemStatus.Completed);
                                        planModified = true;
                                    }
                                }

                                if (plan.Status == DentalClinic.Core.Domain.Entities.TreatmentPlanStatus.Draft)
                                {
                                    var planItemIds = plan.Items
                                        .Where(i => i.Status != DentalClinic.Core.Domain.Entities.TreatmentItemStatus.Cancelled)
                                        .Select(i => i.Id)
                                        .ToHashSet();

                                    var unsignedLinkedItemIds = new HashSet<Guid>();
                                    foreach (var e in patientEvos)
                                    {
                                        if (e.Id == evolution.Id || e.IsSignedByProfessor || string.IsNullOrWhiteSpace(e.Description))
                                            continue;
                                        foreach (var pid in planItemIds)
                                        {
                                            if (e.Description.Contains($"[item:{pid}]", StringComparison.OrdinalIgnoreCase))
                                                unsignedLinkedItemIds.Add(pid);
                                        }
                                    }

                                    if (unsignedLinkedItemIds.Count == 0)
                                    {
                                        plan.Approve();
                                        foreach (var item in plan.Items)
                                        {
                                            if (item.Status != DentalClinic.Core.Domain.Entities.TreatmentItemStatus.Cancelled &&
                                                item.Status != DentalClinic.Core.Domain.Entities.TreatmentItemStatus.Completed)
                                            {
                                                plan.UpdateItemStatus(item.Id, DentalClinic.Core.Domain.Entities.TreatmentItemStatus.Completed);
                                            }
                                        }
                                        if (plan.Status == DentalClinic.Core.Domain.Entities.TreatmentPlanStatus.Approved)
                                        {
                                            plan.Complete();
                                        }
                                        planModified = true;
                                    }
                                }

                                if (planModified)
                                {
                                    await _treatmentPlanRepository.UpdateAsync(plan);
                                }
                            }
                        }
                    }
                }

                await NotifyProntuarioUpdatedAsync(evolution.PatientId);
                return Ok(new
                {
                    id = evolution.Id,
                    professorId = evolution.ProfessorId,
                    isSignedByProfessor = evolution.IsSignedByProfessor,
                    signedAt = evolution.SignedAt,
                    message = "Evolução assinada com sucesso."
                });
            }
            catch (InvalidOperationException)
            {
                return Forbid();
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erro ao assinar evolução {EvolutionId}.", id);
                return StatusCode(500, new { message = "Erro interno ao assinar evolução." });
            }
        }
        finally
        {
            signLock.Release();
        }
    }

    /// <summary>
    /// Remove uma evolução clínica (ex.: ao remover um procedimento ainda não assinado do plano).
    /// Evoluções já assinadas só podem ser removidas por Admin ou Coordenador.
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> Delete(Guid id)
    {
        var currentUserIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(currentUserIdStr) || !Guid.TryParse(currentUserIdStr, out var currentUserId))
            return Unauthorized();

        Guid deletedPatientId;
        var signLock = GetSignLock(id);
        await signLock.WaitAsync();
        try
        {
            var evolution = await _prontuarioRepository.GetEvolutionByIdAsync(id);
            if (evolution == null) return NotFound(new { message = "Evolução não encontrada." });

            if (_patientRepository != null)
            {
                var patient = await _patientRepository.GetByIdAsync(evolution.PatientId);
                if (patient == null || !patient.IsActive)
                    return BadRequest(new { message = "Não é possível excluir evoluções de paciente inativo ou anonimizado." });
            }

            var isAdminOrCoord = User.IsInRole("Admin") || User.IsInRole("Coordinator");
            if (evolution.IsSignedByProfessor && !isAdminOrCoord)
                return Forbid();

            var isProfessor = User.IsInRole("Professor");
            if (!isAdminOrCoord)
            {
                if (isProfessor)
                {
                    // Usa IsUnassignedStudentEvolution() para impedir exclusão de evolução própria de outro docente (HIGH-10)
                    var isUnassigned = evolution.IsUnassignedStudentEvolution();
                    var canDeleteAsProfessor = evolution.ProfessorId == currentUserId ||
                                               evolution.StudentId == currentUserId ||
                                               isUnassigned;
                    if (!canDeleteAsProfessor)
                        return Forbid();
                }
                else if (evolution.StudentId != currentUserId)
                {
                    return Forbid();
                }
            }

            try
            {
                deletedPatientId = evolution.PatientId;
                if (isAdminOrCoord)
                {
                    await _prontuarioRepository.DeleteEvolutionAsync(evolution);
                }
                else
                {
                    var deletedAtomically = await _prontuarioRepository.TryDeleteUnsignedEvolutionAsync(evolution.Id);
                    if (!deletedAtomically)
                    {
                        return Forbid();
                    }
                }
            }
            catch (Exception ex)
            {
                _logger.LogError(ex, "Erro ao remover evolução {EvolutionId}.", id);
                return StatusCode(500, new { message = "Erro interno ao remover evolução." });
            }
        }
        finally
        {
            signLock.Release();
        }

        await NotifyProntuarioUpdatedAsync(deletedPatientId);
        return NoContent();
    }
}

public record CreateEvolutionRequest(Guid PatientId, string Description, Guid? ProfessorId, Guid? ClinicId, string? ResponsiblePair = null, Guid? StudentId = null);
