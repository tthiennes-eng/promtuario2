using System.Globalization;
using System.Text;
using System.Text.RegularExpressions;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
// Alias para resolver ambiguidade
using Specialty = DentalClinic.Core.Domain.Entities.Specialty;

namespace DentalClinic.Api.Controllers;

[Authorize]
[ApiController]
[Route("api/[controller]")]
public class WaitListController : ControllerBase
{
    private static readonly SemaphoreSlim[] WaitListLocks =
        Enumerable.Range(0, 64).Select(_ => new SemaphoreSlim(1, 1)).ToArray();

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

    private readonly IWaitListRepository _repository;
    private readonly IPatientRepository _patientRepository;
    private readonly IClinicRepository _clinicRepository;
    private readonly ILogger<WaitListController> _logger;
    private readonly Microsoft.AspNetCore.SignalR.IHubContext<DentalClinic.Api.Hubs.ClinicHub>? _hubContext;
    private readonly DentalClinic.Api.Infrastructure.IAppointmentBookingLockProvider _bookingLockProvider;
    private readonly IAppointmentRepository? _appointmentRepository;
    private readonly IProntuarioRepository? _prontuarioRepository;
    private readonly ITreatmentPlanRepository? _treatmentPlanRepository;
    private readonly IAcademicRepository? _academicRepository;

    public WaitListController(
        IWaitListRepository repository,
        IPatientRepository patientRepository,
        IClinicRepository clinicRepository,
        ILogger<WaitListController> logger,
        Microsoft.AspNetCore.SignalR.IHubContext<DentalClinic.Api.Hubs.ClinicHub>? hubContext = null,
        DentalClinic.Api.Infrastructure.IAppointmentBookingLockProvider? bookingLockProvider = null,
        IAppointmentRepository? appointmentRepository = null,
        IProntuarioRepository? prontuarioRepository = null,
        ITreatmentPlanRepository? treatmentPlanRepository = null,
        IAcademicRepository? academicRepository = null)
    {
        _repository = repository;
        _patientRepository = patientRepository;
        _clinicRepository = clinicRepository;
        _logger = logger;
        _hubContext = hubContext;
        _bookingLockProvider = bookingLockProvider ?? DentalClinic.Api.Infrastructure.AppointmentBookingLocks.DefaultProvider;
        _appointmentRepository = appointmentRepository;
        _prontuarioRepository = prontuarioRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _academicRepository = academicRepository;
    }

    private async Task<Clinic?> ResolveClinicAsync(Guid clinicId)
    {
        var clinic = await _clinicRepository.GetByIdAsync(clinicId);
        if (clinic != null) return clinic;

        if (LegacyDeterministicClinicNames.TryGetValue(clinicId, out var mappedName))
        {
            var normalizedTarget = NormalizeName(mappedName);
            var allClinics = await _clinicRepository.GetAllAsync(includeInactive: true);
            return allClinics.FirstOrDefault(c => NormalizeName(c.Name) == normalizedTarget);
        }

        return null;
    }

    private static List<WaitListEntry> OrderEntriesForQueue(IEnumerable<WaitListEntry> entries)
    {
        return entries
            .OrderByDescending(e => PriorityRank(e.Priority))
            .ThenBy(e => e.CreatedAt)
            .ThenBy(e => e.QueueNumber > 0 ? e.QueueNumber : int.MaxValue)
            .ThenBy(e => e.Id)
            .ToList();
    }

    private static object MapWaitListEntryDto(
        WaitListEntry e,
        int position,
        string? fallbackClinicName = null)
    {
        return new
        {
            id = e.Id,
            patientId = e.PatientId,
            patientName = e.Patient?.FullName ?? "Paciente",
            clinicId = e.ClinicId,
            clinicName = e.Clinic?.Name ?? fallbackClinicName,
            specialty = e.Specialty.ToString(),
            priority = e.Priority,
            observation = e.Observation,
            createdAt = e.CreatedAt,
            queueNumber = e.QueueNumber,
            queuePosition = position,
            patientsAhead = Math.Max(0, position - 1)
        };
    }

