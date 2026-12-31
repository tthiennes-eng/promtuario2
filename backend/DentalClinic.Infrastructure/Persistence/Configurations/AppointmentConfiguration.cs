using DentalClinic.Core.Domain.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace DentalClinic.Infrastructure.Persistence.Configurations;

public class AppointmentConfiguration : IEntityTypeConfiguration<Appointment>
{
    public void Configure(EntityTypeBuilder<Appointment> builder)
    {
        builder.ToTable("agendamentos");

        builder.HasKey(a => a.Id);

        builder.Property(a => a.StartTime)
            .IsRequired();

        builder.Property(a => a.EndTime)
            .IsRequired();

        builder.Property(a => a.Status)
            .HasConversion<int>()
            .IsRequired();

        builder.Property(a => a.ProcedureName)
            .HasMaxLength(255);

        builder.Property(a => a.Notes)
            .HasMaxLength(1000);

        builder.Property(a => a.StudentName)
            .HasMaxLength(255);

        builder.Property(a => a.ProfessorName)
            .HasMaxLength(255);

        builder.HasOne(a => a.Patient)
            .WithMany(p => p.Appointments)
            .HasForeignKey(a => a.PatientId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasOne(a => a.Doctor)
            .WithMany()
            .HasForeignKey(a => a.DoctorId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasOne<Clinic>()
            .WithMany()
            .HasForeignKey(a => a.ClinicId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasOne<User>()
            .WithMany()
            .HasForeignKey(a => a.StudentId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasOne<User>()
            .WithMany()
            .HasForeignKey(a => a.ProfessorId)
            .OnDelete(DeleteBehavior.Restrict);

        // Índices compostos para otimização de busca na agenda, paginação determinística e verificação de conflitos
        builder.HasIndex(a => new { a.StartTime, a.EndTime });
        builder.HasIndex(a => a.ClinicId);
        builder.HasIndex(a => new { a.ClinicId, a.StartTime, a.EndTime });
        builder.HasIndex(a => new { a.PatientId, a.StartTime });
        builder.HasIndex(a => new { a.StudentId, a.StartTime });
        builder.HasIndex(a => new { a.ProfessorId, a.StartTime });
    }
}
