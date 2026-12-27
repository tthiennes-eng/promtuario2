import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:promt/features/agenda/domain/services/registration_order_helper.dart';
import 'package:promt/features/agenda/presentation/viewmodels/wait_list_viewmodel.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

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
    final normalizedClinicId = clinicId.trim();
    if (normalizedClinicId.isEmpty) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Fila de Espera'),
        ),
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.local_hospital_outlined, size: 56, color: Colors.grey),
                const SizedBox(height: 12),
                const Text(
                  'Selecione uma clínica na Agenda para visualizar a Fila de Espera.',
                  textAlign: TextAlign.center,
                  style: TextStyle(fontSize: 15),
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => context.go('/dashboard/agenda'),
                  icon: const Icon(Icons.calendar_today_outlined),
                  label: const Text('Ir para a Agenda'),
                ),
              ],
            ),
          ),
        ),
      );
    }

    final waitListAsync = ref.watch(waitListViewModelProvider(normalizedClinicId));
    final canManageAgenda =
        ref.watch(authViewModelProvider).user?.role.canManageAgenda ?? false;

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
                  return _WaitListCard(
                    entry: entry,
                    clinicId: normalizedClinicId,
                    canManageAgenda: canManageAgenda,
                  );
                },
              ),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(
          error: err,
          onRetry: () => ref.invalidate(waitListViewModelProvider(normalizedClinicId)),
        ),
      ),
      floatingActionButton: canManageAgenda
          ? FloatingActionButton.extended(
              onPressed: () => _showAddEntryDialog(context, ref, normalizedClinicId),
              label: const Text('Adicionar à Fila'),
              icon: const Icon(Icons.person_add_alt_1),
            )
          : null,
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

  void _showAddEntryDialog(BuildContext context, WidgetRef ref, String effectiveClinicId) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    showDialog<void>(
      context: context,
      builder: (_) => _AddWaitListDialog(
        clinicId: effectiveClinicId,
        messenger: messenger,
      ),
    );
  }
}

class _AddWaitListDialog extends ConsumerStatefulWidget {
  final String clinicId;
  final ScaffoldMessengerState? messenger;

  const _AddWaitListDialog({
    required this.clinicId,
    required this.messenger,
  });

  @override
  ConsumerState<_AddWaitListDialog> createState() => _AddWaitListDialogState();
}

class _AddWaitListDialogState extends ConsumerState<_AddWaitListDialog> {
  final _obsController = TextEditingController();
  String? _selectedPatientId;
  String? _selectedPatientName;
  String _selectedPriority = 'Normal';
  String _specialty = 'Clínica Geral';
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    Future.microtask(() {
      if (!mounted) return;
      ref.read(patientViewModelProvider.notifier).refresh();
    });
  }

  @override
  void dispose() {
    _obsController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final livePatientsAsync = ref.watch(patientViewModelProvider);
    return AlertDialog(
      title: const Text('Adicionar à Lista de Espera'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            livePatientsAsync.when(
              data: (patients) {
                final safeSelectedId = patients.any((p) => p.id == _selectedPatientId)
                    ? _selectedPatientId
                    : null;
                return DropdownButtonFormField<String>(
                  key: ValueKey('waitlist_patient_$safeSelectedId'),
                  initialValue: safeSelectedId,
                  isExpanded: true,
                  decoration: const InputDecoration(labelText: 'Paciente'),
                  items: patients
                      .map(
                        (p) => DropdownMenuItem(
                          value: p.id,
                          child: Text(p.fullName, overflow: TextOverflow.ellipsis),
                        ),
                      )
                      .toList(),
                  onChanged: (val) {
                    if (val == null) return;
                    final match = patients.where((p) => p.id == val).firstOrNull;
                    setState(() {
                      _selectedPatientId = val;
                      _selectedPatientName = match?.fullName ?? 'Paciente';
                    });
                  },
                );
              },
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
                    onPressed: () => ref.read(patientViewModelProvider.notifier).refresh(),
                    child: const Text('Tentar novamente'),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            DropdownButtonFormField<String>(
              initialValue: _selectedPriority,
              isExpanded: true,
              decoration: const InputDecoration(labelText: 'Prioridade'),
              items: ['Normal', 'Prioritário', 'Urgente']
                  .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                  .toList(),
              onChanged: (val) => setState(() => _selectedPriority = val ?? 'Normal'),
            ),
            const SizedBox(height: 16),
            TextFormField(
              decoration: const InputDecoration(labelText: 'Especialidade Necessária'),
              onChanged: (val) => _specialty = val,
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _obsController,
              decoration: const InputDecoration(labelText: 'Observações'),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSubmitting ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _isSubmitting || _selectedPatientId == null
              ? null
              : () async {
                  setState(() => _isSubmitting = true);
                  final entry = WaitListEntry(
                    id: const Uuid().v4(),
                    patientId: _selectedPatientId!,
                    patientName: _selectedPatientName ?? 'Paciente',
                    clinicId: widget.clinicId,
                    specialty: _specialty.trim().isEmpty ? 'Clínica Geral' : _specialty.trim(),
                    priority: _selectedPriority,
                    observation: _obsController.text.trim(),
                    createdAt: DateTime.now(),
                  );
                  try {
                    await ref
                        .read(waitListViewModelProvider(widget.clinicId).notifier)
                        .addEntry(entry);
                    if (context.mounted) Navigator.pop(context);
                    widget.messenger?.showSnackBar(
                      const SnackBar(
                        content: Text('Paciente adicionado à fila de espera!'),
                        backgroundColor: Colors.green,
                      ),
                    );
                  } catch (e) {
                    if (mounted) {
                      setState(() => _isSubmitting = false);
                    }
                    widget.messenger?.showSnackBar(
                      SnackBar(
                        content: Text('Erro ao adicionar à fila: $e'),
                        backgroundColor: Colors.red,
                      ),
                    );
                  }
                },
          child: _isSubmitting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                )
              : const Text('Confirmar'),
        ),
      ],
    );
  }
}

