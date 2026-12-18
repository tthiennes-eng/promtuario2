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

    public ProntuarioController(
        IProntuarioRepository prontuarioRepository,
        ITreatmentPlanRepository treatmentPlanRepository,
        IAnexoRepository anexoRepository,
        IAppointmentRepository appointmentRepository,
        IHubContext<ClinicHub> hubContext,
        IUserRepository? userRepository = null,
        IPatientChangeLogRepository? patientChangeLogRepository = null)
    {
        _prontuarioRepository = prontuarioRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _anexoRepository = anexoRepository;
        _appointmentRepository = appointmentRepository;
        _hubContext = hubContext;
        _userRepository = userRepository;
        _patientChangeLogRepository = patientChangeLogRepository;
    }

    private Task<string?> ResolveResponsiblePairAsync(Guid patientId, Guid userId, string? explicitPair = null) =>
        DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ResolveForWriteAsync(
            patientId,
            userId,
            explicitPair,
            Request,
            _appointmentRepository,
            _userRepository);

    private async Task NotifyProntuarioUpdatedAsync(Guid patientId, string sheetType)
    {
        try
        {
            await _hubContext.Clients.All.SendAsync("ProntuarioUpdated", new
            {
                patientId,
                sheetType
            });
        }
        catch
        {
            // Não impede a gravação se o hub SignalR falhar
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
    public async Task<IActionResult> GetOdontogram(Guid patientId)
    {
        var odontogram = await _prontuarioRepository.GetOdontogramByPatientIdAsync(patientId);
        return Ok(MapOdontogram(odontogram));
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

        var teeth = new List<ToothCondition>();
        if (request.Teeth != null)
        {
            foreach (var item in request.Teeth)
            {
                var surfaces = new List<ToothSurface>();
                if (item.Surfaces != null)
                {
                    foreach (var s in item.Surfaces)
                    {
                        if (Enum.TryParse<ToothSurface>(s, true, out var parsedSurface) &&
                            Enum.IsDefined(typeof(ToothSurface), parsedSurface))
                        {
                            surfaces.Add(parsedSurface);
                        }
                    }
                }

                if (!Enum.TryParse<ConditionType>(item.Condition, true, out var parsedCondition) ||
                    !Enum.IsDefined(typeof(ConditionType), parsedCondition))
                {
                    parsedCondition = ConditionType.Healthy;
                }

                teeth.Add(new ToothCondition(item.ToothNumber, surfaces, parsedCondition, item.Observation));
            }
        }

        var responsiblePair = await ResolveResponsiblePairAsync(request.PatientId, userId, request.ResponsiblePair);
        var odontogram = Odontogram.Create(request.PatientId, userId, responsiblePair);
        odontogram.ReplaceTeeth(teeth, userId, responsiblePair);
        await _prontuarioRepository.SaveOdontogramAsync(odontogram);
        var persisted = await _prontuarioRepository.GetOdontogramByPatientIdAsync(request.PatientId) ?? odontogram;
        await NotifyProntuarioUpdatedAsync(request.PatientId, "odontogram");

        return Ok(MapOdontogram(persisted));
    }

    [HttpGet("{patientId}/anamnese")]
    public async Task<IActionResult> GetAnamnese(Guid patientId)
    {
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

        var responsiblePair = await ResolveResponsiblePairAsync(patientId, userId);
        var json = responses.GetRawText();
        var anamnese = Anamnese.Create(patientId, json, userId);
        await _prontuarioRepository.SaveAnamneseAsync(anamnese);
        await _prontuarioRepository.SaveClinicalSheetAsync(patientId, "anamnese", json, userId, responsiblePair);
        await NotifyProntuarioUpdatedAsync(patientId, "anamnese");
        return Ok();
    }

    [HttpGet("{patientId}/endodontia")]
    public async Task<IActionResult> GetEndodontia(Guid patientId)
    {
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

        var responsiblePair = await ResolveResponsiblePairAsync(patientId, userId);
        var saved = await _prontuarioRepository.SaveClinicalSheetAsync(patientId, "endodontia", data.GetRawText(), userId, responsiblePair);
        await NotifyProntuarioUpdatedAsync(patientId, "endodontia");
        return Ok(new { id = saved.Id, version = saved.Version, updatedAt = saved.CreatedAt, responsiblePair = saved.ResponsiblePair });
    }

    [HttpGet("{patientId}/periograma")]
    public async Task<IActionResult> GetPeriograma(Guid patientId)
    {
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

        var responsiblePair = await ResolveResponsiblePairAsync(patientId, userId);
        var saved = await _prontuarioRepository.SaveClinicalSheetAsync(patientId, "periograma", data.GetRawText(), userId, responsiblePair);
        await NotifyProntuarioUpdatedAsync(patientId, "periograma");
        return Ok(new { id = saved.Id, version = saved.Version, updatedAt = saved.CreatedAt, responsiblePair = saved.ResponsiblePair });
    }

    [HttpGet("{patientId}/fichas/{sheetType}")]
    public async Task<IActionResult> GetClinicalSheet(Guid patientId, string sheetType)
    {
        var sheet = await _prontuarioRepository.GetLatestClinicalSheetAsync(patientId, sheetType);
        if (sheet == null) return Ok(null);
        return Content(sheet.DataJson, "application/json");
    }

    [HttpPost("{patientId}/fichas/{sheetType}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> SaveClinicalSheet(Guid patientId, string sheetType, [FromBody] JsonElement data)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();
        if (patientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });
        var trimmedSheetType = sheetType?.Trim() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(trimmedSheetType) || trimmedSheetType.Length > 64)
            return BadRequest(new { message = "Tipo de ficha clínica inválido." });

        var isReadOnlySheetForStudent =
            string.Equals(trimmedSheetType, "tcle", StringComparison.OrdinalIgnoreCase) ||
            string.Equals(trimmedSheetType, "encaminhamentos", StringComparison.OrdinalIgnoreCase);
        var isPrivileged = User.IsInRole("Admin") || User.IsInRole("Coordinator") || User.IsInRole("Professor");
        if (isReadOnlySheetForStudent && !isPrivileged)
            return Forbid();

        var responsiblePair = await ResolveResponsiblePairAsync(patientId, userId);
        var rawJson = data.GetRawText();
        var saved = await _prontuarioRepository.SaveClinicalSheetAsync(patientId, trimmedSheetType, rawJson, userId, responsiblePair);

        if (string.Equals(trimmedSheetType, "anamnese", StringComparison.OrdinalIgnoreCase))
        {
            try
            {
                var anamnese = Anamnese.Create(patientId, rawJson, userId);
                await _prontuarioRepository.SaveAnamneseAsync(anamnese);
            }
            catch
            {
                // Não bloqueia se a tabela legada anamneses não estiver presente
            }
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
    public async Task<IActionResult> GetClinicalSheetHistory(Guid patientId, string sheetType)
    {
        var versions = (await _prontuarioRepository.GetClinicalSheetHistoryAsync(patientId, sheetType)).ToList();
        var appointments = (await _appointmentRepository.GetByPatientIdAsync(patientId)).ToList();
        var usersById = new Dictionary<Guid, User>();
        if (_userRepository != null)
        {
            try
            {
                foreach (var u in await _userRepository.GetAllAsync())
                    usersById[u.Id] = u;
            }
            catch { }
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
                parsedData = string.IsNullOrWhiteSpace(v.DataJson)
                    ? JsonDocument.Parse("{}").RootElement.Clone()
                    : JsonSerializer.Deserialize<JsonElement>(v.DataJson);
            }
            catch
            {
                parsedData = JsonDocument.Parse("{}").RootElement.Clone();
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
        var isUnassigned = !e.IsSignedByProfessor && (e.ProfessorId == Guid.Empty || e.ProfessorId == e.StudentId);
        if (isUnassigned)
            return "Aguardando vinculação";

        return e.Professor?.Name ?? fallback;
    }

    [HttpGet("{patientId}/evolutions")]
    public async Task<IActionResult> GetEvolutions(Guid patientId)
    {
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
    public async Task<IActionResult> GetSummary(Guid patientId)
    {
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
    public async Task<IActionResult> GetTimeline(Guid patientId)
    {
        var items = new List<TimelineEventDto>();
        var appointments = (await _appointmentRepository.GetByPatientIdAsync(patientId)).ToList();
        var usersById = new Dictionary<Guid, User>();
        if (_userRepository != null)
        {
            try
            {
                foreach (var u in await _userRepository.GetAllAsync())
                    usersById[u.Id] = u;
            }
            catch { }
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

        var evolutions = await _prontuarioRepository.GetEvolutionHistoryAsync(patientId);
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

        var odontogram = await _prontuarioRepository.GetOdontogramByPatientIdAsync(patientId);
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

        try
        {
            var plans = await _treatmentPlanRepository.GetAllByPatientIdAsync(patientId);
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
        }
        catch { }

        var prescriptions = await _prontuarioRepository.GetPrescriptionHistoryAsync(patientId);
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

        var certificates = await _prontuarioRepository.GetCertificateHistoryAsync(patientId);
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

        var attachments = await _anexoRepository.GetByPacienteIdAsync(patientId);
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

        var sheetVersions = await _prontuarioRepository.GetAllClinicalSheetVersionsAsync(patientId);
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

        if (_patientChangeLogRepository != null)
        {
            try
            {
                var changeLogs = await _patientChangeLogRepository.GetByPatientIdAsync(patientId);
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
            }
            catch { }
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
