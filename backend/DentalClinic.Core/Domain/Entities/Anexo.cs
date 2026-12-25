using System;
using System.ComponentModel.DataAnnotations;
using System.ComponentModel.DataAnnotations.Schema;
using System.Text.Json.Serialization;

namespace DentalClinic.Core.Domain.Entities;

public class Anexo : Entity
{
    public Guid PacienteId { get; set; }

    [ForeignKey("PacienteId")]
    [JsonIgnore]
    public virtual Patient? Paciente { get; set; }

    [Required]
    [MaxLength(50)]
    public string Tipo { get; set; } = string.Empty; // 'Radiografia', 'Foto', 'Documento'

    [Required]
    [MaxLength(255)]
    public string Nome { get; set; } = string.Empty;

    [Required]
    public string Url { get; set; } = string.Empty;

    public long Tamanho { get; set; }

    public string? MetaData { get; set; }

    public Guid? CriadoPorId { get; set; }

    [ForeignKey("CriadoPorId")]
    [JsonIgnore]
    public virtual User? CriadoPor { get; set; }

    [MaxLength(255)]
    public string? ResponsiblePair { get; set; }

    public static Anexo Create(Guid pacienteId, string nome, string tipo, string url, long tamanho, Guid criadoPorId, string? responsiblePair = null)
    {
        var normalizedPair = string.IsNullOrWhiteSpace(responsiblePair) ? null : responsiblePair.Trim();
        if (normalizedPair != null && normalizedPair.Length > 255)
            normalizedPair = normalizedPair[..255];

        return new Anexo
        {
            Id = Guid.NewGuid(),
            PacienteId = pacienteId,
            Nome = nome,
            Tipo = tipo,
            Url = url,
            Tamanho = tamanho,
            CriadoPorId = criadoPorId,
            ResponsiblePair = normalizedPair,
            CreatedAt = DateTime.UtcNow
        };
    }
}
