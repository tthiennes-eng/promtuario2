using System.Security.Claims;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using DentalClinic.Infrastructure.Persistence;
using Microsoft.AspNetCore.Http;
using Microsoft.AspNetCore.Mvc;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Tests;

internal static class TestHelpers
{
    public static ApplicationDbContext CreateInMemoryDb(string? dbName = null)
    {
        var options = new DbContextOptionsBuilder<ApplicationDbContext>()
            .UseInMemoryDatabase(dbName ?? $"dental_tests_{Guid.NewGuid():N}")
            .Options;
        return new ApplicationDbContext(options);
    }

    public static T WithUser<T>(this T controller, string role, Guid? userId = null, string? name = null)
        where T : ControllerBase
    {
        var id = userId ?? Guid.NewGuid();
        var claims = new List<Claim>
        {
            new(ClaimTypes.NameIdentifier, id.ToString()),
            new(ClaimTypes.Role, role),
            new(ClaimTypes.Name, name ?? $"User-{role}")
        };
        controller.ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                User = new ClaimsPrincipal(new ClaimsIdentity(claims, "TestAuth"))
            }
        };
        return controller;
    }

    public static T WithAnonymousUser<T>(this T controller) where T : ControllerBase
    {
        controller.ControllerContext = new ControllerContext
        {
            HttpContext = new DefaultHttpContext
            {
                User = new ClaimsPrincipal(new ClaimsIdentity())
            }
        };
        return controller;
    }
}

internal sealed class InMemoryAppointmentRepo : IAppointmentRepository
{
    private readonly List<Appointment> _items;
    public InMemoryAppointmentRepo(params Appointment[] items) => _items = items.ToList();

    public Task<Appointment?> GetByIdAsync(Guid id) =>
        Task.FromResult(_items.FirstOrDefault(x => x.Id == id));

    public Task<bool> TryClaimAtomicAsync(Guid id, Guid studentId, string studentName, bool startImmediately, DateTime nowUtc)
    {
        var appt = _items.FirstOrDefault(x => x.Id == id);
        if (appt == null
            || appt.Status != AppointmentStatus.Arrived
            || (appt.StudentId.HasValue && appt.StudentId.Value != Guid.Empty))
        {
            return Task.FromResult(false);
        }
        appt.AssignStudent(studentId, studentName);
        if (startImmediately) appt.RegisterStart();
        return Task.FromResult(true);
    }

    public Task<IEnumerable<Appointment>> GetByRangeAsync(DateTime start, DateTime end, Guid? clinicId) =>
        Task.FromResult<IEnumerable<Appointment>>(_items.Where(a =>
            (!clinicId.HasValue || a.ClinicId == clinicId.Value) &&
            a.StartTime < end && a.EndTime > start).ToList());

    public Task<IEnumerable<Appointment>> GetByPatientIdAsync(Guid patientId) =>
        Task.FromResult<IEnumerable<Appointment>>(_items.Where(a => a.PatientId == patientId).ToList());

    public Task AddAsync(Appointment appointment)
    {
        _items.Add(appointment);
        return Task.CompletedTask;
    }

    public Task UpdateAsync(Appointment appointment) => Task.CompletedTask;
}

internal sealed class InMemoryTreatmentPlanRepo : ITreatmentPlanRepository
{
    private readonly List<TreatmentPlan> _plans;
    public InMemoryTreatmentPlanRepo(params TreatmentPlan[] plans) => _plans = plans.ToList();
    public Task<TreatmentPlan?> GetByIdAsync(Guid id) => Task.FromResult(_plans.FirstOrDefault(p => p.Id == id));
    public Task<TreatmentPlan?> GetActivePlanByPatientIdAsync(Guid patientId) =>
        Task.FromResult(_plans.Where(p => p.PatientId == patientId && p.Status != TreatmentPlanStatus.Cancelled)
            .OrderByDescending(p => p.CreatedAt).FirstOrDefault());
    public Task<IEnumerable<TreatmentPlan>> GetAllByPatientIdAsync(Guid patientId) =>
        Task.FromResult<IEnumerable<TreatmentPlan>>(_plans.Where(p => p.PatientId == patientId).ToList());
    public Task<IEnumerable<TreatmentPlan>> GetAllPlansAsync() => Task.FromResult<IEnumerable<TreatmentPlan>>(_plans.ToList());
    public Task<IEnumerable<TreatmentPlan>> GetPendingApprovalPlansAsync() =>
        Task.FromResult<IEnumerable<TreatmentPlan>>(_plans.Where(p => p.Status == TreatmentPlanStatus.Draft).ToList());
    public Task<Guid?> GetItemOwnerPlanIdAsync(Guid itemId) =>
        Task.FromResult<Guid?>(_plans.FirstOrDefault(p => p.Items.Any(i => i.Id == itemId))?.Id);
    public Task AddAsync(TreatmentPlan plan) { _plans.Add(plan); return Task.CompletedTask; }
    public Task UpdateAsync(TreatmentPlan plan) => Task.CompletedTask;
}

