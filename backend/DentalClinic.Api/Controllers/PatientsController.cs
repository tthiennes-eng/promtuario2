using DentalClinic.Api.Hubs;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;
using System.Security.Claims;
using System.Text.Json;

namespace DentalClinic.Api.Controllers;

[Authorize]
[ApiController]
[Route("api/[controller]")]
public class PatientsController : ControllerBase
{
    private readonly IPatientRepository _patientRepository;
    private readonly IPatientChangeLogRepository _patientChangeLogRepository;
    private readonly ILogger<PatientsController> _logger;
    private readonly IHubContext<ClinicHub> _hubContext;
    private readonly IAppointmentRepository? _appointmentRepository;
    private readonly IProntuarioRepository? _prontuarioRepository;
    private readonly ITreatmentPlanRepository? _treatmentPlanRepository;
    private readonly IAcademicRepository? _academicRepository;
    private readonly IAppointmentBookingLockProvider _bookingLockProvider;

    public PatientsController(
        IPatientRepository patientRepository,
        IPatientChangeLogRepository patientChangeLogRepository,
        ILogger<PatientsController> logger,
        IHubContext<ClinicHub> hubContext,
        IAppointmentRepository? appointmentRepository = null,
        IProntuarioRepository? prontuarioRepository = null,
        ITreatmentPlanRepository? treatmentPlanRepository = null,
        IAcademicRepository? academicRepository = null,
        IAppointmentBookingLockProvider? bookingLockProvider = null)
    {
        _patientRepository = patientRepository;
        _patientChangeLogRepository = patientChangeLogRepository;
        _logger = logger;
        _hubContext = hubContext;
        _appointmentRepository = appointmentRepository;
        _prontuarioRepository = prontuarioRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _academicRepository = academicRepository;
        _bookingLockProvider = bookingLockProvider ?? AppointmentBookingLocks.DefaultProvider;
    }

    private bool IsStudentOnly() =>
        User?.Identity?.IsAuthenticated == true &&
        User.IsInRole("Student") &&
        !PatientAccessGuard.IsSupervisorOrAdmin(User) &&
        !PatientAccessGuard.IsAdministrativeRole(User);

    private static bool IsAnonymizedPatient(Patient p) =>
        !p.IsActive &&
        (string.Equals(p.FullName, "PACIENTE ANONIMIZADO (LGPD)", StringComparison.OrdinalIgnoreCase) ||
         (!string.IsNullOrEmpty(p.CPF) && p.CPF.StartsWith("A", StringComparison.OrdinalIgnoreCase) && p.CPF.Length == 14 && p.ProntuarioCode == null));

    private static Patient ProjectForUnlinkedStudent(Patient p) => new()
    {
        Id = p.Id,
        FullName = p.FullName,
        SocialName = p.SocialName,
        CPF = string.Empty,
        SusNumber = null,
        ProntuarioCode = p.ProntuarioCode,
        RegistrationOrder = p.RegistrationOrder,
        Email = null,
        Phone = null,
        BirthDate = new DateTime(1900, 1, 1, 0, 0, 0, DateTimeKind.Utc),
        Gender = null,
        Address = null,
        LgpdConsent = p.LgpdConsent,
        IsActive = p.IsActive,
        CreatedAt = p.CreatedAt,
        LastModifiedAt = p.LastModifiedAt
    };

    private async Task<bool> IsLinkedToCurrentStudentAsync(Guid patientId) =>
        await PatientAccessGuard.CanAccessPatientClinicallyAsync(
            User,
            patientId,
            _appointmentRepository,
            _prontuarioRepository,
            _treatmentPlanRepository,
            _patientRepository,
            _academicRepository);

