using System.Collections.Concurrent;
using System.Security.Claims;
using System.Text.Json;
using DentalClinic.Api.Infrastructure;
using DentalClinic.Core.Domain.Entities;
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
    private const int MaxOdontogramPayloadBytes = 65536;

    private static readonly ConcurrentDictionary<Guid, ConcurrentDictionary<string, HubCallerContext>> ActiveConnectionsByUser = new();
    private static readonly ConcurrentDictionary<string, ConcurrentDictionary<string, byte>> ActiveGroupsByConnection = new();

    public static string UserGroup(Guid userId) => $"user_{userId:D}";
    public static string PatientGroup(Guid patientId) => $"patient_{patientId:D}";
    public static IReadOnlyList<string> ProntuarioGroupsForPatient(Guid patientId) =>
        new[] { PatientGroup(patientId), SupervisorsGroup };

    /// <summary>
    /// Remove imediatamente todas as conexões SignalR ativas de um usuário de todos os grupos
    /// e encerra suas conexões WebSocket/SSE (usado em logout, desativação ou alteração de papel).
    /// </summary>
    public static async Task RevokeUserConnectionsAsync(IHubContext<ClinicHub>? hubContext, Guid userId)
    {
        if (userId == Guid.Empty) return;
        if (!ActiveConnectionsByUser.TryRemove(userId, out var userConnections)) return;

        foreach (var (connectionId, callerContext) in userConnections)
        {
            if (ActiveGroupsByConnection.TryRemove(connectionId, out var groups) && hubContext != null)
            {
                foreach (var groupName in groups.Keys)
                {
                    try
                    {
                        await hubContext.Groups.RemoveFromGroupAsync(connectionId, groupName);
                    }
                    catch
                    {
                        // Ignora conexão já encerrada
                    }
                }
            }

            try
            {
                callerContext.Abort();
            }
            catch
            {
                // Ignora se já abortada
            }
        }
    }

    private static void TrackGroup(string connectionId, string groupName)
    {
        var set = ActiveGroupsByConnection.GetOrAdd(connectionId, _ => new ConcurrentDictionary<string, byte>());
        set[groupName] = 0;
    }

    private static void UntrackGroup(string connectionId, string groupName)
    {
        if (ActiveGroupsByConnection.TryGetValue(connectionId, out var set))
        {
            set.TryRemove(groupName, out _);
        }
    }

    private readonly IAppointmentRepository _appointmentRepository;
    private readonly IProntuarioRepository _prontuarioRepository;
    private readonly ITreatmentPlanRepository _treatmentPlanRepository;
    private readonly IUserRepository? _userRepository;
    private readonly IUserSessionRepository? _userSessionRepository;
    private readonly ILogAuditoriaRepository? _auditRepository;

    public ClinicHub(
        IAppointmentRepository appointmentRepository,
        IProntuarioRepository prontuarioRepository,
        ITreatmentPlanRepository treatmentPlanRepository,
        IUserRepository? userRepository = null,
        IUserSessionRepository? userSessionRepository = null,
        ILogAuditoriaRepository? auditRepository = null)
    {
        _appointmentRepository = appointmentRepository;
        _prontuarioRepository = prontuarioRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _userRepository = userRepository;
        _userSessionRepository = userSessionRepository;
        _auditRepository = auditRepository;
    }

    private async Task<User?> ValidateActiveConnectionAsync(bool requireClinicalRole = false)
    {
        var userIdRaw = Context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (!Guid.TryParse(userIdRaw, out var userId) || userId == Guid.Empty)
        {
            Context.Abort();
            throw new HubException("Sessão inválida.");
        }

        if (_userSessionRepository != null)
        {
            var sidRaw = Context.User?.FindFirst("sid")?.Value;
            bool sessionOk;
            if (Guid.TryParse(sidRaw, out var sessionId) && sessionId != Guid.Empty)
            {
                sessionOk = await _userSessionRepository.IsSessionActiveAsync(sessionId, userId);
            }
            else
            {
                sessionOk = await _userSessionRepository.HasActiveSessionAsync(userId);
            }

            if (!sessionOk)
            {
                Context.Abort();
                throw new HubException("Sessão expirada ou revogada.");
            }
        }

        if (_userRepository != null)
        {
            var user = await _userRepository.GetByIdAsync(userId);
            if (user == null || !user.IsActive || user.IsLockedOut)
            {
                Context.Abort();
                throw new HubException("Usuário inativo ou bloqueado.");
            }

            if (requireClinicalRole)
            {
                var hasLiveClinicalRole = user.Roles.Any(r =>
                    r is UserRole.Admin or UserRole.Coordinator or UserRole.Professor or UserRole.Student);
                if (!hasLiveClinicalRole)
                {
                    Context.Abort();
                    throw new HubException("Permissão clínica revogada.");
                }
            }

            return user;
        }

        return null;
    }

    public override async Task OnConnectedAsync()
    {
        var userIdRaw = Context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (Guid.TryParse(userIdRaw, out var userId) && userId != Guid.Empty)
        {
            var userConns = ActiveConnectionsByUser.GetOrAdd(userId, _ => new ConcurrentDictionary<string, HubCallerContext>());
            userConns[Context.ConnectionId] = Context;
            var ug = UserGroup(userId);
            await Groups.AddToGroupAsync(Context.ConnectionId, ug);
            TrackGroup(Context.ConnectionId, ug);
        }

        if (PatientAccessGuard.IsSupervisorOrAdmin(Context.User))
        {
            await Groups.AddToGroupAsync(Context.ConnectionId, SupervisorsGroup);
            TrackGroup(Context.ConnectionId, SupervisorsGroup);
        }

        if (PatientAccessGuard.IsClinicalRole(Context.User))
        {
            await Groups.AddToGroupAsync(Context.ConnectionId, ClinicalStaffGroup);
            TrackGroup(Context.ConnectionId, ClinicalStaffGroup);
        }

        // Todos os perfis autenticados autorizados na agenda recebem eventos operacionais sem PII sensível
        if (Context.User?.Identity?.IsAuthenticated == true)
        {
            await Groups.AddToGroupAsync(Context.ConnectionId, ScheduleGroup);
            TrackGroup(Context.ConnectionId, ScheduleGroup);
        }

        await base.OnConnectedAsync();
    }

    public override Task OnDisconnectedAsync(Exception? exception)
    {
        var userIdRaw = Context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (Guid.TryParse(userIdRaw, out var userId) && userId != Guid.Empty &&
            ActiveConnectionsByUser.TryGetValue(userId, out var userConns))
        {
            userConns.TryRemove(Context.ConnectionId, out _);
            if (userConns.IsEmpty)
            {
                ActiveConnectionsByUser.TryRemove(userId, out _);
            }
        }
        ActiveGroupsByConnection.TryRemove(Context.ConnectionId, out _);
        return base.OnDisconnectedAsync(exception);
    }

    private async Task<bool> CanAccessPatientAsync(Guid patientId, User? liveUser)
    {
        if (liveUser != null)
        {
            var isLiveSupervisor = liveUser.Roles.Any(r =>
                r is UserRole.Admin or UserRole.Coordinator or UserRole.Professor);
            if (isLiveSupervisor) return true;
            if (!liveUser.Roles.Contains(UserRole.Student)) return false;

            // Mesmo se o token antigo tiver claim de supervisor, verifica vínculo real quando rebaixado para Student
            var appointments = await _appointmentRepository.GetByPatientIdAsync(patientId);
            if (appointments.Any(a => a.StudentId == liveUser.Id && PatientAccessGuard.IsGrantingAppointmentStatus(a.Status)))
                return true;
            var evolutions = await _prontuarioRepository.GetEvolutionHistoryAsync(patientId);
            if (evolutions.Any(e => e.StudentId == liveUser.Id))
                return true;
            var plans = await _treatmentPlanRepository.GetAllByPatientIdAsync(patientId);
            return plans.Any(p => p.CreatedByUserId == liveUser.Id);
        }

        return await PatientAccessGuard.CanAccessPatientClinicallyAsync(
            Context.User,
            patientId,
            _appointmentRepository,
            _prontuarioRepository,
            _treatmentPlanRepository);
    }

    /// <summary>
    /// Adiciona o usuário autorizado ao grupo do paciente para receber atualizações do prontuário.
    /// </summary>
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task JoinPatientGroup(string patientId)
    {
        var liveUser = await ValidateActiveConnectionAsync(requireClinicalRole: true);

        if (!Guid.TryParse(patientId, out var parsedId) || parsedId == Guid.Empty)
            throw new HubException("Identificador de paciente inválido.");

        if (!await CanAccessPatientAsync(parsedId, liveUser))
            throw new HubException("Acesso negado ao grupo clínico deste paciente.");

        var group = PatientGroup(parsedId);
        await Groups.AddToGroupAsync(Context.ConnectionId, group);
        TrackGroup(Context.ConnectionId, group);
    }

    /// <summary>
    /// Remove o usuário do grupo do paciente.
    /// </summary>
    public async Task LeavePatientGroup(string patientId)
    {
        if (!Guid.TryParse(patientId, out var parsedId) || parsedId == Guid.Empty)
            return;

        var group = PatientGroup(parsedId);
        await Groups.RemoveFromGroupAsync(Context.ConnectionId, group);
        UntrackGroup(Context.ConnectionId, group);
    }

    /// <summary>
    /// Notifica apenas usuários autorizados no grupo do paciente sobre atualização de odontograma,
    /// revalidando sessão/usuário, tamanho de payload e registrando auditoria.
    /// </summary>
    [Authorize(Roles = "Admin,Coordinator,Professor,Student")]
    public async Task NotifyOdontogramUpdate(string patientId, object? updateData)
    {
        var liveUser = await ValidateActiveConnectionAsync(requireClinicalRole: true);

        if (!Guid.TryParse(patientId, out var parsedId) || parsedId == Guid.Empty)
            throw new HubException("Identificador de paciente inválido.");

        if (updateData == null)
            throw new HubException("Payload de atualização do odontograma é obrigatório.");

        byte[] serialized;
        try
        {
            serialized = JsonSerializer.SerializeToUtf8Bytes(updateData);
        }
        catch
        {
            throw new HubException("Payload de atualização inválido.");
        }

        if (serialized.Length > MaxOdontogramPayloadBytes)
            throw new HubException("Payload de atualização excede o limite permitido (64 KB).");

        if (!await CanAccessPatientAsync(parsedId, liveUser))
            throw new HubException("Acesso negado para notificar atualizações deste paciente.");

        var senderId = Context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        var parsedSenderId = Guid.TryParse(senderId, out var uid) ? uid : (Guid?)null;
        if (_auditRepository != null)
        {
            try
            {
                var ip = Context.GetHttpContext()?.Connection.RemoteIpAddress?.ToString();
                if (ip != null && ip.Length > 45) ip = ip[..45];
                await _auditRepository.CreateAsync(new LogAuditoria
                {
                    UsuarioId = parsedSenderId,
                    Acao = "ODONTOGRAM_REALTIME_NOTIFY",
                    Recurso = $"ClinicHub/patient/{parsedId:D}",
                    IpAddress = ip ?? "127.0.0.1",
                    DataHora = DateTime.UtcNow,
                    Detalhes = JsonSerializer.Serialize(new { patientId = parsedId, payloadBytes = serialized.Length })
                });
                await _auditRepository.SaveChangesAsync();
            }
            catch
            {
                // Falha de auditoria não impede a entrega do evento já autorizado
            }
        }

        await Clients.OthersInGroup(PatientGroup(parsedId)).SendAsync("ReceiveOdontogramUpdate", new
        {
            patientId = parsedId,
            updatedBy = senderId,
            data = updateData
        });
    }
}
