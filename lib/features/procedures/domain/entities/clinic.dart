import 'package:uuid/uuid.dart';

class Clinic {
  final String id;
  final String name;
  final String description;
  final String location;
  final int capacity;
  final bool isActive;
  final int startHour;
  final int endHour;
  final int slotDurationMinutes;
  final Map<String, dynamic>? metadata;

  const Clinic({
    required this.id,
    required this.name,
    this.description = '',
    this.location = '',
    this.capacity = 1,
    this.isActive = true,
    this.startHour = 8,
    this.endHour = 18,
    this.slotDurationMinutes = 60,
    this.metadata,
  });

  int get startHourSafe => startHour.clamp(0, 23);
  int get endHourSafe => endHour.clamp(0, 23);
  int get slotDurationMinutesSafe => slotDurationMinutes <= 0 ? 60 : slotDurationMinutes;

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is Clinic && runtimeType == other.runtimeType && id == other.id;

  @override
  int get hashCode => id.hashCode;

  Clinic copyWith({
    String? id,
    String? name,
    String? description,
    String? location,
    int? capacity,
    bool? isActive,
    int? startHour,
    int? endHour,
    int? slotDurationMinutes,
    Map<String, dynamic>? metadata,
  }) {
    return Clinic(
      id: id ?? this.id,
      name: name ?? this.name,
      description: description ?? this.description,
      location: location ?? this.location,
      capacity: capacity ?? this.capacity,
      isActive: isActive ?? this.isActive,
      startHour: startHour ?? this.startHour,
      endHour: endHour ?? this.endHour,
      slotDurationMinutes: slotDurationMinutes ?? this.slotDurationMinutes,
      metadata: metadata ?? this.metadata,
    );
  }