    private async Task<List<Patient>> SanitizeForCallerAsync(
        IEnumerable<Patient> patients,
        string? searchTerm = null,
        HashSet<Guid>? preloadedLinkedIds = null)
    {
        var list = patients.ToList();
        if (!IsStudentOnly() || list.Count == 0) return list;

        var linkedIds = preloadedLinkedIds ?? await PatientAccessGuard.GetLinkedPatientIdsForStudentAsync(
            User, _appointmentRepository, _prontuarioRepository, _treatmentPlanRepository, _academicRepository);

        var trimmedSearch = searchTerm?.Trim().ToLowerInvariant() ?? string.Empty;
        var hasSearch = trimmedSearch.Length > 0;
        var alnumSearch = hasSearch
            ? new string(trimmedSearch.Where(char.IsLetterOrDigit).ToArray())
            : string.Empty;

        var result = new List<Patient>(list.Count);
        foreach (var p in list)
        {
            if (p.IsActive && linkedIds.Contains(p.Id))
            {
                result.Add(p);
            }
            else
            {
                // Impede oráculo de enumeração por CPF em pacientes não vinculados ao aluno,
                // mantendo busca por nome, nome social e código de prontuário (com ou sem hífen)
                if (hasSearch)
                {
                    var matchesPublicFields =
                        p.FullName.ToLowerInvariant().Contains(trimmedSearch) ||
                        (p.SocialName != null && p.SocialName.ToLowerInvariant().Contains(trimmedSearch)) ||
                        (p.ProntuarioCode != null && p.ProntuarioCode.ToLowerInvariant().Contains(trimmedSearch)) ||
                        (alnumSearch.Length > 0 && p.ProntuarioCode != null &&
                         p.ProntuarioCode.Replace("-", "").ToLowerInvariant().Contains(alnumSearch));
                    if (!matchesPublicFields)
                        continue;
                }
                result.Add(ProjectForUnlinkedStudent(p));
            }
        }
        return result;
    }

    [HttpGet]
    public async Task<IActionResult> Get(
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 10,
        [FromQuery(Name = "search")] string? searchTerm = null) // Sincronizado com Flutter
    {
        var safePage = Math.Max(1, page);
        var safePageSize = Math.Clamp(pageSize, 1, 500);

        HashSet<Guid>? cpfAllowedIds = null;
        if (IsStudentOnly() && !string.IsNullOrWhiteSpace(searchTerm))
        {
            cpfAllowedIds = await DentalClinic.Api.Infrastructure.PatientAccessGuard.GetLinkedPatientIdsForStudentAsync(
                User, _appointmentRepository, _prontuarioRepository, _treatmentPlanRepository, _academicRepository);
        }

        var patients = (await _patientRepository.GetAllWithCpfScopeAsync(safePage, safePageSize, searchTerm, cpfAllowedIds)).ToList();
        var total = await _patientRepository.CountWithCpfScopeAsync(searchTerm, cpfAllowedIds);
        var items = await SanitizeForCallerAsync(patients, searchTerm, cpfAllowedIds);
        if (IsStudentOnly() && !string.IsNullOrWhiteSpace(searchTerm) && cpfAllowedIds == null)
        {
            var removedOnPage = patients.Count - items.Count;
            if (removedOnPage > 0)
            {
                total = Math.Max(items.Count, total - removedOnPage);
            }
        }

        return Ok(new
        {
            Items = items,
            Total = total,
            Page = safePage,
            PageSize = safePageSize
        });
    }

    [HttpGet("{id}")]
    public async Task<IActionResult> GetById(Guid id)
    {
        var patient = await _patientRepository.GetByIdAsync(id);
        if (patient == null) return NotFound();

        if (IsStudentOnly() && !await IsLinkedToCurrentStudentAsync(patient.Id))
        {
            return Ok(ProjectForUnlinkedStudent(patient));
        }

        return Ok(patient);
    }

    private static DateTime NormalizeUtc(DateTime value) =>
        value.Kind == DateTimeKind.Utc
            ? value
            : value.Kind == DateTimeKind.Local
                ? value.ToUniversalTime()
                : DateTime.SpecifyKind(value, DateTimeKind.Utc);

