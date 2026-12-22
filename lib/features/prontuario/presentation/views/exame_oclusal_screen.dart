import 'package:flutter/material.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../viewmodels/endodontia_viewmodel.dart';
import '../widgets/sheet_history_dialog.dart';

/// Estrutura padrão e helpers do Exame Oclusal (Relação Maxilo-Mandibular e Movimentos Mandibulares).
class ExameOclusalData {
  static Map<String, dynamic> createDefault() => <String, dynamic>{
        // Relação Maxilo-Mandibular
        'curvaSpee': '', // normal | alterada
        'curvaSpeeAlterada': '',
        'estabilidadeMandibular': '', // sim | nao
        'dimensaoVerticalOclusao': '', // normal | diminuida | aumentada
        'mordidaAbertaAnterior': '', // ausente | presente
        'mordidaCruzada': '', // ausente | anterior | posterior
        'mordidaCruzadaPosteriorLado': '',
        'oclusaoAtipica': '', // ausente | presente
        'colapsoOclusal': '', // ausente | presente

        // Movimentos Mandibulares — 1. Abertura e Fechamento
        'aberturaFechamento': '', // post_intenso_ant_suave | somente_posteriores | somente_anteriores
        'contatoPrematuro': '', // nao | sim
        'contatoPrematuroDentes': '',

        // 2. Protrusão
        'protrusao': '', // anteriores_sem_interferencia | anteriores_com_interferencia | somente_posteriores
        'protrusaoSemInterfDentes': '',
        'protrusaoComInterfDentes': '',

        // 3. Lateralidade Direita
        'latDireita': '', // guia_canino | grupo_total | grupo_parcial
        'latDireitaGrupoParcialDentes': '',
        'latDireitaInterfTrabalho': '', // nao | sim
        'latDireitaInterfTrabalhoDentes': '',
        'latDireitaInterfBalanceio': '', // nao | sim
        'latDireitaInterfBalanceioDentes': '',

        // 4. Lateralidade Esquerda
        'latEsquerda': '', // guia_canino | grupo_total | grupo_parcial
        'latEsquerdaGrupoParcialDentes': '',
        'latEsquerdaInterfTrabalho': '', // nao | sim
        'latEsquerdaInterfTrabalhoDentes': '',
        'latEsquerdaInterfBalanceio': '', // nao | sim
        'latEsquerdaInterfBalanceioDentes': '',
      };

