import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/utils/pdf_font_helper.dart';

class StatisticalVariableSpec {
  final String key;
  final String label;
  final String group;

  const StatisticalVariableSpec({
    required this.key,
    required this.label,
    required this.group,
  });
}

class Contingency2x2Result {
  final String exposureLabel;
  final String outcomeLabel;
  final int a; // Exposto + Desfecho (+)
  final int b; // Exposto + Sem desfecho (-)
  final int c; // Não exposto + Desfecho (+)
  final int d; // Não exposto + Sem desfecho (-)
  final double chiSquare;
  final double pValue;
  final double? oddsRatio;
  final double? oddsRatioCiLow;
  final double? oddsRatioCiHigh;
  final double? prevalenceRatio;

  const Contingency2x2Result({
    required this.exposureLabel,
    required this.outcomeLabel,
    required this.a,
    required this.b,
    required this.c,
    required this.d,
    required this.chiSquare,
    required this.pValue,
    this.oddsRatio,
    this.oddsRatioCiLow,
    this.oddsRatioCiHigh,
    this.prevalenceRatio,
  });

  int get exposedTotal => a + b;
  int get unexposedTotal => c + d;
  int get outcomeTotal => a + c;
  int get noOutcomeTotal => b + d;
  int get total => a + b + c + d;

  double get exposedRate => exposedTotal > 0 ? (a / exposedTotal) * 100.0 : 0.0;
  double get unexposedRate => unexposedTotal > 0 ? (c / unexposedTotal) * 100.0 : 0.0;

  bool get hasSufficientSample =>
      total >= 4 && exposedTotal > 0 && unexposedTotal > 0 && outcomeTotal > 0 && noOutcomeTotal > 0;

  bool get isSignificant => hasSufficientSample && pValue < 0.05;

  String get interpretation {
    if (!hasSufficientSample) {
      return 'Amostra insuficiente para teste inferencial (necessário registros nos grupos exposto/não exposto e com/sem desfecho).';
    }
    if (isSignificant) {
      final dir = (prevalenceRatio ?? 1.0) >= 1.0 ? 'maior' : 'menor';
      return 'Associação estatisticamente significativa (p < 0,05): grupo exposto apresentou $dir ocorrência do desfecho.';
    }
    return 'Sem associação estatisticamente significativa ao nível de 5% (p ≥ 0,05) na amostra atual.';
  }
}

class ContinuousCorrelationResult {
  final String xLabel;
  final String yLabel;
  final int sampleSize;
  final double? r;
  final double? rSquared;
  final double? tStatistic;
  final double? pValue;

  const ContinuousCorrelationResult({
    required this.xLabel,
    required this.yLabel,
    required this.sampleSize,
    this.r,
    this.rSquared,
    this.tStatistic,
    this.pValue,
  });

  bool get hasSufficientSample => sampleSize >= 3 && r != null && pValue != null;
  bool get isSignificant => hasSufficientSample && pValue! < 0.05;

  String get strengthLabel {
    if (r == null) return '—';
    final a = r!.abs();
    if (a >= 0.7) return 'Forte';
    if (a >= 0.4) return 'Moderada';
    if (a >= 0.2) return 'Fraca';
    return 'Desprezível';
  }

  String get interpretation {
    if (!hasSufficientSample) {
      return 'Amostra pareada insuficiente (mínimo 3 pacientes com ambas as variáveis preenchidas e variância não nula).';
    }
    final dir = r! >= 0 ? 'positiva (direta)' : 'negativa (inversa)';
    if (isSignificant) {
      return 'Correlação $strengthLabel $dir estatisticamente significativa (r = ${r!.toStringAsFixed(2)}, p < 0,05, n = $sampleSize).';
    }
    return 'Correlação $strengthLabel $dir sem significância estatística ao nível de 5% (r = ${r!.toStringAsFixed(2)}, p = ${pValue!.toStringAsFixed(4)}, n = $sampleSize).';
  }
}

