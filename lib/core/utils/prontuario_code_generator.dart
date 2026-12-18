import 'dart:math';

/// Gera e valida códigos alfanuméricos únicos para prontuários odontológicos.
/// Sempre contém letras e números no formato `PR-LNLNLN` (ex.: `PR-A7K9M2`),
/// evitando caracteres ambíguos (`0`, `1`, `I`, `L`, `O`).
class ProntuarioCodeGenerator {
  static const String _letters = 'ABCDEFGHJKMNPQRSTUVWXYZ';
  static const String _digits = '23456789';
  static final Random _random = Random.secure();

  /// Gera um novo código alfanumérico aleatório garantidamente composto por letras e números.
  static String generate() {
    final l1 = _letters[_random.nextInt(_letters.length)];
    final d1 = _digits[_random.nextInt(_digits.length)];
    final l2 = _letters[_random.nextInt(_letters.length)];
    final d2 = _digits[_random.nextInt(_digits.length)];
    final l3 = _letters[_random.nextInt(_letters.length)];
    final d3 = _digits[_random.nextInt(_digits.length)];
    return 'PR-$l1$d1$l2$d2$l3$d3';
  }

  /// Gera um código alfanumérico determinístico (letras + números) a partir do ID do paciente.
  /// Usado como fallback offline/legado quando o paciente ainda não possui código persistido.
  static String fromPatientId(String patientId) {
    final clean = patientId.trim().toLowerCase();
    if (clean.isEmpty) return generate();

    // FNV-1a 32-bit em 6 rodadas independentes para boa dispersão determinística
    final seeds = List<int>.filled(6, 0);
    for (int round = 0; round < 6; round++) {
      int hash = 0x811c9dc5 ^ (round * 0x9e3779b1);
      for (int i = 0; i < clean.length; i++) {
        hash ^= clean.codeUnitAt(i);
        hash = (hash * 0x01000193) & 0x7fffffff;
      }
      seeds[round] = hash;
    }

    final l1 = _letters[seeds[0] % _letters.length];
    final d1 = _digits[seeds[1] % _digits.length];
    final l2 = _letters[seeds[2] % _letters.length];
    final d2 = _digits[seeds[3] % _digits.length];
    final l3 = _letters[seeds[4] % _letters.length];
    final d3 = _digits[seeds[5] % _digits.length];
    return 'PR-$l1$d1$l2$d2$l3$d3';
  }

  static bool isValid(String? code) {
    if (code == null) return false;
    final trimmed = code.trim();
    if (trimmed.length < 4 || trimmed.length > 20) return false;
    final hasLetter = RegExp(r'[A-Za-z]').hasMatch(trimmed);
    final hasDigit = RegExp(r'[0-9]').hasMatch(trimmed);
    final allowedOnly = RegExp(r'^[A-Za-z0-9\-]+$').hasMatch(trimmed);
    return hasLetter && hasDigit && allowedOnly;
  }

  static String normalize(String code) => code.trim().toUpperCase();
}