internal sealed class TrackingUserSessionRepo : IUserSessionRepository
{
    public List<Guid> RevokedUserIds { get; } = new();
    private readonly List<UserSession> _sessions = new();

    public Task<UserSession?> GetByTokenAsync(string token)
    {
        var hashed = UserSession.HashToken(token);
        var match = _sessions.FirstOrDefault(s => s.Token == hashed || s.Token == token);
        return Task.FromResult(match);
    }

    public Task<bool> HasActiveSessionAsync(Guid userId) =>
        Task.FromResult(_sessions.Any(s => s.UserId == userId && s.IsActive));

    public Task<bool> IsSessionActiveAsync(Guid sessionId, Guid userId) =>
        Task.FromResult(_sessions.Any(s => s.Id == sessionId && s.UserId == userId && s.IsActive));

    public Task AddAsync(UserSession session)
    {
        _sessions.Add(session);
        return Task.CompletedTask;
    }

    public Task UpdateAsync(UserSession session) => Task.CompletedTask;

    public Task<bool> TryRevokeAsync(Guid sessionId)
    {
        var session = _sessions.FirstOrDefault(s => s.Id == sessionId);
        if (session == null || !session.IsActive) return Task.FromResult(false);
        session.Revoke();
        return Task.FromResult(true);
    }

    public Task RevokeAllUserSessionsAsync(Guid userId)
    {
        RevokedUserIds.Add(userId);
        foreach (var s in _sessions.Where(x => x.UserId == userId && !x.IsRevoked))
            s.Revoke();
        return Task.CompletedTask;
    }

    public Task<int> PruneExpiredSessionsAsync(DateTime utcNow)
    {
        var removed = _sessions.RemoveAll(s => s.ExpiryDate < utcNow);
        return Task.FromResult(removed);
    }
}

internal sealed class InMemoryClinicRepo : IClinicRepository
{
    private readonly List<Clinic> _clinics = new();
    public Task<IEnumerable<Clinic>> GetAllAsync(bool includeInactive = false) =>
        Task.FromResult<IEnumerable<Clinic>>(includeInactive ? _clinics.ToList() : _clinics.Where(c => c.IsActive).ToList());
    public Task<Clinic?> GetByIdAsync(Guid id) => Task.FromResult(_clinics.FirstOrDefault(c => c.Id == id));
    public Task AddAsync(Clinic clinic) { _clinics.Add(clinic); return Task.CompletedTask; }
    public Task UpdateAsync(Clinic clinic) => Task.CompletedTask;
}

internal sealed class StubReportRepo : IReportRepository
{
    private readonly Dictionary<string, object> _payload;
    public StubReportRepo(Dictionary<string, object> payload) => _payload = payload;
    public Task<DashboardStats> GetDashboardStatsAsync() => Task.FromResult(new DashboardStats(0, 0, 0, 0, new List<MonthlyGrowth>()));
    public Task<IEnumerable<ProductionReport>> GetProductionByProfessionalAsync(DateTime start, DateTime end) => Task.FromResult<IEnumerable<ProductionReport>>(Array.Empty<ProductionReport>());
    public Task<ClinicMetricsReport> GetClinicMetricsAsync(DateTime start, DateTime end, Guid? clinicId) => Task.FromResult(new ClinicMetricsReport(0, 0, 0, new List<SpecialtyProductionDto>()));
    public Task<List<AcademicProductionItemDto>> GetAcademicProductionAsync(DateTime start, DateTime end, Guid? clinicId) => Task.FromResult(new List<AcademicProductionItemDto>());
    public Task<Dictionary<string, object>> GetStatisticalStudiesAsync(DateTime? start, DateTime? end, Guid? clinicId) => Task.FromResult(_payload);
}

