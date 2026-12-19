using DentalClinic.Core.Domain.ValueObjects;

namespace DentalClinic.Core.Domain.Entities;

/// <summary>
/// Entidade que representa uma clínica (especialidade) no sistema.
/// </summary>
public sealed class Clinic : Entity
{
    /// <summary>
    /// Nome da clínica/especialidade.
    /// </summary>
    public string Name { get; private set; } = string.Empty;

    /// <summary>
    /// Descrição detalhada da clínica.
    /// </summary>
    public string Description { get; private set; } = string.Empty;

    /// <summary>
    /// Especialidade dentária da clínica.
    /// </summary>
    public Specialty Specialty { get; private set; }

    /// <summary>
    /// Endereço da clínica (Value Object).
    /// </summary>
    public Address Address { get; private set; } = null!;

    /// <summary>
    /// Localização física da clínica (bloco/sala).
    /// </summary>
    public string Location { get; private set; } = string.Empty;

    /// <summary>
    /// Capacidade máxima de pacientes simultâneos.
    /// </summary>
    public int MaxCapacity { get; private set; }

    /// <summary>
    /// ID do professor coordenador da clínica.
    /// </summary>
    public Guid CoordinatorUserId { get; private set; }

    /// <summary>
    /// Status da clínica.
    /// </summary>
    public bool IsActive { get; private set; }

    /// <summary>
    /// Horário de abertura (formato HH:mm).
    /// </summary>
    public string OpeningTime { get; private set; } = string.Empty;

    /// <summary>
    /// Horário de fechamento (formato HH:mm).
    /// </summary>
    public string ClosingTime { get; private set; } = string.Empty;

    /// <summary>
    /// Duração padrão do slot de agendamento em minutos.
    /// </summary>
    public int SlotDurationMinutes { get; private set; } = 60;

    /// <summary>
    /// Metadados adicionais da clínica em formato JSON (ex.: turnos, regras, observações).
    /// </summary>
    public string? MetadataJson { get; private set; }

    private Clinic()
    {
        Name = string.Empty;
        Description = string.Empty;
        Location = string.Empty;
        Specialty = Specialty.IntegratedClinic;
        OpeningTime = "08:00";
        ClosingTime = "18:00";
        MaxCapacity = 1;
        SlotDurationMinutes = 60;
        Address = Address.Create(".", ".", null, ".", ".", "MA", "00000-000");
    }

    /// <summary>
    /// Cria uma nova clínica com validações.
    /// </summary>
    public static Clinic CreateBasic(
        string name,
        string description,
        int maxCapacity,
        int startHour,
        int endHour,
        string? location = null,
        int slotDurationMinutes = 60,
        string? metadataJson = null,
        Specialty? specialty = null,
        string? openingTime = null,
        string? closingTime = null)
    {
        ValidateName(name);
        ValidateCapacity(maxCapacity);
        var opening = !string.IsNullOrWhiteSpace(openingTime) ? openingTime.Trim() : $"{startHour:00}:00";
        var closing = !string.IsNullOrWhiteSpace(closingTime) ? closingTime.Trim() : $"{endHour:00}:00";
        ValidateTime(opening);
        ValidateTime(closing);
        ValidateOpeningClosingTimes(opening, closing);

        var trimmedName = name.Trim();
        var safeDescription = string.IsNullOrWhiteSpace(description)
            ? $"Clínica {trimmedName}"
            : description.Trim();
        var loc = location?.Trim() ?? string.Empty;
        var city = string.IsNullOrWhiteSpace(loc) ? "." : loc;

        return new Clinic
        {
            Name = trimmedName,
            Description = safeDescription,
            Location = loc,
            Specialty = specialty.HasValue && Enum.IsDefined(typeof(Specialty), specialty.Value)
                ? specialty.Value
                : Specialty.IntegratedClinic,
            Address = Address.Create(".", ".", null, ".", city, "MA", "00000-000"),
            MaxCapacity = maxCapacity,
            CoordinatorUserId = Guid.Empty,
            OpeningTime = opening,
            ClosingTime = closing,
            SlotDurationMinutes = slotDurationMinutes > 0 ? slotDurationMinutes : 60,
            MetadataJson = string.IsNullOrWhiteSpace(metadataJson) ? null : metadataJson.Trim(),
            IsActive = true
        };
    }

