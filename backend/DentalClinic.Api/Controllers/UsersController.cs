using System.Security.Claims;
using DentalClinic.Api.Hubs;
using DentalClinic.Core.Application.DTOs;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using Microsoft.AspNetCore.Authorization;
using Microsoft.AspNetCore.Mvc;
using Microsoft.AspNetCore.SignalR;

namespace DentalClinic.Api.Controllers;

/// <summary>
/// Controller para gestão de usuários (Colaboradores, Professores, Alunos).
/// Listagem disponível para usuários autenticados (seletores de agenda/evolução);
/// operações de escrita restritas a Administradores e Coordenadores.
/// </summary>
[Authorize]
[ApiController]
[Route("api/[controller]")]
public class UsersController : ControllerBase
{
    private readonly IUserRepository _userRepository;
    private readonly IPasswordHasher _passwordHasher;
    private readonly ILogger<UsersController> _logger;
    private readonly IUserSessionRepository? _userSessionRepository;
    private readonly IHubContext<ClinicHub>? _hubContext;

    public UsersController(
        IUserRepository userRepository,
        IPasswordHasher passwordHasher,
        ILogger<UsersController> logger,
        IUserSessionRepository? userSessionRepository = null,
        IHubContext<ClinicHub>? hubContext = null)
    {
        _userRepository = userRepository;
        _passwordHasher = passwordHasher;
        _logger = logger;
        _userSessionRepository = userSessionRepository;
        _hubContext = hubContext;
    }

    private bool IsCoordinatorOnly =>
        User?.IsInRole("Coordinator") == true && !(User?.IsInRole("Admin") == true);

    private Guid? CurrentUserId
    {
        get
        {
            var raw = User?.FindFirst(ClaimTypes.NameIdentifier)?.Value;
            return Guid.TryParse(raw, out var id) ? id : null;
        }
    }

    private static bool TryParseUserRole(string? raw, out UserRole role)
    {
        role = UserRole.Student;
        if (string.IsNullOrWhiteSpace(raw)) return false;

        if (Enum.TryParse<UserRole>(raw.Trim(), true, out role) &&
            Enum.IsDefined(typeof(UserRole), role))
            return true;

        switch (raw.Trim().ToLowerInvariant())
        {
            case "administrador":
            case "administrator":
                role = UserRole.Admin;
                return true;
            case "coordenador":
                role = UserRole.Coordinator;
                return true;
            case "professor":
                role = UserRole.Professor;
                return true;
            case "aluno":
            case "estudante":
                role = UserRole.Student;
                return true;
            case "recepcionista":
                role = UserRole.Receptionist;
                return true;
            case "secretaria":
            case "secretária":
                role = UserRole.Secretary;
                return true;
            default:
                return false;
        }
    }

    /// <summary>
    /// Lista usuários com filtros reais de papel e busca textual.
    /// </summary>
    [HttpGet]
    public async Task<IActionResult> Get([FromQuery] string? role = null, [FromQuery] string? search = null)
    {
        UserRole? userRole = null;
        if (!string.IsNullOrWhiteSpace(role))
        {
            if (!TryParseUserRole(role, out var parsedRole))
            {
                return BadRequest(new { message = "Papel de usuário inválido no filtro." });
            }
            userRole = parsedRole;
        }

        var canViewSensitiveInfo = User?.IsInRole("Admin") == true || User?.IsInRole("Coordinator") == true;
        // Impede oráculo de enumeração de e-mails para perfis não administrativos (HIGH-08)
        var users = await _userRepository.GetAllAsync(userRole, search, includeEmailSearch: canViewSensitiveInfo);

        var userDtos = users.Select(u =>
        {
            var primaryRole = u.Roles?.FirstOrDefault() ?? default;
            var roleName = (primaryRole != default ? primaryRole : u.Role).ToString();
            return new UserDto(
                u.Id,
                u.Name,
                canViewSensitiveInfo ? u.EmailAddress.Value : string.Empty,
                roleName,
                u.IsActive,
                canViewSensitiveInfo && u.MustChangePassword
            );
        });

        return Ok(userDtos);
    }

