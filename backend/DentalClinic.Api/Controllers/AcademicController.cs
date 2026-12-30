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
    [Authorize(Roles = "Admin,Coordinator,Professor")]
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
    [Authorize(Roles = "Admin,Coordinator,Professor")]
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
    [Authorize(Roles = "Admin,Coordinator,Professor")]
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
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> DeleteSemester(Guid id)
    {
        var semester = await _academicRepository.GetSemesterByIdAsync(id);
        if (semester == null)
            return NotFound(new { message = "Semestre letivo não encontrado." });

        try
        {
            var semesterPairs = (await _academicRepository.GetPairsAsync(id, null, includeInactive: true)).ToList();
            foreach (var pair in semesterPairs)
            {
                await _academicRepository.DeletePairAsync(pair);
            }

            var semesterGoals = (await _academicRepository.GetGoalsAsync(id, null)).ToList();
            foreach (var goal in semesterGoals)
            {
                await _academicRepository.DeleteGoalAsync(goal);
            }

            await _academicRepository.DeleteSemesterAsync(semester);
            return NoContent();
        }
        catch (DbUpdateException)
        {
            return Conflict(new
            {
                message = "Não foi possível excluir o semestre letivo devido a uma restrição de integridade no banco de dados."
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

        var existingPairs = (await _academicRepository.GetPairsAsync(request.SemesterId, request.ClinicId, includeInactive: false)).ToList();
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

            // Ao formar uma dupla formal (Aluno A + Aluno B), mescla/remove eventuais vínculos
            // individuais anteriores desses dois alunos na mesma clínica e semestre para evitar duplicidade.
            if (studentB != null)
            {
                var redundantIndividuals = existingPairs
                    .Where(p => p.Id != pair.Id &&
                                (!p.StudentBId.HasValue || p.StudentBId.Value == Guid.Empty) &&
                                (p.StudentAId == request.StudentAId || p.StudentAId == studentB.Id))
                    .ToList();
                foreach (var oldInd in redundantIndividuals)
                {
                    await _academicRepository.DeletePairAsync(oldInd);
                }
            }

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

        List<StudentPair>? existingPairs = null;
        if (request.IsActive)
        {
            existingPairs = (await _academicRepository.GetPairsAsync(pair.SemesterId, pair.ClinicId, includeInactive: false)).ToList();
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

            if (request.IsActive && studentB != null && existingPairs != null)
            {
                var redundantIndividuals = existingPairs
                    .Where(p => p.Id != pair.Id &&
                                (!p.StudentBId.HasValue || p.StudentBId.Value == Guid.Empty) &&
                                (p.StudentAId == request.StudentAId || p.StudentAId == studentB.Id))
                    .ToList();
                foreach (var oldInd in redundantIndividuals)
                {
                    await _academicRepository.DeletePairAsync(oldInd);
                }
            }

            var hydrated = await _academicRepository.GetPairByIdAsync(pair.Id) ?? pair;
            return Ok(MapPair(hydrated));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
    }

    /// <summary>
    /// Separa uma dupla formal (Aluno A + Aluno B) em dois vínculos individuais na mesma clínica e semestre,
    /// preservando ambos os alunos matriculados.
    /// </summary>
    [HttpPost("pairs/{id}/split")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> SplitPair(Guid id)
    {
        var pair = await _academicRepository.GetPairByIdAsync(id);
        if (pair == null) return NotFound(new { message = "Dupla acadêmica não encontrada." });

        if (!pair.StudentBId.HasValue || pair.StudentBId.Value == Guid.Empty)
            return BadRequest(new { message = "Este vínculo já é individual." });

        var studentBId = pair.StudentBId.Value;
        var studentA = pair.StudentA ?? await _userRepository.GetByIdAsync(pair.StudentAId);
        var studentB = pair.StudentB ?? await _userRepository.GetByIdAsync(studentBId);
        var nameA = !string.IsNullOrWhiteSpace(studentA?.Name) ? studentA!.Name.Trim() : "Aluno A";
        var nameB = !string.IsNullOrWhiteSpace(studentB?.Name) ? studentB!.Name.Trim() : "Aluno B";

        var existingPairs = (await _academicRepository.GetPairsAsync(pair.SemesterId, pair.ClinicId, includeInactive: false)).ToList();

        pair.Update(pair.ClassGroup, pair.StudentAId, null, nameA, pair.IsActive);
        await _academicRepository.UpdatePairAsync(pair);
        var hydratedA = await _academicRepository.GetPairByIdAsync(pair.Id) ?? pair;

        var resultPairs = new List<StudentPair> { hydratedA };
        var hasIndividualB = existingPairs.Any(p =>
            p.Id != pair.Id &&
            (!p.StudentBId.HasValue || p.StudentBId.Value == Guid.Empty) &&
            p.StudentAId == studentBId);

        if (!hasIndividualB)
        {
            var individualB = StudentPair.Create(
                pair.SemesterId,
                pair.ClinicId,
                pair.ClassGroup,
                studentBId,
                null,
                nameB);
            await _academicRepository.AddPairAsync(individualB);
            var hydratedB = await _academicRepository.GetPairByIdAsync(individualB.Id) ?? individualB;
            resultPairs.Add(hydratedB);
        }

        return Ok(new
        {
            message = "Dupla separada em vínculos individuais com sucesso.",
            pairs = resultPairs.Select(MapPair)
        });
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

    /// <summary>
    /// Remove todos os vínculos de alunos/duplas (e eventuais metas legadas) de um semestre
    /// ou de uma clínica específica dentro do semestre.
    /// </summary>
    [HttpDelete("pairs/clear")]
    [Authorize(Roles = "Admin,Coordinator,Professor")]
    public async Task<IActionResult> ClearPairs(
        [FromQuery] Guid semesterId,
        [FromQuery] Guid? clinicId = null)
    {
        if (semesterId == Guid.Empty)
            return BadRequest(new { message = "Informe o semestre letivo." });

        var semester = await _academicRepository.GetSemesterByIdAsync(semesterId);
        if (semester == null)
            return NotFound(new { message = "Semestre letivo não encontrado." });

        var targetPairs = (await _academicRepository.GetPairsAsync(semesterId, clinicId, includeInactive: true)).ToList();
        foreach (var p in targetPairs)
        {
            await _academicRepository.DeletePairAsync(p);
        }

        var targetGoals = (await _academicRepository.GetGoalsAsync(semesterId, clinicId)).ToList();
        foreach (var g in targetGoals)
        {
            await _academicRepository.DeleteGoalAsync(g);
        }

        return Ok(new
        {
            removedPairsCount = targetPairs.Count,
            removedGoalsCount = targetGoals.Count,
            message = targetPairs.Count > 0 || targetGoals.Count > 0
                ? $"Todos os vínculos removidos com sucesso ({targetPairs.Count} vínculo(s))."
                : "Nenhum vínculo encontrado para o filtro selecionado."
        });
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
        public string? PartnerName { get; set; }
        public HashSet<Guid> SharedMemberIds { get; } = new();
        public HashSet<string> PairDisplayNames { get; } = new(StringComparer.OrdinalIgnoreCase);
    }

    private sealed record ValidatedProcedureRecord(
        TreatmentItem Item,
        Guid PatientId,
        string? PatientName,
        string Observation,
        string Description,
        string? SignedByProfessorName,
        Guid? PerformedByStudentId,
        string? PerformedByStudentName,
        string? ResponsiblePair,
        DateTime? SignedAt,
        DateTime PerformedAt);

    private static string StripItemTag(string? text)
    {
        if (string.IsNullOrWhiteSpace(text)) return string.Empty;
        return Regex.Replace(text, @"\s*\[item:[0-9a-fA-F\-]{8,36}\]\s*", " ", RegexOptions.IgnoreCase).Trim();
    }

    private static (string Observation, string Description) BuildProcedureObservationAndDescription(
        TreatmentItem item,
        Evolution? matchedEvo,
        TreatmentPlan plan)
    {
        var obs = item.Observation?.Trim() ?? string.Empty;
        var evoDesc = StripItemTag(matchedEvo?.Description);

        // Extrai a observação clínica limpa (sem repetir o cabeçalho "<Procedimento> • Dente X — " gerado automaticamente)
        string cleanedEvoObs = evoDesc;
        if (!string.IsNullOrEmpty(evoDesc) && !string.IsNullOrWhiteSpace(item.ProcedureName))
        {
            var procName = item.ProcedureName.Trim();
            if (evoDesc.StartsWith(procName, StringComparison.OrdinalIgnoreCase))
            {
                var sepIdx = evoDesc.IndexOf('—');
                if (sepIdx >= 0 && sepIdx + 1 < evoDesc.Length)
                {
                    cleanedEvoObs = evoDesc[(sepIdx + 1)..].Trim();
                }
                else
                {
                    // Se o texto da evolução for apenas "<Procedimento>" ou "<Procedimento> • Dente N", não repete como observação
                    var remainder = evoDesc[procName.Length..].Trim();
                    if (string.IsNullOrEmpty(remainder) ||
                        Regex.IsMatch(remainder, @"^[•\-–]\s*Dente\s+\d+$", RegexOptions.IgnoreCase))
                    {
                        cleanedEvoObs = string.Empty;
                    }
                }
            }
        }

        if (!string.IsNullOrEmpty(obs))
        {
            var description = !string.IsNullOrEmpty(cleanedEvoObs) &&
                              !cleanedEvoObs.Contains(obs, StringComparison.OrdinalIgnoreCase) &&
                              !obs.Contains(cleanedEvoObs, StringComparison.OrdinalIgnoreCase)
                ? $"{obs} — {cleanedEvoObs}"
                : obs;
            return (obs, description);
        }

        if (!string.IsNullOrEmpty(cleanedEvoObs))
            return (cleanedEvoObs, cleanedEvoObs);

        if (!string.IsNullOrEmpty(evoDesc))
            return (string.Empty, evoDesc);

        var planDesc = plan.Description?.Trim() ?? string.Empty;
        return (string.Empty, planDesc);
    }

    private static int CountDistinctPatientDayAttendances(List<ValidatedProcedureRecord> records)
    {
        if (records.Count == 0) return 0;
        var seen = new HashSet<(Guid PatientId, DateTime BrazilDate)>();
        foreach (var r in records)
        {
            var ts = r.PerformedAt != default ? r.PerformedAt : (r.SignedAt ?? DateTime.UtcNow);
            var brazilDate = BrazilTimeHelper.ToBrazilTime(ts).Date;
            seen.Add((r.PatientId, brazilDate));
        }
        return seen.Count;
    }

    private static List<ValidatedProcedureRecord> CollectValidatedCompletedItems(
        Guid clinicId,
        HashSet<Guid> directStudentIds,
        HashSet<string> pairDisplayNames,
        List<TreatmentPlan> allPlans,
        Dictionary<Guid, List<Evolution>> signedEvolutionsByPatient,
        Dictionary<Guid, Dictionary<Guid, HashSet<Guid>>> taggedClinicsByPatientItem,
        Dictionary<Guid, Dictionary<Guid, HashSet<Guid>>> taggedStudentsByPatientItem,
        Dictionary<Guid, HashSet<Guid>> appointmentClinicsByPatient,
        Dictionary<Guid, string> userNamesById,
        bool isSingleClinicEnrollment,
        DateTime semesterStart,
        DateTime semesterEndInclusive)
    {
        var validatedCompletedItems = new List<ValidatedProcedureRecord>();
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
                (pairDisplayNames.Count > 0 &&
                 !string.IsNullOrWhiteSpace(plan.ResponsiblePair) &&
                 pairDisplayNames.Contains(plan.ResponsiblePair.Trim()));

            signedEvolutionsByPatient.TryGetValue(plan.PatientId, out var patientSignedEvos);
            var matchedClinicSignedEvos = patientSignedEvos == null
                ? new List<Evolution>()
                : patientSignedEvos
                    .Where(e => e.ClinicId == clinicId &&
                                (directStudentIds.Contains(e.StudentId) ||
                                 (pairDisplayNames.Count > 0 &&
                                  !string.IsNullOrWhiteSpace(e.ResponsiblePair) &&
                                  pairDisplayNames.Contains(e.ResponsiblePair.Trim())) ||
                                 (e.StudentId == Guid.Empty && isPlanOwned)))
                    .ToList();

            var canUseApprovedPlanWithoutEvo = planApprovedInWindow && isPlanOwned &&
                (isSingleClinicEnrollment ||
                 (appointmentClinicsByPatient.TryGetValue(plan.PatientId, out var apptClinics) &&
                  apptClinics.Contains(clinicId)));

            if (matchedClinicSignedEvos.Count == 0 && !canUseApprovedPlanWithoutEvo)
                continue;

            var taggedEvoByItemId = new Dictionary<Guid, Evolution>();
            Evolution? latestUntaggedEvo = null;
            foreach (var evo in matchedClinicSignedEvos)
            {
                if (string.IsNullOrWhiteSpace(evo.Description))
                {
                    latestUntaggedEvo ??= evo;
                    continue;
                }
                var matches = ItemTagRegex.Matches(evo.Description);
                var matchedAnyValidGuid = false;
                foreach (Match m in matches)
                {
                    if (Guid.TryParse(m.Groups[1].Value, out var taggedId))
                    {
                        taggedEvoByItemId.TryAdd(taggedId, evo);
                        matchedAnyValidGuid = true;
                    }
                }
                if (!matchedAnyValidGuid)
                {
                    latestUntaggedEvo ??= evo;
                }
            }

            var hasUntaggedEvoInClinic = latestUntaggedEvo != null;
            taggedClinicsByPatientItem.TryGetValue(plan.PatientId, out var patientTaggedMap);
            taggedStudentsByPatientItem.TryGetValue(plan.PatientId, out var patientTaggedStudentsMap);

            foreach (var item in plan.Items)
            {
                if (item.Status == TreatmentItemStatus.Cancelled) continue;

                // 1) Correspondência explícita por [item:<id>] em evolução assinada por professor nesta clínica
                // (a evolução assinada já está filtrada dentro da janela do semestre):
                // a assinatura do professor é o único requisito para contabilizar na produção do responsável.
                var isDirectlyTagged = taggedEvoByItemId.TryGetValue(item.Id, out var directEvo);

                var itemTimestamp = item.UpdatedAt ?? item.CreatedAt;
                var inSemesterWindow = isDirectlyTagged
                    || (itemTimestamp >= semesterStart && itemTimestamp <= semesterEndInclusive)
                    || planApprovedInWindow;
                if (!inSemesterWindow) continue;

                // Evita vazamento entre clínicas se o item foi explicitamente vinculado a outra clínica
                var taggedOnlyInOtherClinic = !isDirectlyTagged &&
                    patientTaggedMap != null &&
                    patientTaggedMap.TryGetValue(item.Id, out var clinicsForItem) &&
                    clinicsForItem.Count > 0 &&
                    !clinicsForItem.Contains(clinicId);

                // Evita vazamento entre alunos/parceiros se o item já possui evolução assinada atribuída a outro responsável
                var taggedOnlyToOtherStudent = !isDirectlyTagged &&
                    patientTaggedStudentsMap != null &&
                    patientTaggedStudentsMap.TryGetValue(item.Id, out var studentsForItem) &&
                    studentsForItem.Count > 0 &&
                    !studentsForItem.Any(sid => directStudentIds.Contains(sid));

                // 2) Fallback para evoluções manuais sem tag [item:<id>]: quando o plano pertence ao responsável
                // e o item foi concluído ou o plano foi aprovado pelo professor.
                var isFallbackValidated = !taggedOnlyInOtherClinic &&
                    !taggedOnlyToOtherStudent &&
                    isPlanOwned &&
                    hasUntaggedEvoInClinic &&
                    (item.Status == TreatmentItemStatus.Completed || isPlanApproved);

                // 3) Plano de tratamento assinado/aprovado diretamente pelo professor sem evolução vinculada
                var isApprovedPlanValidated = !taggedOnlyInOtherClinic &&
                    !taggedOnlyToOtherStudent &&
                    canUseApprovedPlanWithoutEvo;

                if ((isDirectlyTagged || isFallbackValidated || isApprovedPlanValidated) && seenItemIds.Add(item.Id))
                {
                    var matchedEvo = directEvo ?? (isFallbackValidated ? latestUntaggedEvo : null);
                    var (observation, description) = BuildProcedureObservationAndDescription(item, matchedEvo, plan);
                    var authorId = matchedEvo?.StudentId ?? plan.CreatedByUserId;
                    string? authorName = matchedEvo?.Student?.Name;
                    if (string.IsNullOrWhiteSpace(authorName) && authorId != Guid.Empty)
                    {
                        userNamesById.TryGetValue(authorId, out authorName);
                    }
                    var responsiblePair = !string.IsNullOrWhiteSpace(matchedEvo?.ResponsiblePair)
                        ? matchedEvo!.ResponsiblePair!.Trim()
                        : (!string.IsNullOrWhiteSpace(plan.ResponsiblePair) ? plan.ResponsiblePair!.Trim() : null);

                    validatedCompletedItems.Add(new ValidatedProcedureRecord(
                        Item: item,
                        PatientId: plan.PatientId,
                        PatientName: plan.Patient?.FullName,
                        Observation: observation,
                        Description: description,
                        SignedByProfessorName: matchedEvo?.Professor?.Name,
                        PerformedByStudentId: authorId != Guid.Empty ? authorId : null,
                        PerformedByStudentName: !string.IsNullOrWhiteSpace(authorName) ? authorName.Trim() : null,
                        ResponsiblePair: responsiblePair,
                        SignedAt: matchedEvo?.SignedAt ?? plan.ApprovedAt,
                        PerformedAt: matchedEvo?.CreatedAt ?? itemTimestamp));
                }
            }
        }

        return validatedCompletedItems;
    }

    private static readonly HashSet<string> ProcedureStopWords = new(StringComparer.Ordinal)
    {
        "de", "da", "do", "dos", "das", "em", "no", "na", "nos", "nas",
        "para", "com", "por", "e", "a", "o", "as", "os", "um", "uma",
        "tratamento", "procedimento", "simples", "geral"
    };

    private static readonly string[][] DentalSynonymGroups =
    {
        new[] { "endodont", "canal" },
        new[] { "exodont", "extracao", "extrair" },
        new[] { "profilax", "limpeza" },
        new[] { "restaurac", "resina", "restaurad" },
        new[] { "periodont", "raspagem" },
        new[] { "ppr", "parcial removivel" },
        new[] { "protese total", "dentadura" },
        new[] { "radiograf", "raio x", "raiox", "periapical" },
        new[] { "fluor", "fluorterapia" }
    };

    private static List<string> ExtractSignificantTokens(string normalizedText)
    {
        return Regex.Split(normalizedText, @"[^a-z0-9]+")
            .Where(t => t.Length >= 3 && !ProcedureStopWords.Contains(t))
            .ToList();
    }

    private static bool TokensMatch(string tokenA, string tokenB)
    {
        if (tokenA == tokenB) return true;
        if (tokenA.Length >= 4 && tokenB.Length >= 4 &&
            (tokenA.StartsWith(tokenB, StringComparison.Ordinal) ||
             tokenB.StartsWith(tokenA, StringComparison.Ordinal)))
            return true;

        // Prefixo radical comum de pelo menos 5 caracteres (ex.: "endodontia" <-> "endodontico", "periodontia" <-> "periodontal")
        if (tokenA.Length >= 5 && tokenB.Length >= 5)
        {
            var common = 0;
            var max = Math.Min(tokenA.Length, tokenB.Length);
            while (common < max && tokenA[common] == tokenB[common]) common++;
            if (common >= 5) return true;
        }
        return false;
    }

    private static bool ProcedureMatchesGoal(string completedProcNormalized, string goalProcRaw)
    {
        if (string.IsNullOrWhiteSpace(goalProcRaw)) return false;
        if (goalProcRaw.Trim() == "*") return true;

        var normalizedGoalProc = NormalizeProcedureText(goalProcRaw);
        if (string.IsNullOrEmpty(completedProcNormalized) || string.IsNullOrEmpty(normalizedGoalProc))
            return false;

        // 1) Correspondência direta ou por substring (ex.: "restauracao" em "restauracao de resina")
        if (completedProcNormalized.Contains(normalizedGoalProc, StringComparison.Ordinal) ||
            normalizedGoalProc.Contains(completedProcNormalized, StringComparison.Ordinal))
            return true;

        // 2) Correspondência por sinônimos clínicos odontológicos (ex.: "endodontia" <-> "tratamento endodontico (canal)")
        foreach (var group in DentalSynonymGroups)
        {
            var goalInGroup = group.Any(term => normalizedGoalProc.Contains(term, StringComparison.Ordinal));
            var completedInGroup = group.Any(term => completedProcNormalized.Contains(term, StringComparison.Ordinal));
            if (goalInGroup && completedInGroup)
                return true;
        }

        // 3) Correspondência por radicais de palavras significativas
        var goalTokens = ExtractSignificantTokens(normalizedGoalProc);
        var completedTokens = ExtractSignificantTokens(completedProcNormalized);
        if (goalTokens.Count > 0 && completedTokens.Count > 0)
        {
            if (goalTokens.All(gt => completedTokens.Any(ct => TokensMatch(gt, ct))))
                return true;
            if (completedTokens.All(ct => goalTokens.Any(gt => TokensMatch(gt, ct))))
                return true;
        }

        return false;
    }

    private static (List<object> Items, int GoalsMet, double OverallPercent) EvaluateGoalsProgress(
        List<AcademicGoal> applicableGoals,
        List<ValidatedProcedureRecord> validatedCompletedItems)
    {
        var normalizedCompletedNames = validatedCompletedItems
            .Select(v => NormalizeProcedureText(v.Item.ProcedureName))
            .ToList();

        var goalItems = new List<object>();
        var goalsMet = 0;
        double percentSum = 0;

        foreach (var goal in applicableGoals)
        {
            var completedCount = goal.ProcedureName.Trim() == "*"
                ? validatedCompletedItems.Count
                : normalizedCompletedNames.Count(procNorm => ProcedureMatchesGoal(procNorm, goal.ProcedureName));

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
        var userNamesById = new Dictionary<Guid, string>();
        void TrackUserName(Guid uId, string? name)
        {
            if (uId != Guid.Empty && !string.IsNullOrWhiteSpace(name))
            {
                userNamesById.TryAdd(uId, name.Trim());
            }
        }

        void RegisterStudent(
            Guid cId,
            string cName,
            Guid sId,
            string sName,
            string classGroup,
            string? pairDisplayName,
            Guid? partnerId = null,
            string? partnerName = null)
        {
            if (sId == Guid.Empty) return;
            TrackUserName(sId, sName);
            if (partnerId.HasValue && partnerId.Value != Guid.Empty)
            {
                TrackUserName(partnerId.Value, partnerName);
            }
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
                    PairDisplayName = pairDisplayName,
                    PartnerName = !string.IsNullOrWhiteSpace(partnerName) ? partnerName.Trim() : null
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
                if (string.IsNullOrWhiteSpace(entry.PartnerName) && !string.IsNullOrWhiteSpace(partnerName))
                    entry.PartnerName = partnerName.Trim();
            }

            entry.SharedMemberIds.Add(sId);
            if (partnerId.HasValue && partnerId.Value != Guid.Empty)
            {
                // Produção compartilhada: procedimentos assinados de qualquer integrante da dupla
                // nesta clínica/semestre contam para ambos os alunos da dupla.
                entry.SharedMemberIds.Add(partnerId.Value);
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
            var nameA = pair.StudentA?.Name ?? pair.DisplayName;
            var nameB = pair.StudentB?.Name;

            RegisterStudent(
                pair.ClinicId,
                clinicName,
                pair.StudentAId,
                nameA,
                pair.ClassGroup,
                pairLabel,
                partnerId: isFormalPair ? pair.StudentBId : null,
                partnerName: isFormalPair ? nameB : null);

            if (isFormalPair)
            {
                RegisterStudent(
                    pair.ClinicId,
                    clinicName,
                    pair.StudentBId!.Value,
                    nameB ?? pair.DisplayName,
                    pair.ClassGroup,
                    pairLabel,
                    partnerId: pair.StudentAId,
                    partnerName: nameA);
            }
        }

        var studentEntries = studentEntriesMap.Values
            .OrderBy(e => e.ClinicName, StringComparer.OrdinalIgnoreCase)
            .ThenBy(e => e.StudentName, StringComparer.OrdinalIgnoreCase)
            .ToList();

        if (pairs.Count == 0 && studentEntries.Count == 0)
        {
            return Ok(new
            {
                semester = MapSemester(semester),
                goals = goals.Select(MapGoal),
                pairProgress = Array.Empty<object>(),
                studentProgress = Array.Empty<object>()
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

        // Coleta pacientes com ao menos um item não cancelado (a filtragem de janela do semestre ocorre por item, aprovação ou assinatura da evolução)
        var relevantPatientIds = allPlans
            .Where(pl => pl.Items.Any(i => i.Status != TreatmentItemStatus.Cancelled))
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
        // (considera tanto CreatedAt quanto SignedAt dentro da janela do semestre, mantendo todas as clínicas do paciente
        // para detectar tags [item:<id>] pertencentes a outra clínica)
        var signedEvolutionsByPatient = new Dictionary<Guid, List<Evolution>>();
        var taggedClinicsByPatientItem = new Dictionary<Guid, Dictionary<Guid, HashSet<Guid>>>();
        var taggedStudentsByPatientItem = new Dictionary<Guid, Dictionary<Guid, HashSet<Guid>>>();
        foreach (var pid in relevantPatientIds)
        {
            var evos = (await _prontuarioRepository.GetEvolutionHistoryAsync(pid))
                .Where(e => e.IsSignedByProfessor &&
                            ((e.CreatedAt >= semester.StartDate && e.CreatedAt <= semesterEndInclusive) ||
                             (e.SignedAt.HasValue && e.SignedAt.Value >= semester.StartDate && e.SignedAt.Value <= semesterEndInclusive)))
                .ToList();
            if (evos.Count > 0)
            {
                signedEvolutionsByPatient[pid] = evos;
                var itemMap = new Dictionary<Guid, HashSet<Guid>>();
                var itemStudentsMap = new Dictionary<Guid, HashSet<Guid>>();
                foreach (var evo in evos)
                {
                    TrackUserName(evo.StudentId, evo.Student?.Name);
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

                            if (evo.StudentId != Guid.Empty)
                            {
                                if (!itemStudentsMap.TryGetValue(taggedId, out var studentsForItem))
                                {
                                    studentsForItem = new HashSet<Guid>();
                                    itemStudentsMap[taggedId] = studentsForItem;
                                }
                                studentsForItem.Add(evo.StudentId);
                            }
                        }
                    }
                }
                taggedClinicsByPatientItem[pid] = itemMap;
                taggedStudentsByPatientItem[pid] = itemStudentsMap;
            }
        }

        static object MapCompletedProcedure(
            ValidatedProcedureRecord v,
            string? defaultPairDisplayName)
        {
            var effectivePair = !string.IsNullOrWhiteSpace(v.ResponsiblePair)
                ? v.ResponsiblePair
                : defaultPairDisplayName;

            return new
            {
                itemId = v.Item.Id,
                patientId = v.PatientId,
                procedureName = v.Item.ProcedureName,
                toothNumber = v.Item.ToothNumber,
                observation = v.Observation,
                description = v.Description,
                patientName = v.PatientName,
                signedByProfessorName = v.SignedByProfessorName,
                performedByStudentId = v.PerformedByStudentId,
                performedByStudentName = v.PerformedByStudentName,
                responsiblePair = effectivePair,
                isSharedFromPair = false,
                signedAt = v.SignedAt,
                performedAt = v.PerformedAt
            };
        }

        // Produção estritamente individual por responsável (sem compartilhamento entre integrantes de dupla):
        // cada paciente atendido pelo responsável em um dia civil (horário de Brasília) conta como 1 atendimento.
        var studentProgressRows = new List<object>();
        var studentAttendancesByKey = new Dictionary<(Guid StudentId, Guid ClinicId), int>();
        var emptyPairNames = new HashSet<string>(StringComparer.OrdinalIgnoreCase);

        foreach (var studentEntry in studentEntries)
        {
            var applicableGoals = ResolveGoalsForStudent(goals, studentEntry.ClinicId, studentEntry.StudentId);
            var memberIds = new HashSet<Guid> { studentEntry.StudentId };
            var isSingleClinicStudent = !clinicsByStudent.TryGetValue(studentEntry.StudentId, out var sClinics)
                || sClinics.Count <= 1;

            var validatedCompletedItems = CollectValidatedCompletedItems(
                studentEntry.ClinicId,
                memberIds,
                emptyPairNames,
                allPlans,
                signedEvolutionsByPatient,
                taggedClinicsByPatientItem,
                taggedStudentsByPatientItem,
                appointmentClinicsByPatient,
                userNamesById,
                isSingleClinicStudent,
                semester.StartDate,
                semesterEndInclusive);

            var attendancesTotal = CountDistinctPatientDayAttendances(validatedCompletedItems);
            studentAttendancesByKey[(studentEntry.StudentId, studentEntry.ClinicId)] = attendancesTotal;

            var (goalItems, goalsMet, overallPercent) = EvaluateGoalsProgress(applicableGoals, validatedCompletedItems);

            studentProgressRows.Add(new
            {
                studentId = studentEntry.StudentId,
                studentName = studentEntry.StudentName,
                clinicId = studentEntry.ClinicId,
                clinicName = studentEntry.ClinicName,
                classGroup = studentEntry.ClassGroup,
                pairDisplayName = studentEntry.PairDisplayName,
                partnerName = studentEntry.PartnerName,
                overallPercent,
                goalsMet,
                totalGoals = applicableGoals.Count,
                attendancesTotal,
                validatedProceduresTotal = validatedCompletedItems.Count,
                items = goalItems,
                completedProcedures = validatedCompletedItems
                    .OrderByDescending(v => v.SignedAt ?? v.PerformedAt)
                    .Select(v => MapCompletedProcedure(v, studentEntry.PairDisplayName))
                    .ToList()
            });
        }

        var progressRows = new List<object>();
        foreach (var pair in pairs)
        {
            var memberIds = new HashSet<Guid> { pair.StudentAId };
            var isFormalPair = pair.StudentBId.HasValue && pair.StudentBId.Value != Guid.Empty;
            if (isFormalPair)
                memberIds.Add(pair.StudentBId!.Value);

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
                emptyPairNames,
                allPlans,
                signedEvolutionsByPatient,
                taggedClinicsByPatientItem,
                taggedStudentsByPatientItem,
                appointmentClinicsByPatient,
                userNamesById,
                isSingleClinicPair,
                semester.StartDate,
                semesterEndInclusive);

            var (goalItems, goalsMet, overallPercent) = EvaluateGoalsProgress(clinicGoals, validatedCompletedItems);
            studentAttendancesByKey.TryGetValue((pair.StudentAId, pair.ClinicId), out var studentAAttendances);
            int? studentBAttendances = null;
            if (isFormalPair)
            {
                studentAttendancesByKey.TryGetValue((pair.StudentBId!.Value, pair.ClinicId), out var bCount);
                studentBAttendances = bCount;
            }

            progressRows.Add(new
            {
                pairId = pair.Id,
                displayName = pair.DisplayName,
                classGroup = pair.ClassGroup,
                clinicId = pair.ClinicId,
                clinicName = pair.Clinic?.Name ?? string.Empty,
                studentAId = pair.StudentAId,
                studentAName = pair.StudentA?.Name ?? string.Empty,
                studentAAttendancesTotal = studentAAttendances,
                studentBId = pair.StudentBId,
                studentBName = pair.StudentB?.Name,
                studentBAttendancesTotal = studentBAttendances,
                overallPercent,
                goalsMet,
                totalGoals = clinicGoals.Count,
                attendancesTotal = CountDistinctPatientDayAttendances(validatedCompletedItems),
                validatedProceduresTotal = validatedCompletedItems.Count,
                items = goalItems,
                completedProcedures = validatedCompletedItems
                    .OrderByDescending(v => v.SignedAt ?? v.PerformedAt)
                    .Select(v => MapCompletedProcedure(v, isFormalPair ? pair.DisplayName : null))
                    .ToList()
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
