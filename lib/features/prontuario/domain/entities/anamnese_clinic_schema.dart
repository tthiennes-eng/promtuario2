/// Filtros de clínica da Anamnese Unificada UFMA, derivados das fichas clínicas oficiais.
enum AnamneseClinicFilter {
  todas(
    id: 'todas',
    label: 'Todas as Clínicas',
    shortLabel: 'Todas',
    subtitle: 'Todas as perguntas unificadas liberadas para edição',
  ),
  clinica1(
    id: 'clinica1',
    label: 'Clínica I',
    shortLabel: 'Clínica I',
    subtitle: 'Disciplina de Clínica I — História Clínica e Questionário de Saúde (31 itens)',
  ),
  clinica2(
    id: 'clinica2',
    label: 'Clínica II',
    shortLabel: 'Clínica II',
    subtitle: 'Clínica II — Dor (1-10), História Médica Ampliada, Estresse, Dental e Biofilme',
  ),
  clinica3(
    id: 'clinica3',
    label: 'Clínica III',
    shortLabel: 'Clínica III',
    subtitle: 'Clínica III — História Médica, Tabagismo, História Dental, Fatores Retentivos e Hábitos',
  ),
  clinica4(
    id: 'clinica4',
    label: 'Clínica IV',
    shortLabel: 'Clínica IV',
    subtitle: 'Clínica IV — Comorbidades, PA/Pulso, Medicamentos e Histórico Odontológico',
  ),
  clinica5(
    id: 'clinica5',
    label: 'Clínica V',
    shortLabel: 'Clínica V',
    subtitle: 'Clínica V — História Médica, Tabagismo, História Dental, Fatores Retentivos, Hábitos e Controle de Placa',
  );

  final String id;
  final String label;
  final String shortLabel;
  final String subtitle;

  const AnamneseClinicFilter({
    required this.id,
    required this.label,
    required this.shortLabel,
    required this.subtitle,
  });

  static List<AnamneseClinicFilter> get specificClinics => const [
        clinica1,
        clinica2,
        clinica3,
        clinica4,
        clinica5,
      ];
}

/// Catálogo unificado e sem repetições de todas as perguntas de Anamnese
/// das fichas clínicas da UFMA, com mapeamento exato de quais clínicas editam cada campo.
class AnamneseClinicSchema {
  static const _allClinics = <AnamneseClinicFilter>{
    AnamneseClinicFilter.clinica1,
    AnamneseClinicFilter.clinica2,
    AnamneseClinicFilter.clinica3,
    AnamneseClinicFilter.clinica4,
    AnamneseClinicFilter.clinica5,
  };