  factory Clinic.fromJson(Map<String, dynamic> json) {
    dynamic readKey(List<String> keys) {
      for (final key in keys) {
        if (json.containsKey(key) && json[key] != null) return json[key];
      }
      return null;
    }

    String strValue(List<String> keys, [String fallback = '']) {
      final value = readKey(keys);
      return value == null ? fallback : value.toString();
    }

    int intValue(List<String> keys, int fallback) {
      final value = readKey(keys);
      if (value is int) return value;
      if (value is num) return value.toInt();
      if (value is String) return int.tryParse(value.trim()) ?? fallback;
      return fallback;
    }

    bool boolValue(List<String> keys, bool fallback) {
      final value = readKey(keys);
      if (value is bool) return value;
      if (value is num) return value != 0;
      if (value is String) {
        final s = value.trim().toLowerCase();
        if (s == 'true' || s == '1') return true;
        if (s == 'false' || s == '0') return false;
      }
      return fallback;
    }

    final metaRaw = readKey(['metadata', 'Metadata']);

    return Clinic(
      id: strValue(['id', 'Id', '_id']),
      name: strValue(['name', 'Name', 'nome']),
      description: strValue(['description', 'Description', 'descricao']),
      location: strValue(['location', 'Location', 'localizacao']),
      capacity: intValue(['capacity', 'Capacity', 'maxCapacity', 'MaxCapacity', 'capacidade'], 1),
      isActive: boolValue(['isActive', 'IsActive', 'ativo'], true),
      startHour: intValue(['startHour', 'StartHour'], 8),
      endHour: intValue(['endHour', 'EndHour'], 18),
      slotDurationMinutes: intValue(['slotDurationMinutes', 'SlotDurationMinutes'], 60),
      metadata: metaRaw is Map ? Map<String, dynamic>.from(metaRaw) : null,
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'description': description,
    'location': location,
    'capacity': capacity,
    'isActive': isActive,
    'startHour': startHour,
    'endHour': endHour,
    'slotDurationMinutes': slotDurationMinutes,
    'metadata': metadata,
  };

  static const Map<String, int> _romanOrder = {
    'i': 1,
    'ii': 2,
    'iii': 3,
    'iv': 4,
    'v': 5,
    'vi': 6,
    'vii': 7,
    'viii': 8,
    'ix': 9,
    'x': 10,
  };

  static final RegExp _numberedClinicPattern = RegExp(
    r'^clinica\s+(i|ii|iii|iv|v|vi|vii|viii|ix|x|\d+)$',
  );

  static String normalizeName(String name) {
    return name
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[áàâãä]'), 'a')
        .replaceAll(RegExp(r'[éèêë]'), 'e')
        .replaceAll(RegExp(r'[íìîï]'), 'i')
        .replaceAll(RegExp(r'[óòôõö]'), 'o')
        .replaceAll(RegExp(r'[úùûü]'), 'u')
        .replaceAll('ç', 'c')
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  static int? _sequenceNumber(String name) {
    final normalized = normalizeName(name);
    final match = _numberedClinicPattern.firstMatch(normalized);
    if (match == null) return null;
    final token = match.group(1)!;
    return _romanOrder[token] ?? int.tryParse(token);
  }

  static int compareNames(String a, String b) {
    final seqA = _sequenceNumber(a);
    final seqB = _sequenceNumber(b);
    if (seqA != null && seqB != null) {
      final diff = seqA.compareTo(seqB);
      if (diff != 0) return diff;
    } else if (seqA != null) {
      return -1;
    } else if (seqB != null) {
      return 1;
    }
    return normalizeName(a).compareTo(normalizeName(b));
  }

  static List<Clinic> sortBySequence(Iterable<Clinic> clinics) {
    final list = List<Clinic>.from(clinics);
    list.sort((a, b) => compareNames(a.name, b.name));
    final seen = <String>{};
    final unique = <Clinic>[];
    for (final clinic in list) {
      final key = normalizeName(clinic.name);
      if (key.isEmpty || seen.add(key)) {
        unique.add(clinic);
      }
    }
    return unique;
  }

  static const List<String> defaultNames = [
    'Clinica I',
    'Clinica II',
    'Clinica III',
    'Clinica IV',
    'Clinica V',
    'Clinica Integrada Infantil',
    'Clinica de Emergência',
    'Clinica Integrada Adulto I',
    'Clinica Integrada Adulto II',
    'Clinica de DTM',
    'Clinica de Odontopediatria',
  ];

  static final RegExp _uuidPattern = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static String deterministicId(String name) {
    return const Uuid().v5(Namespace.url.value, 'promtuario-clinic:$name');
  }

  /// Verifica se o ID pertence à lista de IDs sintéticos gerados offline como fallback.
  static bool isDeterministicDefaultId(String id) {
    final trimmed = id.trim();
    if (trimmed.isEmpty) return false;
    return defaultNames.any((name) => deterministicId(name) == trimmed);
  }

  /// Lista padrão das 11 clínicas oficiais usada como fallback quando a API/cache local estiverem vazios.
  static List<Clinic> defaultClinics() {
    return sortBySequence(
      defaultNames.map(
        (name) => Clinic(
          id: deterministicId(name),
          name: name,
          description: 'Clínica Escola',
          location: '',
          capacity: 1,
          isActive: true,
          startHour: 8,
          endHour: 18,
          slotDurationMinutes: 60,
        ),
      ),
    );
  }

  static String resolveDisplayName({
    required String clinicId,
    String? clinicName,
    required Iterable<Clinic> clinics,
  }) {
    final trimmedName = clinicName?.trim() ?? '';
    if (trimmedName.isNotEmpty && !_uuidPattern.hasMatch(trimmedName)) {
      return trimmedName;
    }

    final trimmedId = clinicId.trim();
    if (trimmedId.isEmpty) return 'Clínica não informada';

    for (final clinic in clinics) {
      if (clinic.id == trimmedId && clinic.name.trim().isNotEmpty) {
        return clinic.name;
      }
    }

    for (final clinic in clinics) {
      if (deterministicId(clinic.name) == trimmedId) {
        return clinic.name;
      }
    }

    for (final name in defaultNames) {
      if (deterministicId(name) == trimmedId) {
        return name;
      }
    }

    if (!_uuidPattern.hasMatch(trimmedId)) {
      return trimmedId;
    }

    return 'Clínica não informada';
  }
}