class StatisticalEngine {
  static const List<StatisticalVariableSpec> binaryVariables = [
    // Exposições clínicas e comportamentais
    StatisticalVariableSpec(key: 'hasSugaryDiet', label: 'Dieta açucarada / ultraprocessados', group: 'Exposição'),
    StatisticalVariableSpec(key: 'hasDeleteriousHabit', label: 'Hábitos deletérios / respiração bucal', group: 'Exposição'),
    StatisticalVariableSpec(key: 'hasComorbidity', label: 'Comorbidade sistêmica (qualquer)', group: 'Exposição'),
    StatisticalVariableSpec(key: 'hasHypertension', label: 'Hipertensão / P.A. alterada (≥ 140/90)', group: 'Exposição'),
    StatisticalVariableSpec(key: 'hasDiabetes', label: 'Diabetes', group: 'Exposição'),
    StatisticalVariableSpec(key: 'isSmoker', label: 'Tabagismo (fumante)', group: 'Exposição'),
    StatisticalVariableSpec(key: 'usesAlcohol', label: 'Etilismo / consumo de álcool', group: 'Exposição'),
    StatisticalVariableSpec(key: 'usesContinuousMedication', label: 'Uso de medicação contínua', group: 'Exposição'),
    StatisticalVariableSpec(key: 'hasStressSymptoms', label: 'Sintomas de estresse (Anamnese)', group: 'Exposição'),
    StatisticalVariableSpec(key: 'hasPoorHygiene', label: 'Higiene bucal deficiente / inadequada', group: 'Exposição'),
    StatisticalVariableSpec(key: 'hasAllergy', label: 'Histórico de alergia / anestésicos', group: 'Exposição'),
    StatisticalVariableSpec(key: 'usesProsthesisOrAppliance', label: 'Uso de prótese ou aparelho ortodôntico', group: 'Exposição'),
    StatisticalVariableSpec(key: 'highDtmRisk', label: 'Risco clínico alto (DTM / Oclusal / Cárie)', group: 'Exposição'),

    // Desfechos clínicos
    StatisticalVariableSpec(key: 'hasCaries', label: 'Experiência / atividade de cárie', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasHighCpod', label: 'CPO-D elevado (≥ 4 dentes)', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'highIpv', label: 'IPV elevado (≥ 20%)', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'highIsg', label: 'ISG elevado (≥ 10% — gengivite)', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasPeriodontalPocket', label: 'Bolsa periodontal (PS ≥ 4 mm)', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasSeverePeriodontitis', label: 'Periodontite severa (PS ≥ 6 mm / furca / mob.)', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasToothMobility', label: 'Mobilidade dentária', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasSuppuration', label: 'Supuração periodontal', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasFurcation', label: 'Envolvimento de furca', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasCurrentPain', label: 'Dor odontológica atual (Anamnese)', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasMalocclusion', label: 'Alteração oclusal / má oclusão', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasExtractionOrEndo', label: 'Necessidade de exodontia / endodontia', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasExtraoralFindings', label: 'Alteração no Exame Extraoral', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasIntraoralFindings', label: 'Alteração no Exame Intraoral', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasOdontogramFindings', label: 'Achados adicionais no Odontograma', group: 'Desfecho'),
    StatisticalVariableSpec(key: 'hasDentalAnomaly', label: 'Anomalias dentárias (Odontopediatria)', group: 'Desfecho'),

    // Demográficos
    StatisticalVariableSpec(key: 'isFemale', label: 'Sexo feminino', group: 'Demográfico'),
    StatisticalVariableSpec(key: 'isChildOrTeen', label: 'Faixa pediátrica / adolescente (< 18 anos)', group: 'Demográfico'),
    StatisticalVariableSpec(key: 'isElderly', label: 'Pessoa idosa (≥ 60 anos)', group: 'Demográfico'),

    // Gestão e Fluxo
    StatisticalVariableSpec(key: 'hasMissedAppointment', label: 'Absenteísmo (ao menos 1 falta)', group: 'Gestão'),
    StatisticalVariableSpec(key: 'hasReferral', label: 'Encaminhamento interno registrado', group: 'Gestão'),

    // Qualidade / Cobertura de Fichas
    StatisticalVariableSpec(key: 'hasAnamnese', label: 'Anamnese preenchida', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasOdontogram', label: 'Odontograma preenchido', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasOclusal', label: 'Exame Oclusal preenchido', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasExtraoral', label: 'Exame Extraoral preenchido', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasIntraoral', label: 'Exame Intraoral preenchido', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasPeriograma', label: 'Periograma preenchido', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasEndodontia', label: 'Ficha de Endodontia preenchida', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasPpr', label: 'Ficha de PPR preenchida', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasDtm', label: 'Ficha de DTM preenchida', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasOdontopediatria', label: 'Odontopediatria preenchida', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasTreatmentPlan', label: 'Plano de Tratamento cadastrado', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasEvolution', label: 'Evolução clínica registrada', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasAttachments', label: 'Exames / Fotos anexados', group: 'Qualidade'),
    StatisticalVariableSpec(key: 'hasLgpdConsent', label: 'TCLE / Consentimento LGPD assinado', group: 'Qualidade'),
  ];

