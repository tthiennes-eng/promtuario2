import 'package:flutter/material.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../viewmodels/endodontia_viewmodel.dart';

class ExameIntraoralScreen extends ConsumerStatefulWidget {
  final String patientId;
  final String patientName;

  const ExameIntraoralScreen({super.key, required this.patientId, required this.patientName});

  @override
  ConsumerState<ExameIntraoralScreen> createState() => _ExameIntraoralScreenState();
}

class _ExameIntraoralScreenState extends ConsumerState<ExameIntraoralScreen> {
  final Map<String, dynamic> _data = {
    'moles': {
      'Ulceração': false, 'Alteração de cor': false, 'Edema Apical Entumecido': false,
      'Edema Apical Flutuante': false, 'Fístula': false, 'Bolsa Periodontal': false,
      'Sangramento à sondagem': false, 'Dor à sondagem': false, 'Retração gengival': false,
    },
    'profundidade': "",
    'dentais': {
      'Cárie': false, 'Abfração': false, 'Exposição Pulpar Aparente': false,
      'Restauração Ionômero': false, 'Alteração da cor dentária': false,
      'Restauração Amálgama': false, 'Mobilidade dental': false,
      'Restauração Resina': false, 'Dente em infra-oclusão': false,
      'Selamento Provisório': false, 'Dente em sobre-oclusão': false,
    }
  };
  final TextEditingController _profundidadeController = TextEditingController();
  bool _initialized = false;
  bool _isSaving = false;

  @override
  void dispose() {
    _profundidadeController.dispose();
    super.dispose();
  }

  void _mergeSavedData(Map<String, dynamic> saved) {
    if (saved['moles'] is Map) {
      final target = _data['moles'] as Map<String, bool>;
      (saved['moles'] as Map).forEach((k, v) {
        final key = k.toString();
        if (target.containsKey(key)) {
          target[key] = v == true || v?.toString().toLowerCase() == 'true';
        }
      });
    }
    if (saved['dentais'] is Map) {
      final target = _data['dentais'] as Map<String, bool>;
      (saved['dentais'] as Map).forEach((k, v) {
        final key = k.toString();
        if (target.containsKey(key)) {
          target[key] = v == true || v?.toString().toLowerCase() == 'true';
        }
      });
    }
    if (saved.containsKey('profundidade')) {
      final val = (saved['profundidade'] ?? '').toString();
      _data['profundidade'] = val;
      _profundidadeController.text = val;
    }
  }

  @override
  Widget build(BuildContext context) {
    final endoAsync = ref.watch(endodontiaViewModelProvider("intraoral_${widget.patientId}"));

    return Scaffold(
      appBar: AppBar(title: const Text("Exame Intraoral")),
      body: endoAsync.when(
        data: (saved) {
          if (!_initialized) {
            if (saved != null) {
              _mergeSavedData(saved);
            }
            _initialized = true;
          }
          return _buildForm();
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(error: err, onRetry: () => ref.invalidate(endodontiaViewModelProvider('intraoral_${widget.patientId}'))),
      ),
    );
  }

  Widget _buildForm() {
    final moles = _data['moles'] as Map<String, bool>;
    final dentais = _data['dentais'] as Map<String, bool>;

    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildSectionHeader("INSPEÇÃO INTRA-ORAL"),
          
          const Text("Dos Tecidos Moles (Gengiva e Mucosa)", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF006494))),
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(side: BorderSide(color: Colors.grey.shade300), borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  Wrap(
                    children: moles.keys.map((k) => SizedBox(
                      width: 250,
                      child: CheckboxListTile(
                        dense: true, title: Text(k, style: const TextStyle(fontSize: 12)),
                        value: moles[k] ?? false,
                        onChanged: (v) => setState(() => moles[k] = v ?? false),
                        controlAffinity: ListTileControlAffinity.leading,
                      ),
                    )).toList(),
                  ),
                  const Divider(),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                    child: Row(
                      children: [
                        const Text("Profundidade:", style: TextStyle(fontSize: 12)),
                        const SizedBox(width: 8),
                        SizedBox(
                          width: 60,
                          child: TextFormField(
                            key: const Key('intraoral_profundidade_field'),
                            controller: _profundidadeController,
                            keyboardType: const TextInputType.numberWithOptions(decimal: true),
                            decoration: const InputDecoration(isDense: true),
                            onChanged: (v) => _data['profundidade'] = v,
                          ),
                        ),
                        const Text(" mm", style: TextStyle(fontSize: 12)),
                      ],
                    ),
                  )
                ],
              ),
            ),
          ),

          const SizedBox(height: 24),
          const Text("Dos Tecidos Dentais", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: Color(0xFF006494))),
          Card(
            elevation: 0,
            shape: RoundedRectangleBorder(side: BorderSide(color: Colors.grey.shade300), borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Wrap(
                children: dentais.keys.map((k) => SizedBox(
                  width: 250,
                  child: CheckboxListTile(
                    dense: true, title: Text(k, style: const TextStyle(fontSize: 12)),
                    value: dentais[k] ?? false,
                    onChanged: (v) => setState(() => dentais[k] = v ?? false),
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
                            .read(endodontiaViewModelProvider("intraoral_${widget.patientId}").notifier)
                            .save({
                          'moles': Map<String, bool>.from(moles),
                          'profundidade': (_data['profundidade'] ?? '').toString(),
                          'dentais': Map<String, bool>.from(dentais),
                        });
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text("Exame Intraoral salvo!"), backgroundColor: Colors.green),
                          );
                        }
                      } catch (e) {
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(content: Text("Erro ao salvar exame intraoral: $e"), backgroundColor: Colors.red),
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
              label: const Text("SALVAR EXAME INTRAORAL"),
            ),
          )
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Container(width: double.infinity, margin: const EdgeInsets.only(bottom: 16), padding: const EdgeInsets.all(12), decoration: BoxDecoration(color: const Color(0xFF2D3748), borderRadius: BorderRadius.circular(8)), child: Text(title, style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold)));
  }
}
