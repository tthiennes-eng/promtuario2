using DentalClinic.Api.Hubs;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using System.Security.Claims;

namespace DentalClinic.Api.Controllers;

[Authorize]
[ApiController]
[Route("api/[controller]")]
public class AnexosController : ControllerBase
{
    private readonly IStorageService _storageService;
    private readonly IAnexoRepository _anexoRepository;
    private readonly IConfiguration _configuration;
    private readonly ILogger<AnexosController> _logger;
    private readonly IAppointmentRepository? _appointmentRepository;
    private readonly IUserRepository? _userRepository;
    private readonly IProntuarioRepository? _prontuarioRepository;
    private readonly ITreatmentPlanRepository? _treatmentPlanRepository;
    private readonly IHubContext<ClinicHub>? _hubContext;
    private readonly IWebHostEnvironment? _environment;
    private readonly IPatientRepository? _patientRepository;
    private readonly IAcademicRepository? _academicRepository;

    public AnexosController(
        IStorageService storageService,
        IAnexoRepository anexoRepository,
        IConfiguration configuration,
        ILogger<AnexosController> logger,
        IAppointmentRepository? appointmentRepository = null,
        IUserRepository? userRepository = null,
        IProntuarioRepository? prontuarioRepository = null,
        ITreatmentPlanRepository? treatmentPlanRepository = null,
        IHubContext<ClinicHub>? hubContext = null,
        IWebHostEnvironment? environment = null,
        IPatientRepository? patientRepository = null,
        IAcademicRepository? academicRepository = null)
    {
        _storageService = storageService;
        _anexoRepository = anexoRepository;
        _configuration = configuration;
        _logger = logger;
        _appointmentRepository = appointmentRepository;
        _userRepository = userRepository;
        _prontuarioRepository = prontuarioRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _hubContext = hubContext;
        _environment = environment;
        _patientRepository = patientRepository;
        _academicRepository = academicRepository;
    }

    private static readonly HashSet<string> AdministrativeAttachmentTypes = new(StringComparer.OrdinalIgnoreCase)
    {
        "TCLE",
        "Encaminhamento",
        "Documento Administrativo"
    };

    private static bool IsAdministrativeOnly(ClaimsPrincipal? user) =>
        PatientAccessGuard.IsAdministrativeRole(user) && !PatientAccessGuard.IsClinicalRole(user);

    private static bool IsDicomExtension(string? fileNameOrExt)
    {
        if (string.IsNullOrWhiteSpace(fileNameOrExt)) return false;
        var ext = fileNameOrExt.StartsWith('.') ? fileNameOrExt : Path.GetExtension(fileNameOrExt);
        return ext.Equals(".dcm", StringComparison.OrdinalIgnoreCase)
            || ext.Equals(".dicom", StringComparison.OrdinalIgnoreCase);
    }

    private static bool IsAllowedForAdministrativeRole(string? tipo, string? nome, string? url = null) =>
        !string.IsNullOrWhiteSpace(tipo)
        && AdministrativeAttachmentTypes.Contains(tipo.Trim())
        && !IsDicomExtension(nome)
        && !IsDicomExtension(url);

    private async Task<bool> IsPatientActiveForNonAdminAsync(Guid pacienteId)
    {
        if (_patientRepository == null || PatientAccessGuard.IsAdminOrCoordinator(User))
            return true;
        var patient = await _patientRepository.GetByIdAsync(pacienteId);
        return patient != null && patient.IsActive;
    }

