import 'package:flutter/material.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../domain/entities/anamnese_clinic_schema.dart';
import '../viewmodels/endodontia_viewmodel.dart';
import '../widgets/sheet_history_dialog.dart';

class AnamneseScreen extends ConsumerStatefulWidget {
  final String patientId;
  final String patientName;

  const AnamneseScreen({
    super.key,
    required this.patientId,
    required this.patientName,
  });

  @override
  ConsumerState<AnamneseScreen> createState() => _AnamneseScreenState();
}

class _AnamneseScreenState extends ConsumerState<AnamneseScreen> {
  final _formKey = GlobalKey<FormState>();
  final Map<String, dynamic> _data = {};
  final Map<String, TextEditingController> _controllers = {};
  bool _initialized = false;
  bool _isSaving = false;
  int _bpRowSeq = 0;
  AnamneseClinicFilter _selectedFilter = AnamneseClinicFilter.todas;

  @override
  void dispose() {
    for (final c in _controllers.values) {
      c.dispose();
    }
    super.dispose();
  }

  TextEditingController _ctrl(String key, dynamic initialValue) {
    return _controllers.putIfAbsent(
      key,
      () => TextEditingController(text: (initialValue ?? '').toString()),
    );
  }

  String _nextBpRowId() {
    _bpRowSeq += 1;
    return 'bp_$_bpRowSeq';
  }

  void _syncBpRowSeqFromId(String id) {
    final match = RegExp(r'^bp_(\d+)$').firstMatch(id.trim());
    if (match != null) {
      final seq = int.tryParse(match.group(1)!);
      if (seq != null && seq > _bpRowSeq) {
        _bpRowSeq = seq;
      }
    }
  }

  List<Map<String, dynamic>> _ensurePressaoAfericoes(
    Map<String, dynamic> pressao,
  ) {
    final raw = pressao['afericoes'];
    if (raw is List<Map<String, dynamic>> && raw.isNotEmpty) {
      final seen = <String>{};
      for (final item in raw) {
        final existingId = (item['id'] ?? '').toString().trim();
        if (existingId.isNotEmpty) {
          _syncBpRowSeqFromId(existingId);
        }
      }
      for (final item in raw) {
        final existingId = (item['id'] ?? '').toString().trim();
        if (existingId.isEmpty || !seen.add(existingId)) {
          final fresh = _nextBpRowId();
          item['id'] = fresh;
          seen.add(fresh);
        }
      }
      return raw;
    }

    final normalized = <Map<String, dynamic>>[];
    if (raw is List && raw.isNotEmpty) {
      // Primeiro avança _bpRowSeq acima de todos os IDs existentes para evitar colisão (CRIT-13)
      for (final item in raw) {
        if (item is Map) {
          final existingId = (item['id'] ?? '').toString().trim();
          if (existingId.isNotEmpty) {
            _syncBpRowSeqFromId(existingId);
          }
        }
      }
      final seen = <String>{};
      for (final item in raw) {
        if (item is Map) {
          final m = Map<String, dynamic>.from(item);
          final existingId = (m['id'] ?? '').toString().trim();
          final resolvedId = (existingId.isNotEmpty && seen.add(existingId))
              ? existingId
              : _nextBpRowId();
          seen.add(resolvedId);
          normalized.add(<String, dynamic>{
            'id': resolvedId,
            'qual': (m['qual'] ?? m['pressure'] ?? '').toString(),
            'pulso': (m['pulso'] ?? '').toString(),
            'data': (m['data'] ?? m['date'] ?? '').toString(),
            'hora': (m['hora'] ?? m['time'] ?? '').toString(),
          });
        }
      }
    }

    if (normalized.isEmpty) {
      normalized.add(<String, dynamic>{
        'id': _nextBpRowId(),
        'qual': (pressao['qual'] ?? '').toString(),
        'pulso': (pressao['pulso'] ?? '').toString(),
        'data': (pressao['data'] ?? '').toString(),
        'hora': (pressao['hora'] ?? '').toString(),
      });
    }

    pressao['afericoes'] = normalized;
    return normalized;
  }

  void _syncPressaoLegacyFields(Map<String, dynamic> pressao) {
    final rows = _ensurePressaoAfericoes(pressao);
    Map<String, dynamic> primary = rows.first;
    for (final row in rows.reversed) {
      final hasAny =
          (row['qual']?.toString().trim().isNotEmpty ?? false) ||
          (row['pulso']?.toString().trim().isNotEmpty ?? false) ||
          (row['data']?.toString().trim().isNotEmpty ?? false) ||
          (row['hora']?.toString().trim().isNotEmpty ?? false);
      if (hasAny) {
        primary = row;
        break;
      }
    }
    pressao['qual'] = (primary['qual'] ?? '').toString();
    pressao['pulso'] = (primary['pulso'] ?? '').toString();
    pressao['data'] = (primary['data'] ?? '').toString();
    pressao['hora'] = (primary['hora'] ?? '').toString();
  }

  void _addPressaoAfericao(Map<String, dynamic> pressao) {
    final rows = _ensurePressaoAfericoes(pressao);
    setState(() {
      rows.add(<String, dynamic>{
        'id': _nextBpRowId(),
        'qual': '',
        'pulso': '',
        'data': '',
        'hora': '',
      });
    });
  }

