using System.Globalization;
using System.Security.Claims;
using System.Text;
using System.Text.Json;
using System.Text.RegularExpressions;
using DentalClinic.Api.Hubs;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using Microsoft.EntityFrameworkCore;
using Npgsql;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para gestão de agendamentos e horários da clínica.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class AppointmentsController : ControllerBase
{
    private readonly IAppointmentRepository _appointmentRepository;
    private readonly IUserRepository _userRepository;
    private readonly IPatientRepository _patientRepository;
    private readonly IClinicRepository _clinicRepository;
    private readonly ILogger<AppointmentsController> _logger;
    private readonly IHubContext<ClinicHub> _hubContext;
    private readonly IWaitListRepository? _waitListRepository;
    private readonly ITreatmentPlanRepository? _treatmentPlanRepository;
    private readonly IProntuarioRepository? _prontuarioRepository;
    private readonly IAcademicRepository? _academicRepository;
    private readonly DentalClinic.Api.Infrastructure.IAppointmentBookingLockProvider _bookingLockProvider;

    public AppointmentsController(
        IAppointmentRepository appointmentRepository,
        IUserRepository userRepository,
        IPatientRepository patientRepository,
        IClinicRepository clinicRepository,
        ILogger<AppointmentsController> logger,
        IHubContext<ClinicHub> hubContext,
        IWaitListRepository? waitListRepository = null,
        ITreatmentPlanRepository? treatmentPlanRepository = null,
        IProntuarioRepository? prontuarioRepository = null,
        IAcademicRepository? academicRepository = null,
        DentalClinic.Api.Infrastructure.IAppointmentBookingLockProvider? bookingLockProvider = null)
    {
        _appointmentRepository = appointmentRepository;
        _userRepository = userRepository;
        _patientRepository = patientRepository;
        _clinicRepository = clinicRepository;
        _logger = logger;
        _hubContext = hubContext;
        _waitListRepository = waitListRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _prontuarioRepository = prontuarioRepository;
        _academicRepository = academicRepository;
        _bookingLockProvider = bookingLockProvider ?? DentalClinic.Api.Infrastructure.AppointmentBookingLocks.DefaultProvider;
    }

    private async Task<HashSet<Guid>> GetEligibleStudentIdsAsync(Guid? currentUserId)
    {
        var ids = new HashSet<Guid>();
        if (!currentUserId.HasValue || currentUserId.Value == Guid.Empty)
            return ids;
        ids.Add(currentUserId.Value);
        if (_academicRepository != null)
        {
            var partners = await _academicRepository.GetActivePartnerStudentIdsAsync(currentUserId.Value);
            foreach (var partnerId in partners)
            {
                if (partnerId != Guid.Empty) ids.Add(partnerId);
            }
        }
        return ids;
    }

    internal static Task<IDisposable> AcquireBookingLockAsync(DateTime startTimeUtc, DateTime endTimeUtc) =>
        DentalClinic.Api.Infrastructure.AppointmentBookingLocks.AcquireDateLocksAsync(startTimeUtc, endTimeUtc);

    internal static Task<IDisposable> AcquireBookingLockAsync(IEnumerable<(DateTime StartUtc, DateTime EndUtc)> ranges) =>
        DentalClinic.Api.Infrastructure.AppointmentBookingLocks.AcquireDateLocksAsync(ranges);

    public static bool IsSchedulingConflictDbException(Exception ex)
    {
        for (var current = ex; current != null; current = current.InnerException)
        {
            if (current is PostgresException pg &&
                (pg.SqlState == PostgresErrorCodes.ExclusionViolation ||
                 pg.SqlState == PostgresErrorCodes.SerializationFailure ||
                 pg.SqlState == PostgresErrorCodes.DeadlockDetected))
            {
                return true;
            }
        }
        return false;
    }

    public static string ResolveSchedulingConflictMessage(Exception ex, string defaultMessage)
    {
        for (var current = ex; current != null; current = current.InnerException)
        {
            if (current is PostgresException pg && pg.SqlState == PostgresErrorCodes.ExclusionViolation)
            {
                if (string.Equals(pg.ConstraintName, "uq_agendamentos_student_active_overlap", StringComparison.OrdinalIgnoreCase))
                    return "A dupla/aluno selecionada já possui atendimento agendado neste horário.";
                if (string.Equals(pg.ConstraintName, "uq_agendamentos_professor_cross_clinic_overlap", StringComparison.OrdinalIgnoreCase))
                    return "O professor selecionado já está alocado em outra clínica neste horário.";
                if (string.Equals(pg.ConstraintName, "uq_agendamentos_patient_active_overlap", StringComparison.OrdinalIgnoreCase))
                    return "Este paciente já possui outro agendamento conflitante neste mesmo horário.";
            }
        }
        return defaultMessage;
    }

    private Guid? GetCurrentUserId()
    {
        var raw = User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        return Guid.TryParse(raw, out var id) && id != Guid.Empty ? id : null;
    }

    private async Task<HashSet<Guid>> ResolveStudentConflictIdsAsync(Guid? studentId)
    {
        var ids = new HashSet<Guid>();
        if (!studentId.HasValue || studentId.Value == Guid.Empty) return ids;
        ids.Add(studentId.Value);
        if (_academicRepository != null)
        {
            var partners = await _academicRepository.GetActivePartnerStudentIdsAsync(studentId.Value);
            foreach (var partnerId in partners)
            {
                if (partnerId != Guid.Empty)
                    ids.Add(partnerId);
            }
        }
        return ids;
    }

    private async Task<string?> CheckSchedulingConflictAsync(
        Guid clinicId,
        int clinicCapacity,
        Guid patientId,
        Guid? studentId,
        string? studentName,
        Guid? professorId,
        string? professorName,
        DateTime startTime,
        DateTime endTime,
        Guid? excludeAppointmentId = null)
    {
        var overlappingAll = (await _appointmentRepository.GetByRangeAsync(startTime, endTime, null))
            .Where(a => (!excludeAppointmentId.HasValue || a.Id != excludeAppointmentId.Value)
                        && IsBlockingStatus(a.Status)
                        && a.StartTime < endTime
                        && a.EndTime > startTime)
            .ToList();

        var safeCapacity = Math.Max(1, clinicCapacity);
        var clinicOverlapCount = overlappingAll.Count(a => a.ClinicId == clinicId);
        if (clinicOverlapCount >= safeCapacity)
            return $"Capacidade esgotada nesta clínica neste horário ({clinicOverlapCount}/{safeCapacity} cadeira(s) ocupada(s)).";

        if (overlappingAll.Any(a => a.PatientId == patientId))
            return "Este paciente já possui outro agendamento neste mesmo horário.";

        var studentConflictIds = await ResolveStudentConflictIdsAsync(studentId);
        var normStudent = NormalizeName(studentName);
        if ((studentConflictIds.Count > 0 || !string.IsNullOrEmpty(normStudent)) &&
            overlappingAll.Any(a =>
                (studentConflictIds.Count > 0 && a.StudentId.HasValue && studentConflictIds.Contains(a.StudentId.Value)) ||
                (!string.IsNullOrEmpty(normStudent) && !string.IsNullOrEmpty(a.StudentName) && NormalizeName(a.StudentName) == normStudent)))
        {
            var label = string.IsNullOrWhiteSpace(studentName) ? "selecionada" : $"\"{studentName}\"";
            return $"A dupla/aluno {label} já possui atendimento agendado neste horário.";
        }

        var hasProfessorId = professorId.HasValue && professorId.Value != Guid.Empty;
        var normProfessor = NormalizeName(professorName);
        if ((hasProfessorId || !string.IsNullOrEmpty(normProfessor)) &&
            overlappingAll.Any(a =>
                a.ClinicId != clinicId &&
                ((hasProfessorId && a.ProfessorId == professorId) ||
                 (!string.IsNullOrEmpty(normProfessor) && !string.IsNullOrEmpty(a.ProfessorName) && NormalizeName(a.ProfessorName) == normProfessor))))
        {
            var label = string.IsNullOrWhiteSpace(professorName) ? "selecionado" : $"\"{professorName}\"";
            return $"O professor {label} já está alocado em outra clínica neste horário.";
        }

        return null;
    }

    private static readonly Dictionary<Guid, string> LegacyDeterministicClinicNames = new()
    {
        [Guid.Parse("d502762e-ea17-58c8-a6f1-c6411b2fc980")] = "Clinica I",
        [Guid.Parse("60a9416e-1abd-57d5-9f47-fa96c248e9b8")] = "Clinica II",
        [Guid.Parse("290d2cd7-1c89-573b-a963-22a7ab246a4d")] = "Clinica III",
        [Guid.Parse("6b26aa0d-aa35-5ce6-af4b-425473ad9cae")] = "Clinica IV",
        [Guid.Parse("d4d1d4be-420e-5e7e-aa97-3e0f3a10dbfd")] = "Clinica V",
        [Guid.Parse("5b634cc2-2e86-5dd6-8087-65083457185a")] = "Clinica Integrada Infantil",
        [Guid.Parse("4c63ead2-3450-5e19-abe9-d4bfd2cbc048")] = "Clinica de Emergência",
        [Guid.Parse("5c2d2861-af19-5b42-960b-e733383c2005")] = "Clinica Integrada Adulto I",
        [Guid.Parse("c51bd540-63b7-55ac-a5b3-3dff10456bc7")] = "Clinica Integrada Adulto II",
        [Guid.Parse("a1c3ab4d-0cc3-57c4-8959-5104e5265ec1")] = "Clinica de DTM",
        [Guid.Parse("c4a77fa1-57e0-5685-b28c-a0ef2193f222")] = "Clinica de Odontopediatria"
    };

    private static string NormalizeName(string? name)
    {
        if (string.IsNullOrWhiteSpace(name)) return string.Empty;
        var decomposed = name.Trim().Normalize(NormalizationForm.FormD);
        var sb = new StringBuilder(decomposed.Length);
        foreach (var ch in decomposed)
        {
            if (CharUnicodeInfo.GetUnicodeCategory(ch) != UnicodeCategory.NonSpacingMark)
            {
                sb.Append(char.ToLowerInvariant(ch));
            }
        }
        return Regex.Replace(sb.ToString(), @"\s+", " ");
    }

    private async Task<Guid?> ResolveClinicFilterAsync(Guid? clinicId, List<Clinic> clinics)
    {
        var effectiveClinicId = clinicId;
        if (effectiveClinicId.HasValue &&
            !clinics.Any(c => c.Id == effectiveClinicId.Value) &&
            LegacyDeterministicClinicNames.TryGetValue(effectiveClinicId.Value, out var mappedClinicName))
        {
            var normalizedTarget = NormalizeName(mappedClinicName);
            var matched = clinics.FirstOrDefault(c => NormalizeName(c.Name) == normalizedTarget);
            if (matched != null) effectiveClinicId = matched.Id;
        }
        return await Task.FromResult(effectiveClinicId);
    }

    /// <summary>
    /// Recupera um agendamento específico pelo ID (necessário para reconciliação offline do cliente - CRIT-10).
    /// </summary>
    [HttpGet("{id:guid}")]
    public async Task<IActionResult> GetById(Guid id)
    {
        var appointment = await _appointmentRepository.GetByIdAsync(id);
        if (appointment == null) return NotFound();

        var isStudentOnly = User?.Identity?.IsAuthenticated == true &&
                            User.IsInRole("Student") &&
                            !CanManageSchedule();
        var isClaimableOpen = isStudentOnly &&
                              !appointment.StudentId.HasValue &&
                              appointment.Status == AppointmentStatus.Arrived;

        if (!await IsStudentAllowedForAppointmentAsync(appointment) && !isClaimableOpen)
            return Forbid();

        string? clinicName = null;
        if (_clinicRepository != null)
        {
            var clinic = await _clinicRepository.GetByIdAsync(appointment.ClinicId);
            clinicName = clinic?.Name;
        }

        var response = new AppointmentResponse(appointment, clinicName);
        if (isClaimableOpen)
        {
            response = response with { Notes = null };
        }
        return Ok(response);
    }

    private const int MaxGetByRangeDays = 730;

    /// <summary>
    /// Recupera agendamentos em um intervalo de tempo (com suporte opcional a paginação via page/pageSize
    /// e cabeçalhos X-Total-Count, X-Page e X-Page-Size, mantendo compatibilidade total com clientes existentes).
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> GetByRange(
        [FromQuery] DateTime start,
        [FromQuery] DateTime end,
        [FromQuery] Guid? clinicId = null,
        [FromQuery] int? page = null,
        [FromQuery] int? pageSize = null)
    {
        start = NormalizeUtc(start);
        end = NormalizeUtc(end);

        if (end < start)
            return BadRequest(new { message = "A data final deve ser posterior à data inicial." });
        if ((end - start).TotalDays > MaxGetByRangeDays)
            return BadRequest(new { message = $"O intervalo máximo permitido por consulta é de {MaxGetByRangeDays} dias." });

        var clinics = (await _clinicRepository.GetAllAsync(includeInactive: true)).ToList();
        var effectiveClinicId = await ResolveClinicFilterAsync(clinicId, clinics);
        var clinicNamesById = clinics.ToDictionary(c => c.Id, c => c.Name);

        var isStudentOnly = User?.Identity?.IsAuthenticated == true &&
                            User.IsInRole("Student") &&
                            !CanManageSchedule();
        var isPaginated = page.HasValue || pageSize.HasValue;
        var safePage = Math.Max(1, page ?? 1);
        var safePageSize = Math.Clamp(pageSize ?? 200, 1, 500);

        if (!isStudentOnly && isPaginated)
        {
            var (pagedItems, totalCount) = await _appointmentRepository.GetByRangePagedAsync(
                start, end, effectiveClinicId, safePage, safePageSize);
            if (Response != null)
            {
                Response.Headers["X-Total-Count"] = totalCount.ToString(CultureInfo.InvariantCulture);
                Response.Headers["X-Page"] = safePage.ToString(CultureInfo.InvariantCulture);
                Response.Headers["X-Page-Size"] = safePageSize.ToString(CultureInfo.InvariantCulture);
            }
            var pagedResponses = pagedItems
                .Select(a => new AppointmentResponse(a, clinicNamesById.TryGetValue(a.ClinicId, out var name) ? name : null))
                .ToList();
            return Ok(pagedResponses);
        }

        var appointments = await _appointmentRepository.GetByRangeAsync(start, end, effectiveClinicId);
        var currentUserId = GetCurrentUserId();
        var eligibleStudentIds = isStudentOnly
            ? await GetEligibleStudentIdsAsync(currentUserId)
            : new HashSet<Guid>();

        var responses = new List<AppointmentResponse>();
        foreach (var a in appointments)
        {
            var cName = clinicNamesById.TryGetValue(a.ClinicId, out var name) ? name : null;
            if (!isStudentOnly)
            {
                responses.Add(new AppointmentResponse(a, cName));
                continue;
            }

            // Aluno vê seus próprios agendamentos e os da dupla acadêmica ativa (completos)
            // ou agendamentos em aberto com chegada registrada (para assumir atendimento), sem expor notas clínicas.
            var isOwnOrPartner = a.StudentId.HasValue && eligibleStudentIds.Contains(a.StudentId.Value);
            if (isOwnOrPartner)
            {
                responses.Add(new AppointmentResponse(a, cName));
                continue;
            }

            var isOpenForClaim = (!a.StudentId.HasValue || a.StudentId.Value == Guid.Empty) &&
                a.Status == AppointmentStatus.Arrived;
            if (isOpenForClaim)
            {
                responses.Add(new AppointmentResponse(a, cName) { Notes = null });
            }
        }

        if (Response != null)
        {
            Response.Headers["X-Total-Count"] = responses.Count.ToString(CultureInfo.InvariantCulture);
            if (isPaginated)
            {
                Response.Headers["X-Page"] = safePage.ToString(CultureInfo.InvariantCulture);
                Response.Headers["X-Page-Size"] = safePageSize.ToString(CultureInfo.InvariantCulture);
            }
        }

        if (isPaginated)
        {
            return Ok(responses.Skip((safePage - 1) * safePageSize).Take(safePageSize).ToList());
        }

        return Ok(responses);
    }

    /// <summary>
    /// Lista pacientes na ordem cronológica de cadastro para a Agenda, atualizando automaticamente
    /// a fila quando os procedimentos/atendimentos são concluídos.
    /// </summary>
    [HttpGet("registration-queue")]
    public async Task<IActionResult> GetRegistrationQueue(
        [FromQuery] Guid? clinicId = null,
        [FromQuery] int? page = null,
        [FromQuery] int? pageSize = null)
    {
        var clinics = (await _clinicRepository.GetAllAsync(includeInactive: true)).ToList();
        var effectiveClinicId = await ResolveClinicFilterAsync(clinicId, clinics);
        var clinicNamesById = clinics.ToDictionary(c => c.Id, c => c.Name);

        var isStudentOnly = User?.IsInRole("Student") == true
            && !DentalClinic.Api.Infrastructure.PatientAccessGuard.IsSupervisorOrAdmin(User)
            && !DentalClinic.Api.Infrastructure.PatientAccessGuard.IsAdministrativeRole(User);
        var currentStudentId = GetCurrentUserId();
        var eligibleStudentIds = isStudentOnly
            ? await GetEligibleStudentIdsAsync(currentStudentId)
            : new HashSet<Guid>();

        var allActivePatients = (await _patientRepository.GetAllOrderedByRegistrationAsync())
            .Where(p => p.IsActive)
            .ToList();

        // Pré-filtra pacientes candidatos via queries leves de IDs antes de carregar agendamentos/planos
        HashSet<Guid>? excludedByOtherClinics = effectiveClinicId.HasValue
            ? await _appointmentRepository.GetPatientIdsOnlyInOtherClinicsAsync(effectiveClinicId.Value)
            : null;

        HashSet<Guid>? studentLinkedIds = null;
        HashSet<Guid>? claimableArrivedIds = null;
        if (isStudentOnly)
        {
            studentLinkedIds = await DentalClinic.Api.Infrastructure.PatientAccessGuard.GetLinkedPatientIdsForStudentAsync(
                User, _appointmentRepository, _prontuarioRepository, _treatmentPlanRepository, _academicRepository);
            claimableArrivedIds = await _appointmentRepository.GetUnassignedArrivedPatientIdsAsync(effectiveClinicId);
        }

        var candidateEntries = new List<(Patient Patient, int RegistrationOrder)>(allActivePatients.Count);
        for (var i = 0; i < allActivePatients.Count; i++)
        {
            var patient = allActivePatients[i];
            if (excludedByOtherClinics != null && excludedByOtherClinics.Contains(patient.Id))
                continue;
            if (isStudentOnly)
            {
                var linked = studentLinkedIds!.Contains(patient.Id);
                var claimable = claimableArrivedIds!.Contains(patient.Id);
                if (!linked && !claimable)
                    continue;
            }
            var registrationOrder = patient.RegistrationOrder > 0 ? patient.RegistrationOrder : (i + 1);
            candidateEntries.Add((patient, registrationOrder));
        }

        var totalCount = candidateEntries.Count;
        var safePage = Math.Max(1, page ?? 1);
        var safePageSize = Math.Clamp(pageSize ?? 200, 1, 500);
        if (Response != null)
        {
            Response.Headers["X-Total-Count"] = totalCount.ToString();
        }
        var pagedCandidates = candidateEntries
            .Skip((safePage - 1) * safePageSize)
            .Take(safePageSize)
            .ToList();

        var pagePatientIds = pagedCandidates.Select(x => x.Patient.Id).ToList();
        var pageAppointments = (await _appointmentRepository.GetByPatientIdsAsync(pagePatientIds)).ToList();
        var pagePlans = _treatmentPlanRepository != null
            ? (await _treatmentPlanRepository.GetByPatientIdsAsync(pagePatientIds)).ToList()
            : new List<TreatmentPlan>();

        var allApptsByPatient = pageAppointments
            .GroupBy(a => a.PatientId)
            .ToDictionary(g => g.Key, g => g.ToList());
        var plansByPatient = pagePlans
            .GroupBy(p => p.PatientId)
            .ToDictionary(g => g.Key, g => g.ToList());

        var rows = new List<RegistrationQueueItemDto>(pagedCandidates.Count);
        foreach (var (patient, registrationOrder) in pagedCandidates)
        {
            var prontuarioCode = DentalClinic.Core.Common.ProntuarioCodeGenerator.IsValid(patient.ProntuarioCode)
                ? DentalClinic.Core.Common.ProntuarioCodeGenerator.Normalize(patient.ProntuarioCode!)
                : DentalClinic.Core.Common.ProntuarioCodeGenerator.GenerateDeterministic(patient.Id);

            allApptsByPatient.TryGetValue(patient.Id, out var allPatientAppts);
            allPatientAppts ??= new List<Appointment>();

            List<Appointment> patientAppts;
            if (effectiveClinicId.HasValue)
            {
                patientAppts = allPatientAppts.Where(a => a.ClinicId == effectiveClinicId.Value).ToList();
                var hasAnyAppointmentElsewhere = allPatientAppts.Any(a =>
                    a.ClinicId != effectiveClinicId.Value &&
                    a.Status != AppointmentStatus.Cancelled);
                if (patientAppts.Count == 0 && hasAnyAppointmentElsewhere)
                {
                    continue;
                }
            }
            else
            {
                patientAppts = allPatientAppts;
            }

            var activeAppts = patientAppts
                .Where(a => a.Status == AppointmentStatus.Scheduled ||
                            a.Status == AppointmentStatus.Confirmed ||
                            a.Status == AppointmentStatus.Arrived ||
                            a.Status == AppointmentStatus.InProgress)
                .OrderBy(a =>
                {
                    if (isStudentOnly && eligibleStudentIds.Count > 0)
                    {
                        if (a.StudentId.HasValue && eligibleStudentIds.Contains(a.StudentId.Value)) return 0;
                        if (a.Status == AppointmentStatus.Arrived &&
                            (!a.StudentId.HasValue || a.StudentId.Value == Guid.Empty))
                            return 1;
                        return 2;
                    }
                    return 0;
                })
                .ThenBy(a => a.Status == AppointmentStatus.InProgress ? 0 :
                             a.Status == AppointmentStatus.Arrived ? 1 : 2)
                .ThenBy(a => a.StartTime)
                .ToList();

            var completedAppts = patientAppts
                .Where(a => a.Status == AppointmentStatus.Completed)
                .OrderByDescending(a => a.ActualEndTime ?? a.EndTime)
                .ToList();

            var nextAppt = activeAppts.FirstOrDefault();
            var lastCompleted = completedAppts.FirstOrDefault();

            plansByPatient.TryGetValue(patient.Id, out var patientPlans);
            var isLinkedToStudent = !isStudentOnly || (eligibleStudentIds.Count > 0 && (
                (studentLinkedIds?.Contains(patient.Id) ?? false) ||
                allPatientAppts.Any(a =>
                    a.StudentId.HasValue && eligibleStudentIds.Contains(a.StudentId.Value) &&
                    DentalClinic.Api.Infrastructure.PatientAccessGuard.IsGrantingAppointmentStatus(a.Status)) ||
                (patientPlans?.Any(p => eligibleStudentIds.Contains(p.CreatedByUserId)) ?? false)));

            var isClaimableByStudent = nextAppt != null
                && nextAppt.Status == AppointmentStatus.Arrived
                && (!nextAppt.StudentId.HasValue || nextAppt.StudentId.Value == Guid.Empty);
            if (isStudentOnly && !isLinkedToStudent && !isClaimableByStudent)
            {
                continue;
            }

            var allItems = isLinkedToStudent
                ? (patientPlans?
                    .Where(p => p.Status != TreatmentPlanStatus.Cancelled)
                    .SelectMany(p => p.Items)
                    .Where(it => it.Status != TreatmentItemStatus.Cancelled)
                    .ToList() ?? new List<TreatmentItem>())
                : new List<TreatmentItem>();

            var pendingProcs = allItems.Count(it =>
                it.Status == TreatmentItemStatus.Pending || it.Status == TreatmentItemStatus.InProgress);
            var completedProcs = allItems.Count(it => it.Status == TreatmentItemStatus.Completed);

            var hasActiveAppointment = nextAppt != null;
            var hasCompletedProcedure = effectiveClinicId.HasValue
                ? completedAppts.Count > 0
                : (completedAppts.Count > 0 || completedProcs > 0);
            var isProcedureCompleted = hasCompletedProcedure && !hasActiveAppointment && pendingProcs == 0;

            var lastCompletedAt = isLinkedToStudent ? (lastCompleted?.ActualEndTime ?? lastCompleted?.EndTime) : null;
            var lastCompletedProc = isLinkedToStudent ? lastCompleted?.ProcedureName : null;
            if (isLinkedToStudent && string.IsNullOrWhiteSpace(lastCompletedProc) && !effectiveClinicId.HasValue && hasCompletedProcedure && completedProcs > 0)
            {
                var latestItem = allItems
                    .Where(it => it.Status == TreatmentItemStatus.Completed)
                    .OrderByDescending(it => it.UpdatedAt ?? it.CreatedAt)
                    .FirstOrDefault();
                lastCompletedProc = latestItem?.ProcedureName;
                lastCompletedAt ??= latestItem?.UpdatedAt ?? latestItem?.CreatedAt;
            }

            string? nextClinicName = null;
            if (nextAppt != null && clinicNamesById.TryGetValue(nextAppt.ClinicId, out var cname))
                nextClinicName = cname;

            rows.Add(new RegistrationQueueItemDto(
                PatientId: patient.Id,
                PatientName: patient.FullName,
                ProntuarioCode: prontuarioCode,
                RegistrationOrder: registrationOrder,
                RegisteredAt: patient.CreatedAt,
                IsProcedureCompleted: isProcedureCompleted,
                PendingProceduresCount: pendingProcs,
                CompletedProceduresCount: completedProcs,
                TotalProceduresCount: allItems.Count,
                HasActiveAppointment: hasActiveAppointment,
                NextAppointmentId: nextAppt?.Id,
                NextAppointmentStart: nextAppt?.StartTime,
                NextAppointmentClinicId: nextAppt?.ClinicId,
                NextAppointmentClinicName: nextClinicName,
                NextAppointmentStatus: nextAppt?.Status.ToString(),
                NextAppointmentProcedure: isLinkedToStudent ? nextAppt?.ProcedureName : null,
                NextAppointmentStudentId: nextAppt?.StudentId,
                NextAppointmentStudentName: nextAppt?.StudentName,
                NextAppointmentProfessorName: nextAppt?.ProfessorName,
                LastCompletedAt: lastCompletedAt,
                LastCompletedProcedure: lastCompletedProc));
        }

        return Ok(rows);
    }

    private static DateTime NormalizeUtc(DateTime value) =>
        value.Kind == DateTimeKind.Utc
            ? value
            : value.Kind == DateTimeKind.Local
                ? value.ToUniversalTime()
                : DateTime.SpecifyKind(value, DateTimeKind.Utc);

    /// <summary>
    /// Cria um novo agendamento.
    /// </summary>
    [HttpPost]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> Create([FromBody] CreateAppointmentRequest request)
    {
        if (request.PatientId == Guid.Empty || request.ClinicId == Guid.Empty)
            return BadRequest("Paciente e clínica devem possuir IDs válidos.");
        var startTime = NormalizeUtc(request.StartTime);
        var endTime = NormalizeUtc(request.EndTime);

        if (endTime <= startTime)
            return BadRequest("O horário de término deve ser posterior ao início.");
        if ((endTime - startTime).TotalHours > 24)
            return BadRequest("A duração de um agendamento não pode exceder 24 horas.");

        var patient = await _patientRepository.GetByIdAsync(request.PatientId);
        if (patient == null)
            return BadRequest("O paciente selecionado não existe no servidor.");
        if (!patient.IsActive)
            return BadRequest("Não é possível agendar atendimento para um paciente inativo.");

        var clinicName = string.IsNullOrWhiteSpace(request.ClinicName)
            ? null
            : request.ClinicName.Trim();
        if (clinicName == null && LegacyDeterministicClinicNames.TryGetValue(request.ClinicId, out var mappedName))
        {
            clinicName = mappedName;
        }
        var clinic = await _clinicRepository.GetByIdAsync(request.ClinicId);

        if ((clinic == null || string.Equals(clinic.Name.Trim(), "Clínica selecionada", StringComparison.OrdinalIgnoreCase)) &&
            clinicName != null)
        {
            var normalizedTarget = NormalizeName(clinicName);
            var matched = (await _clinicRepository.GetAllAsync(includeInactive: true)).FirstOrDefault(c =>
                NormalizeName(c.Name) == normalizedTarget);
            if (matched != null) clinic = matched;
        }

        if (clinic == null)
        {
            if (User?.IsInRole("Admin") != true)
                return BadRequest("A clínica selecionada não existe no servidor.");

            try
            {
                var safeName = string.IsNullOrWhiteSpace(clinicName) ? "Clínica selecionada" : clinicName.Trim();
                if (safeName.Length < 3 || safeName.Length > 255)
                    return BadRequest("O nome da clínica deve ter entre 3 e 255 caracteres.");
                clinic = Clinic.CreateBasic(safeName, "Clínica Escola", 1, 8, 18);
                clinic.Id = request.ClinicId;
                await _clinicRepository.AddAsync(clinic);
            }
            catch (InvalidOperationException ex)
            {
                return BadRequest(new { message = ex.Message });
            }
            catch (Microsoft.EntityFrameworkCore.DbUpdateException)
            {
                clinic = await _clinicRepository.GetByIdNoTrackingAsync(request.ClinicId);
                if (clinic == null)
                    return Conflict(new { message = "Conflito ao criar clínica simultaneamente. Tente novamente." });
            }
        }

        if (!clinic.IsActive)
            return BadRequest("Não é possível agendar atendimento em uma clínica inativa.");

        var currentUserId = GetCurrentUserId();
        Guid? effectiveStudentId = request.StudentId.HasValue && request.StudentId.Value != Guid.Empty
            ? request.StudentId.Value
            : (User?.IsInRole("Student") == true ? currentUserId : null);
        Guid? effectiveProfessorId = request.ProfessorId.HasValue && request.ProfessorId.Value != Guid.Empty
            ? request.ProfessorId.Value
            : null;

        User? studentUser = null;
        if (effectiveStudentId.HasValue)
        {
            studentUser = await _userRepository.GetByIdAsync(effectiveStudentId.Value);
            if (studentUser == null || !studentUser.IsActive)
                return BadRequest("O aluno selecionado não existe ou está inativo.");
            if (!HasRole(studentUser, UserRole.Student))
                return BadRequest("O usuário selecionado para aluno não possui perfil de Aluno.");
        }

        User? professorUser = null;
        if (effectiveProfessorId.HasValue)
        {
            professorUser = await _userRepository.GetByIdAsync(effectiveProfessorId.Value);
            if (professorUser == null || !professorUser.IsActive)
                return BadRequest("O professor selecionado não existe ou está inativo.");
            if (!HasRole(professorUser, UserRole.Professor)
                && !HasRole(professorUser, UserRole.Coordinator)
                && !HasRole(professorUser, UserRole.Admin))
                return BadRequest("O usuário selecionado para supervisão não possui perfil docente.");
        }

        var resolvedStudentName = !string.IsNullOrWhiteSpace(request.StudentName)
            ? request.StudentName.Trim()
            : studentUser?.Name?.Trim();
        if (resolvedStudentName != null && resolvedStudentName.Length > 200)
            return BadRequest("O nome do aluno/dupla deve ter no máximo 200 caracteres.");

        var resolvedProfessorName = !string.IsNullOrWhiteSpace(request.ProfessorName)
            ? request.ProfessorName.Trim()
            : professorUser?.Name?.Trim();
        if (resolvedProfessorName != null && resolvedProfessorName.Length > 200)
            return BadRequest("O nome do professor supervisor deve ter no máximo 200 caracteres.");

        var doctorId = Guid.Empty;
        var seenDoctorCandidates = new HashSet<Guid>();
        foreach (var candidate in new[] { request.DoctorId, effectiveProfessorId, effectiveStudentId, currentUserId })
        {
            if (!candidate.HasValue || candidate.Value == Guid.Empty || !seenDoctorCandidates.Add(candidate.Value))
                continue;

            var selectedUser = await _userRepository.GetByIdAsync(candidate.Value);
            if (selectedUser != null && selectedUser.IsActive)
            {
                doctorId = selectedUser.Id;
                break;
            }
        }
        if (doctorId == Guid.Empty)
            return BadRequest("É necessário informar um profissional ou usuário responsável válido para o agendamento.");

        var safeProcedure = string.IsNullOrWhiteSpace(request.ProcedureName)
            ? null
            : request.ProcedureName.Trim();
        if (safeProcedure != null && safeProcedure.Length > 255)
            safeProcedure = safeProcedure[..255];

        var safeNotes = string.IsNullOrWhiteSpace(request.Notes)
            ? null
            : request.Notes.Trim();
        if (safeNotes != null && safeNotes.Length > 1000)
            safeNotes = safeNotes[..1000];

        var effectiveClinicId = clinic.Id;
        Appointment appointment;
        // Adquire lock de paciente + datas em conexão única (paciente SEMPRE antes de datas) evitando pool starvation e deadlock
        using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(request.PatientId, startTime, endTime))
        {
            var freshPatient = await _patientRepository.GetByIdNoTrackingAsync(request.PatientId);
            if (freshPatient == null || !freshPatient.IsActive)
                return BadRequest("Não é possível agendar atendimento para um paciente inativo ou inexistente.");

            var freshClinic = await _clinicRepository.GetByIdNoTrackingAsync(effectiveClinicId);
            if (freshClinic == null || !freshClinic.IsActive)
                return BadRequest("Não é possível agendar atendimento em uma clínica inativa.");

            var conflict = await CheckSchedulingConflictAsync(
                effectiveClinicId,
                freshClinic.MaxCapacity,
                request.PatientId,
                effectiveStudentId,
                resolvedStudentName,
                effectiveProfessorId,
                resolvedProfessorName,
                startTime,
                endTime);
            if (conflict != null)
                return Conflict(conflict);

            appointment = Appointment.Create(
                request.PatientId,
                doctorId,
                startTime,
                endTime,
                effectiveClinicId,
                safeProcedure,
                safeNotes,
                effectiveStudentId,
                resolvedStudentName,
                effectiveProfessorId,
                resolvedProfessorName);

            try
            {
                await _appointmentRepository.AddAsync(appointment);
            }
            catch (Exception ex) when (IsSchedulingConflictDbException(ex))
            {
                _logger.LogWarning(ex, "Conflito concorrente interceptado pelo banco ao criar agendamento para o paciente {PatientId}.", request.PatientId);
                return Conflict(ResolveSchedulingConflictMessage(ex, "Este paciente já possui outro agendamento conflitante neste mesmo horário."));
            }
        }

        var created = await _appointmentRepository.GetByIdAsync(appointment.Id);
        if (created == null)
            return StatusCode(500, "Falha ao recuperar o agendamento criado.");

        var response = new AppointmentResponse(created, clinic.Name);
        try
        {
            if (_hubContext != null)
            {
                // Envia apenas metadados sem PII para o grupo autenticado da agenda (HIGH-11)
                await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "AppointmentCreated", new
                {
                    id = created.Id,
                    clinicId = created.ClinicId,
                    startTime = created.StartTime,
                    status = created.Status.ToString()
                });
            }
        }
        catch (Exception hubEx)
        {
            _logger.LogWarning(hubEx, "Agendamento {AppointmentId} criado, mas falhou a notificação SignalR.", created.Id);
        }

        return StatusCode(201, response);
    }

    private static bool TryParseAppointmentStatus(JsonElement rawStatus, out AppointmentStatus parsed)
    {
        parsed = AppointmentStatus.Scheduled;
        if (rawStatus.ValueKind == JsonValueKind.Number && rawStatus.TryGetInt32(out var intVal))
        {
            if (Enum.IsDefined(typeof(AppointmentStatus), intVal))
            {
                parsed = (AppointmentStatus)intVal;
                return true;
            }
            return false;
        }

        if (rawStatus.ValueKind == JsonValueKind.String)
        {
            var str = rawStatus.GetString()?.Trim() ?? string.Empty;
            if (int.TryParse(str, out var numStr) && Enum.IsDefined(typeof(AppointmentStatus), numStr))
            {
                parsed = (AppointmentStatus)numStr;
                return true;
            }

            if (Enum.TryParse<AppointmentStatus>(str, ignoreCase: true, out var byName) &&
                Enum.IsDefined(typeof(AppointmentStatus), byName))
            {
                parsed = byName;
                return true;
            }

            switch (str.ToLowerInvariant())
            {
                case "falta":
                case "no_show":
                    parsed = AppointmentStatus.NoShow;
                    return true;
                case "ausente":
                    parsed = AppointmentStatus.Missed;
                    return true;
                case "cancelado":
                case "canceled":
                    parsed = AppointmentStatus.Cancelled;
                    return true;
                case "confirmado":
                    parsed = AppointmentStatus.Confirmed;
                    return true;
                case "agendado":
                    parsed = AppointmentStatus.Scheduled;
                    return true;
                case "chegou":
                    parsed = AppointmentStatus.Arrived;
                    return true;
                case "emandamento":
                case "in_progress":
                    parsed = AppointmentStatus.InProgress;
                    return true;
                case "concluido":
                case "concluído":
                    parsed = AppointmentStatus.Completed;
                    return true;
            }
        }

        return false;
    }

    private async Task NotifyAppointmentUpdatedAsync(Guid appointmentId)
    {
        try
        {
            if (_hubContext != null)
            {
                await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "AppointmentUpdated", new
                {
                    id = appointmentId
                });
            }
        }
        catch (Exception hubEx)
        {
            _logger.LogWarning(hubEx, "Agendamento {AppointmentId} atualizado, mas falhou a notificação SignalR.", appointmentId);
        }
    }

    /// <summary>
    /// Verifica permissão de gestão da agenda (fail-closed - HIGH-01).
    /// </summary>
    private bool CanManageSchedule()
    {
        if (User?.Identity?.IsAuthenticated != true) return false;
        return User.IsInRole("Admin") ||
               User.IsInRole("Coordinator") ||
               User.IsInRole("Professor") ||
               User.IsInRole("Receptionist") ||
               User.IsInRole("Secretary");
    }

    private async Task<bool> IsStudentAllowedForAppointmentAsync(Appointment appointment)
    {
        if (CanManageSchedule()) return true;
        if (User?.Identity?.IsAuthenticated != true) return false;
        // Impede aluno de manipular agendamentos sem aluno atribuído (HIGH-09)
        if (!appointment.StudentId.HasValue || appointment.StudentId.Value == Guid.Empty) return false;
        var rawUserId = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (!Guid.TryParse(rawUserId, out var currentUserId)) return false;
        if (currentUserId == appointment.StudentId.Value) return true;
        var eligibleIds = await GetEligibleStudentIdsAsync(currentUserId);
        return eligibleIds.Contains(appointment.StudentId.Value);
    }

    private static bool HasRole(User user, UserRole role) =>
        (user.Roles != null && user.Roles.Contains(role)) || user.Role == role;

    [HttpPatch("{id}/status")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> UpdateStatus(Guid id, [FromBody] UpdateStatusRequest request)
    {
        if (!TryParseAppointmentStatus(request.Status, out var status))
            return BadRequest(new { message = $"Status de agendamento inválido: {request.Status}" });

        if (!CanManageSchedule())
            return Forbid();

        var probe = await _appointmentRepository.GetByIdNoTrackingAsync(id);
        if (probe == null) return NotFound();

        if (probe.Status == AppointmentStatus.Completed && status != AppointmentStatus.Completed)
            return Conflict(new { message = "Não é possível alterar o status de um agendamento já concluído." });

        Appointment? appointment = null;
        for (var lockAttempt = 0; lockAttempt < 3; lockAttempt++)
        {
            var lockPatientId = probe.PatientId;
            var lockStart = probe.StartTime;
            var lockEnd = probe.EndTime;
            // Adquire lock do paciente + datas em conexão única (paciente SEMPRE antes de datas)
            // para evitar corrida com anonimização LGPD sem deadlock ou pool starvation
            using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(lockPatientId, lockStart, lockEnd))
            {
                var locked = await _appointmentRepository.ReloadByIdAsync(id);
                if (locked == null) return NotFound();

                if (locked.PatientId != lockPatientId || locked.StartTime != lockStart || locked.EndTime != lockEnd)
                {
                    probe = locked;
                    if (lockAttempt == 2)
                        return Conflict(new { message = "O agendamento foi reagendado simultaneamente. Tente novamente." });
                    continue;
                }

                appointment = locked;

                if (appointment.Status == AppointmentStatus.Completed && status != AppointmentStatus.Completed)
                    return Conflict(new { message = "Não é possível alterar o status de um agendamento já concluído." });

                var isBlockingTarget = IsBlockingStatus(status);
                if (isBlockingTarget)
                {
                    var inactiveErr = await ValidateActivePatientAndClinicAsync(appointment.PatientId, appointment.ClinicId, "atualizar o status do agendamento");
                    if (inactiveErr != null) return inactiveErr;
                }

                var isReactivating = !IsBlockingStatus(appointment.Status) && isBlockingTarget;
                if (isReactivating)
                {
                    var clinic = _clinicRepository != null
                        ? await _clinicRepository.GetByIdNoTrackingAsync(appointment.ClinicId)
                        : null;
                    var clinicCapacity = Math.Max(1, clinic?.MaxCapacity ?? 1);
                    var conflict = await CheckSchedulingConflictAsync(
                        appointment.ClinicId,
                        clinicCapacity,
                        appointment.PatientId,
                        appointment.StudentId,
                        appointment.StudentName,
                        appointment.ProfessorId,
                        appointment.ProfessorName,
                        appointment.StartTime,
                        appointment.EndTime,
                        excludeAppointmentId: id);
                    if (conflict != null)
                        return Conflict(conflict);
                }

                try
                {
                    appointment.UpdateStatus(status);
                }
                catch (InvalidOperationException ex)
                {
                    return Conflict(new { message = ex.Message });
                }
                try
                {
                    await _appointmentRepository.UpdateAsync(appointment);
                }
                catch (Exception ex) when (IsSchedulingConflictDbException(ex))
                {
                    _logger.LogWarning(ex, "Conflito concorrente interceptado pelo banco ao atualizar status do agendamento {AppointmentId}.", id);
                    return Conflict(ResolveSchedulingConflictMessage(ex, "Conflito de horário detectado ao reativar ou atualizar o agendamento."));
                }
                break;
            }
        }

        if (appointment == null) return Conflict(new { message = "Conflito concorrente ao atualizar o agendamento." });

        if (status == AppointmentStatus.InProgress || status == AppointmentStatus.Completed)
        {
            await ResolvePatientWaitListAsync(appointment.PatientId, appointment.ClinicId);
        }
        if (!DentalClinic.Api.Infrastructure.PatientAccessGuard.IsGrantingAppointmentStatus(status)
            && appointment.StudentId.HasValue
            && appointment.StudentId.Value != Guid.Empty)
        {
            await RevokeStudentPatientGroupIfUnlinkedAsync(appointment.StudentId.Value, appointment.PatientId);
        }
        await NotifyAppointmentUpdatedAsync(appointment.Id);

        return NoContent();
    }

    private async Task RevokeStudentPatientGroupIfUnlinkedAsync(Guid studentId, Guid patientId)
    {
        if (studentId == Guid.Empty || patientId == Guid.Empty) return;
        try
        {
            var candidates = new HashSet<Guid> { studentId };
            if (_academicRepository != null)
            {
                var partners = await _academicRepository.GetActivePartnerStudentIdsAsync(studentId);
                foreach (var partnerId in partners)
                {
                    if (partnerId != Guid.Empty) candidates.Add(partnerId);
                }
            }

            var remainingAppts = (await _appointmentRepository.GetByPatientIdAsync(patientId)).ToList();
            var evolutions = _prontuarioRepository != null
                ? (await _prontuarioRepository.GetEvolutionHistoryAsync(patientId)).ToList()
                : null;
            var plans = _treatmentPlanRepository != null
                ? (await _treatmentPlanRepository.GetAllByPatientIdAsync(patientId)).ToList()
                : null;

            foreach (var candidateId in candidates)
            {
                var eligibleIds = await GetEligibleStudentIdsAsync(candidateId);
                var stillLinkedByAppt = remainingAppts.Any(a =>
                    a.StudentId.HasValue &&
                    eligibleIds.Contains(a.StudentId.Value) &&
                    DentalClinic.Api.Infrastructure.PatientAccessGuard.IsGrantingAppointmentStatus(a.Status));
                if (stillLinkedByAppt) continue;

                var stillLinkedByEvo = evolutions != null && evolutions.Any(e => eligibleIds.Contains(e.StudentId));
                if (stillLinkedByEvo) continue;

                var stillLinkedByPlan = plans != null && plans.Any(p => eligibleIds.Contains(p.CreatedByUserId));
                if (stillLinkedByPlan) continue;

                await ClinicHub.RevokePatientGroupForUserAsync(_hubContext, candidateId, patientId);
            }
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Falha ao revogar grupo SignalR do paciente {PatientId} para o aluno {StudentId}.", patientId, studentId);
        }
    }

    private async Task ResolvePatientWaitListAsync(Guid patientId, Guid clinicId)
    {
        if (_waitListRepository == null) return;
        try
        {
            var entries = (await _waitListRepository.GetActiveByClinicAsync(clinicId))
                .Where(e => e.PatientId == patientId && !e.IsResolved)
                .ToList();
            if (entries.Count == 0) return;

            foreach (var entry in entries)
            {
                entry.Resolve();
                await _waitListRepository.UpdateAsync(entry);
            }
            if (_hubContext != null)
            {
                await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "WaitListUpdated", new { clinicId, patientId });
            }
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Aviso ao resolver fila de espera do paciente {PatientId} após conclusão.", patientId);
        }
    }

    private async Task<IActionResult?> ValidateActivePatientAndClinicAsync(Guid patientId, Guid clinicId, string actionLabel)
    {
        if (_clinicRepository != null)
        {
            var clinicCheck = await _clinicRepository.GetByIdNoTrackingAsync(clinicId);
            if (clinicCheck != null && !clinicCheck.IsActive)
                return BadRequest(new { message = $"Não é possível {actionLabel} em uma clínica inativa." });
        }
        if (_patientRepository != null)
        {
            var patientCheck = await _patientRepository.GetByIdNoTrackingAsync(patientId);
            if (patientCheck != null && !patientCheck.IsActive)
                return BadRequest(new { message = $"Não é possível {actionLabel} para um paciente inativo ou anonimizado." });
        }
        return null;
    }

    [HttpPatch("{id}/arrival")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> RegisterArrival(Guid id)
    {
        var probe = await _appointmentRepository.GetByIdNoTrackingAsync(id);
        if (probe == null) return NotFound();

        Appointment? appointment = null;
        for (var lockAttempt = 0; lockAttempt < 3; lockAttempt++)
        {
            var lockPatientId = probe.PatientId;
            var lockStart = probe.StartTime;
            var lockEnd = probe.EndTime;
            using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(lockPatientId, lockStart, lockEnd))
            {
                var locked = await _appointmentRepository.ReloadByIdAsync(id);
                if (locked == null) return NotFound();

                if (locked.PatientId != lockPatientId || locked.StartTime != lockStart || locked.EndTime != lockEnd)
                {
                    probe = locked;
                    if (lockAttempt == 2)
                        return Conflict(new { message = "O agendamento foi reagendado simultaneamente. Tente novamente." });
                    continue;
                }

                appointment = locked;

                if (appointment.IsTerminalStatus)
                    return Conflict(new { message = "Não é possível registrar chegada para um agendamento concluído, cancelado ou com falta." });

                var inactiveErr = await ValidateActivePatientAndClinicAsync(appointment.PatientId, appointment.ClinicId, "registrar chegada");
                if (inactiveErr != null) return inactiveErr;

                appointment.RegisterArrival();
                try
                {
                    await _appointmentRepository.UpdateAsync(appointment);
                }
                catch (Exception ex) when (IsSchedulingConflictDbException(ex))
                {
                    _logger.LogWarning(ex, "Conflito concorrente ao registrar chegada do agendamento {AppointmentId}.", id);
                    return Conflict(new { message = "Conflito concorrente detectado ao registrar chegada. Tente novamente." });
                }
                break;
            }
        }

        if (appointment == null) return Conflict(new { message = "Conflito concorrente ao registrar chegada." });

        await NotifyAppointmentUpdatedAsync(appointment.Id);
        try
        {
            var clinic = _clinicRepository != null
                ? await _clinicRepository.GetByIdAsync(appointment.ClinicId)
                : null;
            if (_hubContext != null)
            {
                // Não envia nome completo (PII) em broadcast amplo — apenas identificadores/clínica (HIGH-11)
                await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "PatientArrived", new
                {
                    appointmentId = appointment.Id,
                    clinicId = appointment.ClinicId,
                    clinicName = clinic?.Name ?? "Clínica",
                    arrivalTime = appointment.ArrivalTime
                });
            }
        }
        catch (Exception hubEx)
        {
            _logger.LogWarning(hubEx, "Falha ao enviar alerta SignalR PatientArrived para {AppointmentId}.", appointment.Id);
        }
        return NoContent();
    }

    [HttpPatch("{id}/start")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary,Student")]
    public async Task<IActionResult> RegisterStart(Guid id)
    {
        var probe = await _appointmentRepository.GetByIdNoTrackingAsync(id);
        if (probe == null) return NotFound();

        Appointment? appointment = null;
        for (var lockAttempt = 0; lockAttempt < 3; lockAttempt++)
        {
            var lockPatientId = probe.PatientId;
            var lockStart = probe.StartTime;
            var lockEnd = probe.EndTime;
            using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(lockPatientId, lockStart, lockEnd))
            {
                var locked = await _appointmentRepository.ReloadByIdAsync(id);
                if (locked == null) return NotFound();

                if (locked.PatientId != lockPatientId || locked.StartTime != lockStart || locked.EndTime != lockEnd)
                {
                    probe = locked;
                    if (lockAttempt == 2)
                        return Conflict(new { message = "O agendamento foi reagendado simultaneamente. Tente novamente." });
                    continue;
                }

                appointment = locked;

                if (appointment.IsTerminalStatus)
                    return Conflict(new { message = "Não é possível iniciar um agendamento concluído, cancelado ou com falta." });
                if (!await IsStudentAllowedForAppointmentAsync(appointment))
                    return Forbid();

                var inactiveErr = await ValidateActivePatientAndClinicAsync(appointment.PatientId, appointment.ClinicId, "iniciar atendimento");
                if (inactiveErr != null) return inactiveErr;

                appointment.RegisterStart();
                try
                {
                    await _appointmentRepository.UpdateAsync(appointment);
                }
                catch (Exception ex) when (IsSchedulingConflictDbException(ex))
                {
                    _logger.LogWarning(ex, "Conflito concorrente ao iniciar o agendamento {AppointmentId}.", id);
                    return Conflict(new { message = "Conflito concorrente detectado ao iniciar o atendimento. Tente novamente." });
                }
                break;
            }
        }

        if (appointment == null) return Conflict(new { message = "Conflito concorrente ao iniciar atendimento." });

        await ResolvePatientWaitListAsync(appointment.PatientId, appointment.ClinicId);
        await NotifyAppointmentUpdatedAsync(appointment.Id);
        return NoContent();
    }

    [HttpPatch("{id}/finish")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary,Student")]
    public async Task<IActionResult> RegisterFinish(Guid id)
    {
        var probe = await _appointmentRepository.GetByIdNoTrackingAsync(id);
        if (probe == null) return NotFound();

        Appointment? appointment = null;
        for (var lockAttempt = 0; lockAttempt < 3; lockAttempt++)
        {
            var lockPatientId = probe.PatientId;
            var lockStart = probe.StartTime;
            var lockEnd = probe.EndTime;
            using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(lockPatientId, lockStart, lockEnd))
            {
                var locked = await _appointmentRepository.ReloadByIdAsync(id);
                if (locked == null) return NotFound();

                if (locked.PatientId != lockPatientId || locked.StartTime != lockStart || locked.EndTime != lockEnd)
                {
                    probe = locked;
                    if (lockAttempt == 2)
                        return Conflict(new { message = "O agendamento foi reagendado simultaneamente. Tente novamente." });
                    continue;
                }

                appointment = locked;

                if (appointment.IsTerminalStatus)
                    return Conflict(new { message = "Não é possível finalizar um agendamento concluído, cancelado ou com falta." });
                if (!await IsStudentAllowedForAppointmentAsync(appointment))
                    return Forbid();

                var inactiveErr = await ValidateActivePatientAndClinicAsync(appointment.PatientId, appointment.ClinicId, "finalizar atendimento");
                if (inactiveErr != null) return inactiveErr;

                appointment.RegisterFinish();
                try
                {
                    await _appointmentRepository.UpdateAsync(appointment);
                }
                catch (Exception ex) when (IsSchedulingConflictDbException(ex))
                {
                    _logger.LogWarning(ex, "Conflito concorrente ao finalizar o agendamento {AppointmentId}.", id);
                    return Conflict(new { message = "Conflito concorrente detectado ao finalizar o atendimento. Tente novamente." });
                }
                break;
            }
        }

        if (appointment == null) return Conflict(new { message = "Conflito concorrente ao finalizar atendimento." });

        await ResolvePatientWaitListAsync(appointment.PatientId, appointment.ClinicId);
        await NotifyAppointmentUpdatedAsync(appointment.Id);
        return NoContent();
    }

    private static bool IsBlockingStatus(AppointmentStatus status) =>
        status != AppointmentStatus.Cancelled &&
        status != AppointmentStatus.NoShow &&
        status != AppointmentStatus.Missed;

    /// <summary>
    /// Reagenda uma consulta.
    /// </summary>
    [HttpPut("{id}/reschedule")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> Reschedule(Guid id, [FromBody] RescheduleRequest request)
    {
        var probe = await _appointmentRepository.GetByIdNoTrackingAsync(id);
        if (probe == null) return NotFound();

        if (probe.IsTerminalStatus)
            return BadRequest(new { message = "Não é possível reagendar um agendamento concluído, cancelado ou com falta." });

        var startTime = NormalizeUtc(request.StartTime);
        var endTime = NormalizeUtc(request.EndTime);

        if (endTime <= startTime)
            return BadRequest("O horário de término deve ser posterior ao início.");
        if ((endTime - startTime).TotalHours > 24)
            return BadRequest("A duração de um agendamento não pode exceder 24 horas.");

        for (var lockAttempt = 0; lockAttempt < 3; lockAttempt++)
        {
            var lockPatientId = probe.PatientId;
            var lockStart = probe.StartTime;
            var lockEnd = probe.EndTime;

            // Adquire lock do paciente + datas (antiga e nova janela) em conexão única (paciente SEMPRE antes de datas)
            using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(lockPatientId, new[] { (lockStart, lockEnd), (startTime, endTime) }))
            {
                var appointment = await _appointmentRepository.ReloadByIdAsync(id);
                if (appointment == null) return NotFound();

                if (appointment.PatientId != lockPatientId || appointment.StartTime != lockStart || appointment.EndTime != lockEnd)
                {
                    probe = appointment;
                    if (lockAttempt == 2)
                        return Conflict(new { message = "O agendamento foi reagendado simultaneamente. Tente novamente." });
                    continue;
                }

                if (appointment.IsTerminalStatus)
                    return BadRequest(new { message = "Não é possível reagendar um agendamento concluído, cancelado ou com falta." });

                var inactiveErr = await ValidateActivePatientAndClinicAsync(appointment.PatientId, appointment.ClinicId, "reagendar o agendamento");
                if (inactiveErr != null) return inactiveErr;

                var clinic = _clinicRepository != null
                    ? await _clinicRepository.GetByIdNoTrackingAsync(appointment.ClinicId)
                    : null;
                var clinicCapacity = Math.Max(1, clinic?.MaxCapacity ?? 1);

                var conflict = await CheckSchedulingConflictAsync(
                    appointment.ClinicId,
                    clinicCapacity,
                    appointment.PatientId,
                    appointment.StudentId,
                    appointment.StudentName,
                    appointment.ProfessorId,
                    appointment.ProfessorName,
                    startTime,
                    endTime,
                    excludeAppointmentId: id);
                if (conflict != null)
                    return Conflict(conflict);

                appointment.Reschedule(startTime, endTime);
                try
                {
                    await _appointmentRepository.UpdateAsync(appointment);
                }
                catch (Exception ex) when (IsSchedulingConflictDbException(ex))
                {
                    _logger.LogWarning(ex, "Conflito concorrente interceptado pelo banco ao reagendar {AppointmentId}.", id);
                    return Conflict(ResolveSchedulingConflictMessage(ex, "Este paciente já possui outro agendamento conflitante no novo horário informado."));
                }
                break;
            }
        }

        await NotifyAppointmentUpdatedAsync(id);
        return NoContent();
    }

    private async Task<bool> HasStudentTimeConflictAsync(
        Guid excludeAppointmentId,
        DateTime startTime,
        DateTime endTime,
        Guid studentId,
        string? studentName)
    {
        var studentConflictIds = await ResolveStudentConflictIdsAsync(studentId);
        var normStudent = NormalizeName(studentName);
        var overlapping = (await _appointmentRepository.GetByRangeAsync(startTime, endTime, null))
            .Where(a => a.Id != excludeAppointmentId
                        && IsBlockingStatus(a.Status)
                        && a.StartTime < endTime
                        && a.EndTime > startTime
                        && ((studentConflictIds.Count > 0 && a.StudentId.HasValue && studentConflictIds.Contains(a.StudentId.Value))
                            || (!string.IsNullOrEmpty(normStudent)
                                && !string.IsNullOrEmpty(a.StudentName)
                                && NormalizeName(a.StudentName) == normStudent)))
            .ToList();
        return overlapping.Count > 0;
    }

    /// <summary>
    /// Permite que um Aluno assuma um agendamento sem aluno atribuído após a recepção registrar a chegada do paciente.
    /// Usa trava atômica por paciente + janela de horário + atualização condicional atômica no banco para impedir sobrescrita concorrente.
    /// </summary>
    [HttpPatch("{id}/claim")]
    [Authorize(Roles = "Student")]
    public async Task<IActionResult> Claim(Guid id, [FromBody] ClaimAppointmentRequest? request = null)
    {
        var currentUserId = GetCurrentUserId();
        if (!currentUserId.HasValue || currentUserId.Value == Guid.Empty)
            return Unauthorized();

        var requestedName = request?.StudentName?.Trim();
        if (!string.IsNullOrEmpty(requestedName) && requestedName.Length > 200)
            return BadRequest(new { message = "O nome da dupla deve ter no máximo 200 caracteres." });

        User? studentUser = _userRepository != null
            ? await _userRepository.GetByIdAsync(currentUserId.Value)
            : null;
        if (!string.IsNullOrWhiteSpace(requestedName) && _userRepository != null)
        {
            var normRequested = NormalizeName(requestedName);
            var normOwn = NormalizeName(studentUser?.Name);
            if (!string.IsNullOrEmpty(normRequested) && normRequested != normOwn)
            {
                var otherStudents = await _userRepository.GetAllAsync(UserRole.Student);
                var impersonatesOther = otherStudents.Any(u =>
                    u.Id != currentUserId.Value &&
                    u.IsActive &&
                    NormalizeName(u.Name) == normRequested);
                if (impersonatesOther)
                {
                    return BadRequest(new { message = "Não é permitido informar exclusivamente o nome de outro aluno como responsável." });
                }
            }
        }

        Appointment? appointment = null;
        for (var attempt = 0; attempt < 3; attempt++)
        {
            var probe = await _appointmentRepository.GetByIdNoTrackingAsync(id);
            if (probe == null) return NotFound(new { message = "Agendamento não encontrado." });

            using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(probe.PatientId, probe.StartTime, probe.EndTime))
            {
                var locked = await _appointmentRepository.ReloadByIdAsync(id);
                if (locked == null) return NotFound(new { message = "Agendamento não encontrado." });

                // Se um Reschedule concorrente moveu a data após o probe, re-adquire o lock da nova janela
                if (locked.PatientId != probe.PatientId || locked.StartTime != probe.StartTime || locked.EndTime != probe.EndTime)
                {
                    if (attempt == 2)
                        return Conflict(new { message = "O agendamento foi reagendado concorrentemente. Tente novamente." });
                    continue;
                }

                appointment = locked;

                if (appointment.IsTerminalStatus)
                    return Conflict(new { message = "Não é possível assumir um agendamento concluído, cancelado ou com falta." });

                var inactiveErr = await ValidateActivePatientAndClinicAsync(appointment.PatientId, appointment.ClinicId, "assumir atendimento");
                if (inactiveErr != null) return inactiveErr;

                var alreadyAssignedToCurrent = appointment.StudentId.HasValue && appointment.StudentId.Value == currentUserId.Value;
                if (appointment.StudentId.HasValue && appointment.StudentId.Value != Guid.Empty)
                {
                    if (!alreadyAssignedToCurrent)
                        return Conflict(new { message = "Este atendimento já foi assumido por outro aluno." });
                    if (appointment.Status != AppointmentStatus.Arrived)
                        return Conflict(new { message = "Este atendimento já foi iniciado ou está vinculado a você." });
                }
                else if (appointment.Status != AppointmentStatus.Arrived)
                {
                    return Conflict(new { message = "Só é possível assumir o atendimento após a recepção registrar a chegada do paciente." });
                }

                var resolvedStudentName = !string.IsNullOrWhiteSpace(requestedName)
                    ? requestedName
                    : (studentUser?.Name
                        ?? User.FindFirst(ClaimTypes.Name)?.Value
                        ?? "Aluno");

                if (await HasStudentTimeConflictAsync(id, appointment.StartTime, appointment.EndTime, currentUserId.Value, resolvedStudentName))
                {
                    return Conflict(new { message = "Você ou sua dupla já possui outro atendimento ativo neste mesmo horário." });
                }

                if (alreadyAssignedToCurrent)
                {
                    if (request?.StartImmediately == true && appointment.Status == AppointmentStatus.Arrived)
                    {
                        appointment.RegisterStart();
                        try
                        {
                            await _appointmentRepository.UpdateAsync(appointment);
                        }
                        catch (Exception ex) when (IsSchedulingConflictDbException(ex))
                        {
                            _logger.LogWarning(ex, "Conflito concorrente ao iniciar atendimento assumido {AppointmentId}.", id);
                            return Conflict(new { message = ResolveSchedulingConflictMessage(ex, "Conflito concorrente detectado ao iniciar o atendimento. Tente novamente.") });
                        }
                    }
                }
                else
                {
                    bool claimedAtomically;
                    try
                    {
                        claimedAtomically = await _appointmentRepository.TryClaimAtomicAsync(
                            id,
                            currentUserId.Value,
                            resolvedStudentName,
                            request?.StartImmediately == true,
                            DateTime.UtcNow);
                    }
                    catch (Exception ex) when (IsSchedulingConflictDbException(ex))
                    {
                        _logger.LogWarning(ex, "Conflito concorrente interceptado pelo banco ao assumir atendimento {AppointmentId}.", id);
                        return Conflict(new { message = ResolveSchedulingConflictMessage(ex, "Você ou sua dupla já possui outro atendimento ativo neste mesmo horário.") });
                    }
                    if (!claimedAtomically)
                        return Conflict(new { message = "Este atendimento já foi assumido por outro aluno ou não está mais aguardando." });

                    appointment = (await _appointmentRepository.GetByIdNoTrackingAsync(id)) ?? appointment;
                }
                break;
            }
        }

        if (appointment == null)
            return Conflict(new { message = "O agendamento foi alterado concorrentemente. Tente novamente." });

        string? clinicName = null;
        if (_clinicRepository != null)
        {
            var clinic = await _clinicRepository.GetByIdAsync(appointment.ClinicId);
            clinicName = clinic?.Name;
        }

        if (appointment.Status == AppointmentStatus.InProgress)
        {
            await ResolvePatientWaitListAsync(appointment.PatientId, appointment.ClinicId);
        }

        await NotifyAppointmentUpdatedAsync(appointment.Id);
        return Ok(new AppointmentResponse(appointment, clinicName));
    }

    /// <summary>
    /// Permite que Professor, Coordenador, Admin, Recepcionista ou Secretária atribua (ou altere)
    /// o aluno/dupla responsável por um agendamento em qualquer etapa não terminal.
    /// </summary>
    [HttpPatch("{id}/assign-student")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> AssignStudent(Guid id, [FromBody] AssignStudentRequest request)
    {
        if (request == null || request.StudentId == Guid.Empty)
            return BadRequest(new { message = "Selecione um aluno válido." });

        if (!string.IsNullOrWhiteSpace(request.StudentName) && request.StudentName.Trim().Length > 200)
            return BadRequest(new { message = "O nome da dupla deve ter no máximo 200 caracteres." });

        User? studentUser = null;
        if (_userRepository != null)
        {
            studentUser = await _userRepository.GetByIdAsync(request.StudentId);
            if (studentUser == null || !studentUser.IsActive)
                return BadRequest(new { message = "Aluno informado não encontrado ou inativo." });
            if (!HasRole(studentUser, UserRole.Student))
                return BadRequest(new { message = "O usuário selecionado não possui perfil de Aluno." });
        }

        Appointment? appointment = null;
        Guid? previousStudentId = null;
        for (var attempt = 0; attempt < 3; attempt++)
        {
            var probe = await _appointmentRepository.GetByIdNoTrackingAsync(id);
            if (probe == null) return NotFound(new { message = "Agendamento não encontrado." });

            using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(probe.PatientId, probe.StartTime, probe.EndTime))
            {
                var locked = await _appointmentRepository.ReloadByIdAsync(id);
                if (locked == null) return NotFound(new { message = "Agendamento não encontrado." });

                if (locked.PatientId != probe.PatientId || locked.StartTime != probe.StartTime || locked.EndTime != probe.EndTime)
                {
                    if (attempt == 2)
                        return Conflict(new { message = "O agendamento foi reagendado concorrentemente. Tente novamente." });
                    continue;
                }

                appointment = locked;

                if (appointment.IsTerminalStatus)
                    return Conflict(new { message = "Não é possível atribuir aluno a um agendamento concluído, cancelado ou com falta." });

                var inactiveErr = await ValidateActivePatientAndClinicAsync(appointment.PatientId, appointment.ClinicId, "atribuir aluno");
                if (inactiveErr != null) return inactiveErr;

                var resolvedStudentName = !string.IsNullOrWhiteSpace(request.StudentName)
                    ? request.StudentName.Trim()
                    : (studentUser?.Name ?? "Aluno");

                if (await HasStudentTimeConflictAsync(id, appointment.StartTime, appointment.EndTime, request.StudentId, resolvedStudentName))
                {
                    return Conflict(new { message = "Este aluno ou dupla já possui outro atendimento ativo neste horário." });
                }

                previousStudentId = appointment.StudentId;
                appointment.AssignStudent(request.StudentId, resolvedStudentName);
                try
                {
                    await _appointmentRepository.UpdateAsync(appointment);
                }
                catch (Exception ex) when (IsSchedulingConflictDbException(ex))
                {
                    _logger.LogWarning(ex, "Conflito concorrente ao atribuir aluno ao agendamento {AppointmentId}.", id);
                    return Conflict(new { message = ResolveSchedulingConflictMessage(ex, "Conflito concorrente detectado ao atribuir aluno. Tente novamente.") });
                }
                break;
            }
        }

        if (appointment == null)
            return Conflict(new { message = "O agendamento foi alterado concorrentemente. Tente novamente." });

        if (previousStudentId.HasValue
            && previousStudentId.Value != Guid.Empty
            && previousStudentId.Value != request.StudentId)
        {
            await RevokeStudentPatientGroupIfUnlinkedAsync(previousStudentId.Value, appointment.PatientId);
        }

        string? clinicName = null;
        if (_clinicRepository != null)
        {
            var clinic = await _clinicRepository.GetByIdAsync(appointment.ClinicId);
            clinicName = clinic?.Name;
        }

        await NotifyAppointmentUpdatedAsync(appointment.Id);
        return Ok(new AppointmentResponse(appointment, clinicName));
    }

    /// <summary>
    /// Registra envio de lembrete/confirmação de consulta para o paciente e retorna texto padronizado + contato.
    /// </summary>
    [HttpPost("{id}/reminder")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> SendReminder(Guid id)
    {
        var appointment = await _appointmentRepository.GetByIdNoTrackingAsync(id);
        if (appointment == null) return NotFound(new { message = "Agendamento não encontrado." });

        if (appointment.IsTerminalStatus)
            return BadRequest(new { message = "Não é possível enviar lembrete para um agendamento concluído, cancelado ou com falta." });

        var patient = await _patientRepository.GetByIdNoTrackingAsync(appointment.PatientId);
        if (patient == null || !patient.IsActive)
            return BadRequest(new { message = "Paciente não encontrado ou inativo." });

        var clinic = _clinicRepository != null ? await _clinicRepository.GetByIdNoTrackingAsync(appointment.ClinicId) : null;
        var brtStart = DentalClinic.Core.Common.BrazilTimeHelper.ToBrazilTime(appointment.StartTime);
        var clinicName = clinic?.Name ?? "Clínica Odontológica";
        var reminderText =
            $"Olá {patient.FullName}, lembramos da sua consulta odontológica na {clinicName} em {brtStart:dd/MM/yyyy} às {brtStart:HH:mm}. Por favor, confirme sua presença.";

        _logger.LogInformation("Lembrete de consulta registrado para agendamento {AppointmentId} (paciente {PatientId}).", id, appointment.PatientId);

        return Ok(new
        {
            appointmentId = appointment.Id,
            patientId = patient.Id,
            patientName = patient.FullName,
            patientPhone = patient.Phone,
            clinicName,
            startTime = appointment.StartTime,
            reminderMessage = reminderText,
            sentAtUtc = DateTime.UtcNow
        });
    }
}

