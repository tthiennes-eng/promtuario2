using System.Text.Json;
using DentalClinic.Core.Domain.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.ChangeTracking;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace DentalClinic.Infrastructure.Persistence.Configurations;

public class OdontogramConfiguration : IEntityTypeConfiguration<Odontogram>
{
    public void Configure(EntityTypeBuilder<Odontogram> builder)
    {
        builder.ToTable("odontogramas");

        builder.HasKey(o => o.Id);
        builder.Property(o => o.Id).HasColumnName("id");

        builder.Property(o => o.PatientId).HasColumnName("paciente_id");

        var teethComparer = new ValueComparer<List<ToothCondition>>(
            (c1, c2) => JsonSerializer.Serialize(c1 ?? new List<ToothCondition>(), (JsonSerializerOptions?)null)
                        == JsonSerializer.Serialize(c2 ?? new List<ToothCondition>(), (JsonSerializerOptions?)null),
            c => JsonSerializer.Serialize(c ?? new List<ToothCondition>(), (JsonSerializerOptions?)null).GetHashCode(),
            c => JsonSerializer.Deserialize<List<ToothCondition>>(
                     JsonSerializer.Serialize(c ?? new List<ToothCondition>(), (JsonSerializerOptions?)null),
                     (JsonSerializerOptions?)null) ?? new List<ToothCondition>());

        builder.Property(o => o.Teeth)
            .HasColumnName("dados_dentes_json")
            .HasColumnType("jsonb")
            .HasConversion(
                v => JsonSerializer.Serialize(v ?? new List<ToothCondition>(), (JsonSerializerOptions?)null),
                v => string.IsNullOrWhiteSpace(v)
                    ? new List<ToothCondition>()
                    : JsonSerializer.Deserialize<List<ToothCondition>>(v, (JsonSerializerOptions?)null) ?? new List<ToothCondition>())
            .IsRequired()
            .Metadata.SetValueComparer(teethComparer);

        builder.Property(o => o.UpdatedBy).HasColumnName("atualizado_por");
        builder.Property(o => o.ResponsiblePair).HasColumnName("dupla_responsavel").HasMaxLength(255);
        builder.Property(o => o.CreatedAt).HasColumnName("criado_em");
        builder.Property(o => o.UpdatedAt).HasColumnName("atualizado_em");

        builder.HasOne(o => o.Patient)
            .WithMany()
            .HasForeignKey(o => o.PatientId)
            .OnDelete(DeleteBehavior.Restrict);

        builder.HasIndex(o => o.PatientId).IsUnique();
    }
}