  static const List<StatisticalVariableSpec> continuousVariables = [
    StatisticalVariableSpec(key: 'age', label: 'Idade (anos)', group: 'Contínua'),
    StatisticalVariableSpec(key: 'cpod', label: 'Índice CPO-D (dentes)', group: 'Contínua'),
    StatisticalVariableSpec(key: 'ipvPercent', label: 'IPV — Índice de Placa Visível (%)', group: 'Contínua'),
    StatisticalVariableSpec(key: 'isgPercent', label: 'ISG — Índice de Sangramento Gengival (%)', group: 'Contínua'),
    StatisticalVariableSpec(key: 'maxProbingDepthMm', label: 'Profundidade máx. de sondagem (mm)', group: 'Contínua'),
    StatisticalVariableSpec(key: 'bloodPressureReadings', label: 'Aferições de P.A. registradas', group: 'Contínua'),
    StatisticalVariableSpec(key: 'totalAppointments', label: 'Total de agendamentos', group: 'Contínua'),
    StatisticalVariableSpec(key: 'completedProcedures', label: 'Procedimentos concluídos', group: 'Contínua'),
  ];

  static const List<(String title, String exposureKey, String outcomeKey)> presetAssociations = [
    ('Dieta açucarada × Experiência de Cárie', 'hasSugaryDiet', 'hasCaries'),
    ('Dieta açucarada × IPV elevado (≥ 20%)', 'hasSugaryDiet', 'highIpv'),
    ('IPV elevado (≥ 20%) × ISG elevado (≥ 10%)', 'highIpv', 'highIsg'),
    ('Hábitos deletérios × Má Oclusão', 'hasDeleteriousHabit', 'hasMalocclusion'),
    ('Diabetes × Bolsa periodontal (PS ≥ 4 mm)', 'hasDiabetes', 'hasPeriodontalPocket'),
    ('Tabagismo × Bolsa periodontal (PS ≥ 4 mm)', 'isSmoker', 'hasPeriodontalPocket'),
    ('Hipertensão / P.A. alterada × Exodontia / Endodontia', 'hasHypertension', 'hasExtractionOrEndo'),
    ('Comorbidade sistêmica × Exodontia / Endodontia', 'hasComorbidity', 'hasExtractionOrEndo'),
    ('Risco clínico alto (DTM) × Absenteísmo (Falta)', 'highDtmRisk', 'hasMissedAppointment'),
  ];

  static String labelForKey(String key) {
    for (final v in binaryVariables) {
      if (v.key == key) return v.label;
    }
    for (final v in continuousVariables) {
      if (v.key == key) return v.label;
    }
    return key;
  }

  /// Calcula tabela de contingência 2×2, Qui-Quadrado de Pearson (df=1), p-valor exato,
  /// Odds Ratio (com IC 95% de Woolf) e Razão de Prevalência (RP).
  static Contingency2x2Result compute2x2(
    List<Map<String, dynamic>> dataset,
    String exposureKey,
    String outcomeKey,
  ) {
    int a = 0, b = 0, c = 0, d = 0;
    for (final row in dataset) {
      final exp = row[exposureKey] == true;
      final out = row[outcomeKey] == true;
      if (exp && out) {
        a++;
      } else if (exp && !out) {
        b++;
      } else if (!exp && out) {
        c++;
      } else {
        d++;
      }
    }

    final n = a + b + c + d;
    final r1 = a + b;
    final r2 = c + d;
    final c1 = a + c;
    final c2 = b + d;

    double chi2 = 0.0;
    double pVal = 1.0;

    if (n > 0 && r1 > 0 && r2 > 0 && c1 > 0 && c2 > 0) {
      final num = (a * d - b * c).toDouble();
      final denom = (r1 * r2 * c1 * c2).toDouble();
      chi2 = (n * num * num) / denom;
      pVal = _chiSquareDf1PValue(chi2);
    }

    // Odds Ratio e IC 95% (correção de Haldane-Anscombe +0,5 se houver zero em alguma célula)
    double? orVal;
    double? orLow;
    double? orHigh;
    if (r1 > 0 && r2 > 0 && c1 > 0 && c2 > 0) {
      final hasZero = a == 0 || b == 0 || c == 0 || d == 0;
      final aa = hasZero ? a + 0.5 : a.toDouble();
      final bb = hasZero ? b + 0.5 : b.toDouble();
      final cc = hasZero ? c + 0.5 : c.toDouble();
      final dd = hasZero ? d + 0.5 : d.toDouble();
      orVal = (aa * dd) / (bb * cc);
      final se = math.sqrt((1 / aa) + (1 / bb) + (1 / cc) + (1 / dd));
      final logOr = math.log(orVal);
      orLow = math.exp(logOr - 1.96 * se);
      orHigh = math.exp(logOr + 1.96 * se);
    }

    // Razão de Prevalência (RP)
    double? pr;
    if (r1 > 0 && r2 > 0 && c > 0) {
      pr = (a / r1) / (c / r2);
    } else if (r1 > 0 && r2 > 0 && a > 0 && c == 0) {
      pr = ((a + 0.5) / (r1 + 1.0)) / (0.5 / (r2 + 1.0));
    }

    return Contingency2x2Result(
      exposureLabel: labelForKey(exposureKey),
      outcomeLabel: labelForKey(outcomeKey),
      a: a,
      b: b,
      c: c,
      d: d,
      chiSquare: chi2,
      pValue: pVal,
      oddsRatio: orVal,
      oddsRatioCiLow: orLow,
      oddsRatioCiHigh: orHigh,
      prevalenceRatio: pr,
    );
  }

