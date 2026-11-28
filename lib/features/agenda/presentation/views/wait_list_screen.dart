import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:promt/features/agenda/presentation/viewmodels/wait_list_viewmodel.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';

class WaitListScreen extends ConsumerWidget {
  final String clinicId;
  final String clinicName;

  const WaitListScreen({
    super.key,
    required this.clinicId,
    required this.clinicName,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final waitListAsync = ref.watch(waitListViewModelProvider(clinicId));

    return Scaffold(
      appBar: AppBar(
        title: Text('Fila de Espera: $clinicName'),
      ),
      body: waitListAsync.when(
        data: (entries) => entries.isEmpty
            ? _buildEmptyState()
            : ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  return _WaitListCard(entry: entry, clinicId: clinicId);
                },
              ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Text('Erro ao carregar lista: $err')),
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showAddEntryDialog(context, ref),
        label: const Text('Adicionar à Fila'),
        icon: const Icon(Icons.person_add_alt_1),
      ),
    );
  }

  Widget _buildEmptyState() {
    return const Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.hourglass_empty, size: 64, color: Colors.grey),
          SizedBox(height: 16),
          Text('Nenhum paciente aguardando nesta clínica.', style: TextStyle(color: Colors.grey)),
        ],
      ),
    );
  }

  void _showAddEntryDialog(BuildContext context, WidgetRef ref) {
    String? selectedPatientId;
    String? selectedPatientName;
    String selectedPriority = 'Normal';
    String specialty = 'Clínica Geral';
    bool isSubmitting = false;
    final obsController = TextEditingController();
    final messenger = ScaffoldMessenger.maybeOf(context);

    showDialog<void>(
      context: context,
      builder: (dialogContext) => Consumer(
        builder: (context, dialogRef, _) {
          final livePatientsAsync = dialogRef.watch(patientViewModelProvider);
          return StatefulBuilder(
            builder: (context, setState) => AlertDialog(
              title: const Text('Adicionar à Lista de Espera'),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  livePatientsAsync.when(
                    data: (patients) => DropdownButtonFormField<String>(
                      initialValue: selectedPatientId,
                      decoration: const InputDecoration(labelText: 'Paciente'),
                      items: patients.map((p) => DropdownMenuItem(value: p.id, child: Text(p.fullName))).toList(),
                      onChanged: (val) {
                        if (val == null) return;
                        final match = patients.where((p) => p.id == val).firstOrNull;
                        setState(() {
                          selectedPatientId = val;
                          selectedPatientName = match?.fullName ?? 'Paciente';
                        });
                      },
                    ),
                    loading: () => const LinearProgressIndicator(),
                    error: (err, _) => Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Erro ao carregar pacientes: $err',
                            style: const TextStyle(color: Colors.red),
                          ),
                        ),
                        TextButton(
                          onPressed: () => dialogRef.read(patientViewModelProvider.notifier).refresh(),
                          child: const Text('Tentar novamente'),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  DropdownButtonFormField<String>(
                    initialValue: selectedPriority,
                    decoration: const InputDecoration(labelText: 'Prioridade'),
                    items: ['Normal', 'Prioritário', 'Urgente'].map((p) => DropdownMenuItem(value: p, child: Text(p))).toList(),
                    onChanged: (val) => setState(() => selectedPriority = val ?? 'Normal'),
                  ),
                  const SizedBox(height: 16),
                  TextFormField(
                    decoration: const InputDecoration(labelText: 'Especialidade Necessária'),
                    onChanged: (val) => specialty = val,
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: obsController,
                    decoration: const InputDecoration(labelText: 'Observações'),
                  ),
                ],
              ),
              actions: [
                TextButton(
                  onPressed: isSubmitting ? null : () => Navigator.pop(dialogContext),
                  child: const Text('Cancelar'),
                ),
                FilledButton(
                  onPressed: isSubmitting || selectedPatientId == null
                      ? null
                      : () async {
                          setState(() => isSubmitting = true);
                          final entry = WaitListEntry(
                            id: const Uuid().v4(),
                            patientId: selectedPatientId!,
                            patientName: selectedPatientName ?? 'Paciente',
                            clinicId: clinicId,
                            specialty: specialty.trim().isEmpty ? 'Clínica Geral' : specialty.trim(),
                            priority: selectedPriority,
                            observation: obsController.text.trim(),
                            createdAt: DateTime.now(),
                          );
                          try {
                            await ref.read(waitListViewModelProvider(clinicId).notifier).addEntry(entry);
                            if (dialogContext.mounted) Navigator.pop(dialogContext);
                            messenger?.showSnackBar(
                              const SnackBar(
                                content: Text('Paciente adicionado à fila de espera!'),
                                backgroundColor: Colors.green,
                              ),
                            );
                          } catch (e) {
                            if (dialogContext.mounted) {
                              setState(() => isSubmitting = false);
                            }
                            messenger?.showSnackBar(
                              SnackBar(
                                content: Text('Erro ao adicionar à fila: $e'),
                                backgroundColor: Colors.red,
                              ),
                            );
                          }
                        },
                  child: isSubmitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Text('Confirmar'),
                ),
              ],
            ),
          );
        },
      ),
    ).whenComplete(() {
      WidgetsBinding.instance.addPostFrameCallback((_) => obsController.dispose());
    });
  }
}

class _WaitListCard extends ConsumerWidget {
  final WaitListEntry entry;
  final String clinicId;

  const _WaitListCard({required this.entry, required this.clinicId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: _getPriorityColor(entry.priority).withValues(alpha: 0.1),
          child: Text(
            entry.patientName.trim().isNotEmpty
                ? entry.patientName.trim().substring(0, 1).toUpperCase()
                : '?',
            style: TextStyle(color: _getPriorityColor(entry.priority), fontWeight: FontWeight.bold),
          ),
        ),
        title: Text(
          entry.patientName.trim().isNotEmpty ? entry.patientName : 'Paciente',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Especialidade: ${entry.specialty}'),
            Text('Aguardando desde: ${DateFormat('dd/MM/yyyy HH:mm').format(entry.createdAt)}',
                style: const TextStyle(fontSize: 11, color: Colors.grey)),
          ],
        ),
        trailing: PopupMenuButton<String>(
          onSelected: (val) async {
            if (val == 'schedule') {
              context.push('/dashboard/agenda/add');
            } else if (val == 'resolve' || val == 'remove') {
              try {
                await ref.read(waitListViewModelProvider(clinicId).notifier).resolve(entry.id);
              } catch (e) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(content: Text('Erro ao atualizar fila: $e'), backgroundColor: Colors.red),
                  );
                }
              }
            }
          },
          itemBuilder: (context) => [
            const PopupMenuItem(value: 'schedule', child: Text('Agendar Agora')),
            const PopupMenuItem(value: 'resolve', child: Text('Marcar como Resolvido')),
            const PopupMenuItem(value: 'remove', child: Text('Remover da Fila', style: TextStyle(color: Colors.red))),
          ],
        ),
      ),
    );
  }

  Color _getPriorityColor(String priority) {
    return switch (priority.toLowerCase()) {
      'urgente' => Colors.red,
      'prioritário' => Colors.orange,
      _ => Colors.blue,
    };
  }
}