public record UpdateStatusRequest(JsonElement Status);
public record RescheduleRequest(DateTime StartTime, DateTime EndTime);
public record ClaimAppointmentRequest(string? StudentName = null, bool StartImmediately = false);
public record AssignStudentRequest(Guid StudentId, string? StudentName = null);
public record CreateAppointmentRequest(
    Guid PatientId,
    Guid? DoctorId,
    Guid ClinicId,
    DateTime StartTime,
    DateTime EndTime,
    string? ProcedureName,
    string? Notes,
    Guid? StudentId,
    string? StudentName,
    Guid? ProfessorId,
    string? ProfessorName,
    string? ClinicName);

public record AppointmentResponse
{
    public AppointmentResponse(Appointment appointment, string? clinicName = null)
    {
        Id = appointment.Id;
        PatientId = appointment.PatientId;
        PatientName = appointment.Patient?.FullName ?? "Paciente não informado";
        PatientRegistrationOrder = appointment.Patient != null && appointment.Patient.RegistrationOrder > 0
            ? appointment.Patient.RegistrationOrder
            : null;
        PatientProntuarioCode = appointment.Patient != null
            ? (DentalClinic.Core.Common.ProntuarioCodeGenerator.IsValid(appointment.Patient.ProntuarioCode)
                ? DentalClinic.Core.Common.ProntuarioCodeGenerator.Normalize(appointment.Patient.ProntuarioCode!)
                : DentalClinic.Core.Common.ProntuarioCodeGenerator.GenerateDeterministic(appointment.Patient.Id))
            : null;
        DoctorId = appointment.DoctorId;
        DoctorName = appointment.Doctor?.Name ?? "Não informado";
        StudentId = appointment.StudentId;
        StudentName = appointment.StudentName;
        ProfessorId = appointment.ProfessorId;
        ProfessorName = appointment.ProfessorName;
        StartTime = appointment.StartTime;
        EndTime = appointment.EndTime;
        Status = appointment.Status;
        ProcedureName = appointment.ProcedureName;
        Notes = appointment.Notes;
        ClinicId = appointment.ClinicId;
        ClinicName = clinicName;
        ArrivalTime = appointment.ArrivalTime;
        ActualStartTime = appointment.ActualStartTime;
        ActualEndTime = appointment.ActualEndTime;
    }

