using System.Globalization;
using System.Security.Claims;
using System.Text;
using System.Text.RegularExpressions;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Core.Common;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller de Gestão Acadêmica da clínica-escola:
/// Semestres Letivos, Turmas/Duplas formais e Metas mínimas de produção por disciplina.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class AcademicController : ControllerBase
{
    private readonly IAcademicRepository _academicRepository;
    private readonly IClinicRepository _clinicRepository;
    private readonly IUserRepository _userRepository;
    private readonly ITreatmentPlanRepository _treatmentPlanRepository;
    private readonly IProntuarioRepository _prontuarioRepository;
    private readonly IAppointmentRepository _appointmentRepository;
    private readonly ILogger<AcademicController> _logger;

    private static readonly Regex ItemTagRegex = new(@"\[item:([0-9a-fA-F\-]{8,36})\]", RegexOptions.Compiled | RegexOptions.IgnoreCase);

    public AcademicController(
        IAcademicRepository academicRepository,
        IClinicRepository clinicRepository,
        IUserRepository userRepository,
        ITreatmentPlanRepository treatmentPlanRepository,
        IProntuarioRepository prontuarioRepository,
        IAppointmentRepository appointmentRepository,
        ILogger<AcademicController> logger)
    {
        _academicRepository = academicRepository;
        _clinicRepository = clinicRepository;
        _userRepository = userRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _prontuarioRepository = prontuarioRepository;
        _appointmentRepository = appointmentRepository;
        _logger = logger;
    }

    // ==================== SEMESTRES LETIVOS ====================

    [HttpGet("semesters")]
    public async Task<IActionResult> GetSemesters()
    {
        var semesters = await _academicRepository.GetSemestersAsync();
        return Ok(semesters.Select(MapSemester));
    }

    [HttpPost("semesters")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> CreateSemester([FromBody] SaveSemesterRequest request)
    {
        try
        {
            var semester = AcademicSemester.Create(request.Name, request.StartDate, request.EndDate, request.IsActive);
            await _academicRepository.AddSemesterAsync(semester);
            return StatusCode(201, MapSemester(semester));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (DbUpdateException)
        {
            return Conflict(new { message = "Já existe um semestre letivo cadastrado com este nome." });
        }
    }

    [HttpPut("semesters/{id}")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> UpdateSemester(Guid id, [FromBody] SaveSemesterRequest request)
    {
        var semester = await _academicRepository.GetSemesterByIdAsync(id);
        if (semester == null) return NotFound(new { message = "Semestre letivo não encontrado." });

        try
        {
            semester.Update(request.Name, request.StartDate, request.EndDate);
            if (!request.IsActive && semester.IsActive)
            {
                semester.Deactivate();
            }
            await _academicRepository.UpdateSemesterAsync(semester);
            if (request.IsActive && !semester.IsActive)
            {
                await _academicRepository.SetActiveSemesterAsync(semester.Id);
                semester = await _academicRepository.GetSemesterByIdAsync(semester.Id) ?? semester;
            }
            return Ok(MapSemester(semester));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (DbUpdateException)
        {
            return Conflict(new { message = "Já existe outro semestre letivo cadastrado com este nome." });
        }
    }

    [HttpPatch("semesters/{id}/activate")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> ActivateSemester(Guid id)
    {
        try
        {
            await _academicRepository.SetActiveSemesterAsync(id);
            return NoContent();
        }
        catch (InvalidOperationException ex)
        {
            return NotFound(new { message = ex.Message });
        }
    }

    // ==================== DUPLAS & TURMAS ====================

    [HttpGet("pairs")]
    public async Task<IActionResult> GetPairs(
        [FromQuery] Guid? semesterId = null,
        [FromQuery] Guid? clinicId = null,
        [FromQuery] bool includeInactive = false)
    {
        var pairs = (await _academicRepository.GetPairsAsync(semesterId, clinicId, includeInactive)).ToList();

        // Alunos visualizam apenas suas próprias duplas
        if (!PatientAccessGuard.IsSupervisorOrAdmin(User) && !PatientAccessGuard.IsAdministrativeRole(User))
        {
            var currentUserId = PatientAccessGuard.GetUserId(User);
            pairs = pairs.Where(p => p.ContainsStudent(currentUserId)).ToList();
        }

        return Ok(pairs.Select(MapPair));
    }

    private static bool IsStudentUser(User user) =>
        user.Role == UserRole.Student || (user.Roles != null && user.Roles.Contains(UserRole.Student));

    private static bool HasSamePairMembers(StudentPair existing, Guid studentAId, Guid? studentBId)
    {
        var existingB = existing.StudentBId.HasValue && existing.StudentBId.Value != Guid.Empty
            ? existing.StudentBId
            : null;
        var targetB = studentBId.HasValue && studentBId.Value != Guid.Empty
            ? studentBId
            : null;
        if (existingB == null && targetB == null)
            return existing.StudentAId == studentAId;
        if (existingB == null || targetB == null)
            return false;
        return (existing.StudentAId == studentAId && existingB.Value == targetB.Value)
            || (existing.StudentAId == targetB.Value && existingB.Value == studentAId);
    }

    private static string NormalizeProcedureText(string? value)
    {
        if (string.IsNullOrWhiteSpace(value)) return string.Empty;
        var decomposed = value.Trim().Normalize(NormalizationForm.FormD);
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

    [HttpPost("pairs")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> CreatePair([FromBody] SaveStudentPairRequest request)
    {
        var semester = await _academicRepository.GetSemesterByIdAsync(request.SemesterId);
        if (semester == null) return BadRequest(new { message = "Semestre letivo informado não existe." });

        var clinic = await _clinicRepository.GetByIdAsync(request.ClinicId);
        if (clinic == null || !clinic.IsActive)
            return BadRequest(new { message = "Clínica/disciplina informada não existe ou está inativa." });

        var studentA = await _userRepository.GetByIdAsync(request.StudentAId);
        if (studentA == null || !studentA.IsActive)
            return BadRequest(new { message = "Aluno A não encontrado ou inativo." });
        if (!IsStudentUser(studentA))
            return BadRequest(new { message = "O usuário selecionado para Aluno A deve possuir perfil de Aluno." });

        User? studentB = null;
        if (request.StudentBId.HasValue && request.StudentBId.Value != Guid.Empty)
        {
            studentB = await _userRepository.GetByIdAsync(request.StudentBId.Value);
            if (studentB == null || !studentB.IsActive)
                return BadRequest(new { message = "Aluno B não encontrado ou inativo." });
            if (!IsStudentUser(studentB))
                return BadRequest(new { message = "O usuário selecionado para Aluno B deve possuir perfil de Aluno." });
        }

        var existingPairs = await _academicRepository.GetPairsAsync(request.SemesterId, request.ClinicId, includeInactive: false);
        if (existingPairs.Any(p => HasSamePairMembers(p, request.StudentAId, studentB?.Id)))
            return Conflict(new { message = "Já existe uma dupla ativa cadastrada com estes mesmos alunos nesta clínica e semestre." });

        var displayName = !string.IsNullOrWhiteSpace(request.DisplayName)
            ? request.DisplayName.Trim()
            : (studentB != null ? $"{studentA.Name.Trim()} / {studentB.Name.Trim()}" : studentA.Name.Trim());

        try
        {
            var pair = StudentPair.Create(
                request.SemesterId,
                request.ClinicId,
                request.ClassGroup ?? "Turma Única",
                request.StudentAId,
                studentB?.Id,
                displayName);

            await _academicRepository.AddPairAsync(pair);
            var hydrated = await _academicRepository.GetPairByIdAsync(pair.Id) ?? pair;
            return StatusCode(201, MapPair(hydrated));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
    }

    [HttpPut("pairs/{id}")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> UpdatePair(Guid id, [FromBody] SaveStudentPairRequest request)
    {
        var pair = await _academicRepository.GetPairByIdAsync(id);
        if (pair == null) return NotFound(new { message = "Dupla acadêmica não encontrada." });

        var studentA = await _userRepository.GetByIdAsync(request.StudentAId);
        if (studentA == null || !studentA.IsActive)
            return BadRequest(new { message = "Aluno A não encontrado ou inativo." });
        if (!IsStudentUser(studentA))
            return BadRequest(new { message = "O usuário selecionado para Aluno A deve possuir perfil de Aluno." });

        User? studentB = null;
        if (request.StudentBId.HasValue && request.StudentBId.Value != Guid.Empty)
        {
            studentB = await _userRepository.GetByIdAsync(request.StudentBId.Value);
            if (studentB == null || !studentB.IsActive)
                return BadRequest(new { message = "Aluno B não encontrado ou inativo." });
            if (!IsStudentUser(studentB))
                return BadRequest(new { message = "O usuário selecionado para Aluno B deve possuir perfil de Aluno." });
        }

        if (request.IsActive)
        {
            var existingPairs = await _academicRepository.GetPairsAsync(pair.SemesterId, pair.ClinicId, includeInactive: false);
            if (existingPairs.Any(p => p.Id != pair.Id && HasSamePairMembers(p, request.StudentAId, studentB?.Id)))
                return Conflict(new { message = "Já existe outra dupla ativa cadastrada com estes mesmos alunos nesta clínica e semestre." });
        }

        var displayName = !string.IsNullOrWhiteSpace(request.DisplayName)
            ? request.DisplayName.Trim()
            : (studentB != null ? $"{studentA.Name.Trim()} / {studentB.Name.Trim()}" : studentA.Name.Trim());

        try
        {
            pair.Update(
                request.ClassGroup ?? pair.ClassGroup,
                request.StudentAId,
                studentB?.Id,
                displayName,
                request.IsActive);

            await _academicRepository.UpdatePairAsync(pair);
            var hydrated = await _academicRepository.GetPairByIdAsync(pair.Id) ?? pair;
            return Ok(MapPair(hydrated));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
    }

    [HttpDelete("pairs/{id}")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> DeletePair(Guid id)
    {
        var pair = await _academicRepository.GetPairByIdAsync(id);
        if (pair == null) return NotFound();
        await _academicRepository.DeletePairAsync(pair);
        return NoContent();
    }

    // ==================== METAS / PRODUÇÃO MÍNIMA ====================

    [HttpGet("goals")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetGoals([FromQuery] Guid? semesterId = null, [FromQuery] Guid? clinicId = null)
    {
        var goals = await _academicRepository.GetGoalsAsync(semesterId, clinicId);
        return Ok(goals.Select(MapGoal));
    }

    [HttpPost("goals")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> CreateGoal([FromBody] SaveAcademicGoalRequest request)
    {
        var semester = await _academicRepository.GetSemesterByIdAsync(request.SemesterId);
        if (semester == null) return BadRequest(new { message = "Semestre letivo não encontrado." });

        var clinic = await _clinicRepository.GetByIdAsync(request.ClinicId);
        if (clinic == null || !clinic.IsActive)
            return BadRequest(new { message = "Clínica/disciplina informada não existe ou está inativa." });

        try
        {
            var goal = AcademicGoal.Create(
                request.SemesterId,
                request.ClinicId,
                request.ProcedureName,
                request.RequiredCount,
                request.Description);
            await _academicRepository.AddGoalAsync(goal);
            var hydrated = await _academicRepository.GetGoalByIdAsync(goal.Id) ?? goal;
            return StatusCode(201, MapGoal(hydrated));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (DbUpdateException)
        {
            return Conflict(new { message = "Já existe uma meta cadastrada para este procedimento nesta clínica e semestre." });
        }
    }

    [HttpPut("goals/{id}")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> UpdateGoal(Guid id, [FromBody] SaveAcademicGoalRequest request)
    {
        var goal = await _academicRepository.GetGoalByIdAsync(id);
        if (goal == null) return NotFound(new { message = "Meta acadêmica não encontrada." });

        try
        {
            goal.Update(request.ProcedureName, request.RequiredCount, request.Description);
            await _academicRepository.UpdateGoalAsync(goal);
            return Ok(MapGoal(goal));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (DbUpdateException)
        {
            return Conflict(new { message = "Já existe outra meta cadastrada para este procedimento nesta clínica e semestre." });
        }
    }

    [HttpDelete("goals/{id}")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> DeleteGoal(Guid id)
    {
        var goal = await _academicRepository.GetGoalByIdAsync(id);
        if (goal == null) return NotFound();
        await _academicRepository.DeleteGoalAsync(goal);
        return NoContent();
    }

    /// <summary>
    /// Painel de progresso das metas mínimas por semestre/disciplina:
    /// contabiliza EXCLUSIVAMENTE itens de plano de tratamento com Status == Completed
    /// vinculados a evoluções assinadas por professor (IsSignedByProfessor == true).
    /// </summary>
    [HttpGet("goals/progress")]
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task<IActionResult> GetGoalsProgress(
        [FromQuery] Guid? semesterId = null,
        [FromQuery] Guid? clinicId = null)
    {
        AcademicSemester? semester = null;
        if (semesterId.HasValue && semesterId.Value != Guid.Empty)
            semester = await _academicRepository.GetSemesterByIdAsync(semesterId.Value);
        else
            semester = await _academicRepository.GetActiveSemesterAsync();

        if (semester == null)
        {
            return Ok(new
            {
                semester = (object?)null,
                goals = Array.Empty<object>(),
                pairProgress = Array.Empty<object>()
            });
        }

        var goals = (await _academicRepository.GetGoalsAsync(semester.Id, clinicId)).ToList();
        var pairs = (await _academicRepository.GetPairsAsync(semester.Id, clinicId, includeInactive: false)).ToList();

        var isSupervisor = PatientAccessGuard.IsSupervisorOrAdmin(User);
        var currentUserId = PatientAccessGuard.GetUserId(User);
        if (!isSupervisor)
        {
            pairs = pairs.Where(p => p.ContainsStudent(currentUserId)).ToList();
        }

        if (pairs.Count == 0 || goals.Count == 0)
        {
            return Ok(new
            {
                semester = MapSemester(semester),
                goals = goals.Select(MapGoal),
                pairProgress = pairs.Select(p => new
                {
                    pairId = p.Id,
                    displayName = p.DisplayName,
                    classGroup = p.ClassGroup,
                    clinicId = p.ClinicId,
                    clinicName = p.Clinic?.Name ?? string.Empty,
                    overallPercent = 0.0,
                    goalsMet = 0,
                    totalGoals = goals.Count(g => g.ClinicId == p.ClinicId),
                    items = Array.Empty<object>()
                })
            });
        }

        // Usa fim do dia em horário oficial de Brasília quando EndDate representa data civil
        // (tanto em meia-noite BRT 03:00Z quanto em meia-noite UTC 00:00Z)
        var semesterEndInclusive = BrazilTimeHelper.IsBrazilMidnight(semester.EndDate)
            ? BrazilTimeHelper.BrazilDateToUtcEndInclusive(BrazilTimeHelper.ToBrazilTime(semester.EndDate).Date)
            : semester.EndDate.TimeOfDay == TimeSpan.Zero
                ? BrazilTimeHelper.BrazilDateToUtcEndInclusive(semester.EndDate.Date)
                : semester.EndDate;
        var allPlans = (await _treatmentPlanRepository.GetAllPlansAsync()).ToList();

        // Coleta apenas pacientes que efetivamente possuem itens concluídos dentro do período do semestre
        var relevantPatientIds = allPlans
            .Where(pl => pl.Items.Any(i =>
            {
                if (i.Status != TreatmentItemStatus.Completed) return false;
                var ts = i.UpdatedAt ?? i.CreatedAt;
                return ts >= semester.StartDate && ts <= semesterEndInclusive;
            }))
            .Select(pl => pl.PatientId)
            .Distinct()
            .ToList();

        // Carrega evoluções assinadas por professor no período do semestre para os pacientes relevantes
        // (mantendo todas as clínicas do paciente para detectar tags [item:<id>] pertencentes a outra clínica)
        var signedEvolutionsByPatient = new Dictionary<Guid, List<Evolution>>();
        var taggedClinicsByPatientItem = new Dictionary<Guid, Dictionary<Guid, HashSet<Guid>>>();
        foreach (var pid in relevantPatientIds)
        {
            var evos = (await _prontuarioRepository.GetEvolutionHistoryAsync(pid))
                .Where(e => e.IsSignedByProfessor &&
                            e.CreatedAt >= semester.StartDate &&
                            e.CreatedAt <= semesterEndInclusive)
                .ToList();
            if (evos.Count > 0)
            {
                signedEvolutionsByPatient[pid] = evos;
                var itemMap = new Dictionary<Guid, HashSet<Guid>>();
                foreach (var evo in evos)
                {
                    if (string.IsNullOrWhiteSpace(evo.Description)) continue;
                    foreach (Match m in ItemTagRegex.Matches(evo.Description))
                    {
                        if (Guid.TryParse(m.Groups[1].Value, out var taggedId))
                        {
                            if (!itemMap.TryGetValue(taggedId, out var clinicsForItem))
                            {
                                clinicsForItem = new HashSet<Guid>();
                                itemMap[taggedId] = clinicsForItem;
                            }
                            clinicsForItem.Add(evo.ClinicId);
                        }
                    }
                }
                taggedClinicsByPatientItem[pid] = itemMap;
            }
        }

        var progressRows = new List<object>();
        foreach (var pair in pairs)
        {
            var memberIds = new HashSet<Guid> { pair.StudentAId };
            if (pair.StudentBId.HasValue && pair.StudentBId.Value != Guid.Empty)
                memberIds.Add(pair.StudentBId.Value);

            var clinicGoals = goals.Where(g => g.ClinicId == pair.ClinicId).ToList();

            // Coleta os TreatmentItems concluídos desta dupla que possuem evolução assinada por professor nesta clínica/semestre
            var validatedCompletedItems = new List<TreatmentItem>();
            var seenItemIds = new HashSet<Guid>();

            foreach (var plan in allPlans)
            {
                if (!signedEvolutionsByPatient.TryGetValue(plan.PatientId, out var patientSignedEvos))
                    continue;

                // Evoluções assinadas da clínica da dupla atribuídas a algum membro da dupla (ou cujo ResponsiblePair corresponde à dupla)
                var pairClinicSignedEvos = patientSignedEvos
                    .Where(e => e.ClinicId == pair.ClinicId &&
                                (memberIds.Contains(e.StudentId) ||
                                 (!string.IsNullOrWhiteSpace(e.ResponsiblePair) &&
                                  string.Equals(e.ResponsiblePair.Trim(), pair.DisplayName.Trim(), StringComparison.OrdinalIgnoreCase))))
                    .ToList();

                if (pairClinicSignedEvos.Count == 0)
                    continue;

                var taggedItemIds = new HashSet<Guid>();
                var hasUntaggedEvoInPairClinic = false;
                foreach (var evo in pairClinicSignedEvos)
                {
                    if (string.IsNullOrWhiteSpace(evo.Description))
                    {
                        hasUntaggedEvoInPairClinic = true;
                        continue;
                    }
                    var matches = ItemTagRegex.Matches(evo.Description);
                    var matchedAnyValidGuid = false;
                    foreach (Match m in matches)
                    {
                        if (Guid.TryParse(m.Groups[1].Value, out var taggedId))
                        {
                            taggedItemIds.Add(taggedId);
                            matchedAnyValidGuid = true;
                        }
                    }
                    if (!matchedAnyValidGuid)
                    {
                        hasUntaggedEvoInPairClinic = true;
                    }
                }

                taggedClinicsByPatientItem.TryGetValue(plan.PatientId, out var patientTaggedMap);
                var isPlanOwnedByPair = memberIds.Contains(plan.CreatedByUserId) ||
                    (!string.IsNullOrWhiteSpace(plan.ResponsiblePair) &&
                     string.Equals(plan.ResponsiblePair.Trim(), pair.DisplayName.Trim(), StringComparison.OrdinalIgnoreCase));

                foreach (var item in plan.Items)
                {
                    if (item.Status != TreatmentItemStatus.Completed) continue;
                    var itemTimestamp = item.UpdatedAt ?? item.CreatedAt;
                    if (itemTimestamp < semester.StartDate || itemTimestamp > semesterEndInclusive) continue;

                    // 1) Correspondência explícita por [item:<id>] em evolução assinada da dupla nesta clínica
                    var isDirectlyTagged = taggedItemIds.Contains(item.Id);

                    // 2) Fallback para evoluções manuais sem tag [item:<id>]: apenas quando o plano pertence à dupla
                    // e o item NÃO foi explicitamente tagueado em outra clínica
                    var taggedOnlyInOtherClinic = !isDirectlyTagged &&
                        patientTaggedMap != null &&
                        patientTaggedMap.TryGetValue(item.Id, out var clinicsForItem) &&
                        clinicsForItem.Count > 0 &&
                        !clinicsForItem.Contains(pair.ClinicId);

                    var isFallbackValidated = !taggedOnlyInOtherClinic && isPlanOwnedByPair && hasUntaggedEvoInPairClinic;

                    if ((isDirectlyTagged || isFallbackValidated) && seenItemIds.Add(item.Id))
                    {
                        validatedCompletedItems.Add(item);
                    }
                }
            }

            var normalizedCompletedNames = validatedCompletedItems
                .Select(i => NormalizeProcedureText(i.ProcedureName))
                .ToList();

            var goalItems = new List<object>();
            var goalsMet = 0;
            double percentSum = 0;

            foreach (var goal in clinicGoals)
            {
                var normalizedGoalProc = NormalizeProcedureText(goal.ProcedureName);
                var completedCount = goal.ProcedureName == "*"
                    ? validatedCompletedItems.Count
                    : normalizedCompletedNames.Count(procNorm =>
                        !string.IsNullOrEmpty(procNorm) &&
                        !string.IsNullOrEmpty(normalizedGoalProc) &&
                        (procNorm.Contains(normalizedGoalProc, StringComparison.Ordinal) ||
                         normalizedGoalProc.Contains(procNorm, StringComparison.Ordinal)));

                var pct = goal.RequiredCount > 0
                    ? Math.Min(100.0, Math.Round(completedCount * 100.0 / goal.RequiredCount, 1))
                    : 100.0;
                var met = completedCount >= goal.RequiredCount;
                if (met) goalsMet++;
                percentSum += pct;

                goalItems.Add(new
                {
                    goalId = goal.Id,
                    procedureName = goal.ProcedureName,
                    description = goal.Description,
                    requiredCount = goal.RequiredCount,
                    completedCount,
                    percent = pct,
                    isMet = met
                });
            }

            var overallPercent = clinicGoals.Count > 0
                ? Math.Round(percentSum / clinicGoals.Count, 1)
                : 0.0;

            progressRows.Add(new
            {
                pairId = pair.Id,
                displayName = pair.DisplayName,
                classGroup = pair.ClassGroup,
                clinicId = pair.ClinicId,
                clinicName = pair.Clinic?.Name ?? string.Empty,
                studentAId = pair.StudentAId,
                studentAName = pair.StudentA?.Name ?? string.Empty,
                studentBId = pair.StudentBId,
                studentBName = pair.StudentB?.Name,
                overallPercent,
                goalsMet,
                totalGoals = clinicGoals.Count,
                validatedProceduresTotal = validatedCompletedItems.Count,
                items = goalItems
            });
        }

        return Ok(new
        {
            semester = MapSemester(semester),
            goals = goals.Select(MapGoal),
            pairProgress = progressRows
        });
    }

    private static object MapSemester(AcademicSemester s) => new
    {
        id = s.Id,
        name = s.Name,
        startDate = s.StartDate,
        endDate = s.EndDate,
        isActive = s.IsActive
    };

    private static object MapPair(StudentPair p) => new
    {
        id = p.Id,
        semesterId = p.SemesterId,
        semesterName = p.Semester?.Name ?? string.Empty,
        clinicId = p.ClinicId,
        clinicName = p.Clinic?.Name ?? string.Empty,
        classGroup = p.ClassGroup,
        studentAId = p.StudentAId,
        studentAName = p.StudentA?.Name ?? string.Empty,
        studentBId = p.StudentBId,
        studentBName = p.StudentB?.Name,
        displayName = p.DisplayName,
        isActive = p.IsActive
    };

    private static object MapGoal(AcademicGoal g) => new
    {
        id = g.Id,
        semesterId = g.SemesterId,
        semesterName = g.Semester?.Name ?? string.Empty,
        clinicId = g.ClinicId,
        clinicName = g.Clinic?.Name ?? string.Empty,
        procedureName = g.ProcedureName,
        requiredCount = g.RequiredCount,
        description = g.Description
    };
}

public record SaveSemesterRequest(string Name, DateTime StartDate, DateTime EndDate, bool IsActive = false);
public record SaveStudentPairRequest(
    Guid SemesterId,
    Guid ClinicId,
    string? ClassGroup,
    Guid StudentAId,
    Guid? StudentBId = null,
    string? DisplayName = null,
    bool IsActive = true);
public record SaveAcademicGoalRequest(
    Guid SemesterId,
    Guid ClinicId,
    string ProcedureName,
    int RequiredCount,
    string? Description = null);
