import 'package:flutter/material.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';
import '../../../../core/demo/offline_demo_seeder.dart';
import '../../../agenda/presentation/viewmodels/appointment_viewmodel.dart';
import '../viewmodels/endodontia_viewmodel.dart';
import '../viewmodels/evolution_viewmodel.dart';
import '../viewmodels/prontuario_viewmodel.dart';
import '../viewmodels/treatment_plan_viewmodel.dart';
import '../views/pending_approvals_screen.dart';
import '../../domain/entities/evolution.dart';
import '../../domain/entities/odontogram.dart';
import '../../domain/entities/treatment_plan.dart';

/// Campos da seção "Dentes" da ficha clínica (acima de Prótese Dentária).
const List<({String key, String label, String hint})> kOdontogramTeethFields = [
  (
    key: 'dentesExtruidos',
    label: 'Dentes extruídos',
    hint: 'Informe os dentes ou observações...',
  ),
  (
    key: 'abfracoes',
    label: 'Abfrações',
    hint: 'Informe os dentes ou observações...',
  ),
  (
    key: 'facetasDesgaste',
    label: 'Facetas de desgaste',
    hint: 'Informe os dentes ou observações...',
  ),
  (
    key: 'diastemas',
    label: 'Diastemas',
    hint: 'Informe a localização ou observações...',
  ),
  (
    key: 'fraturasTraumas',
    label: 'Fraturas (Traumas)',
    hint: 'Informe os dentes, tipo de fratura ou trauma...',
  ),
  (
    key: 'mobilidade',
    label: 'Mobilidade',
    hint: 'Informe os dentes e grau de mobilidade...',
  ),
  (
    key: 'apinhamento',
    label: 'Apinhamento',
    hint: 'Informe a região ou observações...',
  ),
];

class OdontogramWidget extends ConsumerWidget {
  final String patientId;

  const OdontogramWidget({super.key, required this.patientId});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final odontogramAsync = ref.watch(prontuarioViewModelProvider(patientId));

    return odontogramAsync.when(
      data: (odontogram) => _buildOdontogramView(context, ref, odontogram),
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, stack) => ClinicalSheetErrorView(error: err, onRetry: () => ref.invalidate(prontuarioViewModelProvider(patientId))),
    );
  }

  String _getConditionLabel(ConditionType type) {
    return switch (type) {
      ConditionType.healthy => 'Hígido',
      ConditionType.decayed => 'Cárie',
      ConditionType.restored => 'Restaurado',
      ConditionType.missing => 'Ausente',
      ConditionType.implant => 'Implante',
      ConditionType.endodontic => 'Endodontia',
      ConditionType.prosthesis => 'Prótese',
      ConditionType.extracted => 'Extraído',
    };
  }

  String _getSurfaceLabel(ToothSurface surface) {
    return switch (surface) {
      ToothSurface.mesial => 'Mesial',
      ToothSurface.distal => 'Distal',
      ToothSurface.occlusal => 'Oclusal/Incisal',
      ToothSurface.buccal => 'Vestibular',
      ToothSurface.lingual => 'Lingual',
      ToothSurface.palatal => 'Palatina',
      ToothSurface.root => 'Radicular',
    };
  }

  Widget _buildOdontogramView(BuildContext context, WidgetRef ref, Odontogram? odontogram) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24),
      child: Column(
        children: [
          const Text('Arcada Superior', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.blueGrey, letterSpacing: 1.2)),
          const SizedBox(height: 24),
          _buildQuadrantRow(context, ref, [18, 17, 16, 15, 14, 13, 12, 11], [21, 22, 23, 24, 25, 26, 27, 28], odontogram),
          const SizedBox(height: 32),
          const Divider(height: 1, thickness: 1, color: Colors.grey),
          const SizedBox(height: 32),
          _buildQuadrantRow(context, ref, [48, 47, 46, 45, 44, 43, 42, 41], [31, 32, 33, 34, 35, 36, 37, 38], odontogram),
          const SizedBox(height: 24),
          const Text('Arcada Inferior', style: TextStyle(fontWeight: FontWeight.bold, color: Colors.blueGrey, letterSpacing: 1.2)),
          const SizedBox(height: 32),
          _buildLegend(context),
          const SizedBox(height: 28),
          _OdontogramTeethQuestionsCard(patientId: patientId),
        ],
      ),
    );
  }

  Widget _buildQuadrantRow(BuildContext context, WidgetRef ref, List<int> left, List<int> right, Odontogram? odontogram) {
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          ...left.map((n) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5.0),
            child: _ToothTile(number: n, toothConditions: _getConditionsForTooth(odontogram, n), ref: ref, patientId: patientId, getSurfaceLabel: _getSurfaceLabel, getConditionLabel: _getConditionLabel),
          )),
          const SizedBox(width: 56),
          ...right.map((n) => Padding(
            padding: const EdgeInsets.symmetric(horizontal: 5.0),
            child: _ToothTile(number: n, toothConditions: _getConditionsForTooth(odontogram, n), ref: ref, patientId: patientId, getSurfaceLabel: _getSurfaceLabel, getConditionLabel: _getConditionLabel),
          )),
        ],
      ),
    );
  }

  List<ToothCondition> _getConditionsForTooth(Odontogram? odontogram, int number) {
    return odontogram?.teeth.where((t) => t.toothNumber == number).toList() ?? [];
  }

  Widget _buildLegend(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Wrap(
        spacing: 24,
        runSpacing: 12,
        alignment: WrapAlignment.center,
        children: ConditionType.values.map((type) {
          return Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(width: 14, height: 14, decoration: BoxDecoration(color: _getConditionColor(type), border: Border.all(color: cs.outline), borderRadius: BorderRadius.circular(2))),
              const SizedBox(width: 8),
              Text(_getConditionLabel(type), style: TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: cs.onSurface)),
            ],
          );
        }).toList(),
      ),
    );
  }

  static Color _getConditionColor(ConditionType type) {
    return switch (type) {
      ConditionType.healthy => Colors.white,
      ConditionType.decayed => Colors.red.shade600,
      ConditionType.restored => Colors.blue.shade600,
      ConditionType.missing => Colors.grey.shade400,
      ConditionType.implant => Colors.purple.shade600,
      ConditionType.endodontic => Colors.yellow.shade600,
      ConditionType.prosthesis => Colors.brown.shade600,
      ConditionType.extracted => Colors.teal.shade700,
    };
  }
}