    /// <summary>
    /// Obtém os detalhes de um usuário específico.
    /// </summary>
    [HttpGet("{id}")]
    public async Task<IActionResult> GetById(Guid id)
    {
        var user = await _userRepository.GetByIdAsync(id);
        if (user == null) return NotFound();

        var canViewSensitiveInfo =
            User?.IsInRole("Admin") == true ||
            User?.IsInRole("Coordinator") == true ||
            CurrentUserId == user.Id;

        var primaryRole = user.Roles?.FirstOrDefault() ?? default;
        var roleName = (primaryRole != default ? primaryRole : user.Role).ToString();

        return Ok(new UserDto(
            user.Id,
            user.Name,
            canViewSensitiveInfo ? user.EmailAddress.Value : string.Empty,
            roleName,
            user.IsActive,
            canViewSensitiveInfo && user.MustChangePassword));
    }

    /// <summary>
    /// Cadastra um novo usuário.
    /// </summary>
    [HttpPost]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> Create([FromBody] CreateUserRequest request)
    {
        if (string.IsNullOrWhiteSpace(request.Name) || string.IsNullOrWhiteSpace(request.Email) || string.IsNullOrWhiteSpace(request.Password))
        {
            return BadRequest(new { message = "Nome, e-mail e senha são obrigatórios." });
        }

        var trimmedName = request.Name.Trim();
        if (trimmedName.Length < 2 || trimmedName.Length > 255)
        {
            return BadRequest(new { message = "Nome deve ter entre 2 e 255 caracteres." });
        }

        var normalizedEmail = request.Email.Trim().ToLowerInvariant();
        if (normalizedEmail.Length > 255)
        {
            return BadRequest(new { message = "E-mail deve ter no máximo 255 caracteres." });
        }

        if (request.Password.Length < 8 || request.Password.Length > 256)
        {
            return BadRequest(new { message = "A senha deve ter entre 8 e 256 caracteres." });
        }

        var trimmedPhone = string.IsNullOrWhiteSpace(request.Phone) ? null : request.Phone.Trim();
        if (trimmedPhone != null && trimmedPhone.Length > 20)
        {
            return BadRequest(new { message = "Telefone deve ter no máximo 20 caracteres." });
        }

        if (!TryParseUserRole(request.Role, out var role))
        {
            return BadRequest(new { message = "Papel de usuário inválido." });
        }

        if (IsCoordinatorOnly && role == UserRole.Admin)
        {
            return Forbid();
        }

        if (await _userRepository.GetByEmailAsync(normalizedEmail) != null)
        {
            return Conflict(new { message = "Já existe um usuário cadastrado com este e-mail." });
        }

        try
        {
            var user = DentalClinic.Core.Domain.Entities.User.Create(
                trimmedName,
                normalizedEmail,
                request.CPF ?? string.Empty,
                request.DateOfBirth,
                trimmedPhone,
                address: null,
                role
            );

            user.SetPasswordHash(_passwordHasher.HashPassword(request.Password));
            user.ConfirmEmail();
            user.Activate();

            await _userRepository.AddAsync(user);

            return CreatedAtAction(
                nameof(GetById),
                new { id = user.Id },
                new UserDto(user.Id, user.Name, user.EmailAddress.Value, user.Role.ToString(), user.IsActive));
        }
        catch (InvalidOperationException ex)
        {
            return BadRequest(new { message = ex.Message });
        }
        catch (Exception ex)
        {
            var root = ex;
            while (root.InnerException != null) root = root.InnerException;
            if (root.Message.Contains("23505", StringComparison.OrdinalIgnoreCase))
            {
                return Conflict(new { message = "Já existe um usuário com este e-mail ou CPF." });
            }
            _logger.LogError(ex, "Erro ao criar usuário.");
            return StatusCode(500, new { message = "Erro interno ao cadastrar usuário." });
        }
    }

    private static bool IsAdminUser(User user) =>
        (user.Roles != null && user.Roles.Contains(UserRole.Admin)) || user.Role == UserRole.Admin;