    [HttpGet("active")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary,Student")]
    public async Task<IActionResult> GetAllActive()
    {
        var entries = await _repository.GetAllActiveAsync();
        var clinics = (await _clinicRepository.GetAllAsync(includeInactive: true))
            .ToDictionary(c => c.Id, c => c);

        var grouped = entries
            .Where(e => !clinics.TryGetValue(e.ClinicId, out var c) || c.IsActive)
            .GroupBy(e => e.ClinicId)
            .OrderBy(g => clinics.TryGetValue(g.Key, out var c) ? c.Name : string.Empty, StringComparer.OrdinalIgnoreCase)
            .SelectMany(group =>
            {
                var clinicName = clinics.TryGetValue(group.Key, out var c) ? c.Name : null;
                var ordered = OrderEntriesForQueue(group);
                return ordered.Select((entry, idx) => MapWaitListEntryDto(entry, idx + 1, clinicName));
            })
            .ToList();

        return Ok(grouped);
    }

    [HttpGet("clinic/{clinicId}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary,Student")]
    public async Task<IActionResult> GetByClinic(Guid clinicId)
    {
        var resolvedClinic = await ResolveClinicAsync(clinicId);
        var effectiveClinicId = resolvedClinic?.Id ?? clinicId;
        var entries = OrderEntriesForQueue(await _repository.GetActiveByClinicAsync(effectiveClinicId));
        return Ok(entries.Select((e, idx) => MapWaitListEntryDto(e, idx + 1, resolvedClinic?.Name)));
    }

    /// <summary>
    /// Fila de espera inteligente: sugere pacientes compatíveis para encaixe imediato
    /// ordenados por compatibilidade de procedimento/especialidade, prioridade (Urgente > Alta > Normal > Baixa)
    /// e maior tempo de espera.
    /// </summary>
    [HttpGet("clinic/{clinicId}/suggestions")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> GetSuggestions(
        Guid clinicId,
        [FromQuery] string? procedure = null,
        [FromQuery] string? specialty = null,
        [FromQuery] Guid? excludePatientId = null,
        [FromQuery] int limit = 5)
    {
        var safeLimit = Math.Clamp(limit, 1, 20);
        var resolvedClinic = await ResolveClinicAsync(clinicId);
        var effectiveClinicId = resolvedClinic?.Id ?? clinicId;
        var entries = (await _repository.GetActiveByClinicAsync(effectiveClinicId))
            .Where(e => !e.IsResolved &&
                        e.Patient != null &&
                        e.Patient.IsActive &&
                        (!excludePatientId.HasValue || excludePatientId.Value == Guid.Empty || e.PatientId != excludePatientId.Value))
            .ToList();

        var normalizedProc = NormalizeName(procedure);
        var targetSpecialty = !string.IsNullOrWhiteSpace(specialty)
            ? ParseSpecialty(specialty)
            : (!string.IsNullOrWhiteSpace(procedure) ? ParseSpecialty(procedure) : (Specialty?)null);
        var nowUtc = DateTime.UtcNow;

        var ranked = entries
            .Select(e =>
            {
                var priorityWeight = PriorityRank(e.Priority);
                var obsNorm = NormalizeName(e.Observation);
                var procedureMatched = !string.IsNullOrEmpty(normalizedProc) &&
                    !string.IsNullOrEmpty(obsNorm) &&
                    (obsNorm.Contains(normalizedProc, StringComparison.Ordinal) ||
                     normalizedProc.Contains(obsNorm, StringComparison.Ordinal));
                var specialtyMatched = targetSpecialty.HasValue &&
                    targetSpecialty.Value != Specialty.IntegratedClinic &&
                    e.Specialty == targetSpecialty.Value;
                var compatibilityScore = (procedureMatched ? 2 : 0) + (specialtyMatched ? 1 : 0);
                var waitDays = Math.Max(0, (int)(nowUtc - e.CreatedAt).TotalDays);
                var reason = procedureMatched
                    ? "Compatível com o procedimento cancelado"
                    : specialtyMatched
                        ? "Mesma especialidade do horário liberado"
                        : priorityWeight >= 3
                            ? $"Prioridade {e.Priority}"
                            : $"Aguardando há {waitDays} dia(s)";

                return new
                {
                    Entry = e,
                    CompatibilityScore = compatibilityScore,
                    PriorityWeight = priorityWeight,
                    WaitDays = waitDays,
                    Reason = reason
                };
            })
            .OrderByDescending(x => x.CompatibilityScore)
            .ThenByDescending(x => x.PriorityWeight)
            .ThenBy(x => x.Entry.CreatedAt)
            .Take(safeLimit)
            .Select(x => new
            {
                id = x.Entry.Id,
                patientId = x.Entry.PatientId,
                patientName = x.Entry.Patient?.FullName ?? "Paciente",
                patientPhone = x.Entry.Patient?.Phone,
                clinicId = x.Entry.ClinicId,
                specialty = x.Entry.Specialty.ToString(),
                priority = x.Entry.Priority,
                observation = x.Entry.Observation,
                createdAt = x.Entry.CreatedAt,
                waitDays = x.WaitDays,
                compatibilityScore = x.CompatibilityScore,
                compatibilityReason = x.Reason
            })
            .ToList();

        return Ok(ranked);
    }

    private static int PriorityRank(string? priority)
    {
        return NormalizeName(priority) switch
        {
            "urgente" or "emergencia" or "critica" => 4,
            "alta" or "preferencial" or "prioritaria" or "prioritario" => 3,
            "normal" or "media" or "" => 2,
            "baixa" => 1,
            _ => 2
        };
    }

    [HttpPost]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student,Receptionist,Secretary")]
    public async Task<IActionResult> Create([FromBody] CreateWaitListRequest request)
    {
        if (request.PatientId == Guid.Empty || request.ClinicId == Guid.Empty)
            return BadRequest(new { message = "Paciente e clínica devem possuir IDs válidos." });

        var isSupervisorOrAdminOrStaff =
            DentalClinic.Api.Infrastructure.PatientAccessGuard.IsSupervisorOrAdmin(User)
            || DentalClinic.Api.Infrastructure.PatientAccessGuard.IsAdministrativeRole(User);
        if (!isSupervisorOrAdminOrStaff)
        {
            var canAccessPatient = await DentalClinic.Api.Infrastructure.PatientAccessGuard.CanAccessPatientClinicallyAsync(
                User,
                request.PatientId,
                _appointmentRepository,
                _prontuarioRepository,
                _treatmentPlanRepository,
                _patientRepository,
                _academicRepository);
            if (!canAccessPatient)
                return Forbid();
        }

        var patient = await _patientRepository.GetByIdAsync(request.PatientId);
        if (patient == null || !patient.IsActive)
            return BadRequest(new { message = "O paciente informado não existe ou está inativo." });

        var clinic = await ResolveClinicAsync(request.ClinicId);
        if (clinic == null || !clinic.IsActive)
            return BadRequest(new { message = "A clínica informada não existe ou está inativa." });

        var lockKey = HashCode.Combine(request.PatientId, clinic.Id);
        var waitListLock = WaitListLocks[(int)((uint)lockKey % (uint)WaitListLocks.Length)];
        WaitListEntry entry;
        using (await _bookingLockProvider.AcquirePatientLockAsync(request.PatientId))
        {
            await waitListLock.WaitAsync();
            try
            {
                var freshPatient = await _patientRepository.GetByIdNoTrackingAsync(request.PatientId);
                if (freshPatient == null || !freshPatient.IsActive)
                    return BadRequest(new { message = "O paciente informado não existe ou está inativo." });
                patient = freshPatient;

                var freshClinic = await _clinicRepository.GetByIdNoTrackingAsync(clinic.Id);
                if (freshClinic == null || !freshClinic.IsActive)
                    return BadRequest(new { message = "A clínica informada não existe ou está inativa." });

                var existingEntries = await _repository.GetActiveByClinicAsync(clinic.Id);
                if (existingEntries.Any(e => e.PatientId == request.PatientId && !e.IsResolved))
                    return Conflict(new { message = "O paciente já está aguardando na fila de espera desta clínica." });

                var priority = string.IsNullOrWhiteSpace(request.Priority) ? "Normal" : request.Priority.Trim();
                if (priority.Length > 50)
                    priority = priority[..50];

                var specialty = ParseSpecialty(request.Specialty);
                entry = WaitListEntry.Create(
                    request.PatientId,
                    clinic.Id,
                    specialty,
                    priority,
                    request.Observation);

                await _repository.AddAsync(entry);
            }
            finally
            {
                waitListLock.Release();
            }
        }

        if (_hubContext != null)
        {
            try
            {
                await DentalClinic.Api.Hubs.ClinicHub.SendToGroupAsync(
                    _hubContext,
                    DentalClinic.Api.Hubs.ClinicHub.ScheduleGroup,
                    "WaitListUpdated",
                    new { clinicId = entry.ClinicId, entryId = entry.Id });
            }
            catch (Exception hubEx)
            {
                _logger.LogWarning(hubEx, "Falha ao emitir WaitListUpdated via SignalR.");
            }
        }

        var orderedClinicEntries = OrderEntriesForQueue(await _repository.GetActiveByClinicAsync(entry.ClinicId));
        var positionIdx = orderedClinicEntries.FindIndex(e => e.Id == entry.Id);
        var queuePosition = positionIdx >= 0 ? positionIdx + 1 : orderedClinicEntries.Count;

        return CreatedAtAction(nameof(GetByClinic), new { clinicId = entry.ClinicId }, new
        {
            id = entry.Id,
            patientId = entry.PatientId,
            patientName = patient.FullName,
            clinicId = entry.ClinicId,
            clinicName = clinic.Name,
            specialty = entry.Specialty.ToString(),
            priority = entry.Priority,
            observation = entry.Observation,
            createdAt = entry.CreatedAt,
            queueNumber = entry.QueueNumber,
            queuePosition,
            patientsAhead = Math.Max(0, queuePosition - 1)
        });
    }

    [HttpPatch("{id}/resolve")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> Resolve(Guid id)
    {
        var entry = await _repository.GetByIdAsync(id);
        if (entry == null) return NotFound();

        entry.Resolve();
        await _repository.UpdateAsync(entry);

        if (_hubContext != null)
        {
            try
            {
                await DentalClinic.Api.Hubs.ClinicHub.SendToGroupAsync(
                    _hubContext,
                    DentalClinic.Api.Hubs.ClinicHub.ScheduleGroup,
                    "WaitListUpdated",
                    new { clinicId = entry.ClinicId, entryId = entry.Id, resolved = true });
            }
            catch (Exception hubEx)
            {
                _logger.LogWarning(hubEx, "Falha ao emitir WaitListUpdated via SignalR.");
            }
        }

        return NoContent();
    }

    private static Specialty ParseSpecialty(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return Specialty.IntegratedClinic;
        if (Enum.TryParse<Specialty>(raw.Trim(), true, out var parsed) &&
            Enum.IsDefined(typeof(Specialty), parsed))
            return parsed;
        return raw.Trim().ToLowerInvariant() switch
        {
            "endodontia" => Specialty.Endodontics,
            "periodontia" => Specialty.Periodontics,
            "protese" or "prótese" => Specialty.Prosthodontics,
            "cirurgia" => Specialty.Surgery,
            "ortodontia" => Specialty.Orthodontics,
            "odontopediatria" => Specialty.PediatricDentistry,
            "implantodontia" => Specialty.Implantology,
            "dentistica" or "dentística" => Specialty.RestorativeDentistry,
            _ => Specialty.IntegratedClinic
        };
    }
}

public record CreateWaitListRequest(
    Guid PatientId,
    Guid ClinicId,
    string? Specialty,
    string? Priority,
    string? Observation);
