using DentalClinic.Core.Domain.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace DentalClinic.Infrastructure.Persistence.Configurations;

public class TreatmentItemConfiguration : IEntityTypeConfiguration<TreatmentItem>
{
    public void Configure(EntityTypeBuilder<TreatmentItem> builder)
    {
        builder.ToTable("TreatmentItems");

        builder.HasKey(i => i.Id);

        builder.Property(i => i.ProcedureName)
            .IsRequired()
            .HasMaxLength(255);

        builder.Property(i => i.Value)
            .HasPrecision(12, 2);

        builder.Property(i => i.Status)
            .HasConversion<int>()
            .IsRequired();

        builder.Property(i => i.Observation)
            .HasMaxLength(1000);

        builder.HasIndex(i => i.TreatmentPlanId);
    }
}