class _ToothTile extends StatelessWidget {
  final int number;
  final List<ToothCondition> toothConditions;
  final WidgetRef ref;
  final String patientId;
  final String Function(ToothSurface) getSurfaceLabel;
  final String Function(ConditionType) getConditionLabel;

  const _ToothTile({required this.number, required this.toothConditions, required this.ref, required this.patientId, required this.getSurfaceLabel, required this.getConditionLabel});

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        Text(number.toString(), style: const TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.blueGrey)),
        const SizedBox(height: 6),
        GestureDetector(
          onTapDown: (details) => _handleTap(context, details.localPosition),
          child: CustomPaint(
            size: const Size(42, 42),
            painter: ToothPainter(conditions: toothConditions, toothNumber: number),
          ),
        ),
      ],
    );
  }

  void _handleTap(BuildContext context, Offset localPosition) {
    const size = 42.0;
    const half = size / 2.0;
    const padding = size * 0.25;
    final quadrant = number ~/ 10;
    final isUpper = quadrant == 1 || quadrant == 2;
    final isRightSide = quadrant == 1 || quadrant == 4;

    final ToothSurface selectedSurface;
    if (localPosition.dx >= padding &&
        localPosition.dx <= size - padding &&
        localPosition.dy >= padding &&
        localPosition.dy <= size - padding) {
      selectedSurface = ToothSurface.occlusal;
    } else {
      // Hit-test exato dos 4 trapézios (diagonais y = x e y = size - x)
      final cx = localPosition.dx - half;
      final cy = localPosition.dy - half;
      if (cy.abs() >= cx.abs()) {
        if (cy < 0) {
          selectedSurface = ToothSurface.buccal;
        } else {
          selectedSurface = isUpper ? ToothSurface.palatal : ToothSurface.lingual;
        }
      } else {
        if (cx < 0) {
          selectedSurface = isRightSide ? ToothSurface.distal : ToothSurface.mesial;
        } else {
          selectedSurface = isRightSide ? ToothSurface.mesial : ToothSurface.distal;
        }
      }
    }

    _showFaceEditor(context, selectedSurface);
  }

  void _showFaceEditor(BuildContext context, ToothSurface surface) {
    final existing = toothConditions.firstWhere(
      (c) => c.surfaces.contains(surface) ||
          (surface == ToothSurface.palatal && c.surfaces.contains(ToothSurface.lingual)),
      orElse: () => ToothCondition(
        toothNumber: number,
        surfaces: [surface],
        condition: ConditionType.healthy,
      ),
    );

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      showDragHandle: true,
      constraints: const BoxConstraints(maxWidth: 560),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) => _FaceActionSheet(
        toothNumber: number,
        surface: surface,
        allToothConditions: toothConditions,
        condition: existing,
        getSurfaceLabel: getSurfaceLabel,
        getConditionLabel: getConditionLabel,
        onSave: (updated, addToPlan) async {
          final messenger = ScaffoldMessenger.of(sheetCtx);
          try {
            await ref.read(prontuarioViewModelProvider(patientId).notifier).updateToothCondition(updated);
          } catch (e) {
            if (sheetCtx.mounted) {
              messenger.showSnackBar(
                SnackBar(
                  content: Text('Erro ao salvar odontograma: $e'),
                  backgroundColor: Colors.red,
                ),
              );
            }
            return;
          }

          if (addToPlan && updated.condition != ConditionType.healthy) {
            final procName = switch (updated.condition) {
              ConditionType.decayed => 'Restauração de Resina',
              ConditionType.endodontic => 'Tratamento Endodôntico (Canal)',
              ConditionType.prosthesis => 'Prótese Parcial Removível (PPR)',
              ConditionType.implant => 'Avaliação de Implante',
              ConditionType.missing => 'Reabilitação Protética',
              ConditionType.extracted => 'Reabilitação Protética / Pós-Exodontia',
              ConditionType.restored => 'Revisão de Restauração',
              ConditionType.healthy => 'Avaliação Clínica',
            };
            final isDemo = OfflineDemoSession.isActive;
            final chosenSurface = updated.surfaces.isNotEmpty ? updated.surfaces.first : surface;
            final obsText =
                'Origem: Odontograma (${getConditionLabel(updated.condition)} - Face ${getSurfaceLabel(chosenSurface)})${updated.observation != null && updated.observation!.trim().isNotEmpty ? " • ${updated.observation!.trim()}" : ""}';
            final item = TreatmentItem(
              id: isDemo ? OfflineDemoSession.newDemoUuid() : const Uuid().v4(),
              procedureId: isDemo ? OfflineDemoSession.newDemoUuid() : const Uuid().v4(),
              procedureName: procName,
              toothNumber: updated.toothNumber,
              observation: obsText,
              status: TreatmentItemStatus.pending,
            );
            final planSub = ref.listenManual(treatmentPlanViewModelProvider(patientId), (_, __) {});
            final evoSub = ref.listenManual(evolutionViewModelProvider(patientId), (_, __) {});
            try {
              final savedItem = await ref
                  .read(treatmentPlanViewModelProvider(patientId).notifier)
                  .addItem(item);
              final evoText = Evolution.tagWithItemId(
                'Procedimento planejado: ${savedItem.procedureName} (Dente ${savedItem.toothNumber}) — $obsText',
                savedItem.id,
              );
              await ref
                  .read(evolutionViewModelProvider(patientId).notifier)
                  .addEvolution(evoText, '');
              ref.invalidate(pendingApprovalsProvider);
              ref.invalidate(agendaRegistrationQueueProvider);
            } catch (e) {
              if (sheetCtx.mounted) {
                messenger.showSnackBar(
                  SnackBar(
                    content: Text('Odontograma salvo, mas houve falha ao incluir no plano/assinaturas: $e'),
                    backgroundColor: Colors.orange.shade800,
                  ),
                );
              }
            } finally {
              planSub.close();
              evoSub.close();
            }
          }
          if (sheetCtx.mounted) Navigator.pop(sheetCtx);
        },
      ),
    );
  }
}