  /// Calcula correlação linear de Pearson (r, R², estatística t e p-valor bicaudal)
  /// entre duas variáveis contínuas do patientDataset (pareando registros não nulos).
  static ContinuousCorrelationResult computePearsonCorrelation(
    List<Map<String, dynamic>> dataset,
    String xKey,
    String yKey,
  ) {
    final xs = <double>[];
    final ys = <double>[];
    for (final row in dataset) {
      final rx = row[xKey];
      final ry = row[yKey];
      if (rx == null || ry == null) continue;
      final vx = rx is num ? rx.toDouble() : double.tryParse(rx.toString());
      final vy = ry is num ? ry.toDouble() : double.tryParse(ry.toString());
      if (vx != null && vy != null && vx.isFinite && vy.isFinite) {
        xs.add(vx);
        ys.add(vy);
      }
    }

    final n = xs.length;
    if (n < 3) {
      return ContinuousCorrelationResult(
        xLabel: labelForKey(xKey),
        yLabel: labelForKey(yKey),
        sampleSize: n,
      );
    }

    final mx = mean(xs);
    final my = mean(ys);
    double sumXY = 0, sumX2 = 0, sumY2 = 0;
    for (int i = 0; i < n; i++) {
      final dx = xs[i] - mx;
      final dy = ys[i] - my;
      sumXY += dx * dy;
      sumX2 += dx * dx;
      sumY2 += dy * dy;
    }

    if (sumX2 <= 1e-12 || sumY2 <= 1e-12) {
      return ContinuousCorrelationResult(
        xLabel: labelForKey(xKey),
        yLabel: labelForKey(yKey),
        sampleSize: n,
      );
    }

    final r = (sumXY / math.sqrt(sumX2 * sumY2)).clamp(-1.0, 1.0);
    final r2 = r * r;
    final df = n - 2;
    double tStat;
    double pVal;
    if (r.abs() >= 1.0 - 1e-12) {
      tStat = double.infinity;
      pVal = 0.0;
    } else {
      tStat = r * math.sqrt(df / (1.0 - r2));
      pVal = _studentTTwoTailedPValue(tStat.abs(), df);
    }

    return ContinuousCorrelationResult(
      xLabel: labelForKey(xKey),
      yLabel: labelForKey(yKey),
      sampleSize: n,
      r: r,
      rSquared: r2,
      tStatistic: tStat.isFinite ? tStat : null,
      pValue: pVal.clamp(0.0, 1.0),
    );
  }

  /// p-valor bicaudal da distribuição t de Student via função beta incompleta regularizada I_x(df/2, 1/2).
  static double _studentTTwoTailedPValue(double absT, int df) {
    if (df <= 0 || absT.isNaN) return 1.0;
    if (absT == 0) return 1.0;
    final x = df / (df + absT * absT);
    return _regularizedIncompleteBeta(x, df / 2.0, 0.5).clamp(0.0, 1.0);
  }

  static double _regularizedIncompleteBeta(double x, double a, double b) {
    if (x <= 0.0) return 0.0;
    if (x >= 1.0) return 1.0;
    final bt = math.exp(
      _logGamma(a + b) - _logGamma(a) - _logGamma(b) + a * math.log(x) + b * math.log(1.0 - x),
    );
    if (x < (a + 1.0) / (a + b + 2.0)) {
      return bt * _betaCf(x, a, b) / a;
    }
    return 1.0 - bt * _betaCf(1.0 - x, b, a) / b;
  }

