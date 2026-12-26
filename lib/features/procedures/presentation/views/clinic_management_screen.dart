import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/widgets/server_ip_dialog.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/procedures/data/repositories/procedures_repository.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

class ClinicManagementScreen extends ConsumerWidget {
  const ClinicManagementScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final clinicsAsync = ref.watch(clinicsViewModelProvider);
    final serverIp = ref.watch(serverIpProvider);
    final role = ref.watch(authViewModelProvider).user?.role;
    final isAdmin = role == UserRole.admin;
    final canEdit = role == UserRole.admin || role == UserRole.coordenador;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Configuração de Unidades/Clínicas'),
        actions: [
          IconButton(
            icon: const Icon(Icons.dns_outlined),
            tooltip: 'Configurar Servidor',
            onPressed: () => showServerIpDialog(context, ref),
          ),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Recarregar clínicas',
            onPressed: () => ref.read(clinicsViewModelProvider.notifier).refresh(),
          ),
        ],
      ),
      body: clinicsAsync.when(
        data: (clinics) {
          if (clinics.isEmpty) {
            final lastErr = ProceduresRepository.lastClinicsError;
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.business_outlined, size: 48, color: Theme.of(context).colorScheme.onSurfaceVariant),
                    const SizedBox(height: 12),
                    Text(
                      'Nenhuma clínica carregada do servidor ($serverIp).\nVerifique se o backend está em execução ou ajuste o IP do servidor.',
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 14, color: Theme.of(context).colorScheme.onSurface),
                    ),
                    if (lastErr != null && lastErr.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      SelectableText(
                        'Detalhe: $lastErr',
                        textAlign: TextAlign.center,
                        style: const TextStyle(fontSize: 12, color: Colors.redAccent),
                      ),
                    ],
                    const SizedBox(height: 16),
                    Wrap(
                      spacing: 12,
                      runSpacing: 8,
                      alignment: WrapAlignment.center,
                      children: [
                        OutlinedButton.icon(
                          onPressed: () => showServerIpDialog(context, ref),
                          icon: const Icon(Icons.dns_outlined),
                          label: const Text('Configurar Servidor'),
                        ),
                        FilledButton.icon(
                          onPressed: () => ref.read(clinicsViewModelProvider.notifier).refresh(),
                          icon: const Icon(Icons.refresh),
                          label: const Text('Recarregar'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          }
          final cs = Theme.of(context).colorScheme;
          return ListView.builder(
            padding: const EdgeInsets.all(16),
            itemCount: clinics.length,
            itemBuilder: (context, index) {
              final clinic = clinics[index];
              final startHour = clinic.startHourSafe;
              final endHour = clinic.endHourSafe;
              final slotDuration = clinic.slotDurationMinutesSafe;

            return Card(
              margin: const EdgeInsets.only(bottom: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
                side: BorderSide(color: cs.outlineVariant),
              ),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: clinic.isActive
                      ? cs.primary.withValues(alpha: 0.14)
                      : cs.surfaceContainerHighest,
                  child: Icon(
                    Icons.business,
                    color: clinic.isActive ? cs.primary : cs.onSurfaceVariant,
                  ),
                ),
                title: Text(clinic.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('${clinic.location.isNotEmpty ? clinic.location : "Sem local"} • ${clinic.capacity} consultórios'),
                    Text(
                      'Funcionamento: ${startHour}h às ${endHour}h • Slots: ${slotDuration}min',
                      style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                    ),
                  ],
                ),
                trailing: Switch(
                  value: clinic.isActive,
                  onChanged: canEdit
                      ? (val) async {
                          try {
                            await ref.read(clinicsViewModelProvider.notifier).toggleClinicStatus(clinic);
                          } catch (e) {
                            if (context.mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(content: Text('Erro ao alterar status da clínica: $e'), backgroundColor: Colors.red),
                              );
                            }
                          }
                        }
                      : null,
                ),
                onTap: canEdit ? () => _showEditClinicDialog(context, ref, clinic) : null,
              ),
            );
            },
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(
          error: err,
          onRetry: () => ref.read(clinicsViewModelProvider.notifier).refresh(),
        ),
      ),
      floatingActionButton: isAdmin
          ? FloatingActionButton.extended(
              onPressed: () => _showEditClinicDialog(context, ref, null),
              label: const Text('Cadastrar Clínica'),
              icon: const Icon(Icons.add_business),
            )
          : null,
    );
  }

  void _showEditClinicDialog(BuildContext context, WidgetRef ref, Clinic? clinic) {
    final messenger = ScaffoldMessenger.maybeOf(context);
    showDialog<void>(
      context: context,
      builder: (_) => _EditClinicDialog(
        clinic: clinic,
        messenger: messenger,
      ),
    );
  }
}