class ToothPainter extends CustomPainter {
  final List<ToothCondition> conditions;
  final int toothNumber;

  ToothPainter({required this.conditions, required this.toothNumber});

  @override
  void paint(Canvas canvas, Size size) {
    final borderPaint = Paint()..color = Colors.black54..style = PaintingStyle.stroke..strokeWidth = 1.2;
    final padding = size.width * 0.25;
    final quadrant = toothNumber ~/ 10;
    final isRightSide = (quadrant == 1 || quadrant == 4);
    final isUpper = (quadrant == 1 || quadrant == 2);

    _drawFace(canvas, [Offset(padding, padding), Offset(size.width - padding, padding), Offset(size.width - padding, size.height - padding), Offset(padding, size.height - padding)], ToothSurface.occlusal, borderPaint);
    _drawFace(canvas, [const Offset(0, 0), Offset(size.width, 0), Offset(size.width - padding, padding), Offset(padding, padding)], ToothSurface.buccal, borderPaint);
    _drawFace(
      canvas,
      [Offset(padding, size.height - padding), Offset(size.width - padding, size.height - padding), Offset(size.width, size.height), Offset(0, size.height)],
      isUpper ? ToothSurface.palatal : ToothSurface.lingual,
      borderPaint,
    );

    if (isRightSide) {
      _drawFace(canvas, [const Offset(0, 0), Offset(padding, padding), Offset(padding, size.height - padding), Offset(0, size.height)], ToothSurface.distal, borderPaint);
      _drawFace(canvas, [Offset(size.width - padding, padding), Offset(size.width, 0), Offset(size.width, size.height), Offset(size.width - padding, size.height - padding)], ToothSurface.mesial, borderPaint);
    } else {
      _drawFace(canvas, [const Offset(0, 0), Offset(padding, padding), Offset(padding, size.height - padding), Offset(0, size.height)], ToothSurface.mesial, borderPaint);
      _drawFace(canvas, [Offset(size.width - padding, padding), Offset(size.width, 0), Offset(size.width, size.height), Offset(size.width - padding, size.height - padding)], ToothSurface.distal, borderPaint);
    }

    // HIGH-29: Renderiza visualmente condição radicular (ToothSurface.root) como marcador no ápice/borda
    final rootCondition = _findCondition(ToothSurface.root);
    if (rootCondition != null && rootCondition.condition != ConditionType.healthy) {
      final rootColor = OdontogramWidget._getConditionColor(rootCondition.condition);
      final rootRingPaint = Paint()
        ..color = rootColor
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.6;
      canvas.drawRect(Rect.fromLTWH(1.3, 1.3, size.width - 2.6, size.height - 2.6), rootRingPaint);

      final tri = Path();
      if (isUpper) {
        tri
          ..moveTo(size.width / 2, 1.5)
          ..lineTo(size.width / 2 - 4.5, 8.0)
          ..lineTo(size.width / 2 + 4.5, 8.0)
          ..close();
      } else {
        tri
          ..moveTo(size.width / 2, size.height - 1.5)
          ..lineTo(size.width / 2 - 4.5, size.height - 8.0)
          ..lineTo(size.width / 2 + 4.5, size.height - 8.0)
          ..close();
      }
      canvas.drawPath(tri, Paint()..color = rootColor..style = PaintingStyle.fill);
      canvas.drawPath(tri, Paint()..color = Colors.black87..style = PaintingStyle.stroke..strokeWidth = 0.8);
    }
  }