    private static string? ValidatePatient(Patient patient)
    {
        if (string.IsNullOrWhiteSpace(patient.FullName) || patient.FullName.Trim().Length < 2)
            return "Nome completo deve ter pelo menos 2 caracteres.";

        var cpfDigits = new string((patient.CPF ?? string.Empty).Where(char.IsDigit).ToArray());
        if (!DentalClinic.Core.Domain.ValueObjects.CPF.IsValid(cpfDigits))
            return "CPF inválido. Verifique os 11 dígitos e os dígitos verificadores.";

        if (string.IsNullOrWhiteSpace(patient.SusNumber))
        {
            patient.SusNumber = null;
        }
        else
        {
            var susDigits = new string(patient.SusNumber.Where(char.IsDigit).ToArray());
            if (susDigits.Length != 15)
                return "Número do Cartão SUS inválido. Deve conter 15 dígitos.";
            patient.SusNumber = susDigits;
        }

        var birthUtc = NormalizeUtc(patient.BirthDate);
        if (birthUtc < new DateTime(1900, 1, 1, 0, 0, 0, DateTimeKind.Utc))
            return "Data de nascimento inválida.";
        if (birthUtc > DateTime.UtcNow.AddDays(1))
            return "A data de nascimento não pode ser no futuro.";

        var trimmedName = patient.FullName.Trim();
        if (trimmedName.Length > 255)
            return "Nome completo deve ter no máximo 255 caracteres.";

        var trimmedSocial = string.IsNullOrWhiteSpace(patient.SocialName) ? null : patient.SocialName.Trim();
        if (trimmedSocial != null && trimmedSocial.Length > 255)
            return "Nome social deve ter no máximo 255 caracteres.";

        var trimmedEmail = string.IsNullOrWhiteSpace(patient.Email) ? null : patient.Email.Trim();
        if (trimmedEmail != null)
        {
            if (trimmedEmail.Length > 255)
                return "E-mail deve ter no máximo 255 caracteres.";
            try
            {
                var addr = new System.Net.Mail.MailAddress(trimmedEmail);
                if (!string.Equals(addr.Address, trimmedEmail, StringComparison.OrdinalIgnoreCase) || !trimmedEmail.Contains('.'))
                    return "E-mail inválido.";
            }
            catch
            {
                return "E-mail inválido.";
            }
        }

        var trimmedPhone = string.IsNullOrWhiteSpace(patient.Phone) ? null : patient.Phone.Trim();
        if (trimmedPhone != null && trimmedPhone.Length > 20)
            return "Telefone deve ter no máximo 20 caracteres.";

        string? normalizedGender = null;
        if (!string.IsNullOrWhiteSpace(patient.Gender))
        {
            var g = patient.Gender.Trim().ToLowerInvariant();
            normalizedGender = g switch
            {
                "m" or "masc" or "masc." or "masculino" or "male" => "M",
                "f" or "fem" or "fem." or "feminino" or "female" => "F",
                "o" or "outro" or "other" => "O",
                _ => char.ToUpperInvariant(g[0]).ToString()
            };
        }

        if (patient.Address != null)
        {
            var addr = patient.Address;
            addr.Street = (addr.Street ?? string.Empty).Trim();
            addr.Number = (addr.Number ?? string.Empty).Trim();
            addr.Complement = string.IsNullOrWhiteSpace(addr.Complement) ? null : addr.Complement.Trim();
            addr.Neighborhood = (addr.Neighborhood ?? string.Empty).Trim();
            addr.City = (addr.City ?? string.Empty).Trim();
            addr.State = (addr.State ?? string.Empty).Trim().ToUpperInvariant();
            addr.ZipCode = (addr.ZipCode ?? string.Empty).Trim();

            if (addr.Street.Length > 255) return "Logradouro deve ter no máximo 255 caracteres.";
            if (addr.Number.Length > 20) return "Número do endereço deve ter no máximo 20 caracteres.";
            if (addr.Complement != null && addr.Complement.Length > 255) return "Complemento deve ter no máximo 255 caracteres.";
            if (addr.Neighborhood.Length > 100) return "Bairro deve ter no máximo 100 caracteres.";
            if (addr.City.Length > 100) return "Cidade deve ter no máximo 100 caracteres.";
            if (addr.State.Length > 2) return "UF (Estado) deve ter no máximo 2 caracteres.";
            if (addr.ZipCode.Length > 10) return "CEP deve ter no máximo 10 caracteres.";
        }

        patient.FullName = trimmedName;
        patient.CPF = cpfDigits;
        patient.SocialName = trimmedSocial;
        patient.Email = trimmedEmail;
        patient.Phone = trimmedPhone;
        patient.Gender = normalizedGender;
        return null;
    }

