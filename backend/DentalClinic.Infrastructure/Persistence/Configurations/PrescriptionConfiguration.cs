using System.Text.Json;
using DentalClinic.Core.Domain.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.ChangeTracking;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace DentalClinic.Infrastructure.Persistence.Configurations;

public class PrescriptionConfiguration : IEntityTypeConfiguration<Prescription>
{
    public void Configure(EntityTypeBuilder<Prescription> builder)
    {
        builder.ToTable("receitas");

        builder.HasKey(p => p.Id);

        builder.Property(p => p.Observations)
            .HasMaxLength(1000);

        var itemsComparer = new ValueComparer<List<PrescriptionItem>>(
            (c1, c2) => JsonSerializer.Serialize(c1 ?? new List<PrescriptionItem>(), (JsonSerializerOptions?)null)
                        == JsonSerializer.Serialize(c2 ?? new List<PrescriptionItem>(), (JsonSerializerOptions?)null),
            c => JsonSerializer.Serialize(c ?? new List<PrescriptionItem>(), (JsonSerializerOptions?)null).GetHashCode(),
            c => JsonSerializer.Deserialize<List<PrescriptionItem>>(
                     JsonSerializer.Serialize(c ?? new List<PrescriptionItem>(), (JsonSerializerOptions?)null),
                     (JsonSerializerOptions?)null) ?? new List<PrescriptionItem>());

        builder.Property(p => p.Items)
            .HasColumnType("jsonb")
            .HasConversion(
                v => JsonSerializer.Serialize(v ?? new List<PrescriptionItem>(), (JsonSerializerOptions?)null),
                v => string.IsNullOrWhiteSpace(v)
                    ? new List<PrescriptionItem>()
                    : JsonSerializer.Deserialize<List<PrescriptionItem>>(v, (JsonSerializerOptions?)null) ?? new List<PrescriptionItem>())
            .IsRequired()
            .Metadata.SetValueComparer(itemsComparer);

        builder.Property(p => p.ResponsiblePair)
            .HasColumnName("dupla_responsavel")
            .HasMaxLength(255);

        builder.HasOne(p => p.Patient)
            .WithMany()
            .HasForeignKey(p => p.PatientId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasOne(p => p.Doctor)
            .WithMany()
            .HasForeignKey(p => p.DoctorId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasOne<Clinic>()
            .WithMany()
            .HasForeignKey(p => p.ClinicId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasIndex(p => p.PatientId);
        builder.HasIndex(p => p.ClinicId);
        builder.HasIndex(p => p.CreatedAt);
    }
}
