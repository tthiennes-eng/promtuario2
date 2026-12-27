import 'dart:convert';
import 'dart:io';
import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/core/utils/pdf_font_helper.dart';
import 'package:promt/core/widgets/server_ip_dialog.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import '../viewmodels/reports_viewmodel.dart';
import '../../domain/entities/report_data.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';

class ReportsScreen extends ConsumerStatefulWidget {
  const ReportsScreen({super.key});

  @override
  ConsumerState<ReportsScreen> createState() => _ReportsScreenState();
}

class _ReportsScreenState extends ConsumerState<ReportsScreen> {
  String _roleFilter = 'Todos'; // Todos, Aluno, Professor
  int _semesterGoal = 20;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final state = ref.watch(reportsViewModelProvider);
    final notifier = ref.read(reportsViewModelProvider.notifier);
    final serverIp = ref.watch(serverIpProvider);
    final userRole = ref.watch(authViewModelProvider).user?.role;
    final canViewClinicMetrics =
        userRole == UserRole.admin || userRole == UserRole.coordenador;

    final appBarActions = [
      IconButton(
        icon: const Icon(Icons.table_chart_outlined),
        tooltip: 'Exportar CSV',
        onPressed: () => _exportCsv(context, state),
      ),
      IconButton(
        icon: const Icon(Icons.picture_as_pdf_outlined),
        tooltip: 'Exportar PDF',
        onPressed: () => _exportPdf(context, state),
      ),
      IconButton(
        icon: const Icon(Icons.dns_outlined),
        tooltip: 'Configurar Servidor',
        onPressed: () => showServerIpDialog(context, ref),
      ),
      IconButton(
        icon: const Icon(Icons.refresh),
        tooltip: 'Recarregar',
        onPressed: () => notifier.refresh(),
      ),
    ];

