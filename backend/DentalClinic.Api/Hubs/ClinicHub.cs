using System.Security.Claims;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.SignalR;

namespace DentalClinic.Api.Hubs;

/// <summary>
/// Hub para comunicação em tempo real entre o servidor e os aplicativos Flutter.
/// Gerencia atualizações de Odontograma, Notificações e Agenda em grupos autorizados.
/// </summary>
[Authorize]
public class ClinicHub : Hub
{
    public const string ClinicalStaffGroup = "role_clinical_staff";
    public const string SupervisorsGroup = "role_supervisors";
    public const string ScheduleGroup = "role_schedule";

    public static string UserGroup(Guid userId) => $"user_{userId:D}";
    public static string PatientGroup(Guid patientId) => $"patient_{patientId:D}";
    public static IReadOnlyList<string> ProntuarioGroupsForPatient(Guid patientId) =>
        new[] { PatientGroup(patientId), SupervisorsGroup };

    private readonly IAppointmentRepository _appointmentRepository;
    private readonly IProntuarioRepository _prontuarioRepository;
    private readonly ITreatmentPlanRepository _treatmentPlanRepository;

    public ClinicHub(
        IAppointmentRepository appointmentRepository,
        IProntuarioRepository prontuarioRepository,
        ITreatmentPlanRepository treatmentPlanRepository)
    {
        _appointmentRepository = appointmentRepository;
        _prontuarioRepository = prontuarioRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
    }

    public override async Task OnConnectedAsync()
    {
        var userIdRaw = Context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (Guid.TryParse(userIdRaw, out var userId) && userId != Guid.Empty)
        {
            await Groups.AddToGroupAsync(Context.ConnectionId, UserGroup(userId));
        }

        if (PatientAccessGuard.IsSupervisorOrAdmin(Context.User))
        {
            await Groups.AddToGroupAsync(Context.ConnectionId, SupervisorsGroup);
        }

        if (PatientAccessGuard.IsClinicalRole(Context.User))
        {
            await Groups.AddToGroupAsync(Context.ConnectionId, ClinicalStaffGroup);
        }

        // Todos os perfis autenticados autorizados na agenda recebem eventos operacionais sem PII sensível
        if (Context.User?.Identity?.IsAuthenticated == true)
        {
            await Groups.AddToGroupAsync(Context.ConnectionId, ScheduleGroup);
        }

        await base.OnConnectedAsync();
    }

    private Task<bool> CanAccessPatientAsync(Guid patientId) =>
        PatientAccessGuard.CanAccessPatientClinicallyAsync(
            Context.User,
            patientId,
            _appointmentRepository,
            _prontuarioRepository,
            _treatmentPlanRepository);

    /// <summary>
    /// Adiciona o usuário autorizado ao grupo do paciente para receber atualizações do prontuário.
    /// </summary>
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task JoinPatientGroup(string patientId)
    {
        if (!Guid.TryParse(patientId, out var parsedId) || parsedId == Guid.Empty)
            throw new HubException("Identificador de paciente inválido.");

        if (!await CanAccessPatientAsync(parsedId))
            throw new HubException("Acesso negado ao grupo clínico deste paciente.");

        await Groups.AddToGroupAsync(Context.ConnectionId, PatientGroup(parsedId));
    }

    /// <summary>
    /// Remove o usuário do grupo do paciente.
    /// </summary>
    public async Task LeavePatientGroup(string patientId)
    {
        if (!Guid.TryParse(patientId, out var parsedId) || parsedId == Guid.Empty)
            return;

        await Groups.RemoveFromGroupAsync(Context.ConnectionId, PatientGroup(parsedId));
    }

    /// <summary>
    /// Notifica apenas usuários autorizados no grupo do paciente sobre atualização de odontograma,
    /// rejeitando payloads não autorizados (HIGH-11).
    /// </summary>
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task NotifyOdontogramUpdate(string patientId, object updateData)
    {
        if (!Guid.TryParse(patientId, out var parsedId) || parsedId == Guid.Empty)
            throw new HubException("Identificador de paciente inválido.");

        if (!await CanAccessPatientAsync(parsedId))
            throw new HubException("Acesso negado para notificar atualizações deste paciente.");

        var senderId = Context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        await Clients.OthersInGroup(PatientGroup(parsedId)).SendAsync("ReceiveOdontogramUpdate", new
        {
            patientId = parsedId,
            updatedBy = senderId,
            data = updateData
        });
    }
}
