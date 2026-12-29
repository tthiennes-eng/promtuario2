using DentalClinic.Core.Common;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;

namespace DentalClinic.Api.Infrastructure;

/// <summary>
/// Resolve o nome da dupla responsável por uma alteração clínica no prontuário.
/// Prioridade:
/// 1. Nome explícito informado no cabeçalho HTTP (X-Responsible-Pair) ou no payload (validado contra vínculo do aluno);
/// 2. Dupla (StudentName) do agendamento do paciente na mesma data no fuso de Brasília (ou mais recente em até 30 dias);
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
        IUserRepository? userRepository,
        IAcademicRepository? academicRepository = null,
        Guid? clinicId = null)
    {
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

        // Prioriza dupla acadêmica formal ativa do aluno para padronização canônica nos relatórios
        StudentPair? formalPair = null;
        if (academicRepository != null && actingUserId != Guid.Empty)
        {
            try
            {
                var pairs = (await academicRepository.GetActivePairsForStudentAsync(actingUserId, clinicId)).ToList();
                if (pairs.Count == 0 && clinicId.HasValue)
                {
                    pairs = (await academicRepository.GetActivePairsForStudentAsync(actingUserId, null)).ToList();
                }
                formalPair = pairs.FirstOrDefault();
            }
            catch { }
        }

        var candidate = !string.IsNullOrWhiteSpace(explicitPair)
            ? explicitPair.Trim()
            : ExtractFromHeader(request);

        var isStudentOnly = actingUser != null
            && (actingUser.Role == UserRole.Student || actingUser.Roles.Contains(UserRole.Student))
            && !actingUser.Roles.Contains(UserRole.Admin)
            && !actingUser.Roles.Contains(UserRole.Coordinator)
            && !actingUser.Roles.Contains(UserRole.Professor);

        // Para alunos com dupla acadêmica formal cadastrada, prefere sempre o DisplayName canônico da dupla
        if (isStudentOnly && formalPair != null && !string.IsNullOrWhiteSpace(formalPair.DisplayName))
        {
            return formalPair.DisplayName.Trim();
        }

        if (!string.IsNullOrWhiteSpace(candidate))
        {
            if (!isStudentOnly || IsValidPairForStudent(candidate, actingUser!, appointments, formalPair))
            {
                return candidate.Length > 255 ? candidate[..255] : candidate;
            }
        }

        if (formalPair != null && !string.IsNullOrWhiteSpace(formalPair.DisplayName))
        {
            return formalPair.DisplayName.Trim();
        }

        return ResolveFromContext(
            storedPair: null,
            actingUser: actingUser,
            appointments: appointments,
            referenceUtc: DateTime.UtcNow);
    }

    private static bool IsValidPairForStudent(
        string candidate,
        User student,
        IReadOnlyList<Appointment> appointments,
        StudentPair? formalPair = null)
    {
        var normalizedCandidate = candidate.Trim();
        if (formalPair != null &&
            !string.IsNullOrWhiteSpace(formalPair.DisplayName) &&
            string.Equals(formalPair.DisplayName.Trim(), normalizedCandidate, StringComparison.OrdinalIgnoreCase))
        {
            return true;
        }

        // Aceita se corresponder exatamente à dupla de um agendamento real do aluno com o paciente
        if (appointments.Any(a =>
                a.Status != AppointmentStatus.Cancelled &&
                a.StudentId == student.Id &&
                !string.IsNullOrWhiteSpace(a.StudentName) &&
                string.Equals(a.StudentName.Trim(), normalizedCandidate, StringComparison.OrdinalIgnoreCase)))
        {
            return true;
        }

        // Ou se o nome completo / primeiro nome do aluno autenticado estiver presente na dupla declarada (ex: "João / Maria")
        var studentName = student.Name?.Trim() ?? string.Empty;
        if (!string.IsNullOrWhiteSpace(studentName))
        {
            if (normalizedCandidate.Contains(studentName, StringComparison.OrdinalIgnoreCase))
                return true;
            var firstName = studentName.Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
            if (!string.IsNullOrWhiteSpace(firstName) && firstName.Length >= 3 &&
                normalizedCandidate.Contains(firstName, StringComparison.OrdinalIgnoreCase))
            {
                return true;
            }
        }

        return false;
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

        // Usa data no fuso de Brasília em vez de UTC (MED-07)
        var refDateBrazil = BrazilTimeHelper.ToBrazilTime(referenceUtc).Date;
        var sameDay = valid
            .Where(a => BrazilTimeHelper.ToBrazilTime(a.StartTime).Date == refDateBrazil ||
                        (a.ActualStartTime.HasValue && BrazilTimeHelper.ToBrazilTime(a.ActualStartTime.Value).Date == refDateBrazil) ||
                        (a.ActualEndTime.HasValue && BrazilTimeHelper.ToBrazilTime(a.ActualEndTime.Value).Date == refDateBrazil))
            .OrderBy(a => Math.Abs((a.StartTime - referenceUtc).TotalMinutes))
            .ToList();

        if (sameDay.Count > 0)
        {
            if (actingUser != null)
            {
                var firstName = actingUser.Name?.Trim().Split(' ', StringSplitOptions.RemoveEmptyEntries).FirstOrDefault();
                var byUser = sameDay.FirstOrDefault(a =>
                    a.StudentId == actingUser.Id ||
                    (!string.IsNullOrWhiteSpace(firstName) &&
                     a.StudentName!.Contains(firstName, StringComparison.OrdinalIgnoreCase)));
                if (byUser != null) return byUser.StudentName!.Trim();
            }
            return sameDay.First().StudentName!.Trim();
        }

        const double maxDaysWindow = 30.0;

        if (actingUser != null &&
            (actingUser.Role == UserRole.Student || actingUser.Roles.Contains(UserRole.Student)))
        {
            var byStudent = valid
                .Where(a => a.StudentId == actingUser.Id &&
                            Math.Abs((a.StartTime - referenceUtc).TotalDays) <= maxDaysWindow)
                .OrderBy(a => Math.Abs((a.StartTime - referenceUtc).TotalHours))
                .FirstOrDefault();
            if (byStudent != null) return byStudent.StudentName!.Trim();
        }

        // Busca consulta mais próxima dentro da janela de 30 dias (MED-07)
        var closest = valid
            .Where(a => Math.Abs((a.StartTime - referenceUtc).TotalDays) <= maxDaysWindow)
            .OrderBy(a => Math.Abs((a.StartTime - referenceUtc).TotalHours))
            .FirstOrDefault();
        return closest?.StudentName?.Trim();
    }
}
