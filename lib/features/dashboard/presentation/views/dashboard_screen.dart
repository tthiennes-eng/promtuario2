import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/core/theme/theme_viewmodel.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/dashboard_viewmodel.dart';
import 'package:promt/features/dashboard/domain/models/dashboard_summary.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/core/widgets/sync_now_button.dart';
import 'package:promt/features/dashboard/presentation/viewmodels/statistical_studies_viewmodel.dart';
import 'package:promt/features/dashboard/presentation/widgets/statistical_panel_widget.dart';
import 'package:promt/features/notifications/presentation/viewmodels/notification_viewmodel.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  @override
  Widget build(BuildContext context) {
    final authState = ref.watch(authViewModelProvider);
    final dashboardAsync = ref.watch(dashboardSummaryProvider);
    final user = authState.user;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final isDark = theme.brightness == Brightness.dark;

    return Scaffold(
      appBar: AppBar(
        automaticallyImplyLeading: false,
        title: Row(
          children: [
            if (MediaQuery.of(context).size.width <= 900) ...[
              Container(
                width: 28,
                height: 28,
                margin: const EdgeInsets.only(right: 10),
                decoration: BoxDecoration(
                  color: cs.primary,
                  borderRadius: BorderRadius.circular(8),
                ),
                alignment: Alignment.center,
                child: Text(
                  'S',
                  style: TextStyle(
                    color: cs.onPrimary,
                    fontWeight: FontWeight.w900,
                    fontSize: 14,
                  ),
                ),
              ),
            ],
            const Expanded(
              child: Text(
                'SIGOdonto — Gestão Clínica UFMA',
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        actions: [
          if (OfflineDemoSession.isDemoUserId(user?.id)) ...[
            Tooltip(
              message: user?.role.isStudent == true
                  ? 'Sessão de avaliação offline como Aluno (acesso liberado apenas para preencher fichas clínicas).'
                  : 'Sessão de avaliação offline. Cadastre pacientes teste livremente; ao sair, os dados de teste são removidos automaticamente.',
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: isDark ? 0.16 : 0.12),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(
                    color: cs.primary.withValues(alpha: 0.45),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      user?.role.isStudent == true ? Icons.school_outlined : Icons.science_outlined,
                      size: 15,
                      color: cs.primary,
                    ),
                    const SizedBox(width: 5),
                    Text(
                      user?.role.isStudent == true ? 'Modo Demo (Aluno)' : 'Modo Demo Offline',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                        color: cs.primary,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(width: 6),
          ] else ...[
            const SyncNowButton(),
            const SizedBox(width: 6),
          ],
          IconButton(
            icon: Icon(
              isDark ? Icons.light_mode_outlined : Icons.dark_mode_outlined,
            ),
            tooltip: isDark ? 'Alternar para Modo Claro' : 'Alternar para Modo Escuro',
            onPressed: () => ref
                .read(themeViewModelProvider.notifier)
                .toggleLightDark(theme.brightness),
          ),
          IconButton(
            icon: Badge(
              isLabelVisible: ref.watch(unreadNotificationsCountProvider) > 0,
              label: Text('${ref.watch(unreadNotificationsCountProvider)}'),
              child: const Icon(Icons.notifications_none_rounded),
            ),
            tooltip: 'Notificações',
            onPressed: () => context.push('/dashboard/notifications'),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: dashboardAsync.when(
        data: (stats) => _buildContent(stats, user),
        loading: () => const Center(
          child: SizedBox.square(
            dimension: 28,
            child: CircularProgressIndicator(strokeWidth: 3),
          ),
        ),
        error: (err, _) => _buildErrorState(err.toString()),
      ),
    );
  }

  Widget _buildContent(DashboardSummary stats, User? user) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);
    final canManagePatients = user?.role.canManagePatients ?? false;
    final canViewStatisticalPanel = user?.role == UserRole.admin ||
        user?.role == UserRole.coordenador ||
        user?.role == UserRole.professor;
    final trimmedName = user?.name.trim() ?? '';
    final firstName = trimmedName.isNotEmpty
        ? trimmedName.split(RegExp(r'\s+')).first
        : '';

    return RefreshIndicator(
      onRefresh: () async {
        ref.invalidate(dashboardSummaryProvider);
        if (canViewStatisticalPanel) {
          ref.invalidate(statisticalStudiesProvider);
        }
        await Future<void>.delayed(const Duration(milliseconds: 100));
      },
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        physics: const AlwaysScrollableScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Wrap(
              spacing: 16,
              runSpacing: 12,
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      firstName.isNotEmpty ? 'Olá, $firstName!' : 'Olá!',
                      style: TextStyle(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        letterSpacing: -0.4,
                        color: cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      'Resumo das atividades clínicas do dia.',
                      style: TextStyle(
                        fontSize: 13.5,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  children: [
                    OutlinedButton.icon(
                      onPressed: () => context.go('/dashboard/agenda'),
                      icon: const Icon(Icons.calendar_today_outlined, size: 16),
                      label: const Text('Agenda Clínica'),
                    ),
                    if (canManagePatients)
                      FilledButton.icon(
                        onPressed: () => context.push('/dashboard/patients/add'),
                        icon: const Icon(Icons.person_add_alt_1_outlined, size: 17),
                        label: const Text('Novo Paciente'),
                      ),
                  ],
                ),
              ],
            ),
            const SizedBox(height: 22),
            LayoutBuilder(
              builder: (context, constraints) {
                final cols = constraints.maxWidth > 760
                    ? 3
                    : (constraints.maxWidth > 480 ? 2 : 1);
                return GridView(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                    crossAxisCount: cols,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    mainAxisExtent: 118,
                  ),
                  children: [
                    _buildStatCard(
                      'Pacientes',
                      stats.totalPacientes.toString(),
                      'Cadastrados na base',
                      Icons.people_outline_rounded,
                      cs.primary,
                      onTap: () => context.go('/dashboard/patients'),
                    ),
                    _buildStatCard(
                      'Agendamentos hoje',
                      stats.agendamentosHoje.toString(),
                      'Toque para ver a lista',
                      Icons.event_note_outlined,
                      successColor,
                      onTap: () => _showAppointmentsToday(context),
                    ),
                    _buildStatCard(
                      'Atendimentos',
                      stats.atendimentos.toString(),
                      'Procedimentos / atendimentos no mês',
                      Icons.medical_information_outlined,
                      warningColor,
                    ),
                  ],
                );
              },
            ),
            const SizedBox(height: 28),
            Text(
              'ACESSO RÁPIDO',
              style: TextStyle(
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.0,
                color: cs.onSurfaceVariant,
              ),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 12,
              runSpacing: 12,
              children: [
                _buildQuickAction(
                  'Agenda Clínica',
                  Icons.calendar_month_outlined,
                  cs.primary,
                  () => context.go('/dashboard/agenda'),
                ),
                _buildQuickAction(
                  'Quadro Geral',
                  Icons.grid_view_rounded,
                  const Color(0xFF818CF8),
                  () => context.push('/dashboard/agenda/institutional'),
                ),
                _buildQuickAction(
                  'Lista de Pacientes',
                  Icons.format_list_bulleted_rounded,
                  successColor,
                  () => context.go('/dashboard/patients'),
                ),
                if (user?.role == UserRole.admin)
                  _buildQuickAction(
                    'Auditoria',
                    Icons.security_outlined,
                    warningColor,
                    () => context.go('/dashboard/audit-logs'),
                  ),
              ],
            ),
            if (canViewStatisticalPanel) ...[
              const SizedBox(height: 28),
              const StatisticalPanelWidget(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildStatCard(
    String title,
    String value,
    String caption,
    IconData icon,
    Color color, {
    VoidCallback? onTap,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 16),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(11),
                ),
                child: Icon(icon, color: color, size: 22),
              ),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.center,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: cs.onSurfaceVariant,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        value,
                        style: TextStyle(
                          fontSize: 25,
                          fontWeight: FontWeight.w800,
                          color: cs.onSurface,
                          height: 1.1,
                        ),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      caption,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: cs.onSurfaceVariant.withValues(alpha: 0.8),
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
              if (onTap != null)
                Icon(
                  Icons.arrow_forward_ios_rounded,
                  size: 13,
                  color: cs.onSurfaceVariant.withValues(alpha: 0.6),
                ),
            ],
          ),
        ),
      ),
    );
  }

  void _showAppointmentsToday(BuildContext context) {
    final appointmentsFuture = ref.read(allAppointmentsProvider.future);
    final successColor = AppTheme.successColor(context);

    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Agendamentos de hoje'),
        content: SizedBox(
          width: 520,
          child: FutureBuilder<List<Appointment>>(
            future: appointmentsFuture,
            builder: (context, snapshot) {
              if (snapshot.connectionState == ConnectionState.waiting) {
                return const SizedBox(
                  height: 80,
                  child: Center(
                    child: CircularProgressIndicator(strokeWidth: 3),
                  ),
                );
              }
              if (snapshot.hasError) {
                return Text(
                  'Não foi possível carregar os agendamentos: ${snapshot.error}',
                );
              }

              final now = DateTime.now();
              final startOfDay = DateTime(now.year, now.month, now.day);
              final endOfDay = startOfDay.add(const Duration(days: 1));

              final todayAppointments = (snapshot.data ?? []).where((appointment) {
                // Garante que a comparação seja feita no fuso horário LOCAL
                final startTime = appointment.startTime.isUtc
                    ? appointment.startTime.toLocal()
                    : appointment.startTime;

                final isToday = !startTime.isBefore(startOfDay) &&
                    startTime.isBefore(endOfDay);

                final status = appointment.status;
                final isCancelled = status == AppointmentStatus.cancelled ||
                    status == AppointmentStatus.noShow ||
                    status == AppointmentStatus.missed;

                return isToday && !isCancelled;
              }).toList()
                ..sort((a, b) => a.startTime.compareTo(b.startTime));

              if (todayAppointments.isEmpty) {
                return const Padding(
                  padding: EdgeInsets.symmetric(vertical: 24),
                  child: Text('Não há agendamentos para hoje.'),
                );
              }

              return ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 420),
                child: ListView.separated(
                  shrinkWrap: true,
                  itemCount: todayAppointments.length,
                  separatorBuilder: (_, __) => const Divider(height: 1),
                  itemBuilder: (_, index) {
                    final appointment = todayAppointments[index];
                    final responsible =
                        appointment.studentName?.trim().isNotEmpty == true
                            ? appointment.studentName!
                            : appointment.doctorName;
                    final procedure = appointment.procedureName?.trim();

                    return ListTile(
                      contentPadding: const EdgeInsets.symmetric(vertical: 8),
                      leading: CircleAvatar(
                        backgroundColor: successColor.withValues(alpha: 0.14),
                        child: Icon(Icons.person_outline, color: successColor),
                      ),
                      title: Text(
                        appointment.patientName,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(fontWeight: FontWeight.bold),
                      ),
                      subtitle: Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          '${DateFormat('HH:mm').format(appointment.startTime.toLocal())}'
                          '${procedure != null && procedure.isNotEmpty ? ' • $procedure' : ''}'
                          '\nResponsável: $responsible'
                          '\nStatus: ${appointment.status.displayName}',
                        ),
                      ),
                    );
                  },
                ),
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Fechar'),
          ),
        ],
      ),
    );
  }

  Widget _buildQuickAction(
    String label,
    IconData icon,
    Color color,
    VoidCallback onTap,
  ) {
    final cs = Theme.of(context).colorScheme;
    return Material(
      color: cs.surface,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: cs.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                padding: const EdgeInsets.all(7),
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, color: color, size: 18),
              ),
              const SizedBox(width: 10),
              Text(
                label,
                style: TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                  color: cs.onSurface,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildErrorState(String message) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.error_outline, size: 48, color: cs.error),
          const SizedBox(height: 8),
          Text('Erro: $message'),
          const SizedBox(height: 8),
          TextButton(
            onPressed: () => ref.invalidate(dashboardSummaryProvider),
            child: const Text('Tentar Novamente'),
          ),
        ],
      ),
    );
  }
}
