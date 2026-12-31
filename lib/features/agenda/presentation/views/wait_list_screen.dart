import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:promt/features/agenda/presentation/viewmodels/wait_list_viewmodel.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

/// Abre o diálogo de inclusão de paciente na Lista de Espera.
/// Quando [initialClinicId] for nulo ou vazio, permite escolher a clínica ativa no formulário.
Future<void> showAddWaitListEntryDialog(
  BuildContext context,
  WidgetRef ref, {
  String? initialClinicId,
  String providerClinicScope = '',
}) {
  final messenger = ScaffoldMessenger.maybeOf(context);
  return showDialog<void>(
    context: context,
    builder: (_) => _AddWaitListDialog(
      initialClinicId: initialClinicId?.trim().isNotEmpty == true ? initialClinicId!.trim() : null,
      providerClinicScope: providerClinicScope.trim(),
      messenger: messenger,
    ),
  );
}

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
    final isAllClinics = normalizedClinicId.isEmpty;
    final waitListAsync = ref.watch(waitListViewModelProvider(normalizedClinicId));
    final canManageAgenda =
        ref.watch(authViewModelProvider).user?.role.canManageAgenda ?? false;

    return Scaffold(
      appBar: AppBar(
        title: Text(
          isAllClinics ? 'Lista de Espera' : 'Lista de Espera: $clinicName',
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Atualizar lista de espera',
            onPressed: () => ref.invalidate(waitListViewModelProvider(normalizedClinicId)),
          ),
        ],
      ),
      body: waitListAsync.when(
        data: (entries) => entries.isEmpty
            ? _buildEmptyState(isAllClinics: isAllClinics)
            : ListView.builder(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
                itemCount: entries.length,
                itemBuilder: (context, index) {
                  final entry = entries[index];
                  final position = entry.queuePosition ?? (index + 1);
                  return WaitListEntryCard(
                    entry: entry,
                    position: position,
                    providerClinicScope: normalizedClinicId,
                    showClinicName: isAllClinics,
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
              onPressed: () => showAddWaitListEntryDialog(
                context,
                ref,
                initialClinicId: isAllClinics ? null : normalizedClinicId,
                providerClinicScope: normalizedClinicId,
              ),
              label: const Text('Adicionar à Fila'),
              icon: const Icon(Icons.person_add_alt_1),
            )
          : null,
    );
  }

  Widget _buildEmptyState({required bool isAllClinics}) {
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const Icon(Icons.hourglass_empty, size: 64, color: Colors.grey),
          const SizedBox(height: 16),
          Text(
            isAllClinics
                ? 'Nenhum paciente aguardando na lista de espera.'
                : 'Nenhum paciente aguardando nesta clínica.',
            style: const TextStyle(color: Colors.grey),
          ),
        ],
      ),
    );
  }
}

class _AddWaitListDialog extends ConsumerStatefulWidget {
  final String? initialClinicId;
  final String providerClinicScope;
  final ScaffoldMessengerState? messenger;

  const _AddWaitListDialog({
    required this.initialClinicId,
    required this.providerClinicScope,
    required this.messenger,
  });

  @override
  ConsumerState<_AddWaitListDialog> createState() => _AddWaitListDialogState();
}