    public static Clinic Restore(
        Guid id,
        string name,
        string description,
        Specialty specialty,
        int maxCapacity,
        string openingTime,
        string closingTime,
        bool isActive,
        string? location,
        int slotDurationMinutes,
        DateTime createdAt,
        DateTime? updatedAt,
        string? metadataJson)
    {
        var trimmedName = string.IsNullOrWhiteSpace(name) ? "Clínica" : name.Trim();
        var loc = location?.Trim() ?? string.Empty;
        var city = string.IsNullOrWhiteSpace(loc) ? "." : loc;
        var resolvedSpecialty = Enum.IsDefined(typeof(Specialty), specialty)
            ? specialty
            : Specialty.IntegratedClinic;

        return new Clinic
        {
            Id = id,
            Name = trimmedName,
            Description = description?.Trim() ?? string.Empty,
            Specialty = resolvedSpecialty,
            Location = loc,
            Address = Address.Create(".", ".", null, ".", city, "MA", "00000-000"),
            MaxCapacity = maxCapacity > 0 ? maxCapacity : 1,
            CoordinatorUserId = Guid.Empty,
            OpeningTime = string.IsNullOrWhiteSpace(openingTime) ? "08:00" : openingTime.Trim(),
            ClosingTime = string.IsNullOrWhiteSpace(closingTime) ? "18:00" : closingTime.Trim(),
            SlotDurationMinutes = slotDurationMinutes > 0 ? slotDurationMinutes : 60,
            IsActive = isActive,
            CreatedAt = createdAt == default ? DateTime.UtcNow : createdAt,
            UpdatedAt = updatedAt,
            MetadataJson = string.IsNullOrWhiteSpace(metadataJson) ? null : metadataJson.Trim()
        };
    }

    public void UpdateBasic(
        string name,
        string? description,
        int maxCapacity,
        int startHour,
        int endHour,
        bool isActive,
        string? location = null,
        int slotDurationMinutes = 60,
        string? metadataJson = null,
        bool updateMetadata = false,
        Specialty? specialty = null,
        string? openingTime = null,
        string? closingTime = null)
    {
        ValidateName(name);
        ValidateCapacity(maxCapacity);
        var opening = !string.IsNullOrWhiteSpace(openingTime) ? openingTime.Trim() : $"{startHour:00}:00";
        var closing = !string.IsNullOrWhiteSpace(closingTime) ? closingTime.Trim() : $"{endHour:00}:00";
        ValidateTime(opening);
        ValidateTime(closing);
        ValidateOpeningClosingTimes(opening, closing);

        Name = name.Trim();
        Description = string.IsNullOrWhiteSpace(description) ? $"Clínica {Name}" : description.Trim();
        Location = location?.Trim() ?? string.Empty;
        if (specialty.HasValue && Enum.IsDefined(typeof(Specialty), specialty.Value))
        {
            Specialty = specialty.Value;
        }
        MaxCapacity = maxCapacity;
        OpeningTime = opening;
        ClosingTime = closing;
        SlotDurationMinutes = slotDurationMinutes > 0 ? slotDurationMinutes : 60;
        IsActive = isActive;
        if (updateMetadata)
        {
            MetadataJson = string.IsNullOrWhiteSpace(metadataJson) ? null : metadataJson.Trim();
        }
        if (!string.IsNullOrWhiteSpace(Location))
        {
            Address = Address.Create(".", ".", null, ".", Location, "MA", "00000-000");
        }
        UpdatedAt = DateTime.UtcNow;
    }

