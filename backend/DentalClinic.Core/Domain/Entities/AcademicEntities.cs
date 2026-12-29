using System;

namespace DentalClinic.Core.Domain.Entities;

/// <summary>
/// Representa um Semestre Letivo formal da clínica-escola (ex.: "2026.1").
/// </summary>
public sealed class AcademicSemester : Entity
{
    public string Name { get; private set; } = string.Empty;
    public DateTime StartDate { get; private set; }
    public DateTime EndDate { get; private set; }
    public bool IsActive { get; private set; }

    private AcademicSemester() { }

    public static AcademicSemester Create(string name, DateTime startDate, DateTime endDate, bool isActive = false)
    {
        var trimmed = name?.Trim() ?? string.Empty;
        if (trimmed.Length < 2 || trimmed.Length > 80)
            throw new InvalidOperationException("O nome do semestre letivo deve ter entre 2 e 80 caracteres.");

        var startUtc = NormalizeUtc(startDate);
        var endUtc = NormalizeUtc(endDate);
        if (endUtc <= startUtc)
            throw new InvalidOperationException("A data de término do semestre deve ser posterior à data de início.");

        return new AcademicSemester
        {
            Name = trimmed,
            StartDate = startUtc,
            EndDate = endUtc,
            IsActive = isActive
        };
    }

    public void Update(string name, DateTime startDate, DateTime endDate)
    {
        var trimmed = name?.Trim() ?? string.Empty;
        if (trimmed.Length < 2 || trimmed.Length > 80)
            throw new InvalidOperationException("O nome do semestre letivo deve ter entre 2 e 80 caracteres.");

        var startUtc = NormalizeUtc(startDate);
        var endUtc = NormalizeUtc(endDate);
        if (endUtc <= startUtc)
            throw new InvalidOperationException("A data de término do semestre deve ser posterior à data de início.");

        Name = trimmed;
        StartDate = startUtc;
        EndDate = endUtc;
        UpdatedAt = DateTime.UtcNow;
    }

    public void Activate()
    {
        IsActive = true;
        UpdatedAt = DateTime.UtcNow;
    }

    public void Deactivate()
    {
        IsActive = false;
        UpdatedAt = DateTime.UtcNow;
    }

    private static DateTime NormalizeUtc(DateTime dt) =>
        dt.Kind == DateTimeKind.Utc
            ? dt
            : dt.Kind == DateTimeKind.Local
                ? dt.ToUniversalTime()
                : DateTime.SpecifyKind(dt, DateTimeKind.Utc);
}

/// <summary>
/// Representa uma Dupla Acadêmica formal (Aluno A + opcional Aluno B) vinculada a um Semestre Letivo,
/// Clínica/Disciplina e Turma, padronizando relatórios e compartilhamento de acesso clínico horizontal.
/// </summary>
public sealed class StudentPair : Entity
{
    public Guid SemesterId { get; private set; }
    public AcademicSemester? Semester { get; private set; }

    public Guid ClinicId { get; private set; }
    public Clinic? Clinic { get; private set; }

    public string ClassGroup { get; private set; } = string.Empty;

    public Guid StudentAId { get; private set; }
    public User? StudentA { get; private set; }

    public Guid? StudentBId { get; private set; }
    public User? StudentB { get; private set; }

    public string DisplayName { get; private set; } = string.Empty;
    public bool IsActive { get; private set; } = true;

    private StudentPair() { }

    public static StudentPair Create(
        Guid semesterId,
        Guid clinicId,
        string classGroup,
        Guid studentAId,
        Guid? studentBId,
        string displayName)
    {
        if (semesterId == Guid.Empty)
            throw new InvalidOperationException("Semestre letivo inválido.");
        if (clinicId == Guid.Empty)
            throw new InvalidOperationException("Clínica/disciplina inválida.");
        if (studentAId == Guid.Empty)
            throw new InvalidOperationException("Aluno principal da dupla é obrigatório.");
        if (studentBId.HasValue && studentBId.Value == Guid.Empty)
            studentBId = null;
        if (studentBId.HasValue && studentBId.Value == studentAId)
            throw new InvalidOperationException("Os dois membros da dupla devem ser alunos distintos.");

        var normalizedGroup = string.IsNullOrWhiteSpace(classGroup) ? "Turma Única" : classGroup.Trim();
        if (normalizedGroup.Length > 80) normalizedGroup = normalizedGroup[..80];

        var normalizedDisplay = displayName?.Trim() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(normalizedDisplay))
            throw new InvalidOperationException("Nome de exibição da dupla é obrigatório.");
        if (normalizedDisplay.Length > 255) normalizedDisplay = normalizedDisplay[..255];