  static List<String> formatSummaryLines(Map<String, dynamic>? data) {
    if (data == null || data.isEmpty) return const [];
    String s(String key) => (data[key] ?? '').toString().trim();
    final lines = <String>[];

    void addOpt(String label, String raw, Map<String, String> labels, {String? detail}) {
      if (raw.isEmpty) return;
      final readable = labels[raw] ?? raw;
      final d = detail?.trim() ?? '';
      lines.add(d.isEmpty ? '$label: $readable' : '$label: $readable ($d)');
    }

    addOpt(
      'Curva de Spee',
      s('curvaSpee'),
      {'normal': 'Normal (ascendente post)', 'alterada': 'Alterada'},
      detail: s('curvaSpee') == 'alterada' ? s('curvaSpeeAlterada') : null,
    );
    addOpt(
      'Estabilidade Mandibular (contenção posterior)',
      s('estabilidadeMandibular'),
      {'sim': 'Sim', 'nao': 'Não'},
    );
    addOpt(
      'Dimensão Vertical de Oclusão',
      s('dimensaoVerticalOclusao'),
      {'normal': 'Normal', 'diminuida': 'Diminuída', 'aumentada': 'Aumentada'},
    );
    addOpt(
      'Mordida Aberta Anterior',
      s('mordidaAbertaAnterior'),
      {'ausente': 'Ausente', 'presente': 'Presente'},
    );
    addOpt(
      'Mordida Cruzada',
      s('mordidaCruzada'),
      {'ausente': 'Ausente', 'anterior': 'Anterior', 'posterior': 'Posterior'},
      detail: s('mordidaCruzada') == 'posterior' && s('mordidaCruzadaPosteriorLado').isNotEmpty
          ? 'Lado: ${s('mordidaCruzadaPosteriorLado')}'
          : null,
    );
    addOpt(
      'Oclusão atípica',
      s('oclusaoAtipica'),
      {'ausente': 'Ausente', 'presente': 'Presente'},
    );
    addOpt(
      'Colapso Oclusal',
      s('colapsoOclusal'),
      {'ausente': 'Ausente', 'presente': 'Presente'},
    );

    addOpt(
      '1. Abertura e Fechamento',
      s('aberturaFechamento'),
      {
        'post_intenso_ant_suave': 'Post. intenso + ant. suave',
        'somente_posteriores': 'Somente posteriores',
        'somente_anteriores': 'Somente anteriores',
      },
    );
    addOpt(
      'Contato prematuro',
      s('contatoPrematuro'),
      {'nao': 'Não', 'sim': 'Sim'},
      detail: s('contatoPrematuro') == 'sim' && s('contatoPrematuroDentes').isNotEmpty
          ? 'Dentes: ${s('contatoPrematuroDentes')}'
          : null,
    );

    final prot = s('protrusao');
    String? protDetail;
    if (prot == 'anteriores_sem_interferencia' && s('protrusaoSemInterfDentes').isNotEmpty) {
      protDetail = 'Dentes: ${s('protrusaoSemInterfDentes')}';
    } else if (prot == 'anteriores_com_interferencia' && s('protrusaoComInterfDentes').isNotEmpty) {
      protDetail = 'Dentes: ${s('protrusaoComInterfDentes')}';
    }
    addOpt(
      '2. Protrusão',
      prot,
      {
        'anteriores_sem_interferencia': 'Anteriores sem interferência',
        'anteriores_com_interferencia': 'Anteriores com interferência',
        'somente_posteriores': 'Somente posteriores',
      },
      detail: protDetail,
    );

    addOpt(
      '3. Lateralidade Direita',
      s('latDireita'),
      {'guia_canino': 'Guia canino', 'grupo_total': 'Grupo total', 'grupo_parcial': 'Grupo parcial'},
      detail: s('latDireita') == 'grupo_parcial' && s('latDireitaGrupoParcialDentes').isNotEmpty
          ? 'Dentes: ${s('latDireitaGrupoParcialDentes')}'
          : null,
    );
    addOpt(
      'Lat. Direita — Interferência L. Trabalho',
      s('latDireitaInterfTrabalho'),
      {'nao': 'Não', 'sim': 'Sim'},
      detail: s('latDireitaInterfTrabalho') == 'sim' && s('latDireitaInterfTrabalhoDentes').isNotEmpty
          ? 'Dentes: ${s('latDireitaInterfTrabalhoDentes')}'
          : null,
    );
    addOpt(
      'Lat. Direita — Interferência L. Balanceio',
      s('latDireitaInterfBalanceio'),
      {'nao': 'Não', 'sim': 'Sim'},
      detail: s('latDireitaInterfBalanceio') == 'sim' && s('latDireitaInterfBalanceioDentes').isNotEmpty
          ? 'Dentes: ${s('latDireitaInterfBalanceioDentes')}'
          : null,
    );

    addOpt(
      '4. Lateralidade Esquerda',
      s('latEsquerda'),
      {'guia_canino': 'Guia canino', 'grupo_total': 'Grupo total', 'grupo_parcial': 'Grupo parcial'},
      detail: s('latEsquerda') == 'grupo_parcial' && s('latEsquerdaGrupoParcialDentes').isNotEmpty
          ? 'Dentes: ${s('latEsquerdaGrupoParcialDentes')}'
          : null,
    );
    addOpt(
      'Lat. Esquerda — Interferência L. Trabalho',
      s('latEsquerdaInterfTrabalho'),
      {'nao': 'Não', 'sim': 'Sim'},
      detail: s('latEsquerdaInterfTrabalho') == 'sim' && s('latEsquerdaInterfTrabalhoDentes').isNotEmpty
          ? 'Dentes: ${s('latEsquerdaInterfTrabalhoDentes')}'
          : null,
    );
    addOpt(
      'Lat. Esquerda — Interferência L. Balanceio',
      s('latEsquerdaInterfBalanceio'),
      {'nao': 'Não', 'sim': 'Sim'},
      detail: s('latEsquerdaInterfBalanceio') == 'sim' && s('latEsquerdaInterfBalanceioDentes').isNotEmpty
          ? 'Dentes: ${s('latEsquerdaInterfBalanceioDentes')}'
          : null,
    );

    return lines;
  }
}

