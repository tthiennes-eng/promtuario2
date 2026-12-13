/// Modelo de dados para o histórico de aferições de pressão arterial por consulta.
class BloodPressureEntry {
  final String id;
  final String date;
  final String time;
  final String pressure;

  const BloodPressureEntry({
    required this.id,
    this.date = '',
    this.time = '',
    this.pressure = '',
  });

  bool get isEmpty =>
      date.trim().isEmpty && time.trim().isEmpty && pressure.trim().isEmpty;

  bool get hasValue => pressure.trim().isNotEmpty;

  BloodPressureEntry copyWith({
    String? id,
    String? date,
    String? time,
    String? pressure,
  }) {
    return BloodPressureEntry(
      id: id ?? this.id,
      date: date ?? this.date,
      time: time ?? this.time,
      pressure: pressure ?? this.pressure,
    );
  }

  Map<String, dynamic> toMap() => <String, dynamic>{
        'id': id,
        'date': date.trim(),
        'time': time.trim(),
        'pressure': pressure.trim(),
      };

  factory BloodPressureEntry.fromMap(
    Map<String, dynamic> map, {
    required String fallbackId,
  }) {
    final rawId = (map['id'] ?? '').toString().trim();
    return BloodPressureEntry(
      id: rawId.isNotEmpty ? rawId : fallbackId,
      date: (map['date'] ?? map['data'] ?? '').toString(),
      time: (map['time'] ?? map['hora'] ?? '').toString(),
      pressure: (map['pressure'] ?? map['valor'] ?? map['pa'] ?? '').toString(),
    );
  }
}

class BloodPressureRecord {
  static int _idCounter = 0;

  static String nextEntryId() {
    _idCounter += 1;
    return 'bp_${DateTime.now().microsecondsSinceEpoch}_$_idCounter';
  }

  /// Cria uma nova linha de aferição vazia.
  static BloodPressureEntry createEmptyEntry() => BloodPressureEntry(
        id: nextEntryId(),
      );

  /// Carrega as aferições salvas da ficha clínica.
  /// Quando ainda não houver registros salvos, retorna exatamente 1 campo vazio por padrão.
  static List<BloodPressureEntry> fromSheetData(Map<String, dynamic>? data) {
    final rawEntries = data?['entries'];
    if (rawEntries is List && rawEntries.isNotEmpty) {
      final parsed = <BloodPressureEntry>[];
      for (var i = 0; i < rawEntries.length; i++) {
        final item = rawEntries[i];
        if (item is Map) {
          parsed.add(
            BloodPressureEntry.fromMap(
              Map<String, dynamic>.from(item),
              fallbackId: 'bp_loaded_$i',
            ),
          );
        }
      }
      if (parsed.isNotEmpty) return parsed;
    }
    return <BloodPressureEntry>[createEmptyEntry()];
  }

  /// Serializa a lista de aferições para persistência na ficha `pressao_arterial`.
  static Map<String, dynamic> toSheetData({
    required String patientName,
    required List<BloodPressureEntry> entries,
  }) {
    return <String, dynamic>{
      'paciente': patientName,
      'entries': entries.map((e) => e.toMap()).toList(),
    };
  }

  /// Interpreta valores de PA como `120/80`, `120x80` ou `120 x 80 mmHg`.
  static ({int systolic, int diastolic})? parseReading(String raw) {
    final match = RegExp(r'(\d{2,3})\s*[/xX×-]\s*(\d{2,3})').firstMatch(raw);
    if (match == null) return null;
    final sys = int.tryParse(match.group(1)!);
    final dia = int.tryParse(match.group(2)!);
    if (sys == null || dia == null) return null;
    if (sys < 50 || sys > 300 || dia < 30 || dia > 200) return null;
    return (systolic: sys, diastolic: dia);
  }

  /// Classificação clínica referencial (SBC) para exibição visual de apoio.
  static String? classifyReading(String raw) {
    final reading = parseReading(raw);
    if (reading == null) return null;
    if (reading.systolic < 90 || reading.diastolic < 60) {
      return 'Hipotensão';
    }
    if (reading.systolic >= 140 || reading.diastolic >= 90) {
      return 'Hipertensão';
    }
    if (reading.systolic >= 120 || reading.diastolic >= 80) {
      return 'Elevada';
    }
    return 'Normal';
  }
}
