using Microsoft.EntityFrameworkCore;
using DentalClinic.Core.Domain.Entities;
using System.Reflection;

namespace DentalClinic.Infrastructure.Persistence;

/// <summary>
/// Contexto principal do Banco de Dados PostgreSQL.
/// Implementa o padrão Data Mapper através do EF Core.
/// </summary>
public class ApplicationDbContext : DbContext
{
    public ApplicationDbContext(DbContextOptions<ApplicationDbContext> options) : base(options)
    {
    }

    public DbSet<User> Users => Set<User>();
    public DbSet<Patient> Patients => Set<Patient>();
    public DbSet<Clinic> Clinics => Set<Clinic>();
    public DbSet<Appointment> Appointments => Set<Appointment>();
    public DbSet<Evolution> Evolutions => Set<Evolution>();
    public DbSet<Odontogram> Odontograms => Set<Odontogram>();
    public DbSet<Anexo> Anexos => Set<Anexo>();
    public DbSet<Prescription> Prescriptions => Set<Prescription>();
    public DbSet<MedicalCertificate> Certificates => Set<MedicalCertificate>();
    public DbSet<Anamnese> Anamneses => Set<Anamnese>();
    public DbSet<UserSession> UserSessions => Set<UserSession>();
    public DbSet<LogAuditoria> LogsAuditoria => Set<LogAuditoria>();
    public DbSet<MedicalRecord> MedicalRecords => Set<MedicalRecord>();
    public DbSet<Attachment> Attachments => Set<Attachment>();
    public DbSet<TreatmentPlan> TreatmentPlans => Set<TreatmentPlan>();
    public DbSet<TreatmentItem> TreatmentItems => Set<TreatmentItem>();
    public DbSet<WaitListEntry> WaitListEntries => Set<WaitListEntry>();
    public DbSet<PatientChangeLog> PatientChangeLogs => Set<PatientChangeLog>();
    public DbSet<ClinicalSheetRecord> ClinicalSheets => Set<ClinicalSheetRecord>();
    public DbSet<Notification> Notifications => Set<Notification>();
    public DbSet<Procedure> Procedures => Set<Procedure>();

    protected override void OnModelCreating(ModelBuilder modelBuilder)
    {
        // Aplica automaticamente todas as configurações que implementam IEntityTypeConfiguration
        modelBuilder.ApplyConfigurationsFromAssembly(Assembly.GetExecutingAssembly());

        // Configura Address como tipo sem chave (Value Object) para Patient
        modelBuilder.Entity<Patient>()
            .OwnsOne(p => p.Address, addressBuilder =>
            {
                addressBuilder.Property(a => a.Street).HasColumnName("endereco_rua");
                addressBuilder.Property(a => a.Number).HasColumnName("endereco_numero");
                addressBuilder.Property(a => a.Complement).HasColumnName("endereco_complemento");
                addressBuilder.Property(a => a.Neighborhood).HasColumnName("endereco_bairro");
                addressBuilder.Property(a => a.City).HasColumnName("endereco_cidade");
                addressBuilder.Property(a => a.State).HasColumnName("endereco_estado");
                addressBuilder.Property(a => a.ZipCode).HasColumnName("endereco_cep");
            });

        modelBuilder.Entity<ClinicalSheetRecord>(entity =>
        {
            entity.ToTable("prontuario_fichas");
            entity.HasKey(e => e.Id);
            entity.Property(e => e.Id).HasColumnName("id");
            entity.Property(e => e.PatientId).HasColumnName("paciente_id");
            entity.Property(e => e.SheetType).HasColumnName("tipo").HasMaxLength(64).IsRequired();
            entity.Property(e => e.DataJson).HasColumnName("dados_json").HasColumnType("jsonb").IsRequired();
            entity.Property(e => e.Version).HasColumnName("versao");
            entity.Property(e => e.CreatedByUserId).HasColumnName("criado_por");
            entity.Property(e => e.ResponsiblePair).HasColumnName("dupla_responsavel").HasMaxLength(255);
            entity.Property(e => e.CreatedAt).HasColumnName("criado_em");
            entity.Property(e => e.UpdatedAt).HasColumnName("atualizado_em");
            entity.HasOne<Patient>()
                .WithMany()
                .HasForeignKey(e => e.PatientId)
                .OnDelete(DeleteBehavior.Restrict);
            entity.HasIndex(e => new { e.PatientId, e.SheetType, e.Version }).IsUnique();
        });

        base.OnModelCreating(modelBuilder);
    }

    private void ApplyAuditAndUtcNormalization()
    {
        foreach (var entry in ChangeTracker.Entries<Entity>())
        {
            if (entry.State == EntityState.Added && entry.Entity.CreatedAt == default)
            {
                entry.Entity.CreatedAt = DateTime.UtcNow;
            }
            if (entry.State == EntityState.Modified)
            {
                entry.Entity.UpdatedAt = DateTime.UtcNow;
            }
        }

        foreach (var entry in ChangeTracker.Entries())
        {
            if (entry.State != EntityState.Added && entry.State != EntityState.Modified)
            {
                continue;
            }

            foreach (var property in entry.Properties)
            {
                if (property.CurrentValue is DateTime dt)
                {
                    if (dt.Kind == DateTimeKind.Unspecified)
                    {
                        property.CurrentValue = DateTime.SpecifyKind(dt, DateTimeKind.Utc);
                    }
                    else if (dt.Kind == DateTimeKind.Local)
                    {
                        property.CurrentValue = dt.ToUniversalTime();
                    }
                }
            }
        }
    }

    public override int SaveChanges()
    {
        ApplyAuditAndUtcNormalization();
        return base.SaveChanges();
    }

    public override int SaveChanges(bool acceptAllChangesOnSuccess)
    {
        ApplyAuditAndUtcNormalization();
        return base.SaveChanges(acceptAllChangesOnSuccess);
    }

    public override Task<int> SaveChangesAsync(CancellationToken cancellationToken = default)
    {
        ApplyAuditAndUtcNormalization();
        return base.SaveChangesAsync(cancellationToken);
    }

    public override Task<int> SaveChangesAsync(bool acceptAllChangesOnSuccess, CancellationToken cancellationToken = default)
    {
        ApplyAuditAndUtcNormalization();
        return base.SaveChangesAsync(acceptAllChangesOnSuccess, cancellationToken);
    }
}
