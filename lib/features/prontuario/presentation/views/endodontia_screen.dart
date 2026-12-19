import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import '../viewmodels/endodontia_viewmodel.dart';
import '../widgets/sheet_history_dialog.dart';

// ==========================================
// 1. MODELS (MODELAGEM DOS DADOS)
// ==========================================

class CanalEntry {
  String canal = "";
  String pontoRef = "";
  String cad = "";
  String cpt = "";
  String x = "";
  String crd = "";
  String crt = "";
  String iai = "";
  String iaf = "";

  CanalEntry();

  factory CanalEntry.fromMap(Map<String, dynamic> map) {
    final entry = CanalEntry();
    entry.canal = map['canal']?.toString() ?? "";
    entry.pontoRef = map['pontoRef']?.toString() ?? "";
    entry.cad = map['cad']?.toString() ?? "";
    entry.cpt = map['cpt']?.toString() ?? "";
    entry.x = map['x']?.toString() ?? "";
    entry.crd = map['crd']?.toString() ?? "";
    entry.crt = map['crt']?.toString() ?? "";
    entry.iai = map['iai']?.toString() ?? "";
    entry.iaf = map['iaf']?.toString() ?? "";
    return entry;
  }

  Map<String, dynamic> toMap() => {
    'canal': canal, 'pontoRef': pontoRef, 'cad': cad, 'cpt': cpt,
    'x': x, 'crd': crd, 'crt': crt, 'iai': iai, 'iaf': iaf,
  };
}

class TratamentoExecutado {
  DateTime data = DateTime.now();
  String intervencao = "";
  String aluno = "";
  String visto = "";

  TratamentoExecutado();

  factory TratamentoExecutado.fromMap(Map<String, dynamic> map) {
    final entry = TratamentoExecutado();
    entry.data = DateTime.tryParse(map['data']?.toString() ?? "") ?? DateTime.now();
    entry.intervencao = map['intervencao']?.toString() ?? "";
    entry.aluno = map['aluno']?.toString() ?? "";
    entry.visto = map['visto']?.toString() ?? "";
    return entry;
  }

  Map<String, dynamic> toMap() => {
    'data': data.toIso8601String(),
    'intervencao': intervencao,
    'aluno': aluno,
    'visto': visto,
  };
}

class FichaEndodontiaModel {
  // Vitalidade
  String denteSuspeitoNum = "";
  String denteControleNum = "";
  String declinio = ""; 
  bool suspeitoPositivo = false;
  int suspeitoIntensidade = 0;
  bool controlePositivo = false;
  int controleIntensidade = 0;
  bool percussaoVPositiva = false;
  int percussaoVIntensidade = 0;
  bool percussaoHPositiva = false;
  int percussaoHIntensidade = 0;
  bool palpacaoPositiva = false;
  int palpacaoIntensidade = 0;
  String respTermico = ""; 
  String respPercussao = ""; 
  String respPalpacao = ""; 
  String outrosTestes = "";

  // Radiográfico
  bool camaraNormal = false;
  bool camaraCalcificada = false;
  bool camaraNodulos = false;
  bool camaraDeformacaoAssoalho = false;
  bool camaraPerfuracaoAssoalho = false;
  bool canalAmplo = false;
  bool canalAtresiado = false;
  bool canalJaManipulado = false;
  bool canalObturado = false;
  bool canalCalcificado = false;
  bool canalReabsorcaoInt = false;
  bool canalReabsorcaoExt = false;
  bool canalInstFraturado = false;
  bool canalFraturaRadicular = false;
  bool canalDegrau = false;
  bool canalDilaceracaoApical = false;
  bool canalRizogeneseIncom = false;
  bool pericementoNormal = false;
  bool pericementoAumentado = false;
  bool pericementoHipercementose = false;
  bool periapiceRarefacaoDifusa = false;
  bool periapiceRarefCircunsc = false;
  bool periapiceOsteiteCondens = false;

  // Diagnóstico
  List<String> patologiaPulpar = [];
  List<String> patologiaPeriapical = [];
  List<String> tratamentoIndicado = [];

  // Tabelas
  List<CanalEntry> canais = [CanalEntry()];
  List<TratamentoExecutado> historico = [TratamentoExecutado()];

