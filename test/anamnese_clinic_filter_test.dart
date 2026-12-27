import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/procedures/domain/repositories/i_procedures_repository.dart';
import 'package:promt/features/prontuario/domain/entities/anamnese_clinic_schema.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';
import 'package:promt/features/prontuario/presentation/views/anamnese_screen.dart';
import 'package:promt/features/prontuario/presentation/views/prontuario_screen.dart';

class _FakeProceduresRepository implements IProceduresRepository {
  @override
  Future<List<Clinic>> getClinics({bool onlyActive = false, bool throwOnRemoteError = false}) async => const [];

  @override
  Future<void> saveClinic(Clinic clinic) async {}

  @override
  Future<void> syncClinics() async {}

  @override
  Future<List<Procedure>> getProceduresByClinic(String clinicId) async =>
      const [];

  @override
  Future<List<Procedure>> getAllProcedures() async => const [];

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeAnamneseNotifier extends EndodontiaViewModel {
  _FakeAnamneseNotifier(super.ref, super.patientId, Map<String, dynamic>? initial) {
    state = AsyncValue.data(initial);
  }

  Map<String, dynamic>? lastSaved;

  @override
  Future<void> load() async {}

  @override
  Future<void> save(Map<String, dynamic> data) async {
    lastSaved = Map<String, dynamic>.from(data);
    state = AsyncValue.data(lastSaved);
  }
}

void main() {
  group('AnamneseClinicSchema', () {
    test('maps every clinic accurately with no duplicate field IDs and backwards-compatible default data', () {
      // Todas as 5 clínicas específicas têm campos mapeados
      for (final clinic in AnamneseClinicFilter.specificClinics) {
        expect(AnamneseClinicSchema.editableCountFor(clinic), greaterThan(5));
      }
      expect(
        AnamneseClinicSchema.editableCountFor(AnamneseClinicFilter.todas),
        AnamneseClinicSchema.totalFieldsCount,
      );

      // Perguntas exclusivas respeitam cada ficha clínica das imagens
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica1, 'historiaDoencaAtual'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica2, 'historiaDoencaAtual'),
        isFalse,
      );

      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica2, 'estresse'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica1, 'estresse'),
        isFalse,
      );

      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica4, 'medicamentosNaoContinuos'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica1, 'medicamentosNaoContinuos'),
        isFalse,
      );

      // Filtro Endodontia e campos exclusivos de Endodontia removidos da Anamnese
      expect(AnamneseClinicFilter.values.any((c) => c.id == 'endodontia'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('ultimoExameMedico'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('dor.estimulo'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('dor.provocadaPor'), isFalse);

      // Campos de cabeçalho e Clínica IV removidos
      expect(AnamneseClinicSchema.fieldClinics.containsKey('aluno'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('semestre'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('encaminhadoPor'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('responsavelMenor'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('clinica4ExameEndo'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('clinica4AnaliseOclusal'), isFalse);

      // Clínica III: campos presentes na ficha editáveis e campos de outras clínicas bloqueados
      expect(AnamneseClinicFilter.clinica3.label, 'Clínica III');
      expect(AnamneseClinicSchema.editableCountFor(AnamneseClinicFilter.clinica3), 32);
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica3, 'ultimaVisitaDentista'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica3, 'fatoresRetentivosPlaca'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica3, 'habitosBucais'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica3, 'historiaDoencaAtual'),
        isFalse,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica3, 'estresse'),
        isFalse,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica3, 'higiene.escovacao'),
        isFalse,
      );

      // Filtro Ficha Geral removido e Clínica V adicionada nos moldes das Clínicas I-IV
      expect(AnamneseClinicFilter.values.any((c) => c.id == 'fichaGeral'), isFalse);
      expect(AnamneseClinicFilter.clinica5.label, 'Clínica V');
      expect(AnamneseClinicFilter.clinica5.shortLabel, 'Clínica V');
      expect(AnamneseClinicSchema.editableCountFor(AnamneseClinicFilter.clinica5), 36);
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica5, 'fatoresRetentivosPlaca'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica5, 'higiene.escovacao'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica5, 'ultimaVisitaDentista'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica5, 'dentalGengival.doencaGengival'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica5, 'habitosBucais'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica5, 'historiaDoencaAtual'),
        isFalse,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica5, 'estresse'),
        isFalse,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica5, 'medicamentosNaoContinuos'),
        isFalse,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica2, 'fatoresRetentivosPlaca'),
        isFalse,
      );
      for (final fieldId in AnamneseClinicSchema.fieldClinics.keys) {
        expect(
          AnamneseClinicSchema.clinicsTagLabel(fieldId).toLowerCase(),
          isNot(contains('ficha geral')),
        );
      }

      // Perguntas compartilhadas (sem repetição) editáveis em todas as clínicas
      for (final shared in [
        'queixaPrincipal',
        'sistemico.cardiacos',
        'sistemico.pressao',
        'sistemico.diabetes',
        'sistemico.alergia',
        'sistemico.gravidez',
        'medicamentosContinuos',
      ]) {
        for (final clinic in AnamneseClinicFilter.specificClinics) {
          expect(AnamneseClinicSchema.isEditable(clinic, shared), isTrue, reason: '$shared in $clinic');
        }
      }

      // Compatibilidade retroativa com mapa legado
      final data = AnamneseClinicSchema.createDefaultData('Maria');
      AnamneseClinicSchema.deepMerge(data, {
        'queixaPrincipal': 'Dor no 36',
        'sistemico': {
          'diabetes': {'sim': true, 'controlada': 'Sim'},
          'alergia': {'sim': true, 'qual': 'Penicilina'},
        },
      });
      expect(data['queixaPrincipal'], 'Dor no 36');
      expect((data['sistemico'] as Map)['diabetes']['sim'], isTrue);
      expect((data['sistemico'] as Map)['alergia']['qual'], 'Penicilina');
      expect((data['sistemico'] as Map).containsKey('marcapassoValvula'), isTrue);
    });

    test('extractComorbidityAlerts and extractAllergyAlerts include all diseases marked in Anamnese (HIV/AIDS, Hepatite, TB, IST, etc.)', () {
      final data = AnamneseClinicSchema.createDefaultData('Paciente Alerta');
      AnamneseClinicSchema.deepMerge(data, {
        'tratamentoMedico': {'sim': true, 'porQue': 'Acompanhamento infectologia'},
        'radiacaoQuimio': {'sim': true},
        'tratamentoPsiquiatrico': {'sim': true},
        'substanciasControladas': {'sim': true, 'qual': 'Clonazepam'},
        'clinica2Comorbidades': ['Anemia', 'Epilepsia'],
        'cefaleiaEnxaqueca': {'cefaleiaSim': true, 'frequencia': 'Semanal', 'tratamentoEnxaqueca': true},
        'sistemico': {
          'hiv': {'sim': true, 'fezTeste': true, 'resultado': 'Positivo'},
          'hepatite': {'sim': true, 'fezTeste': true, 'resultado': 'B'},
          'doencaVenerea': {'sim': true},
          'tuberculoseHanseniase': {'sim': true},
          'pressao': {'sim': true, 'tipoPressao': 'Alta', 'qual': '150x95', 'usaMeds': true},
          'diabetes': {'sim': true, 'tipo': 'II', 'controlada': 'Sim'},
          'inflamatorias': {'sim': true, 'reumatismo': true, 'artriteReumatoide': true},
          'gravidez': {'sim': true, 'mes': '5º mês', 'amamentando': false},
          'cirurgias': {'sim': true, 'qual': 'Cardíaca'},
          'alergia': {'sim': true, 'qual': 'Dipirona'},
          'problemasAnestesicos': {'sim': true},
        },
      });

      final comorbidities = AnamneseClinicSchema.extractComorbidityAlerts(data);
      expect(comorbidities, contains('HIV / AIDS (Positivo)'));
      expect(comorbidities, contains('Hepatite (B)'));
      expect(comorbidities, contains('Doença venérea (IST)'));
      expect(comorbidities, contains('Tuberculose / Hanseníase'));
      expect(comorbidities, contains('Pressão arterial (Alta, 150x95, usa medicamento)'));
      expect(comorbidities, contains('Diabetes (Tipo II, Sim)'));
      expect(comorbidities, contains('Enfermidades inflamatórias (Reumatismo, Artrite Reumatoide)'));
      expect(comorbidities, contains('Gestante (5º mês)'));
      expect(comorbidities, contains('Cirurgias / enfermidade grave: Cardíaca'));
      expect(comorbidities, contains('Radiação / Quimioterapia'));
      expect(comorbidities, contains('Tratamento psiquiátrico'));
      expect(comorbidities, contains('Em tratamento médico: Acompanhamento infectologia'));
      expect(comorbidities, contains('Substâncias controladas: Clonazepam'));
      expect(comorbidities, contains('Anemia'));
      expect(comorbidities, contains('Epilepsia'));
      expect(comorbidities, contains('Cefaleia (Semanal)'));
      expect(comorbidities, contains('Enxaqueca'));

      final allergies = AnamneseClinicSchema.extractAllergyAlerts(data);
      expect(allergies, contains('Dipirona'));
      expect(allergies, contains('Problemas com anestésicos'));

      // Resultado negativo / pressão Normal não devem gerar falso positivo
      final cleanData = AnamneseClinicSchema.createDefaultData('Paciente Saudável');
      AnamneseClinicSchema.deepMerge(cleanData, {
        'sistemico': {
          'hiv': {'sim': false, 'fezTeste': true, 'resultado': 'Não reagente'},
          'hepatite': {'sim': false, 'fezTeste': true, 'resultado': 'Negativo'},
          'pressao': {'sim': false, 'tipoPressao': 'Normal'},
        },
      });
      expect(AnamneseClinicSchema.extractComorbidityAlerts(cleanData), isEmpty);
      expect(AnamneseClinicSchema.extractAllergyAlerts(cleanData), isEmpty);
    });
  });

  group('AnamneseScreen clinic filter UI', () {
    testWidgets('keeps ALL questions visible, omits removed header fields, and only enables selected clinic fields', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final savedInitial = {
        'queixaPrincipal': 'Dor ao mastigar',
        'historiaDoencaAtual': 'Início há 3 dias',
        'medicamentosNaoContinuos': 'Dipirona SOS',
      };

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            endodontiaViewModelProvider('anamnese_p-test').overrideWith(
              (ref) => _FakeAnamneseNotifier(ref, 'anamnese_p-test', savedInitial),
            ),
          ],
          child: const MaterialApp(
            home: AnamneseScreen(patientId: 'p-test', patientName: 'Maria Teste'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Campos removidos não existem mais na tela
      expect(find.byKey(const Key('anamnese_field_aluno')), findsNothing);
      expect(find.byKey(const Key('anamnese_field_semestre')), findsNothing);
      expect(find.byKey(const Key('anamnese_field_encaminhadoPor')), findsNothing);
      expect(find.byKey(const Key('anamnese_field_responsavelMenor')), findsNothing);
      expect(find.textContaining('Responsável pelo Tratamento'), findsNothing);
      expect(find.byKey(const Key('anamnese_field_clinica4ExameEndo')), findsNothing);
      expect(find.byKey(const Key('anamnese_field_clinica4AnaliseOclusal')), findsNothing);
      expect(find.textContaining('Exame Endodôntico'), findsNothing);
      expect(find.textContaining('Análise Oclusal'), findsNothing);

      // Verifica que todos os 6 filtros de clínica estão visíveis e "Ficha Geral" foi removido
      expect(find.textContaining('Ficha Geral'), findsNothing);
      expect(find.textContaining('Ficha Odontológica Geral'), findsNothing);
      for (final clinic in AnamneseClinicFilter.values) {
        expect(find.byKey(Key('anamnese_filter_${clinic.id}')), findsOneWidget);
      }

      // Seleciona filtro "Clínica I"
      await tester.tap(find.byKey(const Key('anamnese_filter_clinica1')));
      await tester.pumpAndSettle();

      // Campo da Clínica I ('historiaDoencaAtual') continua visível E editável
      final hdaFinder = find.byKey(const Key('anamnese_field_historiaDoencaAtual'));
      expect(hdaFinder, findsOneWidget);
      final hdaInput = tester.widget<TextFormField>(
        find.descendant(of: hdaFinder, matching: find.byType(TextFormField)).first,
      );
      expect(hdaInput.enabled, isTrue);
      expect(find.text('Início há 3 dias'), findsOneWidget);

      // Campo exclusivo da Clínica IV ('medicamentosNaoContinuos') PERMANECE VISÍVEL, mas SOMENTE LEITURA
      final medNaoContFinder = find.byKey(const Key('anamnese_field_medicamentosNaoContinuos'));
      expect(medNaoContFinder, findsOneWidget);
      final medNaoContInput = tester.widget<TextFormField>(
        find.descendant(of: medNaoContFinder, matching: find.byType(TextFormField)).first,
      );
      expect(medNaoContInput.enabled, isFalse);
      expect(find.text('Dipirona SOS'), findsOneWidget);

      // Campo exclusivo da Clínica II ('estresse') também permanece visível e bloqueado
      final estresseFinder = find.byKey(const Key('anamnese_field_estresse'));
      expect(estresseFinder, findsOneWidget);
      final estresseIgnore = tester.widget<IgnorePointer>(
        find.descendant(of: estresseFinder, matching: find.byType(IgnorePointer)).first,
      );
      expect(estresseIgnore.ignoring, isTrue);

      // Agora troca o filtro para "Clínica IV"
      expect(AnamneseClinicFilter.clinica4.label, 'Clínica IV');
      await tester.tap(find.byKey(const Key('anamnese_filter_clinica4')));
      await tester.pumpAndSettle();

      // Agora 'medicamentosNaoContinuos' fica EDITÁVEL e 'historiaDoencaAtual' fica SOMENTE LEITURA (ambos visíveis!)
      final medNaoContAfter = tester.widget<TextFormField>(
        find.descendant(of: medNaoContFinder, matching: find.byType(TextFormField)).first,
      );
      expect(medNaoContAfter.enabled, isTrue);

      final hdaAfter = tester.widget<TextFormField>(
        find.descendant(of: hdaFinder, matching: find.byType(TextFormField)).first,
      );
      expect(hdaAfter.enabled, isFalse);

      // O texto salvo previamente em ambos continua intacto após alternar filtros
      expect(find.text('Início há 3 dias'), findsOneWidget);
      expect(find.text('Dipirona SOS'), findsOneWidget);

      // Troca o filtro para "Clínica III"
      await tester.tap(find.byKey(const Key('anamnese_filter_clinica3')));
      await tester.pumpAndSettle();

      // Campo da Clínica III ('ultimaVisitaDentista') fica editável; HDA e medNaoCont ficam somente leitura
      final ultimaVisitaFinder = find.byKey(const Key('anamnese_field_ultimaVisitaDentista'));
      expect(ultimaVisitaFinder, findsOneWidget);
      final ultimaVisitaInput = tester.widget<TextFormField>(
        find.descendant(of: ultimaVisitaFinder, matching: find.byType(TextFormField)).first,
      );
      expect(ultimaVisitaInput.enabled, isTrue);

      final hdaC3 = tester.widget<TextFormField>(
        find.descendant(of: hdaFinder, matching: find.byType(TextFormField)).first,
      );
      expect(hdaC3.enabled, isFalse);

      final medNaoContC3 = tester.widget<TextFormField>(
        find.descendant(of: medNaoContFinder, matching: find.byType(TextFormField)).first,
      );
      expect(medNaoContC3.enabled, isFalse);

      // Troca o filtro para "Clínica V"
      await tester.tap(find.byKey(const Key('anamnese_filter_clinica5')));
      await tester.pumpAndSettle();

      // Campos da Clínica V ('ultimaVisitaDentista' e 'higiene.escovacao') ficam editáveis
      final ultimaVisitaC5 = tester.widget<TextFormField>(
        find.descendant(of: ultimaVisitaFinder, matching: find.byType(TextFormField)).first,
      );
      expect(ultimaVisitaC5.enabled, isTrue);

      final escovacaoFinder = find.byKey(const Key('anamnese_field_higiene.escovacao'));
      expect(escovacaoFinder, findsOneWidget);
      final escovacaoC5 = tester.widget<TextFormField>(
        find.descendant(of: escovacaoFinder, matching: find.byType(TextFormField)).first,
      );
      expect(escovacaoC5.enabled, isTrue);

      // Campos de outras clínicas continuam visíveis, mas somente leitura
      final hdaC5 = tester.widget<TextFormField>(
        find.descendant(of: hdaFinder, matching: find.byType(TextFormField)).first,
      );
      expect(hdaC5.enabled, isFalse);

      final medNaoContC5 = tester.widget<TextFormField>(
        find.descendant(of: medNaoContFinder, matching: find.byType(TextFormField)).first,
      );
      expect(medNaoContC5.enabled, isFalse);
    });
  });

  group('ProntuarioScreen anamnese disease alerts', () {
    testWidgets('shows alerts for HIV/AIDS, Hepatite, Tuberculose and Problemas com anestésicos marked in Anamnese', (tester) async {
      final patient = Patient(
        id: 'pat-hiv-1',
        fullName: 'Carlos Alerta',
        cpf: '11122233344',
        birthDate: DateTime(1990, 3, 15),
        createdAt: DateTime(2026, 1, 1),
      );

      final anamneseData = AnamneseClinicSchema.createDefaultData(patient.fullName);
      AnamneseClinicSchema.deepMerge(anamneseData, {
        'sistemico': {
          'hiv': {'sim': true},
          'hepatite': {'sim': true},
          'tuberculoseHanseniase': {'sim': true},
          'problemasAnestesicos': {'sim': true},
        },
      });

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            endodontiaViewModelProvider('anamnese_pat-hiv-1').overrideWith(
              (ref) => _FakeAnamneseNotifier(ref, 'anamnese_pat-hiv-1', anamneseData),
            ),
            endodontiaViewModelProvider('odontopediatria_pat-hiv-1').overrideWith(
              (ref) => _FakeAnamneseNotifier(ref, 'odontopediatria_pat-hiv-1', null),
            ),
            prontuarioSummaryProvider('pat-hiv-1').overrideWith(
              (ref) async => const <String, dynamic>{},
            ),
            allAppointmentsProvider.overrideWith(
              (ref) async => const <Appointment>[],
            ),
            proceduresRepositoryProvider.overrideWithValue(_FakeProceduresRepository()),
          ],
          child: MaterialApp(home: ProntuarioScreen(patient: patient)),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('ALERTA DE COMORBIDADE'), findsOneWidget);
      expect(find.textContaining('HIV / AIDS'), findsOneWidget);
      expect(find.textContaining('Hepatite'), findsOneWidget);
      expect(find.textContaining('Tuberculose / Hanseníase'), findsOneWidget);

      expect(find.text('ALERTA DE SAÚDE / ALERGIA'), findsOneWidget);
      expect(find.textContaining('Problemas com anestésicos'), findsOneWidget);

      // Card separado de Pressão Arterial foi removido do prontuário (mantido apenas dentro da Anamnese)
      expect(find.text('Pressão Arterial'), findsNothing);
    });
  });
}
