import 'dart:convert';
import 'package:promt/core/utils/date_utils.dart';

enum TipoExamePeriodontal { primeiro, reavaliacao, manutencao }

class PontoSondagem {
  int profundidade; // PS
  int recessao; // MG
  int nivelInsercao; // NIC
  bool sangramento; // SS
  bool supuracao; // SUP
  bool placa; // PL

  PontoSondagem({
    this.profundidade = 0,
    this.recessao = 0,
    this.nivelInsercao = 0,
    this.sangramento = false,
    this.supuracao = false,
    this.placa = false,
  });

  Map<String, dynamic> toMap() => {
    'profundidade': profundidade,
    'recessao': recessao,
    'nivelInsercao': nivelInsercao,
    'sangramento': sangramento,
    'supuracao': supuracao,
    'placa': placa,
  };

  static int _asInt(dynamic v, [int fallback = 0]) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? fallback;
  }

  static bool _asBool(dynamic v) {
    if (v is bool) return v;
    if (v is String) return v.toLowerCase() == 'true';
    return false;
  }

  factory PontoSondagem.fromMap(Map<String, dynamic> map) {
    final prof = _asInt(map['profundidade']);
    final rec = _asInt(map['recessao']);
    final nic = map['nivelInsercao'] != null ? _asInt(map['nivelInsercao']) : prof + rec;
    return PontoSondagem(
      profundidade: prof,
      recessao: rec,
      nivelInsercao: nic,
      sangramento: _asBool(map['sangramento']),
      supuracao: _asBool(map['supuracao']),
      placa: _asBool(map['placa']),
    );
  }
}

class DenteSondagem {
  static const List<int> validMobilidades = [0, 1, 2, 3];
  static const List<String> validFurcas = ['N/A', 'I', 'II', 'III'];

  final int toothNumber;
  final List<PontoSondagem> pontos;
  int mobilidade; // 0, 1, 2, 3
  String furca; // N/A, I, II, III

  DenteSondagem({
    required this.toothNumber,
    List<PontoSondagem>? pontos,
    this.mobilidade = 0,
    this.furca = "N/A",
  }) : this.pontos = pontos ?? List.generate(6, (_) => PontoSondagem());

  Map<String, dynamic> toMap() => {
    'toothNumber': toothNumber,
    'pontos': pontos.map((p) => p.toMap()).toList(),
    'mobilidade': mobilidade,
    'furca': furca,
  };

  factory DenteSondagem.fromMap(Map<String, dynamic> map) {
    final rawPontos = map['pontos'] is List ? (map['pontos'] as List) : const [];
    final parsedPontos = rawPontos
        .whereType<Map>()
        .map((p) => PontoSondagem.fromMap(Map<String, dynamic>.from(p)))
        .take(6)
        .toList();
    while (parsedPontos.length < 6) {
      parsedPontos.add(PontoSondagem());
    }
    final rawMob = PontoSondagem._asInt(map['mobilidade']);
    final mob = validMobilidades.contains(rawMob) ? rawMob : 0;
    final rawFurca = (map['furca'] ?? 'N/A').toString();
    final furca = validFurcas.contains(rawFurca) ? rawFurca : 'N/A';

    return DenteSondagem(
      toothNumber: PontoSondagem._asInt(map['toothNumber']),
      pontos: parsedPontos,
      mobilidade: mob,
      furca: furca,
    );
  }
}

class PeriogramaModel {
  String id;
  String patientId;
  DateTime date;
  TipoExamePeriodontal tipo;
  List<DenteSondagem> dentes;

  PeriogramaModel({
    required this.id,
    required this.patientId,
    required this.date,
    this.tipo = TipoExamePeriodontal.primeiro,
    required this.dentes,
  });

  Map<String, dynamic> toMap() => {
    'id': id,
    'patientId': patientId,
    'date': date.toIso8601String(),
    'tipo': tipo.name,
    'dentes': dentes.map((d) => d.toMap()).toList(),
  };

  factory PeriogramaModel.fromMap(Map<String, dynamic> map) {
    final rawDentes = map['dentes'] is List
        ? map['dentes'] as List
        : (map['Dentes'] is List ? map['Dentes'] as List : const []);
    return PeriogramaModel(
      id: (map['id'] ?? map['Id'] ?? '').toString(),
      patientId: (map['patientId'] ?? map['PatientId'] ?? '').toString(),
      date: SafeDateParser.parse(map['date'] ?? map['Date']),
      tipo: TipoExamePeriodontal.values.firstWhere(
        (e) => e.name == (map['tipo'] ?? map['Tipo']),
        orElse: () => TipoExamePeriodontal.primeiro,
      ),
      dentes: rawDentes
          .whereType<Map>()
          .map((d) => DenteSondagem.fromMap(Map<String, dynamic>.from(d)))
          .where((d) => d.toothNumber > 0)
          .toList(),
    );
  }

  String toJson() => jsonEncode(toMap());
}