class ExameOclusalScreen extends ConsumerStatefulWidget {
  final String patientId;
  final String patientName;

  const ExameOclusalScreen({
    super.key,
    required this.patientId,
    required this.patientName,
  });

  @override
  ConsumerState<ExameOclusalScreen> createState() => _ExameOclusalScreenState();
}

class _ExameOclusalScreenState extends ConsumerState<ExameOclusalScreen> {
  static const _primaryColor = Color(0xFF006494);

  final Map<String, dynamic> _data = ExameOclusalData.createDefault();
  final Map<String, TextEditingController> _controllers = {};
  bool _initialized = false;
  bool _isSaving = false;

  String get _storageKey => 'oclusal_${widget.patientId}';

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _ctrl(String key) {
    return _controllers.putIfAbsent(
      key,
      () => TextEditingController(text: (_data[key] ?? '').toString()),
    );
  }

  void _initFields(Map<String, dynamic>? saved) {
    _data
      ..clear()
      ..addAll(ExameOclusalData.createDefault());
    if (saved != null) {
      saved.forEach((k, v) {
        if (v != null) _data[k] = v.toString();
      });
    }
    for (final entry in _controllers.entries) {
      entry.value.text = (_data[entry.key] ?? '').toString();
    }
  }

  static const Map<String, List<({String expectedValue, String childKey})>> _conditionalChildren = {
    'curvaSpee': [(expectedValue: 'alterada', childKey: 'curvaSpeeAlterada')],
    'mordidaCruzada': [(expectedValue: 'posterior', childKey: 'mordidaCruzadaPosteriorLado')],
    'contatoPrematuro': [(expectedValue: 'sim', childKey: 'contatoPrematuroDentes')],
    'protrusao': [
      (expectedValue: 'anteriores_sem_interferencia', childKey: 'protrusaoSemInterfDentes'),
      (expectedValue: 'anteriores_com_interferencia', childKey: 'protrusaoComInterfDentes'),
    ],
    'latDireita': [(expectedValue: 'grupo_parcial', childKey: 'latDireitaGrupoParcialDentes')],
    'latDireitaInterfTrabalho': [(expectedValue: 'sim', childKey: 'latDireitaInterfTrabalhoDentes')],
    'latDireitaInterfBalanceio': [(expectedValue: 'sim', childKey: 'latDireitaInterfBalanceioDentes')],
    'latEsquerda': [(expectedValue: 'grupo_parcial', childKey: 'latEsquerdaGrupoParcialDentes')],
    'latEsquerdaInterfTrabalho': [(expectedValue: 'sim', childKey: 'latEsquerdaInterfTrabalhoDentes')],
    'latEsquerdaInterfBalanceio': [(expectedValue: 'sim', childKey: 'latEsquerdaInterfBalanceioDentes')],
  };

  void _clearInactiveConditionalChildren([String? onlyParentKey]) {
    final keys = onlyParentKey != null ? [onlyParentKey] : _conditionalChildren.keys;
    for (final parentKey in keys) {
      final rules = _conditionalChildren[parentKey];
      if (rules == null) continue;
      final currentVal = (_data[parentKey] ?? '').toString();
      for (final rule in rules) {
        if (currentVal != rule.expectedValue) {
          _data[rule.childKey] = '';
          _controllers[rule.childKey]?.clear();
        }
      }
    }
  }