    private static bool IsAddressEmpty(DentalClinic.Core.Domain.ValueObjects.Address? addr) =>
        addr == null ||
        (string.IsNullOrWhiteSpace(addr.Street) &&
         string.IsNullOrWhiteSpace(addr.Number) &&
         string.IsNullOrWhiteSpace(addr.Complement) &&
         string.IsNullOrWhiteSpace(addr.Neighborhood) &&
         string.IsNullOrWhiteSpace(addr.City) &&
         string.IsNullOrWhiteSpace(addr.State) &&
         string.IsNullOrWhiteSpace(addr.ZipCode));

    public sealed record CreatePatientRequest(
        Guid? Id,
        string FullName,
        string? SocialName,
        string CPF,
        string? SusNumber,
        string? ProntuarioCode,
        string? Email,
        string? Phone,
        DateTime BirthDate,
        string? Gender,
        DentalClinic.Core.Domain.ValueObjects.Address? Address,
        bool LgpdConsent,
        DateTime? CreatedAt);

    public sealed record UpdatePatientRequest(
        Guid? Id,
        string FullName,
        string? SocialName,
        string CPF,
        string? SusNumber,
        string? ProntuarioCode,
        string? Email,
        string? Phone,
        DateTime BirthDate,
        string? Gender,
        DentalClinic.Core.Domain.ValueObjects.Address? Address,
        bool LgpdConsent,
        bool? IsActive = null,
        bool ClearAddress = false);

    [HttpPost]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> Create([FromBody] CreatePatientRequest request)
    {
        var nowUtc = DateTime.UtcNow;
        var resolvedCreatedAt = nowUtc;
        if (request.CreatedAt.HasValue && request.CreatedAt.Value != default)
        {
            var candidate = NormalizeUtc(request.CreatedAt.Value);
            var minAllowed = new DateTime(2000, 1, 1, 0, 0, 0, DateTimeKind.Utc);
            var maxAllowed = nowUtc.AddDays(1);
            if (candidate >= minAllowed && candidate <= maxAllowed)
            {
                resolvedCreatedAt = candidate;
            }
        }

        var patient = new Patient
        {
            Id = request.Id.HasValue && request.Id.Value != Guid.Empty ? request.Id.Value : Guid.NewGuid(),
            FullName = request.FullName ?? string.Empty,
            SocialName = request.SocialName,
            CPF = request.CPF ?? string.Empty,
            SusNumber = request.SusNumber,
            ProntuarioCode = request.ProntuarioCode,
            RegistrationOrder = 0, // Sempre atribuído de forma autoritativa pelo servidor
            Email = request.Email,
            Phone = request.Phone,
            BirthDate = request.BirthDate,
            Gender = request.Gender,
            Address = IsAddressEmpty(request.Address) ? null : request.Address,
            LgpdConsent = request.LgpdConsent,
            IsActive = true,
            CreatedAt = resolvedCreatedAt,
            LastModifiedAt = nowUtc
        };

        var validationError = ValidatePatient(patient);
        if (validationError != null)
            return BadRequest(new { message = validationError });

        try
        {
            patient.BirthDate = NormalizeUtc(patient.BirthDate);

            await _patientRepository.AddAsync(patient);

            try
            {
                await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "PatientCreated", new { id = patient.Id });
            }
            catch (Exception hubEx)
            {
                _logger.LogWarning(hubEx, "Paciente {PatientId} criado, mas falhou a notificação SignalR.", patient.Id);
            }

            return CreatedAtAction(nameof(GetById), new { id = patient.Id }, patient);
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (Exception ex)
        {
            var root = ex;
            while (root.InnerException != null)
            {
                root = root.InnerException;
            }

            _logger.LogError(ex, "Erro ao criar paciente: {RootMessage}", root.Message);

            var rootMsg = root.Message;
            if (rootMsg.Contains("23505", StringComparison.OrdinalIgnoreCase))
            {
                if (rootMsg.Contains("cpf", StringComparison.OrdinalIgnoreCase))
                {
                    return Conflict(new { message = "Já existe um paciente cadastrado com este CPF." });
                }
                if (rootMsg.Contains("codigo_prontuario", StringComparison.OrdinalIgnoreCase) ||
                    rootMsg.Contains("prontuario_code", StringComparison.OrdinalIgnoreCase))
                {
                    return Conflict(new { message = "Já existe um paciente cadastrado com este código de prontuário. Tente novamente." });
                }
                return Conflict(new { message = "Já existe um paciente cadastrado com estes dados." });
            }

            // Erros inesperados de banco/infra devem retornar 500, nunca 400 (HIGH-21)
            return StatusCode(500, new { message = "Erro interno temporário ao cadastrar o paciente. Tente novamente." });
        }
    }