  void _drawFace(Canvas canvas, List<Offset> points, ToothSurface surface, Paint borderPaint) {
    final path = Path()..addPolygon(points, true);
    final color = _getSurfaceColor(surface);
    canvas.drawPath(path, Paint()..color = color..style = PaintingStyle.fill);
    canvas.drawPath(path, borderPaint);
  }

  ToothCondition? _findCondition(ToothSurface surface) {
    for (final c in conditions) {
      if (c.surfaces.contains(surface)) return c;
    }
    if (surface == ToothSurface.palatal) {
      for (final c in conditions) {
        if (c.surfaces.contains(ToothSurface.lingual)) return c;
      }
    } else if (surface == ToothSurface.lingual) {
      for (final c in conditions) {
        if (c.surfaces.contains(ToothSurface.palatal)) return c;
      }
    }
    return null;
  }

  Color _getSurfaceColor(ToothSurface surface) {
    final c = _findCondition(surface);
    if (c == null) return Colors.white;
    return OdontogramWidget._getConditionColor(c.condition);
  }

  @override bool shouldRepaint(CustomPainter old) => true;
}

class _FaceActionSheet extends StatefulWidget {
  final int toothNumber;
  final ToothSurface surface;
  final List<ToothCondition> allToothConditions;
  final ToothCondition condition;
  final String Function(ToothSurface) getSurfaceLabel;
  final String Function(ConditionType) getConditionLabel;
  final Future<void> Function(ToothCondition, bool addToPlan) onSave;

