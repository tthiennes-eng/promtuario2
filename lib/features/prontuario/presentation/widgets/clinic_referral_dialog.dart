import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:uuid/uuid.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/agenda/presentation/viewmodels/wait_list_viewmodel.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/prontuario/data/services/prontuario_pdf_service.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

/// Abre o diálogo de Encaminhamento Interno entre Clínicas.
/// Insere automaticamente o paciente na Fila de Espera da clínica destino,
/// registra histórico no prontuário e permite gerar a Guia de Encaminhamento em PDF.
Future<void> showClinicReferralDialog({
  required BuildContext context,
  required WidgetRef ref,
  required Patient patient,
}) {
  return showDialog<void>(
    context: context,
    builder: (_) => _ClinicReferralDialog(patient: patient),
  );
}

class _ClinicReferralDialog extends ConsumerStatefulWidget {
  final Patient patient;

  const _ClinicReferralDialog({required this.patient});

  @override
  ConsumerState<_ClinicReferralDialog> createState() => _ClinicReferralDialogState();
}

class _ClinicReferralDialogState extends ConsumerState<_ClinicReferralDialog> {
  final _formKey = GlobalKey<FormState>();
  final _toothController = TextEditingController();
  final _reasonController = TextEditingController();

  String? _originClinicName;
  Clinic? _destinationClinic;
  String _specialty = 'Endodontia';
  String _priority = 'Normal';
  bool _generatePdf = OfflinePolicy.isOfflineModeEnabled;
  bool _isSaving = false;
  bool _waitListAdded = false;
  String? _createdEntryId;
  late final Future<Map<String, dynamic>?> _readOnlyHistoryFuture;

  @override
  void initState() {
    super.initState();
    _readOnlyHistoryFuture = ref
        .read(prontuarioRepositoryProvider)
        .getEndodontia('encaminhamentos_${widget.patient.id}');
  }

  static const _specialties = [
    'Clínica Integrada',
    'Endodontia',
    'Periodontia',
    'Dentística',
    'Cirurgia',
    'Prótese',
    'Odontopediatria',
    'DTM / Oclusão',
    'Ortodontia',
    'Implantodontia',
    'Urgência / Emergência',
  ];

  static const _priorities = ['Normal', 'Prioritário', 'Urgente'];