    /// <summary>
    /// Altera o status de ativação de um usuário.
    /// </summary>
    [HttpPatch("{id}/status")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> ToggleStatus(Guid id, [FromBody] ToggleStatusRequest request)
    {
        if (!request.Active && CurrentUserId.HasValue && CurrentUserId.Value == id)
            return BadRequest(new { message = "Você não pode desativar a própria conta." });

        var user = await _userRepository.GetByIdAsync(id);
        if (user == null) return NotFound();

        if (IsCoordinatorOnly && IsAdminUser(user))
            return Forbid();

        if (request.Active) user.Activate();
        else user.Deactivate();

        await _userRepository.UpdateAsync(user);
        if (!request.Active)
        {
            if (_userSessionRepository != null)
            {
                await _userSessionRepository.RevokeAllUserSessionsAsync(id);
            }
            await ClinicHub.RevokeUserConnectionsAsync(_hubContext, id);
        }
        return NoContent();
    }

    /// <summary>
    /// Altera o papel (perfil de acesso) de um usuário.
    /// </summary>
    [HttpPatch("{id}/role")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> UpdateRole(Guid id, [FromBody] UpdateRoleRequest request)
    {
        if (!TryParseUserRole(request.Role, out var newRole))
            return BadRequest("Papel de usuário inválido.");

        var user = await _userRepository.GetByIdAsync(id);
        if (user == null) return NotFound();

        var isTargetAdmin = IsAdminUser(user);
        if (CurrentUserId.HasValue && CurrentUserId.Value == id && isTargetAdmin && newRole != UserRole.Admin)
            return BadRequest(new { message = "Você não pode remover o próprio perfil de Administrador." });

        if (IsCoordinatorOnly && (newRole == UserRole.Admin || isTargetAdmin))
            return Forbid();

        var previousRoles = (user.Roles != null && user.Roles.Count > 0
                ? user.Roles
                : new List<UserRole> { user.Role })
            .ToHashSet();
        var roleChanged = !previousRoles.SetEquals(new[] { newRole });
        user.UpdateRole(newRole);
        await _userRepository.UpdateAsync(user);
        if (roleChanged)
        {
            if (_userSessionRepository != null)
            {
                await _userSessionRepository.RevokeAllUserSessionsAsync(id);
            }
            await ClinicHub.RevokeUserConnectionsAsync(_hubContext, id);
        }
        return NoContent();
    }

    /// <summary>
    /// Gera uma senha temporária criptograficamente segura para o usuário e ativa MustChangePassword = true,
    /// revogando todas as sessões e conexões SignalR ativas.
    /// </summary>
    [HttpPost("{id}/reset-password")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> ResetPassword(Guid id)
    {
        if (CurrentUserId.HasValue && CurrentUserId.Value == id)
            return BadRequest(new { message = "Utilize a opção 'Alterar Senha' para modificar a sua própria senha." });

        var user = await _userRepository.GetByIdAsync(id);
        if (user == null) return NotFound(new { message = "Usuário não encontrado." });

        if (IsCoordinatorOnly && IsAdminUser(user))
            return Forbid();

        var temporaryPassword = GenerateTemporaryPassword(12);
        var hash = _passwordHasher.HashPassword(temporaryPassword);
        user.RequirePasswordChange(hash);
        await _userRepository.UpdateAsync(user);

        if (_userSessionRepository != null)
        {
            await _userSessionRepository.RevokeAllUserSessionsAsync(id);
        }
        await ClinicHub.RevokeUserConnectionsAsync(_hubContext, id);

        _logger.LogInformation("Senha temporária gerada para o usuário {TargetUserId} por {ActorUserId}.", id, CurrentUserId);

        return Ok(new
        {
            userId = user.Id,
            userName = user.Name,
            temporaryPassword,
            mustChangePassword = true,
            message = "Senha temporária gerada com sucesso. O usuário deverá alterá-la no primeiro login."
        });
    }

    /// <summary>
    /// Exclui permanentemente um usuário sem registros clínicos/acadêmicos vinculados.
    /// Usuários com histórico clínico devem ser apenas desativados para preservação legal do prontuário.
    /// </summary>
    [HttpDelete("{id}")]
    [Authorize(Roles = "Admin,Coordinator")]
    public async Task<IActionResult> Delete(Guid id)
    {
        if (CurrentUserId.HasValue && CurrentUserId.Value == id)
            return BadRequest(new { message = "Você não pode excluir a própria conta." });

        var user = await _userRepository.GetByIdAsync(id);
        if (user == null) return NotFound(new { message = "Usuário não encontrado." });

        if (IsCoordinatorOnly && IsAdminUser(user))
            return Forbid();

        if (IsAdminUser(user) && user.IsActive)
        {
            var allUsers = await _userRepository.GetAllAsync();
            var otherActiveAdmins = allUsers.Count(u => u.Id != id && u.IsActive && IsAdminUser(u));
            if (otherActiveAdmins == 0)
                return BadRequest(new { message = "Não é possível excluir o único Administrador ativo do sistema." });
        }

        if (await _userRepository.HasClinicalOrAcademicReferencesAsync(id))
        {
            return Conflict(new
            {
                message = "Este usuário possui registros clínicos ou acadêmicos vinculados e não pode ser excluído permanentemente. Desative a conta no interruptor de status para bloquear o acesso preservando o histórico."
            });
        }

        try
        {
            if (_userSessionRepository != null)
            {
                await _userSessionRepository.RevokeAllUserSessionsAsync(id);
            }
            await ClinicHub.RevokeUserConnectionsAsync(_hubContext, id);

            await _userRepository.DeleteAsync(user);
            _logger.LogInformation("Usuário {TargetUserId} excluído por {ActorUserId}.", id, CurrentUserId);
            return NoContent();
        }
        catch (Exception ex)
        {
            var root = ex;
            while (root.InnerException != null) root = root.InnerException;
            if (root.Message.Contains("23503", StringComparison.OrdinalIgnoreCase) ||
                root.Message.Contains("foreign key", StringComparison.OrdinalIgnoreCase))
            {
                return Conflict(new
                {
                    message = "Este usuário possui registros vinculados no banco de dados e não pode ser excluído. Desative a conta para bloquear o acesso."
                });
            }
            _logger.LogError(ex, "Erro ao excluir usuário {TargetUserId}.", id);
            return StatusCode(500, new { message = "Erro interno ao excluir usuário." });
        }
    }

    private static string GenerateTemporaryPassword(int length)
    {
        const string upper = "ABCDEFGHJKLMNPQRSTUVWXYZ";
        const string lower = "abcdefghijkmnopqrstuvwxyz";
        const string digits = "23456789";
        const string symbols = "!@#$%&*";
        const string all = upper + lower + digits + symbols;

        var chars = new char[Math.Max(10, length)];
        chars[0] = upper[System.Security.Cryptography.RandomNumberGenerator.GetInt32(upper.Length)];
        chars[1] = lower[System.Security.Cryptography.RandomNumberGenerator.GetInt32(lower.Length)];
        chars[2] = digits[System.Security.Cryptography.RandomNumberGenerator.GetInt32(digits.Length)];
        chars[3] = symbols[System.Security.Cryptography.RandomNumberGenerator.GetInt32(symbols.Length)];
        for (var i = 4; i < chars.Length; i++)
        {
            chars[i] = all[System.Security.Cryptography.RandomNumberGenerator.GetInt32(all.Length)];
        }

        // Fisher-Yates shuffle com CSPRNG
        for (var i = chars.Length - 1; i > 0; i--)
        {
            var j = System.Security.Cryptography.RandomNumberGenerator.GetInt32(i + 1);
            (chars[i], chars[j]) = (chars[j], chars[i]);
        }

        return new string(chars);
    }
}

public record CreateUserRequest(
    string Name,
    string Email,
    string Password,
    string Role,
    string? CPF = null,
    DateTime? DateOfBirth = null,
    string? Phone = null
);

public record ToggleStatusRequest(bool Active);
public record UpdateRoleRequest(string Role);