  const _FaceActionSheet({
    required this.toothNumber,
    required this.surface,
    required this.allToothConditions,
    required this.condition,
    required this.onSave,
    required this.getSurfaceLabel,
    required this.getConditionLabel,
  });

  @override
  State<_FaceActionSheet> createState() => _FaceActionSheetState();
}

class _FaceActionSheetState extends State<_FaceActionSheet> {
  late ToothSurface _selectedSurface;
  late ConditionType _type;
  final _obs = TextEditingController();
  bool _addToTreatmentPlan = false;
  bool _isSaving = false;

  @override
  void initState() {
    super.initState();
    _selectedSurface = widget.surface;
    _type = widget.condition.condition;
    _obs.text = widget.condition.observation ?? '';
  }

  @override
  void dispose() {
    _obs.dispose();
    super.dispose();
  }

  void _onSurfaceChanged(ToothSurface next) {
    final existing = widget.allToothConditions.firstWhere(
      (c) => c.surfaces.contains(next),
      orElse: () => ToothCondition(
        toothNumber: widget.toothNumber,
        surfaces: [next],
        condition: ConditionType.healthy,
      ),
    );
    setState(() {
      _selectedSurface = next;
      _type = existing.condition;
      _obs.text = existing.observation ?? '';
    });
  }

