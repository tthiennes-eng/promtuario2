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
