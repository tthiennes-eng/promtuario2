using DentalClinic.Core.Domain.Entities;
using Microsoft.EntityFrameworkCore;
using Microsoft.EntityFrameworkCore.Metadata.Builders;

namespace DentalClinic.Infrastructure.Persistence.Configurations;

public class UserSessionConfiguration : IEntityTypeConfiguration<UserSession>
{
    public void Configure(EntityTypeBuilder<UserSession> builder)
    {
        builder.ToTable("UserSessions");

        builder.HasKey(s => s.Id);

        builder.Property(s => s.UserId)
            .IsRequired();

        builder.Property(s => s.Token)
            .IsRequired()
            .HasMaxLength(128);

        builder.Property(s => s.ExpiryDate)
            .IsRequired();

        builder.Property(s => s.IsRevoked)
            .IsRequired()
            .HasDefaultValue(false);

        builder.Property(s => s.CreatedByIp)
            .HasMaxLength(45);

        builder.HasOne<User>()
            .WithMany()
            .HasForeignKey(s => s.UserId)
            .OnDelete(DeleteBehavior.Cascade);

        builder.HasIndex(s => s.Token).IsUnique();
        builder.HasIndex(s => s.UserId);
        builder.HasIndex(s => new { s.UserId, s.IsRevoked, s.ExpiryDate });
    }
}