    public Guid Id { get; init; }
    public Guid PatientId { get; init; }
    public string PatientName { get; init; } = "Paciente não informado";
    public int? PatientRegistrationOrder { get; init; }
    public string? PatientProntuarioCode { get; init; }
    public Guid DoctorId { get; init; }
    public string DoctorName { get; init; } = "Não informado";
    public Guid? StudentId { get; init; }
    public string? StudentName { get; init; }
    public Guid? ProfessorId { get; init; }
    public string? ProfessorName { get; init; }
    public DateTime StartTime { get; init; }
    public DateTime EndTime { get; init; }
    public AppointmentStatus Status { get; init; }
    public string? ProcedureName { get; init; }
    public string? Notes { get; init; }
    public Guid ClinicId { get; init; }
    public string? ClinicName { get; init; }
    public DateTime? ArrivalTime { get; init; }
    public DateTime? ActualStartTime { get; init; }
    public DateTime? ActualEndTime { get; init; }
}

public record RegistrationQueueItemDto(
    Guid PatientId,
    string PatientName,
    string ProntuarioCode,
    int RegistrationOrder,
    DateTime RegisteredAt,
    bool IsProcedureCompleted,
    int PendingProceduresCount,
    int CompletedProceduresCount,
    int TotalProceduresCount,
    bool HasActiveAppointment,
    Guid? NextAppointmentId,
    DateTime? NextAppointmentStart,
    Guid? NextAppointmentClinicId,
    string? NextAppointmentClinicName,
    string? NextAppointmentStatus,
    string? NextAppointmentProcedure,
    Guid? NextAppointmentStudentId,
    string? NextAppointmentStudentName,
    string? NextAppointmentProfessorName,
    DateTime? LastCompletedAt,
    string? LastCompletedProcedure);