  Map<String, dynamic> toMap() => {
    'vitalidade': {
      'denteSuspeito': denteSuspeitoNum,
      'denteControle': denteControleNum,
      'declinio': declinio,
      'suspeitoPositivo': suspeitoPositivo,
      'suspeitoIntensidade': suspeitoIntensidade,
      'controlePositivo': controlePositivo,
      'controleIntensidade': controleIntensidade,
      'percussaoVPositiva': percussaoVPositiva,
      'percussaoVIntensidade': percussaoVIntensidade,
      'percussaoHPositiva': percussaoHPositiva,
      'percussaoHIntensidade': percussaoHIntensidade,
      'palpacaoPositiva': palpacaoPositiva,
      'palpacaoIntensidade': palpacaoIntensidade,
      'respTermico': respTermico,
      'respPercussao': respPercussao,
      'respPalpacao': respPalpacao,
      'outrosTestes': outrosTestes,
    },
    'radiografico': {
      'camara': {
        'Normal': camaraNormal,
        'Calcificada': camaraCalcificada,
        'Nódulos': camaraNodulos,
        'Deformação do Assoalho': camaraDeformacaoAssoalho,
        'Perfuração do Assoalho': camaraPerfuracaoAssoalho,
      },
      'canal': {
        'Amplo(s)': canalAmplo,
        'Atresiado(s)': canalAtresiado,
        'Já manipulado(s)': canalJaManipulado,
        'Obturado(s)': canalObturado,
        'Calcificado(s)': canalCalcificado,
        'Reabsorção Interna': canalReabsorcaoInt,
        'Reabsorção Externa': canalReabsorcaoExt,
        'Instrumento Fraturado': canalInstFraturado,
        'Fratura Radicular': canalFraturaRadicular,
        'Degrau': canalDegrau,
        'Dilaceração Apical': canalDilaceracaoApical,
        'Rizogênese Incompleta': canalRizogeneseIncom,
      },
      'pericemento': {
        'Normal': pericementoNormal,
        'Aumentado': pericementoAumentado,
        'Hipercementose': pericementoHipercementose,
      },
      'periapice': {
        'Rarefação Difusa': periapiceRarefacaoDifusa,
        'Rarefação Circunscrita': periapiceRarefCircunsc,
        'Osteíte Condensante': periapiceOsteiteCondens,
      }
    },
    'diagnostico': {
      'pulpar': patologiaPulpar,
      'periapical': patologiaPeriapical,
      'indicado': tratamentoIndicado,
    },
    'canais': canais.map((e) => e.toMap()).toList(),
    'historico': historico.map((e) => e.toMap()).toList(),
  };

