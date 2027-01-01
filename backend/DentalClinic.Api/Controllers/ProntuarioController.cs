using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Api.Hubs;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;

namespace DentalClinic.Api.Controllers;

[Authorize]
[ApiController]
[Route("api/[controller]")]
public class ProntuarioController : ControllerBase
{
    private readonly IProntuarioRepository _prontuarioRepository;
    private readonly ITreatmentPlanRepository _treatmentPlanRepository;
    private readonly IAnexoRepository _anexoRepository;
    private readonly IAppointmentRepository _appointmentRepository;
    private readonly IHubContext<ClinicHub> _hubContext;
    private readonly IUserRepository? _userRepository;
    private readonly IPatientChangeLogRepository? _patientChangeLogRepository;
    private readonly ILogger<ProntuarioController>? _logger;
    private readonly IPatientRepository? _patientRepository;
    private readonly IAcademicRepository? _academicRepository;

    public ProntuarioController(
        IProntuarioRepository prontuarioRepository,
        ITreatmentPlanRepository treatmentPlanRepository,
        IAnexoRepository anexoRepository,
        IAppointmentRepository appointmentRepository,
        IHubContext<ClinicHub> hubContext,
        IUserRepository? userRepository = null,
        IPatientChangeLogRepository? patientChangeLogRepository = null,
        ILogger<ProntuarioController>? logger = null,
        IPatientRepository? patientRepository = null,
        IAcademicRepository? academicRepository = null)
    {
        _prontuarioRepository = prontuarioRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _anexoRepository = anexoRepository;
        _appointmentRepository = appointmentRepository;
        _hubContext = hubContext;
        _userRepository = userRepository;
        _patientChangeLogRepository = patientChangeLogRepository;
        _logger = logger;
        _patientRepository = patientRepository;
        _academicRepository = academicRepository;
    }

    private async Task<IActionResult?> ValidatePatientWritableAsync(Guid patientId)
    {
        if (_patientRepository == null) return null;
        var patient = await _patientRepository.GetByIdAsync(patientId);
        if (patient == null)
            return NotFound(new { message = "Paciente não encontrado." });
        if (!patient.IsActive)
            return BadRequest(new { message = "Não é possível registrar dados clínicos para um paciente inativo ou anonimizado." });
        return null;
    }

    private Task<bool> CanAccessPatientClinicallyAsync(Guid patientId) =>
        DentalClinic.Api.Infrastructure.PatientAccessGuard.CanAccessPatientClinicallyAsync(
            User,
            patientId,
            _appointmentRepository,
            _prontuarioRepository,
            _treatmentPlanRepository,
            _patientRepository,
            _academicRepository);

    private async Task<bool> CanAccessAdministrativeSheetAsync(Guid patientId)
    {
        var isAdminOrStaff = DentalClinic.Api.Infrastructure.PatientAccessGuard.IsSupervisorOrAdmin(User)
                             || DentalClinic.Api.Infrastructure.PatientAccessGuard.IsAdministrativeRole(User);
        if (!isAdminOrStaff)
            return await CanAccessPatientClinicallyAsync(patientId);

        if (_patientRepository != null && !DentalClinic.Api.Infrastructure.PatientAccessGuard.IsAdminOrCoordinator(User))
        {
            var patient = await _patientRepository.GetByIdAsync(patientId);
            if (patient == null || !patient.IsActive)
                return false;
        }
        return true;
    }

    private static bool IsAdministrativeSheetType(string sheetType) =>
        string.Equals(sheetType, "tcle", StringComparison.OrdinalIgnoreCase) ||
        string.Equals(sheetType, "encaminhamentos", StringComparison.OrdinalIgnoreCase);

    private Task<string?> ResolveResponsiblePairAsync(Guid patientId, Guid userId, string? explicitPair = null) =>
        DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ResolveForWriteAsync(
            patientId,
            userId,
            explicitPair,
            Request,
            _appointmentRepository,
            _userRepository,
            _academicRepository);

