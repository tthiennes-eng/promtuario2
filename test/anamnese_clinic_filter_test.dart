import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/features/prontuario/domain/entities/anamnese_clinic_schema.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/views/anamnese_screen.dart';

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
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica4, 'clinica4AnaliseOclusal'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica1, 'clinica4AnaliseOclusal'),
        isFalse,
      );

      // Filtro Endodontia e campos exclusivos de Endodontia removidos da Anamnese
      expect(AnamneseClinicFilter.values.any((c) => c.id == 'endodontia'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('ultimoExameMedico'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('dor.estimulo'), isFalse);
      expect(AnamneseClinicSchema.fieldClinics.containsKey('dor.provocadaPor'), isFalse);

      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.fichaGeral, 'fatoresRetentivosPlaca'),
        isTrue,
      );
      expect(
        AnamneseClinicSchema.isEditable(AnamneseClinicFilter.clinica2, 'fatoresRetentivosPlaca'),
        isFalse,
      );

      // Perguntas compartilhadas (sem repetição) editáveis em todas as 4 clínicas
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
  });

  group('AnamneseScreen clinic filter UI', () {
    testWidgets('keeps ALL questions visible while only enabling fields of the selected clinic', (tester) async {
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

      // Verifica que todos os 6 filtros de clínica estão visíveis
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

      // Agora troca o filtro para "Clínica IV (Rest. Indiretas)"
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
    });
  });
}