  void fromMap(Map<String, dynamic> map) {
    Map<String, dynamic> asMap(dynamic v) =>
        v is Map ? Map<String, dynamic>.from(v) : const <String, dynamic>{};
    String asStr(dynamic v) => v?.toString() ?? "";
    bool asBool(dynamic v) => v == true || (v is String && v.toLowerCase() == 'true');
    int asInt(dynamic v) => v is int ? v : (v is num ? v.toInt() : int.tryParse(v?.toString() ?? '') ?? 0);
    List<String> asStrList(dynamic v) =>
        v is List ? v.map((e) => e.toString()).toList() : <String>[];

    final vit = asMap(map['vitalidade']);
    denteSuspeitoNum = asStr(vit['denteSuspeito']);
    denteControleNum = asStr(vit['denteControle']);
    declinio = asStr(vit['declinio']);
    suspeitoPositivo = asBool(vit['suspeitoPositivo']);
    suspeitoIntensidade = asInt(vit['suspeitoIntensidade']);
    controlePositivo = asBool(vit['controlePositivo']);
    controleIntensidade = asInt(vit['controleIntensidade']);
    percussaoVPositiva = asBool(vit['percussaoVPositiva']);
    percussaoVIntensidade = asInt(vit['percussaoVIntensidade']);
    percussaoHPositiva = asBool(vit['percussaoHPositiva']);
    percussaoHIntensidade = asInt(vit['percussaoHIntensidade']);
    palpacaoPositiva = asBool(vit['palpacaoPositiva']);
    palpacaoIntensidade = asInt(vit['palpacaoIntensidade']);
    respTermico = asStr(vit['respTermico']);
    respPercussao = asStr(vit['respPercussao']);
    final rawPalp = asStr(vit['respPalpacao']);
    respPalpacao = switch (rawPalp) {
      'Norm.' => 'Normal',
      'Exacerb.' => 'Exacerbado',
      _ => rawPalp,
    };
    outrosTestes = asStr(vit['outrosTestes']);

    final rad = asMap(map['radiografico']);
    final cam = asMap(rad['camara']);
    camaraNormal = asBool(cam['Normal']);
    camaraCalcificada = asBool(cam['Calcificada']);
    camaraNodulos = asBool(cam['Nódulos']);
    camaraDeformacaoAssoalho = asBool(cam['Deformação do Assoalho'] ?? cam['Deformação Assoalho']);
    camaraPerfuracaoAssoalho = asBool(cam['Perfuração do Assoalho'] ?? cam['Perfuração Assoalho']);

    final can = asMap(rad['canal']);
    canalAmplo = asBool(can['Amplo(s)']);
    canalAtresiado = asBool(can['Atresiado(s)']);
    canalJaManipulado = asBool(can['Já manipulado(s)']);
    canalObturado = asBool(can['Obturado(s)']);
    canalCalcificado = asBool(can['Calcificado(s)']);
    canalReabsorcaoInt = asBool(can['Reabsorção Interna'] ?? can['Reabsorção Int.']);
    canalReabsorcaoExt = asBool(can['Reabsorção Externa'] ?? can['Reabsorção Ext.']);
    canalInstFraturado = asBool(can['Instrumento Fraturado'] ?? can['Inst. Fraturado']);
    canalFraturaRadicular = asBool(can['Fratura Radicular'] ?? can['Fratura radicular']);
    canalDegrau = asBool(can['Degrau']);
    canalDilaceracaoApical = asBool(can['Dilaceração Apical']);
    canalRizogeneseIncom = asBool(can['Rizogênese Incompleta'] ?? can['Rizogênese Incom.']);

    final peri = asMap(rad['pericemento']);
    pericementoNormal = asBool(peri['Normal']);
    pericementoAumentado = asBool(peri['Aumentado']);
    pericementoHipercementose = asBool(peri['Hipercementose']);

    final apice = asMap(rad['periapice']);
    periapiceRarefacaoDifusa = asBool(apice['Rarefação Difusa']);
    periapiceRarefCircunsc = asBool(apice['Rarefação Circunscrita'] ?? apice['Raref. Circunsc.']);
    periapiceOsteiteCondens = asBool(apice['Osteíte Condensante'] ?? apice['Osteíte Condens.']);

    final diag = asMap(map['diagnostico']);
    patologiaPulpar = asStrList(diag['pulpar']);
    patologiaPeriapical = asStrList(diag['periapical'])
        .map((e) => e == 'PAA de Origem Traumática'
            ? 'Periodontite Apical Aguda de Origem Traumática'
            : e)
        .toList();
    tratamentoIndicado = asStrList(diag['indicado']);

    if (map['canais'] is List) {
      canais = (map['canais'] as List)
          .whereType<Map>()
          .map((e) => CanalEntry.fromMap(Map<String, dynamic>.from(e)))
          .toList();
    }
    if (map['historico'] is List) {
      historico = (map['historico'] as List)
          .whereType<Map>()
          .map((e) => TratamentoExecutado.fromMap(Map<String, dynamic>.from(e)))
          .toList();
    }
  }
}

class EndodontiaScreen extends ConsumerStatefulWidget {
  final String patientId;
  final String patientName;

  const EndodontiaScreen({super.key, required this.patientId, required this.patientName});

  @override
  ConsumerState<EndodontiaScreen> createState() => _EndodontiaScreenState();
}

class _EndodontiaScreenState extends ConsumerState<EndodontiaScreen> {
  final _formKey = GlobalKey<FormState>();
  final FichaEndodontiaModel _model = FichaEndodontiaModel();
  bool _initialized = false;
  bool _isSaving = false;
  int _dataVersion = 0;