class _WaitListCard extends ConsumerWidget {
  final WaitListEntry entry;
  final String clinicId;
  final bool canManageAgenda;

  const _WaitListCard({
    required this.entry,
    required this.clinicId,
    this.canManageAgenda = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final patients = ref.watch(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    final fullOrderMap = ref.read(patientViewModelProvider.notifier).fullRegistrationOrderMap;
    final orderMap = <String, int>{
      ...computePatientRegistrationOrderMap(patients),
      ...fullOrderMap,
    };
    final matchedPatient = patients.where((p) => p.id == entry.patientId).firstOrNull;
    final regOrder = matchedPatient?.registrationOrder ?? orderMap[entry.patientId];
    final code = matchedPatient?.displayProntuarioCode;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: _getPriorityColor(entry.priority).withValues(alpha: 0.1),
          child: Text(
            regOrder != null
                ? '#$regOrder'
                : (entry.patientName.trim().isNotEmpty
                    ? entry.patientName.trim().substring(0, 1).toUpperCase()
                    : '?'),
            style: TextStyle(
              color: _getPriorityColor(entry.priority),
              fontWeight: FontWeight.bold,
              fontSize: regOrder != null ? 12 : 14,
            ),
          ),
        ),
        title: Wrap(
          spacing: 6,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(
              entry.patientName.trim().isNotEmpty ? entry.patientName : 'Paciente',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            if (code != null)
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primary.withValues(alpha: 0.1),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  code,
                  style: TextStyle(
                    fontSize: 10.5,
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.w700,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
          ],
        ),
        subtitle: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Especialidade: ${entry.specialty}${regOrder != null ? " • Cadastro #$regOrder" : ""}'),
            Text('Aguardando desde: ${DateFormat('dd/MM/yyyy HH:mm').format(entry.createdAt.toLocal())}',
                style: const TextStyle(fontSize: 11, color: Colors.grey)),
          ],
        ),
        trailing: canManageAgenda
            ? PopupMenuButton<String>(
                onSelected: (val) async {
                  if (val == 'schedule') {
                    final clinics =
                        ref.read(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[];
                    final matchedClinic = clinics.where((c) => c.id == clinicId).firstOrNull;
                    context.push(
                      '/dashboard/agenda/add',
                      extra: {
                        if (matchedClinic != null) 'clinic': matchedClinic,
                        'patientId': entry.patientId,
                        'patientName': entry.patientName,
                      },
                    );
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
              )
            : null,
      ),
    );
  }

  Color _getPriorityColor(String priority) {
    final norm = priority.trim().toLowerCase();
    return switch (norm) {
      'urgente' => Colors.red,
      'prioritário' || 'prioritario' || 'alta' => Colors.orange,
      _ => Colors.blue,
    };
  }
}