    private async Task NotifyProntuarioUpdatedAsync(Guid patientId, string sheetType)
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
                        sheetType
                    });
            }
        }
        catch (Exception ex)
        {
            _logger?.LogWarning(ex, "Falha ao notificar SignalR ProntuarioUpdated para paciente {PatientId}.", patientId);
        }
    }

    private static string ToCamelCase(string value) =>
        string.IsNullOrEmpty(value) ? value : char.ToLowerInvariant(value[0]) + value[1..];

    private static object? MapOdontogram(Odontogram? o)
    {
        if (o == null) return null;
        return new
        {
            id = o.Id,
            patientId = o.PatientId,
            teeth = o.Teeth.Select(t => new
            {
                toothNumber = t.ToothNumber,
                surfaces = t.Surfaces.Select(s => ToCamelCase(s.ToString())).ToList(),
                condition = ToCamelCase(t.Condition.ToString()),
                observation = t.Observation
            }).ToList(),
            updatedAt = o.UpdatedAt ?? o.CreatedAt,
            updatedBy = o.UpdatedBy.ToString(),
            responsiblePair = o.ResponsiblePair
        };
    }

    private static object? MapAnamnese(Anamnese? a)
    {
        if (a == null) return null;
        JsonElement responses;
        try
        {
            using var doc = JsonDocument.Parse(string.IsNullOrWhiteSpace(a.RespostasJson) ? "{}" : a.RespostasJson);
            responses = doc.RootElement.Clone();
        }
        catch
        {
            using var doc = JsonDocument.Parse("{}");
            responses = doc.RootElement.Clone();
        }

        return new
        {
            id = a.Id,
            patientId = a.PatientId,
            responses,
            respostasJson = a.RespostasJson,
            updatedAt = a.UpdatedAt ?? a.CreatedAt,
            updatedBy = a.CriadoPorId.ToString()
        };
    }

    [HttpGet("{patientId}/odontogram")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetOdontogram(Guid patientId)
    {
        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var odontogram = await _prontuarioRepository.GetOdontogramByPatientIdAsync(patientId);
        return Ok(MapOdontogram(odontogram));
    }

    private const int MaxClinicalJsonBytes = 1_048_576; // 1 MB

    private static bool IsValidFdiToothNumber(int t) =>
        (t >= 11 && t <= 18) ||
        (t >= 21 && t <= 28) ||
        (t >= 31 && t <= 38) ||
        (t >= 41 && t <= 48) ||
        (t >= 51 && t <= 55) ||
        (t >= 61 && t <= 65) ||
        (t >= 71 && t <= 75) ||
        (t >= 81 && t <= 85);

    private IActionResult? ValidateClinicalJsonPayload(JsonElement payload, string label, out string rawJson)
    {
        rawJson = string.Empty;
        if (payload.ValueKind != JsonValueKind.Object)
            return BadRequest(new { message = $"Os dados de {label} devem ser um objeto JSON válido." });

        rawJson = payload.GetRawText();
        if (System.Text.Encoding.UTF8.GetByteCount(rawJson) > MaxClinicalJsonBytes)
            return BadRequest(new { message = $"Os dados de {label} excedem o limite máximo permitido (1 MB)." });

        return null;
    }

    [HttpPost("odontogram")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> SaveOdontogram([FromBody] SaveOdontogramRequest request)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();

        if (request.PatientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });

        if (!await CanAccessPatientClinicallyAsync(request.PatientId))
            return Forbid();

        var patientError = await ValidatePatientWritableAsync(request.PatientId);
        if (patientError != null) return patientError;

        var teeth = new List<ToothCondition>();
        if (request.Teeth != null)
        {
            if (request.Teeth.Count > 256)
                return BadRequest(new { message = "O odontograma não pode conter mais de 256 registros de dentes." });

            foreach (var item in request.Teeth)
            {
                if (item == null) continue;
                if (!IsValidFdiToothNumber(item.ToothNumber))
                    return BadRequest(new { message = $"Número do dente FDI inválido: {item.ToothNumber}." });
                if (item.Observation != null && item.Observation.Trim().Length > 1000)
                    return BadRequest(new { message = "A observação do dente deve ter no máximo 1000 caracteres." });

                var surfaces = new List<ToothSurface>();
                if (item.Surfaces != null)
                {
                    foreach (var s in item.Surfaces)
                    {
                        if (string.IsNullOrWhiteSpace(s) ||
                            !Enum.TryParse<ToothSurface>(s, true, out var parsedSurface) ||
                            !Enum.IsDefined(typeof(ToothSurface), parsedSurface))
                        {
                            return BadRequest(new { message = $"Face dentária inválida: '{s}'." });
                        }
                        surfaces.Add(parsedSurface);
                    }
                }

                if (string.IsNullOrWhiteSpace(item.Condition) ||
                    !Enum.TryParse<ConditionType>(item.Condition, true, out var parsedCondition) ||
                    !Enum.IsDefined(typeof(ConditionType), parsedCondition))
                {
                    return BadRequest(new { message = $"Condição odontológica inválida: '{item.Condition}'." });
                }

                teeth.Add(new ToothCondition(item.ToothNumber, surfaces, parsedCondition, item.Observation?.Trim()));
            }
        }

        var responsiblePair = await ResolveResponsiblePairAsync(request.PatientId, userId, request.ResponsiblePair);
        var odontogram = Odontogram.Create(request.PatientId, userId, responsiblePair);
        odontogram.ReplaceTeeth(teeth, userId, responsiblePair);
        try
        {
            await _prontuarioRepository.SaveOdontogramAsync(odontogram);
        }
        catch (Exception ex) when (ex is InvalidOperationException or Microsoft.EntityFrameworkCore.DbUpdateException)
        {
            _logger?.LogWarning(ex, "Conflito concorrente ao salvar odontograma para o paciente {PatientId}.", request.PatientId);
            return Conflict(new { message = "Conflito concorrente ao salvar odontograma. Recarregue e tente novamente." });
        }
        var persisted = await _prontuarioRepository.GetOdontogramByPatientIdAsync(request.PatientId) ?? odontogram;
        await NotifyProntuarioUpdatedAsync(request.PatientId, "odontogram");

        return Ok(MapOdontogram(persisted));
    }

    [HttpGet("{patientId}/anamnese")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetAnamnese(Guid patientId)
    {
        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var anamnese = await _prontuarioRepository.GetAnamneseByPatientIdAsync(patientId);
        return Ok(MapAnamnese(anamnese));
    }

    [HttpPost("{patientId}/anamnese")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> SaveAnamnese(Guid patientId, [FromBody] JsonElement responses)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();
        if (patientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });
        var payloadError = ValidateClinicalJsonPayload(responses, "anamnese", out var json);
        if (payloadError != null) return payloadError;

        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var patientError = await ValidatePatientWritableAsync(patientId);
        if (patientError != null) return patientError;

        var responsiblePair = await ResolveResponsiblePairAsync(patientId, userId);
        try
        {
            await _prontuarioRepository.SaveAnamneseWithSheetAsync(patientId, json, userId, responsiblePair);
        }
        catch (Exception ex) when (ex is InvalidOperationException or Microsoft.EntityFrameworkCore.DbUpdateException)
        {
            _logger?.LogWarning(ex, "Conflito concorrente ao salvar anamnese para o paciente {PatientId}.", patientId);
            return Conflict(new { message = "Conflito concorrente ao salvar anamnese. Tente novamente." });
        }
        await NotifyProntuarioUpdatedAsync(patientId, "anamnese");
        return Ok();
    }

    [HttpGet("{patientId}/endodontia")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetEndodontia(Guid patientId)
    {
        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var sheet = await _prontuarioRepository.GetLatestClinicalSheetAsync(patientId, "endodontia");
        if (sheet == null) return Ok(null);
        return Content(sheet.DataJson, "application/json");
    }

    [HttpPost("{patientId}/endodontia")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> SaveEndodontia(Guid patientId, [FromBody] JsonElement data)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();
        if (patientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });
        var payloadError = ValidateClinicalJsonPayload(data, "ficha de endodontia", out var rawJson);
        if (payloadError != null) return payloadError;

        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var patientError = await ValidatePatientWritableAsync(patientId);
        if (patientError != null) return patientError;

        var responsiblePair = await ResolveResponsiblePairAsync(patientId, userId);
        ClinicalSheetRecord saved;
        try
        {
            saved = await _prontuarioRepository.SaveClinicalSheetAsync(patientId, "endodontia", rawJson, userId, responsiblePair);
        }
        catch (Exception ex) when (ex is InvalidOperationException or Microsoft.EntityFrameworkCore.DbUpdateException)
        {
            _logger?.LogWarning(ex, "Conflito concorrente ao salvar ficha de endodontia para o paciente {PatientId}.", patientId);
            return Conflict(new { message = "Conflito concorrente ao salvar ficha de endodontia. Tente novamente." });
        }
        await NotifyProntuarioUpdatedAsync(patientId, "endodontia");
        return Ok(new { id = saved.Id, version = saved.Version, updatedAt = saved.CreatedAt, responsiblePair = saved.ResponsiblePair });
    }

    [HttpGet("{patientId}/periograma")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetPeriograma(Guid patientId)
    {
        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var sheet = await _prontuarioRepository.GetLatestClinicalSheetAsync(patientId, "periograma");
        if (sheet == null) return Ok(null);
        return Content(sheet.DataJson, "application/json");
    }

    [HttpPost("{patientId}/periograma")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> SavePeriograma(Guid patientId, [FromBody] JsonElement data)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();
        if (patientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });
        var payloadError = ValidateClinicalJsonPayload(data, "periograma", out var rawJson);
        if (payloadError != null) return payloadError;

        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var patientError = await ValidatePatientWritableAsync(patientId);
        if (patientError != null) return patientError;

        var responsiblePair = await ResolveResponsiblePairAsync(patientId, userId);
        ClinicalSheetRecord saved;
        try
        {
            saved = await _prontuarioRepository.SaveClinicalSheetAsync(patientId, "periograma", rawJson, userId, responsiblePair);
        }
        catch (Exception ex) when (ex is InvalidOperationException or Microsoft.EntityFrameworkCore.DbUpdateException)
        {
            _logger?.LogWarning(ex, "Conflito concorrente ao salvar periograma para o paciente {PatientId}.", patientId);
            return Conflict(new { message = "Conflito concorrente ao salvar periograma. Tente novamente." });
        }
        await NotifyProntuarioUpdatedAsync(patientId, "periograma");
        return Ok(new { id = saved.Id, version = saved.Version, updatedAt = saved.CreatedAt, responsiblePair = saved.ResponsiblePair });
    }

    [HttpGet("{patientId}/fichas/{sheetType}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student,Receptionist,Secretary")]
    public async Task<IActionResult> GetClinicalSheet(Guid patientId, string sheetType)
    {
        var trimmed = sheetType?.Trim() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(trimmed) || trimmed.Length > 64)
            return BadRequest(new { message = "Tipo de ficha clínica inválido." });

        if (IsAdministrativeSheetType(trimmed))
        {
            if (!await CanAccessAdministrativeSheetAsync(patientId))
                return Forbid();
        }
        else
        {
            if (!await CanAccessPatientClinicallyAsync(patientId))
                return Forbid();
        }

        var sheet = await _prontuarioRepository.GetLatestClinicalSheetAsync(patientId, trimmed);
        if (sheet == null) return Ok(null);
        return Content(sheet.DataJson, "application/json");
    }

    private static readonly HashSet<string> AllowedClinicalSheetTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        "anamnese",
        "extraoral",
        "intraoral",
        "oclusal",
        "periograma",
        "endodontia",
        "ppr",
        "dtm",
        "odontopediatria",
        "pressao_arterial",
        "odontograma_dentes",
        "encaminhamentos",
        "tcle"
    };

    [HttpPost("{patientId}/fichas/{sheetType}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student,Receptionist,Secretary")]
    public async Task<IActionResult> SaveClinicalSheet(Guid patientId, string sheetType, [FromBody] JsonElement data)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();
        if (patientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });
        var trimmedSheetType = sheetType?.Trim().ToLowerInvariant() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(trimmedSheetType) ||
            trimmedSheetType.Length > 64 ||
            !AllowedClinicalSheetTypes.Contains(trimmedSheetType))
            return BadRequest(new { message = "Tipo de ficha clínica inválido ou não suportado." });

        var payloadError = ValidateClinicalJsonPayload(data, "ficha clínica", out _);
        if (payloadError != null) return payloadError;

        if (IsAdministrativeSheetType(trimmedSheetType))
        {
            // TCLE e encaminhamentos: Admin, Coordinator, Professor, Receptionist, Secretary ou Student vinculado ao paciente
            var canManageAdminSheets = DentalClinic.Api.Infrastructure.PatientAccessGuard.IsSupervisorOrAdmin(User)
                                       || DentalClinic.Api.Infrastructure.PatientAccessGuard.IsAdministrativeRole(User)
                                       || await CanAccessPatientClinicallyAsync(patientId);
            if (!canManageAdminSheets)
                return Forbid();
        }
        else
        {
            // Fichas clínicas: somente Admin, Coordinator, Professor e Student vinculado (bloqueado para Receptionist/Secretary)
            if (!await CanAccessPatientClinicallyAsync(patientId))
                return Forbid();
        }

        var patientError = await ValidatePatientWritableAsync(patientId);
        if (patientError != null) return patientError;

        var responsiblePair = await ResolveResponsiblePairAsync(patientId, userId);
        var rawJson = data.GetRawText();

        ClinicalSheetRecord saved;
        try
        {
            if (string.Equals(trimmedSheetType, "anamnese", StringComparison.OrdinalIgnoreCase))
            {
                saved = await _prontuarioRepository.SaveAnamneseWithSheetAsync(patientId, rawJson, userId, responsiblePair);
            }
            else
            {
                saved = await _prontuarioRepository.SaveClinicalSheetAsync(patientId, trimmedSheetType, rawJson, userId, responsiblePair);
            }
        }
        catch (Exception ex) when (ex is InvalidOperationException or Microsoft.EntityFrameworkCore.DbUpdateException)
        {
            _logger?.LogWarning(ex, "Conflito concorrente ao salvar ficha {SheetType} do paciente {PatientId}.", trimmedSheetType, patientId);
            return Conflict(new { message = "Conflito de versão ao salvar a ficha clínica. Recarregue e tente novamente." });
        }

        await NotifyProntuarioUpdatedAsync(patientId, trimmedSheetType);

        return Ok(new
        {
            id = saved.Id,
            sheetType = saved.SheetType,
            version = saved.Version,
            createdAt = saved.CreatedAt,
            responsiblePair = saved.ResponsiblePair
        });
    }

    [HttpGet("{patientId}/fichas/{sheetType}/history")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student,Receptionist,Secretary")]
    public async Task<IActionResult> GetClinicalSheetHistory(Guid patientId, string sheetType)
    {
        var trimmed = sheetType?.Trim() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(trimmed) || trimmed.Length > 64)
            return BadRequest(new { message = "Tipo de ficha clínica inválido." });

        if (IsAdministrativeSheetType(trimmed))
        {
            if (!await CanAccessAdministrativeSheetAsync(patientId))
                return Forbid();
        }
        else if (!await CanAccessPatientClinicallyAsync(patientId))
        {
            return Forbid();
        }

        var versions = (await _prontuarioRepository.GetClinicalSheetHistoryAsync(patientId, trimmed)).ToList();
        var appointments = (await _appointmentRepository.GetByPatientIdAsync(patientId)).ToList();
        var usersById = new Dictionary<Guid, User>();
        if (_userRepository != null && versions.Count > 0)
        {
            try
            {
                var actorIds = versions.Select(v => v.CreatedByUserId).Where(id => id != Guid.Empty).Distinct().ToList();
                foreach (var u in await _userRepository.GetByIdsAsync(actorIds))
                    usersById[u.Id] = u;
            }
            catch (Exception ex)
            {
                _logger?.LogWarning(ex, "Falha ao carregar autores do histórico de fichas do paciente {PatientId}.", patientId);
            }
        }

        return Ok(versions.Select(v =>
        {
            usersById.TryGetValue(v.CreatedByUserId, out var actor);
            var pair = DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ResolveFromContext(
                v.ResponsiblePair,
                actor,
                appointments,
                v.CreatedAt);
            JsonElement parsedData;
            try
            {
                if (string.IsNullOrWhiteSpace(v.DataJson))
                {
                    using var emptyDoc = JsonDocument.Parse("{}");
                    parsedData = emptyDoc.RootElement.Clone();
                }
                else
                {
                    parsedData = JsonSerializer.Deserialize<JsonElement>(v.DataJson);
                }
            }
            catch
            {
                using var fallbackDoc = JsonDocument.Parse("{}");
                parsedData = fallbackDoc.RootElement.Clone();
            }

            return new
            {
                id = v.Id,
                sheetType = v.SheetType,
                version = v.Version,
                createdAt = v.CreatedAt,
                responsiblePair = pair,
                data = parsedData
            };
        }));
    }

    private static string ResolveProfessorDisplayName(Evolution e, string fallback = "Professor")
    {
        if (e.IsUnassignedStudentEvolution())
            return "Aguardando vinculação";

        return e.Professor?.Name ?? fallback;
    }

    [HttpGet("{patientId}/evolutions")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetEvolutions(Guid patientId)
    {
        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var evolutions = await _prontuarioRepository.GetEvolutionHistoryAsync(patientId);
        return Ok(evolutions.Select(e => new
        {
            id = e.Id,
            patientId = e.PatientId,
            studentId = e.StudentId,
            studentName = !string.IsNullOrWhiteSpace(e.ResponsiblePair)
                ? e.ResponsiblePair
                : (e.Student?.Name ?? "Aluno"),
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

    [HttpGet("{patientId}/summary")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetSummary(Guid patientId)
    {
        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var sheets = (await _prontuarioRepository.GetAllLatestClinicalSheetsAsync(patientId)).ToList();
        var odontogram = await _prontuarioRepository.GetOdontogramByPatientIdAsync(patientId);
        var evolutions = (await _prontuarioRepository.GetEvolutionHistoryAsync(patientId)).ToList();
        var prescriptions = (await _prontuarioRepository.GetPrescriptionHistoryAsync(patientId)).ToList();
        var certificates = (await _prontuarioRepository.GetCertificateHistoryAsync(patientId)).ToList();
        var attachments = (await _anexoRepository.GetByPacienteIdAsync(patientId)).ToList();
        var activePlan = await _treatmentPlanRepository.GetActivePlanByPatientIdAsync(patientId);

        var sheetMap = sheets.ToDictionary(
            s => s.SheetType,
            s => (object)new { version = s.Version, updatedAt = s.CreatedAt });

        return Ok(new
        {
            sheets = sheetMap,
            odontogramTeethCount = odontogram?.Teeth.Count ?? 0,
            odontogramUpdatedAt = odontogram?.UpdatedAt ?? odontogram?.CreatedAt,
            evolutionsCount = evolutions.Count,
            pendingSignaturesCount = evolutions.Count(e => !e.IsSignedByProfessor),
            prescriptionsCount = prescriptions.Count,
            certificatesCount = certificates.Count,
            attachmentsCount = attachments.Count,
            treatmentPlanTotalItems = activePlan?.Items.Count ?? 0,
            treatmentPlanCompletedItems = activePlan?.Items.Count(i => i.Status == TreatmentItemStatus.Completed) ?? 0,
            treatmentPlanStatus = activePlan?.Status.ToString()
        });
    }

    [HttpGet("{patientId}/timeline")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetTimeline(Guid patientId)
    {
        if (!await CanAccessPatientClinicallyAsync(patientId))
            return Forbid();

        var items = new List<TimelineEventDto>();
        var appointments = (await _appointmentRepository.GetByPatientIdAsync(patientId)).ToList();
        var evolutions = (await _prontuarioRepository.GetEvolutionHistoryAsync(patientId)).ToList();
        var odontogram = await _prontuarioRepository.GetOdontogramByPatientIdAsync(patientId);
        var prescriptions = (await _prontuarioRepository.GetPrescriptionHistoryAsync(patientId)).ToList();
        var certificates = (await _prontuarioRepository.GetCertificateHistoryAsync(patientId)).ToList();
        var attachments = (await _anexoRepository.GetByPacienteIdAsync(patientId)).ToList();
        var sheetVersions = (await _prontuarioRepository.GetAllClinicalSheetVersionMetadataAsync(patientId)).ToList();

        var plans = new List<TreatmentPlan>();
        try
        {
            plans = (await _treatmentPlanRepository.GetAllByPatientIdAsync(patientId)).ToList();
        }
        catch (Exception ex)
        {
            _logger?.LogWarning(ex, "Falha ao carregar planos de tratamento para timeline do paciente {PatientId}.", patientId);
        }

        var changeLogs = new List<PatientChangeLog>();
        if (_patientChangeLogRepository != null)
        {
            try
            {
                changeLogs = (await _patientChangeLogRepository.GetByPatientIdAsync(patientId)).ToList();
            }
            catch (Exception ex)
            {
                _logger?.LogWarning(ex, "Falha ao carregar histórico cadastral para timeline do paciente {PatientId}.", patientId);
            }
        }

        // Carrega apenas os usuários efetivamente referenciados na timeline (HIGH-15)
        var usersById = new Dictionary<Guid, User>();
        if (_userRepository != null)
        {
            try
            {
                var actorIds = new HashSet<Guid>();
                foreach (var e in evolutions) actorIds.Add(e.StudentId);
                if (odontogram != null && odontogram.UpdatedBy != Guid.Empty) actorIds.Add(odontogram.UpdatedBy);
                foreach (var p in plans) actorIds.Add(p.CreatedByUserId);
                foreach (var p in prescriptions) actorIds.Add(p.DoctorId);
                foreach (var c in certificates) actorIds.Add(c.DoctorId);
                foreach (var a in attachments)
                {
                    if (a.CriadoPorId.HasValue) actorIds.Add(a.CriadoPorId.Value);
                }
                foreach (var s in sheetVersions) actorIds.Add(s.CreatedByUserId);
                foreach (var a in appointments)
                {
                    if (a.StudentId.HasValue) actorIds.Add(a.StudentId.Value);
                    actorIds.Add(a.DoctorId);
                }
                foreach (var l in changeLogs) actorIds.Add(l.UserId);
                actorIds.Remove(Guid.Empty);

                foreach (var u in await _userRepository.GetByIdsAsync(actorIds))
                    usersById[u.Id] = u;
            }
            catch (Exception ex)
            {
                _logger?.LogWarning(ex, "Falha ao carregar usuários da timeline do paciente {PatientId}.", patientId);
            }
        }

        string ResolvePair(string? stored, Guid? actorId, DateTime whenUtc, string? fallback = null)
        {
            User? actor = null;
            if (actorId.HasValue && actorId.Value != Guid.Empty)
                usersById.TryGetValue(actorId.Value, out actor);
            return DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ResolveFromContext(
                stored,
                actor,
                appointments,
                whenUtc,
                fallback);
        }

        foreach (var e in evolutions)
        {
            var cleanDesc = System.Text.RegularExpressions.Regex.Replace(
                e.Description ?? string.Empty,
                @"\s*\[item:[0-9a-fA-F\-]{8,36}\]\s*$",
                string.Empty).Trim();
            var pair = ResolvePair(e.ResponsiblePair, e.StudentId, e.CreatedAt, e.Student?.Name);
            items.Add(new TimelineEventDto(
                e.Id.ToString(),
                "evolution",
                $"Evolução Clínica ({e.Clinic?.Name ?? "Clínica Geral"})",
                cleanDesc,
                e.CreatedAt,
                e.IsSignedByProfessor ? "Assinada" : "Pendente de assinatura",
                $"Prof: {ResolveProfessorDisplayName(e, "Não inf.")}",
                pair,
                null));
        }

        if (odontogram != null && (odontogram.Teeth.Count > 0 || odontogram.UpdatedAt.HasValue))
        {
            var odoDate = odontogram.UpdatedAt ?? odontogram.CreatedAt;
            var pair = ResolvePair(odontogram.ResponsiblePair, odontogram.UpdatedBy, odoDate);
            items.Add(new TimelineEventDto(
                odontogram.Id.ToString(),
                "odontogram",
                "Odontograma Atualizado",
                $"{odontogram.Teeth.Count} dente(s)/face(s) registrado(s) no odontograma.",
                odoDate,
                $"{odontogram.Teeth.Count} registro(s)",
                null,
                pair,
                null));
        }

        foreach (var plan in plans)
        {
            var planDate = plan.UpdatedAt ?? plan.CreatedAt;
            var pair = ResolvePair(plan.ResponsiblePair, plan.CreatedByUserId, planDate, plan.CreatedBy?.Name);
            var doneCount = plan.Items.Count(i => i.Status == TreatmentItemStatus.Completed);
            var totalCount = plan.Items.Count(i => i.Status != TreatmentItemStatus.Cancelled);
            var procSummary = plan.Items.Count > 0
                ? string.Join(", ", plan.Items.Take(4).Select(i => i.ToothNumber.HasValue ? $"{i.ProcedureName} (Dente {i.ToothNumber})" : i.ProcedureName))
                : plan.Description;
            items.Add(new TimelineEventDto(
                plan.Id.ToString(),
                "treatment_plan",
                "Plano de Tratamento",
                string.IsNullOrWhiteSpace(procSummary) ? "Plano de tratamento atualizado." : procSummary,
                planDate,
                $"{doneCount}/{totalCount} concluído(s)",
                $"Status: {plan.Status}",
                pair,
                null));
        }

        foreach (var p in prescriptions)
        {
            var meds = string.Join(", ", p.Items.Select(i => i.MedicineName));
            var pair = ResolvePair(p.ResponsiblePair, p.DoctorId, p.CreatedAt, p.Doctor?.Name);
            items.Add(new TimelineEventDto(
                p.Id.ToString(),
                "prescription",
                "Receita Emitida",
                string.IsNullOrWhiteSpace(meds) ? (p.Observations ?? "Receita odontológica") : meds,
                p.CreatedAt,
                $"{p.Items.Count} item(ns)",
                $"Profissional: {p.Doctor?.Name ?? "Não inf."}",
                pair,
                null));
        }

        foreach (var c in certificates)
        {
            var pair = ResolvePair(c.ResponsiblePair, c.DoctorId, c.CreatedAt, c.Doctor?.Name);
            items.Add(new TimelineEventDto(
                c.Id.ToString(),
                "certificate",
                $"Atestado ({c.DaysOfRest} dia(s))",
                c.Content,
                c.CreatedAt,
                string.IsNullOrWhiteSpace(c.CID) ? "Sem CID" : $"CID {c.CID}",
                $"Profissional: {c.Doctor?.Name ?? "Não inf."}",
                pair,
                null));
        }

        foreach (var a in attachments)
        {
            var pair = ResolvePair(a.ResponsiblePair, a.CriadoPorId, a.CreatedAt, a.CriadoPor?.Name);
            items.Add(new TimelineEventDto(
                a.Id.ToString(),
                "exam",
                $"Exame / Anexo ({a.Tipo})",
                a.Nome,
                a.CreatedAt,
                a.Tipo,
                null,
                pair,
                null));
        }

        foreach (var s in sheetVersions)
        {
            var label = s.SheetType switch
            {
                "anamnese" => "Anamnese",
                "extraoral" => "Exame Extraoral",
                "intraoral" => "Exame Intraoral",
                "periograma" => "Periograma",
                "endodontia" => "Endodontia",
                "ppr" => "Ficha PPR",
                "dtm" => "Ficha DTM",
                "odontopediatria" => "Odontopediatria",
                "pressao_arterial" => "Pressão Arterial",
                "odontograma_dentes" => "Odontograma — Dentes",
                "oclusal" => "Exame Oclusal",
                "encaminhamentos" => "Encaminhamento Interno",
                "tcle" => "Termo de Consentimento (TCLE)",
                _ => s.SheetType.ToUpperInvariant()
            };
            var pair = ResolvePair(s.ResponsiblePair, s.CreatedByUserId, s.CreatedAt);
            items.Add(new TimelineEventDto(
                s.Id.ToString(),
                "sheet",
                $"{label} (v{s.Version})",
                $"Ficha clínica registrada na versão {s.Version}.",
                s.CreatedAt,
                $"v{s.Version}",
                null,
                pair,
                s.SheetType));
        }

        foreach (var a in appointments)
        {
            var pair = !string.IsNullOrWhiteSpace(a.StudentName)
                ? a.StudentName.Trim()
                : ResolvePair(null, a.StudentId ?? a.DoctorId, a.StartTime, a.Doctor?.Name);
            items.Add(new TimelineEventDto(
                a.Id.ToString(),
                "appointment",
                $"Agendamento: {a.ProcedureName ?? "Avaliação"}",
                a.Notes ?? "Consulta agendada",
                a.StartTime,
                a.Status.ToString(),
                !string.IsNullOrWhiteSpace(a.ProfessorName) ? $"Prof: {a.ProfessorName}" : null,
                pair,
                null));
        }

        foreach (var log in changeLogs)
        {
            var pair = ResolvePair(log.ResponsiblePair, log.UserId, log.Timestamp, log.UserName);
            items.Add(new TimelineEventDto(
                log.Id.ToString(),
                "registration",
                "Alteração Cadastral",
                $"Dados cadastrais atualizados por {log.UserName}.",
                log.Timestamp,
                "Cadastro",
                null,
                pair,
                null));
        }

        return Ok(items.OrderByDescending(i => i.Date));
    }
}

public record OdontogramToothDto(int ToothNumber, List<string>? Surfaces, string Condition, string? Observation);
public record SaveOdontogramRequest(Guid PatientId, List<OdontogramToothDto>? Teeth, string? ResponsiblePair = null);
public record TimelineEventDto(
    string Id,
    string Category,
    string Title,
    string Description,
    DateTime Date,
    string? Badge,
    string? Metadata,
    string? ResponsiblePair = null,
    string? SheetType = null);
