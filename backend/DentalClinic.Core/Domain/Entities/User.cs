using System;
using System.Collections.Generic;
using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;
using System.Text.Json.Serialization;
using DentalClinic.Core.Domain.ValueObjects;

namespace DentalClinic.Core.Domain.Entities;

public class User : Entity
{
    [Required]
    [MaxLength(255)]
    public string Name { get; set; } = string.Empty;

    [Required]
    public Email EmailAddress { get; set; } = null!;

    [Required]
    [JsonIgnore]
    public string PasswordHash { get; set; } = string.Empty;

    public CPF? CPF { get; set; }

    public DateTime? DateOfBirth { get; set; }

    [MaxLength(20)]
    public string? Phone { get; set; }

    public List<UserRole> Roles { get; set; } = new();

    public UserRole Role
    {
        get => Roles.Count > 0 ? Roles[0] : UserRole.Student;
        set => Roles = new List<UserRole> { value };
    }

    public bool IsActive { get; set; } = true;

    public bool EmailConfirmed { get; set; } = false;
    public bool MustChangePassword { get; set; } = false;
    public int FailedLoginAttempts { get; set; } = 0;
    public DateTime? LastLoginAt { get; set; }
    public DateTime? BlockedAt { get; set; }

    protected User()
    {
        Roles = new List<UserRole>();
    }

    public User(string name, Email email, string passwordHash, UserRole role = UserRole.Student)
    {
        Id = Guid.NewGuid();
        Name = name;
        EmailAddress = email;
        PasswordHash = passwordHash;
        Role = role;
        Roles = new List<UserRole> { role };
        CreatedAt = DateTime.UtcNow;
        IsActive = true;
    }

    private static DateTime? NormalizeUtc(DateTime? value)
    {
        if (!value.HasValue) return null;
        return value.Value.Kind switch
        {
            DateTimeKind.Utc => value.Value,
            DateTimeKind.Local => value.Value.ToUniversalTime(),
            _ => DateTime.SpecifyKind(value.Value, DateTimeKind.Utc),
        };
    }

    public static User Create(string name, string email, string cpf, DateTime? dateOfBirth, string? phone, Address? address, UserRole role)
    {
        return new User
        {
            Id = Guid.NewGuid(),
            Name = name,
            EmailAddress = Email.Create(email),
            CPF = !string.IsNullOrWhiteSpace(cpf) ? CPF.Create(cpf.Trim()) : null,
            DateOfBirth = NormalizeUtc(dateOfBirth),
            Phone = phone,
            Role = role,
            Roles = new List<UserRole> { role },
            CreatedAt = DateTime.UtcNow,
            IsActive = true
        };
    }

    public void Activate()
    {
        IsActive = true;
        FailedLoginAttempts = 0;
        BlockedAt = null;
        UpdatedAt = DateTime.UtcNow;
    }

    public void Deactivate()
    {
        IsActive = false;
        UpdatedAt = DateTime.UtcNow;
    }

    public void UpdateRole(UserRole newRole)
    {
        Role = newRole;
        Roles = new List<UserRole> { newRole };
        UpdatedAt = DateTime.UtcNow;
    }
    public void SetPasswordHash(string hash) => PasswordHash = hash;
    public void RequirePasswordChange(string temporaryPasswordHash)
    {
        PasswordHash = temporaryPasswordHash;
        MustChangePassword = true;
        FailedLoginAttempts = 0;
        BlockedAt = null;
        UpdatedAt = DateTime.UtcNow;
    }
    public void CompletePasswordChange(string newPasswordHash)
    {
        PasswordHash = newPasswordHash;
        MustChangePassword = false;
        FailedLoginAttempts = 0;
        BlockedAt = null;
        UpdatedAt = DateTime.UtcNow;
    }
    public void ConfirmEmail() => EmailConfirmed = true;
    [NotMapped]
    public bool IsLockedOut => BlockedAt.HasValue && BlockedAt.Value > DateTime.UtcNow;

    public void IncrementFailedLogin(int maxAttempts = 5, int lockoutMinutes = 15)
    {
        if (BlockedAt.HasValue && BlockedAt.Value <= DateTime.UtcNow)
        {
            FailedLoginAttempts = 0;
            BlockedAt = null;
        }

        FailedLoginAttempts++;
        if (FailedLoginAttempts >= maxAttempts)
        {
            BlockedAt = DateTime.UtcNow.AddMinutes(lockoutMinutes);
        }
    }

    public void ResetFailedLogin()
    {
        FailedLoginAttempts = 0;
        BlockedAt = null;
    }

    public void UpdateLoginInfo()
    {
        LastLoginAt = DateTime.UtcNow;
        FailedLoginAttempts = 0;
        BlockedAt = null;
    }
}
