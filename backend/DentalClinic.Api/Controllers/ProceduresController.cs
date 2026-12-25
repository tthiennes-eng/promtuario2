using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para gestão do catálogo de procedimentos da clínica escola.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class ProceduresController : ControllerBase
{
    private readonly IProcedureRepository _repository;
    private readonly IClinicRepository _clinicRepository;

    public ProceduresController(IProcedureRepository repository, IClinicRepository clinicRepository)
    {
        _repository = repository;
        _clinicRepository = clinicRepository;
    }

    private static object MapProcedure(Procedure p) => new
    {
        id = p.Id,
        name = p.Name,
        code = p.Code,
        description = string.IsNullOrWhiteSpace(p.Code) ? null : p.Code,
        baseValue = p.BaseValue,
        basePrice = p.BaseValue,
        specialty = p.Specialty?.ToString(),
        category = p.Specialty?.ToString() ?? "Geral",
        estimatedTimeMinutes = p.EstimatedTimeMinutes
    };

    /// <summary>
    /// Lista todos os procedimentos disponíveis.
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> GetAll()
    {
        var procedures = await _repository.GetAllAsync();
        return Ok(procedures.Select(MapProcedure));
    }

    /// <summary>
    /// Obtém um procedimento específico pelo ID.
    /// </summary>
    [HttpGet("{id}")]
    public async Task<IActionResult> GetById(Guid id)
    {
        var procedure = await _repository.GetByIdAsync(id);
        if (procedure == null) return NotFound();
        return Ok(MapProcedure(procedure));
    }

    /// <summary>
    /// Lista procedimentos filtrados por especialidade.
    /// </summary>
    [HttpGet("specialty/{specialty}")]
    public async Task<IActionResult> GetBySpecialty(Specialty specialty)
    {
        var procedures = await _repository.GetBySpecialtyAsync(specialty);
        return Ok(procedures.Select(MapProcedure));
    }

    /// <summary>
    /// Lista procedimentos disponíveis para uma clínica.
    /// </summary>
    [HttpGet("clinic/{clinicId}")]
    public async Task<IActionResult> GetByClinic(Guid clinicId)
    {
        var clinic = await _clinicRepository.GetByIdAsync(clinicId);
        if (clinic == null || !clinic.IsActive)
            return NotFound(new { message = "Clínica não encontrada ou inativa." });

        if (clinic.Specialty != Specialty.IntegratedClinic && Enum.IsDefined(typeof(Specialty), clinic.Specialty))
        {
            var bySpecialty = (await _repository.GetBySpecialtyAsync(clinic.Specialty)).ToList();
            return Ok(bySpecialty.Select(MapProcedure));
        }

        var procedures = await _repository.GetAllAsync();
        return Ok(procedures.Select(MapProcedure));
    }

    private static Specialty? ParseSpecialty(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return null;
        if (Enum.TryParse<Specialty>(raw.Trim(), true, out var parsed) && Enum.IsDefined(typeof(Specialty), parsed))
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
            "clinica integrada" or "clínica integrada" => Specialty.IntegratedClinic,
            _ => null
        };
    }

    /// <summary>
    /// Cadastra um novo procedimento no catálogo.
    /// </summary>
    [HttpPost]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> Create([FromBody] CreateProcedureRequest request)
    {
        var trimmedName = request.Name?.Trim() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(trimmedName))
            return BadRequest(new { message = "Nome do procedimento é obrigatório." });
        if (trimmedName.Length > 200)
            return BadRequest(new { message = "Nome do procedimento deve ter no máximo 200 caracteres." });

        var trimmedCode = (request.Code ?? request.Description ?? string.Empty).Trim();
        if (trimmedCode.Length > 50)
            return BadRequest(new { message = "Código do procedimento deve ter no máximo 50 caracteres." });

        var baseValue = request.BaseValue ?? request.BasePrice ?? 0m;
        if (baseValue < 0m || baseValue > 1_000_000m)
            return BadRequest(new { message = "O valor base do procedimento deve estar entre 0 e 1.000.000." });

        if (request.EstimatedTimeMinutes < 5 || request.EstimatedTimeMinutes > 480)
            return BadRequest(new { message = "A duração estimada deve estar entre 5 e 480 minutos." });

        var specialty = ParseSpecialty(request.Specialty)
                        ?? ParseSpecialty(request.Category)
                        ?? Specialty.IntegratedClinic;

        var procedure = Procedure.Create(
            trimmedName,
            trimmedCode,
            baseValue,
            specialty,
            request.EstimatedTimeMinutes);

        await _repository.AddAsync(procedure);
        return CreatedAtAction(nameof(GetById), new { id = procedure.Id }, MapProcedure(procedure));
    }
}

public record CreateProcedureRequest(
    string Name,
    string? Code = null,
    string? Description = null,
    decimal? BaseValue = null,
    decimal? BasePrice = null,
    string? Specialty = null,
    string? Category = null,
    int EstimatedTimeMinutes = 60);
