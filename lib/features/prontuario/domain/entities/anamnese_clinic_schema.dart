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
  clinica4(
    id: 'clinica4',
    label: 'Clínica IV (Rest. Indiretas)',
    shortLabel: 'Clínica IV',
    subtitle: 'Clínica IV — Comorbidades, PA/Pulso, Medicamentos, Histórico Odontológico e Oclusão',
  ),
  fichaGeral(
    id: 'fichaGeral',
    label: 'Ficha Odontológica Geral',
    shortLabel: 'Ficha Geral',
    subtitle: 'Prontuário / Ficha Odontológica — Médica, Tabagismo, Gengival, Retentivos e Placa',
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
        clinica4,
        fichaGeral,
      ];
}

/// Catálogo unificado e sem repetições de todas as perguntas de Anamnese
/// das fichas clínicas da UFMA, com mapeamento exato de quais clínicas editam cada campo.
class AnamneseClinicSchema {
  static const _all4 = <AnamneseClinicFilter>{
    AnamneseClinicFilter.clinica1,
    AnamneseClinicFilter.clinica2,
    AnamneseClinicFilter.clinica4,
    AnamneseClinicFilter.fichaGeral,
  };

  /// Mapeamento: fieldId -> conjunto de clínicas que contemplam a pergunta na respectiva ficha.
  static const Map<String, Set<AnamneseClinicFilter>> fieldClinics = {
    // ── Seção 1: Cabeçalho e Identificação Clínica ─────────────────────────
    'aluno': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica4,
      AnamneseClinicFilter.fichaGeral,
    },
    'semestre': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica4,
      AnamneseClinicFilter.fichaGeral,
    },
    'encaminhadoPor': {
      AnamneseClinicFilter.fichaGeral,
    },
    'responsavelMenor': {
      AnamneseClinicFilter.fichaGeral,
    },

    // ── Seção 2: Queixa Principal, HDA e História Familiar ─────────────────
    'queixaPrincipal': _all4,
    'historiaDoencaAtual': {
      AnamneseClinicFilter.clinica1,
    },
    'historiaFamiliar': _all4,

    // ── Seção 3: Cuidado Médico, Exames e Medicamentos ─────────────────────
    'tratamentoMedico': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'medicamentosContinuos': _all4,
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

    // ── Seção 4: Condições Sistêmicas e Comorbidades ───────────────────────
    'sistemico.cardiacos': _all4,
    'sistemico.marcapassoValvula': {
      AnamneseClinicFilter.clinica1,
    },
    'sistemico.febreReumatica': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.fichaGeral,
    },
    'sistemico.pressao': _all4,
    'sistemico.diabetes': _all4,
    'sistemico.digestivos': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica4,
    },
    'sistemico.figado': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica4,
    },
    'sistemico.renais': _all4,
    'sistemico.respiratorios': {
      AnamneseClinicFilter.clinica4,
      AnamneseClinicFilter.fichaGeral,
    },
    'sistemico.sinusite': {
      AnamneseClinicFilter.clinica2,
    },
    'sistemico.neurologicos': _all4,
    'sistemico.coagulacao': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica4,
    },
    'sistemico.hemorragia': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'sistemico.alergia': _all4,
    'sistemico.problemasAnestesicos': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'sistemico.cirurgias': _all4,
    'sistemico.osteoporose': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'sistemico.inflamatorias': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
    },
    'sistemico.gravidez': _all4,
    'sistemico.hepatite': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'sistemico.hiv': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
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
    'outrasInfo': _all4,

    // ── Seção 5: Hábitos de Vida, Tabagismo, Álcool, Drogas e Estresse ─────
    'tabagismo.fumante': {
      AnamneseClinicFilter.clinica1,
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'tabagismo.exFumante': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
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

    // ── Seção 6: História Odontológica, Gengival, Hábitos e Oclusão ────────
    'ultimaVisitaDentista': {
      AnamneseClinicFilter.fichaGeral,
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
      AnamneseClinicFilter.fichaGeral,
    },
    'dentalGengival.tratamentoGengival': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'dentalGengival.sangraFacil': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'dentalGengival.mobilidade': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.clinica4,
      AnamneseClinicFilter.fichaGeral,
    },
    'dentalGengival.dentesDoem': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'dentalGengival.halitose': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'dentalGengival.alimentosPrendem': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'habitosBucais': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'aparelhoProtese': {
      AnamneseClinicFilter.clinica2,
    },
    'fatoresRetentivosPlaca': {
      AnamneseClinicFilter.fichaGeral,
    },
    'clinica4ExameEndo': {
      AnamneseClinicFilter.clinica4,
    },
    'clinica4AnaliseOclusal': {
      AnamneseClinicFilter.clinica4,
    },

    // ── Seção 7: Controle de Placa / Biofilme e Higiene Bucal ──────────────
    'higiene.condicaoClinica4': {
      AnamneseClinicFilter.clinica4,
    },
    'higiene.consideraAdequada': {
      AnamneseClinicFilter.clinica2,
    },
    'higiene.escovacao': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'higiene.fioDental': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'higiene.bochechos': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
    },
    'higiene.outrosMeios': {
      AnamneseClinicFilter.clinica2,
      AnamneseClinicFilter.fichaGeral,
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

  /// Rótulo compacto das clínicas associadas a um campo (ex.: "Clínica I • Ficha Geral").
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
          'pulso': '',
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
        target[key] = value.map((e) => e.toString()).toList();
      } else if (value != null) {
        target[key] = value;
      }
    });
  }
}