    [HttpPut("{id}")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> Update(Guid id, [FromBody] UpdatePatientRequest request)
    {
        if (request.Id.HasValue && request.Id.Value != Guid.Empty && id != request.Id.Value)
            return BadRequest();

        var changes = new Dictionary<string, object>();
        Guid updatedPatientId;
        var deactivated = false;

        using (await _bookingLockProvider.AcquirePatientLockAsync(id))
        {
            var existing = await _patientRepository.ReloadByIdAsync(id);
            if (existing == null) return NotFound();

            if (IsAnonymizedPatient(existing))
            {
                return Conflict(new { message = "Este paciente foi anonimizado conforme a LGPD e não pode ser editado ou reativado." });
            }

            if (request.IsActive.HasValue && request.IsActive.Value != existing.IsActive)
            {
                var canToggleActive = User?.IsInRole("Admin") == true || User?.IsInRole("Coordinator") == true;
                if (!canToggleActive)
                    return Forbid();
            }

            var effectiveIsActive = request.IsActive ?? existing.IsActive;
            var shouldClearAddress = request.ClearAddress || (request.Address != null && IsAddressEmpty(request.Address));

            var patient = new Patient
            {
                Id = id,
                FullName = request.FullName ?? string.Empty,
                SocialName = request.SocialName,
                CPF = request.CPF ?? string.Empty,
                SusNumber = request.SusNumber,
                ProntuarioCode = request.ProntuarioCode,
                Email = request.Email,
                Phone = request.Phone,
                BirthDate = request.BirthDate,
                Gender = request.Gender,
                Address = shouldClearAddress ? null : request.Address,
                LgpdConsent = request.LgpdConsent,
                IsActive = effectiveIsActive
            };

            var validationError = ValidatePatient(patient);
            if (validationError != null)
                return BadRequest(new { message = validationError });

            var normalizedBirthDate = NormalizeUtc(patient.BirthDate);

            // Comparar campos e gerar log de alterações se houver mudanças
            if (existing.FullName != patient.FullName)
                changes["FullName"] = new { old = existing.FullName, @new = patient.FullName };

            if (existing.SocialName != patient.SocialName)
                changes["SocialName"] = new { old = existing.SocialName, @new = patient.SocialName };

            if (existing.CPF != patient.CPF)
                changes["CPF"] = new { old = existing.CPF, @new = patient.CPF };

            if (existing.SusNumber != patient.SusNumber)
                changes["SusNumber"] = new { old = existing.SusNumber, @new = patient.SusNumber };

            if (existing.Email != patient.Email)
                changes["Email"] = new { old = existing.Email, @new = patient.Email };

            if (existing.Phone != patient.Phone)
                changes["Phone"] = new { old = existing.Phone, @new = patient.Phone };

            if (existing.BirthDate != normalizedBirthDate)
                changes["BirthDate"] = new { old = existing.BirthDate, @new = normalizedBirthDate };

            if (existing.Gender != patient.Gender)
                changes["Gender"] = new { old = existing.Gender, @new = patient.Gender };

            if (shouldClearAddress)
            {
                if (existing.Address != null)
                    changes["Address"] = new { old = existing.Address, @new = (object?)null };
            }
            else if (patient.Address != null)
            {
                var existingAddressJson = JsonSerializer.Serialize(existing.Address);
                var newAddressJson = JsonSerializer.Serialize(patient.Address);
                if (existingAddressJson != newAddressJson)
                    changes["Address"] = new { old = existing.Address, @new = patient.Address };
            }

            if (existing.LgpdConsent != patient.LgpdConsent)
                changes["LgpdConsent"] = new { old = existing.LgpdConsent, @new = patient.LgpdConsent };

            if (existing.IsActive != patient.IsActive)
                changes["IsActive"] = new { old = existing.IsActive, @new = patient.IsActive };

            deactivated = existing.IsActive && !patient.IsActive;

            // Atualizar campos no registro já rastreado pelo EF Core para evitar conflito de tracking
            existing.FullName = patient.FullName;
            existing.SocialName = patient.SocialName;
            existing.CPF = patient.CPF;
            existing.SusNumber = patient.SusNumber;
            existing.Email = patient.Email;
            existing.Phone = patient.Phone;
            existing.BirthDate = normalizedBirthDate;
            existing.Gender = patient.Gender;
            if (shouldClearAddress)
            {
                existing.Address = null;
            }
            else if (patient.Address != null)
            {
                existing.Address = patient.Address;
            }
            existing.LgpdConsent = patient.LgpdConsent;
            existing.IsActive = patient.IsActive;
            existing.LastModifiedAt = DateTime.UtcNow;

            try
            {
                await _patientRepository.UpdateAsync(existing);
            }
            catch (InvalidOperationException ex)
            {
                return BadRequest(new { message = ex.Message });
            }
            catch (Exception ex)
            {
                var root = ex;
                while (root.InnerException != null) root = root.InnerException;
                if (root.Message.Contains("23505", StringComparison.OrdinalIgnoreCase) &&
                    root.Message.Contains("cpf", StringComparison.OrdinalIgnoreCase))
                {
                    return Conflict(new { message = "Já existe outro paciente cadastrado com este CPF." });
                }
                _logger.LogError(ex, "Erro ao atualizar paciente {PatientId}", id);
                // Erros inesperados retornam 500 para o cliente não descartar o registro offline (HIGH-21)
                return StatusCode(500, new { message = "Erro interno temporário ao atualizar os dados do paciente." });
            }

            updatedPatientId = existing.Id;

            // Persiste o log de alteração DENTRO do lock do paciente para impedir corrida com anonimização LGPD (Delete)
            if (changes.Count > 0)
            {
                try
                {
                    var userIdClaim = HttpContext.User.FindFirst(ClaimTypes.NameIdentifier)?.Value;
                    var userNameClaim = HttpContext.User.FindFirst(ClaimTypes.Name)?.Value
                        ?? HttpContext.User.Identity?.Name
                        ?? "Usuário Desconhecido";

                    if (!string.IsNullOrEmpty(userIdClaim) && Guid.TryParse(userIdClaim, out var userId))
                    {
                        var responsiblePair = DentalClinic.Api.Infrastructure.ResponsiblePairResolver.ExtractFromHeader(Request);
                        var changeLog = new PatientChangeLog
                        {
                            PatientId = updatedPatientId,
                            UserId = userId,
                            UserName = userNameClaim,
                            ResponsiblePair = responsiblePair,
                            Timestamp = DateTime.UtcNow,
                            ChangesJson = JsonSerializer.Serialize(changes)
                        };

                        await _patientChangeLogRepository.CreateAsync(changeLog);
                        await _patientChangeLogRepository.SaveChangesAsync();
                    }
                }
                catch (Exception ex)
                {
                    _logger.LogWarning(ex, "Falha ao criar log de alteração do paciente {PatientId}", updatedPatientId);
                }
            }
        }

        try
        {
            if (deactivated)
            {
                await ClinicHub.RevokePatientGroupAllAsync(_hubContext, updatedPatientId);
            }
            if (_hubContext != null)
            {
                await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "PatientUpdated", new { id = updatedPatientId });
            }
        }
        catch (Exception hubEx)
        {
            _logger.LogWarning(hubEx, "Paciente {PatientId} atualizado, mas falhou a notificação SignalR.", updatedPatientId);
        }

        return NoContent();
    }

