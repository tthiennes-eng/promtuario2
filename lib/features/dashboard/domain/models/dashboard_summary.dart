class DashboardSummary {
  final int totalPacientes;
  final int agendamentosHoje;
  final int atendimentos;

  const DashboardSummary({
    required this.totalPacientes,
    required this.agendamentosHoje,
    required this.atendimentos,
  });

  DashboardSummary copyWith({
    int? totalPacientes,
    int? agendamentosHoje,
    int? atendimentos,
  }) {
    return DashboardSummary(
      totalPacientes: totalPacientes ?? this.totalPacientes,
      agendamentosHoje: agendamentosHoje ?? this.agendamentosHoje,
      atendimentos: atendimentos ?? this.atendimentos,
    );
  }

  static int _parseInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v != null) return int.tryParse(v.toString().trim()) ?? 0;
    return 0;
  }

  factory DashboardSummary.fromJson(Map<String, dynamic> json) {
    return DashboardSummary(
      totalPacientes: _parseInt(
        json['totalPacientes'] ??
            json['TotalPacientes'] ??
            json['totalPatients'] ??
            json['TotalPatients'],
      ),
      agendamentosHoje: _parseInt(
        json['agendamentosHoje'] ??
            json['AgendamentosHoje'] ??
            json['appointmentsToday'] ??
            json['AppointmentsToday'],
      ),
      atendimentos: _parseInt(
        json['atendimentos'] ??
            json['Atendimentos'] ??
            json['proceduresThisMonth'] ??
            json['ProceduresThisMonth'],
      ),
    );
  }

  Map<String, dynamic> toJson() => {
        'totalPacientes': totalPacientes,
        'agendamentosHoje': agendamentosHoje,
        'atendimentos': atendimentos,
      };
}