    public static Clinic Create(
        string name,
        string description,
        Specialty specialty,
        Address address,
        int maxCapacity,
        Guid coordinatorUserId,
        string openingTime,
        string closingTime)
    {
        ValidateName(name);
        ValidateDescription(description);
        ValidateCapacity(maxCapacity);
        ValidateTime(openingTime);
        ValidateTime(closingTime);
        ValidateOpeningClosingTimes(openingTime, closingTime);

        if (coordinatorUserId == Guid.Empty)
            throw new InvalidOperationException("ID do coordenador não pode ser vazio.");

        var clinic = new Clinic
        {
            Name = name.Trim(),
            Description = description.Trim(),
            Specialty = specialty,
            Address = address,
            MaxCapacity = maxCapacity,
            CoordinatorUserId = coordinatorUserId,
            OpeningTime = openingTime,
            ClosingTime = closingTime,
            IsActive = true
        };

        return clinic;
    }

    /// <summary>
    /// Desativa a clínica.
    /// </summary>
    public void Deactivate()
    {
        IsActive = false;
        UpdatedAt = DateTime.UtcNow;
    }

    /// <summary>
    /// Ativa a clínica.
    /// </summary>
    public void Activate()
    {
        IsActive = true;
        UpdatedAt = DateTime.UtcNow;
    }

    /// <summary>
    /// Atualiza os horários de funcionamento.
    /// </summary>
    /// <param name="openingTime">Novo horário de abertura (HH:mm).</param>
    /// <param name="closingTime">Novo horário de fechamento (HH:mm).</param>
    public void UpdateOperatingHours(string openingTime, string closingTime)
    {
        ValidateTime(openingTime);
        ValidateTime(closingTime);
        ValidateOpeningClosingTimes(openingTime, closingTime);

        OpeningTime = openingTime;
        ClosingTime = closingTime;
        UpdatedAt = DateTime.UtcNow;
    }

    private static void ValidateName(string name)
    {
        if (string.IsNullOrWhiteSpace(name))
            throw new InvalidOperationException("Nome da clínica não pode ser vazio.");

        var trimmed = name.Trim();
        if (trimmed.Length < 3)
            throw new InvalidOperationException("Nome deve ter no mínimo 3 caracteres.");

        if (trimmed.Length > 255)
            throw new InvalidOperationException("Nome não pode ter mais de 255 caracteres.");
    }

    private static void ValidateDescription(string description)
    {
        if (string.IsNullOrWhiteSpace(description))
            throw new InvalidOperationException("Descrição não pode ser vazia.");

        var trimmed = description.Trim();
        if (trimmed.Length < 10)
            throw new InvalidOperationException("Descrição deve ter no mínimo 10 caracteres.");

        if (trimmed.Length > 1000)
            throw new InvalidOperationException("Descrição não pode ter mais de 1000 caracteres.");
    }

    private static void ValidateCapacity(int maxCapacity)
    {
        if (maxCapacity < 1)
            throw new InvalidOperationException("Capacidade máxima deve ser no mínimo 1.");

        if (maxCapacity > 1000)
            throw new InvalidOperationException("Capacidade máxima não pode exceder 1000.");
    }

    private static void ValidateTime(string time)
    {
        if (string.IsNullOrWhiteSpace(time))
            throw new InvalidOperationException("Horário não pode ser vazio.");

        if (!System.Text.RegularExpressions.Regex.IsMatch(time, @"^([01]?[0-9]|2[0-3]):[0-5][0-9]$"))
            throw new InvalidOperationException("Horário deve estar no formato HH:mm.");
    }

    private static void ValidateOpeningClosingTimes(string openingTime, string closingTime)
    {
        var opening = TimeOnly.Parse(openingTime);
        var closing = TimeOnly.Parse(closingTime);

        if (opening >= closing)
            throw new InvalidOperationException("Horário de abertura deve ser antes do horário de fechamento.");
    }
}
