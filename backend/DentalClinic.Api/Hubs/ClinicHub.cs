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

    private sealed class ConnectionRecord
    {
        public HubCallerContext Context { get; }
        public HashSet<string> Groups { get; } = new(StringComparer.Ordinal);

        public ConnectionRecord(HubCallerContext context) => Context = context;
    }

    private static readonly object ConnectionRegistryLock = new();
    private static readonly Dictionary<Guid, Dictionary<string, ConnectionRecord>> ActiveConnectionsByUser = new();
    private static readonly Dictionary<string, Guid> ConnectionToUser = new(StringComparer.Ordinal);

    public static string UserGroup(Guid userId) => $"user_{userId:D}";
    public static string PatientGroup(Guid patientId) => $"patient_{patientId:D}";
    public static IReadOnlyList<string> ProntuarioGroupsForPatient(Guid patientId) =>
        new[] { PatientGroup(patientId), SupervisorsGroup };

    private static IDistributedRealtimeBus _distributedBus = new NoOpDistributedRealtimeBus();

    public static void ConfigureDistributedBus(IDistributedRealtimeBus? bus)
    {
        _distributedBus = bus ?? new NoOpDistributedRealtimeBus();
    }

    public static Task PublishDistributedGroupEventAsync(
        string groupName,
        string method,
        object payload,
        CancellationToken cancellationToken = default) =>
        _distributedBus.PublishGroupEventAsync(groupName, method, payload, cancellationToken);

    public static async Task SendToGroupAsync(
        IHubContext<ClinicHub>? hubContext,
        string groupName,
        string method,
        object payload,
        CancellationToken cancellationToken = default)
    {
        if (hubContext != null)
        {
            await hubContext.Clients.Group(groupName).SendAsync(method, payload, cancellationToken);
        }
        await _distributedBus.PublishGroupEventAsync(groupName, method, payload, cancellationToken);
    }

    public static async Task SendToGroupsAsync(
        IHubContext<ClinicHub>? hubContext,
        IReadOnlyList<string> groupNames,
        string method,
        object payload,
        CancellationToken cancellationToken = default)
    {
        if (hubContext != null && groupNames.Count > 0)
        {
            await hubContext.Clients.Groups(groupNames).SendAsync(method, payload, cancellationToken);
        }
        foreach (var group in groupNames)
        {
            await _distributedBus.PublishGroupEventAsync(group, method, payload, cancellationToken);
        }
    }

    private static void RegisterConnection(Guid userId, string connectionId, HubCallerContext context)
    {
        lock (ConnectionRegistryLock)
        {
            if (!ActiveConnectionsByUser.TryGetValue(userId, out var userConnections))
            {
                userConnections = new Dictionary<string, ConnectionRecord>(StringComparer.Ordinal);
                ActiveConnectionsByUser[userId] = userConnections;
            }
            userConnections[connectionId] = new ConnectionRecord(context);
            ConnectionToUser[connectionId] = userId;
        }
    }

    private static void UnregisterConnection(Guid userId, string connectionId)
    {
        lock (ConnectionRegistryLock)
        {
            ConnectionToUser.Remove(connectionId);
            if (ActiveConnectionsByUser.TryGetValue(userId, out var userConnections))
            {
                userConnections.Remove(connectionId);
                if (userConnections.Count == 0)
                {
                    ActiveConnectionsByUser.Remove(userId);
                }
            }
        }
    }

    private static bool IsConnectionRegistered(string connectionId)
    {
        lock (ConnectionRegistryLock)
        {
            return ConnectionToUser.ContainsKey(connectionId);
        }
    }

    private static List<(string ConnectionId, HubCallerContext Context, List<string> Groups)> TakeUserConnections(Guid userId)
    {
        lock (ConnectionRegistryLock)
        {
            if (!ActiveConnectionsByUser.Remove(userId, out var userConnections) || userConnections.Count == 0)
            {
                return new List<(string, HubCallerContext, List<string>)>();
            }
            var snapshot = new List<(string, HubCallerContext, List<string>)>(userConnections.Count);
            foreach (var (connId, record) in userConnections)
            {
                ConnectionToUser.Remove(connId);
                snapshot.Add((connId, record.Context, record.Groups.ToList()));
            }
            return snapshot;
        }
    }

    internal const string ControlGroup = "__control__";
    internal const string ControlRevokeUserMethod = "__revoke_user";
    internal const string ControlRevokePatientUserMethod = "__revoke_patient_user";
    internal const string ControlRevokePatientAllMethod = "__revoke_patient_all";

    /// <summary>
    /// Remove imediatamente todas as conexões SignalR ativas de um usuário de todos os grupos
    /// e encerra suas conexões WebSocket/SSE nesta instância e nas demais réplicas via backplane Redis.
    /// </summary>
    public static async Task RevokeUserConnectionsAsync(IHubContext<ClinicHub>? hubContext, Guid userId)
    {
        if (userId == Guid.Empty) return;
        await RevokeUserConnectionsLocalAsync(hubContext, userId);
        await _distributedBus.PublishGroupEventAsync(ControlGroup, ControlRevokeUserMethod, new { userId });
    }

    internal static async Task RevokeUserConnectionsLocalAsync(IHubContext<ClinicHub>? hubContext, Guid userId)
    {
        if (userId == Guid.Empty) return;
        var userConnections = TakeUserConnections(userId);
        if (userConnections.Count == 0) return;

        foreach (var (connectionId, callerContext, groups) in userConnections)
        {
            if (hubContext != null)
            {
                foreach (var groupName in groups)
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

    /// <summary>
    /// Remove imediatamente todas as conexões ativas de um usuário específico do grupo `patient_{patientId}`
    /// nesta instância e nas demais réplicas via backplane Redis.
    /// </summary>
    public static async Task RevokePatientGroupForUserAsync(IHubContext<ClinicHub>? hubContext, Guid userId, Guid patientId)
    {
        if (userId == Guid.Empty || patientId == Guid.Empty) return;
        await RevokePatientGroupForUserLocalAsync(hubContext, userId, patientId);
        await _distributedBus.PublishGroupEventAsync(ControlGroup, ControlRevokePatientUserMethod, new { userId, patientId });
    }

    internal static async Task RevokePatientGroupForUserLocalAsync(IHubContext<ClinicHub>? hubContext, Guid userId, Guid patientId)
    {
        if (userId == Guid.Empty || patientId == Guid.Empty) return;
        var groupName = PatientGroup(patientId);
        List<string> matchingConnectionIds;
        lock (ConnectionRegistryLock)
        {
            if (!ActiveConnectionsByUser.TryGetValue(userId, out var userConnections) || userConnections.Count == 0)
                return;

            matchingConnectionIds = new List<string>();
            foreach (var (connId, record) in userConnections)
            {
                if (record.Groups.Remove(groupName))
                {
                    matchingConnectionIds.Add(connId);
                }
            }
        }

        if (hubContext == null || matchingConnectionIds.Count == 0) return;
        foreach (var connId in matchingConnectionIds)
        {
            try
            {
                await hubContext.Groups.RemoveFromGroupAsync(connId, groupName);
            }
            catch
            {
                // Ignora conexão já encerrada
            }
        }
    }

    /// <summary>
    /// Remove todas as conexões ativas de qualquer usuário do grupo `patient_{patientId}`
    /// nesta instância e nas demais réplicas via backplane Redis (usado na anonimização LGPD do paciente).
    /// </summary>
    public static async Task RevokePatientGroupAllAsync(IHubContext<ClinicHub>? hubContext, Guid patientId)
    {
        if (patientId == Guid.Empty) return;
        await RevokePatientGroupAllLocalAsync(hubContext, patientId);
        await _distributedBus.PublishGroupEventAsync(ControlGroup, ControlRevokePatientAllMethod, new { patientId });
    }

    internal static async Task RevokePatientGroupAllLocalAsync(IHubContext<ClinicHub>? hubContext, Guid patientId)
    {
        if (patientId == Guid.Empty) return;
        var groupName = PatientGroup(patientId);
        var matchingConnectionIds = new List<string>();
        lock (ConnectionRegistryLock)
        {
            foreach (var userConnections in ActiveConnectionsByUser.Values)
            {
                foreach (var (connId, record) in userConnections)
                {
                    if (record.Groups.Remove(groupName))
                    {
                        matchingConnectionIds.Add(connId);
                    }
                }
            }
        }

        if (hubContext == null || matchingConnectionIds.Count == 0) return;
        foreach (var connId in matchingConnectionIds)
        {
            try
            {
                await hubContext.Groups.RemoveFromGroupAsync(connId, groupName);
            }
            catch
            {
                // Ignora conexão já encerrada
            }
        }
    }

    private static bool TrackGroup(string connectionId, string groupName)
    {
        lock (ConnectionRegistryLock)
        {
            if (!ConnectionToUser.TryGetValue(connectionId, out var userId))
                return false;
            if (!ActiveConnectionsByUser.TryGetValue(userId, out var userConnections) ||
                !userConnections.TryGetValue(connectionId, out var record))
                return false;
            record.Groups.Add(groupName);
            return true;
        }
    }

    private static void UntrackGroup(string connectionId, string groupName)
    {
        lock (ConnectionRegistryLock)
        {
            if (!ConnectionToUser.TryGetValue(connectionId, out var userId))
                return;
            if (ActiveConnectionsByUser.TryGetValue(userId, out var userConnections) &&
                userConnections.TryGetValue(connectionId, out var record))
            {
                record.Groups.Remove(groupName);
            }
        }
    }

    private readonly IAppointmentRepository _appointmentRepository;
    private readonly IProntuarioRepository _prontuarioRepository;
    private readonly ITreatmentPlanRepository _treatmentPlanRepository;
    private readonly IUserRepository? _userRepository;
    private readonly IUserSessionRepository? _userSessionRepository;
    private readonly ILogAuditoriaRepository? _auditRepository;
    private readonly IPatientRepository? _patientRepository;
    private readonly IAcademicRepository? _academicRepository;

    public ClinicHub(
        IAppointmentRepository appointmentRepository,
        IProntuarioRepository prontuarioRepository,
        ITreatmentPlanRepository treatmentPlanRepository,
        IUserRepository? userRepository = null,
        IUserSessionRepository? userSessionRepository = null,
        ILogAuditoriaRepository? auditRepository = null,
        IPatientRepository? patientRepository = null,
        IAcademicRepository? academicRepository = null)
    {
        _appointmentRepository = appointmentRepository;
        _prontuarioRepository = prontuarioRepository;
        _treatmentPlanRepository = treatmentPlanRepository;
        _userRepository = userRepository;
        _userSessionRepository = userSessionRepository;
        _auditRepository = auditRepository;
        _patientRepository = patientRepository;
        _academicRepository = academicRepository;
    }

    private static IReadOnlyList<UserRole> GetEffectiveRoles(User user) =>
        user.Roles != null && user.Roles.Count > 0
            ? user.Roles
            : new[] { user.Role };

    private async Task<User?> ValidateActiveConnectionAsync(bool requireClinicalRole = false, bool strictSessionMatch = false)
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
                if (!sessionOk && !strictSessionMatch)
                {
                    // Em conexões SignalR já estabelecidas, a rotação do refresh token revoga o sid
                    // do handshake inicial e cria uma nova sessão ativa para o mesmo usuário.
                    // Logout, desativação ou replay revogam todas as sessões e encerram a conexão.
                    sessionOk = await _userSessionRepository.HasActiveSessionAsync(userId);
                }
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
            if (user == null || !user.IsActive)
            {
                Context.Abort();
                throw new HubException("Usuário inativo ou inexistente.");
            }
            if (user.MustChangePassword)
            {
                Context.Abort();
                throw new HubException("É obrigatório alterar sua senha temporária antes de acessar o sistema.");
            }

            if (requireClinicalRole)
            {
                var hasLiveClinicalRole = GetEffectiveRoles(user).Any(r =>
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

    private async Task TryAddToTrackedGroupAsync(string groupName)
    {
        if (Context.ConnectionAborted.IsCancellationRequested || !IsConnectionRegistered(Context.ConnectionId))
            return;

        await Groups.AddToGroupAsync(Context.ConnectionId, groupName, Context.ConnectionAborted);
        if (Context.ConnectionAborted.IsCancellationRequested || !TrackGroup(Context.ConnectionId, groupName))
        {
            try
            {
                await Groups.RemoveFromGroupAsync(Context.ConnectionId, groupName);
            }
            catch
            {
                // Ignora conexão já encerrada
            }
        }
    }

    public override async Task OnConnectedAsync()
    {
        var userIdRaw = Context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (!Guid.TryParse(userIdRaw, out var userId) || userId == Guid.Empty)
        {
            Context.Abort();
            return;
        }

        // Registra a conexão ANTES da validação assíncrona para que RevokeUserConnectionsAsync
        // concorrente nunca perca uma conexão recém-aberta.
        RegisterConnection(userId, Context.ConnectionId, Context);

        try
        {
            var liveUser = await ValidateActiveConnectionAsync(requireClinicalRole: false, strictSessionMatch: true);

            if (Context.ConnectionAborted.IsCancellationRequested || !IsConnectionRegistered(Context.ConnectionId))
            {
                UnregisterConnection(userId, Context.ConnectionId);
                return;
            }

            await TryAddToTrackedGroupAsync(UserGroup(userId));

            var isSupervisor = liveUser != null
                ? GetEffectiveRoles(liveUser).Any(r => r is UserRole.Admin or UserRole.Coordinator or UserRole.Professor)
                : PatientAccessGuard.IsSupervisorOrAdmin(Context.User);
            if (isSupervisor)
            {
                await TryAddToTrackedGroupAsync(SupervisorsGroup);
            }

            var isClinical = liveUser != null
                ? GetEffectiveRoles(liveUser).Any(r => r is UserRole.Admin or UserRole.Coordinator or UserRole.Professor or UserRole.Student)
                : PatientAccessGuard.IsClinicalRole(Context.User);
            if (isClinical)
            {
                await TryAddToTrackedGroupAsync(ClinicalStaffGroup);
            }

            // Todos os perfis autenticados autorizados na agenda recebem eventos operacionais sem PII sensível
            if (Context.User?.Identity?.IsAuthenticated == true)
            {
                await TryAddToTrackedGroupAsync(ScheduleGroup);
            }

            await base.OnConnectedAsync();
        }
        catch (HubException)
        {
            UnregisterConnection(userId, Context.ConnectionId);
        }
        catch (OperationCanceledException) when (Context.ConnectionAborted.IsCancellationRequested)
        {
            UnregisterConnection(userId, Context.ConnectionId);
        }
        catch
        {
            UnregisterConnection(userId, Context.ConnectionId);
            throw;
        }
    }

    public override Task OnDisconnectedAsync(Exception? exception)
    {
        var userIdRaw = Context.User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
        if (Guid.TryParse(userIdRaw, out var userId) && userId != Guid.Empty)
        {
            UnregisterConnection(userId, Context.ConnectionId);
        }
        else
        {
            lock (ConnectionRegistryLock)
            {
                if (ConnectionToUser.Remove(Context.ConnectionId, out var ownerId) &&
                    ActiveConnectionsByUser.TryGetValue(ownerId, out var userConns))
                {
                    userConns.Remove(Context.ConnectionId);
                    if (userConns.Count == 0)
                        ActiveConnectionsByUser.Remove(ownerId);
                }
            }
        }
        return base.OnDisconnectedAsync(exception);
    }

    private async Task<bool> CanAccessPatientAsync(Guid patientId, User? liveUser)
    {
        // Pacientes inativos/anonimizados (LGPD) não podem ter grupos em tempo real nem atualizações de odontograma
        if (_patientRepository != null)
        {
            var patient = await _patientRepository.GetByIdNoTrackingAsync(patientId);
            if (patient == null || !patient.IsActive)
                return false;
        }

        if (liveUser != null)
        {
            var effectiveRoles = GetEffectiveRoles(liveUser);
            var isLiveSupervisor = effectiveRoles.Any(r =>
                r is UserRole.Admin or UserRole.Coordinator or UserRole.Professor);
            if (isLiveSupervisor) return true;
            if (!effectiveRoles.Contains(UserRole.Student)) return false;

            // Mesmo se o token antigo tiver claim de supervisor, verifica vínculo real (incluindo dupla acadêmica ativa) quando rebaixado para Student
            var eligibleStudentIds = new HashSet<Guid> { liveUser.Id };
            if (_academicRepository != null)
            {
                var partnerIds = await _academicRepository.GetActivePartnerStudentIdsAsync(liveUser.Id);
                foreach (var partnerId in partnerIds)
                {
                    if (partnerId != Guid.Empty) eligibleStudentIds.Add(partnerId);
                }
            }

            var appointments = await _appointmentRepository.GetByPatientIdAsync(patientId);
            if (appointments.Any(a => a.StudentId.HasValue && eligibleStudentIds.Contains(a.StudentId.Value) && PatientAccessGuard.IsGrantingAppointmentStatus(a.Status)))
                return true;
            var evolutions = await _prontuarioRepository.GetEvolutionHistoryAsync(patientId);
            if (evolutions.Any(e => eligibleStudentIds.Contains(e.StudentId)))
                return true;
            var plans = await _treatmentPlanRepository.GetAllByPatientIdAsync(patientId);
            return plans.Any(p => eligibleStudentIds.Contains(p.CreatedByUserId));
        }

        return await PatientAccessGuard.CanAccessPatientClinicallyAsync(
            Context.User,
            patientId,
            _appointmentRepository,
            _prontuarioRepository,
            _treatmentPlanRepository,
            _patientRepository,
            _academicRepository);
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

        if (Context.ConnectionAborted.IsCancellationRequested)
            return;

        var group = PatientGroup(parsedId);
        await TryAddToTrackedGroupAsync(group);
        if (Context.ConnectionAborted.IsCancellationRequested)
            return;

        // Revalida após adicionar/rastrear o grupo para fechar janela TOCTOU com anonimização ou perda de vínculo
        if (!await CanAccessPatientAsync(parsedId, liveUser))
        {
            UntrackGroup(Context.ConnectionId, group);
            try
            {
                await Groups.RemoveFromGroupAsync(Context.ConnectionId, group);
            }
            catch
            {
                // Ignora conexão já encerrada
            }
            throw new HubException("Acesso negado ao grupo clínico deste paciente.");
        }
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

        var eventPayload = new
        {
            patientId = parsedId,
            updatedBy = senderId,
            data = updateData
        };
        await Clients.OthersInGroup(PatientGroup(parsedId)).SendAsync("ReceiveOdontogramUpdate", eventPayload);
        await PublishDistributedGroupEventAsync(PatientGroup(parsedId), "ReceiveOdontogramUpdate", eventPayload);
    }
}
