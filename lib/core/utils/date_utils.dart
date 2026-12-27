class SafeDateParser {
  /// Converte qualquer valor (DateTime, int, String) para DateTime Local de forma resiliente.
  static DateTime parse(dynamic v) {
    return parseNullable(v) ?? DateTime.now();
  }

  /// Versão que retorna null se o valor for inválido ou nulo.
  static DateTime? parseNullable(dynamic v) {
    if (v == null || v.toString().trim().isEmpty || v.toString() == 'null') {
      return null;
    }
    
    try {
      // 1. Se já for DateTime
      if (v is DateTime) return v.isUtc ? v.toLocal() : v;
      
      // 2. Se for um número (Timestamp vindo do Drift ou API)
      if (v is int) {
        return _fromEpoch(v);
      }

      final s = v.toString().trim();

      // 3. Tentar parse de String numérica
      final n = int.tryParse(s);
      if (n != null) {
        return _fromEpoch(n);
      }

      // 4. Tentar parse ISO padrão
      final dateStr = (s.contains('T') || s.contains(' ')) ? s : '${s}T00:00:00';
      final dt = DateTime.parse(dateStr);
      return dt.isUtc ? dt.toLocal() : dt;
    } catch (_) {
      return null;
    }
  }

  static final RegExp _leadingIsoDateRegex = RegExp(r'^(\d{4})-(\d{2})-(\d{2})');

  /// Faz parse de datas somente-calendário (ex.: data de nascimento) preservando
  /// o dia exato YYYY-MM-DD sem deslocamento de fuso horário (`.toLocal()`).
  static DateTime parseDateOnly(dynamic v) {
    final parsed = parseDateOnlyNullable(v);
    if (parsed != null) return parsed;
    final now = DateTime.now();
    return DateTime(now.year, now.month, now.day);
  }

  /// Versão anulável de [parseDateOnly], retornando `DateTime(y, m, d)` local
  /// à meia-noite sem aplicar conversão de fuso sobre `YYYY-MM-DDT00:00:00Z`.
  static DateTime? parseDateOnlyNullable(dynamic v) {
    if (v == null || v.toString().trim().isEmpty || v.toString() == 'null') {
      return null;
    }

    try {
      if (v is DateTime) {
        return DateTime(v.year, v.month, v.day);
      }

      if (v is int) {
        final ms = v.abs() < 10000000000 ? v * 1000 : v;
        final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
        return DateTime(dt.year, dt.month, dt.day);
      }

      final s = v.toString().trim();
      final match = _leadingIsoDateRegex.firstMatch(s);
      if (match != null) {
        final year = int.parse(match.group(1)!);
        final month = int.parse(match.group(2)!);
        final day = int.parse(match.group(3)!);
        return DateTime(year, month, day);
      }

      final n = int.tryParse(s);
      if (n != null) {
        final ms = n.abs() < 10000000000 ? n * 1000 : n;
        final dt = DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
        return DateTime(dt.year, dt.month, dt.day);
      }

      final dt = DateTime.parse(s);
      return DateTime(dt.year, dt.month, dt.day);
    } catch (_) {
      return null;
    }
  }

  static DateTime _fromEpoch(int value) {
    // Segundos Unix entre ~1653 e ~2286 satisfazem |value| < 10^10.
    // Valores com |value| >= 10^10 já estão em milissegundos (inclui datas pré-1970 e 1966–1973).
    final ms = value.abs() < 10000000000 ? value * 1000 : value;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true).toLocal();
  }

  /// Calcula a idade exata em anos completos considerando mês e dia de nascimento.
  static int calculateAge(DateTime birthDate, [DateTime? reference]) {
    final now = reference ?? DateTime.now();
    var age = now.year - birthDate.year;
    if (now.month < birthDate.month ||
        (now.month == birthDate.month && now.day < birthDate.day)) {
      age--;
    }
    return age < 0 ? 0 : age;
  }
}