  Future<void> _handleSubmit() async {
    if (_isSaving) return;
    setState(() => _isSaving = true);
    try {
      await widget.onSave(
        widget.condition.copyWith(
          surfaces: [_selectedSurface],
          condition: _type,
          observation: _obs.text,
        ),
        _addToTreatmentPlan,
      );
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final isUpper = (widget.toothNumber ~/ 10) == 1 || (widget.toothNumber ~/ 10) == 2;
    final availableSurfaces = <ToothSurface>[
      ToothSurface.occlusal,
      ToothSurface.buccal,
      isUpper ? ToothSurface.palatal : ToothSurface.lingual,
      ToothSurface.mesial,
      ToothSurface.distal,
      ToothSurface.root,
    ];
    if (!availableSurfaces.contains(_selectedSurface)) {
      availableSurfaces.add(_selectedSurface);
    }

    final bottomInset = MediaQuery.viewInsetsOf(context).bottom;
    final maxSheetHeight = MediaQuery.sizeOf(context).height * 0.85;

    return SafeArea(
      top: false,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxSheetHeight),
        child: Padding(
          padding: EdgeInsets.fromLTRB(24, 4, 24, bottomInset + 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                  decoration: BoxDecoration(
                    color: Colors.blueGrey.shade50,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    'Dente ${widget.toothNumber} - Face ${widget.getSurfaceLabel(_selectedSurface)}',
                    style: const TextStyle(
                      fontWeight: FontWeight.bold,
                      fontSize: 16,
                      color: Colors.blueGrey,
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Flexible(
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      DropdownButtonFormField<ToothSurface>(
                        initialValue: _selectedSurface,
                        items: availableSurfaces
                            .map((s) => DropdownMenuItem(value: s, child: Text(widget.getSurfaceLabel(s))))
                            .toList(),
                        onChanged: _isSaving ? null : (v) { if (v != null) _onSurfaceChanged(v); },
                        decoration: const InputDecoration(
                          labelText: 'Face / Região',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      DropdownButtonFormField<ConditionType>(
                        key: ValueKey('condition_$_selectedSurface'),
                        initialValue: _type,
                        items: ConditionType.values
                            .map((t) => DropdownMenuItem(value: t, child: Text(widget.getConditionLabel(t))))
                            .toList(),
                        onChanged: _isSaving ? null : (v) => setState(() => _type = v!),
                        decoration: const InputDecoration(
                          labelText: 'Condição Clínica',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                      const SizedBox(height: 12),
                      TextField(
                        controller: _obs,
                        enabled: !_isSaving,
                        maxLines: 2,
                        decoration: const InputDecoration(
                          labelText: 'Observação da Face',
                          border: OutlineInputBorder(),
                          hintText: 'Opcional',
                        ),
                      ),
                      if (_type != ConditionType.healthy) ...[
                        const SizedBox(height: 12),
                        Material(
                          color: Colors.blueGrey.shade50.withValues(alpha: 0.5),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10),
                            side: BorderSide(color: Colors.blueGrey.shade100),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: CheckboxListTile(
                            value: _addToTreatmentPlan,
                            dense: true,
                            contentPadding: const EdgeInsets.symmetric(horizontal: 8),
                            controlAffinity: ListTileControlAffinity.leading,
                            title: const Text(
                              'Incluir automaticamente no Plano de Tratamento',
                              style: TextStyle(fontSize: 13),
                            ),
                            onChanged: _isSaving
                                ? null
                                : (v) => setState(() => _addToTreatmentPlan = v ?? false),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              SizedBox(
                width: double.infinity,
                height: 48,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: const Color(0xFF006494),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  onPressed: _isSaving ? null : _handleSubmit,
                  child: _isSaving
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
                        )
                      : const Text(
                          'SALVAR ALTERAÇÃO',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _OdontogramTeethQuestionsCard extends ConsumerStatefulWidget {
  final String patientId;

  const _OdontogramTeethQuestionsCard({required this.patientId});

  @override
  ConsumerState<_OdontogramTeethQuestionsCard> createState() =>
      _OdontogramTeethQuestionsCardState();
}

class _OdontogramTeethQuestionsCardState
    extends ConsumerState<_OdontogramTeethQuestionsCard> {
  final Map<String, TextEditingController> _controllers = {};
  bool _initialized = false;
  bool _isSaving = false;

  String get _storageKey => 'odontograma_dentes_${widget.patientId}';

  @override
  void dispose() {
    for (final ctrl in _controllers.values) {
      ctrl.dispose();
    }
    super.dispose();
  }

  void _ensureControllersInitialized(Map<String, dynamic>? saved) {
    if (_initialized) return;
    _initialized = true;
    for (final field in kOdontogramTeethFields) {
      _controllers[field.key] = TextEditingController(
        text: (saved?[field.key] ?? '').toString(),
      );
    }
  }

  Future<void> _save() async {
    if (_isSaving || !_initialized) return;
    setState(() => _isSaving = true);
    try {
      final payload = <String, dynamic>{
        for (final field in kOdontogramTeethFields)
          field.key: _controllers[field.key]!.text.trim(),
      };
      await ref
          .read(endodontiaViewModelProvider(_storageKey).notifier)
          .save(payload);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Campos de dentes do odontograma salvos com sucesso!'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erro ao salvar campos de dentes: $e'),
            backgroundColor: Colors.red,
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final notesAsync = ref.watch(endodontiaViewModelProvider(_storageKey));

    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 960),
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: notesAsync.when(
          data: (saved) {
            _ensureControllersInitialized(saved);
            return Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: cs.primary.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Icon(
                        Icons.fact_check_outlined,
                        color: cs.primary,
                        size: 20,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'Dentes',
                            style: TextStyle(
                              fontSize: 16,
                              fontWeight: FontWeight.bold,
                              color: cs.onSurface,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            'Achados clínicos dentários observados no exame',
                            style: TextStyle(
                              fontSize: 12,
                              color: cs.onSurfaceVariant,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                ...kOdontogramTeethFields.map(
                  (field) => Padding(
                    padding: const EdgeInsets.only(bottom: 12),
                    child: TextFormField(
                      key: Key('odontogram_field_${field.key}'),
                      controller: _controllers[field.key],
                      decoration: InputDecoration(
                        labelText: field.label,
                        hintText: field.hint,
                        border: const OutlineInputBorder(),
                        isDense: true,
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Align(
                  alignment: Alignment.centerRight,
                  child: FilledButton.icon(
                    key: const Key('odontogram_save_teeth_fields_button'),
                    onPressed: _isSaving ? null : _save,
                    icon: _isSaving
                        ? SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: cs.onPrimary,
                            ),
                          )
                        : const Icon(Icons.save_outlined, size: 18),
                    label: Text(
                      _isSaving ? 'Salvando...' : 'Salvar Campos de Dentes',
                    ),
                  ),
                ),
              ],
            );
          },
          loading: () => const Padding(
            padding: EdgeInsets.symmetric(vertical: 20),
            child: Center(child: CircularProgressIndicator()),
          ),
          error: (err, _) => ClinicalSheetErrorView(error: err, compact: true),
        ),
      ),
    );
  }
}
