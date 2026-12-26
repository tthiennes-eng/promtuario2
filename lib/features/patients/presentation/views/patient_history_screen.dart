import 'dart:convert';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:promt/features/patients/domain/entities/patient_change_log.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

class PatientHistoryScreen extends ConsumerWidget {
  final String patientId;
  final String patientName;

  const PatientHistoryScreen({
    super.key,
    required this.patientId,
    required this.patientName,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final historyAsync = ref.watch(patientHistoryProvider(patientId));

    return Scaffold(
      appBar: AppBar(
        title: Text('Auditoria: $patientName'),
      ),
      body: historyAsync.when(
        data: (logs) => logs.isEmpty
            ? const Center(child: Text('Nenhum histórico de alterações encontrado.'))
            : ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: logs.length,
                itemBuilder: (context, index) {
                  return _buildLogCard(logs[index]);
                },
              ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(
          error: err,
          onRetry: () => ref.invalidate(patientHistoryProvider(patientId)),
        ),
      ),
    );
  }

  Widget _buildLogCard(PatientChangeLog log) {
    Map<String, dynamic> changes = {};
    try {
      final decoded = jsonDecode(log.changesJson);
      if (decoded is Map) {
        changes = Map<String, dynamic>.from(decoded);
      }
    } catch (_) {
      changes = {};
    }

    return Card(
      margin: const EdgeInsets.only(bottom: 16),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 8,
              runSpacing: 6,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Text(
                  DateFormat('dd/MM/yyyy HH:mm').format(log.timestamp.toLocal()),
                  style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.blueGrey),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.orange.shade50,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Por: ${log.userName}',
                    style: TextStyle(fontSize: 11, color: Colors.orange.shade900, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            if (log.responsiblePair != null && log.responsiblePair!.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'Dupla responsável: ${log.responsiblePair!.trim()}',
                style: const TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Color(0xFF006494),
                ),
              ),
            ],
            const Divider(height: 24),
            if (changes.isEmpty)
              const Text('Detalhes de alteração indisponíveis.', style: TextStyle(color: Colors.grey, fontSize: 12))
            else
              ...changes.entries.map((e) {
                final rawVal = e.value;
                final oldText = rawVal is Map ? '${rawVal['old'] ?? '-'}' : '-';
                final newText = rawVal is Map ? '${rawVal['new'] ?? '-'}' : '$rawVal';
                return Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(e.key, style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13)),
                      Row(
                        children: [
                          Expanded(child: Text(oldText, style: const TextStyle(color: Colors.red, fontSize: 12))),
                          const Icon(Icons.arrow_forward, size: 14, color: Colors.grey),
                          Expanded(child: Text(newText, style: const TextStyle(color: Colors.green, fontSize: 12))),
                        ],
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}

final patientHistoryProvider = FutureProvider.autoDispose.family<List<PatientChangeLog>, String>((ref, id) async {
  ref.watch(sessionEpochProvider);
  final repository = ref.watch(patientRepositoryProvider);
  return await repository.getPatientHistory(id);
});
