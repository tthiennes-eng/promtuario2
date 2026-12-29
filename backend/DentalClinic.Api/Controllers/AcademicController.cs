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
[ResponseCache(NoStore = true, Location = ResponseCacheLocation.None)]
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

    [HttpDelete("semesters/{id}")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> DeleteSemester(Guid id)
    {
        var semester = await _academicRepository.GetSemesterByIdAsync(id);
        if (semester == null)
            return NotFound(new { message = "Semestre letivo não encontrado." });

        var (pairsCount, goalsCount) = await _academicRepository.CountSemesterDependenciesAsync(id);
        if (pairsCount > 0 || goalsCount > 0)
        {
            var details = new List<string>();
            if (pairsCount > 0) details.Add($"{pairsCount} dupla(s)/aluno(s)");
            if (goalsCount > 0) details.Add($"{goalsCount} meta(s)");
            return Conflict(new
            {
                message = $"Não é possível excluir o semestre letivo porque existem vínculos associados ({string.Join(" e ", details)}). Remova as duplas/alunos e metas vinculadas antes de excluir o semestre.",
                pairsCount,
                goalsCount
            });
        }

        try
        {
            await _academicRepository.DeleteSemesterAsync(semester);
            return NoContent();
        }
        catch (DbUpdateException)
        {
            return Conflict(new
            {
                message = "Não é possível excluir o semestre letivo porque existem duplas ou metas vinculadas."
            });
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

    /// <summary>
    /// Vincula em lote múltiplos usuários alunos a uma clínica/disciplina no semestre selecionado.
    /// Alunos já vinculados (individualmente ou em dupla) nessa clínica/semestre são ignorados sem erro.
    /// </summary>
    [HttpPost("pairs/enroll-students")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> EnrollClinicStudents([FromBody] EnrollClinicStudentsRequest request)
    {
        var semester = await _academicRepository.GetSemesterByIdAsync(request.SemesterId);
        if (semester == null)
            return BadRequest(new { message = "Semestre letivo informado não existe." });

        var clinic = await _clinicRepository.GetByIdAsync(request.ClinicId);
        if (clinic == null || !clinic.IsActive)
            return BadRequest(new { message = "Clínica/disciplina informada não existe ou está inativa." });

        var uniqueStudentIds = request.StudentIds?
            .Where(id => id != Guid.Empty)
            .Distinct()
            .ToList() ?? new List<Guid>();

        if (uniqueStudentIds.Count == 0)
            return BadRequest(new { message = "Selecione ao menos um aluno para vincular à clínica." });

        var validatedStudents = new List<User>(uniqueStudentIds.Count);
        foreach (var studentId in uniqueStudentIds)
        {
            var student = await _userRepository.GetByIdAsync(studentId);
            if (student == null || !student.IsActive)
                return BadRequest(new { message = "Um ou mais alunos selecionados não foram encontrados ou estão inativos." });
            if (!IsStudentUser(student))
                return BadRequest(new { message = $"O usuário '{student.Name}' deve possuir perfil de Aluno." });
            validatedStudents.Add(student);
        }

        var existingPairs = await _academicRepository.GetPairsAsync(request.SemesterId, request.ClinicId, includeInactive: false);
        var alreadyEnrolledIds = new HashSet<Guid>();
        foreach (var p in existingPairs)
        {
            alreadyEnrolledIds.Add(p.StudentAId);
            if (p.StudentBId.HasValue && p.StudentBId.Value != Guid.Empty)
                alreadyEnrolledIds.Add(p.StudentBId.Value);
        }

        var classGroup = string.IsNullOrWhiteSpace(request.ClassGroup) ? "Turma Única" : request.ClassGroup.Trim();
        var createdPairs = new List<StudentPair>();
        var skippedCount = 0;

        foreach (var student in validatedStudents)
        {
            if (alreadyEnrolledIds.Contains(student.Id))
            {
                skippedCount++;
                continue;
            }

            var pair = StudentPair.Create(
                request.SemesterId,
                request.ClinicId,
                classGroup,
                student.Id,
                null,
                student.Name.Trim());
            await _academicRepository.AddPairAsync(pair);
            alreadyEnrolledIds.Add(student.Id);
            var hydrated = await _academicRepository.GetPairByIdAsync(pair.Id) ?? pair;
            createdPairs.Add(hydrated);
        }

        return StatusCode(201, new
        {
            enrolledCount = createdPairs.Count,
            skippedCount,
            pairs = createdPairs.Select(MapPair)
        });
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
    public async Task<IActionResult> GetGoals(
        [FromQuery] Guid? semesterId = null,
        [FromQuery] Guid? clinicId = null,
        [FromQuery] Guid? studentId = null)
    {
        var goals = (await _academicRepository.GetGoalsAsync(semesterId, clinicId, studentId)).ToList();
        if (!PatientAccessGuard.IsSupervisorOrAdmin(User))
        {
            var currentUserId = PatientAccessGuard.GetUserId(User);
            goals = goals.Where(g => !g.StudentId.HasValue || g.StudentId.Value == currentUserId).ToList();
        }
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

        Guid? targetStudentId = request.StudentId.HasValue && request.StudentId.Value != Guid.Empty
            ? request.StudentId.Value
            : null;
        if (targetStudentId.HasValue)
        {
            var student = await _userRepository.GetByIdAsync(targetStudentId.Value);
            if (student == null || !student.IsActive)
                return BadRequest(new { message = "Aluno selecionado não encontrado ou inativo." });
            if (!IsStudentUser(student))
                return BadRequest(new { message = "A meta individual deve ser vinculada a um usuário com perfil de Aluno." });
        }

        var normalizedProc = NormalizeProcedureText(request.ProcedureName);
        var existingGoals = await _academicRepository.GetGoalsAsync(request.SemesterId, request.ClinicId);
        if (existingGoals.Any(g => g.StudentId == targetStudentId && NormalizeProcedureText(g.ProcedureName) == normalizedProc))
        {
            return Conflict(new
            {
                message = targetStudentId.HasValue
                    ? "Já existe uma meta cadastrada para este aluno e procedimento nesta clínica e semestre."
                    : "Já existe uma meta geral cadastrada para este procedimento nesta clínica e semestre."
            });
        }

        try
        {
            var goal = AcademicGoal.Create(
                request.SemesterId,
                request.ClinicId,
                request.ProcedureName,
                request.RequiredCount,
                request.Description,
                targetStudentId);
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

        Guid? targetStudentId = request.StudentId.HasValue && request.StudentId.Value != Guid.Empty
            ? request.StudentId.Value
            : null;
        if (targetStudentId.HasValue)
        {
            var student = await _userRepository.GetByIdAsync(targetStudentId.Value);
            if (student == null || !student.IsActive)
                return BadRequest(new { message = "Aluno selecionado não encontrado ou inativo." });
            if (!IsStudentUser(student))
                return BadRequest(new { message = "A meta individual deve ser vinculada a um usuário com perfil de Aluno." });
        }

        var normalizedProc = NormalizeProcedureText(request.ProcedureName);
        var existingGoals = await _academicRepository.GetGoalsAsync(goal.SemesterId, goal.ClinicId);
        if (existingGoals.Any(g => g.Id != goal.Id && g.StudentId == targetStudentId && NormalizeProcedureText(g.ProcedureName) == normalizedProc))
        {
            return Conflict(new
            {
                message = targetStudentId.HasValue
                    ? "Já existe outra meta cadastrada para este aluno e procedimento nesta clínica e semestre."
                    : "Já existe outra meta geral cadastrada para este procedimento nesta clínica e semestre."
            });
        }

        try
        {
            goal.Update(request.ProcedureName, request.RequiredCount, request.Description, targetStudentId);
            await _academicRepository.UpdateGoalAsync(goal);
            var hydrated = await _academicRepository.GetGoalByIdAsync(goal.Id) ?? goal;
            return Ok(MapGoal(hydrated));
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

    private sealed class StudentProgressKey
    {
        public Guid StudentId { get; init; }
        public string StudentName { get; set; } = string.Empty;
        public Guid ClinicId { get; init; }
        public string ClinicName { get; set; } = string.Empty;
        public string ClassGroup { get; set; } = "Turma Única";
        public string? PairDisplayName { get; set; }
        public HashSet<string> PairDisplayNames { get; } = new(StringComparer.OrdinalIgnoreCase);
    }

    private static List<TreatmentItem> CollectValidatedCompletedItems(
        Guid clinicId,
        HashSet<Guid> directStudentIds,
        HashSet<string> pairDisplayNames,
        List<TreatmentPlan> allPlans,
        Dictionary<Guid, List<Evolution>> signedEvolutionsByPatient,
        Dictionary<Guid, Dictionary<Guid, HashSet<Guid>>> taggedClinicsByPatientItem,
        Dictionary<Guid, HashSet<Guid>> appointmentClinicsByPatient,
        bool isSingleClinicEnrollment,
        DateTime semesterStart,
        DateTime semesterEndInclusive)
    {
        var validatedCompletedItems = new List<TreatmentItem>();
        var seenItemIds = new HashSet<Guid>();

        foreach (var plan in allPlans)
        {
            var isPlanApproved = plan.Status == TreatmentPlanStatus.Approved
                || plan.Status == TreatmentPlanStatus.InProgress
                || plan.Status == TreatmentPlanStatus.Completed;
            var planApprovedInWindow = isPlanApproved
                && ((plan.ApprovedAt.HasValue && plan.ApprovedAt.Value >= semesterStart && plan.ApprovedAt.Value <= semesterEndInclusive)
                    || (!plan.ApprovedAt.HasValue && (plan.UpdatedAt ?? plan.CreatedAt) >= semesterStart && (plan.UpdatedAt ?? plan.CreatedAt) <= semesterEndInclusive));

            var isPlanOwned = directStudentIds.Contains(plan.CreatedByUserId) ||
                (!string.IsNullOrWhiteSpace(plan.ResponsiblePair) &&
                 pairDisplayNames.Contains(plan.ResponsiblePair.Trim()));

            signedEvolutionsByPatient.TryGetValue(plan.PatientId, out var patientSignedEvos);
            var matchedClinicSignedEvos = patientSignedEvos == null
                ? new List<Evolution>()
                : patientSignedEvos
                    .Where(e => e.ClinicId == clinicId &&
                                (directStudentIds.Contains(e.StudentId) ||
                                 (!string.IsNullOrWhiteSpace(e.ResponsiblePair) &&
                                  pairDisplayNames.Contains(e.ResponsiblePair.Trim()))))
                    .ToList();

            var canUseApprovedPlanWithoutEvo = planApprovedInWindow && isPlanOwned &&
                (isSingleClinicEnrollment ||
                 (appointmentClinicsByPatient.TryGetValue(plan.PatientId, out var apptClinics) &&
                  apptClinics.Contains(clinicId)));

            if (matchedClinicSignedEvos.Count == 0 && !canUseApprovedPlanWithoutEvo)
                continue;

            var taggedItemIds = new HashSet<Guid>();
            var hasUntaggedEvoInClinic = false;
            foreach (var evo in matchedClinicSignedEvos)
            {
                if (string.IsNullOrWhiteSpace(evo.Description))
                {
                    hasUntaggedEvoInClinic = true;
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
                    hasUntaggedEvoInClinic = true;
                }
            }

            taggedClinicsByPatientItem.TryGetValue(plan.PatientId, out var patientTaggedMap);

            foreach (var item in plan.Items)
            {
                if (item.Status == TreatmentItemStatus.Cancelled) continue;
                var itemTimestamp = item.UpdatedAt ?? item.CreatedAt;
                var inSemesterWindow = (itemTimestamp >= semesterStart && itemTimestamp <= semesterEndInclusive)
                    || planApprovedInWindow;
                if (!inSemesterWindow) continue;

                // 1) Correspondência explícita por [item:<id>] em evolução assinada por professor nesta clínica:
                // assim que o professor assina o procedimento/plano de tratamento, já conta como aprovado na meta.
                var isDirectlyTagged = taggedItemIds.Contains(item.Id);

                // Evita vazamento entre clínicas se o item foi explicitamente vinculado a outra clínica
                var taggedOnlyInOtherClinic = !isDirectlyTagged &&
                    patientTaggedMap != null &&
                    patientTaggedMap.TryGetValue(item.Id, out var clinicsForItem) &&
                    clinicsForItem.Count > 0 &&
                    !clinicsForItem.Contains(clinicId);

                // 2) Fallback para evoluções manuais sem tag [item:<id>]: quando o plano pertence ao aluno/dupla
                // e o item foi concluído ou o plano foi aprovado pelo professor.
                var isFallbackValidated = !taggedOnlyInOtherClinic &&
                    isPlanOwned &&
                    hasUntaggedEvoInClinic &&
                    (item.Status == TreatmentItemStatus.Completed || isPlanApproved);

                // 3) Plano de tratamento assinado/aprovado diretamente pelo professor sem evolução vinculada
                var isApprovedPlanValidated = !taggedOnlyInOtherClinic && canUseApprovedPlanWithoutEvo;

                if ((isDirectlyTagged || isFallbackValidated || isApprovedPlanValidated) && seenItemIds.Add(item.Id))
                {
                    validatedCompletedItems.Add(item);
                }
            }
        }

        return validatedCompletedItems;
    }

    private static (List<object> Items, int GoalsMet, double OverallPercent) EvaluateGoalsProgress(
        List<AcademicGoal> applicableGoals,
        List<TreatmentItem> validatedCompletedItems)
    {
        var normalizedCompletedNames = validatedCompletedItems
            .Select(i => NormalizeProcedureText(i.ProcedureName))
            .ToList();

        var goalItems = new List<object>();
        var goalsMet = 0;
        double percentSum = 0;

        foreach (var goal in applicableGoals)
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
                studentId = goal.StudentId,
                isIndividual = goal.StudentId.HasValue,
                requiredCount = goal.RequiredCount,
                completedCount,
                percent = pct,
                isMet = met
            });
        }

        var overallPercent = applicableGoals.Count > 0
            ? Math.Round(percentSum / applicableGoals.Count, 1)
            : 0.0;

        return (goalItems, goalsMet, overallPercent);
    }

    private static List<AcademicGoal> ResolveGoalsForStudent(List<AcademicGoal> goals, Guid clinicId, Guid studentId)
    {
        var studentGoals = goals
            .Where(g => g.ClinicId == clinicId && g.StudentId == studentId)
            .ToList();
        var overriddenProcedures = studentGoals
            .Select(g => NormalizeProcedureText(g.ProcedureName))
            .ToHashSet();
        var clinicWideGoals = goals
            .Where(g => g.ClinicId == clinicId &&
                        !g.StudentId.HasValue &&
                        !overriddenProcedures.Contains(NormalizeProcedureText(g.ProcedureName)))
            .ToList();

        return studentGoals
            .Concat(clinicWideGoals)
            .OrderBy(g => g.ProcedureName, StringComparer.OrdinalIgnoreCase)
            .ToList();
    }

    /// <summary>
    /// Painel de progresso das metas mínimas por semestre/disciplina:
    /// contabiliza EXCLUSIVAMENTE itens de plano de tratamento com Status == Completed
    /// vinculados a evoluções assinadas por professor (IsSignedByProfessor == true).
    /// Retorna tanto progresso consolidado por dupla (pairProgress) quanto individual por aluno (studentProgress).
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
                pairProgress = Array.Empty<object>(),
                studentProgress = Array.Empty<object>()
            });
        }

        var goals = (await _academicRepository.GetGoalsAsync(semester.Id, clinicId)).ToList();
        var pairs = (await _academicRepository.GetPairsAsync(semester.Id, clinicId, includeInactive: false)).ToList();

        var isSupervisor = PatientAccessGuard.IsSupervisorOrAdmin(User);
        var currentUserId = PatientAccessGuard.GetUserId(User);
        if (!isSupervisor)
        {
            pairs = pairs.Where(p => p.ContainsStudent(currentUserId)).ToList();
            goals = goals.Where(g => !g.StudentId.HasValue || g.StudentId.Value == currentUserId).ToList();
        }

        // Consolida a lista única de alunos vinculados (por clínica) a partir das duplas/matrículas e das metas individuais
        var studentEntriesMap = new Dictionary<(Guid ClinicId, Guid StudentId), StudentProgressKey>();
        void RegisterStudent(Guid cId, string cName, Guid sId, string sName, string classGroup, string? pairDisplayName)
        {
            if (sId == Guid.Empty) return;
            if (!isSupervisor && sId != currentUserId) return;

            var key = (cId, sId);
            if (!studentEntriesMap.TryGetValue(key, out var entry))
            {
                entry = new StudentProgressKey
                {
                    StudentId = sId,
                    StudentName = string.IsNullOrWhiteSpace(sName) ? "Aluno" : sName.Trim(),
                    ClinicId = cId,
                    ClinicName = cName,
                    ClassGroup = string.IsNullOrWhiteSpace(classGroup) ? "Turma Única" : classGroup.Trim(),
                    PairDisplayName = pairDisplayName
                };
                studentEntriesMap[key] = entry;
            }
            else
            {
                if (string.IsNullOrWhiteSpace(entry.StudentName) && !string.IsNullOrWhiteSpace(sName))
                    entry.StudentName = sName.Trim();
                if (string.IsNullOrWhiteSpace(entry.ClinicName) && !string.IsNullOrWhiteSpace(cName))
                    entry.ClinicName = cName;
                if (string.IsNullOrWhiteSpace(entry.PairDisplayName) && !string.IsNullOrWhiteSpace(pairDisplayName))
                    entry.PairDisplayName = pairDisplayName;
            }

            if (!string.IsNullOrWhiteSpace(pairDisplayName))
            {
                entry.PairDisplayNames.Add(pairDisplayName.Trim());
            }
        }

        foreach (var pair in pairs)
        {
            var clinicName = pair.Clinic?.Name ?? string.Empty;
            var isFormalPair = pair.StudentBId.HasValue && pair.StudentBId.Value != Guid.Empty;
            var pairLabel = isFormalPair ? pair.DisplayName : null;

            RegisterStudent(
                pair.ClinicId,
                clinicName,
                pair.StudentAId,
                pair.StudentA?.Name ?? pair.DisplayName,
                pair.ClassGroup,
                pairLabel);

            if (isFormalPair)
            {
                RegisterStudent(
                    pair.ClinicId,
                    clinicName,
                    pair.StudentBId!.Value,
                    pair.StudentB?.Name ?? pair.DisplayName,
                    pair.ClassGroup,
                    pairLabel);
            }
        }

        foreach (var goal in goals.Where(g => g.StudentId.HasValue))
        {
            RegisterStudent(
                goal.ClinicId,
                goal.Clinic?.Name ?? string.Empty,
                goal.StudentId!.Value,
                goal.Student?.Name ?? "Aluno",
                "Individual",
                null);
        }

        var studentEntries = studentEntriesMap.Values
            .OrderBy(e => e.ClinicName, StringComparer.OrdinalIgnoreCase)
            .ThenBy(e => e.StudentName, StringComparer.OrdinalIgnoreCase)
            .ToList();

        if ((pairs.Count == 0 && studentEntries.Count == 0) || goals.Count == 0)
        {
            return Ok(new
            {
                semester = MapSemester(semester),
                goals = goals.Select(MapGoal),
                pairProgress = pairs.Select(p =>
                {
                    var memberIds = new HashSet<Guid> { p.StudentAId };
                    if (p.StudentBId.HasValue && p.StudentBId.Value != Guid.Empty)
                        memberIds.Add(p.StudentBId.Value);
                    return new
                    {
                        pairId = p.Id,
                        displayName = p.DisplayName,
                        classGroup = p.ClassGroup,
                        clinicId = p.ClinicId,
                        clinicName = p.Clinic?.Name ?? string.Empty,
                        studentAId = p.StudentAId,
                        studentAName = p.StudentA?.Name ?? string.Empty,
                        studentBId = p.StudentBId,
                        studentBName = p.StudentB?.Name,
                        overallPercent = 0.0,
                        goalsMet = 0,
                        totalGoals = goals.Count(g => g.ClinicId == p.ClinicId && (!g.StudentId.HasValue || memberIds.Contains(g.StudentId.Value))),
                        validatedProceduresTotal = 0,
                        items = Array.Empty<object>()
                    };
                }),
                studentProgress = studentEntries.Select(s => new
                {
                    studentId = s.StudentId,
                    studentName = s.StudentName,
                    clinicId = s.ClinicId,
                    clinicName = s.ClinicName,
                    classGroup = s.ClassGroup,
                    pairDisplayName = s.PairDisplayName,
                    overallPercent = 0.0,
                    goalsMet = 0,
                    totalGoals = ResolveGoalsForStudent(goals, s.ClinicId, s.StudentId).Count,
                    validatedProceduresTotal = 0,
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

        // Coleta pacientes com itens não cancelados dentro do período do semestre (ou planos aprovados no semestre)
        var relevantPatientIds = allPlans
            .Where(pl =>
            {
                var planApprovedInWindow = (pl.Status == TreatmentPlanStatus.Approved
                    || pl.Status == TreatmentPlanStatus.InProgress
                    || pl.Status == TreatmentPlanStatus.Completed)
                    && ((pl.ApprovedAt.HasValue && pl.ApprovedAt.Value >= semester.StartDate && pl.ApprovedAt.Value <= semesterEndInclusive)
                        || (!pl.ApprovedAt.HasValue && (pl.UpdatedAt ?? pl.CreatedAt) >= semester.StartDate && (pl.UpdatedAt ?? pl.CreatedAt) <= semesterEndInclusive));

                return pl.Items.Any(i =>
                {
                    if (i.Status == TreatmentItemStatus.Cancelled) return false;
                    var ts = i.UpdatedAt ?? i.CreatedAt;
                    return planApprovedInWindow || (ts >= semester.StartDate && ts <= semesterEndInclusive);
                });
            })
            .Select(pl => pl.PatientId)
            .Distinct()
            .ToList();

        // Mapeia clínicas onde o paciente teve agendamentos no semestre (para atribuir planos aprovados sem evolução)
        var appointmentClinicsByPatient = new Dictionary<Guid, HashSet<Guid>>();
        if (relevantPatientIds.Count > 0)
        {
            var relevantSet = relevantPatientIds.ToHashSet();
            var semesterAppointments = await _appointmentRepository.GetByRangeAsync(semester.StartDate, semesterEndInclusive, clinicId);
            foreach (var appt in semesterAppointments)
            {
                if (!relevantSet.Contains(appt.PatientId) || appt.Status == AppointmentStatus.Cancelled)
                    continue;
                if (!appointmentClinicsByPatient.TryGetValue(appt.PatientId, out var clinicsSet))
                {
                    clinicsSet = new HashSet<Guid>();
                    appointmentClinicsByPatient[appt.PatientId] = clinicsSet;
                }
                clinicsSet.Add(appt.ClinicId);
            }
        }

        // Conta em quantas clínicas distintas cada aluno está matriculado no semestre (sem filtro de clínica)
        var allSemesterPairs = clinicId.HasValue
            ? (await _academicRepository.GetPairsAsync(semester.Id, null, includeInactive: false)).ToList()
            : pairs;
        var clinicsByStudent = new Dictionary<Guid, HashSet<Guid>>();
        void TrackStudentClinic(Guid sId, Guid cId)
        {
            if (sId == Guid.Empty) return;
            if (!clinicsByStudent.TryGetValue(sId, out var set))
            {
                set = new HashSet<Guid>();
                clinicsByStudent[sId] = set;
            }
            set.Add(cId);
        }
        foreach (var p in allSemesterPairs)
        {
            TrackStudentClinic(p.StudentAId, p.ClinicId);
            if (p.StudentBId.HasValue && p.StudentBId.Value != Guid.Empty)
                TrackStudentClinic(p.StudentBId.Value, p.ClinicId);
        }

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

            var pairNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);
            if (!string.IsNullOrWhiteSpace(pair.DisplayName))
                pairNames.Add(pair.DisplayName.Trim());

            var pairClinics = new HashSet<Guid>();
            foreach (var mid in memberIds)
            {
                if (clinicsByStudent.TryGetValue(mid, out var sClinics))
                {
                    foreach (var cid in sClinics) pairClinics.Add(cid);
                }
            }
            var isSingleClinicPair = pairClinics.Count <= 1;

            var clinicGoals = goals
                .Where(g => g.ClinicId == pair.ClinicId &&
                            (!g.StudentId.HasValue || memberIds.Contains(g.StudentId.Value)))
                .ToList();

            var validatedCompletedItems = CollectValidatedCompletedItems(
                pair.ClinicId,
                memberIds,
                pairNames,
                allPlans,
                signedEvolutionsByPatient,
                taggedClinicsByPatientItem,
                appointmentClinicsByPatient,
                isSingleClinicPair,
                semester.StartDate,
                semesterEndInclusive);

            var (goalItems, goalsMet, overallPercent) = EvaluateGoalsProgress(clinicGoals, validatedCompletedItems);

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

        var studentProgressRows = new List<object>();
        foreach (var studentEntry in studentEntries)
        {
            var applicableGoals = ResolveGoalsForStudent(goals, studentEntry.ClinicId, studentEntry.StudentId);
            var directIds = new HashSet<Guid> { studentEntry.StudentId };
            var isSingleClinicStudent = !clinicsByStudent.TryGetValue(studentEntry.StudentId, out var sClinics) || sClinics.Count <= 1;

            var validatedCompletedItems = CollectValidatedCompletedItems(
                studentEntry.ClinicId,
                directIds,
                studentEntry.PairDisplayNames,
                allPlans,
                signedEvolutionsByPatient,
                taggedClinicsByPatientItem,
                appointmentClinicsByPatient,
                isSingleClinicStudent,
                semester.StartDate,
                semesterEndInclusive);

            var (goalItems, goalsMet, overallPercent) = EvaluateGoalsProgress(applicableGoals, validatedCompletedItems);

            studentProgressRows.Add(new
            {
                studentId = studentEntry.StudentId,
                studentName = studentEntry.StudentName,
                clinicId = studentEntry.ClinicId,
                clinicName = studentEntry.ClinicName,
                classGroup = studentEntry.ClassGroup,
                pairDisplayName = studentEntry.PairDisplayName,
                overallPercent,
                goalsMet,
                totalGoals = applicableGoals.Count,
                validatedProceduresTotal = validatedCompletedItems.Count,
                items = goalItems
            });
        }

        return Ok(new
        {
            semester = MapSemester(semester),
            goals = goals.Select(MapGoal),
            pairProgress = progressRows,
            studentProgress = studentProgressRows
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
        studentId = g.StudentId,
        studentName = g.Student?.Name,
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
public record EnrollClinicStudentsRequest(
    Guid SemesterId,
    Guid ClinicId,
    string? ClassGroup,
    List<Guid> StudentIds);
public record SaveAcademicGoalRequest(
    Guid SemesterId,
    Guid ClinicId,
    string ProcedureName,
    int RequiredCount,
    string? Description = null,
    Guid? StudentId = null);
