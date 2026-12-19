namespace DentalClinic.Core.Domain.ValueObjects;

// Nota: UserRole, UserStatus, PatientStatus e Specialty são definidos canonicamente
// em DentalClinic.Core.Domain.Entities para evitar ambiguidade e divergência numérica.


/// <summary>
/// Status de agendamento de consulta.
/// </summary>
public enum ScheduleStatus
{
    /// <summary>
    /// Slot disponível para agendamento.
    /// </summary>
    Available = 1,

    /// <summary>
    /// Slot agendado para um paciente.
    /// </summary>
    Scheduled = 2,

    /// <summary>
    /// Consulta foi concluída.
    /// </summary>
    Completed = 3,

    /// <summary>
    /// Consulta foi cancelada.
    /// </summary>
    Cancelled = 4,

    /// <summary>
    /// Slot foi bloqueado (férias, manutenção, etc).
    /// </summary>
    Blocked = 5
}

/// <summary>
/// Status de prontuário médico.
/// </summary>
public enum MedicalRecordStatus
{
    /// <summary>
    /// Prontuário em rascunho.
    /// </summary>
    Draft = 1,

    /// <summary>
    /// Prontuário aguardando revisão do professor.
    /// </summary>
    PendingReview = 2,

    /// <summary>
    /// Prontuário aprovado pelo professor.
    /// </summary>
    Approved = 3,

    /// <summary>
    /// Prontuário foi rejeitado e precisa de correções.
    /// </summary>
    Rejected = 4
}

/// <summary>
/// Tipo de auditoria registrada.
/// </summary>
public enum AuditLogType
{
    /// <summary>
    /// Login no sistema.
    /// </summary>
    Login = 1,

    /// <summary>
    /// Logout do sistema.
    /// </summary>
    Logout = 2,

    /// <summary>
    /// Criação de registro.
    /// </summary>
    Create = 3,

    /// <summary>
    /// Atualização de registro.
    /// </summary>
    Update = 4,

    /// <summary>
    /// Exclusão de registro.
    /// </summary>
    Delete = 5,

    /// <summary>
    /// Acesso a prontuário.
    /// </summary>
    AccessMedicalRecord = 6,

    /// <summary>
    /// Tentativa de login inválida.
    /// </summary>
    FailedLogin = 7,

    /// <summary>
    /// Alteração de permissões.
    /// </summary>
    PermissionChange = 8
}