  @override
  void dispose() {
    _toothController.dispose();
    _reasonController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_isSaving || !_formKey.currentState!.validate() || _destinationClinic == null) {
      return;
    }
    setState(() => _isSaving = true);
    try {
      final user = ref.read(authViewModelProvider).user;
      if (user == null || !user.role.canManageProntuarioDocuments) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(
              content: Text('Sem permissão para registrar encaminhamento clínico.'),
              backgroundColor: Colors.red,
            ),
          );
        }
        return;
      }
      final requester = user.name;
      final dest = _destinationClinic!;
      final origin = _originClinicName?.trim().isNotEmpty == true
          ? _originClinicName!.trim()
          : 'Triagem / Clínica Geral';
      final tooth = _toothController.text.trim();
      final reason = _reasonController.text.trim();

      final obsBuffer = StringBuffer('[Encaminhamento de $origin]');
      if (tooth.isNotEmpty) obsBuffer.write(' Dente/Região: $tooth.');
      obsBuffer.write(' Motivo: $reason (Solicitante: $requester)');

      final entryId = _createdEntryId ?? const Uuid().v4();
      _createdEntryId = entryId;

      // Salva primeiro no prontuário para evitar fila órfã em caso de recusa de permissão
      final prontRepo = ref.read(prontuarioRepositoryProvider);
      final sheetKey = 'encaminhamentos_${widget.patient.id}';
      final existing = await prontRepo.getEndodontia(sheetKey);
      final history = existing != null && existing['registros'] is List
          ? List<Map<String, dynamic>>.from(
              (existing['registros'] as List).whereType<Map>().map((m) => Map<String, dynamic>.from(m)),
            )
          : <Map<String, dynamic>>[];

      if (!history.any((h) => h['id']?.toString() == entryId)) {
        history.insert(0, {
          'id': entryId,
          'data': DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now()),
          'origem': origin,
          'destino': dest.name,
          'destinoId': dest.id,
          'especialidade': _specialty,
          'prioridade': _priority,
          'denteRegiao': tooth,
          'motivo': reason,
          'solicitante': requester,
        });
        await prontRepo.saveEndodontia(sheetKey, {'registros': history});
      }

      if (!_waitListAdded) {
        final entry = WaitListEntry(
          id: entryId,
          patientId: widget.patient.id,
          patientName: widget.patient.fullName,
          clinicId: dest.id,
          priority: _priority,
          specialty: _specialty,
          observation: obsBuffer.toString(),
          createdAt: DateTime.now(),
        );
        await ref.read(waitListRepositoryProvider).addToWaitList(entry);
        _waitListAdded = true;
        if (mounted) {
          ref.invalidate(waitListViewModelProvider(dest.id));
        }
      }

      if (mounted) {
        ref.invalidate(prontuarioSummaryProvider(widget.patient.id));
        ref.invalidate(clinicalTimelineProvider(widget.patient.id));
      }

      String? pdfPath;
      String? pdfWarning;
      if (_generatePdf && OfflinePolicy.isOfflineModeEnabled) {
        try {
          final file = await ProntuarioPdfService.generateReferralGuidePdf(
            patient: widget.patient,
            originClinic: origin,
            destinationClinic: dest.name,
            specialty: _specialty,
            priority: _priority,
            reason: reason,
            toothOrRegion: tooth,
            requestedBy: requester,
          );
          pdfPath = file.path;
        } catch (pdfErr) {
          pdfWarning = pdfErr.toString();
        }
      }

      if (mounted) {
        final messenger = ScaffoldMessenger.maybeOf(context);
        Navigator.pop(context);
        messenger?.showSnackBar(
          SnackBar(
            content: Text(
              pdfPath != null
                  ? 'Encaminhado para ${dest.name} (Fila de Espera) e Guia PDF salva em: $pdfPath'
                  : (pdfWarning != null
                      ? 'Paciente encaminhado para ${dest.name}, mas não foi possível gerar o PDF: $pdfWarning'
                      : 'Paciente encaminhado para a Fila de Espera de ${dest.name}!'),
            ),
            backgroundColor: pdfWarning != null ? Colors.orange.shade800 : Colors.green,
            duration: const Duration(seconds: 6),
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao encaminhar paciente: $e'), backgroundColor: Colors.red),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final canManageDocs =
        ref.watch(authViewModelProvider).user?.role.canManageProntuarioDocuments ?? false;
    if (!canManageDocs) {
      return _buildReadOnlyHistoryDialog(context, cs);
    }
    final clinics = (ref.watch(clinicsViewModelProvider).valueOrNull ?? Clinic.defaultClinics())
        .where((c) => c.isActive)
        .toList();
    final originNames = <String>[];
    for (final c in clinics) {
      if (!originNames.contains(c.name)) {
        originNames.add(c.name);
      }
    }
    final safeDest = _destinationClinic != null && clinics.contains(_destinationClinic)
        ? _destinationClinic
        : null;
    final safeOrigin = (_originClinicName != null && originNames.contains(_originClinicName))
        ? _originClinicName
        : null;

    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.swap_horiz_rounded, color: cs.primary),
          const SizedBox(width: 8),
          const Expanded(child: Text('Encaminhar entre Clínicas')),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Form(
          key: _formKey,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Paciente: ${widget.patient.fullName}',
                  style: TextStyle(fontWeight: FontWeight.w600, color: cs.onSurfaceVariant, fontSize: 13),
                ),
                const SizedBox(height: 14),
                DropdownButtonFormField<String>(
                  key: ValueKey('ref_origin_${safeOrigin ?? ''}_${originNames.length}'),
                  initialValue: safeOrigin,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Clínica de Origem (opcional)',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  items: originNames
                      .map((name) => DropdownMenuItem(value: name, child: Text(name)))
                      .toList(),
                  onChanged: (v) => setState(() => _originClinicName = v),
                ),
                const SizedBox(height: 12),
                DropdownButtonFormField<Clinic>(
                  key: ValueKey('ref_dest_${safeDest?.id ?? ''}'),
                  initialValue: safeDest,
                  isExpanded: true,
                  decoration: const InputDecoration(
                    labelText: 'Clínica de Destino *',
                    border: OutlineInputBorder(),
                    isDense: true,
                    prefixIcon: Icon(Icons.local_hospital_outlined),
                  ),
                  items: clinics
                      .map((c) => DropdownMenuItem(value: c, child: Text(c.name)))
                      .toList(),
                  onChanged: (v) => setState(() => _destinationClinic = v),
                  validator: (v) => v == null ? 'Selecione a clínica de destino' : null,
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      flex: 3,
                      child: DropdownButtonFormField<String>(
                        initialValue: _specialty,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Especialidade',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: _specialties
                            .map((s) => DropdownMenuItem(value: s, child: Text(s)))
                            .toList(),
                        onChanged: (v) => setState(() => _specialty = v ?? _specialty),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      flex: 2,
                      child: DropdownButtonFormField<String>(
                        initialValue: _priority,
                        isExpanded: true,
                        decoration: const InputDecoration(
                          labelText: 'Prioridade',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: _priorities
                            .map((p) => DropdownMenuItem(value: p, child: Text(p)))
                            .toList(),
                        onChanged: (v) => setState(() => _priority = v ?? 'Normal'),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _toothController,
                  decoration: const InputDecoration(
                    labelText: 'Dente / Região (opcional)',
                    hintText: 'Ex.: Dente 26, Sextante 2',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                TextFormField(
                  controller: _reasonController,
                  maxLines: 3,
                  decoration: const InputDecoration(
                    labelText: 'Motivo do Encaminhamento / Conduta *',
                    hintText: 'Descreva o diagnóstico provável e o procedimento solicitado...',
                    border: OutlineInputBorder(),
                  ),
                  validator: (v) =>
                      (v == null || v.trim().length < 5) ? 'Descreva o motivo do encaminhamento' : null,
                ),
                if (OfflinePolicy.isOfflineModeEnabled) ...[
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _generatePdf,
                    onChanged: (v) => setState(() => _generatePdf = v ?? true),
                    title: const Text('Gerar Guia de Encaminhamento em PDF', style: TextStyle(fontSize: 13)),
                    controlAffinity: ListTileControlAffinity.leading,
                    dense: true,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: _isSaving ? null : () => Navigator.pop(context),
          child: const Text('Cancelar'),
        ),
        FilledButton.icon(
          onPressed: _isSaving ? null : _submit,
          icon: _isSaving
              ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              : const Icon(Icons.send_outlined, size: 18),
          label: const Text('Confirmar Encaminhamento'),
        ),
      ],
    );
  }

  Widget _buildReadOnlyHistoryDialog(BuildContext context, ColorScheme cs) {
    return AlertDialog(
      title: Row(
        children: [
          Icon(Icons.swap_horiz_rounded, color: cs.primary),
          const SizedBox(width: 8),
          const Expanded(child: Text('Encaminhamentos (Somente Leitura)')),
        ],
      ),
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: Colors.amber.shade700.withValues(alpha: 0.14),
                borderRadius: BorderRadius.circular(10),
                border: Border.all(color: Colors.amber.shade700.withValues(alpha: 0.45)),
              ),
              child: Row(
                children: [
                  Icon(Icons.lock_outline, size: 18, color: Colors.amber.shade700),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Perfil Aluno: apenas visualização dos encaminhamentos registrados.',
                      style: TextStyle(fontSize: 12.5, color: cs.onSurface),
                    ),
                  ),
                ],
              ),
            ),
            FutureBuilder<Map<String, dynamic>?>(
              future: _readOnlyHistoryFuture,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Padding(
                    padding: EdgeInsets.symmetric(vertical: 20),
                    child: Center(child: CircularProgressIndicator()),
                  );
                }
                if (snapshot.hasError) {
                  return ClinicalSheetErrorView(
                    error: snapshot.error!,
                    compact: true,
                  );
                }
                final raw = snapshot.data?['registros'];
                final items = raw is List
                    ? raw.whereType<Map>().map((m) => Map<String, dynamic>.from(m)).toList()
                    : const <Map<String, dynamic>>[];
                if (items.isEmpty) {
                  return Padding(
                    padding: const EdgeInsets.symmetric(vertical: 16),
                    child: Text(
                      'Nenhum encaminhamento registrado para ${widget.patient.fullName}.',
                      style: TextStyle(color: cs.onSurfaceVariant),
                    ),
                  );
                }
                return ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 320),
                  child: ListView.separated(
                    shrinkWrap: true,
                    itemCount: items.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 8),
                    itemBuilder: (_, idx) {
                      final r = items[idx];
                      return Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: cs.surfaceContainerHigh,
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(color: cs.outlineVariant),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              '${r['origem'] ?? 'Origem'} → ${r['destino'] ?? 'Destino'}',
                              style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 13),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              '${r['data'] ?? ''} • ${r['especialidade'] ?? ''} • Prioridade: ${r['prioridade'] ?? 'Normal'}',
                              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                            ),
                            if ((r['motivo'] ?? '').toString().trim().isNotEmpty) ...[
                              const SizedBox(height: 4),
                              Text(r['motivo'].toString(), style: const TextStyle(fontSize: 12.5)),
                            ],
                          ],
                        ),
                      );
                    },
                  ),
                );
              },
            ),
          ],
        ),
      ),
      actions: [
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Fechar'),
        ),
      ],
    );
  }
}
