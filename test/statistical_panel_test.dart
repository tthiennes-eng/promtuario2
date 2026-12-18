import 'dart:convert';
import 'package:drift/drift.dart' show Value;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/database/local_database.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/storage_service.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';
import 'package:promt/features/dashboard/domain/services/statistical_engine.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/statistical_studies_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/widgets/statistical_panel_widget.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';

class _FakeClinicsNotifier extends ClinicsViewModel {
  _FakeClinicsNotifier(super.ref, List<Clinic> clinics) {
    state = AsyncValue.data(clinics);
  }

  @override
  Future<void> refresh() async {}
}

Map<String, dynamic> _samplePayload() {
  final dataset = <Map<String, dynamic>>[
    // 10 expostos com cárie (a=10), 2 expostos sem cárie (b=2)
    for (int i = 0; i < 10; i++)
      {
        'code': 'P00$i',
        'age': 8,
        'hasSugaryDiet': true,
        'hasCaries': true,
        'hasDeleteriousHabit': true,
        'hasMalocclusion': true,
        'hasComorbidity': false,
        'hasExtractionOrEndo': false,
        'highDtmRisk': false,
        'hasMissedAppointment': false,
        'highIpv': true,
        'hasAnamnese': true,
        'hasOdontogram': true,
        'hasLgpdConsent': true,
      },
    for (int i = 0; i < 2; i++)
      {
        'code': 'P01$i',
        'age': 9,
        'hasSugaryDiet': true,
        'hasCaries': false,
        'hasDeleteriousHabit': false,
        'hasMalocclusion': false,
        'hasComorbidity': true,
        'hasExtractionOrEndo': true,
        'highDtmRisk': true,
        'hasMissedAppointment': true,
        'highIpv': false,
        'hasAnamnese': true,
        'hasOdontogram': true,
        'hasLgpdConsent': true,
      },
    // 2 não expostos com cárie (c=2), 10 não expostos sem cárie (d=10)
    for (int i = 0; i < 2; i++)
      {
        'code': 'P02$i',
        'age': 10,
        'hasSugaryDiet': false,
        'hasCaries': true,
        'hasDeleteriousHabit': false,
        'hasMalocclusion': false,
        'hasComorbidity': true,
        'hasExtractionOrEndo': true,
        'highDtmRisk': false,
        'hasMissedAppointment': false,
        'highIpv': false,
        'hasAnamnese': true,
        'hasOdontogram': true,
        'hasLgpdConsent': false,
      },
    for (int i = 0; i < 10; i++)
      {
        'code': 'P03$i',
        'age': 11,
        'hasSugaryDiet': false,
        'hasCaries': false,
        'hasDeleteriousHabit': false,
        'hasMalocclusion': false,
        'hasComorbidity': false,
        'hasExtractionOrEndo': false,
        'highDtmRisk': false,
        'hasMissedAppointment': false,
        'highIpv': false,
        'hasAnamnese': true,
        'hasOdontogram': false,
        'hasLgpdConsent': true,
      },
  ];

  return {
    'source': 'postgresql',
    'epidemiological': {
      'totalPatients': 24,
      'averageAge': 9.5,
      'medianAge': 9.5,
      'stdDevAge': 1.2,
      'ageGroups': {'6-11 anos': 24},
      'genderDistribution': {'Masculino': 12, 'Feminino': 12},
      'cityDistribution': {'São Luís': 20, 'Paço do Lumiar': 4},
      'odontogram': {
        'evaluatedPatients': 14,
        'cpodMean': 3.2,
        'cpodMedian': 3.0,
        'conditions': {'Decayed': 15, 'Restored': 8, 'Missing': 2},
        'topAffectedTeeth': [
          {'tooth': 16, 'count': 6},
          {'tooth': 55, 'count': 5},
        ],
      },
      'comorbidities': {'Alergias': 4, 'Respiração Bucal': 5},
      'dtmRisks': {
        'carie': {'baixo': 4, 'moderado': 3, 'alto': 2},
        'oclusal': {'baixo': 5, 'moderado': 2, 'alto': 2},
        'dtm': {'baixo': 6, 'moderado': 1, 'alto': 2},
      },
      'pediatric': {
        'evaluatedSheets': 12,
        'ipvMean': 34.5,
        'ipvMedian': 30.0,
        'isgMean': 18.0,
        'isgMedian': 15.0,
        'angleOcclusion': {'Classe I': 7, 'Classe II': 3},
        'facialProfile': {'(1) Reto': 6, '(3) Convexo': 4},
        'cariesProfile': {'Com experiência de Cárie — Com atividade': 6},
      },
    },
    'longitudinal': {
      'ipvEvolution': {'pairedPatients': 5, 'meanV1': 42.0, 'meanLatest': 21.0, 'delta': -21.0},
      'isgEvolution': {'pairedPatients': 5, 'meanV1': 24.0, 'meanLatest': 10.0, 'delta': -14.0},
      'treatmentPlans': {
        'totalPlans': 10,
        'approvedPlans': 8,
        'completedPlans': 6,
        'completionRate': 60.0,
        'avgDaysToComplete': 28.5,
        'procedures': [
          {'procedure': 'Restauração de Resina', 'total': 12, 'completed': 9, 'inProgress': 2, 'pending': 1, 'cancelled': 0},
        ],
      },
      'prescriptionsAndCertificates': {
        'totalPrescriptions': 7,
        'topMedications': [{'name': 'Amoxicilina 500mg', 'count': 4}],
        'totalCertificates': 3,
        'avgRestDays': 2.0,
        'topCids': [{'cid': 'K02', 'count': 2}],
      },
      'monthlyTrend': [
        {'month': '11/2026', 'appointments': 20, 'completed': 15, 'missed': 3, 'evolutions': 14, 'proceduresCompleted': 10},
      ],
    },
    'management': {
      'totalAppointments': 20,
      'completedAppointments': 15,
      'missedAppointments': 3,
      'cancelledAppointments': 2,
      'absenteeismRate': 15.0,
      'completionRate': 75.0,
      'absenteeismByClinic': [
        {'clinic': 'Clinica I', 'total': 12, 'completed': 9, 'missed': 2, 'cancelled': 1, 'absenteeismRate': 16.7},
      ],
      'absenteeismByWeekday': [
        {'day': 'Seg', 'total': 5, 'missed': 1, 'rate': 20.0},
      ],
      'absenteeismByPeriod': [
        {'period': 'Manhã (07h–12h)', 'total': 12, 'missed': 2, 'rate': 16.7},
      ],
      'timing': {'avgWaitMinutes': 14.5, 'avgDelayMinutes': 6.0, 'avgDurationMinutes': 48.0, 'samples': 10},
      'productivityByStudent': [{'name': 'Dupla A', 'evolutions': 9, 'signed': 8}],
      'productivityByProfessor': [{'name': 'Prof. Carlos', 'evolutions': 12, 'signed': 11}],
      'waitList': {'total': 4, 'pending': 2, 'resolved': 2, 'avgWaitDays': 5.5},
    },
    'quality': {
      'completeness': {
        'anamnese': {'count': 24, 'percent': 100.0},
        'odontograma': {'count': 14, 'percent': 58.3},
        'planoTratamento': {'count': 10, 'percent': 41.7},
        'evolucao': {'count': 14, 'percent': 58.3},
        'tcleLgpd': {'count': 22, 'percent': 91.7},
        'odontopediatria': {'count': 12, 'percent': 50.0},
      },
      'governance': {
        'totalEvolutions': 14,
        'signedEvolutions': 12,
        'pendingSignatures': 2,
        'signedRate': 85.7,
        'avgHoursToSign': 3.2,
      },
      'lgpd': {'adherentPatients': 22, 'totalPatients': 24, 'adherenceRate': 91.7},
    },
    'patientDataset': dataset,
  };
}