  /// Mapeamento: fieldId -> conjunto de clínicas que contemplam a pergunta na respectiva ficha.
  static const Map<String, Set<AnamneseClinicFilter>> fieldClinics = {
    // ── Seção 1: Queixa Principal, HDA e História Familiar ─────────────────
    'queixaPrincipal': _allClinics,
    'historiaDoencaAtual': {
      AnamneseClinicFilter.clinica1,
    },
    'historiaFamiliar': _allClinics,

    // ── Seção 2: Cuidado Médico, Exames e Medicamentos ─────────────────────
    'tratamentoMedico': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'medicamentosContinuos': _allClinics,
    'medicamentosNaoContinuos': {
      AnamneseClinicFilter.clinica4,
    },
    'substanciasControladas': {
      AnamneseClinicFilter.clinica1,
    },
    'radiacaoQuimio': {
      AnamneseClinicFilter.clinica1,
    },
    'tratamentoPsiquiatrico': {
      AnamneseClinicFilter.clinica1,
    },

    // ── Seção 3: Condições Sistêmicas e Comorbidades ───────────────────────
    'sistemico.cardiacos': _allClinics,
    'sistemico.marcapassoValvula': {
      AnamneseClinicFilter.clinica1,
    },
    'sistemico.febreReumatica': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'sistemico.pressao': _allClinics,
    'sistemico.diabetes': _allClinics,
    'sistemico.digestivos': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica4,
    },
    'sistemico.figado': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica4,
    },
    'sistemico.renais': _allClinics,
    'sistemico.respiratorios': {
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica4,
      AnamneseClinicFilter.clinica5,
    },
    'sistemico.sinusite': {
      AnamneseClinicFilter.clinica2,
    },
    'sistemico.neurologicos': _allClinics,
    'sistemico.coagulacao': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica4,
    },
    'sistemico.hemorragia': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'sistemico.alergia': _allClinics,
    'sistemico.problemasAnestesicos': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'sistemico.cirurgias': _allClinics,
    'sistemico.osteoporose': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'sistemico.inflamatorias': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
    },
    'sistemico.gravidez': _allClinics,
    'sistemico.hepatite': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'sistemico.hiv': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'sistemico.doencaVenerea': {
      AnamneseClinicFilter.clinica1,
    },
    'sistemico.tuberculoseHanseniase': {
      AnamneseClinicFilter.clinica1,
    },
    'clinica2Comorbidades': {
      AnamneseClinicFilter.clinica2,
    },
    'cefaleiaEnxaqueca': {
      AnamneseClinicFilter.clinica2,
    },
    'outrasInfo': _allClinics,

    // ── Seção 4: Hábitos de Vida, Tabagismo, Álcool, Drogas e Estresse ─────
    'tabagismo.fumante': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'tabagismo.exFumante': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'alcool': {
      AnamneseClinicFilter.clinica1,
    },
    'drogas': {
      AnamneseClinicFilter.clinica1,
    },
    'estresse': {
      AnamneseClinicFilter.clinica2,
    },

    // ── Seção 5: História Odontológica, Gengival e Hábitos Bucais ──────────
    'ultimaVisitaDentista': {
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'frequenciaDentista': {
      AnamneseClinicFilter.clinica1,
    },
    'sintomasBocaSecaArdor': {
      AnamneseClinicFilter.clinica1,
    },
    'dentalPassada.tratamentoAnterior': {
      AnamneseClinicFilter.clinica4,
    },
    'dentalGengival.doencaGengival': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'dentalGengival.tratamentoGengival': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'dentalGengival.sangraFacil': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'dentalGengival.mobilidade': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica4,
      AnamneseClinicFilter.clinica5,
    },
    'dentalGengival.dentesDoem': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'dentalGengival.halitose': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'dentalGengival.alimentosPrendem': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'habitosBucais': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },
    'aparelhoProtese': {
      AnamneseClinicFilter.clinica2,
    },
    'fatoresRetentivosPlaca': {
      AnamneseClinicFilter.clinica3,
      AnamneseClinicFilter.clinica5,
    },

    // ── Seção 6: Controle de Placa / Biofilme e Higiene Bucal ──────────────
    'higiene.condicaoClinica4': {
      AnamneseClinicFilter.clinica4,
    },
    'higiene.consideraAdequada': {
      AnamneseClinicFilter.clinica2,
    },
    'higiene.escovacao': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica5,
    },
    'higiene.fioDental': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica5,
    },
    'higiene.bochechos': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica5,
    },
    'higiene.outrosMeios': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica5,
    },

    // ── Seção 8: Avaliação da Dor (Clínica II) ─────────────────────────────
    'dor.presenca': {
      AnamneseClinicFilter.clinica2,
    },
    'dor.intensidadeEscala': {
      AnamneseClinicFilter.clinica2,
    },
    'dor.tiposClinica2': {
      AnamneseClinicFilter.clinica2,
    },
    'dor.localizacao': {
      AnamneseClinicFilter.clinica2,
    },
    'dor.frequencia': {
      AnamneseClinicFilter.clinica2,
    },
    'dor.modificadores': {
      AnamneseClinicFilter.clinica2,
    },
    'dor.duracao': {
      AnamneseClinicFilter.clinica2,
    },
  };

  /// Opções padronizadas das fichas
  static const List<String> clinica2ComorbidadesOptions = [
    'Problemas de coluna',
    'Psoríase',
    'Herpes',
    'Gota',
    'Zumbido',
    'Tontura',
    'Sensação de perda auditiva',
    'Distúrbios visuais',
    'Dor pulsátil',
    'Náuseas',
    'Fonofobia',
    'Fotofobia',
    'Vômito',
  ];

  static const List<String> estresseSintomasOptions = [
    'Taquicardia',
    'Azia ou gastrite',
    'Constipação',
    'Suor excessivo',
    'Sono conturbado',
    'Dificuldade em respirar',
    'Irritabilidade',
    'Desordem nervosa',
  ];

  static const List<String> fatoresRetentivosOptions = [
    'Restauração insatisfatória',
    'Prótese insatisfatória',
    'Aparelho ortodôntico',
    'Cálculo',
    'Contatos proximais inadequados',
    'Apinhamento',
    'Restos radiculares',
    'Cavidades de cáries',
  ];

  static const List<String> dorTiposClinica2Options = [
    'Queimação',
    'Agulhada',
    'Choque',
    'Pulsátil',
    'Adormecimento',
  ];

  static const List<String> frequenciaDentistaOptions = [
    'Semestral',
    'Anual',
    'Raramente',
    'Nunca',
  ];

  static const List<String> higieneCondicaoOptions = [
    'Boa',
    'Regular',
    'Deficiente',
  ];

  static int get totalFieldsCount => fieldClinics.length;

  /// Retorna `true` se o campo deve estar liberado para edição sob o filtro selecionado.
  static bool isEditable(AnamneseClinicFilter selected, String fieldId) {
    if (selected == AnamneseClinicFilter.todas) return true;
    final clinics = fieldClinics[fieldId];
    if (clinics == null) return true;
    return clinics.contains(selected);
  }

  /// Retorna o conjunto de clínicas que utilizam determinado campo.
  static Set<AnamneseClinicFilter> clinicsFor(String fieldId) =>
      fieldClinics[fieldId] ?? const <AnamneseClinicFilter>{};

  /// Conta quantos campos do formulário ficam editáveis para o filtro escolhido.
  static int editableCountFor(AnamneseClinicFilter selected) {
    if (selected == AnamneseClinicFilter.todas) return fieldClinics.length;
    return fieldClinics.values.where((set) => set.contains(selected)).length;
  }

  /// Conta quantos campos dentro de uma seção ficam editáveis para o filtro escolhido.
  static int editableCountInSection(
    AnamneseClinicFilter selected,
    Iterable<String> sectionFieldIds,
  ) {
    return sectionFieldIds.where((id) => isEditable(selected, id)).length;
  }

  /// Rótulo compacto das clínicas associadas a um campo (ex.: "Clínica I • Clínica V").
  static String clinicsTagLabel(String fieldId) {
    final clinics = clinicsFor(fieldId);
    if (clinics.isEmpty) return '';
    if (clinics.length == AnamneseClinicFilter.specificClinics.length) {
      return 'Todas as clínicas';
    }
    return AnamneseClinicFilter.specificClinics
        .where(clinics.contains)
        .map((c) => c.shortLabel)
        .join(' • ');
  }

  /// Cria a estrutura padrão completa preservando 100% das chaves legadas existentes.
  static Map<String, dynamic> createDefaultData(String patientName) {
    return <String, dynamic>{
      // Cabeçalho
      'paciente': patientName,
      'aluno': '',
      'semestre': '',
      'encaminhadoPor': '',
      'responsavelMenor': <String, dynamic>{
        'nome': '',
        'rg': '',
        'telefone': '',
      },

      // Queixa, HDA e História Familiar
      'queixaPrincipal': '',
      'historiaDoencaAtual': '',
      'historiaFamiliar': '',

      // Cuidado médico, exames e medicamentos (preservando chaves legadas)
      'tratamentoMedico': <String, dynamic>{
        'sim': false,
        'desdeQuando': '',
        'porQue': '',
      },
      'ultimoExameMedico': '',
      'motivoExame': '',
      'usaMedicamentos': false,
      'medicamentosAtuais': '',
      'posologia': '',
      'medicamentosNaoContinuos': '',
      'substanciasControladas': <String, dynamic>{'sim': false, 'qual': ''},
      'radiacaoQuimio': <String, dynamic>{'sim': false},
      'tratamentoPsiquiatrico': <String, dynamic>{'sim': false},
      'outrasInfo': '',

      // Condições Sistêmicas (preservando 100% das chaves legadas)
      'sistemico': <String, dynamic>{
        'cardiacos': <String, dynamic>{'sim': false, 'qual': ''},
        'marcapassoValvula': <String, dynamic>{'sim': false},
        'febreReumatica': <String, dynamic>{'sim': false},
        'pressao': <String, dynamic>{
          'sim': false,
          'qual': '',
          'usaMeds': false,
          'tipoPressao': '', // Alta / Baixa
          'data': '',
          'hora': '',
          'pulso': '',
          'afericoes': <Map<String, dynamic>>[],
        },
        'diabetes': <String, dynamic>{
          'sim': false,
          'tipo': '',
          'controlada': '',
        },
        'digestivos': <String, dynamic>{'sim': false, 'qual': ''},
        'figado': <String, dynamic>{'sim': false, 'qual': ''},
        'renais': <String, dynamic>{'sim': false, 'qual': ''},
        'respiratorios': <String, dynamic>{'sim': false, 'qual': ''},
        'sinusite': <String, dynamic>{'sim': false},
        'neurologicos': <String, dynamic>{'sim': false, 'qual': ''},
        'coagulacao': <String, dynamic>{'sim': false, 'qual': ''},
        'hemorragia': <String, dynamic>{'sim': false, 'cicatrizacao': ''},
        'alergia': <String, dynamic>{'sim': false, 'qual': ''},
        'problemasAnestesicos': <String, dynamic>{'sim': false},
        'cirurgias': <String, dynamic>{'sim': false, 'qual': ''},
        'osteoporose': <String, dynamic>{'sim': false},
        'inflamatorias': <String, dynamic>{
          'sim': false,
          'reumatismo': false,
          'artriteReumatoide': false,
          'qual': '',
        },
        'gravidez': <String, dynamic>{
          'sim': false,
          'mes': '',
          'anticoncepcional': false,
          'anticoncepcionalQual': '',
          'amamentando': false,
        },
        'hepatite': <String, dynamic>{
          'sim': false,
          'fezTeste': false,
          'resultado': '',
        },
        'hiv': <String, dynamic>{
          'sim': false,
          'fezTeste': false,
          'resultado': '',
        },
        'doencaVenerea': <String, dynamic>{'sim': false},
        'tuberculoseHanseniase': <String, dynamic>{'sim': false},
      },

      // Comorbidades e Cefaleia/Enxaqueca específicas da Clínica II
      'clinica2Comorbidades': <String>[],
      'cefaleiaEnxaqueca': <String, dynamic>{
        'cefaleiaSim': false,
        'frequencia': '',
        'sinais': '',
        'melhoraDormindo': false,
        'tratamentoEnxaqueca': false,
        'tratamentoQuais': '',
        'tratamentoResultado': '',
        'tpmInflui': false,
        'procedimentosDemoradosPioram': false,
      },

      // Hábitos de vida e Estresse
      'tabagismo': <String, dynamic>{
        'fumante': false,
        'tempo': '',
        'qtdDia': '',
        'exFumante': false,
        'tempoParou': '',
        'periodoFumou': '',
        'qtdFumavaDia': '',
      },
      'alcool': <String, dynamic>{'sim': false, 'detalhes': ''},
      'drogas': <String, dynamic>{'sim': false, 'qual': ''},
      'estresse': <String, dynamic>{
        'sintomas': <String>[],
        'desordemQual': '',
      },

      // História Odontológica (preservando dentalPassada e dentalAtual)
      'ultimaVisitaDentista': '',
      'frequenciaDentista': '',
      'sintomasBocaSecaArdor': <String, dynamic>{'sim': false},
      'dentalPassada': <String, dynamic>{
        'tratamentoAnterior': <String, dynamic>{
          'sim': false,
          'qual': '',
          'tempo': '',
        },
        'dorPreTratamento': <String, dynamic>{
          'sim': false,
          'comoEra': '',
          'controlada': '',
        },
      },
      'dentalAtual': <String, dynamic>{
        'tratamentoRecente': <String, dynamic>{'sim': false, 'qual': ''},
        'dorAposTratamento': <String, dynamic>{
          'sim': false,
          'controladaMeds': '',
        },
      },
      'dentalGengival': <String, dynamic>{
        'doencaGengival': false,
        'doencaGengivalTempo': '',
        'tratamentoGengival': false,
        'tratamentoGengivalTipo': '',
        'tratamentoGengivalQuando': '',
        'sangraFacil': false,
        'mobilidade': false,
        'mobilidadeDetalhes': '',
        'dentesDoem': false,
        'dentesDoemRegiao': '',
        'halitose': false,
        'alimentosPrendem': false,
        'alimentosPrendemRegiao': '',
      },
      'habitosBucais': <String, dynamic>{
        'respiradorBucal': false,
        'bruxismo': false,
        'apertaDia': false,
        'apertaNoite': false,
        'roerUnhas': false,
        'chuparDedo': false,
        'morderObjetos': false,
        'outros': '',
      },
      'aparelhoProtese': <String, dynamic>{
        'aparelhoSim': false,
        'aparelhoJaUsou': false,
        'usaProtese': false,
        'proteseQual': '',
      },
      'fatoresRetentivosPlaca': <String>[],
      'clinica4ExameEndo': <String, dynamic>{
        'aprovado': '', // Sim / Não
        'denteSim': '',
        'denteNao': '',
      },
      'clinica4AnaliseOclusal': <String, dynamic>{
        'estabilidadeOclusal': false,
        'guiaAnterior': false,
        'planoOclusal': '',
        'obsPertinentes': '',
      },

      // Controle de Placa / Biofilme e Higiene Bucal
      'higiene': <String, dynamic>{
        'condicaoClinica4': '', // Boa / Regular / Deficiente
        'consideraAdequada': '', // Sim / Não
        'escovacoesDia': '',
        'tipoCerda': '',
        'usaFio': false,
        'fioFrequencia': '',
        'usaBochecho': false,
        'bochechoSubstancia': '',
        'outrosMeios': false,
        'outrosMeiosQual': '',
      },

      // Semiologia Subjetiva / Análise da Dor Atual (preservando chaves legadas)
      'dor': '', // Presente / Ausente
      'dorIntensidadeEscala': '', // 1 a 10
      'dorTipos': <String>[],
      'estimulo': '', // Provocada / Espontânea
      'localizacao': '', // Localizada / Irradiada
      'localizacaoDorDetalhe': '',
      'frequencia': '', // Contínua / Intermitente
      'frequenciaDorDetalhe': '',
      'intensidade': '', // Aguda / Latente
      'provocadaPor': <String>[],
      'dorModificadores': '',
      'duracao': '', // Dias / Horas / Minutos / Segundos
      'duracaoDorDetalhe': '',
    };
  }

  /// Faz merge recursivo seguro de dados salvos sobre o mapa padrão, convertendo listas de forma segura.
  static void deepMerge(Map<String, dynamic> target, Map<String, dynamic> source) {
    source.forEach((key, value) {
      if (value is Map && target[key] is Map) {
        deepMerge(
          target[key] as Map<String, dynamic>,
          Map<String, dynamic>.from(value),
        );
      } else if (value is List && target[key] is List) {
        final hasMaps = value.any((e) => e is Map);
        if (hasMaps) {
          target[key] = value
              .map((e) => e is Map ? Map<String, dynamic>.from(e) : e)
              .toList();
        } else {
          target[key] = value.map((e) => e.toString()).toList();
        }
      } else if (value != null) {
        target[key] = value;
      }
    });
  }

  static bool _isTruthy(dynamic value) {
    if (value is bool) return value;
    if (value is String) {
      final normalized = value.trim().toLowerCase();
      return normalized == 'true' || normalized == 'sim' || normalized == '1';
    }
    return false;
  }

  static bool _isPositiveTestResult(String raw) {
    final normalized = raw.trim().toLowerCase();
    if (normalized.isEmpty) return false;
    if (normalized.contains('negativ') ||
        normalized.contains('não reag') ||
        normalized.contains('nao reag') ||
        normalized == 'não' ||
        normalized == 'nao') {
      return false;
    }
    return normalized.contains('positiv') ||
        normalized.contains('reagent') ||
        normalized.contains('+') ||
        normalized == 'sim';
  }

  /// Extrai todas as doenças e condições sistêmicas marcadas na Anamnese para exibição
  /// no banner de alerta clínico do prontuário.
  static List<String> extractComorbidityAlerts(Map<String, dynamic>? data) {
    if (data == null) return const [];
    final alerts = <String>[];
    final seenLower = <String>{};

    void addAlert(String text) {
      final cleaned = text.trim();
      if (cleaned.isEmpty) return;
      final key = cleaned.toLowerCase();
      if (seenLower.add(key)) {
        alerts.add(cleaned);
      }
    }

    final sistemico = data['sistemico'];
    if (sistemico is Map) {
      void addMapCondition(String key, String label, {String detailKey = 'qual'}) {
        final condition = sistemico[key];
        if (condition is Map && _isTruthy(condition['sim'])) {
          final detalhe = condition[detailKey]?.toString().trim() ?? '';
          addAlert(detalhe.isEmpty ? label : '$label: $detalhe');
        }
      }

      addMapCondition('cardiacos', 'Problemas cardíacos');
      addMapCondition('marcapassoValvula', 'Marca-passo / válvula cardíaca');
      addMapCondition('febreReumatica', 'Febre reumática');

      final pressao = sistemico['pressao'];
      if (pressao is Map) {
        final tipo = pressao['tipoPressao']?.toString().trim() ?? '';
        var qual = pressao['qual']?.toString().trim() ?? '';
        if (qual.isEmpty && pressao['afericoes'] is List) {
          for (final item in (pressao['afericoes'] as List).reversed) {
            if (item is Map) {
              final q = (item['qual'] ?? item['pressure'] ?? '').toString().trim();
              if (q.isNotEmpty) {
                qual = q;
                break;
              }
            }
          }
        }
        final sim = _isTruthy(pressao['sim']);
        final usaMeds = _isTruthy(pressao['usaMeds']);
        final tipoAlterado = tipo.isNotEmpty && tipo.toLowerCase() != 'normal';
        var leituraAlterada = false;
        if (qual.isNotEmpty) {
          final bpMatch = RegExp(r'(\d{2,3})\s*[/xX]\s*(\d{2,3})').firstMatch(qual);
          if (bpMatch != null) {
            final sys = int.tryParse(bpMatch.group(1) ?? '');
            final dia = int.tryParse(bpMatch.group(2) ?? '');
            if ((sys != null && sys >= 140) || (dia != null && dia >= 90)) {
              leituraAlterada = true;
            }
          }
        }
        if (sim || usaMeds || tipoAlterado || leituraAlterada) {
          final parts = <String>[];
          if (tipoAlterado) parts.add(tipo);
          if (qual.isNotEmpty) parts.add(qual);
          if (usaMeds) parts.add('usa medicamento');
          addAlert(
            parts.isEmpty
                ? 'Pressão arterial / Hipertensão'
                : 'Pressão arterial (${parts.join(', ')})',
          );
        }
      }

      final diabetes = sistemico['diabetes'];
      if (diabetes is Map && _isTruthy(diabetes['sim'])) {
        final tipo = diabetes['tipo']?.toString().trim() ?? '';
        final controlada = diabetes['controlada']?.toString().trim() ?? '';
        final parts = <String>[];
        if (tipo.isNotEmpty) parts.add('Tipo $tipo');
        if (controlada.isNotEmpty) parts.add(controlada);
        addAlert(parts.isEmpty ? 'Diabetes' : 'Diabetes (${parts.join(', ')})');
      }

      addMapCondition('digestivos', 'Problemas digestivos');
      addMapCondition('figado', 'Problemas de fígado');
      addMapCondition('renais', 'Problemas renais');
      addMapCondition('respiratorios', 'Distúrbios respiratórios');
      addMapCondition('sinusite', 'Sinusite');
      addMapCondition('neurologicos', 'Problemas neurológicos');
      addMapCondition('coagulacao', 'Alterações sanguíneas / coagulação');

      final hemorragia = sistemico['hemorragia'];
      if (hemorragia is Map && _isTruthy(hemorragia['sim'])) {
        final cicatrizacao = hemorragia['cicatrizacao']?.toString().trim() ?? '';
        addAlert(
          cicatrizacao.isEmpty
              ? 'História de hemorragia'
              : 'História de hemorragia (cicatrização: $cicatrizacao)',
        );
      }

      addMapCondition('cirurgias', 'Cirurgias / enfermidade grave');
      addMapCondition('osteoporose', 'Osteoporose');

      final inflamatorias = sistemico['inflamatorias'];
      if (inflamatorias is Map) {
        final sim = _isTruthy(inflamatorias['sim']);
        final reumatismo = _isTruthy(inflamatorias['reumatismo']);
        final artrite = _isTruthy(inflamatorias['artriteReumatoide']);
        final qual = inflamatorias['qual']?.toString().trim() ?? '';
        if (sim || reumatismo || artrite || qual.isNotEmpty) {
          final parts = <String>[];
          if (reumatismo) parts.add('Reumatismo');
          if (artrite) parts.add('Artrite Reumatoide');
          if (qual.isNotEmpty) parts.add(qual);
          addAlert(
            parts.isEmpty
                ? 'Enfermidades inflamatórias'
                : 'Enfermidades inflamatórias (${parts.join(', ')})',
          );
        }
      }

      final gravidez = sistemico['gravidez'];
      if (gravidez is Map) {
        if (_isTruthy(gravidez['sim'])) {
          final mes = gravidez['mes']?.toString().trim() ?? '';
          addAlert(mes.isEmpty ? 'Gestante' : 'Gestante ($mes)');
        }
        if (_isTruthy(gravidez['amamentando'])) {
          addAlert('Amamentando');
        }
      }

      final hepatite = sistemico['hepatite'];
      if (hepatite is Map) {
        final resultado = hepatite['resultado']?.toString().trim() ?? '';
        if (_isTruthy(hepatite['sim']) || _isPositiveTestResult(resultado)) {
          addAlert(resultado.isEmpty ? 'Hepatite' : 'Hepatite ($resultado)');
        }
      }

      final hiv = sistemico['hiv'];
      if (hiv is Map) {
        final resultado = hiv['resultado']?.toString().trim() ?? '';
        if (_isTruthy(hiv['sim']) || _isPositiveTestResult(resultado)) {
          addAlert(resultado.isEmpty ? 'HIV / AIDS' : 'HIV / AIDS ($resultado)');
        }
      }

      addMapCondition('doencaVenerea', 'Doença venérea (IST)');
      addMapCondition('tuberculoseHanseniase', 'Tuberculose / Hanseníase');
    }

    final radiacao = data['radiacaoQuimio'];
    if (radiacao is Map && _isTruthy(radiacao['sim'])) {
      addAlert('Radiação / Quimioterapia');
    }

    final psiquiatrico = data['tratamentoPsiquiatrico'];
    if (psiquiatrico is Map && _isTruthy(psiquiatrico['sim'])) {
      addAlert('Tratamento psiquiátrico');
    }

    final tratamentoMedico = data['tratamentoMedico'];
    if (tratamentoMedico is Map && _isTruthy(tratamentoMedico['sim'])) {
      final porQue = tratamentoMedico['porQue']?.toString().trim() ?? '';
      addAlert(
        porQue.isEmpty ? 'Em tratamento médico' : 'Em tratamento médico: $porQue',
      );
    }

    final substancias = data['substanciasControladas'];
    if (substancias is Map && _isTruthy(substancias['sim'])) {
      final qual = substancias['qual']?.toString().trim() ?? '';
      addAlert(
        qual.isEmpty
            ? 'Uso de substâncias controladas'
            : 'Substâncias controladas: $qual',
      );
    }

    final clinica2Comorbidades = data['clinica2Comorbidades'];
    if (clinica2Comorbidades is List) {
      for (final item in clinica2Comorbidades) {
        addAlert(item?.toString() ?? '');
      }
    }

    final cefaleia = data['cefaleiaEnxaqueca'];
    if (cefaleia is Map) {
      if (_isTruthy(cefaleia['cefaleiaSim'])) {
        final freq = cefaleia['frequencia']?.toString().trim() ?? '';
        addAlert(freq.isEmpty ? 'Cefaleia' : 'Cefaleia ($freq)');
      }
      if (_isTruthy(cefaleia['tratamentoEnxaqueca'])) {
        addAlert('Enxaqueca');
      }
    }

    return alerts;
  }

  /// Extrai alertas de alergias e sensibilidade a anestésicos marcados na Anamnese.
  static List<String> extractAllergyAlerts(Map<String, dynamic>? data) {
    if (data == null) return const [];
    final alerts = <String>[];
    final sistemico = data['sistemico'];
    if (sistemico is Map) {
      final alergia = sistemico['alergia'];
      if (alergia is Map && _isTruthy(alergia['sim'])) {
        final qualAlergia = alergia['qual']?.toString().trim() ?? '';
        alerts.add(
          qualAlergia.isEmpty ? 'Alergia informada na Anamnese' : qualAlergia,
        );
      }

      final probAnest = sistemico['problemasAnestesicos'];
      if (probAnest is Map && _isTruthy(probAnest['sim'])) {
        alerts.add('Problemas com anestésicos');
      }
    }
    return alerts;
  }
}
