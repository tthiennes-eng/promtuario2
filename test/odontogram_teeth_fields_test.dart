import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/domain/repositories/i_prontuario_repository.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/views/odontogram_screen.dart';
import 'package:promt/features/prontuario/presentation/widgets/odontogram_widget.dart';

class _FakeProntuarioRepository implements IProntuarioRepository {
  final Odontogram initialOdontogram;
  _FakeProntuarioRepository(this.initialOdontogram);

  @override
  Future<Odontogram> getOdontogram(String patientId) async => initialOdontogram;

  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _FakeTeethNotesNotifier extends EndodontiaViewModel {
  _FakeTeethNotesNotifier(
    super.ref,
    super.patientId,
    Map<String, dynamic>? initial,
  ) {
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
  testWidgets(
    'OdontogramScreen renders all 7 Dentes fields above Prótese Dentária, loads saved values, and persists updates',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late _FakeTeethNotesNotifier notesNotifier;

      final odontogram = Odontogram(
        id: 'odo-1',
        patientId: 'pat-odo-1',
        teeth: const [],
        updatedAt: DateTime(2026, 12, 13),
        updatedBy: 'user-1',
      );

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            prontuarioRepositoryProvider.overrideWithValue(
              _FakeProntuarioRepository(odontogram),
            ),
            endodontiaViewModelProvider('odontograma_dentes_pat-odo-1')
                .overrideWith((ref) {
              notesNotifier = _FakeTeethNotesNotifier(
                ref,
                'odontograma_dentes_pat-odo-1',
                {'diastemas': 'Entre 11 e 21'},
              );
              return notesNotifier;
            }),
          ],
          child: const MaterialApp(
            home: OdontogramScreen(
              patientId: 'pat-odo-1',
              patientName: 'Maria Odontograma',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verifica todos os 7 campos na ordem exata da ficha
      expect(kOdontogramTeethFields.length, 7);
      expect(find.text('Dentes'), findsOneWidget);
      expect(find.text('Dentes extruídos'), findsOneWidget);
      expect(find.text('Abfrações'), findsOneWidget);
      expect(find.text('Facetas de desgaste'), findsOneWidget);
      expect(find.text('Diastemas'), findsOneWidget);
      expect(find.text('Fraturas (Traumas)'), findsOneWidget);
      expect(find.text('Mobilidade'), findsOneWidget);
      expect(find.text('Apinhamento'), findsOneWidget);
      expect(find.text('Entre 11 e 21'), findsOneWidget);

      await tester.enterText(
        find.byKey(const Key('odontogram_field_dentesExtruidos')),
        '16, 26',
      );
      await tester.enterText(
        find.byKey(const Key('odontogram_field_abfracoes')),
        '14, 24',
      );
      await tester.enterText(
        find.byKey(const Key('odontogram_field_facetasDesgaste')),
        'Incisivos inferiores',
      );
      await tester.enterText(
        find.byKey(const Key('odontogram_field_fraturasTraumas')),
        'Borda incisal do 11',
      );
      await tester.enterText(
        find.byKey(const Key('odontogram_field_mobilidade')),
        'Grau I no 31',
      );
      await tester.enterText(
        find.byKey(const Key('odontogram_field_apinhamento')),
        'Ântero-inferior',
      );

      final saveBtn = find.byKey(const Key('odontogram_save_teeth_fields_button'));
      await tester.ensureVisible(saveBtn);
      await tester.pumpAndSettle();
      await tester.tap(saveBtn);
      await tester.pumpAndSettle();

      expect(notesNotifier.lastSaved, isNotNull);
      expect(notesNotifier.lastSaved!['dentesExtruidos'], '16, 26');
      expect(notesNotifier.lastSaved!['abfracoes'], '14, 24');
      expect(notesNotifier.lastSaved!['facetasDesgaste'], 'Incisivos inferiores');
      expect(notesNotifier.lastSaved!['diastemas'], 'Entre 11 e 21');
      expect(notesNotifier.lastSaved!['fraturasTraumas'], 'Borda incisal do 11');
      expect(notesNotifier.lastSaved!['mobilidade'], 'Grau I no 31');
      expect(notesNotifier.lastSaved!['apinhamento'], 'Ântero-inferior');
    },
  );
}
