using DentalClinic.Core.Domain.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace DentalClinic.Infrastructure.Persistence.Configurations;

public class WaitListConfiguration : IEntityTypeConfiguration<WaitListEntry>
{
    public void Configure(EntityTypeBuilder<WaitListEntry> builder)
    {
        builder.ToTable("lista_espera");

        builder.HasKey(w => w.Id);
        builder.Property(w => w.Id).HasColumnName("id");

        builder.Property(w => w.PatientId).HasColumnName("paciente_id");
        builder.Property(w => w.ClinicId).HasColumnName("clinica_id");

        builder.Property(w => w.Specialty)
            .HasColumnName("especialidade")
            .HasConversion<int>();

        builder.Property(w => w.Priority).HasColumnName("prioridade").HasMaxLength(50);
        builder.Property(w => w.Observation).HasColumnName("observacao");
        builder.Property(w => w.IsResolved).HasColumnName("resolvido").HasDefaultValue(false).ValueGeneratedNever();
        builder.Property(w => w.QueueNumber).HasColumnName("senha_numero").HasDefaultValue(0);
        builder.Property(w => w.CreatedAt).HasColumnName("criado_em");

        builder.HasOne(w => w.Patient)
            .WithMany()
            .HasForeignKey(w => w.PatientId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasOne(w => w.Clinic)
            .WithMany()
            .HasForeignKey(w => w.ClinicId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasIndex(w => w.IsResolved);
        builder.HasIndex(w => new { w.ClinicId, w.IsResolved });
        builder.HasIndex(w => w.QueueNumber)
            .HasFilter("senha_numero > 0")
            .HasDatabaseName("IX_lista_espera_senha_numero");
        builder.HasIndex(w => new { w.PatientId, w.ClinicId })
            .IsUnique()
            .HasFilter("resolvido = false")
            .HasDatabaseName("IX_lista_espera_paciente_clinica_ativo");
    }
}
