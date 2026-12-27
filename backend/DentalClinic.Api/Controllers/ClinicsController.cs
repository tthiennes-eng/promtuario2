using System.Text.Json;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para gestão das clínicas e especialidades da universidade.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class ClinicsController : ControllerBase
{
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

    private readonly IClinicRepository _repository;

    public ClinicsController(IClinicRepository repository)
    {
        _repository = repository;
    }

    /// <summary>
    /// Lista clínicas (por padrão retorna todas para permitir reativação na gestão; passe onlyActive=true para filtrar).
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> GetAll([FromQuery] bool onlyActive = false)
    {
        var clinics = await _repository.GetAllAsync(includeInactive: !onlyActive);
        var result = clinics.Select(MapClinic);
        return Ok(result);
    }

    private static object? DeserializeMetadata(string? json)
    {
        if (string.IsNullOrWhiteSpace(json)) return null;
        try
        {
            using var doc = JsonDocument.Parse(json);
            return doc.RootElement.Clone();
        }
        catch
        {
            return null;
        }
    }

    private static string? SerializeMetadata(JsonElement? metadata, string? metadataJson, out bool provided)
    {
        if (metadata.HasValue && metadata.Value.ValueKind != JsonValueKind.Undefined)
        {
            provided = true;
            return metadata.Value.ValueKind == JsonValueKind.Null ? null : metadata.Value.GetRawText();
        }
        if (metadataJson != null)
        {
            provided = true;
            return string.IsNullOrWhiteSpace(metadataJson) ? null : metadataJson.Trim();
        }
        provided = false;
        return null;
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

    private static ClinicResponse MapClinic(Clinic clinic) => new(
        clinic.Id,
        clinic.Name ?? string.Empty,
        clinic.Description ?? string.Empty,
        !string.IsNullOrWhiteSpace(clinic.Location) ? clinic.Location : (clinic.Address?.City == "." ? "" : clinic.Address?.City),
        clinic.MaxCapacity > 0 ? clinic.MaxCapacity : 1,
        clinic.IsActive,
        ParseHour(clinic.OpeningTime, 8),
        ParseHour(clinic.ClosingTime, 18),
        clinic.SlotDurationMinutes > 0 ? clinic.SlotDurationMinutes : 60,
        clinic.Specialty.ToString(),
        clinic.OpeningTime,
        clinic.ClosingTime,
        DeserializeMetadata(clinic.MetadataJson));

    private static string NormalizeClinicName(string? name)
    {
        if (string.IsNullOrWhiteSpace(name)) return string.Empty;
        var decomposed = name.Trim().Normalize(System.Text.NormalizationForm.FormD);
        var sb = new System.Text.StringBuilder(decomposed.Length);
        foreach (var ch in decomposed)
        {
            if (System.Globalization.CharUnicodeInfo.GetUnicodeCategory(ch) != System.Globalization.UnicodeCategory.NonSpacingMark)
            {
                sb.Append(char.ToLowerInvariant(ch));
            }
        }
        return System.Text.RegularExpressions.Regex.Replace(sb.ToString(), @"\s+", " ");
    }

    private static string? ValidateRequest(CreateClinicRequest request, out int startHour, out int endHour, out int slotDuration)
    {
        startHour = request.StartHour;
        endHour = request.EndHour;
        slotDuration = request.SlotDurationMinutes > 0 ? request.SlotDurationMinutes : 60;

        var trimmedName = request.Name?.Trim() ?? string.Empty;
        if (trimmedName.Length < 3 || trimmedName.Length > 100)
            return "Nome da clínica deve ter entre 3 e 100 caracteres.";

        if (!string.IsNullOrWhiteSpace(request.Location) && request.Location.Trim().Length > 255)
            return "Localização da clínica deve ter no máximo 255 caracteres.";

        if (!string.IsNullOrWhiteSpace(request.Description) && request.Description.Trim().Length > 1000)
            return "Descrição da clínica deve ter no máximo 1000 caracteres.";

        if (request.Capacity <= 0)
            return "A capacidade de cadeiras da clínica deve ser maior que zero.";

        if (startHour < 0 || startHour > 23 || endHour < 0 || endHour > 23)
            return "Horários de abertura e fechamento devem estar entre 0 e 23.";

        if (!string.IsNullOrWhiteSpace(request.OpeningTime) &&
            !string.IsNullOrWhiteSpace(request.ClosingTime) &&
            TimeSpan.TryParse(request.OpeningTime.Trim(), out var parsedOpen) &&
            TimeSpan.TryParse(request.ClosingTime.Trim(), out var parsedClose))
        {
            if (parsedClose <= parsedOpen)
                return "O horário de fechamento deve ser posterior ao horário de abertura.";
        }
        else if (endHour <= startHour)
        {
            return "O horário de fechamento deve ser posterior ao horário de abertura.";
        }

        if (!string.IsNullOrWhiteSpace(request.MetadataJson))
        {
            try
            {
                using var _ = JsonDocument.Parse(request.MetadataJson.Trim());
            }
            catch (JsonException)
            {
                return "MetadataJson inválido: informe um JSON bem-formado.";
            }
        }

        return null;
    }

    private static readonly SemaphoreSlim ClinicMutationLock = new(1, 1);

    private static bool IsUniqueViolation(Microsoft.EntityFrameworkCore.DbUpdateException ex)
    {
        Exception? cur = ex;
        while (cur != null)
        {
            if (cur is Npgsql.PostgresException pg && pg.SqlState == "23505")
                return true;
            if (cur.Message.Contains("23505", StringComparison.OrdinalIgnoreCase) ||
                cur.Message.Contains("duplicate key", StringComparison.OrdinalIgnoreCase))
                return true;
            cur = cur.InnerException;
        }
        return false;
    }

    /// <summary>
    /// Cadastra uma nova clínica/departamento.
    /// </summary>
    [HttpPost]
    [Authorize(Roles = "Admin")]
    public async Task<IActionResult> Create([FromBody] CreateClinicRequest request)
    {
        var validationError = ValidateRequest(request, out var startHour, out var endHour, out var slotDuration);
        if (validationError != null) return BadRequest(new { message = validationError });

        var metadataJson = SerializeMetadata(request.Metadata, request.MetadataJson, out var hasMetadata);
        var specialty = ParseSpecialty(request.Specialty);

        await ClinicMutationLock.WaitAsync();
        try
        {
            var allClinics = (await _repository.GetAllAsync(includeInactive: true)).ToList();
            var normalizedName = NormalizeClinicName(request.Name);

            if (Guid.TryParse(request.Id, out var existingId) && existingId != Guid.Empty)
            {
                var existing = await _repository.GetByIdAsync(existingId);
                if (existing != null)
                {
                    if (allClinics.Any(c => c.Id != existingId && NormalizeClinicName(c.Name) == normalizedName))
                        return Conflict(new { message = "Já existe outra clínica cadastrada com este nome." });

                    existing.UpdateBasic(
                        request.Name,
                        request.Description,
                        request.Capacity > 0 ? request.Capacity : 1,
                        startHour,
                        endHour,
                        request.IsActive,
                        request.Location,
                        slotDuration,
                        metadataJson,
                        hasMetadata,
                        specialty,
                        request.OpeningTime,
                        request.ClosingTime);
                    await _repository.UpdateAsync(existing);
                    return Ok(MapClinic(existing));
                }
            }

            if (allClinics.Any(c => NormalizeClinicName(c.Name) == normalizedName))
                return Conflict(new { message = "Já existe uma clínica cadastrada com este nome." });

            var clinic = Clinic.CreateBasic(
                request.Name,
                request.Description ?? string.Empty,
                request.Capacity > 0 ? request.Capacity : 1,
                startHour,
                endHour,
                request.Location,
                slotDuration,
                metadataJson,
                specialty,
                request.OpeningTime,
                request.ClosingTime);

            if (!request.IsActive)
                clinic.Deactivate();

            if (Guid.TryParse(request.Id, out var parsedId) && parsedId != Guid.Empty)
                clinic.Id = parsedId;

            await _repository.AddAsync(clinic);
            return StatusCode(201, MapClinic(clinic));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (Microsoft.EntityFrameworkCore.DbUpdateException ex) when (IsUniqueViolation(ex))
        {
            return Conflict(new { message = "Já existe uma clínica cadastrada com este nome." });
        }
        finally
        {
            ClinicMutationLock.Release();
        }
    }

    /// <summary>
    /// Atualiza os dados de uma clínica (também resolve IDs determinísticos legados - HIGH-30).
    /// </summary>
    [HttpPut("{id}")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> Update(Guid id, [FromBody] CreateClinicRequest request)
    {
        var validationError = ValidateRequest(request, out var startHour, out var endHour, out var slotDuration);
        if (validationError != null) return BadRequest(new { message = validationError });

        var metadataJson = SerializeMetadata(request.Metadata, request.MetadataJson, out var hasMetadata);
        var specialty = ParseSpecialty(request.Specialty);

        await ClinicMutationLock.WaitAsync();
        try
        {
            var allClinics = (await _repository.GetAllAsync(includeInactive: true)).ToList();
            var clinic = await _repository.GetByIdAsync(id);
            if (clinic == null && LegacyDeterministicClinicNames.TryGetValue(id, out var legacyName))
            {
                var legacyTarget = NormalizeClinicName(legacyName);
                var matched = allClinics.FirstOrDefault(c => NormalizeClinicName(c.Name) == legacyTarget);
                if (matched != null)
                {
                    clinic = await _repository.GetByIdAsync(matched.Id);
                }
            }
            if (clinic == null) return NotFound();

            var normalizedName = NormalizeClinicName(request.Name);
            if (allClinics.Any(c => c.Id != clinic.Id && NormalizeClinicName(c.Name) == normalizedName))
                return Conflict(new { message = "Já existe outra clínica cadastrada com este nome." });

            clinic.UpdateBasic(
                request.Name,
                request.Description,
                request.Capacity > 0 ? request.Capacity : 1,
                startHour,
                endHour,
                request.IsActive,
                request.Location,
                slotDuration,
                metadataJson,
                hasMetadata,
                specialty,
                request.OpeningTime,
                request.ClosingTime);

            await _repository.UpdateAsync(clinic);
            return NoContent();
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (Microsoft.EntityFrameworkCore.DbUpdateException ex) when (IsUniqueViolation(ex))
        {
            return Conflict(new { message = "Já existe outra clínica cadastrada com este nome." });
        }
        finally
        {
            ClinicMutationLock.Release();
        }
    }

    private static int ParseHour(string? time, int fallback)
    {
        if (TimeSpan.TryParse(time, out var parsed)) return parsed.Hours;
        return fallback;
    }
}

public record CreateClinicRequest(
    string? Id,
    string Name,
    string? Description,
    string? Location,
    int Capacity = 1,
    bool IsActive = true,
    int StartHour = 8,
    int EndHour = 18,
    int SlotDurationMinutes = 60,
    JsonElement? Metadata = null,
    string? MetadataJson = null,
    string? Specialty = null,
    string? OpeningTime = null,
    string? ClosingTime = null);

public record ClinicResponse(
    Guid Id,
    string Name,
    string Description,
    string? Location,
    int Capacity,
    bool IsActive,
    int StartHour,
    int EndHour,
    int SlotDurationMinutes,
    string? Specialty = null,
    string? OpeningTime = null,
    string? ClosingTime = null,
    object? Metadata = null);