        return new StudentPair
        {
            SemesterId = semesterId,
            ClinicId = clinicId,
            ClassGroup = normalizedGroup,
            StudentAId = studentAId,
            StudentBId = studentBId,
            DisplayName = normalizedDisplay,
            IsActive = true
        };
    }

    public void Update(string classGroup, Guid studentAId, Guid? studentBId, string displayName, bool isActive)
    {
        if (studentAId == Guid.Empty)
            throw new InvalidOperationException("Aluno principal da dupla é obrigatório.");
        if (studentBId.HasValue && studentBId.Value == Guid.Empty)
            studentBId = null;
        if (studentBId.HasValue && studentBId.Value == studentAId)
            throw new InvalidOperationException("Os dois membros da dupla devem ser alunos distintos.");

        var normalizedGroup = string.IsNullOrWhiteSpace(classGroup) ? "Turma Única" : classGroup.Trim();
        if (normalizedGroup.Length > 80) normalizedGroup = normalizedGroup[..80];

        var normalizedDisplay = displayName?.Trim() ?? string.Empty;
        if (string.IsNullOrWhiteSpace(normalizedDisplay))
            throw new InvalidOperationException("Nome de exibição da dupla é obrigatório.");
        if (normalizedDisplay.Length > 255) normalizedDisplay = normalizedDisplay[..255];

        ClassGroup = normalizedGroup;
        StudentAId = studentAId;
        StudentBId = studentBId;
        DisplayName = normalizedDisplay;
        IsActive = isActive;
        UpdatedAt = DateTime.UtcNow;
    }

    public void Deactivate()
    {
        IsActive = false;
        UpdatedAt = DateTime.UtcNow;
    }

    public bool ContainsStudent(Guid studentId) =>
        studentId != Guid.Empty && (StudentAId == studentId || (StudentBId.HasValue && StudentBId.Value == studentId));
}

/// <summary>
/// Meta mínima de procedimentos concluídos e com evolução assinada exigidos por disciplina/clínica no semestre.
/// </summary>
public sealed class AcademicGoal : Entity
{
    public Guid SemesterId { get; private set; }
    public AcademicSemester? Semester { get; private set; }

    public Guid ClinicId { get; private set; }
    public Clinic? Clinic { get; private set; }

    /// <summary>
    /// Aluno específico dono desta meta (opcional; quando nulo representa meta geral da clínica).
    /// </summary>
    public Guid? StudentId { get; private set; }
    public User? Student { get; private set; }

    /// <summary>
    /// Nome do procedimento alvo (ou "*" para meta geral de qualquer procedimento concluído e assinado).
    /// </summary>
    public string ProcedureName { get; private set; } = string.Empty;
    public int RequiredCount { get; private set; }
    public string? Description { get; private set; }

    private AcademicGoal() { }

    public static AcademicGoal Create(
        Guid semesterId,
        Guid clinicId,
        string procedureName,
        int requiredCount,
        string? description = null,
        Guid? studentId = null)
    {
        if (semesterId == Guid.Empty)
            throw new InvalidOperationException("Semestre letivo inválido.");
        if (clinicId == Guid.Empty)
            throw new InvalidOperationException("Clínica/disciplina inválida.");

        var normalizedStudentId = studentId.HasValue && studentId.Value != Guid.Empty
            ? studentId
            : null;

        var normalizedProc = string.IsNullOrWhiteSpace(procedureName) ? "*" : procedureName.Trim();
        if (normalizedProc.Length > 200) normalizedProc = normalizedProc[..200];

        if (requiredCount < 1 || requiredCount > 500)
            throw new InvalidOperationException("A quantidade mínima exigida deve estar entre 1 e 500.");

        var cleanDesc = string.IsNullOrWhiteSpace(description) ? null : description.Trim();
        if (cleanDesc != null && cleanDesc.Length > 500) cleanDesc = cleanDesc[..500];

        return new AcademicGoal
        {
            SemesterId = semesterId,
            ClinicId = clinicId,
            StudentId = normalizedStudentId,
            ProcedureName = normalizedProc,
            RequiredCount = requiredCount,
            Description = cleanDesc
        };
    }

    public void Update(string procedureName, int requiredCount, string? description = null, Guid? studentId = null)
    {
        var normalizedProc = string.IsNullOrWhiteSpace(procedureName) ? "*" : procedureName.Trim();
        if (normalizedProc.Length > 200) normalizedProc = normalizedProc[..200];

        if (requiredCount < 1 || requiredCount > 500)
            throw new InvalidOperationException("A quantidade mínima exigida deve estar entre 1 e 500.");

        var cleanDesc = string.IsNullOrWhiteSpace(description) ? null : description.Trim();
        if (cleanDesc != null && cleanDesc.Length > 500) cleanDesc = cleanDesc[..500];

        StudentId = studentId.HasValue && studentId.Value != Guid.Empty ? studentId : null;
        ProcedureName = normalizedProc;
        RequiredCount = requiredCount;
        Description = cleanDesc;
        UpdatedAt = DateTime.UtcNow;
    }
}
