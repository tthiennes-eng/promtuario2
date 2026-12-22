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

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para gestão de agendamentos e horários da clínica.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class AppointmentsController : ControllerBase
{
    private const int BookingLockStripeCount = 64;
    private static readonly SemaphoreSlim[] BookingLocks =
        Enumerable.Range(0, BookingLockStripeCount).Select(_ => new SemaphoreSlim(1, 1)).ToArray();

    private readonly IAppointmentRepository _appointmentRepository;
    private readonly IUserRepository _userRepository;
    private readonly IPatientRepository _patientRepository;
    private readonly IClinicRepository _clinicRepository;
    private readonly ILogger<AppointmentsController> _logger;
    private readonly IHubContext<ClinicHub> _hubContext;
    private readonly IWaitListRepository? _waitListRepository;
    private readonly ITreatmentPlanRepository? _treatmentPlanRepository;

    public AppointmentsController(
        IAppointmentRepository appointmentRepository,
        IUserRepository userRepository,
        IPatientRepository patientRepository,
        IClinicRepository clinicRepository,
        ILogger<AppointmentsController> logger,
        IHubContext<ClinicHub> hubContext,
        IWaitListRepository? waitListRepository = null,
        ITreatmentPlanRepository? treatmentPlanRepository = null)
    {
        _appointmentRepository = appointmentRepository;
        _userRepository = userRepository;
        _patientRepository = patientRepository;
        _clinicRepository = clinicRepository;
        _logger = logger;
        _hubContext = hubContext;
        _waitListRepository = waitListRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
    }

    private sealed class CompositeLockReleaser : IDisposable
    {
        private readonly List<SemaphoreSlim> _acquired;
        private bool _disposed;

        public CompositeLockReleaser(List<SemaphoreSlim> acquired) => _acquired = acquired;

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            for (var i = _acquired.Count - 1; i >= 0; i--)
            {
                _acquired[i].Release();
            }
        }
    }

    private static async Task<IDisposable> AcquireBookingLockAsync(DateTime startTimeUtc, DateTime endTimeUtc)
    {
        var startDate = startTimeUtc.Date;
        var endDate = endTimeUtc > startTimeUtc ? endTimeUtc.AddTicks(-1).Date : startDate;

        // Trava por data global (cross-clinic) pois paciente, dupla e professor são verificados entre todas as clínicas (HIGH-09)
        var stripeIndices = new SortedSet<int>
        {
            (int)((uint)HashCode.Combine(startDate) % (uint)BookingLockStripeCount),
            (int)((uint)HashCode.Combine(endDate) % (uint)BookingLockStripeCount)
        };

        var spanDays = (endDate - startDate).Days;
        for (var d = startDate.AddDays(1); d < endDate && (d - startDate).Days <= 7; d = d.AddDays(1))
        {
            stripeIndices.Add((int)((uint)HashCode.Combine(d) % (uint)BookingLockStripeCount));
        }

        var acquired = new List<SemaphoreSlim>(stripeIndices.Count);
        try
        {
            foreach (var index in stripeIndices)
            {
                var gate = BookingLocks[index];
                await gate.WaitAsync();
                acquired.Add(gate);
            }
            return new CompositeLockReleaser(acquired);
        }
        catch
        {
            for (var i = acquired.Count - 1; i >= 0; i--)
            {
                acquired[i].Release();
            }
            throw;
        }
    }

    private Guid? GetCurrentUserId()
    {
        var raw = User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        return Guid.TryParse(raw, out var id) && id != Guid.Empty ? id : null;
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

        var hasStudentId = studentId.HasValue && studentId.Value != Guid.Empty;
        var normStudent = NormalizeName(studentName);
        if ((hasStudentId || !string.IsNullOrEmpty(normStudent)) &&
            overlappingAll.Any(a =>
                (hasStudentId && a.StudentId == studentId) ||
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

        if (!IsStudentAllowedForAppointment(appointment))
            return Forbid();

        string? clinicName = null;
        if (_clinicRepository != null)
        {
            var clinic = await _clinicRepository.GetByIdAsync(appointment.ClinicId);
            clinicName = clinic?.Name;
        }

        return Ok(new AppointmentResponse(appointment, clinicName));
    }

    /// <summary>
    /// Recupera agendamentos em um intervalo de tempo.
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> GetByRange([FromQuery] DateTime start, [FromQuery] DateTime end, [FromQuery] Guid? clinicId = null)
    {
        var clinics = (await _clinicRepository.GetAllAsync(includeInactive: true)).ToList();
        var effectiveClinicId = await ResolveClinicFilterAsync(clinicId, clinics);

        var appointments = await _appointmentRepository.GetByRangeAsync(start, end, effectiveClinicId);
        var clinicNamesById = clinics.ToDictionary(c => c.Id, c => c.Name);

        var responses = appointments.Select(a =>
            new AppointmentResponse(a, clinicNamesById.TryGetValue(a.ClinicId, out var name) ? name : null));
        return Ok(responses);
    }

    /// <summary>
    /// Lista pacientes na ordem cronológica de cadastro para a Agenda, atualizando automaticamente
    /// a fila quando os procedimentos/atendimentos são concluídos.
    /// </summary>
    [HttpGet("registration-queue")]
    public async Task<IActionResult> GetRegistrationQueue([FromQuery] Guid? clinicId = null)
    {
        var clinics = (await _clinicRepository.GetAllAsync(includeInactive: true)).ToList();
        var effectiveClinicId = await ResolveClinicFilterAsync(clinicId, clinics);
        var clinicNamesById = clinics.ToDictionary(c => c.Id, c => c.Name);

        var patients = (await _patientRepository.GetAllOrderedByRegistrationAsync())
            .Where(p => p.IsActive)
            .ToList();

        var allSystemAppointments = (await _appointmentRepository.GetByRangeAsync(
            new DateTime(2000, 1, 1, 0, 0, 0, DateTimeKind.Utc),
            new DateTime(2100, 1, 1, 0, 0, 0, DateTimeKind.Utc),
            null)).ToList();

        var allPlans = _treatmentPlanRepository != null
            ? (await _treatmentPlanRepository.GetAllPlansAsync()).ToList()
            : new List<TreatmentPlan>();

        var allApptsByPatient = allSystemAppointments
            .GroupBy(a => a.PatientId)
            .ToDictionary(g => g.Key, g => g.ToList());
        var plansByPatient = allPlans
            .GroupBy(p => p.PatientId)
            .ToDictionary(g => g.Key, g => g.ToList());

        var rows = new List<RegistrationQueueItemDto>();
        for (var i = 0; i < patients.Count; i++)
        {
            var patient = patients[i];
            var registrationOrder = patient.RegistrationOrder > 0 ? patient.RegistrationOrder : (i + 1);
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
                // Quando filtrado por clínica, mantém apenas pacientes vinculados a esta clínica
                // ou pacientes recém-cadastrados que ainda não possuem agendamento em nenhuma clínica.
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
                .OrderBy(a => a.Status == AppointmentStatus.InProgress ? 0 :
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
            var allItems = patientPlans?
                .Where(p => p.Status != TreatmentPlanStatus.Cancelled)
                .SelectMany(p => p.Items)
                .Where(it => it.Status != TreatmentItemStatus.Cancelled)
                .ToList() ?? new List<TreatmentItem>();

            var pendingProcs = allItems.Count(it =>
                it.Status == TreatmentItemStatus.Pending || it.Status == TreatmentItemStatus.InProgress);
            var completedProcs = allItems.Count(it => it.Status == TreatmentItemStatus.Completed);

            var hasActiveAppointment = nextAppt != null;
            // Quando filtrado por clínica, exige conclusão real nesta clínica (MED-03)
            var hasCompletedProcedure = effectiveClinicId.HasValue
                ? completedAppts.Count > 0
                : (completedAppts.Count > 0 || completedProcs > 0);
            var isProcedureCompleted = hasCompletedProcedure && !hasActiveAppointment && pendingProcs == 0;

            var lastCompletedAt = lastCompleted?.ActualEndTime ?? lastCompleted?.EndTime;
            var lastCompletedProc = lastCompleted?.ProcedureName;
            if (string.IsNullOrWhiteSpace(lastCompletedProc) && !effectiveClinicId.HasValue && hasCompletedProcedure && completedProcs > 0)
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
                NextAppointmentProcedure: nextAppt?.ProcedureName,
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

            clinic = Clinic.CreateBasic(clinicName ?? "Clínica selecionada", "Clínica Escola", 1, 8, 18);
            clinic.Id = request.ClinicId;
            await _clinicRepository.AddAsync(clinic);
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

        var doctorId = Guid.Empty;
        var seenDoctorCandidates = new HashSet<Guid>();
        foreach (var candidate in new[] { request.DoctorId, effectiveProfessorId, effectiveStudentId, currentUserId })
        {
            if (!candidate.HasValue || candidate.Value == Guid.Empty || !seenDoctorCandidates.Add(candidate.Value))
                continue;

            var selectedUser = await _userRepository.GetByIdAsync(candidate.Value);
            if (selectedUser != null)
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
        using (await AcquireBookingLockAsync(startTime, endTime))
        {
            var conflict = await CheckSchedulingConflictAsync(
                effectiveClinicId,
                clinic.MaxCapacity,
                request.PatientId,
                effectiveStudentId,
                request.StudentName,
                effectiveProfessorId,
                request.ProfessorName,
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
                request.StudentName,
                effectiveProfessorId,
                request.ProfessorName);

            await _appointmentRepository.AddAsync(appointment);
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
                await _hubContext.Clients.Group(ClinicHub.ScheduleGroup).SendAsync("AppointmentCreated", new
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
                await _hubContext.Clients.Group(ClinicHub.ScheduleGroup).SendAsync("AppointmentUpdated", new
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

    private bool IsStudentAllowedForAppointment(Appointment appointment)
    {
        if (CanManageSchedule()) return true;
        if (User?.Identity?.IsAuthenticated != true) return false;
        // Impede aluno de manipular agendamentos sem aluno atribuído (HIGH-09)
        if (!appointment.StudentId.HasValue || appointment.StudentId.Value == Guid.Empty) return false;
        var rawUserId = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        return Guid.TryParse(rawUserId, out var currentUserId) && currentUserId == appointment.StudentId.Value;
    }

    [HttpPatch("{id}/status")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> UpdateStatus(Guid id, [FromBody] UpdateStatusRequest request)
    {
        if (!TryParseAppointmentStatus(request.Status, out var status))
            return BadRequest(new { message = $"Status de agendamento inválido: {request.Status}" });

        if (!CanManageSchedule())
            return Forbid();

        var appointment = await _appointmentRepository.GetByIdAsync(id);
        if (appointment == null) return NotFound();

        if (appointment.Status == AppointmentStatus.Completed && status != AppointmentStatus.Completed)
            return Conflict(new { message = "Não é possível alterar o status de um agendamento já concluído." });

        var isReactivating = !IsBlockingStatus(appointment.Status) && IsBlockingStatus(status);
        if (isReactivating)
        {
            var clinic = _clinicRepository != null
                ? await _clinicRepository.GetByIdAsync(appointment.ClinicId)
                : null;
            if (clinic != null && !clinic.IsActive)
                return BadRequest(new { message = "Não é possível reativar um agendamento em uma clínica inativa." });

            if (_patientRepository != null)
            {
                var patient = await _patientRepository.GetByIdAsync(appointment.PatientId);
                if (patient != null && !patient.IsActive)
                    return BadRequest(new { message = "Não é possível reativar um agendamento para um paciente inativo." });
            }

            var clinicCapacity = Math.Max(1, clinic?.MaxCapacity ?? 1);

            using (await AcquireBookingLockAsync(appointment.StartTime, appointment.EndTime))
            {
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

                appointment.UpdateStatus(status);
                await _appointmentRepository.UpdateAsync(appointment);
            }
        }
        else
        {
            try
            {
                appointment.UpdateStatus(status);
            }
            catch (InvalidOperationException ex)
            {
                return Conflict(new { message = ex.Message });
            }
            await _appointmentRepository.UpdateAsync(appointment);
        }

        if (status == AppointmentStatus.Completed)
        {
            await ResolvePatientWaitListAsync(appointment.PatientId, appointment.ClinicId);
        }
        await NotifyAppointmentUpdatedAsync(appointment.Id);

        return NoContent();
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
                await _hubContext.Clients.Group(ClinicHub.ScheduleGroup).SendAsync("WaitListUpdated", new { clinicId, patientId });
            }
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Aviso ao resolver fila de espera do paciente {PatientId} após conclusão.", patientId);
        }
    }

    [HttpPatch("{id}/arrival")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> RegisterArrival(Guid id)
    {
        var appointment = await _appointmentRepository.GetByIdAsync(id);
        if (appointment == null) return NotFound();
        if (appointment.IsTerminalStatus)
            return Conflict(new { message = "Não é possível registrar chegada para um agendamento concluído, cancelado ou com falta." });

        appointment.RegisterArrival();
        await _appointmentRepository.UpdateAsync(appointment);
        await NotifyAppointmentUpdatedAsync(appointment.Id);
        try
        {
            var clinic = _clinicRepository != null
                ? await _clinicRepository.GetByIdAsync(appointment.ClinicId)
                : null;
            if (_hubContext != null)
            {
                // Não envia nome completo (PII) em broadcast amplo — apenas identificadores/clínica (HIGH-11)
                await _hubContext.Clients.Group(ClinicHub.ScheduleGroup).SendAsync("PatientArrived", new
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
        var appointment = await _appointmentRepository.GetByIdAsync(id);
        if (appointment == null) return NotFound();
        if (appointment.IsTerminalStatus)
            return Conflict(new { message = "Não é possível iniciar um agendamento concluído, cancelado ou com falta." });
        if (!IsStudentAllowedForAppointment(appointment))
            return Forbid();

        appointment.RegisterStart();
        await _appointmentRepository.UpdateAsync(appointment);
        await NotifyAppointmentUpdatedAsync(appointment.Id);
        return NoContent();
    }

    [HttpPatch("{id}/finish")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary,Student")]
    public async Task<IActionResult> RegisterFinish(Guid id)
    {
        var appointment = await _appointmentRepository.GetByIdAsync(id);
        if (appointment == null) return NotFound();
        if (appointment.IsTerminalStatus)
            return Conflict(new { message = "Não é possível finalizar um agendamento concluído, cancelado ou com falta." });
        if (!IsStudentAllowedForAppointment(appointment))
            return Forbid();

        appointment.RegisterFinish();
        await _appointmentRepository.UpdateAsync(appointment);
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
        var appointment = await _appointmentRepository.GetByIdAsync(id);
        if (appointment == null) return NotFound();

        if (appointment.IsTerminalStatus)
            return BadRequest(new { message = "Não é possível reagendar um agendamento concluído, cancelado ou com falta." });

        var startTime = NormalizeUtc(request.StartTime);
        var endTime = NormalizeUtc(request.EndTime);

        if (endTime <= startTime)
            return BadRequest("O horário de término deve ser posterior ao início.");
        if ((endTime - startTime).TotalHours > 24)
            return BadRequest("A duração de um agendamento não pode exceder 24 horas.");

        var clinic = _clinicRepository != null
            ? await _clinicRepository.GetByIdAsync(appointment.ClinicId)
            : null;
        if (clinic != null && !clinic.IsActive)
            return BadRequest(new { message = "Não é possível reagendar em uma clínica inativa." });

        if (_patientRepository != null)
        {
            var patient = await _patientRepository.GetByIdAsync(appointment.PatientId);
            if (patient != null && !patient.IsActive)
                return BadRequest(new { message = "Não é possível reagendar atendimento para um paciente inativo." });
        }

        var clinicCapacity = Math.Max(1, clinic?.MaxCapacity ?? 1);

        using (await AcquireBookingLockAsync(startTime, endTime))
        {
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
            await _appointmentRepository.UpdateAsync(appointment);
        }

        await NotifyAppointmentUpdatedAsync(appointment.Id);
        return NoContent();
    }

    /// <summary>
    /// Permite que um Aluno assuma um agendamento sem aluno atribuído após a recepção registrar a chegada do paciente.
    /// Usa trava atômica por janela de horário para impedir que dois alunos assumam o mesmo atendimento simultaneamente.
    /// </summary>
    [HttpPatch("{id}/claim")]
    [Authorize(Roles = "Student")]
    public async Task<IActionResult> Claim(Guid id, [FromBody] ClaimAppointmentRequest? request = null)
    {
        var currentUserId = GetCurrentUserId();
        if (!currentUserId.HasValue || currentUserId.Value == Guid.Empty)
            return Unauthorized();

        var probe = await _appointmentRepository.GetByIdAsync(id);
        if (probe == null) return NotFound(new { message = "Agendamento não encontrado." });

        Appointment appointment;
        using (await AcquireBookingLockAsync(probe.StartTime, probe.EndTime))
        {
            var locked = await _appointmentRepository.GetByIdAsync(id);
            if (locked == null) return NotFound(new { message = "Agendamento não encontrado." });
            appointment = locked;

            if (appointment.IsTerminalStatus)
                return Conflict(new { message = "Não é possível assumir um agendamento concluído, cancelado ou com falta." });

            if (appointment.StudentId.HasValue && appointment.StudentId.Value != Guid.Empty)
            {
                if (appointment.StudentId.Value != currentUserId.Value)
                    return Conflict(new { message = "Este atendimento já foi assumido por outro aluno." });
            }
            else if (appointment.Status != AppointmentStatus.Arrived)
            {
                return Conflict(new { message = "Só é possível assumir o atendimento após a recepção registrar a chegada do paciente." });
            }

            var overlapping = (await _appointmentRepository.GetByRangeAsync(appointment.StartTime, appointment.EndTime, null))
                .Where(a => a.Id != id
                            && IsBlockingStatus(a.Status)
                            && a.StartTime < appointment.EndTime
                            && a.EndTime > appointment.StartTime
                            && a.StudentId.HasValue
                            && a.StudentId.Value == currentUserId.Value)
                .ToList();
            if (overlapping.Count > 0)
            {
                return Conflict(new { message = "Você já possui outro atendimento ativo neste mesmo horário." });
            }

            var resolvedStudentName = request?.StudentName?.Trim();
            if (string.IsNullOrWhiteSpace(resolvedStudentName))
            {
                var studentUser = _userRepository != null
                    ? await _userRepository.GetByIdAsync(currentUserId.Value)
                    : null;
                resolvedStudentName = studentUser?.Name
                    ?? User.FindFirst(ClaimTypes.Name)?.Value
                    ?? "Aluno";
            }

            appointment.AssignStudent(currentUserId.Value, resolvedStudentName);
            if (request?.StartImmediately == true && appointment.Status == AppointmentStatus.Arrived)
            {
                appointment.RegisterStart();
            }

            await _appointmentRepository.UpdateAsync(appointment);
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
    /// Permite que Professor, Coordenador, Admin, Recepcionista ou Secretária atribua (ou altere)
    /// o aluno/dupla responsável por um agendamento em qualquer etapa não terminal.
    /// </summary>
    [HttpPatch("{id}/assign-student")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> AssignStudent(Guid id, [FromBody] AssignStudentRequest request)
    {
        if (request == null || request.StudentId == Guid.Empty)
            return BadRequest(new { message = "Selecione um aluno válido." });

        User? studentUser = null;
        if (_userRepository != null)
        {
            studentUser = await _userRepository.GetByIdAsync(request.StudentId);
            if (studentUser == null || !studentUser.IsActive)
                return BadRequest(new { message = "Aluno informado não encontrado ou inativo." });
        }

        var probe = await _appointmentRepository.GetByIdAsync(id);
        if (probe == null) return NotFound(new { message = "Agendamento não encontrado." });

        Appointment appointment;
        using (await AcquireBookingLockAsync(probe.StartTime, probe.EndTime))
        {
            var locked = await _appointmentRepository.GetByIdAsync(id);
            if (locked == null) return NotFound(new { message = "Agendamento não encontrado." });
            appointment = locked;

            if (appointment.IsTerminalStatus)
                return Conflict(new { message = "Não é possível atribuir aluno a um agendamento concluído, cancelado ou com falta." });

            var overlapping = (await _appointmentRepository.GetByRangeAsync(appointment.StartTime, appointment.EndTime, null))
                .Where(a => a.Id != id
                            && IsBlockingStatus(a.Status)
                            && a.StartTime < appointment.EndTime
                            && a.EndTime > appointment.StartTime
                            && a.StudentId.HasValue
                            && a.StudentId.Value == request.StudentId)
                .ToList();
            if (overlapping.Count > 0)
            {
                return Conflict(new { message = "Este aluno já possui outro atendimento ativo neste horário." });
            }

            var resolvedStudentName = !string.IsNullOrWhiteSpace(request.StudentName)
                ? request.StudentName.Trim()
                : (studentUser?.Name ?? "Aluno");

            appointment.AssignStudent(request.StudentId, resolvedStudentName);
            await _appointmentRepository.UpdateAsync(appointment);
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
    string? NextAppointmentStudentName,
    string? NextAppointmentProfessorName,
    DateTime? LastCompletedAt,
    string? LastCompletedProcedure);
