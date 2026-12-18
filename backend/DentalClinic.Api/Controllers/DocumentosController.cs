using System.Security.Claims;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para emissão e histórico de documentos clínicos (receitas e atestados).
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class DocumentosController : ControllerBase
{
    private readonly IProntuarioRepository _prontuarioRepository;
    private readonly IClinicRepository _clinicRepository;
    private readonly ILogger<DocumentosController> _logger;
    private readonly IAppointmentRepository? _appointmentRepository;
    private readonly IUserRepository? _userRepository;

    public DocumentosController(
        IProntuarioRepository prontuarioRepository,
        IClinicRepository clinicRepository,
        ILogger<DocumentosController> logger,
        IAppointmentRepository? appointmentRepository = null,
        IUserRepository? userRepository = null)
    {
        _prontuarioRepository = prontuarioRepository;
        _clinicRepository = clinicRepository;
        _logger = logger;
        _appointmentRepository = appointmentRepository;
        _userRepository = userRepository;
    }

    private async Task<Guid> ResolveClinicIdAsync(Guid? requestedClinicId)
    {
        if (requestedClinicId.HasValue && requestedClinicId.Value != Guid.Empty)
        {
            var clinic = await _clinicRepository.GetByIdAsync(requestedClinicId.Value);
            if (clinic != null) return clinic.Id;
        }
        var first = (await _clinicRepository.GetAllAsync()).FirstOrDefault();
        return first?.Id ?? Guid.Empty;
    }

    [HttpPost("receitas")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> CreatePrescription([FromBody] CreatePrescriptionRequest request)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var doctorId))
            return Unauthorized();

        if (request.PatientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });
        var validItems = request.Items?
            .Where(i => !string.IsNullOrWhiteSpace(i.MedicineName))
            .ToList() ?? new List<PrescriptionItemDto>();
        if (validItems.Count == 0)
            return BadRequest(new { message = "Adicione pelo menos um medicamento válido à receita." });

        if (request.Observations != null && request.Observations.Trim().Length > 1000)
            return BadRequest(new { message = "As observações da receita devem ter no máximo 1000 caracteres." });

        try
        {
            var clinicId = await ResolveClinicIdAsync(request.ClinicId);
            var responsiblePair = await DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ResolveForWriteAsync(
                request.PatientId,
                doctorId,
                null,
                Request,
                _appointmentRepository,
                _userRepository);
            var prescription = Prescription.Create(request.PatientId, doctorId, clinicId, request.Observations?.Trim(), responsiblePair);
            foreach (var item in validItems)
            {
                prescription.AddItem(
                    item.MedicineName.Trim(),
                    item.Dosage?.Trim() ?? string.Empty,
                    item.Instructions?.Trim() ?? string.Empty);
            }

            var created = await _prontuarioRepository.CreatePrescriptionAsync(prescription);
            return CreatedAtAction(nameof(GetPrescriptions), new { patientId = created.PatientId }, MapPrescription(created));
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Erro ao emitir receita para o paciente {PatientId}", request.PatientId);
            return StatusCode(500, new { message = "Erro interno ao emitir receita." });
        }
    }

    [HttpGet("receitas/{patientId}")]
    public async Task<IActionResult> GetPrescriptions(Guid patientId)
    {
        var items = await _prontuarioRepository.GetPrescriptionHistoryAsync(patientId);
        return Ok(items.Select(MapPrescription));
    }

    [HttpPost("atestados")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> CreateCertificate([FromBody] CreateCertificateRequest request)
    {
        var userIdStr = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userIdStr) || !Guid.TryParse(userIdStr, out var doctorId))
            return Unauthorized();

        if (request.PatientId == Guid.Empty)
            return BadRequest(new { message = "Paciente inválido." });
        if (string.IsNullOrWhiteSpace(request.Content))
            return BadRequest(new { message = "O conteúdo do atestado não pode ser vazio." });

        var cid = request.Cid?.Trim() ?? string.Empty;
        if (cid.Length > 10)
            return BadRequest(new { message = "O código CID deve ter no máximo 10 caracteres (ex.: K04.0)." });

        try
        {
            var clinicId = await ResolveClinicIdAsync(request.ClinicId);
            var responsiblePair = await DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ResolveForWriteAsync(
                request.PatientId,
                doctorId,
                null,
                Request,
                _appointmentRepository,
                _userRepository);
            var certificate = MedicalCertificate.Create(
                request.PatientId,
                doctorId,
                clinicId,
                request.Content.Trim(),
                request.DaysOfRest < 0 ? 0 : request.DaysOfRest,
                cid,
                responsiblePair);

            var created = await _prontuarioRepository.CreateCertificateAsync(certificate);
            return CreatedAtAction(nameof(GetCertificates), new { patientId = created.PatientId }, MapCertificate(created));
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Erro ao emitir atestado para o paciente {PatientId}", request.PatientId);
            return StatusCode(500, new { message = "Erro interno ao emitir atestado." });
        }
    }

    [HttpGet("atestados/{patientId}")]
    public async Task<IActionResult> GetCertificates(Guid patientId)
    {
        var items = await _prontuarioRepository.GetCertificateHistoryAsync(patientId);
        return Ok(items.Select(MapCertificate));
    }

    private static object MapPrescription(Prescription p) => new
    {
        id = p.Id,
        patientId = p.PatientId,
        clinicId = p.ClinicId,
        doctorId = p.DoctorId,
        doctorName = p.Doctor?.Name ?? "Profissional",
        responsiblePair = p.ResponsiblePair,
        observations = p.Observations,
        items = p.Items.Select(i => new
        {
            medicineName = i.MedicineName,
            dosage = i.Dosage,
            instructions = i.Instructions
        }),
        date = p.CreatedAt,
        createdAt = p.CreatedAt
    };

    private static object MapCertificate(MedicalCertificate c) => new
    {
        id = c.Id,
        patientId = c.PatientId,
        clinicId = c.ClinicId,
        doctorId = c.DoctorId,
        doctorName = c.Doctor?.Name ?? "Profissional",
        responsiblePair = c.ResponsiblePair,
        content = c.Content,
        daysOfRest = c.DaysOfRest,
        cid = c.CID,
        date = c.CreatedAt,
        createdAt = c.CreatedAt
    };
}

public record PrescriptionItemDto(string MedicineName, string? Dosage, string? Instructions);
public record CreatePrescriptionRequest(Guid PatientId, Guid? ClinicId, string? Observations, List<PrescriptionItemDto> Items);
public record CreateCertificateRequest(Guid PatientId, Guid? ClinicId, string Content, int DaysOfRest, string? Cid);
