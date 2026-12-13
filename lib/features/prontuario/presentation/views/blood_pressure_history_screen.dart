import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../../domain/entities/blood_pressure_record.dart';
import '../viewmodels/endodontia_viewmodel.dart';
import '../widgets/sheet_history_dialog.dart';

class _EntryControllers {
  final TextEditingController date;
  final TextEditingController time;
  final TextEditingController pressure;

  _EntryControllers(BloodPressureEntry entry)
      : date = TextEditingController(text: entry.date),
        time = TextEditingController(text: entry.time),
        pressure = TextEditingController(text: entry.pressure);

  void dispose() {
    date.dispose();
    time.dispose();
    pressure.dispose();
  }
}

class BloodPressureHistoryScreen extends ConsumerStatefulWidget {
  final String patientId;
  final String patientName;

  const BloodPressureHistoryScreen({
    super.key,
    required this.patientId,
    required this.patientName,
  });

  @override
  ConsumerState<BloodPressureHistoryScreen> createState() =>
      _BloodPressureHistoryScreenState();
}

class _BloodPressureHistoryScreenState
    extends ConsumerState<BloodPressureHistoryScreen> {
  static const _primaryColor = Color(0xFF006494);
  static const _dateFmt = 'dd/MM/yyyy';

  final List<BloodPressureEntry> _entries = [];
  final Map<String, _EntryControllers> _controllers = {};
  bool _initialized = false;
  bool _isSaving = false;

  String get _storageKey => 'pressao_arterial_${widget.patientId}';

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _controllers.clear();
    super.dispose();
  }

  void _initEntries(Map<String, dynamic>? savedData) {
    for (final c in _controllers.values) {
      c.dispose();
    }
    _controllers.clear();
    _entries
      ..clear()
      ..addAll(BloodPressureRecord.fromSheetData(savedData));
    for (final entry in _entries) {
      _controllers[entry.id] = _EntryControllers(entry);
    }
  }

  void _addEntry() {
    final entry = BloodPressureRecord.createEmptyEntry();
    setState(() {
      _entries.add(entry);
      _controllers[entry.id] = _EntryControllers(entry);
    });
  }

  void _removeEntry(int index) {
    if (_entries.length <= 1) {
      // Mantém 1 campo padrão, apenas limpando os valores preenchidos.
      final entry = _entries[0];
      final ctrls = _controllers[entry.id];
      setState(() {
        _entries[0] = entry.copyWith(date: '', time: '', pressure: '');
        ctrls?.date.clear();
        ctrls?.time.clear();
        ctrls?.pressure.clear();
      });
      return;
    }

    setState(() {
      final removed = _entries.removeAt(index);
      _controllers.remove(removed.id)?.dispose();
    });
  }

  void _stampNow(int index) {
    final now = DateTime.now();
    final formattedDate = DateFormat(_dateFmt).format(now);
    final formattedTime = DateFormat('HH:mm').format(now);
    final entry = _entries[index];
    final ctrls = _controllers[entry.id]!;
    setState(() {
      _entries[index] = entry.copyWith(
        date: formattedDate,
        time: formattedTime,
      );
      ctrls.date.text = formattedDate;
      ctrls.time.text = formattedTime;
    });
  }

  Future<void> _pickDate(int index) async {
    final entry = _entries[index];
    DateTime initialDate = DateTime.now();
    if (entry.date.trim().isNotEmpty) {
      try {
        initialDate = DateFormat(_dateFmt).parseStrict(entry.date.trim());
      } catch (_) {}
    }

    final picked = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
    );
    if (picked == null || !mounted) return;

    final formatted = DateFormat(_dateFmt).format(picked);
    final ctrls = _controllers[entry.id]!;
    setState(() {
      _entries[index] = _entries[index].copyWith(date: formatted);
      ctrls.date.text = formatted;
    });
  }

  Future<void> _pickTime(int index) async {
    final entry = _entries[index];
    TimeOfDay initialTime = TimeOfDay.now();
    final parts = entry.time.trim().split(':');
    if (parts.length == 2) {
      final h = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (h != null && m != null && h >= 0 && h < 24 && m >= 0 && m < 60) {
        initialTime = TimeOfDay(hour: h, minute: m);
      }
    }

    final picked = await showTimePicker(
      context: context,
      initialTime: initialTime,
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: true),
        child: child ?? const SizedBox.shrink(),
      ),
    );
    if (picked == null || !mounted) return;

    final formatted =
        '${picked.hour.toString().padLeft(2, '0')}:${picked.minute.toString().padLeft(2, '0')}';
    final ctrls = _controllers[entry.id]!;
    setState(() {
      _entries[index] = _entries[index].copyWith(time: formatted);
      ctrls.time.text = formatted;
    });
  }

  Future<void> _save() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      final syncedEntries = _entries.map((entry) {
        final ctrls = _controllers[entry.id];
        if (ctrls == null) return entry;
        return entry.copyWith(
          date: ctrls.date.text.trim(),
          time: ctrls.time.text.trim(),
          pressure: ctrls.pressure.text.trim(),
        );
      }).toList();

      final payload = BloodPressureRecord.toSheetData(
        patientName: widget.patientName,
        entries: syncedEntries,
      );

      await ref.read(endodontiaViewModelProvider(_storageKey).notifier).save(payload);

      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Histórico de pressão arterial salvo com sucesso!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erro ao salvar histórico de pressão arterial: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Color _classificationColor(String classification) {
    switch (classification) {
      case 'Normal':
        return Colors.green.shade700;
      case 'Elevada':
        return Colors.orange.shade800;
      case 'Hipertensão':
        return Colors.red.shade700;
      case 'Hipotensão':
        return Colors.blue.shade700;
      default:
        return Colors.blueGrey;
    }
  }

  @override
  Widget build(BuildContext context) {
    final sheetAsync = ref.watch(endodontiaViewModelProvider(_storageKey));

    return Scaffold(
      backgroundColor: const Color(0xFFF1F5F9),
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Histórico de Pressão Arterial',
              style: TextStyle(fontSize: 17),
            ),
            Text(
              widget.patientName,
              style: const TextStyle(fontSize: 12, color: Colors.blueGrey),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.history),
            tooltip: 'Histórico de Versões',
            onPressed: () => showSheetHistoryDialog(
              context: context,
              ref: ref,
              patientId: widget.patientId,
              sheetType: 'pressao_arterial',
              sheetTitle: 'Histórico de Pressão Arterial',
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              key: const Key('save_bp_appbar_button'),
              onPressed: _isSaving ? null : _save,
              icon: _isSaving
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.save_outlined, size: 18),
              label: const Text('Salvar'),
              style: FilledButton.styleFrom(backgroundColor: _primaryColor),
            ),
          ),
        ],
      ),
      body: sheetAsync.when(
        data: (savedData) {
          if (!_initialized) {
            _initEntries(savedData);
            _initialized = true;
          }
          return _buildBody();
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Erro ao carregar aferições: $err')),
      ),
    );
  }

  Widget _buildBody() {
    final filledEntries = _entries.where((e) => e.hasValue).toList();
    final latestEntry = filledEntries.isNotEmpty ? filledEntries.last : null;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 960),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Resumo superior
              Container(
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.grey.shade200),
                ),
                child: Wrap(
                  spacing: 16,
                  runSpacing: 12,
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: _primaryColor.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: const Icon(
                            Icons.favorite_outline,
                            color: _primaryColor,
                            size: 24,
                          ),
                        ),
                        const SizedBox(width: 12),
                        Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Aferições de Pressão Arterial por Consulta',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${_entries.length} campo(s) na tela • ${filledEntries.length} aferição(ões) preenchida(s)',
                              style: TextStyle(
                                fontSize: 12,
                                color: Colors.grey.shade700,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    if (latestEntry != null)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 8,
                        ),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF8FAFC),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: Colors.grey.shade300),
                        ),
                        child: Text(
                          'Última P.A.: ${latestEntry.pressure} mmHg'
                          '${latestEntry.date.isNotEmpty ? ' (${latestEntry.date}${latestEntry.time.isNotEmpty ? ' ${latestEntry.time}' : ''})' : ''}',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF1E293B),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
              const SizedBox(height: 16),

              // Lista de campos de aferição (1 campo padrão; usuário adiciona conforme necessidade)
              ...List.generate(_entries.length, _buildEntryCard),

              const SizedBox(height: 8),

              // Botões para adicionar novos campos e salvar
              Wrap(
                spacing: 12,
                runSpacing: 12,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  OutlinedButton.icon(
                    key: const Key('add_bp_entry_button'),
                    onPressed: _addEntry,
                    icon: const Icon(Icons.add_circle_outline),
                    label: const Text('Adicionar Aferição'),
                    style: OutlinedButton.styleFrom(
                      foregroundColor: _primaryColor,
                      side: const BorderSide(color: _primaryColor, width: 1.4),
                      padding: const EdgeInsets.symmetric(
                        horizontal: 18,
                        vertical: 14,
                      ),
                    ),
                  ),
                  FilledButton.icon(
                    key: const Key('save_bp_bottom_button'),
                    onPressed: _isSaving ? null : _save,
                    icon: const Icon(Icons.save_outlined),
                    label: Text(
                      _isSaving ? 'Salvando...' : 'Salvar Histórico de Pressão',
                    ),
                    style: FilledButton.styleFrom(
                      backgroundColor: _primaryColor,
                      padding: const EdgeInsets.symmetric(
                        horizontal: 20,
                        vertical: 14,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildEntryCard(int index) {
    final entry = _entries[index];
    final ctrls = _controllers[entry.id]!;
    final classification = BloodPressureRecord.classifyReading(entry.pressure);
    final badgeColor =
        classification != null ? _classificationColor(classification) : null;

    return Card(
      key: Key('bp_entry_card_$index'),
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: Colors.grey.shade200),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                CircleAvatar(
                  radius: 13,
                  backgroundColor: _primaryColor.withValues(alpha: 0.12),
                  child: Text(
                    '${index + 1}',
                    style: const TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: _primaryColor,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                Text(
                  'Aferição #${index + 1}',
                  style: const TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 14,
                  ),
                ),
                if (classification != null && badgeColor != null) ...[
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: badgeColor.withValues(alpha: 0.12),
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      classification,
                      style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: badgeColor,
                      ),
                    ),
                  ),
                ],
                const Spacer(),
                TextButton.icon(
                  key: Key('bp_now_button_$index'),
                  onPressed: () => _stampNow(index),
                  icon: const Icon(Icons.schedule, size: 16),
                  label: const Text('Data/Hora atual', style: TextStyle(fontSize: 12)),
                ),
                IconButton(
                  key: Key('bp_remove_button_$index'),
                  tooltip: _entries.length > 1 ? 'Remover aferição' : 'Limpar campo',
                  onPressed: () => _removeEntry(index),
                  icon: Icon(
                    _entries.length > 1 ? Icons.delete_outline : Icons.clear,
                    size: 20,
                    color: _entries.length > 1
                        ? Colors.red.shade600
                        : Colors.grey.shade600,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, constraints) {
                final isWide = constraints.maxWidth >= 600;
                final dateField = TextFormField(
                  key: Key('bp_date_field_$index'),
                  controller: ctrls.date,
                  decoration: InputDecoration(
                    labelText: 'Data',
                    hintText: 'dd/mm/aaaa',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: 'Selecionar data',
                      icon: const Icon(Icons.calendar_today_outlined, size: 18),
                      onPressed: () => _pickDate(index),
                    ),
                  ),
                  onChanged: (v) {
                    setState(() {
                      _entries[index] = _entries[index].copyWith(date: v);
                    });
                  },
                );

                final timeField = TextFormField(
                  key: Key('bp_time_field_$index'),
                  controller: ctrls.time,
                  decoration: InputDecoration(
                    labelText: 'Hora',
                    hintText: 'HH:mm',
                    border: const OutlineInputBorder(),
                    isDense: true,
                    suffixIcon: IconButton(
                      tooltip: 'Selecionar hora',
                      icon: const Icon(Icons.access_time_outlined, size: 18),
                      onPressed: () => _pickTime(index),
                    ),
                  ),
                  onChanged: (v) {
                    setState(() {
                      _entries[index] = _entries[index].copyWith(time: v);
                    });
                  },
                );

                final pressureField = TextFormField(
                  key: Key('bp_value_field_$index'),
                  controller: ctrls.pressure,
                  decoration: const InputDecoration(
                    labelText: 'Pressão Arterial (mmHg)',
                    hintText: 'Ex.: 120/80',
                    border: OutlineInputBorder(),
                    isDense: true,
                    prefixIcon: Icon(Icons.monitor_heart_outlined, size: 18),
                  ),
                  onChanged: (v) {
                    setState(() {
                      _entries[index] = _entries[index].copyWith(pressure: v);
                    });
                  },
                );

                if (isWide) {
                  return Row(
                    children: [
                      Expanded(flex: 3, child: dateField),
                      const SizedBox(width: 12),
                      Expanded(flex: 2, child: timeField),
                      const SizedBox(width: 12),
                      Expanded(flex: 4, child: pressureField),
                    ],
                  );
                }

                return Column(
                  children: [
                    Row(
                      children: [
                        Expanded(child: dateField),
                        const SizedBox(width: 10),
                        Expanded(child: timeField),
                      ],
                    ),
                    const SizedBox(height: 10),
                    pressureField,
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}
