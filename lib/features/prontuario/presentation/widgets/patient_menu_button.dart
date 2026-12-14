import 'package:flutter/material.dart';

class MenuAction {
  final IconData icon;
  final String label;
  final String actionId;

  MenuAction({
    required this.icon,
    required this.label,
    required this.actionId,
  });
}

class PatientMenuButton extends StatelessWidget {
  final Function(String) onActionSelected;

  const PatientMenuButton({super.key, required this.onActionSelected});

  @override
  Widget build(BuildContext context) {
    final clinicalActions = [
      MenuAction(icon: Icons.history, label: 'Ficha de Anamnese', actionId: 'anamnese'),
      MenuAction(icon: Icons.face_retouching_natural, label: 'Exame Extraoral', actionId: 'extraoral'),
      MenuAction(icon: Icons.medical_information, label: 'Exame Intraoral', actionId: 'intraoral'),
      MenuAction(icon: Icons.compare_arrows_outlined, label: 'Exame Oclusal', actionId: 'oclusal'),
      MenuAction(icon: Icons.table_chart_outlined, label: 'Periograma', actionId: 'periograma'),
      MenuAction(icon: Icons.healing, label: 'Ficha de Endodontia', actionId: 'endodontia'),
      MenuAction(icon: Icons.architecture_outlined, label: 'PPR', actionId: 'ppr'),
      MenuAction(icon: Icons.monitor_heart_outlined, label: 'DTM', actionId: 'dtm'),
      MenuAction(icon: Icons.child_care_outlined, label: 'Odontopediatria', actionId: 'odontopediatria'),
      MenuAction(icon: Icons.history_edu_outlined, label: 'Plano de Tratamento e Evolução', actionId: 'plano'),
      MenuAction(icon: Icons.timeline_outlined, label: 'Linha do Tempo Clínica', actionId: 'timeline'),
    ];

    final documentActions = [
      MenuAction(icon: Icons.description_outlined, label: 'Emitir Receita', actionId: 'receita'),
      MenuAction(icon: Icons.article_outlined, label: 'Emitir Atestado', actionId: 'atestado'),
      MenuAction(icon: Icons.verified_user_outlined, label: 'TCLE / Consentimento (LGPD)', actionId: 'tcle'),
    ];

    final cs = Theme.of(context).colorScheme;

    return PopupMenuButton<String>(
      icon: Icon(Icons.add_circle_outline, size: 28, color: cs.primary),
      tooltip: 'Ações e Fichas',
      offset: const Offset(0, 50),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      onSelected: onActionSelected,
      itemBuilder: (context) => [
        PopupMenuItem(
          enabled: false,
          child: Text("FICHAS CLÍNICAS", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: cs.onSurfaceVariant)),
        ),
        ...clinicalActions.map((a) => PopupMenuItem(
          value: a.actionId,
          child: Row(
            children: [
              Icon(a.icon, color: cs.onSurfaceVariant, size: 20),
              const SizedBox(width: 12),
              Text(a.label, style: const TextStyle(fontSize: 14)),
            ],
          ),
        )),
        const PopupMenuDivider(),
        PopupMenuItem(
          enabled: false,
          child: Text("DOCUMENTOS", style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: cs.onSurfaceVariant)),
        ),
        ...documentActions.map((a) => PopupMenuItem(
          value: a.actionId,
          child: Row(
            children: [
              Icon(a.icon, color: cs.onSurfaceVariant, size: 20),
              const SizedBox(width: 12),
              Text(a.label, style: const TextStyle(fontSize: 14)),
            ],
          ),
        )),
      ],
    );
  }
}