  @override
  Widget build(BuildContext context) {
    final endoAsync = ref.watch(endodontiaViewModelProvider(widget.patientId));

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text("Ficha de Endodontia"),
            Text(
              widget.patientName,
              style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurfaceVariant),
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
              sheetType: 'endodontia',
              sheetTitle: 'Endodontia',
            ),
          ),
          if (endoAsync.isLoading)
            const Center(child: Padding(padding: EdgeInsets.all(16), child: SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2)))),
        ],
      ),
      body: endoAsync.when(
        data: (data) {
          if (!_initialized) {
            if (data != null) {
              _model.fromMap(data);
              _dataVersion++;
            }
            _initialized = true;
          }
          return _buildForm();
        },
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => Center(child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.error_outline, size: 48, color: Colors.red),
            const SizedBox(height: 16),
            Text("Erro: $err"),
            ElevatedButton(onPressed: () => ref.refresh(endodontiaViewModelProvider(widget.patientId)), child: const Text("Tentar Novamente")),
          ],
        )),
      ),
    );
  }

  Widget _buildForm() {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Form(
        key: _formKey,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSectionHeader("TESTES DE VITALIDADE PULPAR E CONDIÇÃO APICAL"),
            _buildVitalidadeCard(),
            _buildSectionHeader("EXAME RADIOGRÁFICO"),
            _buildRadiograficoCard(),
            _buildSectionHeader("DIAGNÓSTICO PROVÁVEL"),
            _buildDiagnosticoCard(),
            _buildSectionHeader("TRATAMENTO INDICADO / PROGNÓSTICO"),
            _buildIndicadoCard(),
            _buildSectionHeader("TRATAMENTO ENDODÔNTICO (CANAIS)"),
            _buildCanalTable(),
            _buildSectionHeader("TRATAMENTOS EXECUTADOS"),
            _buildHistoryTable(),
            const SizedBox(height: 48),
            _buildSaveButton(),
            const SizedBox(height: 48),
          ],
        ),
      ),
    );
  }

  Widget _buildVitalidadeCard() {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(side: BorderSide(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("Teste Térmico ao Frio", style: TextStyle(fontWeight: FontWeight.bold, color: cs.primary)),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(child: TextFormField(key: ValueKey('suspeito_$_dataVersion'), initialValue: _model.denteSuspeitoNum, decoration: const InputDecoration(labelText: "Dente Suspeito", border: OutlineInputBorder()), onChanged: (v) => _model.denteSuspeitoNum = v)),
                const SizedBox(width: 16),
                Expanded(child: TextFormField(key: ValueKey('controle_$_dataVersion'), initialValue: _model.denteControleNum, decoration: const InputDecoration(labelText: "Dente Controle", border: OutlineInputBorder()), onChanged: (v) => _model.denteControleNum = v)),
              ],
            ),
            const SizedBox(height: 12),
            RadioGroup<String>(
              groupValue: _model.declinio,
              onChanged: (v) {
                if (v != null) setState(() => _model.declinio = v);
              },
              child: const Row(
                children: [
                  Text("Declínio: ", style: TextStyle(fontWeight: FontWeight.w500)),
                  Radio<String>(value: "Rápido"),
                  Text("Rápido"),
                  SizedBox(width: 16),
                  Radio<String>(value: "Lento"),
                  Text("Lento"),
                ],
              ),
            ),
            _buildVitalityRow(label: "Dente Suspeito:", isPositive: _model.suspeitoPositivo, intensity: _model.suspeitoIntensidade, onChangedBool: (v) => setState(() => _model.suspeitoPositivo = v!), onChangedValue: (v) => _model.suspeitoIntensidade = int.tryParse(v) ?? 0),
            _buildVitalityRow(label: "Dente Controle:", isPositive: _model.controlePositivo, intensity: _model.controleIntensidade, onChangedBool: (v) => setState(() => _model.controlePositivo = v!), onChangedValue: (v) => _model.controleIntensidade = int.tryParse(v) ?? 0),
            const Divider(height: 32),
            Text("Percussão", style: TextStyle(fontWeight: FontWeight.bold, color: cs.primary)),
            _buildVitalityRow(label: "Vertical:", isPositive: _model.percussaoVPositiva, intensity: _model.percussaoVIntensidade, onChangedBool: (v) => setState(() => _model.percussaoVPositiva = v!), onChangedValue: (v) => _model.percussaoVIntensidade = int.tryParse(v) ?? 0),
            _buildVitalityRow(label: "Horizontal:", isPositive: _model.percussaoHPositiva, intensity: _model.percussaoHIntensidade, onChangedBool: (v) => setState(() => _model.percussaoHPositiva = v!), onChangedValue: (v) => _model.percussaoHIntensidade = int.tryParse(v) ?? 0),
            const Divider(height: 32),
            _buildVitalityRow(label: "Palpação Ápico-Cervical:", isPositive: _model.palpacaoPositiva, intensity: _model.palpacaoIntensidade, onChangedBool: (v) => setState(() => _model.palpacaoPositiva = v!), onChangedValue: (v) => _model.palpacaoIntensidade = int.tryParse(v) ?? 0),
            const Divider(height: 32),
            Text("Respostas em relação ao Dente Controle:", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13, color: cs.primary)),
            _buildComparisonRow("Teste Térmico:", ["Normal", "Exacerbado", "Aliviado"], _model.respTermico, (v) => setState(() => _model.respTermico = v)),
            _buildComparisonRow("Percussão:", ["Normal", "Exacerbado"], _model.respPercussao, (v) => setState(() => _model.respPercussao = v)),
            _buildComparisonRow("Palpação:", ["Normal", "Exacerbado"], _model.respPalpacao, (v) => setState(() => _model.respPalpacao = v)),
            const SizedBox(height: 12),
            TextFormField(key: ValueKey('outros_$_dataVersion'), initialValue: _model.outrosTestes, decoration: const InputDecoration(labelText: "Outros Testes (cavidade, anestesia, térmico quente)", border: OutlineInputBorder()), onChanged: (v) => _model.outrosTestes = v),
          ],
        ),
      ),
    );
  }

  Widget _buildRadiograficoCard() {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(side: BorderSide(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text("CÂMARA PULPAR", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: cs.primary)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              runSpacing: 2,
              children: [
                _buildCheckboxInline("Normal", _model.camaraNormal, (v) => setState(() => _model.camaraNormal = v!)),
                _buildCheckboxInline("Calcificada", _model.camaraCalcificada, (v) => setState(() => _model.camaraCalcificada = v!)),
                _buildCheckboxInline("Nódulos", _model.camaraNodulos, (v) => setState(() => _model.camaraNodulos = v!)),
                _buildCheckboxInline("Deformação do Assoalho", _model.camaraDeformacaoAssoalho, (v) => setState(() => _model.camaraDeformacaoAssoalho = v!)),
                _buildCheckboxInline("Perfuração do Assoalho", _model.camaraPerfuracaoAssoalho, (v) => setState(() => _model.camaraPerfuracaoAssoalho = v!)),
              ],
            ),
            const Divider(height: 28),
            Text("CANAL RADICULAR", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: cs.primary)),
            const SizedBox(height: 6),
            Wrap(
              spacing: 12,
              runSpacing: 2,
              children: [
                _buildCheckboxInline("Amplo(s)", _model.canalAmplo, (v) => setState(() => _model.canalAmplo = v!)),
                _buildCheckboxInline("Atresiado(s)", _model.canalAtresiado, (v) => setState(() => _model.canalAtresiado = v!)),
                _buildCheckboxInline("Já manipulado(s)", _model.canalJaManipulado, (v) => setState(() => _model.canalJaManipulado = v!)),
                _buildCheckboxInline("Obturado(s)", _model.canalObturado, (v) => setState(() => _model.canalObturado = v!)),
                _buildCheckboxInline("Calcificado(s)", _model.canalCalcificado, (v) => setState(() => _model.canalCalcificado = v!)),
                _buildCheckboxInline("Reabsorção Interna", _model.canalReabsorcaoInt, (v) => setState(() => _model.canalReabsorcaoInt = v!)),
                _buildCheckboxInline("Reabsorção Externa", _model.canalReabsorcaoExt, (v) => setState(() => _model.canalReabsorcaoExt = v!)),
                _buildCheckboxInline("Instrumento Fraturado", _model.canalInstFraturado, (v) => setState(() => _model.canalInstFraturado = v!)),
                _buildCheckboxInline("Fratura Radicular", _model.canalFraturaRadicular, (v) => setState(() => _model.canalFraturaRadicular = v!)),
                _buildCheckboxInline("Degrau", _model.canalDegrau, (v) => setState(() => _model.canalDegrau = v!)),
                _buildCheckboxInline("Dilaceração Apical", _model.canalDilaceracaoApical, (v) => setState(() => _model.canalDilaceracaoApical = v!)),
                _buildCheckboxInline("Rizogênese Incompleta", _model.canalRizogeneseIncom, (v) => setState(() => _model.canalRizogeneseIncom = v!)),
              ],
            ),
            const Divider(height: 28),
            LayoutBuilder(
              builder: (context, constraints) {
                final pericementoSection = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("PERICEMENTO", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: cs.primary)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 12,
                      runSpacing: 2,
                      children: [
                        _buildCheckboxInline("Normal", _model.pericementoNormal, (v) => setState(() => _model.pericementoNormal = v!)),
                        _buildCheckboxInline("Aumentado", _model.pericementoAumentado, (v) => setState(() => _model.pericementoAumentado = v!)),
                        _buildCheckboxInline("Hipercementose", _model.pericementoHipercementose, (v) => setState(() => _model.pericementoHipercementose = v!)),
                      ],
                    ),
                  ],
                );
                final periapiceSection = Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text("PERIÁPICE", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: cs.primary)),
                    const SizedBox(height: 6),
                    Wrap(
                      spacing: 12,
                      runSpacing: 2,
                      children: [
                        _buildCheckboxInline("Rarefação Difusa", _model.periapiceRarefacaoDifusa, (v) => setState(() => _model.periapiceRarefacaoDifusa = v!)),
                        _buildCheckboxInline("Rarefação Circunscrita", _model.periapiceRarefCircunsc, (v) => setState(() => _model.periapiceRarefCircunsc = v!)),
                        _buildCheckboxInline("Osteíte Condensante", _model.periapiceOsteiteCondens, (v) => setState(() => _model.periapiceOsteiteCondens = v!)),
                      ],
                    ),
                  ],
                );
                if (constraints.maxWidth < 680) {
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [pericementoSection, const Divider(height: 24), periapiceSection],
                  );
                }
                return Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(child: pericementoSection),
                    const SizedBox(width: 16),
                    Expanded(child: periapiceSection),
                  ],
                );
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDiagnosticoCard() {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(side: BorderSide(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          children: [
            _buildCheckboxGroup(
              "Patologia Pulpar",
              [
                "Polpa Normal",
                "Pulpite Reversível",
                "Pulpite Irreversível",
                "Pulpite em Transição",
                "Necrose",
              ],
              _model.patologiaPulpar,
            ),
            const Divider(height: 32),
            _buildCheckboxGroup(
              "Patologia Periapical",
              [
                "Periodontite Apical Aguda",
                "Periodontite Apical Aguda de Origem Traumática",
                "Periodontite Apical Crônica",
                "Abscesso Fênix",
                "Abscesso Dento-Alveolar Agudo inicial",
                "Abscesso Dento-Alveolar Agudo em evolução",
                "Abscesso Dento-Alveolar Agudo evoluído",
                "Abscesso Dento-Alveolar Crônico (fístula)",
              ],
              _model.patologiaPeriapical,
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildIndicadoCard() {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(side: BorderSide(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: _buildCheckboxGroup(
          "",
          [
            "Tratamento Conservador da Polpa",
            "Biopulpectomia",
            "Necropulpectomia",
            "Retratamento",
            "Tratamento por indicação protética",
          ],
          _model.tratamentoIndicado,
        ),
      ),
    );
  }

  Widget _buildCanalTable() {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Card(
            elevation: 0,
            shape: RoundedRectangleBorder(side: BorderSide(color: cs.outlineVariant), borderRadius: BorderRadius.circular(12)),
            child: DataTable(
              columnSpacing: 20,
              columns: const [
                DataColumn(label: Text("Canal", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                DataColumn(label: Text("Ponto de Referência", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12))),
                DataColumn(label: Text("CAD", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)), tooltip: "Comprimento Aparente do Dente"),
                DataColumn(label: Text("CPT", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)), tooltip: "Comprimento Provisório de Trabalho"),
                DataColumn(label: Text("X", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)), tooltip: "Diferença (X)"),
                DataColumn(label: Text("CRD", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)), tooltip: "Comprimento Real do Dente"),
                DataColumn(label: Text("CRT", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)), tooltip: "Comprimento Real de Trabalho"),
                DataColumn(label: Text("IAI", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)), tooltip: "Instrumento Anatômico Inicial"),
                DataColumn(label: Text("IAF", style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12)), tooltip: "Instrumento Anatômico Final"),
                DataColumn(label: Text("")),
              ],
              rows: _model.canais.asMap().entries.map((entry) {
                int idx = entry.key;
                CanalEntry canal = entry.value;
                return DataRow(cells: [
                  DataCell(_smallTextField(canal.canal, (v) => canal.canal = v, key: 'canal_$idx')),
                  DataCell(_smallTextField(canal.pontoRef, (v) => canal.pontoRef = v, key: 'pref_$idx')),
                  DataCell(_smallTextField(canal.cad, (v) => canal.cad = v, key: 'cad_$idx')),
                  DataCell(_smallTextField(canal.cpt, (v) => canal.cpt = v, key: 'cpt_$idx')),
                  DataCell(_smallTextField(canal.x, (v) => canal.x = v, key: 'x_$idx')),
                  DataCell(_smallTextField(canal.crd, (v) => canal.crd = v, key: 'crd_$idx')),
                  DataCell(_smallTextField(canal.crt, (v) => canal.crt = v, key: 'crt_$idx')),
                  DataCell(_smallTextField(canal.iai, (v) => canal.iai = v, key: 'iai_$idx')),
                  DataCell(_smallTextField(canal.iaf, (v) => canal.iaf = v, key: 'iaf_$idx')),
                  DataCell(IconButton(icon: const Icon(Icons.remove_circle_outline, color: Colors.red, size: 20), onPressed: () => setState(() {
                    _model.canais.removeAt(idx);
                    _dataVersion++;
                  }))),
                ]);
              }).toList(),
            ),
          ),
        ),
        const SizedBox(height: 8),
        Align(
          alignment: Alignment.center,
          child: TextButton.icon(
            onPressed: () => setState(() => _model.canais.add(CanalEntry())),
            icon: const Icon(Icons.add),
            label: const Text("Adicionar Canal"),
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryTable() {
    return Column(
      children: [
        ..._model.historico.asMap().entries.map((entry) {
          int idx = entry.key;
          return Padding(padding: const EdgeInsets.only(bottom: 8.0), child: Row(children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(
                  color: Theme.of(context).colorScheme.outlineVariant,
                ),
              ),
              child: Text(
                DateFormat('dd/MM/yyyy').format(entry.value.data),
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(flex: 4, child: _smallTextField(entry.value.intervencao, (v) => entry.value.intervencao = v, hint: "Intervenção", width: double.infinity, key: 'hist_int_$idx')),
            const SizedBox(width: 8),
            Expanded(flex: 2, child: _smallTextField(entry.value.aluno, (v) => entry.value.aluno = v, hint: "Aluno", width: double.infinity, key: 'hist_al_$idx')),
            const SizedBox(width: 8),
            Expanded(flex: 2, child: _smallTextField(entry.value.visto, (v) => entry.value.visto = v, hint: "Visto", width: double.infinity, key: 'hist_vs_$idx')),
            IconButton(icon: const Icon(Icons.delete_outline, size: 20, color: Colors.red), onPressed: () => setState(() {
              _model.historico.removeAt(idx);
              _dataVersion++;
            })),
          ]));
        }),
        Align(
          alignment: Alignment.center,
          child: TextButton.icon(
            onPressed: () => setState(() => _model.historico.add(TratamentoExecutado())),
            icon: const Icon(Icons.add_task),
            label: const Text("Novo Atendimento"),
          ),
        ),
      ],
    );
  }

  Widget _buildSaveButton() {
    return SizedBox(
      width: double.infinity,
      height: 56,
      child: FilledButton.icon(
        style: FilledButton.styleFrom(shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
        onPressed: (_isSaving || !_initialized)
            ? null
            : () async {
                if (!_formKey.currentState!.validate()) return;
                setState(() => _isSaving = true);
                try {
                  await ref.read(endodontiaViewModelProvider(widget.patientId).notifier).save(_model.toMap());
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      const SnackBar(
                        content: Text("Ficha de Endodontia salva com sucesso!"),
                        backgroundColor: Colors.green,
                        behavior: SnackBarBehavior.floating,
                      ),
                    );
                  }
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(context).showSnackBar(
                      SnackBar(content: Text("Erro ao salvar: $e"), backgroundColor: Colors.red),
                    );
                  }
                } finally {
                  if (mounted) setState(() => _isSaving = false);
                }
              },
        icon: _isSaving
            ? const SizedBox(width: 18, height: 18, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
            : const Icon(Icons.save),
        label: Text(
          _isSaving ? "SALVANDO..." : "SALVAR FICHA ENDODÔNTICA",
          style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
        ),
      ),
    );
  }

  Widget _buildSectionHeader(String title) {
    final cs = Theme.of(context).colorScheme;
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 24, bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
      decoration: BoxDecoration(
        color: isDark ? const Color(0xFF123334) : const Color(0xFF0F766E),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Text(
        title,
        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13.5, letterSpacing: 0.4),
      ),
    );
  }

  Widget _buildCheckboxInline(String label, bool value, Function(bool?) onChanged) {
    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => onChanged(!value),
      child: Padding(
        padding: const EdgeInsets.only(right: 6, top: 2, bottom: 2),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Checkbox(
              value: value,
              onChanged: onChanged,
              visualDensity: VisualDensity.compact,
              materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            const SizedBox(width: 4),
            Text(label, style: const TextStyle(fontSize: 12.5)),
          ],
        ),
      ),
    );
  }

  Widget _buildVitalityRow({required String label, required bool isPositive, required Function(bool?) onChangedBool, required Function(String) onChangedValue, required int intensity}) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          SizedBox(
            width: 170,
            child: Text(label, style: const TextStyle(fontWeight: FontWeight.w500, fontSize: 13)),
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Checkbox(value: !isPositive, onChanged: (v) => onChangedBool(false)),
              const Text("Negativo", style: TextStyle(fontSize: 12)),
            ],
          ),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Checkbox(value: isPositive, onChanged: (v) => onChangedBool(true)),
              const Text("Positivo", style: TextStyle(fontSize: 12)),
            ],
          ),
          const SizedBox(width: 8),
          Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Text("Intensidade (0-10): ", style: TextStyle(fontSize: 12)),
              SizedBox(
                width: 60,
                child: TextFormField(
                  key: ValueKey('intensity_${label}_$_dataVersion'),
                  initialValue: intensity.toString(),
                  enabled: isPositive,
                  keyboardType: TextInputType.number,
                  textAlign: TextAlign.center,
                  decoration: const InputDecoration(isDense: true),
                  onChanged: onChangedValue,
                  validator: (v) {
                    if (!isPositive) return null;
                    final parsed = int.tryParse((v ?? '').trim());
                    if (parsed == null || parsed < 0 || parsed > 10) {
                      return '0-10';
                    }
                    return null;
                  },
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildComparisonRow(String label, List<String> options, String currentGroup, Function(String) onSelect) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: RadioGroup<String>(
        groupValue: currentGroup,
        onChanged: (v) {
          if (v != null) onSelect(v);
        },
        child: Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(width: 120, child: Text(label, style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w500))),
            ...options.map((opt) => Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Radio<String>(value: opt, visualDensity: VisualDensity.compact),
                Text(opt, style: const TextStyle(fontSize: 12.5)),
                const SizedBox(width: 8),
              ],
            )),
          ],
        ),
      ),
    );
  }

  Widget _buildCheckboxGroup(String title, List<String> options, List<String> targetList) {
    final cs = Theme.of(context).colorScheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (title.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(title, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: cs.primary)),
          ),
        Wrap(
          spacing: 12,
          runSpacing: 4,
          children: options.map((opt) {
            final checked = targetList.contains(opt);
            return InkWell(
              borderRadius: BorderRadius.circular(8),
              onTap: () => setState(() {
                checked ? targetList.remove(opt) : targetList.add(opt);
              }),
              child: Padding(
                padding: const EdgeInsets.only(right: 6, top: 2, bottom: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Checkbox(
                      value: checked,
                      visualDensity: VisualDensity.compact,
                      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      onChanged: (v) {
                        setState(() {
                          v == true ? targetList.add(opt) : targetList.remove(opt);
                        });
                      },
                    ),
                    const SizedBox(width: 4),
                    Text(opt, style: const TextStyle(fontSize: 12.5)),
                  ],
                ),
              ),
            );
          }).toList(),
        ),
      ],
    );
  }

  Widget _smallTextField(String initial, Function(String) onChanged, {String? hint, double width = 80, String? key}) {
    return SizedBox(width: width, child: TextFormField(key: key != null ? ValueKey('fld_${key}_$_dataVersion') : null, initialValue: initial, style: const TextStyle(fontSize: 12), decoration: InputDecoration(hintText: hint, isDense: true, border: const UnderlineInputBorder()), onChanged: onChanged));
  }
}