  Future<void> _save() async {
    if (_isSaving || !_initialized) return;
    setState(() => _isSaving = true);
    try {
      for (final entry in _controllers.entries) {
        _data[entry.key] = entry.value.text.trim();
      }
      _clearInactiveConditionalChildren();
      final payload = Map<String, dynamic>.from(_data)
        ..['paciente'] = widget.patientName;
      await ref
          .read(endodontiaViewModelProvider(_storageKey).notifier)
          .save(payload);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Exame Oclusal salvo com sucesso!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erro ao salvar Exame Oclusal: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final sheetAsync = ref.watch(endodontiaViewModelProvider(_storageKey));
    if (!_initialized && sheetAsync.hasValue) {
      _initFields(sheetAsync.value);
      _initialized = true;
    }

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Exame Oclusal', style: TextStyle(fontSize: 17)),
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
              sheetType: 'oclusal',
              sheetTitle: 'Exame Oclusal',
            ),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 12),
            child: FilledButton.icon(
              key: const Key('oclusal_save_appbar_button'),
              onPressed: (_isSaving || !_initialized) ? null : _save,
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
        data: (_) => _buildForm(),
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(error: err, onRetry: () => ref.invalidate(endodontiaViewModelProvider('oclusal_${widget.patientId}'))),
      ),
    );
  }

  Widget _buildForm() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 980),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _buildSectionHeader('RELAÇÃO MAXILO-MANDIBULAR'),
              _buildCard([
                _buildOptionRow(
                  fieldKey: 'curvaSpee',
                  label: 'Curva de Spee',
                  options: const [
                    ('normal', 'normal (ascendente post)'),
                    ('alterada', 'alterada'),
                  ],
                  trailingInput: _buildInlineInput(
                    ctrlKey: 'curvaSpeeAlterada',
                    label: 'Alterada — especifique',
                    width: 260,
                    autoSelectKey: 'curvaSpee',
                    autoSelectValue: 'alterada',
                  ),
                ),
                const Divider(height: 20),
                _buildOptionRow(
                  fieldKey: 'estabilidadeMandibular',
                  label: 'Estabilidade Mandibular (contenção posterior)',
                  options: const [
                    ('sim', 'sim'),
                    ('nao', 'não'),
                  ],
                ),
                const Divider(height: 20),
                _buildOptionRow(
                  fieldKey: 'dimensaoVerticalOclusao',
                  label: 'Dimensão Vertical de Oclusão',
                  options: const [
                    ('normal', 'normal'),
                    ('diminuida', 'diminuída'),
                    ('aumentada', 'aumentada'),
                  ],
                ),
                const Divider(height: 20),
                _buildOptionRow(
                  fieldKey: 'mordidaAbertaAnterior',
                  label: 'Mordida Aberta Anterior',
                  options: const [
                    ('ausente', 'ausente'),
                    ('presente', 'presente'),
                  ],
                ),
                const Divider(height: 20),
                _buildOptionRow(
                  fieldKey: 'mordidaCruzada',
                  label: 'Mordida Cruzada',
                  options: const [
                    ('ausente', 'ausente'),
                    ('anterior', 'anterior'),
                    ('posterior', 'posterior'),
                  ],
                  trailingInput: _buildInlineInput(
                    ctrlKey: 'mordidaCruzadaPosteriorLado',
                    label: 'Posterior — Lado',
                    width: 200,
                    autoSelectKey: 'mordidaCruzada',
                    autoSelectValue: 'posterior',
                  ),
                ),
                const Divider(height: 20),
                _buildOptionRow(
                  fieldKey: 'oclusaoAtipica',
                  label: 'Oclusão atípica',
                  options: const [
                    ('ausente', 'ausente'),
                    ('presente', 'presente'),
                  ],
                ),
                const Divider(height: 20),
                _buildOptionRow(
                  fieldKey: 'colapsoOclusal',
                  label: 'Colapso Oclusal',
                  options: const [
                    ('ausente', 'ausente'),
                    ('presente', 'presente'),
                  ],
                ),
              ]),
              const SizedBox(height: 20),
              _buildSectionHeader('MOVIMENTOS MANDIBULARES'),
              _buildCard([
                // 1. Abertura e Fechamento
                _buildSubTitle('1. Abertura e Fechamento'),
                _buildOptionRow(
                  fieldKey: 'aberturaFechamento',
                  label: 'Contatos em Abertura e Fechamento',
                  options: const [
                    ('post_intenso_ant_suave', 'post. intenso + ant. suave'),
                    ('somente_posteriores', 'somente posteriores'),
                    ('somente_anteriores', 'somente anteriores'),
                  ],
                ),
                const SizedBox(height: 10),
                _buildOptionRow(
                  fieldKey: 'contatoPrematuro',
                  label: 'Contato prematuro',
                  options: const [
                    ('nao', 'Não'),
                    ('sim', 'Sim'),
                  ],
                  trailingInput: _buildInlineInput(
                    ctrlKey: 'contatoPrematuroDentes',
                    label: 'Dentes',
                    width: 240,
                    autoSelectKey: 'contatoPrematuro',
                    autoSelectValue: 'sim',
                  ),
                ),
                const Divider(height: 28),

                // 2. Protrusão
                _buildSubTitle('2. Protrusão'),
                _buildOptionRow(
                  fieldKey: 'protrusao',
                  label: 'Guia / Contatos em Protrusão',
                  options: const [
                    ('anteriores_sem_interferencia', 'anteriores sem interferência'),
                    ('anteriores_com_interferencia', 'anteriores com interferência'),
                    ('somente_posteriores', 'somente posteriores'),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    _buildInlineInput(
                      ctrlKey: 'protrusaoSemInterfDentes',
                      label: 'Dentes (anteriores sem interferência)',
                      width: 280,
                      autoSelectKey: 'protrusao',
                      autoSelectValue: 'anteriores_sem_interferencia',
                    ),
                    _buildInlineInput(
                      ctrlKey: 'protrusaoComInterfDentes',
                      label: 'Dentes (anteriores com interferência)',
                      width: 280,
                      autoSelectKey: 'protrusao',
                      autoSelectValue: 'anteriores_com_interferencia',
                    ),
                  ],
                ),
                const Divider(height: 28),

                // 3. Lateralidade Direita
                _buildSubTitle('3. Lateralidade Direita'),
                _buildOptionRow(
                  fieldKey: 'latDireita',
                  label: 'Desoclusão (Lateralidade Direita)',
                  options: const [
                    ('guia_canino', 'guia canino'),
                    ('grupo_total', 'grupo total'),
                    ('grupo_parcial', 'grupo parcial'),
                  ],
                  trailingInput: _buildInlineInput(
                    ctrlKey: 'latDireitaGrupoParcialDentes',
                    label: 'Grupo parcial — Dentes',
                    width: 230,
                    autoSelectKey: 'latDireita',
                    autoSelectValue: 'grupo_parcial',
                  ),
                ),
                const SizedBox(height: 10),
                _buildOptionRow(
                  fieldKey: 'latDireitaInterfTrabalho',
                  label: 'Interferência L. Trabalho',
                  options: const [
                    ('nao', 'Não'),
                    ('sim', 'Sim'),
                  ],
                  trailingInput: _buildInlineInput(
                    ctrlKey: 'latDireitaInterfTrabalhoDentes',
                    label: 'Dentes',
                    width: 240,
                    autoSelectKey: 'latDireitaInterfTrabalho',
                    autoSelectValue: 'sim',
                  ),
                ),
                const SizedBox(height: 10),
                _buildOptionRow(
                  fieldKey: 'latDireitaInterfBalanceio',
                  label: 'Interferência L. Balanceio',
                  options: const [
                    ('nao', 'Não'),
                    ('sim', 'Sim'),
                  ],
                  trailingInput: _buildInlineInput(
                    ctrlKey: 'latDireitaInterfBalanceioDentes',
                    label: 'Dentes',
                    width: 240,
                    autoSelectKey: 'latDireitaInterfBalanceio',
                    autoSelectValue: 'sim',
                  ),
                ),
                const Divider(height: 28),

                // 4. Lateralidade Esquerda
                _buildSubTitle('4. Lateralidade Esquerda'),
                _buildOptionRow(
                  fieldKey: 'latEsquerda',
                  label: 'Desoclusão (Lateralidade Esquerda)',
                  options: const [
                    ('guia_canino', 'guia canino'),
                    ('grupo_total', 'grupo total'),
                    ('grupo_parcial', 'grupo parcial'),
                  ],
                  trailingInput: _buildInlineInput(
                    ctrlKey: 'latEsquerdaGrupoParcialDentes',
                    label: 'Grupo parcial — Dentes',
                    width: 230,
                    autoSelectKey: 'latEsquerda',
                    autoSelectValue: 'grupo_parcial',
                  ),
                ),
                const SizedBox(height: 10),
                _buildOptionRow(
                  fieldKey: 'latEsquerdaInterfTrabalho',
                  label: 'Interferência L. Trabalho',
                  options: const [
                    ('nao', 'Não'),
                    ('sim', 'Sim'),
                  ],
                  trailingInput: _buildInlineInput(
                    ctrlKey: 'latEsquerdaInterfTrabalhoDentes',
                    label: 'Dentes',
                    width: 240,
                    autoSelectKey: 'latEsquerdaInterfTrabalho',
                    autoSelectValue: 'sim',
                  ),
                ),
                const SizedBox(height: 10),
                _buildOptionRow(
                  fieldKey: 'latEsquerdaInterfBalanceio',
                  label: 'Interferência L. Balanceio',
                  options: const [
                    ('nao', 'Não'),
                    ('sim', 'Sim'),
                  ],
                  trailingInput: _buildInlineInput(
                    ctrlKey: 'latEsquerdaInterfBalanceioDentes',
                    label: 'Dentes',
                    width: 240,
                    autoSelectKey: 'latEsquerdaInterfBalanceio',
                    autoSelectValue: 'sim',
                  ),
                ),
              ]),
              const SizedBox(height: 20),
              SizedBox(
                height: 52,
                child: FilledButton.icon(
                  key: const Key('oclusal_save_bottom_button'),
                  onPressed: _isSaving ? null : _save,
                  icon: const Icon(Icons.save_outlined),
                  label: Text(
                    _isSaving ? 'SALVANDO...' : 'SALVAR EXAME OCLUSAL',
                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  style: FilledButton.styleFrom(
                    backgroundColor: _primaryColor,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10, left: 4),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 13,
          fontWeight: FontWeight.bold,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          letterSpacing: 0.8,
        ),
      ),
    );
  }

  Widget _buildSubTitle(String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 14,
          fontWeight: FontWeight.bold,
          color: Theme.of(context).colorScheme.primary,
        ),
      ),
    );
  }

  Widget _buildCard(List<Widget> children) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _buildOptionRow({
    required String fieldKey,
    required String label,
    required List<(String value, String text)> options,
    Widget? trailingInput,
  }) {
    final cs = Theme.of(context).colorScheme;
    final current = (_data[fieldKey] ?? '').toString();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 13,
            fontWeight: FontWeight.w600,
            color: cs.onSurface,
          ),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            ...options.map((opt) {
              final selected = current == opt.$1;
              return ChoiceChip(
                key: Key('oclusal_${fieldKey}_${opt.$1}'),
                label: Text(opt.$2, style: const TextStyle(fontSize: 12.5)),
                selected: selected,
                selectedColor: cs.primary.withValues(alpha: 0.18),
                checkmarkColor: cs.primary,
                onSelected: (sel) {
                  setState(() {
                    _data[fieldKey] = sel ? opt.$1 : '';
                    _clearInactiveConditionalChildren(fieldKey);
                  });
                },
              );
            }),
            if (trailingInput != null) trailingInput,
          ],
        ),
      ],
    );
  }

  Widget _buildInlineInput({
    required String ctrlKey,
    required String label,
    required double width,
    required String autoSelectKey,
    required String autoSelectValue,
  }) {
    return SizedBox(
      width: width,
      child: TextFormField(
        key: Key('oclusal_input_$ctrlKey'),
        controller: _ctrl(ctrlKey),
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
        onChanged: (v) {
          _data[ctrlKey] = v;
          if (v.trim().isNotEmpty && _data[autoSelectKey] != autoSelectValue) {
            setState(() {
              _data[autoSelectKey] = autoSelectValue;
            });
          }
        },
      ),
    );
  }
}