void main() {
  test('StatisticalEngine computes exact 2x2 Chi-Square, p-value, Odds Ratio and Prevalence Ratio', () {
    final dataset = (_samplePayload()['patientDataset'] as List).cast<Map<String, dynamic>>();
    final result = StatisticalEngine.compute2x2(dataset, 'hasSugaryDiet', 'hasCaries');

    // a=10, b=2, c=2, d=10 => n=24, chi2 = 24*(100-4)^2/(12*12*12*12) = 10.6667, OR = 25.0, RP = 5.0
    expect(result.a, 10);
    expect(result.b, 2);
    expect(result.c, 2);
    expect(result.d, 10);
    expect(result.chiSquare, closeTo(10.6667, 0.01));
    expect(result.pValue, lessThan(0.01));
    expect(result.isSignificant, isTrue);
    expect(result.oddsRatio, closeTo(25.0, 0.01));
    expect(result.prevalenceRatio, closeTo(5.0, 0.01));

    expect(StatisticalEngine.mean([10, 20, 30]), closeTo(20.0, 0.001));
    expect(StatisticalEngine.median([10, 20, 30, 40]), closeTo(25.0, 0.001));
    expect(StatisticalEngine.stdDev([10, 20, 30]), closeTo(10.0, 0.001));
  });

  testWidgets('StatisticalPanelWidget renders and navigates through all 5 study tabs', (tester) async {
    tester.view.physicalSize = const Size(1280, 900);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(() => tester.view.resetPhysicalSize());

    final payload = _samplePayload();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          statisticalStudiesProvider.overrideWith((ref) async => payload),
          clinicsViewModelProvider.overrideWith(
            (ref) => _FakeClinicsNotifier(ref, [Clinic(id: 'c1', name: 'Clinica I')]),
          ),
        ],
        child: const MaterialApp(
          home: Scaffold(
            body: SingleChildScrollView(
              padding: EdgeInsets.all(16),
              child: StatisticalPanelWidget(),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    // Aba 1: Epidemiológico
    expect(find.text('Painel Estatístico de Estudos Clínicos'), findsOneWidget);
    expect(find.text('Distribuição por Faixa Etária'), findsOneWidget);
    expect(find.text('Achados Adicionais do Odontograma'), findsOneWidget);
    expect(find.text('Alterações no Exame Oclusal'), findsOneWidget);
    expect(find.text('Avaliação de Risco Clínico (Ficha DTM)'), findsOneWidget);

    // Aba 2: Associações (2x2)
    await tester.tap(find.text('2. Associações (2×2)'));
    await tester.pumpAndSettle();
    expect(find.text('Tabela 2×2 (N = 24)'), findsOneWidget);
    expect(find.text('Significativo (p < 0,05)'), findsOneWidget);

    // Aba 3: Longitudinal
    await tester.tap(find.text('3. Longitudinal'));
    await tester.pumpAndSettle();
    expect(find.text('Série Temporal Mensal — Últimos 6 Meses'), findsOneWidget);
    expect(find.text('Restauração de Resina'), findsOneWidget);

    // Aba 4: Gestão e Fluxo
    await tester.tap(find.text('4. Gestão e Fluxo'));
    await tester.pumpAndSettle();
    expect(find.text('Absenteísmo e Volume por Clínica'), findsOneWidget);
    expect(find.text('Clinica I'), findsOneWidget);

    // Aba 5: Qualidade e LGPD
    await tester.ensureVisible(find.text('5. Qualidade e LGPD'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('5. Qualidade e LGPD'));
    await tester.pumpAndSettle();
    expect(find.text('Completude do Prontuário por Ficha Clínica (% de Pacientes)'), findsOneWidget);
    expect(find.text('91.7%'), findsAtLeastNWidgets(1));
  });

  test('StatisticalStudiesRepository aggregates Periograma IPV/ISG, new Anamnese diseases/afericoes, Exame Oclusal and Odontograma findings', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    const pid = '11111111-1111-4111-8111-111111111111';
    await db.into(db.patientsLocal).insert(
      PatientsLocalCompanion.insert(
        id: pid,
        fullName: 'Paciente Teste Estatística',
        cpf: '12345678901',
        birthDate: DateTime(1990, 5, 10),
        gender: const Value('F'),
        city: const Value('São Luís'),
        createdAt: DateTime(2026, 1, 1),
      ),
    );

    // Periograma com 1 dente avaliado (6 sítios: 3 com placa = 50% IPV, 2 com sangramento = 33.3% ISG) e 1 dente não avaliado
    final periogramaJson = jsonEncode({
      'dentes': [
        {
          'toothNumber': 16,
          'mobilidade': 0,
          'furca': 'N/A',
          'pontos': [
            {'profundidade': 3, 'recessao': 0, 'placa': true, 'sangramento': true, 'supuracao': false},
            {'profundidade': 3, 'recessao': 0, 'placa': true, 'sangramento': true, 'supuracao': false},
            {'profundidade': 2, 'recessao': 0, 'placa': true, 'sangramento': false, 'supuracao': false},
            {'profundidade': 2, 'recessao': 0, 'placa': false, 'sangramento': false, 'supuracao': false},
            {'profundidade': 2, 'recessao': 0, 'placa': false, 'sangramento': false, 'supuracao': false},
            {'profundidade': 2, 'recessao': 0, 'placa': false, 'sangramento': false, 'supuracao': false},
          ],
        },
        {
          'toothNumber': 17,
          'mobilidade': 0,
          'furca': 'N/A',
          'pontos': List.generate(
            6,
            (_) => {'profundidade': 0, 'recessao': 0, 'placa': false, 'sangramento': false, 'supuracao': false},
          ),
        },
      ],
    });

    final anamneseJson = jsonEncode({
      'sistemico': {
        'hiv': {'sim': true, 'resultado': 'Reagente'},
        'hepatite': {'sim': true, 'resultado': 'Positivo'},
        'tuberculoseHanseniase': {'sim': true},
        'pressao': {
          'sim': true,
          'usaMeds': true,
          'afericoes': [
            {'qual': '130/85', 'pulso': '76', 'data': '10/12/2026', 'hora': '09:00'},
            {'qual': '140/90', 'pulso': '80', 'data': '12/12/2026', 'hora': '10:30'},
          ],
        },
      },
      'tabagismo': {'fumante': true},
    });

    final oclusalJson = jsonEncode({
      'curvaSpee': 'alterada',
      'mordidaCruzada': 'posterior',
      'contatoPrematuro': 'sim',
    });

    final odoNotesJson = jsonEncode({
      'abfracoes': 'Dentes 14 e 24',
      'mobilidade': 'Dente 31 grau I',
    });

    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'peri_$pid',
        dataJson: periogramaJson,
        lastUpdated: DateTime.now(),
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_anamnese_$pid',
        dataJson: anamneseJson,
        lastUpdated: DateTime.now(),
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_oclusal_$pid',
        dataJson: oclusalJson,
        lastUpdated: DateTime.now(),
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_odontograma_dentes_$pid',
        dataJson: odoNotesJson,
        lastUpdated: DateTime.now(),
      ),
    );

    final api = ApiClient(StorageService(), '127.0.0.1:1'); // Força fallback SQLite local
    final repo = StatisticalStudiesRepository(api, db);
    final payload = await repo.getStatisticalStudies();

    final epi = payload['epidemiological'] as Map<String, dynamic>;
    final ped = epi['pediatric'] as Map<String, dynamic>;
    final odo = epi['odontogram'] as Map<String, dynamic>;
    final comorbidities = epi['comorbidities'] as Map<String, dynamic>;
    final occlusalFindings = epi['occlusalFindings'] as Map<String, dynamic>;
    final odoAdditional = odo['additionalFindings'] as Map<String, dynamic>;
    final completeness = (payload['quality'] as Map<String, dynamic>)['completeness'] as Map<String, dynamic>;
    final dataset = (payload['patientDataset'] as List).cast<Map<String, dynamic>>();

    // Periograma IPV = 50.0% e ISG = 33.3%
    expect(ped['ipvMean'], closeTo(50.0, 0.1));
    expect(ped['isgMean'], closeTo(33.3, 0.1));

    // Novas doenças e aferições de PA da Anamnese
    expect(comorbidities['HIV / AIDS'], 1);
    expect(comorbidities['Hepatite'], 1);
    expect(comorbidities['Tuberculose / Hanseníase'], 1);
    expect(comorbidities['Hipertensão / Pressão Arterial'], 1);
    expect(comorbidities['Tabagismo (Fumante)'], 1);
    expect(epi['bloodPressureReadingsTotal'], 2);

    // Exame Oclusal
    expect(occlusalFindings['Curva de Spee Alterada'], 1);
    expect(occlusalFindings['Mordida Cruzada'], 1);
    expect(occlusalFindings['Contato Prematuro'], 1);
    expect((completeness['oclusal'] as Map)['count'], 1);

    // Odontograma campos adicionais
    expect(odoAdditional['Abfrações'], 1);
    expect(odoAdditional['Mobilidade'], 1);

    // Dataset anonimizado (CSV)
    expect(dataset.length, 1);
    expect(dataset.first['ipvPercent'], closeTo(50.0, 0.1));
    expect(dataset.first['isgPercent'], closeTo(33.3, 0.1));
    expect(dataset.first['hasOclusal'], isTrue);
    expect(dataset.first['hasOdontogramFindings'], isTrue);
    expect(dataset.first['hasMalocclusion'], isTrue);
    expect(dataset.first['bloodPressureReadings'], 2);
  });

  test('Fixes BP false positive, WHO per-tooth CPO-D, comorbidity deduplication, period filter and integrates all clinical sheets & local modules', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);

    const pid1 = '22222222-2222-4222-8222-222222222221';
    const pid2 = '22222222-2222-4222-8222-222222222222';
    final now = DateTime(2026, 12, 15, 10, 0);
    final oldDate = DateTime(2025, 1, 10, 10, 0);

    await db.into(db.patientsLocal).insert(
      PatientsLocalCompanion.insert(
        id: pid1,
        fullName: 'Paciente Completo Recente',
        cpf: '11122233344',
        birthDate: DateTime(1985, 6, 1),
        gender: const Value('M'),
        city: const Value('São Luís'),
        createdAt: now,
      ),
    );
    await db.into(db.patientsLocal).insert(
      PatientsLocalCompanion.insert(
        id: pid2,
        fullName: 'Paciente Antigo Fora Periodo',
        cpf: '55566677788',
        birthDate: DateTime(1995, 3, 1),
        gender: const Value('F'),
        city: const Value('Imperatriz'),
        createdAt: oldDate,
      ),
    );

    // 1) Anamnese com P.A. normal (120/80) e sim=false -> NÃO deve marcar Hipertensão nem Comorbidade
    //    além de Alergia + Respiração Bucal + Medicação + Dor + Estresse + Higiene deficiente
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_anamnese_$pid1',
        dataJson: jsonEncode({
          'usaMedicamentos': true,
          'medicamentosAtuais': 'Losartana',
          'tratamentoMedico': {'sim': true},
          'sistemico': {
            'alergia': {'sim': true, 'qual': 'Dipirona'},
            'pressao': {
              'sim': false,
              'usaMeds': false,
              'tipoPressao': 'Normal',
              'afericoes': [
                {'qual': '120/80', 'pulso': '72', 'data': '15/12/2026', 'hora': '09:00'},
              ],
            },
          },
          'habitosBucais': {'respiradorBucal': true},
          'estresse': {'sintomas': ['Taquicardia', 'Sono conturbado']},
          'dentalGengival': {'sangraFacil': true, 'halitose': true},
          'fatoresRetentivosPlaca': ['Cálculo supragengival'],
          'higiene': {'condicaoClinica4': 'Deficiente', 'usaFio': false},
          'aparelhoProtese': {'usaProtese': true},
          'dor': 'Presente',
          'dorIntensidadeEscala': '7',
          'dorTipos': ['Pulsátil'],
        }),
        lastUpdated: now,
      ),
    );

    // 2) Odontograma com múltiplas faces no mesmo dente 36 (Decayed Oclusal + Decayed Mesial + Restored Distal)
    //    e dente 16 Extracted -> CPO-D OMS deve ser EXATAMENTE 2 (não 4!)
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: pid1,
        dataJson: jsonEncode({
          'teeth': [
            {'toothNumber': 36, 'condition': 'decayed', 'surfaces': ['occlusal']},
            {'toothNumber': 36, 'condition': 'decayed', 'surfaces': ['mesial']},
            {'toothNumber': 36, 'condition': 'restored', 'surfaces': ['distal']},
            {'toothNumber': 16, 'condition': 'extracted', 'surfaces': ['root']},
          ],
        }),
        lastUpdated: now,
      ),
    );

    // 3) Extraoral + Intraoral
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_extraoral_$pid1',
        dataJson: jsonEncode({'Assimetria facial': true, 'Fístula Cutânea': false}),
        lastUpdated: now,
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_intraoral_$pid1',
        dataJson: jsonEncode({
          'moles': {'Ulceração': true, 'Bolsa Periodontal': true},
          'profundidade': '5',
          'dentais': {'Cárie': true, 'Exposição Pulpar Aparente': true},
        }),
        lastUpdated: now,
      ),
    );

    // 4) Endodontia + PPR + DTM + Periograma + Odontopediatria (com alergia e respiração bucal repetidas!)
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_$pid1',
        dataJson: jsonEncode({
          'vitalidade': {'suspeitoPositivo': true, 'percussaoVPositiva': true},
          'radiografico': {
            'periapice': {'Rarefação Difusa': true},
          },
          'diagnostico': {
            'pulpar': ['Necrose Pulpar'],
            'periapical': ['Periodontite Apical Crônica'],
            'indicado': ['Necropulpectomia'],
          },
          'canais': [
            {'canal': 'MV', 'crd': '20'},
            {'canal': 'ML', 'crd': '19'},
          ],
          'historico': [
            {'intervencao': 'Acesso e odontometria'},
          ],
        }),
        lastUpdated: now,
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_ppr_$pid1',
        dataJson: jsonEncode({
          'maxila': true,
          'mandibula': false,
          'classificacaoKennedy': 'Classe I',
          'retentoresDiretos': [
            {'dente': '13', 'apoio': 'Cíngulo', 'grampos': 'RPI'},
          ],
          'preparos': {'Nicho': 'Mesial 13'},
        }),
        lastUpdated: now,
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_dtm_$pid1',
        dataJson: jsonEncode({
          'riscoCarie': 'moderado',
          'riscoOclusal': 'alto',
          'riscoDtm': 'alto',
          'corAtual': {'anterior': 'A2'},
          'aposClareamento': {'anterior': 'A1'},
          'tratamentos': [
            {'tratamentoRealizado': 'Placa miorrelaxante'},
          ],
        }),
        lastUpdated: now,
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'peri_$pid1',
        dataJson: jsonEncode({
          'tipo': 'primeiro',
          'dentes': [
            {
              'toothNumber': 26,
              'mobilidade': 2,
              'furca': 'II',
              'pontos': [
                {'profundidade': 6, 'recessao': 1, 'nivelInsercao': 7, 'placa': true, 'sangramento': true, 'supuracao': true},
                {'profundidade': 4, 'recessao': 0, 'nivelInsercao': 4, 'placa': false, 'sangramento': false, 'supuracao': false},
              ],
            },
          ],
        }),
        lastUpdated: now,
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_odontopediatria_$pid1',
        dataJson: jsonEncode({
          't2_q1_instrucao_mae': 'Ensino Médio Completo',
          't4_pn_q3_prematura': '(1) Sim',
          't5_hma_alergia': '(1) Sim', // duplicata da Anamnese -> deve contar só 1!
          't5_hmat_respiracao': 'Bucal', // duplicata da Anamnese -> deve contar só 1!
          't5_hma_doencas_infancia': ['Asma'],
          't8_clinico_grid': {
            '55': {'O': '3'},
          },
          't8_rx_grid': {
            '55': {'M': '5'},
          },
          't9_hipoplasia_esmalte': '11, 21',
          't10_inv_55': 'Pulpotomia',
        }),
        lastUpdated: now,
      ),
    );

    // 5) Encaminhamentos, Plano de Tratamento concluído (tp_), Receita (rx_), Atestado (cert_), Agendamento com tempos, Anexo e Auditoria
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'endo_encaminhamentos_$pid1',
        dataJson: jsonEncode({
          'registros': [
            {
              'origem': 'Triagem',
              'destino': 'Clínica de Endodontia',
              'especialidade': 'Endodontia',
              'prioridade': 'Urgente',
            },
          ],
        }),
        lastUpdated: now,
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'tp_$pid1',
        dataJson: jsonEncode({
          'id': 'plan-1',
          'patientId': pid1,
          'status': 'completed',
          'createdAt': now.subtract(const Duration(days: 10)).toIso8601String(),
          'items': [
            {'id': 'it-1', 'procedureName': 'Tratamento Endodôntico', 'status': 'completed'},
          ],
        }),
        lastUpdated: now,
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'rx_$pid1',
        dataJson: jsonEncode([
          {
            'id': 'rx-1',
            'patientId': pid1,
            'date': now.toIso8601String(),
            'items': [
              {'medicineName': 'Amoxicilina 500mg', 'dosage': '8/8h', 'instructions': '7 dias'},
            ],
          },
        ]),
        lastUpdated: now,
      ),
    );
    await db.into(db.odontogramLocal).insert(
      OdontogramLocalCompanion.insert(
        patientId: 'cert_$pid1',
        dataJson: jsonEncode([
          {
            'id': 'cert-1',
            'patientId': pid1,
            'date': now.toIso8601String(),
            'daysOfRest': 3,
            'cid': 'K04.1',
          },
        ]),
        lastUpdated: now,
      ),
    );
    await db.into(db.appointmentsLocal).insert(
      AppointmentsLocalCompanion.insert(
        id: 'appt-1',
        patientId: const Value(pid1),
        patientName: 'Paciente Completo Recente',
        startTime: now,
        endTime: now.add(const Duration(minutes: 60)),
        arrivalTime: Value(now.subtract(const Duration(minutes: 10))),
        actualStartTime: Value(now.add(const Duration(minutes: 5))),
        actualEndTime: Value(now.add(const Duration(minutes: 50))),
        status: 'completed',
      ),
    );
    await db.into(db.attachmentsLocal).insert(
      AttachmentsLocalCompanion.insert(
        id: 'att-1',
        patientId: pid1,
        type: 'Radiografia',
        createdAt: now,
      ),
    );
    await db.into(db.auditLocal).insert(
      AuditLocalCompanion.insert(
        resourceId: pid1,
        action: 'UPDATE_PATIENT',
        timestamp: now,
      ),
    );

    final api = ApiClient(StorageService(), '127.0.0.1:1');
    final repo = StatisticalStudiesRepository(api, db);

    // Testa filtro de período (últimos 30 dias em torno de `now`) — pid2 (2025) deve ser excluído!
    final payload = await repo.getStatisticalStudies(
      start: now.subtract(const Duration(days: 30)),
      end: now.add(const Duration(days: 1)),
    );

    final epi = payload['epidemiological'] as Map<String, dynamic>;
    final odo = epi['odontogram'] as Map<String, dynamic>;
    final ped = epi['pediatric'] as Map<String, dynamic>;
    final comorbidities = epi['comorbidities'] as Map<String, dynamic>;
    final bpStats = epi['bloodPressureStats'] as Map<String, dynamic>;
    final perio = epi['periodontal'] as Map<String, dynamic>;
    final endo = epi['endodontia'] as Map<String, dynamic>;
    final ppr = epi['ppr'] as Map<String, dynamic>;
    final dtmDetails = epi['dtmDetails'] as Map<String, dynamic>;
    final lon = payload['longitudinal'] as Map<String, dynamic>;
    final plans = lon['treatmentPlans'] as Map<String, dynamic>;
    final rxCert = lon['prescriptionsAndCertificates'] as Map<String, dynamic>;
    final mgmt = payload['management'] as Map<String, dynamic>;
    final timing = mgmt['timing'] as Map<String, dynamic>;
    final referrals = mgmt['referrals'] as Map<String, dynamic>;
    final qual = payload['quality'] as Map<String, dynamic>;
    final attach = qual['attachments'] as Map<String, dynamic>;
    final audit = qual['audit'] as Map<String, dynamic>;
    final dataset = (payload['patientDataset'] as List).cast<Map<String, dynamic>>();

    // Filtro de período excluiu pid2 (de 2025)
    expect(epi['totalPatients'], 1);
    expect(dataset.length, 1);

    // Pressão normal (120/80) NÃO gera falso positivo de Hipertensão!
    expect(bpStats['totalReadings'], 1);
    expect(bpStats['avgSystolic'], closeTo(120.0, 0.1));
    expect(bpStats['avgDiastolic'], closeTo(80.0, 0.1));
    expect(bpStats['normalReadings'], 1);
    expect(bpStats['elevatedReadings'], 0);
    expect(comorbidities.containsKey('Hipertensão / Pressão Arterial'), isFalse);
    expect(dataset.first['hasHypertension'], isFalse);

    // CPO-D critério OMS por dente único = 2 (dente 36 + dente 16, não 4 faces)
    expect(odo['cpodMean'], closeTo(2.0, 0.1));
    expect(dataset.first['cpod'], 2);

    // Deduplicação de comorbidades (Alergia + Respiração Bucal presentes na Anamnese e Odontopediatria) e evaluatedSheets
    expect(comorbidities['Alergias'], 1);
    expect(comorbidities['Respiração Bucal'], 1);
    expect(comorbidities['Asma'], 1);
    expect(ped['evaluatedSheets'], 1);

    // Novas fichas: Extraoral, Intraoral, Periograma completo, Endodontia, PPR, DTM, Odontopediatria
    expect((epi['extraoralFindings'] as Map)['Assimetria facial'], 1);
    expect(((epi['intraoral'] as Map)['softTissue'] as Map)['Ulceração'], 1);
    expect(perio['patientsWithPockets4mm'], 1);
    expect(perio['patientsWithPockets6mm'], 1);
    expect(perio['patientsWithSuppuration'], 1);
    expect(perio['patientsWithMobility'], 1);
    expect(perio['patientsWithFurcation'], 1);
    expect(endo['totalCanalsTreated'], 2);
    expect(endo['totalInterventions'], 1);
    expect((ppr['kennedyClasses'] as Map)['Classe I'], 1);
    expect(dtmDetails['totalTreatments'], 1);
    expect(dtmDetails['patientsWithWhitening'], 1);
    expect((ped['dentalAnomalies'] as Map)['Hipoplasia de Esmalte'], 1);
    expect((ped['radiographicFindings'] as Map)['Comunicação pulpar (RX)'], 1);
    expect((ped['invasiveProcedures'] as Map)['Endodontia / Pulpotomia'], 1);

    // Fallback local completo: Planos, Receitas, Atestados, Tempos, Encaminhamentos, Anexos, Auditoria
    expect(plans['completedPlans'], 1);
    expect(plans['completionRate'], closeTo(100.0, 0.1));
    expect(plans['avgDaysToComplete'], closeTo(10.0, 0.2));
    expect(rxCert['totalPrescriptions'], 1);
    expect(rxCert['totalCertificates'], 1);
    expect(rxCert['avgRestDays'], closeTo(3.0, 0.1));
    expect(timing['avgWaitMinutes'], closeTo(15.0, 0.1));
    expect(timing['avgDelayMinutes'], closeTo(5.0, 0.1));
    expect(timing['avgDurationMinutes'], closeTo(45.0, 0.1));
    expect(referrals['totalReferrals'], 1);
    expect(attach['totalFiles'], 1);
    expect(audit['totalChangeLogs'], 1);
    expect(dataset.first['highIsg'], isTrue);
    expect(dataset.first['hasPeriodontalPocket'], isTrue);
    expect(dataset.first['hasSeverePeriodontitis'], isTrue);
    expect(dataset.first['hasPoorHygiene'], isTrue);
    expect(dataset.first['hasCurrentPain'], isTrue);
  });

  test('StatisticalEngine computes exact Pearson continuous correlation and Student-t p-value', () {
    final dataset = [
      {'age': 10, 'cpod': 1},
      {'age': 20, 'cpod': 2},
      {'age': 30, 'cpod': 3},
      {'age': 40, 'cpod': 4},
      {'age': 50, 'cpod': 6},
    ];
    final res = StatisticalEngine.computePearsonCorrelation(dataset, 'age', 'cpod');
    expect(res.hasSufficientSample, isTrue);
    expect(res.sampleSize, 5);
    expect(res.r, greaterThan(0.95));
    expect(res.pValue, lessThan(0.05));
    expect(res.isSignificant, isTrue);
  });
}
