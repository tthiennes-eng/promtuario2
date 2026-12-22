using Microsoft.Extensions.Logging;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Common;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;

namespace DentalClinic.Core.Application.Services;

/// <summary>
/// Serviço responsável pelas regras complexas de agendamento.
/// Garante a integridade da agenda e evita conflitos de horários.
/// </summary>
public class AppointmentService : IAppointmentService
{
    private readonly IAppointmentRepository _appointmentRepository;
    private readonly ILogger<AppointmentService> _logger;
    private readonly IWaitListRepository? _waitListRepository;

    public AppointmentService(
        IAppointmentRepository appointmentRepository,
        ILogger<AppointmentService> logger,
        IWaitListRepository? waitListRepository = null)
    {
        _appointmentRepository = appointmentRepository;
        _logger = logger;
        _waitListRepository = waitListRepository;
    }

    public async Task<Result<Appointment>> ScheduleAsync(Appointment appointment)
    {
        // 1. Verificar se o horário de término é após o início
        if (appointment.EndTime <= appointment.StartTime)
            return Result<Appointment>.Failure("O horário de término deve ser após o início.");

        // 2. Verificar conflitos para o profissional (Professor/Aluno)
        var hasConflict = await HasConflictAsync(appointment.DoctorId, appointment.StartTime, appointment.EndTime);
        if (hasConflict)
        {
            return Result<Appointment>.Failure("O profissional já possui um agendamento neste horário.");
        }

        // 3. Persistir o agendamento
        await _appointmentRepository.AddAsync(appointment);

        _logger.LogInformation("Nova consulta agendada: Paciente {PatientId} com Profissional {DoctorId}",
            appointment.PatientId, appointment.DoctorId);

        return Result<Appointment>.Ok(appointment);
    }

    public async Task<bool> HasConflictAsync(Guid doctorId, DateTime start, DateTime end)
    {
        var startUtc = BrazilTimeHelper.NormalizeUtc(start);
        var endUtc = BrazilTimeHelper.NormalizeUtc(end);
        if (endUtc <= startUtc) return false;

        var existing = await _appointmentRepository.GetByRangeAsync(startUtc, endUtc, null);

        return existing.Any(a =>
            (a.DoctorId == doctorId || a.ProfessorId == doctorId || a.StudentId == doctorId) &&
            a.Status != AppointmentStatus.Cancelled &&
            a.Status != AppointmentStatus.NoShow &&
            a.Status != AppointmentStatus.Missed &&
            a.StartTime < endUtc &&
            a.EndTime > startUtc);
    }

    public async Task AddToWaitListAsync(Guid patientId, Guid clinicId, string procedure)
    {
        if (patientId == Guid.Empty)
            throw new ArgumentException("Paciente inválido.", nameof(patientId));
        if (clinicId == Guid.Empty)
            throw new ArgumentException("Clínica inválida.", nameof(clinicId));
        if (_waitListRepository == null)
            throw new InvalidOperationException("Repositório de lista de espera não configurado.");

        var activeEntries = await _waitListRepository.GetActiveByClinicAsync(clinicId);
        if (activeEntries.Any(e => e.PatientId == patientId && !e.IsResolved))
        {
            _logger.LogInformation(
                "Paciente {PatientId} já está ativo na fila de espera da clínica {ClinicId}.",
                patientId, clinicId);
            return;
        }

        var trimmedProcedure = string.IsNullOrWhiteSpace(procedure) ? null : procedure.Trim();
        var specialty = ParseSpecialty(trimmedProcedure);
        var entry = WaitListEntry.Create(
            patientId,
            clinicId,
            specialty,
            "Normal",
            trimmedProcedure);

        await _waitListRepository.AddAsync(entry);
        _logger.LogInformation(
            "Paciente {PatientId} adicionado à fila de espera da clínica {ClinicId} (especialidade: {Specialty}).",
            patientId, clinicId, specialty);
    }

    private static Specialty ParseSpecialty(string? raw)
    {
        if (string.IsNullOrWhiteSpace(raw)) return Specialty.IntegratedClinic;
        if (Enum.TryParse<Specialty>(raw, true, out var parsed) && Enum.IsDefined(typeof(Specialty), parsed))
            return parsed;
        return raw.ToLowerInvariant() switch
        {
            "endodontia" => Specialty.Endodontics,
            "periodontia" => Specialty.Periodontics,
            "protese" or "prótese" => Specialty.Prosthodontics,
            "cirurgia" => Specialty.Surgery,
            "odontopediatria" => Specialty.PediatricDentistry,
            "ortodontia" => Specialty.Orthodontics,
            "implantodontia" => Specialty.Implantology,
            "dentistica" or "dentística" => Specialty.RestorativeDentistry,
            _ => Specialty.IntegratedClinic
        };
    }

    public async Task<Result<bool>> CancelAsync(Guid appointmentId, string reason)
    {
        var appointment = await _appointmentRepository.GetByIdAsync(appointmentId);
        if (appointment == null) return Result<bool>.Failure("Agendamento não encontrado.");

        if (appointment.Status == AppointmentStatus.Completed)
            return Result<bool>.Failure("Não é possível cancelar um agendamento já concluído.");

        appointment.UpdateStatus(AppointmentStatus.Cancelled);
        await _appointmentRepository.UpdateAsync(appointment);

        return Result<bool>.Ok(true);
    }
}