  static double _betaCf(double x, double a, double b) {
    const maxIter = 200;
    const eps = 3e-7;
    const fpMin = 1e-30;
    final qab = a + b;
    final qap = a + 1.0;
    final qam = a - 1.0;
    double c = 1.0;
    double d = 1.0 - qab * x / qap;
    if (d.abs() < fpMin) d = fpMin;
    d = 1.0 / d;
    double h = d;
    for (int m = 1; m <= maxIter; m++) {
      final m2 = 2 * m;
      double aa = m * (b - m) * x / ((qam + m2) * (a + m2));
      d = 1.0 + aa * d;
      if (d.abs() < fpMin) d = fpMin;
      c = 1.0 + aa / c;
      if (c.abs() < fpMin) c = fpMin;
      d = 1.0 / d;
      h *= d * c;
      aa = -(a + m) * (qab + m) * x / ((a + m2) * (qap + m2));
      d = 1.0 + aa * d;
      if (d.abs() < fpMin) d = fpMin;
      c = 1.0 + aa / c;
      if (c.abs() < fpMin) c = fpMin;
      d = 1.0 / d;
      final del = d * c;
      h *= del;
      if ((del - 1.0).abs() < eps) break;
    }
    return h;
  }

  static double _logGamma(double z) {
    const cof = [
      76.18009172947146,
      -86.50532032941677,
      24.01409824083091,
      -1.231739572450155,
      0.1208650973866179e-2,
      -0.5395239384953e-5,
    ];
    double x = z;
    double y = z;
    double tmp = x + 5.5;
    tmp -= (x + 0.5) * math.log(tmp);
    double ser = 1.000000000190015;
    for (int j = 0; j < cof.length; j++) {
      y += 1.0;
      ser += cof[j] / y;
    }
    return -tmp + math.log(2.5066282746310005 * ser / x);
  }

  /// Para 1 grau de liberdade, P(X² >= x) = erfc(sqrt(x / 2)).
  static double _chiSquareDf1PValue(double chi2) {
    if (chi2 <= 0) return 1.0;
    return _erfc(math.sqrt(chi2 / 2.0)).clamp(0.0, 1.0);
  }

  /// Aproximação de Abramowitz & Stegun (7.1.26) para erfc(x), erro < 1.5e-7.
  static double _erfc(double x) {
    final z = x.abs();
    final t = 1.0 / (1.0 + 0.3275911 * z);
    final poly = t *
        (0.254829592 +
            t *
                (-0.284496736 +
                    t * (1.421413741 + t * (-1.453152027 + t * 1.061405429))));
    final res = poly * math.exp(-z * z);
    return x >= 0 ? res : 2.0 - res;
  }

  static double mean(List<double> values) {
    if (values.isEmpty) return 0.0;
    return values.reduce((a, b) => a + b) / values.length;
  }

  static double median(List<double> values) {
    if (values.isEmpty) return 0.0;
    final sorted = [...values]..sort();
    final mid = sorted.length ~/ 2;
    return sorted.length.isEven
        ? (sorted[mid - 1] + sorted[mid]) / 2.0
        : sorted[mid];
  }

  static double stdDev(List<double> values) {
    if (values.length <= 1) return 0.0;
    final avg = mean(values);
    final sumSq = values.fold<double>(0.0, (acc, v) => acc + math.pow(v - avg, 2));
    return math.sqrt(sumSq / (values.length - 1));
  }

