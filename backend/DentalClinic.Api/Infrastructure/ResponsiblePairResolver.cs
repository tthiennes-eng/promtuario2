using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;

namespace DentalClinic.Api.Infrastructure;

/// <summary>
/// Resolve o nome da dupla responsável por uma alteração clínica no prontuário.
/// Prioridade:
/// 1. Nome explícito informado no cabeçalho HTTP (X-Responsible-Pair) ou no payload;
/// 2. Dupla (StudentName) do agendamento do paciente na mesma data (ou mais recente ativo);
/// 3. Nome do usuário aluno/responsável que executou a ação.
/// </summary>
public static class ResponsiblePairResolver
{
    public const string HeaderName = "X-Responsible-Pair";

    public static string? ExtractFromHeader(HttpRequest? request)
    {
        if (request == null) return null;
        if (!request.Headers.TryGetValue(HeaderName, out var values)) return null;
        var raw = values.FirstOrDefault()?.Trim();
        if (string.IsNullOrWhiteSpace(raw)) return null;
        try
        {
            raw = Uri.UnescapeDataString(raw).Trim();
        }
        catch
        {
            // Mantém o valor bruto se não estiver percent-encoded
        }
        if (string.IsNullOrWhiteSpace(raw)) return null;
        return raw.Length > 255 ? raw[..255] : raw;
    }

    public static async Task<string?> ResolveForWriteAsync(
        Guid patientId,
        Guid actingUserId,
        string? explicitPair,
        HttpRequest? request,
        IAppointmentRepository? appointmentRepository,
        IUserRepository? userRepository)
    {
        var candidate = !string.IsNullOrWhiteSpace(explicitPair)
            ? explicitPair.Trim()
            : ExtractFromHeader(request);
        if (!string.IsNullOrWhiteSpace(candidate))
        {
            return candidate.Length > 255 ? candidate[..255] : candidate;
        }

        User? actingUser = null;
        if (userRepository != null && actingUserId != Guid.Empty)
        {
            try { actingUser = await userRepository.GetByIdAsync(actingUserId); } catch { }
        }

        var appointments = new List<Appointment>();
        if (appointmentRepository != null && patientId != Guid.Empty)
        {
            try
            {
                appointments = (await appointmentRepository.GetByPatientIdAsync(patientId)).ToList();
            }
            catch { }
        }

        return ResolveFromContext(
            storedPair: null,
            actingUser: actingUser,
            appointments: appointments,
            referenceUtc: DateTime.UtcNow);
    }

    public static string ResolveFromContext(
        string? storedPair,
        User? actingUser,
        IReadOnlyList<Appointment> appointments,
        DateTime referenceUtc,
        string? fallbackName = null)
    {
        if (!string.IsNullOrWhiteSpace(storedPair))
            return storedPair.Trim();

        var matchingApptPair = FindClosestAppointmentPair(appointments, referenceUtc, actingUser);

        var isActingStudent = actingUser != null &&
            (actingUser.Role == UserRole.Student || actingUser.Roles.Contains(UserRole.Student));

        if (isActingStudent)
        {
            if (!string.IsNullOrWhiteSpace(matchingApptPair))
                return matchingApptPair;
            if (!string.IsNullOrWhiteSpace(actingUser!.Name))
                return actingUser.Name.Trim();
        }

        if (!string.IsNullOrWhiteSpace(matchingApptPair))
            return matchingApptPair;

        if (!string.IsNullOrWhiteSpace(actingUser?.Name))
            return actingUser!.Name.Trim();

        if (!string.IsNullOrWhiteSpace(fallbackName))
            return fallbackName.Trim();

        return "Não informada";
    }

    private static string? FindClosestAppointmentPair(
        IReadOnlyList<Appointment> appointments,
        DateTime referenceUtc,
        User? actingUser)
    {
        if (appointments.Count == 0) return null;

        var valid = appointments
            .Where(a => !string.IsNullOrWhiteSpace(a.StudentName) &&
                        a.Status != AppointmentStatus.Cancelled)
            .ToList();
        if (valid.Count == 0) return null;

        var refDate = referenceUtc.Date;
        var sameDay = valid
            .Where(a => a.StartTime.Date == refDate ||
                        a.ActualStartTime?.Date == refDate ||
                        a.ActualEndTime?.Date == refDate)
            .OrderBy(a => Math.Abs((a.StartTime - referenceUtc).TotalMinutes))
            .ToList();

        if (sameDay.Count > 0)
        {
            if (actingUser != null)
            {
                var byUser = sameDay.FirstOrDefault(a =>
                    a.StudentId == actingUser.Id ||
                    (!string.IsNullOrWhiteSpace(actingUser.Name) &&
                     a.StudentName!.Contains(actingUser.Name.Split(' ')[0], StringComparison.OrdinalIgnoreCase)));
                if (byUser != null) return byUser.StudentName!.Trim();
            }
            return sameDay.First().StudentName!.Trim();
        }

        if (actingUser != null &&
            (actingUser.Role == UserRole.Student || actingUser.Roles.Contains(UserRole.Student)))
        {
            var byStudent = valid
                .Where(a => a.StudentId == actingUser.Id)
                .OrderBy(a => Math.Abs((a.StartTime - referenceUtc).TotalHours))
                .FirstOrDefault();
            if (byStudent != null) return byStudent.StudentName!.Trim();
        }

        // Caso não haja consulta no mesmo dia, busca a consulta mais próxima (até 30 dias) ou a mais recente
        var closest = valid
            .OrderBy(a => Math.Abs((a.StartTime - referenceUtc).TotalHours))
            .FirstOrDefault();
        return closest?.StudentName?.Trim();
    }
}