internal sealed class EmptyUserRepo : IUserRepository
{
    public Task<User?> GetByIdAsync(Guid id) => Task.FromResult<User?>(null);
    public Task<User?> GetByEmailAsync(string email) => Task.FromResult<User?>(null);
    public Task<IEnumerable<User>> GetAllAsync(UserRole? role = null, string? search = null, bool includeEmailSearch = true) =>
        Task.FromResult<IEnumerable<User>>(Array.Empty<User>());
    public Task<IEnumerable<User>> GetByIdsAsync(IEnumerable<Guid> ids) =>
        Task.FromResult<IEnumerable<User>>(Array.Empty<User>());
    public Task AddAsync(User user) => Task.CompletedTask;
    public Task UpdateAsync(User user) => Task.CompletedTask;
}

internal sealed class InMemoryUserRepo : IUserRepository
{
    private readonly List<User> _users = new();
    public Task<User?> GetByIdAsync(Guid id) => Task.FromResult(_users.FirstOrDefault(u => u.Id == id));
    public Task<User?> GetByEmailAsync(string email) =>
        Task.FromResult(_users.FirstOrDefault(u => string.Equals(u.EmailAddress.Value, email, StringComparison.OrdinalIgnoreCase)));
    public Task<IEnumerable<User>> GetAllAsync(UserRole? role = null, string? search = null, bool includeEmailSearch = true)
    {
        IEnumerable<User> q = _users;
        if (role.HasValue)
            q = q.Where(u => u.Roles.Contains(role.Value));
        if (!string.IsNullOrWhiteSpace(search))
        {
            var term = search.Trim();
            q = q.Where(u =>
                u.Name.Contains(term, StringComparison.OrdinalIgnoreCase) ||
                (includeEmailSearch && u.EmailAddress.Value.Contains(term, StringComparison.OrdinalIgnoreCase)));
        }
        return Task.FromResult<IEnumerable<User>>(q.ToList());
    }
    public Task<IEnumerable<User>> GetByIdsAsync(IEnumerable<Guid> ids)
    {
        var set = ids.ToHashSet();
        return Task.FromResult<IEnumerable<User>>(_users.Where(u => set.Contains(u.Id)).ToList());
    }
    public Task AddAsync(User user) { _users.Add(user); return Task.CompletedTask; }
    public Task UpdateAsync(User user) => Task.CompletedTask;
}

internal sealed class StubHasher : IPasswordHasher
{
    public string HashPassword(string password) => $"hashed:{password}";
    public bool VerifyPassword(string password, string hash) => hash == $"hashed:{password}";
}

internal sealed class InMemoryNotificationRepo : INotificationRepository
{
    private readonly List<Notification> _items;
    public InMemoryNotificationRepo(params Notification[] items) => _items = items.ToList();
    public Task<IEnumerable<Notification>> GetByUserIdAsync(Guid userId) =>
        Task.FromResult<IEnumerable<Notification>>(_items.Where(n => n.UserId == userId).ToList());
    public Task<Notification?> GetByIdAsync(Guid id) => Task.FromResult(_items.FirstOrDefault(n => n.Id == id));
    public Task AddAsync(Notification notification) { _items.Add(notification); return Task.CompletedTask; }
    public Task UpdateAsync(Notification notification) => Task.CompletedTask;
    public Task DeleteAsync(Notification notification) { _items.Remove(notification); return Task.CompletedTask; }
    public Task DeleteAllByUserIdAsync(Guid userId) { _items.RemoveAll(n => n.UserId == userId); return Task.CompletedTask; }
    public Task MarkAllAsReadAsync(Guid userId)
    {
        foreach (var n in _items.Where(x => x.UserId == userId)) n.MarkAsRead();
        return Task.CompletedTask;
    }
}