  /// Exporta base de pacientes anonimizada (sem nome, CPF ou telefone) em CSV UTF-8 com BOM
  /// pronto para Excel, R, Python, SPSS e Jamovi.
  static Future<File> exportAnonymizedCsv(List<Map<String, dynamic>> dataset) async {
    const columns = [
      'code',
      'age',
      'ageGroup',
      'gender',
      'city',
      'cpod',
      'hasHighCpod',
      'hasCaries',
      'hasExtractionOrEndo',
      'hasComorbidity',
      'hasHypertension',
      'hasDiabetes',
      'isSmoker',
      'usesAlcohol',
      'usesContinuousMedication',
      'hasStressSymptoms',
      'hasPoorHygiene',
      'hasCurrentPain',
      'usesProsthesisOrAppliance',
      'hasAllergy',
      'hasSugaryDiet',
      'hasDeleteriousHabit',
      'hasMalocclusion',
      'ipvPercent',
      'isgPercent',
      'highIpv',
      'highIsg',
      'maxProbingDepthMm',
      'hasPeriodontalPocket',
      'hasSeverePeriodontitis',
      'hasToothMobility',
      'hasSuppuration',
      'hasFurcation',
      'highDtmRisk',
      'hasExtraoralFindings',
      'hasIntraoralFindings',
      'hasOdontogramFindings',
      'hasDentalAnomaly',
      'hasMissedAppointment',
      'totalAppointments',
      'completedProcedures',
      'bloodPressureReadings',
      'attachmentsCount',
      'referralsCount',
      'isFemale',
      'isChildOrTeen',
      'isElderly',
      'hasAnamnese',
      'hasOdontogram',
      'hasOclusal',
      'hasExtraoral',
      'hasIntraoral',
      'hasPeriograma',
      'hasEndodontia',
      'hasPpr',
      'hasDtm',
      'hasOdontopediatria',
      'hasTreatmentPlan',
      'hasEvolution',
      'hasAttachments',
      'hasReferral',
      'hasLgpdConsent',
    ];

    if (kIsWeb) {
      throw UnsupportedError(
        'Exportação local de arquivo CSV está disponível apenas nos computadores da clínica.',
      );
    }
    OfflinePolicy.ensureLocalExportAllowed();

    String escapeCsv(dynamic val) {
      if (val == null) return '';
      if (val is bool) return val ? '1' : '0';
      var s = val.toString().replaceAll('\r', ' ').replaceAll('\n', ' ');
      if (s.isNotEmpty) {
        final first = s[0];
        if (first == '=' || first == '+' || first == '-' || first == '@' || first == '\t') {
          s = "'$s";
        }
      }
      final escaped = s.replaceAll('"', '""');
      if (escaped.contains(';') ||
          escaped.contains(',') ||
          escaped.contains('"') ||
          escaped.contains('\n')) {
        return '"$escaped"';
      }
      return escaped;
    }

    final buffer = StringBuffer('\uFEFF'); // UTF-8 BOM para Excel pt-BR
    buffer.writeln(columns.join(';'));
    for (final row in dataset) {
      buffer.writeln(columns.map((c) => escapeCsv(row[c])).join(';'));
    }

    final dir = await getApplicationDocumentsDirectory();
    final stamp = DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
    final file = File('${dir.path}/estudo_estatistico_anonimizado_$stamp.csv');
    await file.writeAsString(buffer.toString());
    return file;
  }