    /// <summary>
    /// Remove/anonimiza o paciente em conformidade com a LGPD preservando integridade legal do prontuário (MED-05).
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> Delete(Guid id)
    {
        try
        {
            var anonymized = false;
            for (var attempt = 0; attempt < 3; attempt++)
            {
                var probeRanges = _appointmentRepository != null
                    ? (await _appointmentRepository.GetByPatientIdAsync(id))
                        .Where(a => a.Status == AppointmentStatus.Scheduled ||
                                    a.Status == AppointmentStatus.Confirmed ||
                                    a.Status == AppointmentStatus.Arrived ||
                                    a.Status == AppointmentStatus.InProgress)
                        .Select(a => (a.StartTime, a.EndTime))
                        .ToList()
                    : new List<(DateTime, DateTime)>();

                var lockedDates = AppointmentBookingLocks.ExpandSortedLockDates(probeRanges);

                using (await _bookingLockProvider.AcquirePatientAndDateLocksAsync(id, probeRanges))
                {
                    var existing = await _patientRepository.GetByIdNoTrackingAsync(id);
                    if (existing == null) return NotFound();

                    if (_appointmentRepository != null)
                    {
                        var freshRanges = (await _appointmentRepository.GetByPatientIdAsync(id))
                            .Where(a => a.Status == AppointmentStatus.Scheduled ||
                                        a.Status == AppointmentStatus.Confirmed ||
                                        a.Status == AppointmentStatus.Arrived ||
                                        a.Status == AppointmentStatus.InProgress)
                            .Select(a => (a.StartTime, a.EndTime))
                            .ToList();
                        var freshDates = AppointmentBookingLocks.ExpandSortedLockDates(freshRanges);
                        if (!freshDates.All(d => lockedDates.Contains(d)))
                        {
                            if (attempt == 2)
                                return Conflict(new { message = "Os agendamentos do paciente foram alterados simultaneamente. Tente novamente." });
                            continue;
                        }
                    }

                    await _patientRepository.AnonymizeAsync(id);
                    anonymized = true;
                    break;
                }
            }

            if (!anonymized)
                return Conflict(new { message = "Não foi possível concluir a anonimização devido a alteração simultânea. Tente novamente." });

            try
            {
                await ClinicHub.RevokePatientGroupAllAsync(_hubContext, id);
                await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "PatientDeleted", id);
                await ClinicHub.SendToGroupAsync(_hubContext, ClinicHub.ScheduleGroup, "WaitListUpdated", new { patientId = id });
            }
            catch (Exception hubEx)
            {
                _logger.LogWarning(hubEx, "Paciente {PatientId} anonimizado, mas falhou a notificação SignalR.", id);
            }

            return NoContent();
        }
        catch (Exception ex)
        {
            _logger.LogError(ex, "Erro ao excluir/anonimizar paciente {PatientId}", id);
            return StatusCode(500, new
            {
                message = "Erro interno ao excluir paciente."
            });
        }
    }

    /// <summary>
    /// Retorna o histórico de alterações cadastrais de um paciente específico (restrito a perfis administrativos/docentes - CRIT-05).
    /// </summary>
    [HttpGet("{id}/history")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Receptionist,Secretary")]
    public async Task<IActionResult> GetHistory(Guid id)
    {
        var logs = await _patientChangeLogRepository.GetByPatientIdAsync(id);

        return Ok(logs.Select(l => new
        {
            id = l.Id.ToString(),
            patientId = l.PatientId.ToString(),
            userId = l.UserId.ToString(),
            userName = l.UserName,
            responsiblePair = l.ResponsiblePair,
            timestamp = l.Timestamp,
            changesJson = l.ChangesJson
        }));
    }

    /// <summary>
    /// Endpoint para sincronização de pacientes entre dispositivos.
    /// Retorna todos os pacientes modificados após a data informada.
    /// </summary>
    [HttpGet("sync")]
    public async Task<IActionResult> Sync(
        [FromQuery] DateTime since,
        [FromQuery] int page = 1,
        [FromQuery] int pageSize = 50)
    {
        var safePage = Math.Max(1, page);
        var safePageSize = Math.Clamp(pageSize, 1, 200);
        var sinceUtc = NormalizeUtc(since);
        // Captura timestamp ANTES da consulta para não perder alterações concorrentes (MED-05)
        var syncedAt = DateTime.UtcNow;
        var patients = await _patientRepository.GetModifiedSinceAsync(sinceUtc, safePage, safePageSize);
        var total = await _patientRepository.CountModifiedSinceAsync(sinceUtc);
        var items = await SanitizeForCallerAsync(patients);

        return Ok(new
        {
            Items = items,
            Total = total,
            Page = safePage,
            PageSize = safePageSize,
            SyncedAt = syncedAt
        });
    }
}