  void _removePressaoAfericao(Map<String, dynamic> pressao, int index) {
    final rows = _ensurePressaoAfericoes(pressao);
    if (rows.length <= 1 || index < 0 || index >= rows.length) return;
    final toDispose = <TextEditingController>[];
    setState(() {
      final removed = rows.removeAt(index);
      final id = removed['id']?.toString() ?? '';
      if (id.isNotEmpty) {
        for (final field in const ['qual', 'pulso', 'data', 'hora']) {
          final ctrl = _controllers.remove('sistemico.pressao.afericao.$id.$field');
          if (ctrl != null) toDispose.add(ctrl);
        }
      }
      _syncPressaoLegacyFields(pressao);
    });
    if (toDispose.isNotEmpty) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        for (final ctrl in toDispose) {
          ctrl.dispose();
        }
      });
    }
  }

  void _initFields(Map<String, dynamic>? savedData) {
    _data
      ..clear()
      ..addAll(AnamneseClinicSchema.createDefaultData(widget.patientName));
    if (savedData != null) {
      AnamneseClinicSchema.deepMerge(_data, savedData);
    }
    _data['paciente'] = widget.patientName;
    final sistemico = _asMap('sistemico');
    final pressao = _asSubMap(sistemico, 'pressao');
    _ensurePressaoAfericoes(pressao);
    _syncPressaoLegacyFields(pressao);
  }

  bool _asBool(dynamic v) => v == true || v == 'true';

  List<String> _asStringList(dynamic v) {
    if (v is List<String>) return v;
    if (v is List) return v.map((e) => e.toString()).toList();
    return <String>[];
  }

  Map<String, dynamic> _asMap(String key) {
    final v = _data[key];
    if (v is Map<String, dynamic>) return v;
    if (v is Map) {
      final converted = Map<String, dynamic>.from(v);
      _data[key] = converted;
      return converted;
    }
    final empty = <String, dynamic>{};
    _data[key] = empty;
    return empty;
  }

  Map<String, dynamic> _asSubMap(Map<String, dynamic> parent, String key) {
    final v = parent[key];
    if (v is Map<String, dynamic>) return v;
    if (v is Map) {
      final converted = Map<String, dynamic>.from(v);
      parent[key] = converted;
      return converted;
    }
    final empty = <String, dynamic>{};
    parent[key] = empty;
    return empty;
  }

  @override
  Widget build(BuildContext context) {
    final endoAsync = ref.watch(
      endodontiaViewModelProvider('anamnese_${widget.patientId}'),
    );

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Ficha de Anamnese Unificada', style: TextStyle(fontSize: 17)),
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
              sheetType: 'anamnese',
              sheetTitle: 'Anamnese',
            ),
          ),
        ],
      ),
      body: endoAsync.when(
        data: (savedData) {
          if (!_initialized) {
            _initFields(savedData);
            _initialized = true;
          }
          return Column(
            children: [
              _buildClinicFilterBar(),
              Expanded(child: _buildForm()),
            ],
          );
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => ClinicalSheetErrorView(error: err, onRetry: () => ref.invalidate(endodontiaViewModelProvider('anamnese_${widget.patientId}'))),
      ),
    );
  }

  /// Barra fixa superior de filtro por clínica.
  /// Todas as perguntas permanecem visíveis; apenas as da clínica selecionada ficam editáveis.
  Widget _buildClinicFilterBar() {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final editableCount = AnamneseClinicSchema.editableCountFor(_selectedFilter);
    final totalCount = AnamneseClinicSchema.totalFieldsCount;
    final isFiltered = _selectedFilter != AnamneseClinicFilter.todas;
    final badgeAccent = isFiltered
        ? cs.primary
        : (isDark ? const Color(0xFF34D399) : const Color(0xFF15803D));

    return Material(
      elevation: 0,
      color: cs.surface,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
        decoration: BoxDecoration(
          border: Border(bottom: BorderSide(color: cs.outlineVariant)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.filter_alt_outlined, size: 18, color: cs.primary),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    'Filtrar Edição por Clínica (todas as perguntas permanecem visíveis)',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.bold,
                      color: cs.onSurface,
                    ),
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: badgeAccent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: badgeAccent.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Text(
                    '$editableCount/$totalCount editáveis',
                    style: TextStyle(
                      fontSize: 11.5,
                      fontWeight: FontWeight.bold,
                      color: badgeAccent,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: AnamneseClinicFilter.values.map((clinic) {
                final selected = _selectedFilter == clinic;
                return ChoiceChip(
                  key: Key('anamnese_filter_${clinic.id}'),
                  label: Text(clinic.label),
                  selected: selected,
                  selectedColor: cs.primary,
                  backgroundColor: cs.surfaceContainerHigh,
                  labelStyle: TextStyle(
                    fontSize: 12,
                    fontWeight: selected ? FontWeight.bold : FontWeight.w500,
                    color: selected ? cs.onPrimary : cs.onSurface,
                  ),
                  checkmarkColor: cs.onPrimary,
                  onSelected: (_) => setState(() => _selectedFilter = clinic),
                );
              }).toList(),
            ),
            const SizedBox(height: 6),
            Text(
              isFiltered
                  ? '${_selectedFilter.subtitle} — campos de outras clínicas exibidos em modo somente leitura.'
                  : _selectedFilter.subtitle,
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildForm() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSection1MainComplaint(),
            _buildSection2MedicalCareAndMeds(),
            _buildSection3SystemicConditions(),
            _buildSection4LifestyleAndStress(),
            _buildSection5DentalHistoryAndOcclusion(),
            _buildSection6BiofilmAndHygiene(),
            _buildSection7PainSemiology(),
            const SizedBox(height: 36),
            _buildSaveButton(),
            const SizedBox(height: 48),
          ],
        ),
      ),
    );
  }

  // ── SEÇÃO 1: QUEIXA PRINCIPAL, HDA E HISTÓRIA FAMILIAR ─────────────────────

  Widget _buildSection1MainComplaint() {
    const fieldIds = [
      'queixaPrincipal',
      'historiaDoencaAtual',
      'historiaFamiliar',
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader('1. QUEIXA PRINCIPAL, HDA E HISTÓRIA FAMILIAR', fieldIds),
        _buildSectionCard([
          _buildFieldBlock(
            fieldId: 'queixaPrincipal',
            child: (editable) => _buildTextField(
              ctrlKey: 'queixaPrincipal',
              label: 'Queixa principal (nas palavras do paciente)',
              initial: _data['queixaPrincipal'],
              editable: editable,
              maxLines: 2,
              onChanged: (v) => _data['queixaPrincipal'] = v,
            ),
          ),
          const SizedBox(height: 12),
          _buildFieldBlock(
            fieldId: 'historiaDoencaAtual',
            child: (editable) => _buildTextField(
              ctrlKey: 'historiaDoencaAtual',
              label: 'História da Doença Atual (HDA)',
              initial: _data['historiaDoencaAtual'],
              editable: editable,
              maxLines: 2,
              onChanged: (v) => _data['historiaDoencaAtual'] = v,
            ),
          ),
          const SizedBox(height: 12),
          _buildFieldBlock(
            fieldId: 'historiaFamiliar',
            child: (editable) => _buildTextField(
              ctrlKey: 'historiaFamiliar',
              label: 'História Familiar (doenças relevantes na família)',
              initial: _data['historiaFamiliar'],
              editable: editable,
              maxLines: 2,
              onChanged: (v) => _data['historiaFamiliar'] = v,
            ),
          ),
        ]),
      ],
    );
  }

  // ── SEÇÃO 2: CUIDADO MÉDICO E USO DE MEDICAMENTOS ──────────────────────────

  Widget _buildSection2MedicalCareAndMeds() {
    const fieldIds = [
      'tratamentoMedico',
      'medicamentosContinuos',
      'medicamentosNaoContinuos',
      'substanciasControladas',
      'radiacaoQuimio',
      'tratamentoPsiquiatrico',
    ];

    final tratMed = _asMap('tratamentoMedico');
    final subst = _asMap('substanciasControladas');
    final rad = _asMap('radiacaoQuimio');
    final psiq = _asMap('tratamentoPsiquiatrico');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader('2. CUIDADO MÉDICO E USO DE MEDICAMENTOS', fieldIds),
        _buildSectionCard([
          _buildFieldBlock(
            fieldId: 'tratamentoMedico',
            title: 'Está sob cuidado / tratamento médico?',
            child: (editable) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildSimNaoRow(
                  value: _asBool(tratMed['sim']),
                  editable: editable,
                  onChanged: (v) => setState(() => tratMed['sim'] = v),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    SizedBox(
                      width: 220,
                      child: _buildTextField(
                        ctrlKey: 'tratamentoMedico.desdeQuando',
                        label: 'Desde quando?',
                        initial: tratMed['desdeQuando'],
                        editable: editable,
                        onChanged: (v) => tratMed['desdeQuando'] = v,
                      ),
                    ),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 340),
                      child: _buildTextField(
                        ctrlKey: 'tratamentoMedico.porQue',
                        label: 'Por quê?',
                        initial: tratMed['porQue'],
                        editable: editable,
                        onChanged: (v) => tratMed['porQue'] = v,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _buildFieldBlock(
            fieldId: 'medicamentosContinuos',
            title: 'Uso atual de medicamentos / Uso contínuo',
            child: (editable) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildSimNaoRow(
                  value: _asBool(_data['usaMedicamentos']) ||
                      (_data['medicamentosAtuais']?.toString().trim().isNotEmpty ?? false),
                  editable: editable,
                  onChanged: (v) => setState(() {
                    _data['usaMedicamentos'] = v;
                    if (!v) {
                      _data['medicamentosAtuais'] = '';
                      _controllers['medicamentosAtuais']?.clear();
                    }
                  }),
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 10,
                  children: [
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 340),
                      child: _buildTextField(
                        ctrlKey: 'medicamentosAtuais',
                        label: 'Quais medicamentos? (uso contínuo / atual)',
                        initial: _data['medicamentosAtuais'],
                        editable: editable,
                        onChanged: (v) {
                          _data['medicamentosAtuais'] = v;
                          if (v.trim().isNotEmpty) _data['usaMedicamentos'] = true;
                        },
                      ),
                    ),
                    SizedBox(
                      width: 240,
                      child: _buildTextField(
                        ctrlKey: 'posologia',
                        label: 'Posologia',
                        initial: _data['posologia'],
                        editable: editable,
                        onChanged: (v) => _data['posologia'] = v,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _buildFieldBlock(
            fieldId: 'medicamentosNaoContinuos',
            child: (editable) => _buildTextField(
              ctrlKey: 'medicamentosNaoContinuos',
              label: 'Medicamentos de uso não contínuo',
              initial: _data['medicamentosNaoContinuos'],
              editable: editable,
              onChanged: (v) => _data['medicamentosNaoContinuos'] = v,
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: _buildFieldBlock(
                  fieldId: 'substanciasControladas',
                  title: 'Utiliza substâncias controladas?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'substanciasControladas.qual',
                    value: _asBool(subst['sim']),
                    qual: subst['qual'],
                    qualLabel: 'Qual?',
                    editable: editable,
                    onToggle: (v) => setState(() => subst['sim'] = v),
                    onQualChanged: (v) => subst['qual'] = v,
                  ),
                ),
              ),
              SizedBox(
                width: 280,
                child: _buildFieldBlock(
                  fieldId: 'radiacaoQuimio',
                  title: 'Tratamento com radiação ou quimioterapia?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(rad['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => rad['sim'] = v),
                  ),
                ),
              ),
              SizedBox(
                width: 280,
                child: _buildFieldBlock(
                  fieldId: 'tratamentoPsiquiatrico',
                  title: 'Está sob tratamento psiquiátrico?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(psiq['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => psiq['sim'] = v),
                  ),
                ),
              ),
            ],
          ),
        ]),
      ],
    );
  }

  // ── SEÇÃO 3: CONDIÇÕES SISTÊMICAS E COMORBIDADES ───────────────────────────

  Widget _buildSection3SystemicConditions() {
    const fieldIds = [
      'sistemico.cardiacos',
      'sistemico.marcapassoValvula',
      'sistemico.febreReumatica',
      'sistemico.pressao',
      'sistemico.diabetes',
      'sistemico.digestivos',
      'sistemico.figado',
      'sistemico.renais',
      'sistemico.respiratorios',
      'sistemico.sinusite',
      'sistemico.neurologicos',
      'sistemico.coagulacao',
      'sistemico.hemorragia',
      'sistemico.alergia',
      'sistemico.problemasAnestesicos',
      'sistemico.cirurgias',
      'sistemico.osteoporose',
      'sistemico.inflamatorias',
      'sistemico.gravidez',
      'sistemico.hepatite',
      'sistemico.hiv',
      'sistemico.doencaVenerea',
      'sistemico.tuberculoseHanseniase',
      'clinica2Comorbidades',
      'cefaleiaEnxaqueca',
      'outrasInfo',
    ];

    final s = _asMap('sistemico');
    final cardiacos = _asSubMap(s, 'cardiacos');
    final marcapasso = _asSubMap(s, 'marcapassoValvula');
    final febreReumatica = _asSubMap(s, 'febreReumatica');
    final pressao = _asSubMap(s, 'pressao');
    final diabetes = _asSubMap(s, 'diabetes');
    final digestivos = _asSubMap(s, 'digestivos');
    final figado = _asSubMap(s, 'figado');
    final renais = _asSubMap(s, 'renais');
    final respiratorios = _asSubMap(s, 'respiratorios');
    final sinusite = _asSubMap(s, 'sinusite');
    final neurologicos = _asSubMap(s, 'neurologicos');
    final coagulacao = _asSubMap(s, 'coagulacao');
    final hemorragia = _asSubMap(s, 'hemorragia');
    final alergia = _asSubMap(s, 'alergia');
    final probAnest = _asSubMap(s, 'problemasAnestesicos');
    final cirurgias = _asSubMap(s, 'cirurgias');
    final osteoporose = _asSubMap(s, 'osteoporose');
    final inflamatorias = _asSubMap(s, 'inflamatorias');
    final gravidez = _asSubMap(s, 'gravidez');
    final hepatite = _asSubMap(s, 'hepatite');
    final hiv = _asSubMap(s, 'hiv');
    final venerea = _asSubMap(s, 'doencaVenerea');
    final tbHans = _asSubMap(s, 'tuberculoseHanseniase');
    final c2Comorb = _asStringList(_data['clinica2Comorbidades']);
    final cefaleia = _asMap('cefaleiaEnxaqueca');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader('3. CONDIÇÕES SISTÊMICAS E COMORBIDADES', fieldIds),
        _buildSectionCard([
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.cardiacos',
                  title: 'Problemas Cardíacos / Doenças Cardiovasculares',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.cardiacos.qual',
                    value: _asBool(cardiacos['sim']),
                    qual: cardiacos['qual'],
                    editable: editable,
                    onToggle: (v) => setState(() => cardiacos['sim'] = v),
                    onQualChanged: (v) => cardiacos['qual'] = v,
                  ),
                ),
              ),
              SizedBox(
                width: 260,
                child: _buildFieldBlock(
                  fieldId: 'sistemico.marcapassoValvula',
                  title: 'Usa marca-passo ou válvula cardíaca?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(marcapasso['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => marcapasso['sim'] = v),
                  ),
                ),
              ),
              SizedBox(
                width: 240,
                child: _buildFieldBlock(
                  fieldId: 'sistemico.febreReumatica',
                  title: 'Histórico de febre reumática?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(febreReumatica['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => febreReumatica['sim'] = v),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.digestivos',
                  title: 'Problemas Digestivos / Estomacais / Gastroesofágicos',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.digestivos.qual',
                    value: _asBool(digestivos['sim']),
                    qual: digestivos['qual'],
                    editable: editable,
                    onToggle: (v) => setState(() => digestivos['sim'] = v),
                    onQualChanged: (v) => digestivos['qual'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.figado',
                  title: 'Problemas Hepáticos / Fígado',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.figado.qual',
                    value: _asBool(figado['sim']),
                    qual: figado['qual'],
                    editable: editable,
                    onToggle: (v) => setState(() => figado['sim'] = v),
                    onQualChanged: (v) => figado['qual'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.renais',
                  title: 'Problemas Renais / Doença Renal Crônica',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.renais.qual',
                    value: _asBool(renais['sim']),
                    qual: renais['qual'],
                    editable: editable,
                    onToggle: (v) => setState(() => renais['sim'] = v),
                    onQualChanged: (v) => renais['qual'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.respiratorios',
                  title: 'Distúrbios Respiratórios',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.respiratorios.qual',
                    value: _asBool(respiratorios['sim']),
                    qual: respiratorios['qual'],
                    editable: editable,
                    onToggle: (v) => setState(() => respiratorios['sim'] = v),
                    onQualChanged: (v) => respiratorios['qual'] = v,
                  ),
                ),
              ),
              SizedBox(
                width: 220,
                child: _buildFieldBlock(
                  fieldId: 'sistemico.sinusite',
                  title: 'Sinusite',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(sinusite['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => sinusite['sim'] = v),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.neurologicos',
                  title: 'Problemas Neurológicos / Epilepsia / Ataques Nervosos',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.neurologicos.qual',
                    value: _asBool(neurologicos['sim']),
                    qual: neurologicos['qual'],
                    editable: editable,
                    onToggle: (v) => setState(() => neurologicos['sim'] = v),
                    onQualChanged: (v) => neurologicos['qual'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.coagulacao',
                  title: 'Alterações Sanguíneas / Coagulação (anemia, leucemia, hemofilia)',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.coagulacao.qual',
                    value: _asBool(coagulacao['sim']),
                    qual: coagulacao['qual'],
                    editable: editable,
                    onToggle: (v) => setState(() => coagulacao['sim'] = v),
                    onQualChanged: (v) => coagulacao['qual'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.hemorragia',
                  title: 'História de Hemorragia / Sangramento Excessivo',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.hemorragia.cicatrizacao',
                    value: _asBool(hemorragia['sim']),
                    qual: hemorragia['cicatrizacao'],
                    qualLabel: 'Cicatrização:',
                    editable: editable,
                    onToggle: (v) => setState(() => hemorragia['sim'] = v),
                    onQualChanged: (v) => hemorragia['cicatrizacao'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.alergia',
                  title: 'Alergia a Medicamentos / Anestésicos / Substâncias',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.alergia.qual',
                    value: _asBool(alergia['sim']),
                    qual: alergia['qual'],
                    qualLabel: 'A quê / Qual?',
                    editable: editable,
                    onToggle: (v) => setState(() => alergia['sim'] = v),
                    onQualChanged: (v) => alergia['qual'] = v,
                  ),
                ),
              ),
              SizedBox(
                width: 240,
                child: _buildFieldBlock(
                  fieldId: 'sistemico.problemasAnestesicos',
                  title: 'Problemas com anestésicos?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(probAnest['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => probAnest['sim'] = v),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.cirurgias',
                  title: 'Já fez cirurgias / enfermidade ou cirurgia grave?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'sistemico.cirurgias.qual',
                    value: _asBool(cirurgias['sim']),
                    qual: cirurgias['qual'],
                    qualLabel: 'Qual / Explique:',
                    editable: editable,
                    onToggle: (v) => setState(() => cirurgias['sim'] = v),
                    onQualChanged: (v) => cirurgias['qual'] = v,
                  ),
                ),
              ),
              SizedBox(
                width: 220,
                child: _buildFieldBlock(
                  fieldId: 'sistemico.osteoporose',
                  title: 'Osteoporose',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(osteoporose['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => osteoporose['sim'] = v),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.inflamatorias',
                  title: 'Enfermidades Inflamatórias (Reumatismo / Artrite Reumatoide)',
                  child: (editable) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        children: [
                          _buildInlineCheck(
                            label: 'Sim',
                            value: _asBool(inflamatorias['sim']),
                            editable: editable,
                            onChanged: (v) => setState(() => inflamatorias['sim'] = v),
                          ),
                          _buildInlineCheck(
                            label: 'Reumatismo',
                            value: _asBool(inflamatorias['reumatismo']),
                            editable: editable,
                            onChanged: (v) => setState(() {
                              inflamatorias['reumatismo'] = v;
                              if (v) inflamatorias['sim'] = true;
                            }),
                          ),
                          _buildInlineCheck(
                            label: 'Artrite Reumatoide',
                            value: _asBool(inflamatorias['artriteReumatoide']),
                            editable: editable,
                            onChanged: (v) => setState(() {
                              inflamatorias['artriteReumatoide'] = v;
                              if (v) inflamatorias['sim'] = true;
                            }),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      _buildTextField(
                        ctrlKey: 'sistemico.inflamatorias.qual',
                        label: 'Outra / Detalhes',
                        initial: inflamatorias['qual'],
                        editable: editable,
                        onChanged: (v) => inflamatorias['qual'] = v,
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: 240,
                child: _buildFieldBlock(
                  fieldId: 'sistemico.doencaVenerea',
                  title: 'Tem ou teve doença venérea (IST)?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(venerea['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => venerea['sim'] = v),
                  ),
                ),
              ),
              SizedBox(
                width: 280,
                child: _buildFieldBlock(
                  fieldId: 'sistemico.tuberculoseHanseniase',
                  title: 'Teve ou contato com Tuberculose / Hanseníase?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(tbHans['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => tbHans['sim'] = v),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Pressão Arterial / Hipertensão (unificado para todas as 5 clínicas)
          _buildFieldBlock(
            fieldId: 'sistemico.pressao',
            title: 'Pressão Arterial / Hipertensão',
            child: (editable) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 6,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _buildInlineCheck(
                      label: 'Hipertensão / Alteração de PA',
                      value: _asBool(pressao['sim']),
                      editable: editable,
                      onChanged: (v) => setState(() => pressao['sim'] = v),
                    ),
                    _buildInlineCheck(
                      label: 'Usa medicamento?',
                      value: _asBool(pressao['usaMeds']),
                      editable: editable,
                      onChanged: (v) => setState(() {
                        pressao['usaMeds'] = v;
                        if (v) pressao['sim'] = true;
                      }),
                    ),
                    ...['Alta', 'Baixa', 'Normal'].map(
                      (opt) => ChoiceChip(
                        label: Text(opt, style: const TextStyle(fontSize: 11.5)),
                        selected: pressao['tipoPressao'] == opt,
                        onSelected: editable
                            ? (sel) => setState(() {
                                  pressao['tipoPressao'] = sel ? opt : '';
                                  if (sel && opt != 'Normal') pressao['sim'] = true;
                                })
                            : null,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                ...() {
                  final afericoes = _ensurePressaoAfericoes(pressao);
                  return List<Widget>.generate(afericoes.length, (idx) {
                    final row = afericoes[idx];
                    final rowId = row['id']?.toString() ?? '$idx';
                    return Padding(
                      key: Key('anamnese_bp_row_$idx'),
                      padding: EdgeInsets.only(
                        bottom: idx == afericoes.length - 1 ? 0 : 8,
                      ),
                      child: Wrap(
                        spacing: 12,
                        runSpacing: 8,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          if (afericoes.length > 1)
                            SizedBox(
                              width: 28,
                              child: Text(
                                '#${idx + 1}',
                                style: const TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                  color: Color(0xFF006494),
                                ),
                              ),
                            ),
                          SizedBox(
                            width: 190,
                            child: _buildTextField(
                              ctrlKey: 'sistemico.pressao.afericao.$rowId.qual',
                              label: 'P.A. (mmHg) / Qual?',
                              initial: row['qual'],
                              editable: editable,
                              onChanged: (v) {
                                row['qual'] = v;
                                _syncPressaoLegacyFields(pressao);
                              },
                            ),
                          ),
                          SizedBox(
                            width: 130,
                            child: _buildTextField(
                              ctrlKey: 'sistemico.pressao.afericao.$rowId.pulso',
                              label: 'Pulso (bpm)',
                              initial: row['pulso'],
                              editable: editable,
                              onChanged: (v) {
                                row['pulso'] = v;
                                _syncPressaoLegacyFields(pressao);
                              },
                            ),
                          ),
                          SizedBox(
                            width: 145,
                            child: _buildTextField(
                              ctrlKey: 'sistemico.pressao.afericao.$rowId.data',
                              label: 'Data aferição',
                              initial: row['data'],
                              editable: editable,
                              onChanged: (v) {
                                row['data'] = v;
                                _syncPressaoLegacyFields(pressao);
                              },
                            ),
                          ),
                          SizedBox(
                            width: 110,
                            child: _buildTextField(
                              ctrlKey: 'sistemico.pressao.afericao.$rowId.hora',
                              label: 'Hora',
                              initial: row['hora'],
                              editable: editable,
                              onChanged: (v) {
                                row['hora'] = v;
                                _syncPressaoLegacyFields(pressao);
                              },
                            ),
                          ),
                          if (afericoes.length > 1)
                            IconButton(
                              key: Key('anamnese_bp_remove_$idx'),
                              tooltip: 'Remover aferição',
                              icon: const Icon(
                                Icons.delete_outline,
                                size: 20,
                                color: Colors.red,
                              ),
                              onPressed: editable
                                  ? () => _removePressaoAfericao(pressao, idx)
                                  : null,
                            ),
                        ],
                      ),
                    );
                  });
                }(),
                const SizedBox(height: 6),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton.icon(
                    key: const Key('anamnese_add_bp_row_button'),
                    onPressed: editable ? () => _addPressaoAfericao(pressao) : null,
                    icon: const Icon(Icons.add, size: 18),
                    label: const Text('Adicionar Aferição'),
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFF006494),
                    ),
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Diabetes (unificado)
          _buildFieldBlock(
            fieldId: 'sistemico.diabetes',
            title: 'Diabetes',
            child: (editable) => Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _buildSimNaoRow(
                  value: _asBool(diabetes['sim']),
                  editable: editable,
                  onChanged: (v) => setState(() => diabetes['sim'] = v),
                ),
                SizedBox(
                  width: 180,
                  child: _buildTextField(
                    ctrlKey: 'sistemico.diabetes.tipo',
                    label: 'Tipo (I / II / Gestacional)',
                    initial: diabetes['tipo'],
                    editable: editable,
                    onChanged: (v) => diabetes['tipo'] = v,
                  ),
                ),
                SizedBox(
                  width: 200,
                  child: _buildTextField(
                    ctrlKey: 'sistemico.diabetes.controlada',
                    label: 'Controlada?',
                    initial: diabetes['controlada'],
                    editable: editable,
                    onChanged: (v) => diabetes['controlada'] = v,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Gravidez, Contraceptivo e Amamentação (unificado)
          _buildFieldBlock(
            fieldId: 'sistemico.gravidez',
            title: 'Gravidez, Contraceptivo e Amamentação',
            child: (editable) => Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _buildInlineCheck(
                  label: 'Está grávida / crê que possa estar?',
                  value: _asBool(gravidez['sim']),
                  editable: editable,
                  onChanged: (v) => setState(() => gravidez['sim'] = v),
                ),
                SizedBox(
                  width: 120,
                  child: _buildTextField(
                    ctrlKey: 'sistemico.gravidez.mes',
                    label: 'Meses',
                    initial: gravidez['mes'],
                    editable: editable,
                    onChanged: (v) => gravidez['mes'] = v,
                  ),
                ),
                _buildInlineCheck(
                  label: 'Usa anticoncepcional?',
                  value: _asBool(gravidez['anticoncepcional']),
                  editable: editable,
                  onChanged: (v) => setState(() => gravidez['anticoncepcional'] = v),
                ),
                SizedBox(
                  width: 190,
                  child: _buildTextField(
                    ctrlKey: 'sistemico.gravidez.anticoncepcionalQual',
                    label: 'Qual contraceptivo?',
                    initial: gravidez['anticoncepcionalQual'],
                    editable: editable,
                    onChanged: (v) => gravidez['anticoncepcionalQual'] = v,
                  ),
                ),
                _buildInlineCheck(
                  label: 'Está amamentando?',
                  value: _asBool(gravidez['amamentando']),
                  editable: editable,
                  onChanged: (v) => setState(() => gravidez['amamentando'] = v),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Hepatite e HIV/AIDS
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.hepatite',
                  title: 'Hepatite (Teve ou já fez teste?)',
                  child: (editable) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        children: [
                          _buildInlineCheck(
                            label: 'Teve Hepatite',
                            value: _asBool(hepatite['sim']),
                            editable: editable,
                            onChanged: (v) => setState(() => hepatite['sim'] = v),
                          ),
                          _buildInlineCheck(
                            label: 'Já fez teste',
                            value: _asBool(hepatite['fezTeste']),
                            editable: editable,
                            onChanged: (v) => setState(() => hepatite['fezTeste'] = v),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      _buildTextField(
                        ctrlKey: 'sistemico.hepatite.resultado',
                        label: 'Resultado do teste',
                        initial: hepatite['resultado'],
                        editable: editable,
                        onChanged: (v) => hepatite['resultado'] = v,
                      ),
                    ],
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: _buildFieldBlock(
                  fieldId: 'sistemico.hiv',
                  title: 'HIV / AIDS (Diagnóstico ou já fez teste?)',
                  child: (editable) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        spacing: 8,
                        children: [
                          _buildInlineCheck(
                            label: 'HIV positivo',
                            value: _asBool(hiv['sim']),
                            editable: editable,
                            onChanged: (v) => setState(() => hiv['sim'] = v),
                          ),
                          _buildInlineCheck(
                            label: 'Já fez teste',
                            value: _asBool(hiv['fezTeste']),
                            editable: editable,
                            onChanged: (v) => setState(() => hiv['fezTeste'] = v),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      _buildTextField(
                        ctrlKey: 'sistemico.hiv.resultado',
                        label: 'Resultado do teste',
                        initial: hiv['resultado'],
                        editable: editable,
                        onChanged: (v) => hiv['resultado'] = v,
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Comorbidades e sintomas adicionais da Clínica II
          _buildFieldBlock(
            fieldId: 'clinica2Comorbidades',
            title: 'Outras Condições e Sintomas Associados (Clínica II)',
            child: (editable) => Wrap(
              spacing: 8,
              runSpacing: 6,
              children: AnamneseClinicSchema.clinica2ComorbidadesOptions.map((opt) {
                final checked = c2Comorb.contains(opt);
                return FilterChip(
                  label: Text(opt, style: const TextStyle(fontSize: 12)),
                  selected: checked,
                  onSelected: editable
                      ? (v) => setState(() {
                            final list = _asStringList(_data['clinica2Comorbidades']);
                            v ? list.add(opt) : list.remove(opt);
                            _data['clinica2Comorbidades'] = list;
                          })
                      : null,
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 12),

          // Cefaleia, Enxaqueca, TPM e Procedimentos Demorados (Clínica II)
          _buildFieldBlock(
            fieldId: 'cefaleiaEnxaqueca',
            title: 'Cefaleia, Enxaqueca, TPM e Sensibilidade a Procedimentos',
            child: (editable) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _buildInlineCheck(
                      label: 'Cefaleia',
                      value: _asBool(cefaleia['cefaleiaSim']),
                      editable: editable,
                      onChanged: (v) => setState(() => cefaleia['cefaleiaSim'] = v),
                    ),
                    SizedBox(
                      width: 170,
                      child: _buildTextField(
                        ctrlKey: 'cefaleia.frequencia',
                        label: 'Frequência',
                        initial: cefaleia['frequencia'],
                        editable: editable,
                        onChanged: (v) => cefaleia['frequencia'] = v,
                      ),
                    ),
                    SizedBox(
                      width: 200,
                      child: _buildTextField(
                        ctrlKey: 'cefaleia.sinais',
                        label: 'Sinais',
                        initial: cefaleia['sinais'],
                        editable: editable,
                        onChanged: (v) => cefaleia['sinais'] = v,
                      ),
                    ),
                    _buildInlineCheck(
                      label: 'Dor melhora quando dorme',
                      value: _asBool(cefaleia['melhoraDormindo']),
                      editable: editable,
                      onChanged: (v) => setState(() => cefaleia['melhoraDormindo'] = v),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    _buildInlineCheck(
                      label: 'Tratamento para enxaqueca?',
                      value: _asBool(cefaleia['tratamentoEnxaqueca']),
                      editable: editable,
                      onChanged: (v) => setState(() => cefaleia['tratamentoEnxaqueca'] = v),
                    ),
                    SizedBox(
                      width: 200,
                      child: _buildTextField(
                        ctrlKey: 'cefaleia.tratamentoQuais',
                        label: 'Quais tratamentos?',
                        initial: cefaleia['tratamentoQuais'],
                        editable: editable,
                        onChanged: (v) => cefaleia['tratamentoQuais'] = v,
                      ),
                    ),
                    SizedBox(
                      width: 200,
                      child: _buildTextField(
                        ctrlKey: 'cefaleia.tratamentoResultado',
                        label: 'Resultado',
                        initial: cefaleia['tratamentoResultado'],
                        editable: editable,
                        onChanged: (v) => cefaleia['tratamentoResultado'] = v,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 16,
                  runSpacing: 6,
                  children: [
                    _buildInlineCheck(
                      label: 'TPM influi?',
                      value: _asBool(cefaleia['tpmInflui']),
                      editable: editable,
                      onChanged: (v) => setState(() => cefaleia['tpmInflui'] = v),
                    ),
                    _buildInlineCheck(
                      label: 'Procedimentos odontológicos demorados pioram a sintomatologia?',
                      value: _asBool(cefaleia['procedimentosDemoradosPioram']),
                      editable: editable,
                      onChanged: (v) =>
                          setState(() => cefaleia['procedimentosDemoradosPioram'] = v),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Outras alterações / Observações relevantes
          _buildFieldBlock(
            fieldId: 'outrasInfo',
            child: (editable) => _buildTextField(
              ctrlKey: 'outrasInfo',
              label:
                  'Outras alterações sistêmicas / Observações relevantes / Algo mais a informar sobre sua saúde',
              initial: _data['outrasInfo'],
              editable: editable,
              maxLines: 2,
              onChanged: (v) => _data['outrasInfo'] = v,
            ),
          ),
        ]),
      ],
    );
  }

  // ── SEÇÃO 4: HÁBITOS DE VIDA, TABAGISMO, ÁLCOOL, DROGAS E ESTRESSE ─────────

  Widget _buildSection4LifestyleAndStress() {
    const fieldIds = [
      'tabagismo.fumante',
      'tabagismo.exFumante',
      'alcool',
      'drogas',
      'estresse',
    ];

    final tab = _asMap('tabagismo');
    final alcool = _asMap('alcool');
    final drogas = _asMap('drogas');
    final estresse = _asMap('estresse');
    final estresseList = _asStringList(estresse['sintomas']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader('4. TABAGISMO, ÁLCOOL, DROGAS E SINTOMAS DE ESTRESSE', fieldIds),
        _buildSectionCard([
          _buildFieldBlock(
            fieldId: 'tabagismo.fumante',
            title: 'Fumante (ou masca tabaco / outra variedade de fumo)?',
            child: (editable) => Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _buildSimNaoRow(
                  value: _asBool(tab['fumante']),
                  editable: editable,
                  onChanged: (v) => setState(() => tab['fumante'] = v),
                ),
                SizedBox(
                  width: 180,
                  child: _buildTextField(
                    ctrlKey: 'tabagismo.tempo',
                    label: 'Há quanto tempo?',
                    initial: tab['tempo'],
                    editable: editable,
                    onChanged: (v) => tab['tempo'] = v,
                  ),
                ),
                SizedBox(
                  width: 180,
                  child: _buildTextField(
                    ctrlKey: 'tabagismo.qtdDia',
                    label: 'Quantidade / dia',
                    initial: tab['qtdDia'],
                    editable: editable,
                    onChanged: (v) => tab['qtdDia'] = v,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          _buildFieldBlock(
            fieldId: 'tabagismo.exFumante',
            title: 'Ex-fumante?',
            child: (editable) => Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _buildSimNaoRow(
                  value: _asBool(tab['exFumante']),
                  editable: editable,
                  onChanged: (v) => setState(() => tab['exFumante'] = v),
                ),
                SizedBox(
                  width: 180,
                  child: _buildTextField(
                    ctrlKey: 'tabagismo.tempoParou',
                    label: 'Há quanto tempo parou?',
                    initial: tab['tempoParou'],
                    editable: editable,
                    onChanged: (v) => tab['tempoParou'] = v,
                  ),
                ),
                SizedBox(
                  width: 180,
                  child: _buildTextField(
                    ctrlKey: 'tabagismo.periodoFumou',
                    label: 'Período em que fumou',
                    initial: tab['periodoFumou'],
                    editable: editable,
                    onChanged: (v) => tab['periodoFumou'] = v,
                  ),
                ),
                SizedBox(
                  width: 180,
                  child: _buildTextField(
                    ctrlKey: 'tabagismo.qtdFumavaDia',
                    label: 'Cigarros que fumava/dia',
                    initial: tab['qtdFumavaDia'],
                    editable: editable,
                    onChanged: (v) => tab['qtdFumavaDia'] = v,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: _buildFieldBlock(
                  fieldId: 'alcool',
                  title: 'Consome bebidas alcoólicas?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'alcool.detalhes',
                    value: _asBool(alcool['sim']),
                    qual: alcool['detalhes'],
                    qualLabel: 'Quantidade e frequência:',
                    editable: editable,
                    onToggle: (v) => setState(() => alcool['sim'] = v),
                    onQualChanged: (v) => alcool['detalhes'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: _buildFieldBlock(
                  fieldId: 'drogas',
                  title: 'Faz uso de alguma droga?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'drogas.qual',
                    value: _asBool(drogas['sim']),
                    qual: drogas['qual'],
                    qualLabel: 'Se sim, qual?',
                    editable: editable,
                    onToggle: (v) => setState(() => drogas['sim'] = v),
                    onQualChanged: (v) => drogas['qual'] = v,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildFieldBlock(
            fieldId: 'estresse',
            title: 'Sintomas de Estresse',
            child: (editable) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: AnamneseClinicSchema.estresseSintomasOptions.map((opt) {
                    final checked = estresseList.contains(opt);
                    return FilterChip(
                      label: Text(opt, style: const TextStyle(fontSize: 12)),
                      selected: checked,
                      onSelected: editable
                          ? (v) => setState(() {
                                final list = _asStringList(estresse['sintomas']);
                                v ? list.add(opt) : list.remove(opt);
                                estresse['sintomas'] = list;
                              })
                          : null,
                    );
                  }).toList(),
                ),
                const SizedBox(height: 8),
                _buildTextField(
                  ctrlKey: 'estresse.desordemQual',
                  label: 'Desordem nervosa — Qual?',
                  initial: estresse['desordemQual'],
                  editable: editable,
                  onChanged: (v) => estresse['desordemQual'] = v,
                ),
              ],
            ),
          ),
        ]),
      ],
    );
  }

  // ── SEÇÃO 5: HISTÓRIA ODONTOLÓGICA, GENGIVAL, HÁBITOS E OCLUSÃO ────────────

  Widget _buildSection5DentalHistoryAndOcclusion() {
    const fieldIds = [
      'ultimaVisitaDentista',
      'frequenciaDentista',
      'sintomasBocaSecaArdor',
      'dentalPassada.tratamentoAnterior',
      'dentalGengival.doencaGengival',
      'dentalGengival.tratamentoGengival',
      'dentalGengival.sangraFacil',
      'dentalGengival.mobilidade',
      'dentalGengival.dentesDoem',
      'dentalGengival.halitose',
      'dentalGengival.alimentosPrendem',
      'habitosBucais',
      'aparelhoProtese',
      'fatoresRetentivosPlaca',
    ];

    final bocaSeca = _asMap('sintomasBocaSecaArdor');
    final dentalPassada = _asMap('dentalPassada');
    final tratAnt = _asSubMap(dentalPassada, 'tratamentoAnterior');
    final dg = _asMap('dentalGengival');
    final hb = _asMap('habitosBucais');
    final ap = _asMap('aparelhoProtese');
    final retentivos = _asStringList(_data['fatoresRetentivosPlaca']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader(
          '5. HISTÓRIA ODONTOLÓGICA, GENGIVAL E HÁBITOS BUCAIS',
          fieldIds,
        ),
        _buildSectionCard([
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              SizedBox(
                width: 280,
                child: _buildFieldBlock(
                  fieldId: 'ultimaVisitaDentista',
                  child: (editable) => _buildTextField(
                    ctrlKey: 'ultimaVisitaDentista',
                    label: 'Quando foi a última visita ao dentista?',
                    initial: _data['ultimaVisitaDentista'],
                    editable: editable,
                    onChanged: (v) => _data['ultimaVisitaDentista'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: _buildFieldBlock(
                  fieldId: 'frequenciaDentista',
                  title: 'Frequência ao dentista',
                  child: (editable) => Wrap(
                    spacing: 6,
                    runSpacing: 4,
                    children: AnamneseClinicSchema.frequenciaDentistaOptions.map((opt) {
                      return ChoiceChip(
                        label: Text(opt, style: const TextStyle(fontSize: 11.5)),
                        selected: _data['frequenciaDentista'] == opt,
                        onSelected: editable
                            ? (sel) => setState(
                                () => _data['frequenciaDentista'] = sel ? opt : '')
                            : null,
                      );
                    }).toList(),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 300),
                child: _buildFieldBlock(
                  fieldId: 'sintomasBocaSecaArdor',
                  title: 'Apresenta secura na boca, coceira, ardor ou dor?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(bocaSeca['sim']),
                    editable: editable,
                    onChanged: (v) => setState(() => bocaSeca['sim'] = v),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // História Dental — Tratamentos Anteriores (Clínica IV)
          _buildFieldBlock(
            fieldId: 'dentalPassada.tratamentoAnterior',
            title: 'História Dental (Tratamentos Anteriores)',
            child: (editable) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildSimQualField(
                  ctrlKey: 'dentalPassada.tratamentoAnterior.qual',
                  value: _asBool(tratAnt['sim']),
                  qual: tratAnt['qual'],
                  editable: editable,
                  onToggle: (v) => setState(() => tratAnt['sim'] = v),
                  onQualChanged: (v) => tratAnt['qual'] = v,
                ),
                const SizedBox(height: 6),
                _buildTextField(
                  ctrlKey: 'dentalPassada.tratamentoAnterior.tempo',
                  label: 'Há quanto tempo?',
                  initial: tratAnt['tempo'],
                  editable: editable,
                  onChanged: (v) => tratAnt['tempo'] = v,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // História Gengival e Dentária (Clínica II + Clínica III + Clínica V + Mobilidade Clínica IV)
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 330),
                child: _buildFieldBlock(
                  fieldId: 'dentalGengival.doencaGengival',
                  title: 'É portador de doença gengival?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'dg.doencaGengivalTempo',
                    value: _asBool(dg['doencaGengival']),
                    qual: dg['doencaGengivalTempo'],
                    qualLabel: 'Há quanto tempo?',
                    editable: editable,
                    onToggle: (v) => setState(() => dg['doencaGengival'] = v),
                    onQualChanged: (v) => dg['doencaGengivalTempo'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: _buildFieldBlock(
                  fieldId: 'dentalGengival.tratamentoGengival',
                  title: 'Já se submeteu a tratamento gengival?',
                  child: (editable) => Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _buildSimQualField(
                        ctrlKey: 'dg.tratamentoGengivalTipo',
                        value: _asBool(dg['tratamentoGengival']),
                        qual: dg['tratamentoGengivalTipo'],
                        qualLabel: 'Que tipo?',
                        editable: editable,
                        onToggle: (v) => setState(() => dg['tratamentoGengival'] = v),
                        onQualChanged: (v) => dg['tratamentoGengivalTipo'] = v,
                      ),
                      const SizedBox(height: 6),
                      _buildTextField(
                        ctrlKey: 'dg.tratamentoGengivalQuando',
                        label: 'Quando?',
                        initial: dg['tratamentoGengivalQuando'],
                        editable: editable,
                        onChanged: (v) => dg['tratamentoGengivalQuando'] = v,
                      ),
                    ],
                  ),
                ),
              ),
              SizedBox(
                width: 240,
                child: _buildFieldBlock(
                  fieldId: 'dentalGengival.sangraFacil',
                  title: 'Gengiva sangra com facilidade?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(dg['sangraFacil']),
                    editable: editable,
                    onChanged: (v) => setState(() => dg['sangraFacil'] = v),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 330),
                child: _buildFieldBlock(
                  fieldId: 'dentalGengival.mobilidade',
                  title: 'Mobilidade Dental (Ausente / Presente)',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'dg.mobilidadeDetalhes',
                    value: _asBool(dg['mobilidade']),
                    qual: dg['mobilidadeDetalhes'],
                    qualLabel: 'Presente — Dente/Grau:',
                    editable: editable,
                    onToggle: (v) => setState(() => dg['mobilidade'] = v),
                    onQualChanged: (v) => dg['mobilidadeDetalhes'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 330),
                child: _buildFieldBlock(
                  fieldId: 'dentalGengival.dentesDoem',
                  title: 'Seus dentes doem?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'dg.dentesDoemRegiao',
                    value: _asBool(dg['dentesDoem']),
                    qual: dg['dentesDoemRegiao'],
                    qualLabel: 'Região:',
                    editable: editable,
                    onToggle: (v) => setState(() => dg['dentesDoem'] = v),
                    onQualChanged: (v) => dg['dentesDoemRegiao'] = v,
                  ),
                ),
              ),
              SizedBox(
                width: 220,
                child: _buildFieldBlock(
                  fieldId: 'dentalGengival.halitose',
                  title: 'Halitose?',
                  child: (editable) => _buildSimNaoRow(
                    value: _asBool(dg['halitose']),
                    editable: editable,
                    onChanged: (v) => setState(() => dg['halitose'] = v),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 330),
                child: _buildFieldBlock(
                  fieldId: 'dentalGengival.alimentosPrendem',
                  title: 'Os alimentos se prendem entre os dentes?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'dg.alimentosPrendemRegiao',
                    value: _asBool(dg['alimentosPrendem']),
                    qual: dg['alimentosPrendemRegiao'],
                    qualLabel: 'Região:',
                    editable: editable,
                    onToggle: (v) => setState(() => dg['alimentosPrendem'] = v),
                    onQualChanged: (v) => dg['alimentosPrendemRegiao'] = v,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),

          // Hábitos Bucais e Parafuncionais (unificado Clínica II + Clínica III + Clínica V)
          _buildFieldBlock(
            fieldId: 'habitosBucais',
            title: 'Hábitos Bucais e Parafuncionais',
            child: (editable) => Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Wrap(
                  spacing: 10,
                  runSpacing: 6,
                  children: [
                    _buildInlineCheck(
                      label: 'Respirador bucal',
                      value: _asBool(hb['respiradorBucal']),
                      editable: editable,
                      onChanged: (v) => setState(() => hb['respiradorBucal'] = v),
                    ),
                    _buildInlineCheck(
                      label: 'Bruxismo / Apertar ou ranger os dentes',
                      value: _asBool(hb['bruxismo']),
                      editable: editable,
                      onChanged: (v) => setState(() => hb['bruxismo'] = v),
                    ),
                    _buildInlineCheck(
                      label: 'Aperta de Dia',
                      value: _asBool(hb['apertaDia']),
                      editable: editable,
                      onChanged: (v) => setState(() => hb['apertaDia'] = v),
                    ),
                    _buildInlineCheck(
                      label: 'Aperta à Noite',
                      value: _asBool(hb['apertaNoite']),
                      editable: editable,
                      onChanged: (v) => setState(() => hb['apertaNoite'] = v),
                    ),
                    _buildInlineCheck(
                      label: 'Roer unhas',
                      value: _asBool(hb['roerUnhas']),
                      editable: editable,
                      onChanged: (v) => setState(() => hb['roerUnhas'] = v),
                    ),
                    _buildInlineCheck(
                      label: 'Chupar dedo',
                      value: _asBool(hb['chuparDedo']),
                      editable: editable,
                      onChanged: (v) => setState(() => hb['chuparDedo'] = v),
                    ),
                    _buildInlineCheck(
                      label: 'Morder caneta / lápis / objetos',
                      value: _asBool(hb['morderObjetos']),
                      editable: editable,
                      onChanged: (v) => setState(() => hb['morderObjetos'] = v),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                _buildTextField(
                  ctrlKey: 'habitosBucais.outros',
                  label: 'Outros hábitos parafuncionais',
                  initial: hb['outros'],
                  editable: editable,
                  onChanged: (v) => hb['outros'] = v,
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Aparelho Ortodôntico e Prótese (Clínica II)
          _buildFieldBlock(
            fieldId: 'aparelhoProtese',
            title: 'Aparelho Ortodôntico e Uso de Prótese',
            child: (editable) => Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                _buildInlineCheck(
                  label: 'Usa aparelho ortodôntico',
                  value: _asBool(ap['aparelhoSim']),
                  editable: editable,
                  onChanged: (v) => setState(() => ap['aparelhoSim'] = v),
                ),
                _buildInlineCheck(
                  label: 'Já usou aparelho ortodôntico',
                  value: _asBool(ap['aparelhoJaUsou']),
                  editable: editable,
                  onChanged: (v) => setState(() => ap['aparelhoJaUsou'] = v),
                ),
                _buildInlineCheck(
                  label: 'Usa prótese?',
                  value: _asBool(ap['usaProtese']),
                  editable: editable,
                  onChanged: (v) => setState(() => ap['usaProtese'] = v),
                ),
                SizedBox(
                  width: 240,
                  child: _buildTextField(
                    ctrlKey: 'aparelhoProtese.proteseQual',
                    label: 'Qual prótese?',
                    initial: ap['proteseQual'],
                    editable: editable,
                    onChanged: (v) => ap['proteseQual'] = v,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),

          // Fatores Retentivos de Placa (Clínica III + Clínica V)
          _buildFieldBlock(
            fieldId: 'fatoresRetentivosPlaca',
            title: 'Fatores Retentivos de Placa',
            child: (editable) => Wrap(
              spacing: 8,
              runSpacing: 6,
              children: AnamneseClinicSchema.fatoresRetentivosOptions.map((opt) {
                final checked = retentivos.contains(opt);
                return FilterChip(
                  label: Text(opt, style: const TextStyle(fontSize: 12)),
                  selected: checked,
                  onSelected: editable
                      ? (v) => setState(() {
                            final list = _asStringList(_data['fatoresRetentivosPlaca']);
                            v ? list.add(opt) : list.remove(opt);
                            _data['fatoresRetentivosPlaca'] = list;
                          })
                      : null,
                );
              }).toList(),
            ),
          ),
        ]),
      ],
    );
  }

  // ── SEÇÃO 6: CONTROLE DE PLACA / BIOFILME E HIGIENE BUCAL ──────────────────

  Widget _buildSection6BiofilmAndHygiene() {
    const fieldIds = [
      'higiene.condicaoClinica4',
      'higiene.consideraAdequada',
      'higiene.escovacao',
      'higiene.fioDental',
      'higiene.bochechos',
      'higiene.outrosMeios',
    ];

    final h = _asMap('higiene');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader('6. CONTROLE DE PLACA / BIOFILME E HIGIENE BUCAL', fieldIds),
        _buildSectionCard([
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: _buildFieldBlock(
                  fieldId: 'higiene.condicaoClinica4',
                  title: 'Condições de Higiene Bucal e Periodontal',
                  child: (editable) => Wrap(
                    spacing: 8,
                    children: AnamneseClinicSchema.higieneCondicaoOptions.map((opt) {
                      return ChoiceChip(
                        label: Text(opt, style: const TextStyle(fontSize: 12)),
                        selected: h['condicaoClinica4'] == opt,
                        onSelected: editable
                            ? (sel) => setState(
                                () => h['condicaoClinica4'] = sel ? opt : '')
                            : null,
                      );
                    }).toList(),
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 320),
                child: _buildFieldBlock(
                  fieldId: 'higiene.consideraAdequada',
                  title: 'Considera sua higiene bucal adequada?',
                  child: (editable) => Wrap(
                    spacing: 8,
                    children: ['Sim', 'Não'].map((opt) {
                      return ChoiceChip(
                        label: Text(opt, style: const TextStyle(fontSize: 12)),
                        selected: h['consideraAdequada'] == opt,
                        onSelected: editable
                            ? (sel) => setState(
                                () => h['consideraAdequada'] = sel ? opt : '')
                            : null,
                      );
                    }).toList(),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildFieldBlock(
            fieldId: 'higiene.escovacao',
            title: 'Escovação',
            child: (editable) => Wrap(
              spacing: 12,
              runSpacing: 10,
              children: [
                SizedBox(
                  width: 240,
                  child: _buildTextField(
                    ctrlKey: 'higiene.escovacoesDia',
                    label: 'Quantas vezes escova por dia?',
                    initial: h['escovacoesDia'],
                    editable: editable,
                    onChanged: (v) => h['escovacoesDia'] = v,
                  ),
                ),
                SizedBox(
                  width: 260,
                  child: _buildTextField(
                    ctrlKey: 'higiene.tipoCerda',
                    label: 'Tipo de cerda da escova',
                    initial: h['tipoCerda'],
                    editable: editable,
                    onChanged: (v) => h['tipoCerda'] = v,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'higiene.fioDental',
                  title: 'Faz uso de fio / fita dental?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'higiene.fioFrequencia',
                    value: _asBool(h['usaFio']),
                    qual: h['fioFrequencia'],
                    qualLabel: 'Frequência:',
                    editable: editable,
                    onToggle: (v) => setState(() => h['usaFio'] = v),
                    onQualChanged: (v) => h['fioFrequencia'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'higiene.bochechos',
                  title: 'Faz uso de bochechos?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'higiene.bochechoSubstancia',
                    value: _asBool(h['usaBochecho']),
                    qual: h['bochechoSubstancia'],
                    qualLabel: 'Qual substância?',
                    editable: editable,
                    onToggle: (v) => setState(() => h['usaBochecho'] = v),
                    onQualChanged: (v) => h['bochechoSubstancia'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 310),
                child: _buildFieldBlock(
                  fieldId: 'higiene.outrosMeios',
                  title: 'Outros meios auxiliares de higiene bucal?',
                  child: (editable) => _buildSimQualField(
                    ctrlKey: 'higiene.outrosMeiosQual',
                    value: _asBool(h['outrosMeios']),
                    qual: h['outrosMeiosQual'],
                    qualLabel: 'Qual?',
                    editable: editable,
                    onToggle: (v) => setState(() => h['outrosMeios'] = v),
                    onQualChanged: (v) => h['outrosMeiosQual'] = v,
                  ),
                ),
              ),
            ],
          ),
        ]),
      ],
    );
  }

  // ── SEÇÃO 7: AVALIAÇÃO DA DOR (CLÍNICA II) ─────────────────────────────────

  Widget _buildSection7PainSemiology() {
    const fieldIds = [
      'dor.presenca',
      'dor.intensidadeEscala',
      'dor.tiposClinica2',
      'dor.localizacao',
      'dor.frequencia',
      'dor.modificadores',
      'dor.duracao',
    ];

    final dorTipos = _asStringList(_data['dorTipos']);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSectionHeader('7. AVALIAÇÃO DA DOR ATUAL', fieldIds),
        _buildSectionCard([
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              SizedBox(
                width: 240,
                child: _buildFieldBlock(
                  fieldId: 'dor.presenca',
                  title: 'Sente dor?',
                  child: (editable) => Wrap(
                    spacing: 8,
                    children: ['Presente', 'Ausente'].map((opt) {
                      return ChoiceChip(
                        label: Text(opt, style: const TextStyle(fontSize: 12)),
                        selected: _data['dor'] == opt,
                        onSelected: editable
                            ? (sel) => setState(() => _data['dor'] = sel ? opt : '')
                            : null,
                      );
                    }).toList(),
                  ),
                ),
              ),
              SizedBox(
                width: 220,
                child: _buildFieldBlock(
                  fieldId: 'dor.intensidadeEscala',
                  child: (editable) => _buildTextField(
                    ctrlKey: 'dorIntensidadeEscala',
                    label: 'Intensidade da dor (1 a 10)',
                    initial: _data['dorIntensidadeEscala'],
                    editable: editable,
                    onChanged: (v) => _data['dorIntensidadeEscala'] = v,
                  ),
                ),
              ),
              SizedBox(
                width: 240,
                child: _buildFieldBlock(
                  fieldId: 'dor.duracao',
                  child: (editable) => _buildTextField(
                    ctrlKey: 'duracaoDorDetalhe',
                    label: 'Duração da dor',
                    initial: _data['duracaoDorDetalhe'],
                    editable: editable,
                    onChanged: (v) => _data['duracaoDorDetalhe'] = v,
                  ),
                ),
              ),
              SizedBox(
                width: 240,
                child: _buildFieldBlock(
                  fieldId: 'dor.frequencia',
                  child: (editable) => _buildTextField(
                    ctrlKey: 'frequenciaDorDetalhe',
                    label: 'Frequência da dor',
                    initial: _data['frequenciaDorDetalhe'],
                    editable: editable,
                    onChanged: (v) => _data['frequenciaDorDetalhe'] = v,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildFieldBlock(
            fieldId: 'dor.tiposClinica2',
            title: 'Tipo de dor',
            child: (editable) => Wrap(
              spacing: 8,
              runSpacing: 6,
              children: AnamneseClinicSchema.dorTiposClinica2Options.map((opt) {
                final checked = dorTipos.contains(opt);
                return FilterChip(
                  label: Text(opt, style: const TextStyle(fontSize: 12)),
                  selected: checked,
                  onSelected: editable
                      ? (v) => setState(() {
                            final list = _asStringList(_data['dorTipos']);
                            v ? list.add(opt) : list.remove(opt);
                            _data['dorTipos'] = list;
                          })
                      : null,
                );
              }).toList(),
            ),
          ),
          const SizedBox(height: 12),
          Wrap(
            spacing: 12,
            runSpacing: 12,
            children: [
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 340),
                child: _buildFieldBlock(
                  fieldId: 'dor.localizacao',
                  child: (editable) => _buildTextField(
                    ctrlKey: 'localizacaoDorDetalhe',
                    label: 'Localização da dor',
                    initial: _data['localizacaoDorDetalhe'],
                    editable: editable,
                    onChanged: (v) => _data['localizacaoDorDetalhe'] = v,
                  ),
                ),
              ),
              ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 360),
                child: _buildFieldBlock(
                  fieldId: 'dor.modificadores',
                  child: (editable) => _buildTextField(
                    ctrlKey: 'dorModificadores',
                    label: 'Modificadores (fatores que melhoram ou pioram a dor)',
                    initial: _data['dorModificadores'],
                    editable: editable,
                    onChanged: (v) => _data['dorModificadores'] = v,
                  ),
                ),
              ),
            ],
          ),
        ]),
      ],
    );
  }

  // ── WIDGETS AUXILIARES DE BLOCO COM CONTROLE DE EDIÇÃO POR CLÍNICA ─────────

  Widget _buildFieldBlock({
    required String fieldId,
    String? title,
    required Widget Function(bool editable) child,
  }) {
    final cs = Theme.of(context).colorScheme;
    final editable = AnamneseClinicSchema.isEditable(_selectedFilter, fieldId);
    final isFiltered = _selectedFilter != AnamneseClinicFilter.todas;
    final clinicsTag = AnamneseClinicSchema.clinicsTagLabel(fieldId);

    return Container(
      key: Key('anamnese_field_$fieldId'),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: editable ? cs.surface : cs.surfaceContainer,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(
          color: (isFiltered && editable)
              ? cs.primary
              : cs.outlineVariant,
          width: (isFiltered && editable) ? 1.4 : 1.0,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (title != null || isFiltered)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (title != null)
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          fontSize: 12.5,
                          fontWeight: FontWeight.bold,
                          color: editable
                              ? cs.onSurface
                              : cs.onSurfaceVariant,
                        ),
                      ),
                    )
                  else
                    const Spacer(),
                  if (isFiltered)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                      decoration: BoxDecoration(
                        color: editable
                            ? cs.primary.withValues(alpha: 0.14)
                            : cs.surfaceContainerHigh,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            editable ? Icons.edit_outlined : Icons.lock_outline,
                            size: 11,
                            color: editable ? cs.primary : cs.onSurfaceVariant,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            editable ? _selectedFilter.shortLabel : 'Somente leitura',
                            style: TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.w600,
                              color: editable ? cs.primary : cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          Opacity(
            opacity: editable ? 1.0 : 0.72,
            child: IgnorePointer(
              ignoring: !editable,
              child: FocusScope(
                canRequestFocus: editable,
                child: child(editable),
              ),
            ),
          ),
          if (clinicsTag.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              clinicsTag,
              style: TextStyle(
                fontSize: 10,
                color: cs.onSurfaceVariant.withValues(alpha: editable ? 0.85 : 0.65),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title, List<String> sectionFieldIds) {
    final cs = Theme.of(context).colorScheme;
    final isFiltered = _selectedFilter != AnamneseClinicFilter.todas;
    final editableInSection = AnamneseClinicSchema.editableCountInSection(
      _selectedFilter,
      sectionFieldIds,
    );

    return Padding(
      padding: const EdgeInsets.only(top: 22, bottom: 8),
      child: Row(
        children: [
          Expanded(
            child: Text(
              title,
              style: TextStyle(
                fontWeight: FontWeight.bold,
                fontSize: 13.5,
                color: cs.primary,
                letterSpacing: 0.4,
              ),
            ),
          ),
          if (isFiltered)
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
              decoration: BoxDecoration(
                color: editableInSection > 0
                    ? cs.primary.withValues(alpha: 0.14)
                    : cs.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                '$editableInSection/${sectionFieldIds.length} editáveis',
                style: TextStyle(
                  fontSize: 10.5,
                  fontWeight: FontWeight.bold,
                  color: editableInSection > 0 ? cs.primary : cs.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSectionCard(List<Widget> children) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: children,
      ),
    );
  }

  Widget _buildTextField({
    required String ctrlKey,
    required String label,
    dynamic initial,
    required bool editable,
    required Function(String) onChanged,
    int maxLines = 1,
  }) {
    final cs = Theme.of(context).colorScheme;
    final controller = _ctrl(ctrlKey, initial);
    return TextFormField(
      controller: controller,
      enabled: editable,
      readOnly: !editable,
      maxLines: maxLines,
      onChanged: onChanged,
      style: const TextStyle(fontSize: 13),
      decoration: InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(fontSize: 12.5),
        border: const OutlineInputBorder(),
        isDense: true,
        filled: true,
        fillColor: editable ? cs.surfaceContainerHigh : cs.surfaceContainer,
      ),
    );
  }

  Widget _buildSimNaoRow({
    required bool value,
    required bool editable,
    required ValueChanged<bool> onChanged,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Checkbox(
          visualDensity: VisualDensity.compact,
          value: value,
          onChanged: editable ? (v) => onChanged(v ?? false) : null,
        ),
        const Text('Sim', style: TextStyle(fontSize: 12)),
        const SizedBox(width: 8),
        Checkbox(
          visualDensity: VisualDensity.compact,
          value: !value,
          onChanged: editable ? (v) => onChanged(!(v ?? true)) : null,
        ),
        const Text('Não', style: TextStyle(fontSize: 12)),
      ],
    );
  }

  Widget _buildInlineCheck({
    required String label,
    required bool value,
    required bool editable,
    required ValueChanged<bool> onChanged,
  }) {
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Checkbox(
          visualDensity: VisualDensity.compact,
          value: value,
          onChanged: editable ? (v) => onChanged(v ?? false) : null,
        ),
        Flexible(child: Text(label, style: const TextStyle(fontSize: 12))),
      ],
    );
  }

  Widget _buildSimQualField({
    required String ctrlKey,
    required bool value,
    required dynamic qual,
    required bool editable,
    required ValueChanged<bool> onToggle,
    required ValueChanged<String> onQualChanged,
    String qualLabel = 'Qual?',
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildSimNaoRow(value: value, editable: editable, onChanged: onToggle),
        const SizedBox(height: 6),
        _buildTextField(
          ctrlKey: ctrlKey,
          label: qualLabel,
          initial: qual,
          editable: editable,
          onChanged: (v) {
            onQualChanged(v);
            if (v.trim().isNotEmpty && !value) onToggle(true);
          },
        ),
      ],
    );
  }

  Widget _buildSaveButton() {
    return SizedBox(
      width: double.infinity,
      height: 52,
      child: FilledButton.icon(
        onPressed: _isSaving
            ? null
            : () async {
                setState(() => _isSaving = true);
                try {
                  await ref
                      .read(
                        endodontiaViewModelProvider('anamnese_${widget.patientId}')
                            .notifier,
                      )
                      .save(_data);
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text('Anamnese salva com sucesso!'),
                        backgroundColor: Colors.green,
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(
                        content: Text('Erro ao salvar anamnese: $e'),
                        backgroundColor: Colors.red,
                        behavior: SnackBarBehavior.floating,
                      ),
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
        label: Text(
          _isSaving ? 'SALVANDO...' : 'SALVAR FICHA DE ANAMNESE',
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 15),
        ),
        style: FilledButton.styleFrom(backgroundColor: const Color(0xFF006494)),
      ),
    );
  }
}
