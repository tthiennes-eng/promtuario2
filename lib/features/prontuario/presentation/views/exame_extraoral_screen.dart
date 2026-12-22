import 'package:flutter/material.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../viewmodels/endodontia_viewmodel.dart';

class ExameExtraoralScreen extends ConsumerStatefulWidget {
  final String patientId;
  final String patientName;

  const ExameExtraoralScreen({super.key, required this.patientId, required this.patientName});

  @override
  ConsumerState<ExameExtraoralScreen> createState() => _ExameExtraoralScreenState();
}

class _ExameExtraoralScreenState extends ConsumerState<ExameExtraoralScreen> {
  final Map<String, bool> _data = {
    'Assimetria facial': false,
    'Tumefação/Edema Facial': false,
    'Fístula Cutânea': false,
    'Enfartamento Ganglionar': false,
  };
  bool _initialized = false;
  bool _isSaving = false;

  @override
  Widget build(BuildContext context) {
    final endoAsync = ref.watch(endodontiaViewModelProvider("extraoral_${widget.patientId}"));

    return Scaffold(
      appBar: AppBar(title: const Text("Exame Extraoral")),
      body: endoAsync.when(
        data: (saved) {
          if (!_initialized) {
            if (saved != null) {
              saved.forEach((k, v) {
                if (_data.containsKey(k)) {
                  _data[k] = v == true || v?.toString().toLowerCase() == 'true';
                }
              });
            }
            _initialized = true;
          }
          return _buildForm();
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(error: err, onRetry: () => ref.invalidate(endodontiaViewModelProvider('extraoral_${widget.patientId}'))),
      ),
    );
  }

  Widget _buildForm() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(color: const Color(0xFF2D3748), borderRadius: BorderRadius.circular(8)),
            child: const Text("INSPEÇÃO EXTRA-ORAL", style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          ),
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(side: BorderSide(color: Colors.grey.shade300), borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                children: _data.keys.map((k) => SizedBox(
                  width: 250,
                  child: CheckboxListTile(
                    title: Text(k, style: const TextStyle(fontSize: 13)),
                    value: _data[k] ?? false,
                    onChanged: (v) => setState(() => _data[k] = v ?? false),
                    controlAffinity: ListTileControlAffinity.leading,
                  ),
                )).toList(),
              ),
            ),
          ),
          const SizedBox(height: 32),
          SizedBox(
            width: double.infinity,
            height: 56,
            child: FilledButton.icon(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFF006494)),
              onPressed: _isSaving
                  ? null
                  : () async {
                      setState(() => _isSaving = true);
                      try {
                        await ref
                            .read(endodontiaViewModelProvider("extraoral_${widget.patientId}").notifier)
                            .save(Map<String, dynamic>.from(_data));
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text("Exame Extraoral salvo!"), backgroundColor: Colors.green),
                          );
                        }
                      } catch (e) {
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text("Erro ao salvar exame extraoral: $e"), backgroundColor: Colors.red),
                          );
                        }
                      } finally {
                        if (mounted) setState(() => _isSaving = false);
                      }
                    },
              icon: _isSaving
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                    )
                  : const Icon(Icons.save),
              label: const Text("SALVAR EXAME EXTRAORAL"),
            ),
          )
        ],
      ),
    );
  }
}
