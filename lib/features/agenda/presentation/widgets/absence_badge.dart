import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/features/agenda/domain/services/agenda_helpers.dart';

/// Selo compacto ou banner detalhado para sinalizar faltas (absenteísmo) de um paciente.
class AbsenceBadge extends StatelessWidget {
  final PatientAbsenceSummary summary;
  final bool detailed;

  const AbsenceBadge({
    super.key,
    required this.summary,
    this.detailed = false,
  });

  @override
  Widget build(BuildContext context) {
    if (!summary.hasAbsences) return const SizedBox.shrink();
    final isCritical = summary.level == AbsenceAlertLevel.critical;
    final color = isCritical
        ? AppTheme.dangerColor(context)
        : AppTheme.warningColor(context);

    if (!detailed) {
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
        decoration: BoxDecoration(
          color: color.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(999),
          border: Border.all(color: color.withValues(alpha: 0.45)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              isCritical ? Icons.warning_amber_rounded : Icons.event_busy_outlined,
              size: 12,
              color: color,
            ),
            const SizedBox(width: 4),
            Text(
              summary.shortLabel,
              style: TextStyle(
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                color: color,
              ),
            ),
          ],
        ),
      );
    }

    final lastStr = summary.lastAbsenceDate != null
        ? ' • Última falta em ${DateFormat('dd/MM/yyyy').format(summary.lastAbsenceDate!.isUtc ? summary.lastAbsenceDate!.toLocal() : summary.lastAbsenceDate!)}'
        : '';

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            isCritical ? Icons.warning_amber_rounded : Icons.info_outline,
            color: color,
            size: 20,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  isCritical
                      ? 'Alerta de Absenteísmo Recorrente'
                      : 'Histórico de Falta Registrado',
                  style: TextStyle(
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                    color: color,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${summary.totalAbsences} falta(s) no total'
                  '${summary.consecutiveAbsences >= 2 ? " (${summary.consecutiveAbsences} seguidas)" : ""}'
                  '$lastStr. Recomenda-se confirmar presença via WhatsApp antes do atendimento.',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
