using System;
using DentalClinic.Core.Domain.ValueObjects;

namespace DentalClinic.Core.Domain.Entities;

public sealed class Appointment : Entity
{
    public Guid PatientId { get; private set; }
    public Patient Patient { get; private set; } = null!;

    public Guid DoctorId { get; private set; }
    public User Doctor { get; private set; } = null!;

    public DateTime StartTime { get; private set; }
    public DateTime EndTime { get; private set; }

    public AppointmentStatus Status { get; private set; }
    public string? ProcedureName { get; private set; }
    public string? Notes { get; private set; }
    public Guid ClinicId { get; private set; }
    public Guid? StudentId { get; private set; }
    public string? StudentName { get; private set; }
    public Guid? ProfessorId { get; private set; }
    public string? ProfessorName { get; private set; }
    public DateTime? ArrivalTime { get; private set; }
    public DateTime? ActualStartTime { get; private set; }
    public DateTime? ActualEndTime { get; private set; }

    private Appointment() { }

    public static Appointment Create(
        Guid patientId,
        Guid doctorId,
        DateTime startTime,
        DateTime endTime,
        Guid clinicId,
        string? procedureName = null,
        string? notes = null,
        Guid? studentId = null,
        string? studentName = null,
        Guid? professorId = null,
        string? professorName = null)
    {
        if (endTime <= startTime)
            throw new InvalidOperationException("End time must be after start time.");

        return new Appointment
        {
            PatientId = patientId,
            DoctorId = doctorId,
            StartTime = startTime,
            EndTime = endTime,
            ClinicId = clinicId,
            ProcedureName = procedureName,
            Notes = notes,
            StudentId = studentId,
            StudentName = string.IsNullOrWhiteSpace(studentName) ? null : studentName.Trim(),
            ProfessorId = professorId,
            ProfessorName = string.IsNullOrWhiteSpace(professorName) ? null : professorName.Trim(),
            Status = AppointmentStatus.Scheduled
        };
    }

    public void UpdateStatus(AppointmentStatus status)
    {
        if (Status == AppointmentStatus.Completed && status != AppointmentStatus.Completed)
            throw new InvalidOperationException("Não é possível alterar o status de um agendamento já concluído.");

        Status = status;
        var now = DateTime.UtcNow;
        if (status == AppointmentStatus.Arrived)
            ArrivalTime ??= now;
        else if (status == AppointmentStatus.InProgress)
            ActualStartTime ??= now;
        else if (status == AppointmentStatus.Completed)
            ActualEndTime ??= now;
        UpdatedAt = now;
    }

    public bool IsTerminalStatus =>
        Status == AppointmentStatus.Completed ||
        Status == AppointmentStatus.Cancelled ||
        Status == AppointmentStatus.NoShow ||
        Status == AppointmentStatus.Missed;

    public void RegisterArrival()
    {
        if (IsTerminalStatus)
            throw new InvalidOperationException("Não é possível registrar chegada para um agendamento concluído, cancelado ou com falta.");
        ArrivalTime ??= DateTime.UtcNow;
        Status = AppointmentStatus.Arrived;
        UpdatedAt = DateTime.UtcNow;
    }

    public void RegisterStart()
    {
        if (IsTerminalStatus)
            throw new InvalidOperationException("Não é possível iniciar um agendamento concluído, cancelado ou com falta.");
        ActualStartTime ??= DateTime.UtcNow;
        Status = AppointmentStatus.InProgress;
        UpdatedAt = DateTime.UtcNow;
    }

    public void RegisterFinish()
    {
        if (IsTerminalStatus)
            throw new InvalidOperationException("Não é possível finalizar um agendamento concluído, cancelado ou com falta.");
        ActualEndTime ??= DateTime.UtcNow;
        Status = AppointmentStatus.Completed;
        UpdatedAt = DateTime.UtcNow;
    }

    public void Reschedule(DateTime newStart, DateTime newEnd)
    {
        if (IsTerminalStatus)
            throw new InvalidOperationException("Não é possível reagendar um agendamento concluído, cancelado ou com falta.");
        if (newEnd <= newStart)
            throw new InvalidOperationException("End time must be after start time.");

        StartTime = newStart;
        EndTime = newEnd;
        UpdatedAt = DateTime.UtcNow;
    }

    public void AssignStudent(Guid studentId, string? studentName = null)
    {
        if (IsTerminalStatus)
            throw new InvalidOperationException("Não é possível atribuir aluno a um agendamento concluído, cancelado ou com falta.");
        if (studentId == Guid.Empty)
            throw new InvalidOperationException("Aluno inválido.");

        StudentId = studentId;
        var trimmed = string.IsNullOrWhiteSpace(studentName) ? null : studentName.Trim();
        if (trimmed != null)
        {
            StudentName = trimmed.Length > 255 ? trimmed[..255] : trimmed;
        }
        UpdatedAt = DateTime.UtcNow;
    }
}

public enum AppointmentStatus
{
    Scheduled = 1,
    Confirmed = 2,
    Arrived = 3,
    InProgress = 4,
    Completed = 5,
    Cancelled = 6,
    NoShow = 7,
    Missed = 8
}
