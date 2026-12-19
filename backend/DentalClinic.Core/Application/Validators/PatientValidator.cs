using DentalClinic.Core.Common;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.ValueObjects;
using FluentValidation;

namespace DentalClinic.Core.Application.Validators;

public class PatientValidator : AbstractValidator<Patient>
{
    public PatientValidator()
    {
        RuleFor(x => x.FullName)
            .NotEmpty().WithMessage("Nome completo deve ter pelo menos 2 caracteres.")
            .Must(v => !string.IsNullOrWhiteSpace(v) && v.Trim().Length >= 2)
                .WithMessage("Nome completo deve ter pelo menos 2 caracteres.")
            .Must(v => string.IsNullOrWhiteSpace(v) || v.Trim().Length <= 255)
                .WithMessage("Nome completo deve ter no máximo 255 caracteres.");

        RuleFor(x => x.CPF)
            .NotEmpty().WithMessage("CPF inválido. Informe um CPF válido com 11 dígitos.")
            .Must(CPF.IsValid)
            .WithMessage("CPF inválido. Verifique os 11 dígitos e os dígitos verificadores.");

        RuleFor(x => x.SusNumber)
            .Must(value => string.IsNullOrWhiteSpace(value) || value.Count(char.IsDigit) == 15)
            .WithMessage("Número do Cartão SUS inválido. Deve conter 15 dígitos.");

        RuleFor(x => x.Email)
            .EmailAddress().WithMessage("O formato do email é inválido.")
            .MaximumLength(255).WithMessage("E-mail deve ter no máximo 255 caracteres.")
            .When(x => !string.IsNullOrWhiteSpace(x.Email));

        RuleFor(x => x.BirthDate)
            .NotEmpty().WithMessage("A data de nascimento é obrigatória.")
            .Must(dt => BrazilTimeHelper.NormalizeUtc(dt) <= DateTime.UtcNow.AddDays(1))
            .WithMessage("A data de nascimento não pode ser no futuro.");
    }
}