    if (!canViewClinicMetrics) {
      return Scaffold(
        appBar: AppBar(
          title: const Text('Produção Acadêmica'),
          actions: appBarActions,
        ),
        body: Column(
          children: [
            _buildFilters(context, state, notifier),
            Expanded(
              child: _buildAcademicProductionTab(context, state, notifier),
            ),
          ],
        ),
      );
    }

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Indicadores e Produção Acadêmica'),
          bottom: TabBar(
            labelColor: cs.primary,
            unselectedLabelColor: cs.onSurfaceVariant,
            indicatorColor: cs.primary,
            tabs: const [
              Tab(icon: Icon(Icons.bar_chart_rounded, size: 18), text: 'Indicadores da Clínica'),
              Tab(icon: Icon(Icons.school_outlined, size: 18), text: 'Produção por Aluno / Professor'),
            ],
          ),
          actions: appBarActions,
        ),
        body: Column(
          children: [
            _buildFilters(context, state, notifier),
            Expanded(
              child: TabBarView(
                children: [
                  _buildClinicMetricsTab(context, state, notifier, serverIp),
                  _buildAcademicProductionTab(context, state, notifier),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  List<AcademicProductionItem> _applyRoleFilter(List<AcademicProductionItem> items) {
    if (_roleFilter == 'Todos') return items;
    return items.where((i) => i.role.toLowerCase() == _roleFilter.toLowerCase()).toList();
  }

  /// Sanitiza células CSV contra injeção de fórmulas (DDE) em Excel/LibreOffice (MED-09).
  String _csvCell(Object? raw) {
    var text = (raw ?? '').toString().replaceAll('\r', ' ').replaceAll('\n', ' ');
    if (text.isNotEmpty) {
      final first = text[0];
      if (first == '=' || first == '+' || first == '-' || first == '@' || first == '\t') {
        text = "'$text";
      }
    }
    return '"${text.replaceAll('"', '""')}"';
  }

  double? _computeAttendancePercent(ClinicPerformanceMetrics metrics) {
    final totalAppointments = metrics.specialtyProduction.fold<int>(
      0,
      (sum, item) => sum + item.appointmentCount,
    );
    if (totalAppointments == 0 && metrics.totalProceduresThisMonth == 0) {
      return null;
    }
    return (100.0 - _asPercent(metrics.absenceRate)).clamp(0.0, 100.0);
  }

  Widget _buildClinicMetricsTab(
    BuildContext context,
    ReportsState state,
    ReportsViewModel notifier,
    String serverIp,
  ) {
    return state.metrics.when(
      data: (metrics) {
        if (metrics == null) {
          return const Center(child: Text('Nenhum dado disponível.'));
        }
        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _buildSummaryGrid(context, metrics),
              const SizedBox(height: 28),
              const Text(
                'Atendimentos por Especialidade / Clínica',
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 14),
              _buildDetailedTable(context, metrics),
            ],
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) {
        final isConnectionErr = err is DioException &&
            (err.type == DioExceptionType.connectionError ||
                err.type == DioExceptionType.connectionTimeout ||
                err.type == DioExceptionType.receiveTimeout ||
                err.type == DioExceptionType.sendTimeout);
        final message = isConnectionErr
            ? 'Não foi possível conectar ao servidor ($serverIp).\nVerifique se o backend está em execução ou ajuste o IP do servidor.'
            : 'Erro ao carregar indicadores: $err';
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  isConnectionErr ? Icons.cloud_off_outlined : Icons.error_outline,
                  size: 48,
                  color: Colors.redAccent,
                ),
                const SizedBox(height: 12),
                Text(message, textAlign: TextAlign.center, style: const TextStyle(fontSize: 14)),
                const SizedBox(height: 16),
                Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => showServerIpDialog(context, ref),
                      icon: const Icon(Icons.dns_outlined),
                      label: const Text('Configurar Servidor'),
                    ),
                    FilledButton.icon(
                      onPressed: () => notifier.refresh(),
                      icon: const Icon(Icons.refresh),
                      label: const Text('Tentar novamente'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _buildAcademicProductionTab(
    BuildContext context,
    ReportsState state,
    ReportsViewModel notifier,
  ) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);

    return state.academicProduction.when(
      data: (items) {
        final filtered = _applyRoleFilter(items);
        final studentsCount = items.where((i) => i.role == 'Aluno').length;
        final professorsCount = items.where((i) => i.role == 'Professor').length;
        final totalSigned = filtered.fold<int>(0, (s, i) => s + i.signedEvolutions);
        final totalPending = filtered.fold<int>(0, (s, i) => s + i.pendingEvolutions);

        return SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Wrap(
                spacing: 12,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.center,
                alignment: WrapAlignment.spaceBetween,
                children: [
                  SegmentedButton<String>(
                    showSelectedIcon: false,
                    segments: [
                      ButtonSegment(
                        value: 'Todos',
                        label: Text('Todos (${items.length})', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      ButtonSegment(
                        value: 'Aluno',
                        label: Text('Alunos ($studentsCount)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                      ButtonSegment(
                        value: 'Professor',
                        label: Text('Prof. ($professorsCount)', maxLines: 1, overflow: TextOverflow.ellipsis),
                      ),
                    ],
                    selected: {_roleFilter},
                    onSelectionChanged: (sel) => setState(() => _roleFilter = sel.first),
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          'Meta do semestre:',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                        ),
                      ),
                      const SizedBox(width: 8),
                      DropdownButton<int>(
                        value: _semesterGoal,
                        isDense: true,
                        items: const [10, 15, 20, 30, 40, 50]
                            .map((v) => DropdownMenuItem(value: v, child: Text('$v atend.')))
                            .toList(),
                        onChanged: (v) {
                          if (v != null) setState(() => _semesterGoal = v);
                        },
                      ),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 16),
              Wrap(
                spacing: 12,
                runSpacing: 12,
                children: [
                  _miniChip(cs.primary, Icons.people_outline, 'Participantes: ${filtered.length}'),
                  _miniChip(successColor, Icons.verified_outlined, 'Evoluções assinadas: $totalSigned'),
                  _miniChip(warningColor, Icons.pending_actions_outlined, 'Evoluções pendentes: $totalPending'),
                ],
              ),
              const SizedBox(height: 20),
              if (filtered.isEmpty)
                Card(
                  elevation: 0,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                    side: BorderSide(color: cs.outlineVariant),
                  ),
                  child: const Padding(
                    padding: EdgeInsets.all(32),
                    child: Center(
                      child: Text('Nenhuma produção acadêmica registrada no período selecionado.'),
                    ),
                  ),
                )
              else
                ...filtered.map((item) {
                  final progress = (_semesterGoal > 0
                          ? item.effectiveScore / _semesterGoal
                          : 0.0)
                      .clamp(0.0, 1.0);
                  final metGoal = item.effectiveScore >= _semesterGoal;
                  final barColor = metGoal
                      ? successColor
                      : (progress >= 0.5 ? cs.primary : warningColor);
                  return Container(
                    margin: const EdgeInsets.only(bottom: 12),
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: cs.surface,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: cs.outlineVariant),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            CircleAvatar(
                              radius: 18,
                              backgroundColor: cs.primary.withValues(alpha: 0.14),
                              child: Icon(
                                item.role == 'Professor'
                                    ? Icons.verified_user_outlined
                                    : Icons.school_outlined,
                                color: cs.primary,
                                size: 18,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    item.personName,
                                    style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 14.5),
                                  ),
                                  Text(
                                    item.role,
                                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                  ),
                                ],
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                              decoration: BoxDecoration(
                                color: barColor.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Text(
                                '${item.effectiveScore}/$_semesterGoal (${(progress * 100).round()}%)',
                                style: TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 12,
                                  color: barColor,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(6),
                          child: LinearProgressIndicator(
                            value: progress,
                            minHeight: 7,
                            backgroundColor: cs.surfaceContainerHighest,
                            valueColor: AlwaysStoppedAnimation(barColor),
                          ),
                        ),
                        const SizedBox(height: 10),
                        Wrap(
                          spacing: 16,
                          runSpacing: 6,
                          children: [
                            Text('Agendados: ${item.totalAppointments}', style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant)),
                            Text('Concluídos: ${item.completedAppointments}', style: TextStyle(fontSize: 12, color: successColor, fontWeight: FontWeight.w600)),
                            Text('Evoluções Assinadas: ${item.signedEvolutions}', style: TextStyle(fontSize: 12, color: cs.primary, fontWeight: FontWeight.w600)),
                            if (item.pendingEvolutions > 0)
                              Text('Pendentes de Assinatura: ${item.pendingEvolutions}', style: TextStyle(fontSize: 12, color: warningColor, fontWeight: FontWeight.w600)),
                          ],
                        ),
                      ],
                    ),
                  );
                }),
            ],
          ),
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (err, _) => ClinicalSheetErrorView(
        error: err,
        onRetry: () => ref.read(reportsViewModelProvider.notifier).refresh(),
      ),
    );
  }

  Widget _miniChip(Color color, IconData icon, String text) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: color.withValues(alpha: 0.35)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 15, color: color),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: color),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildFilters(BuildContext context, ReportsState state, ReportsViewModel notifier) {
    final cs = Theme.of(context).colorScheme;
    final clinicDropdown = DropdownButtonFormField<Clinic>(
      key: ValueKey('clinic_${state.selectedClinic?.id ?? "all"}_${state.clinics.length}'),
      initialValue: state.selectedClinic != null &&
              state.clinics.contains(state.selectedClinic)
          ? state.selectedClinic
          : null,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Clínica',
        border: OutlineInputBorder(),
        isDense: true,
        prefixIcon: Icon(Icons.local_hospital),
      ),
      items: [
        const DropdownMenuItem(
          value: null,
          child: Text('Todas as Clínicas', overflow: TextOverflow.ellipsis),
        ),
        ...state.clinics.map(
          (c) => DropdownMenuItem(
            value: c,
            child: Text(c.name, overflow: TextOverflow.ellipsis),
          ),
        ),
      ],
      onChanged: (val) => notifier.selectClinic(val),
    );
    final periodDropdown = DropdownButtonFormField<int>(
      key: ValueKey('period_${state.selectedAcademicPeriod}'),
      initialValue: state.selectedAcademicPeriod,
      isExpanded: true,
      decoration: const InputDecoration(
        labelText: 'Período Acadêmico',
        border: OutlineInputBorder(),
        isDense: true,
      ),
      items: const [
        DropdownMenuItem(value: 0, child: Text('Personalizado', overflow: TextOverflow.ellipsis)),
        DropdownMenuItem(value: 1, child: Text('1º Semestre', overflow: TextOverflow.ellipsis)),
        DropdownMenuItem(value: 2, child: Text('2º Semestre', overflow: TextOverflow.ellipsis)),
      ],
      onChanged: (val) {
        if (val == 1) {
          notifier.setPeriod(
            DateTime(DateTime.now().year, 1, 1),
            DateTime(DateTime.now().year, 6, 30),
            academicPeriod: 1,
          );
        } else if (val == 2) {
          notifier.setPeriod(
            DateTime(DateTime.now().year, 7, 1),
            DateTime(DateTime.now().year, 12, 31),
            academicPeriod: 2,
          );
        } else if (val == 0) {
          _selectDateRange(context, state, notifier);
        }
      },
    );

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: cs.surface,
        border: Border(bottom: BorderSide(color: cs.outlineVariant)),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final isNarrow = constraints.maxWidth < 540;
          return Column(
            children: [
              if (isNarrow) ...[
                clinicDropdown,
                const SizedBox(height: 12),
                periodDropdown,
              ] else
                Row(
                  children: [
                    Expanded(flex: 2, child: clinicDropdown),
                    const SizedBox(width: 12),
                    Expanded(flex: 1, child: periodDropdown),
                  ],
                ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: () => _selectDateRange(context, state, notifier),
                icon: const Icon(Icons.date_range),
                label: Text('Intervalo: ${DateFormat('dd/MM/yyyy').format(state.startDate)} - ${DateFormat('dd/MM/yyyy').format(state.endDate)}'),
                style: OutlinedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  minimumSize: const Size(double.infinity, 44),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  double _asPercent(double value) {
    if (!value.isFinite) return 0.0;
    return value.clamp(0.0, 100.0);
  }

  Widget _buildSummaryGrid(BuildContext context, ClinicPerformanceMetrics metrics) {
    final cs = Theme.of(context).colorScheme;
    final occupancyPct = _asPercent(metrics.occupancyRate);
    final attendancePct = _computeAttendancePercent(metrics);
    final attendanceLabel =
        attendancePct == null ? '—' : '${attendancePct.toStringAsFixed(1)}%';

    return LayoutBuilder(
      builder: (context, constraints) {
        final cols = constraints.maxWidth < 600 ? 1 : 3;
        return GridView(
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: cols,
            crossAxisSpacing: 14,
            mainAxisSpacing: 14,
            mainAxisExtent: 124,
          ),
          children: [
            _reportStat(context, 'Total Atendimentos', '${metrics.totalProceduresThisMonth}', Icons.check_circle, cs.primary),
            _reportStat(context, 'Taxa de Ocupação', '${occupancyPct.toStringAsFixed(1)}%', Icons.pie_chart, AppTheme.warningColor(context)),
            _reportStat(context, 'Índice de Assiduidade', attendanceLabel, Icons.person, AppTheme.successColor(context)),
          ],
        );
      },
    );
  }

  Widget _reportStat(BuildContext context, String title, String value, IconData icon, Color color) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 26),
            const SizedBox(height: 6),
            FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: cs.onSurface),
              ),
            ),
            const SizedBox(height: 2),
            Text(
              title,
              textAlign: TextAlign.center,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildDetailedTable(BuildContext context, ClinicPerformanceMetrics metrics) {
    final cs = Theme.of(context).colorScheme;
    final List<SpecialtyProduction> productions = metrics.specialtyProduction;

    return Card(
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: cs.outlineVariant),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: ConstrainedBox(
            constraints: BoxConstraints(minWidth: constraints.maxWidth),
            child: DataTable(
              columns: const [
                DataColumn(label: Text('Especialidade / Clínica')),
                DataColumn(label: Text('Quantidade')),
                DataColumn(label: Text('Eficiência')),
              ],
              rows: productions
                  .map(
                    (p) => DataRow(cells: [
                      DataCell(Text(p.specialty)),
                      DataCell(Text(p.appointmentCount.toString())),
                      DataCell(_buildEfficiencyIndicator(context, p.efficiencyRate)),
                    ]),
                  )
                  .toList(),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildEfficiencyIndicator(BuildContext context, double rate) {
    final pct = _asPercent(rate);
    final Color color = pct >= 80
        ? AppTheme.successColor(context)
        : (pct >= 50 ? AppTheme.warningColor(context) : AppTheme.dangerColor(context));
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Container(width: 8, height: 8, decoration: BoxDecoration(color: color, shape: BoxShape.circle)),
        const SizedBox(width: 8),
        Text('${pct.toStringAsFixed(0)}%'),
      ],
    );
  }

  Future<void> _exportCsv(BuildContext context, ReportsState state) async {
    if (kIsWeb || !OfflinePolicy.isOfflineModeEnabled) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'A exportação local de arquivos CSV está disponível apenas nos computadores da clínica.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    try {
      final dir = await getApplicationDocumentsDirectory();
      final ts = DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
      final file = File(p.join(dir.path, 'relatorio_producao_academica_$ts.csv'));
      final items = _applyRoleFilter(
        state.academicProduction.valueOrNull ?? const <AcademicProductionItem>[],
      );
      final buf = StringBuffer('\uFEFF'); // UTF-8 BOM para Excel PT-BR
      buf.writeln('Nome;Perfil;Agendados;Concluidos;EvolucoesAssinadas;EvolucoesPendentes;MetaSemestre');
      for (final item in items) {
        buf.writeln(
          '${_csvCell(item.personName)};${_csvCell(item.role)};${item.totalAppointments};'
          '${item.completedAppointments};${item.signedEvolutions};${item.pendingEvolutions};$_semesterGoal',
        );
      }
      await file.writeAsString(buf.toString(), encoding: utf8);
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('CSV exportado em: ${file.path}'), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao exportar CSV: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _exportPdf(BuildContext context, ReportsState state) async {
    if (kIsWeb || !OfflinePolicy.isOfflineModeEnabled) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'A exportação local de arquivos PDF está disponível apenas nos computadores da clínica.',
            ),
            backgroundColor: Colors.orange,
          ),
        );
      }
      return;
    }

    try {
      final doc = await PdfFontHelper.createDocument();
      final metrics = state.metrics.valueOrNull;
      final academic = _applyRoleFilter(
        state.academicProduction.valueOrNull ?? const <AcademicProductionItem>[],
      );
      final periodLabel =
          '${DateFormat('dd/MM/yyyy').format(state.startDate)} a ${DateFormat('dd/MM/yyyy').format(state.endDate)}';
      final attendancePct = metrics != null ? _computeAttendancePercent(metrics) : null;
      final attendanceStr =
          attendancePct == null ? '—' : '${attendancePct.toStringAsFixed(1)}%';

      doc.addPage(
        pw.MultiPage(
          maxPages: 200,
          pageFormat: PdfPageFormat.a4,
          margin: const pw.EdgeInsets.all(24),
          build: (_) => [
            pw.Text('Relatório de Indicadores e Produção Acadêmica',
                style: pw.TextStyle(fontSize: 16, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 4),
            pw.Text(
                'Clínica: ${state.selectedClinic?.name ?? "Todas as Clínicas"}  •  Período: $periodLabel  •  Perfil: $_roleFilter',
                style: const pw.TextStyle(fontSize: 10)),
            pw.SizedBox(height: 16),
            if (metrics != null) ...[
              pw.Text('Resumo Gerencial', style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
              pw.SizedBox(height: 6),
              pw.Text(
                'Total de Atendimentos: ${metrics.totalProceduresThisMonth}  |  '
                'Ocupação: ${_asPercent(metrics.occupancyRate).toStringAsFixed(1)}%  |  '
                'Assiduidade: $attendanceStr',
                style: const pw.TextStyle(fontSize: 10),
              ),
              pw.SizedBox(height: 14),
            ],
            pw.Text('Produção por Aluno e Professor (Meta: $_semesterGoal)',
                style: pw.TextStyle(fontSize: 12, fontWeight: pw.FontWeight.bold)),
            pw.SizedBox(height: 8),
            if (academic.isEmpty)
              pw.Text('Sem registros de produção no período.', style: const pw.TextStyle(fontSize: 10))
            else
              pw.TableHelper.fromTextArray(
                headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold, fontSize: 9),
                cellStyle: const pw.TextStyle(fontSize: 9),
                headers: const ['Nome', 'Perfil', 'Agend.', 'Concl.', 'Evol. Assin.', 'Pendentes'],
                data: academic
                    .map((i) => [
                          i.personName,
                          i.role,
                          '${i.totalAppointments}',
                          '${i.completedAppointments}',
                          '${i.signedEvolutions}',
                          '${i.pendingEvolutions}',
                        ])
                    .toList(),
              ),
          ],
        ),
      );

      final dir = await getApplicationDocumentsDirectory();
      final ts = DateFormat('yyyyMMdd_HHmmss_SSS').format(DateTime.now());
      final file = File(p.join(dir.path, 'relatorio_academico_$ts.pdf'));
      await file.writeAsBytes(await doc.save());
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('PDF exportado em: ${file.path}'), backgroundColor: Colors.green),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao exportar PDF: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  Future<void> _selectDateRange(BuildContext context, ReportsState state, ReportsViewModel notifier) async {
    final now = DateTime.now();
    final maxDate = DateTime(now.year + 1, 12, 31);
    final safeStart = state.startDate.isBefore(DateTime(2020)) ? DateTime(2020) : state.startDate;
    final safeEnd = state.endDate.isAfter(maxDate)
        ? maxDate
        : (state.endDate.isBefore(safeStart) ? safeStart : state.endDate);

    final DateTimeRange? picked = await showDateRangePicker(
      context: context,
      initialDateRange: DateTimeRange(start: safeStart, end: safeEnd),
      firstDate: DateTime(2020),
      lastDate: maxDate,
    );
    if (!mounted) return;
    if (picked != null) {
      notifier.setPeriod(picked.start, picked.end, academicPeriod: 0);
    }
  }
}
