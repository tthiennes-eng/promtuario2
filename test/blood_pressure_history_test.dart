import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/features/prontuario/domain/entities/blood_pressure_record.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/views/anamnese_screen.dart';
import 'package:promt/features/prontuario/presentation/views/blood_pressure_history_screen.dart';

class _FakeBpNotifier extends EndodontiaViewModel {
  _FakeBpNotifier(super.ref, super.patientId, Map<String, dynamic>? initial) {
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
  group('BloodPressureRecord model', () {
    test('returns exactly 1 empty entry by default and round-trips multiple entries', () {
      final defaults = BloodPressureRecord.fromSheetData(null);
      expect(defaults.length, 1);
      expect(defaults.first.isEmpty, isTrue);

      final saved = BloodPressureRecord.toSheetData(
        patientName: 'Ana Paula',
        entries: const [
          BloodPressureEntry(id: 'e1', date: '13/12/2026', time: '09:15', pressure: '120/80'),
          BloodPressureEntry(id: 'e2', date: '20/12/2026', time: '14:40', pressure: '140x90'),
        ],
      );
      final loaded = BloodPressureRecord.fromSheetData(saved);
      expect(loaded.length, 2);
      expect(loaded[0].date, '13/12/2026');
      expect(loaded[0].time, '09:15');
      expect(loaded[0].pressure, '120/80');
      expect(loaded[1].pressure, '140x90');
    });

    test('classifies blood pressure readings accurately', () {
      expect(BloodPressureRecord.classifyReading('110/70'), 'Normal');
      expect(BloodPressureRecord.classifyReading('130x85'), 'Elevada');
      expect(BloodPressureRecord.classifyReading('150/95 mmHg'), 'Hipertensão');
      expect(BloodPressureRecord.classifyReading('85/55'), 'Hipotensão');
      expect(BloodPressureRecord.classifyReading('invalido'), isNull);
    });
  });

  group('BloodPressureHistoryScreen UI', () {
    testWidgets('starts with 1 default entry, dynamically adds/removes fields without stale text, and saves', (tester) async {
      tester.view.physicalSize = const Size(1200, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late _FakeBpNotifier notifier;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            endodontiaViewModelProvider('pressao_arterial_p-bp-1').overrideWith((ref) {
              notifier = _FakeBpNotifier(ref, 'pressao_arterial_p-bp-1', null);
              return notifier;
            }),
          ],
          child: const MaterialApp(
            home: BloodPressureHistoryScreen(
              patientId: 'p-bp-1',
              patientName: 'Maria Pressão',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Apenas 1 campo padrão inicialmente
      expect(find.byKey(const Key('bp_entry_card_0')), findsOneWidget);
      expect(find.byKey(const Key('bp_entry_card_1')), findsNothing);

      // Preenche o 1º registro
      await tester.enterText(find.byKey(const Key('bp_date_field_0')), '13/12/2026');
      await tester.enterText(find.byKey(const Key('bp_time_field_0')), '08:30');
      await tester.enterText(find.byKey(const Key('bp_value_field_0')), '115/75');
      await tester.pumpAndSettle();
      expect(find.text('Normal'), findsOneWidget);

      // Clica para adicionar um 2º campo
      await tester.tap(find.byKey(const Key('add_bp_entry_button')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bp_entry_card_1')), findsOneWidget);

      // Preenche o 2º registro
      await tester.enterText(find.byKey(const Key('bp_date_field_1')), '15/12/2026');
      await tester.enterText(find.byKey(const Key('bp_time_field_1')), '14:10');
      await tester.enterText(find.byKey(const Key('bp_value_field_1')), '150/95');
      await tester.pumpAndSettle();
      expect(find.text('Hipertensão'), findsOneWidget);

      // Salva ambos os registros
      await tester.tap(find.byKey(const Key('save_bp_appbar_button')));
      await tester.pumpAndSettle();

      expect(notifier.lastSaved, isNotNull);
      final savedEntries = notifier.lastSaved!['entries'] as List;
      expect(savedEntries.length, 2);
      expect((savedEntries[0] as Map)['date'], '13/12/2026');
      expect((savedEntries[0] as Map)['time'], '08:30');
      expect((savedEntries[0] as Map)['pressure'], '115/75');
      expect((savedEntries[1] as Map)['date'], '15/12/2026');
      expect((savedEntries[1] as Map)['time'], '14:10');
      expect((savedEntries[1] as Map)['pressure'], '150/95');

      // Remove a 1ª linha e garante que a 2ª linha preserva seus próprios dados sem texto fantasma
      await tester.tap(find.byKey(const Key('bp_remove_button_0')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('bp_entry_card_0')), findsOneWidget);
      expect(find.byKey(const Key('bp_entry_card_1')), findsNothing);
      expect(find.text('150/95'), findsOneWidget);
      expect(find.text('115/75'), findsNothing);
    });

    testWidgets('AnamneseScreen adds inline BP measurement fields inside Pressão Arterial / Hipertensão without navigating away', (tester) async {
      tester.view.physicalSize = const Size(1400, 1000);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late _FakeBpNotifier anamneseNotifier;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            endodontiaViewModelProvider('anamnese_p-bp-2').overrideWith((ref) {
              anamneseNotifier = _FakeBpNotifier(ref, 'anamnese_p-bp-2', null);
              return anamneseNotifier;
            }),
          ],
          child: const MaterialApp(
            home: AnamneseScreen(
              patientId: 'p-bp-2',
              patientName: 'João Pressão',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      final pressaoBlock = find.byKey(const Key('anamnese_field_sistemico.pressao'));
      final addBtn = find.descendant(
        of: pressaoBlock,
        matching: find.byKey(const Key('anamnese_add_bp_row_button')),
      );
      await tester.ensureVisible(addBtn);
      await tester.pumpAndSettle();

      // Apenas 1 linha padrão inicialmente dentro do bloco Pressão Arterial / Hipertensão
      expect(find.byKey(const Key('anamnese_bp_row_0')), findsOneWidget);
      expect(find.byKey(const Key('anamnese_bp_row_1')), findsNothing);

      // Preenche a 1ª aferição (PA, Pulso, Data, Hora)
      final row0Inputs = find.descendant(
        of: find.byKey(const Key('anamnese_bp_row_0')),
        matching: find.byType(TextFormField),
      );
      expect(row0Inputs, findsNWidgets(4));
      await tester.enterText(row0Inputs.at(0), '120/80');
      await tester.enterText(row0Inputs.at(1), '72');
      await tester.enterText(row0Inputs.at(2), '13/12/2026');
      await tester.enterText(row0Inputs.at(3), '09:00');
      await tester.pumpAndSettle();

      // Clica em Adicionar Aferição -> NÃO abre outra tela, adiciona 2ª linha inline
      await tester.tap(addBtn);
      await tester.pumpAndSettle();

      expect(find.text('Ficha de Anamnese Unificada'), findsOneWidget);
      expect(find.text('Histórico de Pressão Arterial'), findsNothing);
      expect(find.byKey(const Key('anamnese_bp_row_1')), findsOneWidget);

      // Preenche a 2ª aferição
      final row1Inputs = find.descendant(
        of: find.byKey(const Key('anamnese_bp_row_1')),
        matching: find.byType(TextFormField),
      );
      await tester.enterText(row1Inputs.at(0), '140/90');
      await tester.enterText(row1Inputs.at(1), '84');
      await tester.enterText(row1Inputs.at(2), '20/12/2026');
      await tester.enterText(row1Inputs.at(3), '15:30');
      await tester.pumpAndSettle();

      // Remove a 1ª linha e garante que a 2ª preserva seus valores sem texto fantasma
      await tester.tap(find.byKey(const Key('anamnese_bp_remove_0')));
      await tester.pumpAndSettle();

      expect(find.byKey(const Key('anamnese_bp_row_0')), findsOneWidget);
      expect(find.byKey(const Key('anamnese_bp_row_1')), findsNothing);
      expect(find.text('140/90'), findsOneWidget);
      expect(find.text('120/80'), findsNothing);
    });
  });
}