class _AddWaitListDialogState extends ConsumerState<_AddWaitListDialog> {
  final _obsController = TextEditingController();
  String? _selectedClinicId;
  String? _selectedPatientId;
  String? _selectedPatientName;
  String _selectedPriority = 'Normal';
  String _specialty = 'Clínica Geral';
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    _selectedClinicId = widget.initialClinicId;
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
    final clinics = (ref.watch(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[])
        .where((c) => c.isActive)
        .toList();
    final needsClinicPicker = widget.initialClinicId == null;
    final effectiveClinicId = needsClinicPicker
        ? (clinics.any((c) => c.id == _selectedClinicId)
            ? _selectedClinicId
            : (clinics.isNotEmpty ? clinics.first.id : null))
        : widget.initialClinicId;
    final effectiveClinicName = clinics
        .where((c) => c.id == effectiveClinicId)
        .firstOrNull
        ?.name;

    return AlertDialog(
      title: const Text('Adicionar à Lista de Espera'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (needsClinicPicker) ...[
              DropdownButtonFormField<String>(
                key: ValueKey('waitlist_clinic_${effectiveClinicId ?? 'none'}'),
                initialValue: effectiveClinicId,
                isExpanded: true,
                decoration: const InputDecoration(labelText: 'Clínica / Disciplina'),
                items: clinics
                    .map(
                      (c) => DropdownMenuItem(
                        value: c.id,
                        child: Text(c.name, overflow: TextOverflow.ellipsis),
                      ),
                    )
                    .toList(),
                onChanged: (val) => setState(() => _selectedClinicId = val),
              ),
              const SizedBox(height: 16),
            ],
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
          onPressed: _isSubmitting || _selectedPatientId == null || effectiveClinicId == null
              ? null
              : () async {
                  setState(() => _isSubmitting = true);
                  final entry = WaitListEntry(
                    id: const Uuid().v4(),
                    patientId: _selectedPatientId!,
                    patientName: _selectedPatientName ?? 'Paciente',
                    clinicId: effectiveClinicId,
                    clinicName: effectiveClinicName,
                    specialty: _specialty.trim().isEmpty ? 'Clínica Geral' : _specialty.trim(),
                    priority: _selectedPriority,
                    observation: _obsController.text.trim(),
                    createdAt: DateTime.now(),
                  );
                  try {
                    await ref
                        .read(waitListViewModelProvider(widget.providerClinicScope).notifier)
                        .addEntry(entry);
                    if (context.mounted) Navigator.pop(context);
                    widget.messenger?.showSnackBar(
                      const SnackBar(
                        content: Text('Paciente adicionado à lista de espera!'),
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

/// Card padronizado da Lista de Espera exibindo posição na fila, quantos pacientes
/// estão na frente e a senha sequencial de cadastro do paciente na fila.
class WaitListEntryCard extends ConsumerWidget {
  final WaitListEntry entry;
  final int position;
  final String providerClinicScope;
  final bool showClinicName;
  final bool canManageAgenda;

  const WaitListEntryCard({
    super.key,
    required this.entry,
    required this.position,
    required this.providerClinicScope,
    this.showClinicName = false,
    this.canManageAgenda = true,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final patients = ref.watch(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    final clinics = ref.watch(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[];
    final matchedPatient = patients.where((p) => p.id == entry.patientId).firstOrNull;
    final code = matchedPatient?.displayProntuarioCode;
    final priorityColor = _getPriorityColor(entry.priority);
    final resolvedClinicName = Clinic.resolveDisplayName(
      clinicId: entry.clinicId,
      clinicName: entry.clinicName,
      clinics: clinics,
    );
    final effectivePosition = entry.queuePosition ?? position;
    final ahead = entry.patientsAhead ?? (effectivePosition > 0 ? effectivePosition - 1 : 0);
    final aheadLabel = ahead == 0
        ? 'Próximo a ser chamado'
        : ahead == 1
            ? '1 paciente na frente'
            : '$ahead pacientes na frente';
    final ticketLabel = entry.formattedTicket;

    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: priorityColor.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: priorityColor.withValues(alpha: 0.4)),
              ),
              alignment: Alignment.center,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${effectivePosition}º',
                    style: TextStyle(
                      color: priorityColor,
                      fontWeight: FontWeight.w900,
                      fontSize: 16,
                      height: 1.05,
                    ),
                  ),
                  Text(
                    'FILA',
                    style: TextStyle(
                      color: priorityColor.withValues(alpha: 0.85),
                      fontWeight: FontWeight.w700,
                      fontSize: 8.5,
                      letterSpacing: 0.4,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        entry.patientName.trim().isNotEmpty ? entry.patientName : 'Paciente',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 15,
                          color: cs.onSurface,
                        ),
                      ),
                      if (code != null)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.1),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: Text(
                            code,
                            style: TextStyle(
                              fontSize: 10.5,
                              fontFamily: 'monospace',
                              fontWeight: FontWeight.w700,
                              color: cs.primary,
                            ),
                          ),
                        ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                        decoration: BoxDecoration(
                          color: priorityColor.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          entry.priority.trim().isNotEmpty ? entry.priority : 'Normal',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w700,
                            color: priorityColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      if (ticketLabel != null)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: cs.secondaryContainer.withValues(alpha: 0.65),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.confirmation_number_outlined,
                                size: 13,
                                color: cs.onSecondaryContainer,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                ticketLabel,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w800,
                                  color: cs.onSecondaryContainer,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                        decoration: BoxDecoration(
                          color: ahead == 0
                              ? Colors.green.withValues(alpha: 0.14)
                              : cs.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(7),
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              ahead == 0 ? Icons.notifications_active_outlined : Icons.people_outline,
                              size: 13,
                              color: ahead == 0 ? Colors.green.shade700 : cs.onSurfaceVariant,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                'Posição ${effectivePosition}º • $aheadLabel',
                                softWrap: true,
                                style: TextStyle(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w700,
                                  color: ahead == 0 ? Colors.green.shade700 : cs.onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (showClinicName)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                          decoration: BoxDecoration(
                            color: cs.primary.withValues(alpha: 0.08),
                            borderRadius: BorderRadius.circular(7),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.local_hospital_outlined, size: 12, color: cs.primary),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  resolvedClinicName,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                    color: cs.primary,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Especialidade: ${entry.specialty.trim().isNotEmpty ? entry.specialty : 'Clínica Geral'}',
                    style: TextStyle(fontSize: 12.5, color: cs.onSurface),
                  ),
                  if (entry.observation != null && entry.observation!.trim().isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 2),
                      child: Text(
                        'Obs.: ${entry.observation!.trim()}',
                        style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: Text(
                      'Aguardando desde: ${DateFormat('dd/MM/yyyy HH:mm').format(entry.createdAt.toLocal())}',
                      style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                    ),
                  ),
                ],
              ),
            ),
            if (canManageAgenda)
              PopupMenuButton<String>(
                onSelected: (val) async {
                  if (val == 'schedule') {
                    final matchedClinic = clinics.where((c) => c.id == entry.clinicId).firstOrNull;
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
                      await ref
                          .read(waitListViewModelProvider(providerClinicScope).notifier)
                          .resolve(entry.id, entryClinicId: entry.clinicId);
                    } catch (e) {
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Erro ao atualizar fila: $e'),
                            backgroundColor: Colors.red,
                          ),
                        );
                      }
                    }
                  }
                },
                itemBuilder: (context) => [
                  const PopupMenuItem(value: 'schedule', child: Text('Agendar Agora')),
                  const PopupMenuItem(value: 'resolve', child: Text('Marcar como Resolvido')),
                  const PopupMenuItem(
                    value: 'remove',
                    child: Text('Remover da Fila', style: TextStyle(color: Colors.red)),
                  ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  static Color _getPriorityColor(String priority) {
    final norm = priority.trim().toLowerCase();
    return switch (norm) {
      'urgente' || 'emergência' || 'emergencia' || 'crítica' || 'critica' => Colors.red,
      'prioritário' || 'prioritario' || 'prioritária' || 'prioritaria' || 'alta' || 'preferencial' =>
        Colors.orange,
      _ => Colors.blue,
    };
  }
}
