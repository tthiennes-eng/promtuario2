import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/features/notifications/domain/entities/notification_item.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/domain/entities/procedure.dart';
import 'package:promt/features/prontuario/domain/entities/anamnese.dart';
import 'package:promt/features/prontuario/domain/entities/odontogram.dart';
import 'package:promt/features/prontuario/domain/entities/periograma.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/views/endodontia_screen.dart';
import 'package:promt/features/prontuario/presentation/views/exame_extraoral_screen.dart';
import 'package:promt/features/prontuario/presentation/views/exame_intraoral_screen.dart';
import 'package:promt/features/prontuario/presentation/widgets/dente_sondagem_widget.dart';

class _StubSheetNotifier extends EndodontiaViewModel {
  _StubSheetNotifier(super.ref, super.patientId, this._initial);
  final Map<String, dynamic>? _initial;

  @override
  Future<void> load() async {
    state = AsyncValue.data(_initial);
  }
}

void main() {
  test('ToothCondition.fromJson parses both backend integer enums and string names', () {
    final fromInts = ToothCondition.fromJson({
      'toothNumber': 16,
      'surfaces': [0, 2],
      'condition': 1,
      'observation': 'Cárie',
    });
    expect(fromInts.toothNumber, 16);
    expect(fromInts.condition, ConditionType.decayed);
    expect(fromInts.surfaces, [ToothSurface.mesial, ToothSurface.occlusal]);

    final fromStrings = ToothCondition.fromJson({
      'toothNumber': 26,
      'surfaces': ['distal', 'buccal'],
      'condition': 'restored',
    });
    expect(fromStrings.condition, ConditionType.restored);
    expect(fromStrings.surfaces, [ToothSurface.distal, ToothSurface.buccal]);
  });

  test('Anamnese.fromJson parses both responses Map and backend respostasJson String', () {
    final fromString = Anamnese.fromJson({
      'id': 'a-1',
      'patientId': 'p-1',
      'respostasJson': '{"queixaPrincipal":"Dor","sistemico":{"diabetes":{"sim":true}}}',
      'criadoPorId': 'u-1',
    });
    expect(fromString.responses['queixaPrincipal'], 'Dor');
    expect((fromString.responses['sistemico'] as Map)['diabetes']['sim'], true);
    expect(fromString.updatedBy, 'u-1');

    final fromMap = Anamnese.fromJson({
      'id': 'a-2',
      'patientId': 'p-1',
      'responses': {'queixaPrincipal': 'Revisão'},
      'updatedBy': 'u-2',
    });
    expect(fromMap.responses['queixaPrincipal'], 'Revisão');
    expect(fromMap.updatedBy, 'u-2');
  });

  test('SafeDateParser handles pre-1970 negative millisecond timestamps and accurate age', () {
    final dob1960 = DateTime.utc(1960, 6, 15).millisecondsSinceEpoch;
    expect(dob1960, isNegative);
    final parsed = SafeDateParser.parseNullable(dob1960);
    expect(parsed, isNotNull);
    expect(parsed!.year, 1960);

    final ref = DateTime(2026, 5, 10);
    expect(SafeDateParser.calculateAge(DateTime(2000, 6, 15), ref), 25);
    expect(SafeDateParser.calculateAge(DateTime(2000, 5, 10), ref), 26);
  });

  test('Clinic implements value equality by id for DropdownButton safety', () {
    const c1 = Clinic(id: 'c-1', name: 'Clinica I');
    const c2 = Clinic(id: 'c-1', name: 'Clinica I');
    const c3 = Clinic(id: 'c-2', name: 'Clinica II');
    expect(c1 == c2, isTrue);
    expect(c1.hashCode, c2.hashCode);
    expect(c1 == c3, isFalse);
  });

  test('NotificationItem.fromJson parses backend integer Type, createdAt, and relatedEntityId', () {
    final item = NotificationItem.fromJson({
      'id': 'n-1',
      'title': 'Assinatura Pendente',
      'message': 'Há evolução pendente',
      'type': 2,
      'createdAt': '2026-11-20T12:00:00Z',
      'isRead': false,
      'relatedEntityId': 'evo-99',
    });
    expect(item.type, NotificationType.pendingSignature);
    expect(item.timestamp.year, 2026);
    expect(item.timestamp.month, 11);
    expect(item.data?['relatedEntityId'], 'evo-99');
  });

  test('Procedure.fromJson parses backend baseValue, code, and specialty aliases', () {
    final proc = Procedure.fromJson({
      'id': 'proc-1',
      'name': 'Restauração Resina',
      'code': 'TUSS-81000',
      'baseValue': 120.5,
      'specialty': 'RestorativeDentistry',
    });
    expect(proc.basePrice, 120.5);
    expect(proc.description, 'TUSS-81000');
    expect(proc.category, 'RestorativeDentistry');
  });

  testWidgets('ExameExtraoralScreen handles non-bool and null saved values without crashing', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          endodontiaViewModelProvider('extraoral_p-1').overrideWith(
            (ref) => _StubSheetNotifier(ref, 'extraoral_p-1', {
              'Assimetria facial': 'true',
              'Fístula Cutânea': null,
              'unknownKey': 123,
            }),
          ),
        ],
        child: const MaterialApp(
          home: ExameExtraoralScreen(patientId: 'p-1', patientName: 'Paciente Teste'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('INSPEÇÃO EXTRA-ORAL'), findsOneWidget);
  });

  testWidgets('ExameIntraoralScreen handles partial maps and numeric profundidade without crashing', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          endodontiaViewModelProvider('intraoral_p-1').overrideWith(
            (ref) => _StubSheetNotifier(ref, 'intraoral_p-1', {
              'moles': {'Ulceração': true},
              'dentais': {'Cárie': 'true'},
              'profundidade': 5,
            }),
          ),
        ],
        child: const MaterialApp(
          home: ExameIntraoralScreen(patientId: 'p-1', patientName: 'Paciente Teste'),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('INSPEÇÃO INTRA-ORAL'), findsOneWidget);
    expect(find.text('5'), findsOneWidget);
  });

  test('PeriogramaModel.fromMap handles malformed/partial teeth and pads 6 probing points', () {
    final model = PeriogramaModel.fromMap({
      'dentes': [
        {
          'toothNumber': 16,
          'pontos': [
            {'profundidade': 4.0, 'recessao': '1', 'sangramento': 'true'},
          ],
          'mobilidade': 99,
          'furca': 'INVALIDA',
        },
        {'toothNumber': null},
      ],
    });
    expect(model.dentes.length, 1);
    expect(model.dentes.first.toothNumber, 16);
    expect(model.dentes.first.pontos.length, 6);
    expect(model.dentes.first.pontos.first.profundidade, 4);
    expect(model.dentes.first.pontos.first.recessao, 1);
    expect(model.dentes.first.pontos.first.sangramento, isTrue);
    expect(model.dentes.first.mobilidade, 0);
    expect(model.dentes.first.furca, 'N/A');
  });

  testWidgets('DenteSondagemWidget renders safely even with out-of-range mobilidade/furca', (tester) async {
    final dente = DenteSondagem(toothNumber: 11, mobilidade: 9, furca: 'UNKNOWN');
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: DenteSondagemWidget(dente: dente, onChanged: () {}),
          ),
        ),
      ),
    );
    expect(find.text('11'), findsOneWidget);
    expect(find.text('N/A'), findsOneWidget);
  });

  testWidgets('EndodontiaScreen removes the first canal row without keeping stale text', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          endodontiaViewModelProvider('p-endo').overrideWith(
            (ref) => _StubSheetNotifier(ref, 'p-endo', {
              'vitalidade': {'suspeitoIntensidade': 5.0},
              'canais': [
                {'canal': 'MV-PRIMEIRO', 'cad': '20'},
                {'canal': 'PALATINO-SEGUNDO', 'cad': '22'},
              ],
            }),
          ),
        ],
        child: const MaterialApp(
          home: EndodontiaScreen(patientId: 'p-endo', patientName: 'Paciente Endo'),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('MV-PRIMEIRO'), findsOneWidget);
    expect(find.text('PALATINO-SEGUNDO'), findsOneWidget);

    final removeButtons = find.byIcon(Icons.remove_circle_outline);
    expect(removeButtons, findsNWidgets(2));
    await tester.ensureVisible(removeButtons.first);
    await tester.tap(removeButtons.first);
    await tester.pumpAndSettle();

    expect(find.text('MV-PRIMEIRO'), findsNothing);
    expect(find.text('PALATINO-SEGUNDO'), findsOneWidget);

    final addCanalBtn = find.text('Adicionar Canal');
    final executadosHeader = find.text('TRATAMENTOS EXECUTADOS');
    await tester.ensureVisible(addCanalBtn);
    await tester.pumpAndSettle();
    expect(
      tester.getTopLeft(addCanalBtn).dy,
      lessThan(tester.getTopLeft(executadosHeader).dy),
    );
    await tester.tap(addCanalBtn);
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.remove_circle_outline), findsNWidgets(2));
  });

  test('FichaEndodontiaModel normalizes legacy abbreviated keys to full labels', () {
    final model = FichaEndodontiaModel();
    model.fromMap({
      'vitalidade': {'respPalpacao': 'Exacerb.'},
      'radiografico': {
        'camara': {
          'Deformação Assoalho': true,
          'Perfuração Assoalho': true,
        },
        'canal': {
          'Reabsorção Int.': true,
          'Reabsorção Ext.': true,
          'Inst. Fraturado': true,
          'Fratura radicular': true,
          'Rizogênese Incom.': true,
        },
        'periapice': {
          'Raref. Circunsc.': true,
          'Osteíte Condens.': true,
        },
      },
      'diagnostico': {
        'periapical': ['PAA de Origem Traumática'],
      },
    });

    expect(model.respPalpacao, 'Exacerbado');
    expect(model.camaraDeformacaoAssoalho, isTrue);
    expect(model.camaraPerfuracaoAssoalho, isTrue);
    expect(model.canalReabsorcaoInt, isTrue);
    expect(model.canalReabsorcaoExt, isTrue);
    expect(model.canalInstFraturado, isTrue);
    expect(model.canalFraturaRadicular, isTrue);
    expect(model.canalRizogeneseIncom, isTrue);
    expect(model.periapiceRarefCircunsc, isTrue);
    expect(model.periapiceOsteiteCondens, isTrue);
    expect(
      model.patologiaPeriapical,
      contains('Periodontite Apical Aguda de Origem Traumática'),
    );

    final serialized = model.toMap();
    final canalMap = serialized['radiografico']['canal'] as Map<String, dynamic>;
    final periapiceMap = serialized['radiografico']['periapice'] as Map<String, dynamic>;
    expect(canalMap['Reabsorção Interna'], isTrue);
    expect(canalMap['Reabsorção Externa'], isTrue);
    expect(canalMap['Instrumento Fraturado'], isTrue);
    expect(canalMap['Rizogênese Incompleta'], isTrue);
    expect(periapiceMap['Rarefação Circunscrita'], isTrue);
    expect(periapiceMap['Osteíte Condensante'], isTrue);
  });
}