  /// Gera relatório executivo em PDF consolidando os 5 grupos de estudos estatísticos.
  static Future<File> exportStatisticalSummaryPdf(Map<String, dynamic> payload) async {
    if (kIsWeb) {
      throw UnsupportedError(
        'Exportação local de arquivo PDF está disponível apenas nos computadores da clínica.',
      );
    }
    OfflinePolicy.ensureLocalExportAllowed();
    final doc = await PdfFontHelper.createDocument();
    final epi = _asMap(payload['epidemiological']);
    final odo = _asMap(epi['odontogram']);
    final ped = _asMap(epi['pediatric']);
    final comorbidities = _asMap(epi['comorbidities']);
    final odoAdditional = _asMap(odo['additionalFindings']);
    final occlusalFindings = _asMap(epi['occlusalFindings']);
    final bpStats = _asMap(epi['bloodPressureStats']);
    final bpReadingsTotal = epi['bloodPressureReadingsTotal'] ?? 0;
    final anamProfile = _asMap(epi['anamneseProfile']);
    final extraoralFindings = _asMap(epi['extraoralFindings']);
    final intraoral = _asMap(epi['intraoral']);
    final perio = _asMap(epi['periodontal']);
    final endo = _asMap(epi['endodontia']);
    final ppr = _asMap(epi['ppr']);
    final dtmDetails = _asMap(epi['dtmDetails']);
    final lon = _asMap(payload['longitudinal']);
    final plans = _asMap(lon['treatmentPlans']);
    final rxCert = _asMap(lon['prescriptionsAndCertificates']);
    final mgmt = _asMap(payload['management']);
    final timing = _asMap(mgmt['timing']);
    final referrals = _asMap(mgmt['referrals']);
    final qual = _asMap(payload['quality']);
    final completeness = _asMap(qual['completeness']);
    final oclusalComp = _asMap(completeness['oclusal']);
    final gov = _asMap(qual['governance']);
    final lgpd = _asMap(qual['lgpd']);
    final attach = _asMap(qual['attachments']);
    final audit = _asMap(qual['audit']);
    final dataset = _asListOfMaps(payload['patientDataset']);

    String formatTopMap(Map<String, dynamic> map, {int limit = 8}) {
      if (map.isEmpty) return 'Nenhum registro';
      final entries = map.entries
          .map((e) => MapEntry(e.key, (e.value is num) ? (e.value as num).toInt() : int.tryParse('${e.value}') ?? 0))
          .where((e) => e.value > 0)
          .toList()
        ..sort((a, b) => b.value.compareTo(a.value));
      if (entries.isEmpty) return 'Nenhum registro';
      return entries.take(limit).map((e) => '${e.key} (${e.value})').join(' • ');
    }

    final primary = PdfColor.fromHex('#006494');
    final nowStr = DateFormat('dd/MM/yyyy HH:mm').format(DateTime.now());

    final assocRows = presetAssociations.map((preset) {
      final res = compute2x2(dataset, preset.$2, preset.$3);
      return [
        preset.$1.replaceAll('≥', '>=').replaceAll('≤', '<='),
        '${res.a}/${res.exposedTotal} (${res.exposedRate.toStringAsFixed(1)}%)',
        '${res.c}/${res.unexposedTotal} (${res.unexposedRate.toStringAsFixed(1)}%)',
        res.hasSufficientSample ? res.chiSquare.toStringAsFixed(2) : '-',
        res.hasSufficientSample ? res.pValue.toStringAsFixed(4) : '-',
        res.oddsRatio != null ? res.oddsRatio!.toStringAsFixed(2) : '-',
      ];
    }).toList();

    doc.addPage(
      pw.MultiPage(
        maxPages: 200,
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(24),
        build: (context) => [
          pw.Container(
            padding: const pw.EdgeInsets.all(14),
            decoration: pw.BoxDecoration(
              color: primary,
              borderRadius: pw.BorderRadius.circular(6),
            ),
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text(
                  'SIGODONTO UFMA — PAINEL ESTATÍSTICO DE ESTUDOS CLÍNICOS',
                  style: pw.TextStyle(color: PdfColors.white, fontSize: 13, fontWeight: pw.FontWeight.bold),
                ),
                pw.SizedBox(height: 4),
                pw.Text(
                  'Gerado em $nowStr • Fonte: ${payload['source'] ?? 'local'} • N = ${epi['totalPatients'] ?? 0} paciente(s)',
                  style: const pw.TextStyle(color: PdfColors.white, fontSize: 9),
                ),
              ],
            ),
          ),
          pw.SizedBox(height: 14),
          pw.Text('1. Estudo Epidemiológico Descritivo', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: primary)),
          pw.SizedBox(height: 4),
          pw.Text(
            'Pacientes: ${epi['totalPatients'] ?? 0} | Idade média: ${epi['averageAge'] ?? 0} ± ${epi['stdDevAge'] ?? 0} anos (mediana ${epi['medianAge'] ?? 0}) | CPO-D médio (OMS): ${odo['cpodMean'] ?? 0} | IPV médio: ${ped['ipvMean'] ?? 0}% | ISG médio: ${ped['isgMean'] ?? 0}% | Aferições de P.A.: $bpReadingsTotal (média ${bpStats['avgSystolic'] ?? 0}/${bpStats['avgDiastolic'] ?? 0} mmHg)',
            style: const pw.TextStyle(fontSize: 9),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            'Comorbidades / Hábitos: ${formatTopMap(comorbidities, limit: 10)}',
            style: const pw.TextStyle(fontSize: 8.5),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            'Perfil Anamnese: Medicação contínua (${anamProfile['usesContinuousMedication'] ?? 0}) • Dor atual (${anamProfile['hasCurrentPain'] ?? 0}, média ${anamProfile['avgPainIntensity'] ?? 0}/10) • Estresse (${anamProfile['hasStressSymptoms'] ?? 0}) • Tratamento médico (${anamProfile['underMedicalTreatment'] ?? 0})',
            style: const pw.TextStyle(fontSize: 8.5),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            'Exame Extraoral: ${formatTopMap(extraoralFindings)} | Intraoral (Moles): ${formatTopMap(_asMap(intraoral['softTissue']))} | Intraoral (Dentais): ${formatTopMap(_asMap(intraoral['dental']))}',
            style: const pw.TextStyle(fontSize: 8.5),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            'Periograma (${perio['evaluatedPatients'] ?? 0} aval.): PS média ${perio['avgProbingDepthMm'] ?? 0} mm • NIC médio ${perio['avgClinicalAttachmentLossMm'] ?? 0} mm • Bolsas >= 4mm: ${perio['patientsWithPockets4mm'] ?? 0} • Bolsas >= 6mm: ${perio['patientsWithPockets6mm'] ?? 0} • Mobilidade: ${perio['patientsWithMobility'] ?? 0} • Furca: ${perio['patientsWithFurcation'] ?? 0}',
            style: const pw.TextStyle(fontSize: 8.5),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            'Endodontia (${endo['evaluatedPatients'] ?? 0} aval.): Canais (${endo['totalCanalsTreated'] ?? 0}) • Intervenções (${endo['totalInterventions'] ?? 0}) • Pulpar: ${formatTopMap(_asMap(endo['pulparDiagnoses']), limit: 5)} | PPR (${ppr['evaluatedPatients'] ?? 0} aval.): ${formatTopMap(_asMap(ppr['kennedyClasses']), limit: 5)}',
            style: const pw.TextStyle(fontSize: 8.5),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            'Achados Adicionais do Odontograma: ${formatTopMap(odoAdditional)} | Exame Oclusal: ${formatTopMap(occlusalFindings)} | DTM Tratamentos: ${dtmDetails['totalTreatments'] ?? 0}',
            style: const pw.TextStyle(fontSize: 8.5),
          ),
          pw.SizedBox(height: 2),
          pw.Text(
            'Odontopediatria — Anomalias: ${formatTopMap(_asMap(ped['dentalAnomalies']))} | RX: ${formatTopMap(_asMap(ped['radiographicFindings']))} | Invasivos: ${formatTopMap(_asMap(ped['invasiveProcedures']))}',
            style: const pw.TextStyle(fontSize: 8.5),
          ),
          pw.SizedBox(height: 12),
          pw.Text('2. Estudos Analíticos de Associação (2×2)', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: primary)),
          pw.SizedBox(height: 6),
          pw.TableHelper.fromTextArray(
            headerStyle: pw.TextStyle(color: PdfColors.white, fontSize: 8, fontWeight: pw.FontWeight.bold),
            headerDecoration: pw.BoxDecoration(color: primary),
            cellStyle: const pw.TextStyle(fontSize: 8),
            headers: const ['Hipótese', 'Expostos', 'Não Expostos', 'Chi²', 'p-valor', 'OR'],
            data: assocRows,
          ),
          pw.SizedBox(height: 12),
          pw.Text('3. Estudo Longitudinal e Efetividade Clínica', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: primary)),
          pw.SizedBox(height: 4),
          pw.Text(
            'Planos de Tratamento: ${plans['totalPlans'] ?? 0} (Concluídos: ${plans['completedPlans'] ?? 0} • ${plans['completionRate'] ?? 0}%) | Tempo médio conclusão: ${plans['avgDaysToComplete'] ?? 0} dias | Receitas: ${rxCert['totalPrescriptions'] ?? 0} | Atestados: ${rxCert['totalCertificates'] ?? 0} (média ${rxCert['avgRestDays'] ?? 0} dias)',
            style: const pw.TextStyle(fontSize: 9),
          ),
          pw.SizedBox(height: 12),
          pw.Text('4. Gestão, Produtividade e Fluxo Assistencial', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: primary)),
          pw.SizedBox(height: 4),
          pw.Text(
            'Agendamentos: ${mgmt['totalAppointments'] ?? 0} | Concluídos: ${mgmt['completionRate'] ?? 0}% | Absenteísmo (Faltas): ${mgmt['absenteeismRate'] ?? 0}% | Espera média: ${timing['avgWaitMinutes'] ?? 0} min | Duração média: ${timing['avgDurationMinutes'] ?? 0} min | Encaminhamentos: ${referrals['totalReferrals'] ?? 0} (${referrals['patientsReferred'] ?? 0} pac.)',
            style: const pw.TextStyle(fontSize: 9),
          ),
          pw.SizedBox(height: 12),
          pw.Text('5. Qualidade do Prontuário, Anexos, Auditoria e LGPD', style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold, color: primary)),
          pw.SizedBox(height: 4),
          pw.Text(
            'Evoluções assinadas: ${gov['signedEvolutions'] ?? 0}/${gov['totalEvolutions'] ?? 0} (${gov['signedRate'] ?? 0}%) | Pendentes: ${gov['pendingSignatures'] ?? 0} | Exame Oclusal: ${oclusalComp['count'] ?? 0} (${oclusalComp['percent'] ?? 0}%) | Anexos: ${attach['totalFiles'] ?? 0} (${attach['patientsWithFiles'] ?? 0} pac.) | Logs Auditoria: ${audit['totalChangeLogs'] ?? 0} | Adesão TCLE/LGPD: ${lgpd['adherenceRate'] ?? 0}%',
            style: const pw.TextStyle(fontSize: 9),
          ),
        ],
      ),
    );

    final dir = await getApplicationDocumentsDirectory();
    final stamp = DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
    final file = File('${dir.path}/relatorio_estatistico_$stamp.pdf');
    await file.writeAsBytes(await doc.save());
    return file;
  }

  static Map<String, dynamic> _asMap(dynamic v) =>
      v is Map ? Map<String, dynamic>.from(v) : const <String, dynamic>{};

  static List<Map<String, dynamic>> _asListOfMaps(dynamic v) {
    if (v is! List) return const [];
    return v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList();
  }
}
