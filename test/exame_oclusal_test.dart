import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/views/exame_oclusal_screen.dart';

class _FakeOclusalNotifier extends EndodontiaViewModel {
  _FakeOclusalNotifier(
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
    'ExameOclusalScreen renders Relação Maxilo-Mandibular and Movimentos Mandibulares, auto-selects companion choices, and saves',
    (tester) async {
      tester.view.physicalSize = const Size(1400, 1200);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late _FakeOclusalNotifier notifier;

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            endodontiaViewModelProvider('oclusal_pat-ocl-1').overrideWith((ref) {
              notifier = _FakeOclusalNotifier(ref, 'oclusal_pat-ocl-1', null);
              return notifier;
            }),
          ],
          child: const MaterialApp(
            home: ExameOclusalScreen(
              patientId: 'pat-ocl-1',
              patientName: 'Paciente Oclusal',
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Verifica títulos principais e sub-blocos
      expect(find.text('Exame Oclusal'), findsOneWidget);
      expect(find.text('RELAÇÃO MAXILO-MANDIBULAR'), findsOneWidget);
      expect(find.text('MOVIMENTOS MANDIBULARES'), findsOneWidget);
      expect(find.text('Curva de Spee'), findsOneWidget);
      expect(find.text('Estabilidade Mandibular (contenção posterior)'), findsOneWidget);
      expect(find.text('Dimensão Vertical de Oclusão'), findsOneWidget);
      expect(find.text('Mordida Aberta Anterior'), findsOneWidget);
      expect(find.text('Mordida Cruzada'), findsOneWidget);
      expect(find.text('Oclusão atípica'), findsOneWidget);
      expect(find.text('Colapso Oclusal'), findsOneWidget);
      expect(find.text('1. Abertura e Fechamento'), findsOneWidget);
      expect(find.text('2. Protrusão'), findsOneWidget);
      expect(find.text('3. Lateralidade Direita'), findsOneWidget);
      expect(find.text('4. Lateralidade Esquerda'), findsOneWidget);

      // Seleciona opções na Relação Maxilo-Mandibular
      await tester.tap(find.byKey(const Key('oclusal_curvaSpee_normal')));
      await tester.tap(find.byKey(const Key('oclusal_estabilidadeMandibular_sim')));
      await tester.tap(find.byKey(const Key('oclusal_dimensaoVerticalOclusao_diminuida')));
      await tester.tap(find.byKey(const Key('oclusal_mordidaAbertaAnterior_ausente')));
      // Digitar no campo de lado posterior seleciona automaticamente 'posterior'
      await tester.enterText(
        find.byKey(const Key('oclusal_input_mordidaCruzadaPosteriorLado')),
        'Direito',
      );
      await tester.tap(find.byKey(const Key('oclusal_oclusaoAtipica_presente')));
      await tester.tap(find.byKey(const Key('oclusal_colapsoOclusal_ausente')));

      // Seleciona opções em Movimentos Mandibulares
      final aberturaChip = find.byKey(
        const Key('oclusal_aberturaFechamento_post_intenso_ant_suave'),
      );
      await tester.ensureVisible(aberturaChip);
      await tester.pumpAndSettle();
      await tester.tap(aberturaChip);

      await tester.enterText(
        find.byKey(const Key('oclusal_input_contatoPrematuroDentes')),
        '16, 46',
      );
      await tester.enterText(
        find.byKey(const Key('oclusal_input_protrusaoComInterfDentes')),
        '27',
      );

      final latDirParcial = find.byKey(
        const Key('oclusal_input_latDireitaGrupoParcialDentes'),
      );
      await tester.ensureVisible(latDirParcial);
      await tester.pumpAndSettle();
      await tester.enterText(latDirParcial, '13, 14');

      await tester.enterText(
        find.byKey(const Key('oclusal_input_latDireitaInterfBalanceioDentes')),
        '26',
      );

      final latEsqCanino = find.byKey(const Key('oclusal_latEsquerda_guia_canino'));
      await tester.ensureVisible(latEsqCanino);
      await tester.pumpAndSettle();
      await tester.tap(latEsqCanino);

      final latEsqTrabNao = find.byKey(
        const Key('oclusal_latEsquerdaInterfTrabalho_nao'),
      );
      await tester.ensureVisible(latEsqTrabNao);
      await tester.pumpAndSettle();
      await tester.tap(latEsqTrabNao);

      // Salva
      await tester.tap(find.byKey(const Key('oclusal_save_appbar_button')));
      await tester.pumpAndSettle();

      expect(notifier.lastSaved, isNotNull);
      expect(notifier.lastSaved!['curvaSpee'], 'normal');
      expect(notifier.lastSaved!['estabilidadeMandibular'], 'sim');
      expect(notifier.lastSaved!['dimensaoVerticalOclusao'], 'diminuida');
      expect(notifier.lastSaved!['mordidaCruzada'], 'posterior');
      expect(notifier.lastSaved!['mordidaCruzadaPosteriorLado'], 'Direito');
      expect(notifier.lastSaved!['aberturaFechamento'], 'post_intenso_ant_suave');
      expect(notifier.lastSaved!['contatoPrematuro'], 'sim');
      expect(notifier.lastSaved!['contatoPrematuroDentes'], '16, 46');
      expect(notifier.lastSaved!['protrusao'], 'anteriores_com_interferencia');
      expect(notifier.lastSaved!['protrusaoComInterfDentes'], '27');
      expect(notifier.lastSaved!['latDireita'], 'grupo_parcial');
      expect(notifier.lastSaved!['latDireitaGrupoParcialDentes'], '13, 14');
      expect(notifier.lastSaved!['latDireitaInterfBalanceio'], 'sim');
      expect(notifier.lastSaved!['latDireitaInterfBalanceioDentes'], '26');
      expect(notifier.lastSaved!['latEsquerda'], 'guia_canino');
      expect(notifier.lastSaved!['latEsquerdaInterfTrabalho'], 'nao');

      final summary = ExameOclusalData.formatSummaryLines(notifier.lastSaved);
      expect(summary, contains('Curva de Spee: Normal (ascendente post)'));
      expect(summary, contains('Mordida Cruzada: Posterior (Lado: Direito)'));
      expect(summary, contains('Contato prematuro: Sim (Dentes: 16, 46)'));
      expect(
        summary,
        contains('2. Protrusão: Anteriores com interferência (Dentes: 27)'),
      );
    },
  );
}