class _EditClinicDialog extends ConsumerStatefulWidget {
  final Clinic? clinic;
  final ScaffoldMessengerState? messenger;

  const _EditClinicDialog({
    required this.clinic,
    required this.messenger,
  });

  @override
  ConsumerState<_EditClinicDialog> createState() => _EditClinicDialogState();
}

class _EditClinicDialogState extends ConsumerState<_EditClinicDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _locationController;
  late final TextEditingController _descController;
  late final TextEditingController _capacityController;
  late final TextEditingController _startController;
  late final TextEditingController _endController;
  late final TextEditingController _slotController;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    final clinic = widget.clinic;
    _nameController = TextEditingController(text: clinic?.name);
    _locationController = TextEditingController(text: clinic?.location);
    _descController = TextEditingController(text: clinic?.description);
    _capacityController = TextEditingController(text: clinic?.capacity.toString() ?? '1');
    _startController = TextEditingController(text: (clinic?.startHourSafe ?? 8).toString());
    _endController = TextEditingController(text: (clinic?.endHourSafe ?? 18).toString());
    _slotController = TextEditingController(text: (clinic?.slotDurationMinutesSafe ?? 60).toString());
  }

  @override
  void dispose() {
    _nameController.dispose();
    _locationController.dispose();
    _descController.dispose();
    _capacityController.dispose();
    _startController.dispose();
    _endController.dispose();
    _slotController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final clinic = widget.clinic;
    return AlertDialog(
      title: Text(clinic == null ? 'Nova Clínica Escola' : 'Editar Parâmetros da Clínica'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: 'Nome da Clínica', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _locationController,
              decoration: const InputDecoration(labelText: 'Localização/Bloco', border: OutlineInputBorder()),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _capacityController,
                    decoration: const InputDecoration(labelText: 'Cadeiras', border: OutlineInputBorder()),
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _slotController,
                    decoration: const InputDecoration(labelText: 'Duração (min)', border: OutlineInputBorder()),
                    keyboardType: TextInputType.number,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _startController,
                    decoration: const InputDecoration(labelText: 'Hora Início', border: OutlineInputBorder()),
                    keyboardType: TextInputType.number,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: TextField(
                    controller: _endController,
                    decoration: const InputDecoration(labelText: 'Hora Fim', border: OutlineInputBorder()),
                    keyboardType: TextInputType.number,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _descController,
              decoration: const InputDecoration(labelText: 'Observações Administrativas', border: OutlineInputBorder()),
              maxLines: 3,
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: _isSaving
              ? null
              : () async {
                  final trimmedName = _nameController.text.trim();
                  final parsedStart = int.tryParse(_startController.text) ?? 8;
                  final parsedEnd = int.tryParse(_endController.text) ?? 18;
                  if (trimmedName.length < 3 || trimmedName.length > 100) {
                    widget.messenger?.showSnackBar(
                      const SnackBar(
                        content: Text('Informe um nome de clínica entre 3 e 100 caracteres.'),
                        backgroundColor: Colors.red,
                      ),
                    );
                    return;
                  }
                  if (parsedStart < 0 || parsedStart > 23 || parsedEnd < 0 || parsedEnd > 23 || parsedEnd <= parsedStart) {
                    widget.messenger?.showSnackBar(
                      const SnackBar(
                        content: Text('Horários inválidos: a hora fim deve ser maior que a hora início (0 a 23).'),
                        backgroundColor: Colors.red,
                      ),
                    );
                    return;
                  }

                  final newClinic = Clinic(
                    id: clinic?.id ?? '',
                    name: trimmedName,
                    location: _locationController.text.trim(),
                    description: _descController.text.trim(),
                    capacity: (int.tryParse(_capacityController.text) ?? 1).clamp(1, 500),
                    startHour: parsedStart,
                    endHour: parsedEnd,
                    slotDurationMinutes: (int.tryParse(_slotController.text) ?? 60).clamp(10, 240),
                    isActive: clinic?.isActive ?? true,
                    metadata: clinic?.metadata ?? {},
                  );

                  setState(() => _isSaving = true);
                  try {
                    await ref.read(clinicsViewModelProvider.notifier).saveClinic(newClinic);
                    if (context.mounted) Navigator.pop(context);
                    widget.messenger?.showSnackBar(
                      const SnackBar(
                        content: Text('Clínica salva com sucesso!'),
                        backgroundColor: Colors.green,
                      ),
                    );
                  } catch (e) {
                    if (mounted) setState(() => _isSaving = false);
                    widget.messenger?.showSnackBar(
                      SnackBar(
                        content: Text('Erro ao salvar clínica: $e'),
                        backgroundColor: Colors.red,
                      ),
                    );
                  }
                },
          child: Text(_isSaving ? 'Salvando...' : 'Salvar Alterações'),
        ),
      ],
    );
  }
}
