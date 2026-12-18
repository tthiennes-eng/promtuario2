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

    public ProntuarioController(
        IProntuarioRepository prontuarioRepository,
        ITreatmentPlanRepository treatmentPlanRepository,
        IAnexoRepository anexoRepository,
        IAppointmentRepository appointmentRepository,
        IHubContext<ClinicHub> hubContext)
    {
        _prontuarioRepository = prontuarioRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _anexoRepository = anexoRepository;
        _appointmentRepository = appointmentRepository;
        _hubContext = hubContext;
    }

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
            updatedBy = o.UpdatedBy.ToString()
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

        var odontogram = Odontogram.Create(request.PatientId, userId);
        odontogram.ReplaceTeeth(teeth, userId);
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
    public async Task<IActionResult> SaveAnamnese(Guid patientId, [FromBody] JsonElement responses)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();
        if (patientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });

        var json = responses.GetRawText();
        var anamnese = Anamnese.Create(patientId, json, userId);
        await _prontuarioRepository.SaveAnamneseAsync(anamnese);
        await _prontuarioRepository.SaveClinicalSheetAsync(patientId, "anamnese", json, userId);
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
    public async Task<IActionResult> SaveEndodontia(Guid patientId, [FromBody] JsonElement data)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();
        if (patientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });

        var saved = await _prontuarioRepository.SaveClinicalSheetAsync(patientId, "endodontia", data.GetRawText(), userId);
        await NotifyProntuarioUpdatedAsync(patientId, "endodontia");
        return Ok(new { id = saved.Id, version = saved.Version, updatedAt = saved.CreatedAt });
    }

    [HttpGet("{patientId}/periograma")]
    public async Task<IActionResult> GetPeriograma(Guid patientId)
    {
        var sheet = await _prontuarioRepository.GetLatestClinicalSheetAsync(patientId, "periograma");
        if (sheet == null) return Ok(null);
        return Content(sheet.DataJson, "application/json");
    }

    [HttpPost("{patientId}/periograma")]
    public async Task<IActionResult> SavePeriograma(Guid patientId, [FromBody] JsonElement data)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var userId))
            return Unauthorized();
        if (patientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });

        var saved = await _prontuarioRepository.SaveClinicalSheetAsync(patientId, "periograma", data.GetRawText(), userId);
        await NotifyProntuarioUpdatedAsync(patientId, "periograma");
        return Ok(new { id = saved.Id, version = saved.Version, updatedAt = saved.CreatedAt });
    }

    [HttpGet("{patientId}/fichas/{sheetType}")]
    public async Task<IActionResult> GetClinicalSheet(Guid patientId, string sheetType)
    {
        var sheet = await _prontuarioRepository.GetLatestClinicalSheetAsync(patientId, sheetType);
        if (sheet == null) return Ok(null);
        return Content(sheet.DataJson, "application/json");
    }

    [HttpPost("{patientId}/fichas/{sheetType}")]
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
        var isPrivileged = User.IsInRole("Admin") || User.IsInRole("Coordinator") ||
                           User.IsInRole("Professor") || User.IsInRole("Receptionist") || User.IsInRole("Secretary");
        if (isReadOnlySheetForStudent && !isPrivileged)
            return Forbid();

        var rawJson = data.GetRawText();
        var saved = await _prontuarioRepository.SaveClinicalSheetAsync(patientId, trimmedSheetType, rawJson, userId);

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
            createdAt = saved.CreatedAt
        });
    }

    [HttpGet("{patientId}/fichas/{sheetType}/history")]
    public async Task<IActionResult> GetClinicalSheetHistory(Guid patientId, string sheetType)
    {
        var versions = await _prontuarioRepository.GetClinicalSheetHistoryAsync(patientId, sheetType);
        return Ok(versions.Select(v => new
        {
            id = v.Id,
            sheetType = v.SheetType,
            version = v.Version,
            createdAt = v.CreatedAt,
            data = JsonSerializer.Deserialize<JsonElement>(v.DataJson)
        }));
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
            studentName = e.Student?.Name ?? "Aluno",
            professorId = e.ProfessorId,
            professorName = e.Professor?.Name ?? "Professor",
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

        var evolutions = await _prontuarioRepository.GetEvolutionHistoryAsync(patientId);
        foreach (var e in evolutions)
        {
            var cleanDesc = System.Text.RegularExpressions.Regex.Replace(
                e.Description ?? string.Empty,
                @"\s*\[item:[0-9a-fA-F\-]{8,36}\]\s*$",
                string.Empty).Trim();
            items.Add(new TimelineEventDto(
                e.Id.ToString(),
                "evolution",
                $"Evolução Clínica ({e.Clinic?.Name ?? "Clínica Geral"})",
                cleanDesc,
                e.CreatedAt,
                e.IsSignedByProfessor ? "Assinada" : "Pendente de assinatura",
                $"Aluno: {e.Student?.Name ?? "Não inf."} • Prof: {e.Professor?.Name ?? "Não inf."}"));
        }

        var prescriptions = await _prontuarioRepository.GetPrescriptionHistoryAsync(patientId);
        foreach (var p in prescriptions)
        {
            var meds = string.Join(", ", p.Items.Select(i => i.MedicineName));
            items.Add(new TimelineEventDto(
                p.Id.ToString(),
                "prescription",
                "Receita Emitida",
                string.IsNullOrWhiteSpace(meds) ? (p.Observations ?? "Receita odontológica") : meds,
                p.CreatedAt,
                $"{p.Items.Count} item(ns)",
                $"Profissional: {p.Doctor?.Name ?? "Não inf."}"));
        }

        var certificates = await _prontuarioRepository.GetCertificateHistoryAsync(patientId);
        foreach (var c in certificates)
        {
            items.Add(new TimelineEventDto(
                c.Id.ToString(),
                "certificate",
                $"Atestado ({c.DaysOfRest} dia(s))",
                c.Content,
                c.CreatedAt,
                string.IsNullOrWhiteSpace(c.CID) ? "Sem CID" : $"CID {c.CID}",
                $"Profissional: {c.Doctor?.Name ?? "Não inf."}"));
        }

        var attachments = await _anexoRepository.GetByPacienteIdAsync(patientId);
        foreach (var a in attachments)
        {
            items.Add(new TimelineEventDto(
                a.Id.ToString(),
                "exam",
                $"Exame / Anexo ({a.Tipo})",
                a.Nome,
                a.CreatedAt,
                a.Tipo,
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
            items.Add(new TimelineEventDto(
                s.Id.ToString(),
                "sheet",
                $"{label} (v{s.Version})",
                $"Ficha clínica registrada na versão {s.Version}.",
                s.CreatedAt,
                $"v{s.Version}",
                s.SheetType));
        }

        var appointments = await _appointmentRepository.GetByPatientIdAsync(patientId);
        foreach (var a in appointments)
        {
            items.Add(new TimelineEventDto(
                a.Id.ToString(),
                "appointment",
                $"Agendamento: {a.ProcedureName ?? "Avaliação"}",
                a.Notes ?? "Consulta agendada",
                a.StartTime,
                a.Status.ToString(),
                a.StudentName != null ? $"Dupla: {a.StudentName}" : null));
        }

        return Ok(items.OrderByDescending(i => i.Date));
    }
}

public record OdontogramToothDto(int ToothNumber, List<string>? Surfaces, string Condition, string? Observation);
public record SaveOdontogramRequest(Guid PatientId, List<OdontogramToothDto>? Teeth);
public record TimelineEventDto(
    string Id,
    string Category,
    string Title,
    string Description,
    DateTime Date,
    string? Badge,
    string? Metadata);