    private static readonly HashSet<string> AllowedExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".jpg", ".jpeg", ".png", ".gif", ".webp", ".bmp", ".heic", ".tif", ".tiff",
        ".dcm", ".dicom",
        ".txt", ".md", ".csv", ".json", ".xml", ".log", ".rtf",
        ".pdf", ".doc", ".docx", ".xls", ".xlsx"
    };

    private static bool IsInlineSafeExtension(string ext) =>
        ext is ".jpg" or ".jpeg" or ".png" or ".gif" or ".webp" or ".bmp" or ".pdf";

    private static string ResolveContentType(string fileName)
    {
        return Path.GetExtension(fileName).ToLowerInvariant() switch
        {
            ".jpg" or ".jpeg" => "image/jpeg",
            ".png" => "image/png",
            ".gif" => "image/gif",
            ".webp" => "image/webp",
            ".bmp" => "image/bmp",
            ".heic" => "image/heic",
            ".tif" or ".tiff" => "image/tiff",
            ".dcm" or ".dicom" => "application/dicom",
            ".txt" or ".log" => "text/plain; charset=utf-8",
            ".md" => "text/markdown; charset=utf-8",
            ".csv" => "text/csv; charset=utf-8",
            ".json" => "application/json; charset=utf-8",
            // XML sempre como octet-stream + attachment para impedir XSS em navegador (HIGH-07)
            ".xml" => "application/octet-stream",
            ".rtf" => "application/rtf",
            ".pdf" => "application/pdf",
            ".doc" => "application/msword",
            ".docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            ".xls" => "application/vnd.ms-excel",
            ".xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            _ => "application/octet-stream",
        };
    }

    private static async Task<bool> ValidateMagicBytesAsync(Stream stream, string normalizedExt)
    {
        var header = new byte[132];
        var read = 0;
        while (read < header.Length)
        {
            var chunk = await stream.ReadAsync(header.AsMemory(read, header.Length - read));
            if (chunk == 0) break;
            read += chunk;
        }
        if (stream.CanSeek) stream.Position = 0;
        if (read == 0) return false;

        return normalizedExt switch
        {
            ".pdf" => read >= 5 && header[0] == 0x25 && header[1] == 0x50 && header[2] == 0x44 && header[3] == 0x46 && header[4] == 0x2D,
            ".png" => read >= 8 && header[0] == 0x89 && header[1] == 0x50 && header[2] == 0x4E && header[3] == 0x47
                                && header[4] == 0x0D && header[5] == 0x0A && header[6] == 0x1A && header[7] == 0x0A,
            ".jpg" or ".jpeg" => read >= 3 && header[0] == 0xFF && header[1] == 0xD8 && header[2] == 0xFF,
            ".gif" => read >= 6 && header[0] == 0x47 && header[1] == 0x49 && header[2] == 0x46 && header[3] == 0x38
                                && (header[4] == 0x37 || header[4] == 0x39) && header[5] == 0x61,
            ".bmp" => read >= 2 && header[0] == 0x42 && header[1] == 0x4D,
            ".tif" or ".tiff" => read >= 4 && ((header[0] == 0x49 && header[1] == 0x49 && header[2] == 0x2A && header[3] == 0x00)
                                               || (header[0] == 0x4D && header[1] == 0x4D && header[2] == 0x00 && header[3] == 0x2A)),
            ".webp" => read >= 12 && header[0] == 0x52 && header[1] == 0x49 && header[2] == 0x46 && header[3] == 0x46
                                  && header[8] == 0x57 && header[9] == 0x45 && header[10] == 0x42 && header[11] == 0x50,
            ".heic" => read >= 12 && header[4] == 0x66 && header[5] == 0x74 && header[6] == 0x79 && header[7] == 0x70,
            ".dcm" or ".dicom" => read >= 132 && header[128] == 0x44 && header[129] == 0x49 && header[130] == 0x43 && header[131] == 0x4D,
            ".docx" or ".xlsx" => read >= 4 && header[0] == 0x50 && header[1] == 0x4B && header[2] == 0x03 && header[3] == 0x04,
            ".doc" or ".xls" => read >= 8 && header[0] == 0xD0 && header[1] == 0xCF && header[2] == 0x11 && header[3] == 0xE0,
            _ => true
        };
    }

    private const long MaxFileSizeBytes = 20L * 1024 * 1024; // 20 MB
    private const long MaxMultipartRequestBytes = 22L * 1024 * 1024; // 20 MB + overhead multipart (LOW-01)

    private async Task NotifyProntuarioUpdatedAsync(Guid pacienteId)
    {
        if (_hubContext == null) return;
        try
        {
            await ClinicHub.SendToGroupsAsync(
                _hubContext,
                ClinicHub.ProntuarioGroupsForPatient(pacienteId),
                "ProntuarioUpdated",
                new { patientId = pacienteId, sheetType = "exam" });
        }
        catch (Exception ex)
        {
            _logger.LogWarning(ex, "Falha ao notificar SignalR sobre anexo do paciente {PacienteId}.", pacienteId);
        }
    }

    [HttpPost("upload/{pacienteId}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student,Receptionist,Secretary")]
    [RequestSizeLimit(MaxMultipartRequestBytes)]
    [RequestFormLimits(MultipartBodyLengthLimit = MaxMultipartRequestBytes)]
    public async Task<IActionResult> Upload(Guid pacienteId, IFormFile file, [FromQuery] string? tipo)
    {
        if (pacienteId == Guid.Empty)
            return BadRequest("Paciente inválido.");

        if (file == null || file.Length == 0)
            return BadRequest("Arquivo inválido ou vazio.");

        if (file.Length > MaxFileSizeBytes)
            return BadRequest("Arquivo muito grande. O tamanho máximo permitido por anexo é 20 MB.");

        var extension = Path.GetExtension(file.FileName);
        if (string.IsNullOrWhiteSpace(extension) || !AllowedExtensions.Contains(extension))
        {
            return BadRequest("Formato de arquivo não suportado. Envie imagens (JPG, PNG, WEBP, BMP, GIF, HEIC, TIF, TIFF, DCM/DICOM) ou documentos (TXT, MD, CSV, JSON, XML, LOG, RTF, PDF, DOC, DOCX, XLS, XLSX).");
        }

        var userId = User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (string.IsNullOrEmpty(userId) || !Guid.TryParse(userId, out var parsedUserId))
            return Unauthorized();

        var normalizedExt = extension.ToLowerInvariant();
        var resolvedTipo = string.IsNullOrWhiteSpace(tipo)
            ? (normalizedExt is ".txt" or ".md" or ".csv" or ".json" or ".xml" or ".log" or ".rtf" or ".pdf" or ".doc" or ".docx" or ".xls" or ".xlsx"
                ? "Documento"
                : "Foto")
            : tipo.Trim();
        if (resolvedTipo.Length > 50)
            resolvedTipo = resolvedTipo[..50];

        if (!PatientAccessGuard.IsSupervisorOrAdmin(User))
        {
            var isClinicalStudentAllowed = User.IsInRole("Student") &&
                await PatientAccessGuard.CanAccessPatientClinicallyAsync(
                    User, pacienteId, _appointmentRepository, _prontuarioRepository, _treatmentPlanRepository, _patientRepository, _academicRepository);

            if (!isClinicalStudentAllowed)
            {
                var isAdminUploadAllowed = PatientAccessGuard.IsAdministrativeRole(User)
                    && AdministrativeAttachmentTypes.Contains(resolvedTipo)
                    && !IsDicomExtension(normalizedExt);
                if (!isAdminUploadAllowed)
                {
                    return Forbid();
                }
            }
        }

        if (_patientRepository != null)
        {
            var patient = await _patientRepository.GetByIdAsync(pacienteId);
            if (patient == null || !patient.IsActive)
                return NotFound(new { message = "Paciente não encontrado ou inativo." });
        }

        var safeNome = Path.GetFileName(file.FileName);
        if (safeNome.Length > 255)
        {
            var maxBase = Math.Max(1, 255 - normalizedExt.Length);
            var baseName = Path.GetFileNameWithoutExtension(safeNome);
            safeNome = baseName[..Math.Min(baseName.Length, maxBase)] + normalizedExt;
        }

        string? uploadedUrl = null;
        try
        {
            _logger.LogInformation("Iniciando upload de {Tipo} ({FileName}) para o paciente {PacienteId}", resolvedTipo, safeNome, pacienteId);

            await using var stream = file.OpenReadStream();
            if (!await ValidateMagicBytesAsync(stream, normalizedExt))
            {
                return BadRequest(new { message = "O conteúdo do arquivo não corresponde à extensão declarada." });
            }

            uploadedUrl = await _storageService.UploadFileAsync(stream, safeNome, file.ContentType);

            var responsiblePair = await ResponsiblePairResolver.ResolveForWriteAsync(
                pacienteId,
                parsedUserId,
                null,
                Request,
                _appointmentRepository,
                _userRepository,
                _academicRepository);

            var anexo = Anexo.Create(
                pacienteId,
                safeNome,
                resolvedTipo,
                uploadedUrl,
                file.Length,
                parsedUserId,
                responsiblePair
            );

            await _anexoRepository.AddAsync(anexo);
            await NotifyProntuarioUpdatedAsync(anexo.PacienteId);

            return CreatedAtAction(nameof(GetByPaciente), new { pacienteId = anexo.PacienteId }, anexo);
        }
        catch (InvalidOperationException ex)
        {
            if (!string.IsNullOrWhiteSpace(uploadedUrl))
            {
                try { await _storageService.DeleteFileAsync(uploadedUrl); } catch { }
            }
            return BadRequest(new { message = ex.Message });
        }
        catch (Exception ex)
        {
            if (!string.IsNullOrWhiteSpace(uploadedUrl))
            {
                try { await _storageService.DeleteFileAsync(uploadedUrl); } catch { }
            }
            _logger.LogError(ex, "Falha crítica no processamento de anexo.");
            return StatusCode(500, "Erro interno ao processar o arquivo clínico.");
        }
    }

    [HttpGet("paciente/{pacienteId}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student,Receptionist,Secretary")]
    public async Task<IActionResult> GetByPaciente(Guid pacienteId)
    {
        var filterAdminOnly = IsAdministrativeOnly(User);
        if (filterAdminOnly)
        {
            if (!await IsPatientActiveForNonAdminAsync(pacienteId))
                return Forbid();
        }
        else
        {
            var canAccess = await PatientAccessGuard.CanAccessPatientClinicallyAsync(
                User, pacienteId, _appointmentRepository, _prontuarioRepository, _treatmentPlanRepository, _patientRepository, _academicRepository);
            if (!canAccess)
            {
                if (PatientAccessGuard.IsAdministrativeRole(User) && await IsPatientActiveForNonAdminAsync(pacienteId))
                {
                    filterAdminOnly = true;
                }
                else
                {
                    return Forbid();
                }
            }
        }

        var anexos = await _anexoRepository.GetByPacienteIdAsync(pacienteId);
        if (filterAdminOnly)
        {
            anexos = anexos
                .Where(a => IsAllowedForAdministrativeRole(a.Tipo, a.Nome, a.Url))
                .ToList();
        }
        return Ok(anexos);
    }

    /// <summary>
    /// Retorna o arquivo físico de um anexo clínico mediante autenticação JWT, RBAC e cabeçalhos anti-XSS (CRIT-05, HIGH-07).
    /// </summary>
    [HttpGet("{id}/file")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student,Receptionist,Secretary")]
    public async Task<IActionResult> GetFile(Guid id)
    {
        var anexo = await _anexoRepository.GetByIdAsync(id);
        if (anexo == null) return NotFound();

        if (IsAdministrativeOnly(User))
        {
            if (!await IsPatientActiveForNonAdminAsync(anexo.PacienteId))
                return Forbid();

            if (!IsAllowedForAdministrativeRole(anexo.Tipo, anexo.Nome, anexo.Url))
                return Forbid();
        }
        else
        {
            var canAccess = await PatientAccessGuard.CanAccessPatientClinicallyAsync(
                User, anexo.PacienteId, _appointmentRepository, _prontuarioRepository, _treatmentPlanRepository, _patientRepository, _academicRepository);
            if (!canAccess)
            {
                if (!PatientAccessGuard.IsAdministrativeRole(User) ||
                    !await IsPatientActiveForNonAdminAsync(anexo.PacienteId) ||
                    !IsAllowedForAdministrativeRole(anexo.Tipo, anexo.Nome, anexo.Url))
                {
                    return Forbid();
                }
            }
        }

        // Cabeçalhos obrigatórios anti-XSS / anti-MIME-sniffing (HIGH-07)
        Response.Headers["X-Content-Type-Options"] = "nosniff";
        Response.Headers["Content-Security-Policy"] = "default-src 'none'; sandbox";
        Response.Headers["Cache-Control"] = "no-store, private";

        var ext = Path.GetExtension(anexo.Nome).ToLowerInvariant();
        var contentType = ResolveContentType(anexo.Nome);

        if (anexo.Url.StartsWith("s3://", StringComparison.OrdinalIgnoreCase) ||
            _storageService is not DentalClinic.Infrastructure.Storage.LocalStorageService)
        {
            var remoteStream = await _storageService.OpenReadAsync(anexo.Url, HttpContext?.RequestAborted ?? CancellationToken.None);
            if (remoteStream == null)
            {
                return NotFound("Arquivo físico não encontrado no storage externo.");
            }
            if (!IsInlineSafeExtension(ext))
            {
                return File(remoteStream, contentType, fileDownloadName: Path.GetFileName(anexo.Nome), enableRangeProcessing: remoteStream.CanSeek);
            }
            return File(remoteStream, contentType, enableRangeProcessing: remoteStream.CanSeek);
        }

        var safeFileName = Path.GetFileName(anexo.Url);
        if (string.IsNullOrWhiteSpace(safeFileName)) return NotFound();

        var baseDir = _environment?.ContentRootPath ?? Directory.GetCurrentDirectory();
        var configuredUploadsDir = _configuration["Storage:LocalPath"];
        var uploadsDir = string.IsNullOrWhiteSpace(configuredUploadsDir)
            ? Path.Combine(baseDir, "wwwroot", "uploads")
            : configuredUploadsDir.Trim();
        var fullPath = Path.GetFullPath(Path.Combine(uploadsDir, safeFileName));
        var normalizedRoot = Path.GetFullPath(uploadsDir)
            .TrimEnd(Path.DirectorySeparatorChar, Path.AltDirectorySeparatorChar)
            + Path.DirectorySeparatorChar;

        if (!fullPath.StartsWith(normalizedRoot, StringComparison.OrdinalIgnoreCase) || !System.IO.File.Exists(fullPath))
        {
            return NotFound("Arquivo físico não encontrado.");
        }

        if (!IsInlineSafeExtension(ext))
        {
            return PhysicalFile(fullPath, contentType, fileDownloadName: Path.GetFileName(anexo.Nome), enableRangeProcessing: true);
        }

        return PhysicalFile(fullPath, contentType, enableRangeProcessing: true);
    }

    [HttpDelete("{id}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> Delete(Guid id)
    {
        var anexo = await _anexoRepository.GetByIdAsync(id);
        if (anexo == null) return NotFound();

        if (!PatientAccessGuard.IsSupervisorOrAdmin(User))
        {
            var canAccess = await PatientAccessGuard.CanAccessPatientClinicallyAsync(
                User, anexo.PacienteId, _appointmentRepository, _prontuarioRepository, _treatmentPlanRepository, _patientRepository, _academicRepository);
            if (!canAccess)
                return Forbid();
        }

        if (_patientRepository != null)
        {
            var patient = await _patientRepository.GetByIdAsync(anexo.PacienteId);
            if (patient == null || !patient.IsActive)
                return BadRequest(new { message = "Não é possível excluir anexos de paciente inativo ou anonimizado." });
        }

        try
        {
            var pacienteId = anexo.PacienteId;
            await _anexoRepository.DeleteAsync(id);
            try
            {
                await _storageService.DeleteFileAsync(anexo.Url);
            }
            catch (Exception fileEx)
            {
                _logger.LogWarning(fileEx, "Registro de anexo {AnexoId} removido, mas falhou a remoção do arquivo físico {Url}.", id, anexo.Url);
            }
            await NotifyProntuarioUpdatedAsync(pacienteId);
            return NoContent();
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Erro ao excluir registro do anexo {AnexoId}.", id);
            return StatusCode(500, "Erro ao remover anexo.");
        }
    }
}
