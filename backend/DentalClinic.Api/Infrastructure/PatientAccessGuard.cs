using System.Security.Claims;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;

namespace DentalClinic.Api.Infrastructure;

/// <summary>
/// Helper centralizado para controle de acesso horizontal de alunos (CRIT-05):
/// - Admin, Coordinator e Professor têm acesso assistencial/supervisão amplo.
/// - Student só acessa pacientes vinculados a ele (agendamento ativo/concluído, evolução ou plano de tratamento).
/// </summary>
public static class PatientAccessGuard
{
    public static bool IsAdminOrCoordinator(ClaimsPrincipal? user) =>
        user?.Identity?.IsAuthenticated == true &&
        (user.IsInRole("Admin") || user.IsInRole("Coordinator"));

    public static bool IsSupervisorOrAdmin(ClaimsPrincipal? user) =>
        user?.Identity?.IsAuthenticated == true &&
        (user.IsInRole("Admin") || user.IsInRole("Coordinator") || user.IsInRole("Professor"));

    public static bool IsClinicalRole(ClaimsPrincipal? user) =>
        IsSupervisorOrAdmin(user) ||
        (user?.Identity?.IsAuthenticated == true && user.IsInRole("Student"));

    public static bool IsAdministrativeRole(ClaimsPrincipal? user) =>
        user?.Identity?.IsAuthenticated == true &&
        (user.IsInRole("Receptionist") || user.IsInRole("Secretary"));

    public static Guid GetUserId(ClaimsPrincipal? user)
    {
        var raw = user?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        return Guid.TryParse(raw, out var id) ? id : Guid.Empty;
    }

    public static bool IsGrantingAppointmentStatus(AppointmentStatus status) =>
        status != AppointmentStatus.Cancelled &&
        status != AppointmentStatus.NoShow &&
        status != AppointmentStatus.Missed;

    public static async Task<bool> CanAccessPatientClinicallyAsync(
        ClaimsPrincipal? user,
        Guid patientId,
        IAppointmentRepository? appointmentRepository,
        IProntuarioRepository? prontuarioRepository,
        ITreatmentPlanRepository? treatmentPlanRepository,
        IPatientRepository? patientRepository = null,
        IAcademicRepository? academicRepository = null)
    {
        if (user?.Identity?.IsAuthenticated != true) return false;

        // Pacientes inativos/anonimizados (LGPD): bloqueia acesso clínico para perfis abaixo de Admin/Coordinator
        if (patientRepository != null && !IsAdminOrCoordinator(user))
        {
            var patient = await patientRepository.GetByIdNoTrackingAsync(patientId);
            if (patient == null || !patient.IsActive)
                return false;
        }

        if (IsSupervisorOrAdmin(user)) return true;
        if (!user.IsInRole("Student")) return false;

        var studentId = GetUserId(user);
        if (studentId == Guid.Empty) return false;

        // Inclui os IDs dos parceiros de dupla acadêmica ativa para acesso horizontal compartilhado
        var authorizedStudentIds = new HashSet<Guid> { studentId };
        if (academicRepository != null)
        {
            var partners = await academicRepository.GetActivePartnerStudentIdsAsync(studentId);
            foreach (var partnerId in partners)
            {
                authorizedStudentIds.Add(partnerId);
            }
        }

        if (appointmentRepository != null)
        {
            var appointments = await appointmentRepository.GetByPatientIdAsync(patientId);
            if (appointments.Any(a => a.StudentId.HasValue && authorizedStudentIds.Contains(a.StudentId.Value) && IsGrantingAppointmentStatus(a.Status)))
                return true;
        }

        if (prontuarioRepository != null)
        {
            var evolutions = await prontuarioRepository.GetEvolutionHistoryAsync(patientId);
            if (evolutions.Any(e => authorizedStudentIds.Contains(e.StudentId)))
                return true;
        }

        if (treatmentPlanRepository != null)
        {
            var plans = await treatmentPlanRepository.GetAllByPatientIdAsync(patientId);
            if (plans.Any(p => authorizedStudentIds.Contains(p.CreatedByUserId)))
                return true;
        }

        return false;
    }

    /// <summary>
    /// Retorna em lote todos os PatientIds vinculados ao aluno autenticado e aos parceiros de dupla ativa,
    /// evitando explosão N+1 em listagens paginadas de pacientes.
    /// </summary>
    public static async Task<HashSet<Guid>> GetLinkedPatientIdsForStudentAsync(
        ClaimsPrincipal? user,
        IAppointmentRepository? appointmentRepository,
        IProntuarioRepository? prontuarioRepository,
        ITreatmentPlanRepository? treatmentPlanRepository,
        IAcademicRepository? academicRepository = null)
    {
        var linked = new HashSet<Guid>();
        if (user?.Identity?.IsAuthenticated != true || !user.IsInRole("Student"))
            return linked;

        var studentId = GetUserId(user);
        if (studentId == Guid.Empty) return linked;

        var studentIds = new HashSet<Guid> { studentId };
        if (academicRepository != null)
        {
            var partners = await academicRepository.GetActivePartnerStudentIdsAsync(studentId);
            foreach (var partnerId in partners)
            {
                studentIds.Add(partnerId);
            }
        }

        foreach (var sid in studentIds)
        {
            if (appointmentRepository != null)
            {
                foreach (var id in await appointmentRepository.GetLinkedPatientIdsByStudentAsync(sid))
                    linked.Add(id);
            }

            if (prontuarioRepository != null)
            {
                foreach (var id in await prontuarioRepository.GetLinkedPatientIdsByStudentAsync(sid))
                    linked.Add(id);
            }

            if (treatmentPlanRepository != null)
            {
                foreach (var id in await treatmentPlanRepository.GetLinkedPatientIdsByStudentAsync(sid))
                    linked.Add(id);
            }
        }

        return linked;
    }
}
