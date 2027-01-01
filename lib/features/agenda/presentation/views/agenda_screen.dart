import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/core/utils/whatsapp_launcher.dart';
import 'package:promt/core/widgets/sync_now_button.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/entities/wait_list_entry.dart';
import 'package:promt/features/agenda/domain/services/agenda_helpers.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/agenda/presentation/viewmodels/wait_list_viewmodel.dart';
import 'package:promt/features/agenda/presentation/views/wait_list_screen.dart';
import 'package:promt/features/agenda/presentation/widgets/absence_badge.dart';
import 'package:promt/features/agenda/presentation/widgets/appointment_student_dialogs.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';

class AgendaScreen extends ConsumerStatefulWidget {
  const AgendaScreen({super.key});

  @override
  ConsumerState<AgendaScreen> createState() => _AgendaScreenState();
}

class _AgendaScreenState extends ConsumerState<AgendaScreen> {
  final ScrollController _scrollController = ScrollController();
  Timer? _waitClockTimer;
  String _waitListPriorityFilter = 'all'; // 'all', 'urgente', 'prioritario', 'normal'

  @override
  void initState() {
    super.initState();
    // Atualiza o tempo de espera na sala de espera a cada minuto.
    _waitClockTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void dispose() {
    _waitClockTimer?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  bool _canUseWhatsApp(UserRole? role) => role?.canManageAgenda ?? false;

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final state = ref.watch(appointmentViewModelProvider);
    final notifier = ref.read(appointmentViewModelProvider.notifier);
    final stats = notifier.getDayStats();
    final absenceMap = ref.watch(patientAbsenceMapProvider);
    final patientsList = ref.watch(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    final patientById = <String, Patient>{for (final p in patientsList) p.id: p};

    final List<Appointment> loadedAppointments = state.appointments.valueOrNull ?? const [];
    final today = DateTime.now();
    final waitingPatients = loadedAppointments
        .where((a) =>
            a.status == AppointmentStatus.arrived &&
            (state.viewMode == AgendaViewMode.day || DateUtils.isSameDay(a.startTime.toLocal(), today)))
        .toList()
      ..sort((a, b) => (a.arrivalTime ?? a.startTime).compareTo(b.arrivalTime ?? b.startTime));

    final List<dynamic> displayItems = state.selectedClinic == null
        ? loadedAppointments
        : state.timeSlots;
    final userRole = ref.watch(authViewModelProvider).user?.role;
    final canManageAgenda = userRole?.canManageAgenda ?? false;
    final canStartFinish = userRole?.canStartFinishAppointment ?? false;
    final waitListScope = state.selectedClinic?.id ?? '';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Agenda por Clínica'),
        actions: [
          IconButton(
            icon: const Icon(Icons.grid_view),
            tooltip: 'Quadro Geral',
            onPressed: () => context.push('/dashboard/agenda/institutional'),
          ),
          const SyncNowButton(compact: true),
          IconButton(
            icon: const Icon(Icons.refresh),
            tooltip: 'Recarregar agenda e clínicas',
            onPressed: () {
              ref.read(clinicsViewModelProvider.notifier).refresh();
              notifier.refresh();
              ref.invalidate(waitListViewModelProvider(waitListScope));
            },
          ),
        ],
      ),
      body: Scrollbar(
        controller: _scrollController,
        thumbVisibility: true,
        child: CustomScrollView(
          controller: _scrollController,
          slivers: [
            SliverToBoxAdapter(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!canManageAgenda)
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                      decoration: BoxDecoration(
                        color: Colors.amber.shade700.withValues(alpha: 0.14),
                        border: Border(
                          bottom: BorderSide(color: Colors.amber.shade700.withValues(alpha: 0.45)),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(Icons.lock_outline, size: 17, color: Colors.amber.shade700),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              'Modo Aluno: agenda somente leitura — após a recepção registrar a chegada do paciente, clique em "Assumir Atendimento" para se vincular, iniciar/finalizar e liberar o prontuário.',
                              style: TextStyle(fontSize: 12, color: cs.onSurface),
                            ),
                          ),
                        ],
                      ),
                    ),
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: cs.surface,
                      border: Border(bottom: BorderSide(color: cs.outlineVariant)),
                    ),
                    child: Column(
                      children: [
                        LayoutBuilder(
                          builder: (context, constraints) {
                            final selector = _buildClinicSelector(state, notifier);
                            final segmented = SegmentedButton<AgendaViewMode>(
                              showSelectedIcon: false,
                              segments: const [
                                ButtonSegment(
                                  value: AgendaViewMode.day,
                                  icon: Icon(Icons.view_day_outlined, size: 16),
                                  label: Text('Dia'),
                                ),
                                ButtonSegment(
                                  value: AgendaViewMode.week,
                                  icon: Icon(Icons.calendar_view_week_outlined, size: 16),
                                  label: Text('Semana'),
                                ),
                                ButtonSegment(
                                  value: AgendaViewMode.waitList,
                                  icon: Icon(Icons.hourglass_top_rounded, size: 16),
                                  label: Text('Lista de Espera'),
                                ),
                              ],
                              selected: {state.viewMode},
                              onSelectionChanged: (sel) => notifier.setViewMode(sel.first),
                            );
                            if (constraints.maxWidth >= 960) {
                              return Row(
                                children: [
                                  Expanded(child: selector),
                                  const SizedBox(width: 12),
                                  segmented,
                                ],
                              );
                            }
                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                selector,
                                const SizedBox(height: 10),
                                segmented,
                              ],
                            );
                          },
                        ),
                        if (state.viewMode != AgendaViewMode.waitList) ...[
                          const SizedBox(height: 14),
                          _buildDateNavigator(state.selectedDate, state.viewMode, notifier),
                        ],
                      ],
                    ),
                  ),
                  if (state.viewMode != AgendaViewMode.waitList) ...[
                    _buildSummaryDashboard(stats, waitingCount: waitingPatients.length),
                    if (waitingPatients.isNotEmpty)
                      _buildWaitingRoomBanner(
                        waitingPatients,
                        notifier,
                        state.clinics,
                        canStartFinish: canStartFinish,
                      ),
                  ],
                  const Divider(height: 1),
                ],
              ),
            ),
            if (state.viewMode == AgendaViewMode.waitList)
              ..._buildWaitListSlivers(
                context,
                state: state,
                notifier: notifier,
                canManageAgenda: canManageAgenda,
              )
            else
              ...state.appointments.when<List<Widget>>(
                data: (_) {
                  if (state.viewMode == AgendaViewMode.week) {
                    return [
                      SliverToBoxAdapter(
                        child: _buildWeeklyView(
                          context,
                          state.selectedDate,
                          loadedAppointments,
                          state.selectedClinic,
                          absenceMap,
                          patientById: patientById,
                          canManageAgenda: canManageAgenda,
                        ),
                      ),
                    ];
                  }
                  if (displayItems.isEmpty) {
                    return [
                      SliverFillRemaining(
                        hasScrollBody: false,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(vertical: 48),
                          child: _buildEmptyState(),
                        ),
                      ),
                    ];
                  }
                  return [
                    SliverPadding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
                      sliver: SliverList.builder(
                        itemCount: displayItems.length,
                        itemBuilder: (context, index) {
                          final item = displayItems[index];
                          if (item is Appointment) {
                            return _buildAppointmentCard(
                              item,
                              showClinic: state.selectedClinic == null,
                              absenceSummary: absenceMap[item.patientId],
                              prontuarioCode: item.patientProntuarioCode ??
                                  patientById[item.patientId]?.displayProntuarioCode,
                              canManageAgenda: canManageAgenda,
                            );
                          } else if (item is TimeSlot) {
                            return item.isFree
                                ? _buildFreeSlotCard(
                                    item,
                                    state.selectedClinic,
                                    canManageAgenda: canManageAgenda,
                                  )
                                : _buildAppointmentCard(
                                    item.appointment!,
                                    showClinic: false,
                                    absenceSummary: absenceMap[item.appointment!.patientId],
                                    prontuarioCode: item.appointment!.patientProntuarioCode ??
                                        patientById[item.appointment!.patientId]?.displayProntuarioCode,
                                    canManageAgenda: canManageAgenda,
                                  );
                          }
                          return const SizedBox.shrink();
                        },
                      ),
                    ),
                  ];
                },
                loading: () => const [
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Padding(
                      padding: EdgeInsets.symmetric(vertical: 48),
                      child: Center(child: CircularProgressIndicator()),
                    ),
                  ),
                ],
                error: (err, stack) => [
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: _buildErrorState(err.toString(), notifier),
                  ),
                ],
              ),
          ],
        ),
      ),
      floatingActionButton: canManageAgenda
          ? (state.viewMode == AgendaViewMode.waitList
              ? FloatingActionButton.extended(
                  backgroundColor: cs.primary,
                  foregroundColor: cs.onPrimary,
                  onPressed: () => showAddWaitListEntryDialog(
                    context,
                    ref,
                    initialClinicId: state.selectedClinic?.id,
                    providerClinicScope: waitListScope,
                  ),
                  label: const Text('ADICIONAR À FILA', style: TextStyle(fontWeight: FontWeight.bold)),
                  icon: const Icon(Icons.person_add_alt_1),
                )
              : FloatingActionButton.extended(
                  backgroundColor: cs.primary,
                  foregroundColor: cs.onPrimary,
                  onPressed: () {
                    final freeSlots = state.timeSlots.where((s) => s.isFree);
                    final defaultTime = freeSlots.isNotEmpty
                        ? freeSlots.first.startTime
                        : DateTime(
                            state.selectedDate.year,
                            state.selectedDate.month,
                            state.selectedDate.day,
                            state.selectedClinic?.startHour ?? 8,
                            0,
                          );
                    context.push(
                      '/dashboard/agenda/add',
                      extra: {'clinic': state.selectedClinic, 'time': defaultTime},
                    );
                  },
                  label: const Text('NOVO AGENDAMENTO', style: TextStyle(fontWeight: FontWeight.bold)),
                  icon: const Icon(Icons.add),
                ))
          : null,
    );
  }

  static String _normalizePriorityBucket(String priority) {
    final norm = priority.trim().toLowerCase();
    if (norm == 'urgente' ||
        norm == 'emergência' ||
        norm == 'emergencia' ||
        norm == 'crítica' ||
        norm == 'critica') {
      return 'urgente';
    }
    if (norm == 'prioritário' ||
        norm == 'prioritario' ||
        norm == 'prioritária' ||
        norm == 'prioritaria' ||
        norm == 'alta' ||
        norm == 'preferencial') {
      return 'prioritario';
    }
    return 'normal';
  }

  List<Widget> _buildWaitListSlivers(
    BuildContext context, {
    required AppointmentState state,
    required AppointmentViewModel notifier,
    required bool canManageAgenda,
  }) {
    final cs = Theme.of(context).colorScheme;
    final warningColor = AppTheme.warningColor(context);
    final dangerColor = AppTheme.dangerColor(context);
    final clinicScope = state.selectedClinic?.id ?? '';
    final isAllClinics = state.selectedClinic == null;
    final waitListAsync = ref.watch(waitListViewModelProvider(clinicScope));

    return waitListAsync.when<List<Widget>>(
      loading: () => const [
        SliverFillRemaining(
          hasScrollBody: false,
          child: Padding(
            padding: EdgeInsets.symmetric(vertical: 48),
            child: Center(child: CircularProgressIndicator()),
          ),
        ),
      ],
      error: (err, _) => [
        SliverFillRemaining(
          hasScrollBody: false,
          child: _buildErrorState(
            err.toString(),
            notifier,
            onRetry: () => ref.invalidate(waitListViewModelProvider(clinicScope)),
          ),
        ),
      ],
      data: (allEntries) {
        final urgentCount =
            allEntries.where((e) => _normalizePriorityBucket(e.priority) == 'urgente').length;
        final priorityCount =
            allEntries.where((e) => _normalizePriorityBucket(e.priority) == 'prioritario').length;
        final normalCount =
            allEntries.where((e) => _normalizePriorityBucket(e.priority) == 'normal').length;
        final distinctClinics = allEntries.map((e) => e.clinicId).toSet().length;

        final displayed = _waitListPriorityFilter == 'all'
            ? allEntries
            : allEntries
                .where((e) => _normalizePriorityBucket(e.priority) == _waitListPriorityFilter)
                .toList();

        // Agrupa visualmente por clínica quando "Todas as Clínicas" está selecionado,
        // preservando a posição real de cada paciente na fila de sua clínica.
        final List<Widget> listWidgets = [];
        if (isAllClinics && displayed.isNotEmpty) {
          final grouped = <String, List<WaitListEntry>>{};
          for (final entry in displayed) {
            grouped.putIfAbsent(entry.clinicId, () => []).add(entry);
          }
          for (final clinicEntries in grouped.values) {
            final first = clinicEntries.first;
            final clinicLabel = Clinic.resolveDisplayName(
              clinicId: first.clinicId,
              clinicName: first.clinicName,
              clinics: state.clinics,
            );
            listWidgets.add(
              Padding(
                padding: const EdgeInsets.only(top: 6, bottom: 8),
                child: Row(
                  children: [
                    Icon(Icons.local_hospital_outlined, size: 16, color: cs.primary),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        clinicLabel,
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13.5,
                          color: cs.primary,
                        ),
                      ),
                    ),
                    Text(
                      '${clinicEntries.length} na fila',
                      style: TextStyle(
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            );
            for (var i = 0; i < clinicEntries.length; i++) {
              final entry = clinicEntries[i];
              listWidgets.add(
                WaitListEntryCard(
                  entry: entry,
                  position: entry.queuePosition ?? (i + 1),
                  providerClinicScope: clinicScope,
                  showClinicName: false,
                  canManageAgenda: canManageAgenda,
                  onTap: () => _openAppointmentForWaitListEntry(entry, state),
                ),
              );
            }
          }
        } else {
          for (var i = 0; i < displayed.length; i++) {
            final entry = displayed[i];
            listWidgets.add(
              WaitListEntryCard(
                entry: entry,
                position: entry.queuePosition ?? (i + 1),
                providerClinicScope: clinicScope,
                showClinicName: false,
                canManageAgenda: canManageAgenda,
                onTap: () => _openAppointmentForWaitListEntry(entry, state),
              ),
            );
          }
        }

        return [
          SliverToBoxAdapter(
            child: Container(
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
              decoration: BoxDecoration(
                color: cs.surface,
                border: Border(bottom: BorderSide(color: cs.outlineVariant)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      _StatTile(
                        label: 'Na Fila',
                        value: '${allEntries.length}',
                        color: cs.primary,
                        icon: Icons.hourglass_top_rounded,
                      ),
                      const SizedBox(width: 8),
                      _StatTile(
                        label: 'Urgentes',
                        value: '$urgentCount',
                        color: dangerColor,
                        icon: Icons.priority_high_rounded,
                      ),
                      const SizedBox(width: 8),
                      _StatTile(
                        label: isAllClinics ? 'Clínicas' : 'Prioritários',
                        value: isAllClinics ? '$distinctClinics' : '$priorityCount',
                        color: warningColor,
                        icon: isAllClinics
                            ? Icons.local_hospital_outlined
                            : Icons.star_outline_rounded,
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: Text('Todos (${allEntries.length})'),
                        selected: _waitListPriorityFilter == 'all',
                        onSelected: (_) => setState(() => _waitListPriorityFilter = 'all'),
                      ),
                      ChoiceChip(
                        label: Text('Urgente ($urgentCount)'),
                        selected: _waitListPriorityFilter == 'urgente',
                        onSelected: (_) => setState(() => _waitListPriorityFilter = 'urgente'),
                      ),
                      ChoiceChip(
                        label: Text('Prioritário ($priorityCount)'),
                        selected: _waitListPriorityFilter == 'prioritario',
                        onSelected: (_) => setState(() => _waitListPriorityFilter = 'prioritario'),
                      ),
                      ChoiceChip(
                        label: Text('Normal ($normalCount)'),
                        selected: _waitListPriorityFilter == 'normal',
                        onSelected: (_) => setState(() => _waitListPriorityFilter = 'normal'),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          if (listWidgets.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 48),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(
                      Icons.hourglass_empty_rounded,
                      size: 56,
                      color: cs.onSurfaceVariant.withValues(alpha: 0.45),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      allEntries.isEmpty
                          ? (isAllClinics
                              ? 'Nenhum paciente aguardando na lista de espera.'
                              : 'Nenhum paciente aguardando nesta clínica.')
                          : 'Nenhum paciente encontrado para o filtro selecionado.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontSize: 15,
                        fontWeight: FontWeight.w600,
                        color: cs.onSurfaceVariant,
                      ),
                    ),
                    if (canManageAgenda && allEntries.isEmpty) ...[
                      const SizedBox(height: 16),
                      FilledButton.icon(
                        onPressed: () => showAddWaitListEntryDialog(
                          context,
                          ref,
                          initialClinicId: state.selectedClinic?.id,
                          providerClinicScope: clinicScope,
                        ),
                        icon: const Icon(Icons.person_add_alt_1),
                        label: const Text('Adicionar à Lista de Espera'),
                      ),
                    ],
                  ],
                ),
              ),
            )
          else
            SliverPadding(
              padding: const EdgeInsets.fromLTRB(16, 12, 16, 92),
              sliver: SliverList.builder(
                itemCount: listWidgets.length,
                itemBuilder: (_, index) => listWidgets[index],
              ),
            ),
        ];
      },
    );
  }

  Widget _buildWaitingRoomBanner(
    List<Appointment> waiting,
    AppointmentViewModel notifier,
    List<Clinic> clinics, {
    bool canStartFinish = true,
  }) {
    final cs = Theme.of(context).colorScheme;
    const waitingColor = Color(0xFF818CF8);
    final now = DateTime.now();
    final currentUser = ref.watch(authViewModelProvider).user;
    final isStudent = currentUser?.role == UserRole.aluno;

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
      decoration: BoxDecoration(
        color: waitingColor.withValues(alpha: 0.10),
        border: Border(top: BorderSide(color: waitingColor.withValues(alpha: 0.35))),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.hail_rounded, size: 17, color: waitingColor),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'SALA DE ESPERA — ${waiting.length} paciente(s) aguardando na recepção',
                  style: const TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                    color: waitingColor,
                    letterSpacing: 0.3,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 58 * MediaQuery.textScalerOf(context).scale(1).clamp(1.0, 1.4),
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: waiting.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (itemCtx, idx) {
                final appt = waiting[idx];
                final timing = computePatientTimingMetrics(appt, now: now);
                final dangerColor = AppTheme.dangerColor(context);
                final waitLabel = timing.waitingLabel ??
                    '${formatCompactDurationMinutes(now.difference((appt.arrivalTime ?? appt.startTime).toLocal()).inMinutes)} de espera';
                final clinicLabel = Clinic.resolveDisplayName(
                  clinicId: appt.clinicId,
                  clinicName: appt.clinicName,
                  clinics: clinics,
                );
                final hasAssignedStudent = appt.studentId != null && appt.studentId!.isNotEmpty;
                final isAssignedToCurrentStudent =
                    isStudent && currentUser != null && appt.studentId == currentUser.id;
                final canClaimWaiting = isStudent && !hasAssignedStudent;
                final canStartWaiting =
                    canStartFinish && (!isStudent || isAssignedToCurrentStudent);

                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: cs.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(
                      color: timing.isPatientLate
                          ? dangerColor.withValues(alpha: 0.55)
                          : waitingColor.withValues(alpha: 0.45),
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            appt.patientName,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: cs.onSurface),
                          ),
                          Text.rich(
                            TextSpan(
                              style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                              children: [
                                TextSpan(
                                  text: hasAssignedStudent
                                      ? '$clinicLabel • $waitLabel'
                                      : '$clinicLabel • $waitLabel • Aguardando aluno',
                                ),
                                if (timing.isPatientLate)
                                  TextSpan(
                                    text: ' • ${timing.delayLabel}',
                                    style: TextStyle(
                                      color: dangerColor,
                                      fontWeight: FontWeight.w800,
                                    ),
                                  ),
                              ],
                            ),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                      if (canClaimWaiting) ...[
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                            minimumSize: const Size(0, 30),
                            visualDensity: VisualDensity.compact,
                            backgroundColor: Colors.teal.withValues(alpha: 0.16),
                            foregroundColor: Colors.teal.shade800,
                          ),
                          onPressed: () async {
                            final claimed = await showClaimAppointmentDialog(
                              context: context,
                              ref: ref,
                              appointment: appt,
                            );
                            if (claimed && mounted) {
                              ScaffoldMessenger.of(context).showSnackBar(
                                SnackBar(
                                  content: Text('Atendimento de ${appt.patientName} assumido! Prontuário liberado.'),
                                  backgroundColor: Colors.green,
                                ),
                              );
                            }
                          },
                          child: const Text('Assumir', style: TextStyle(fontSize: 11.5)),
                        ),
                      ] else if (canStartWaiting) ...[
                        const SizedBox(width: 8),
                        FilledButton.tonal(
                          style: FilledButton.styleFrom(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 0),
                            minimumSize: const Size(0, 30),
                            visualDensity: VisualDensity.compact,
                          ),
                          onPressed: () async {
                            try {
                              await notifier.registerStart(appt.id);
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(
                                    content: Text('Atendimento de ${appt.patientName} iniciado.'),
                                    backgroundColor: Colors.green,
                                  ),
                                );
                              }
                            } catch (e) {
                              if (mounted) {
                                ScaffoldMessenger.of(context).showSnackBar(
                                  SnackBar(content: Text('Erro: $e'), backgroundColor: Colors.red),
                                );
                              }
                            }
                          },
                          child: const Text('Iniciar', style: TextStyle(fontSize: 11.5)),
                        ),
                      ],
                    ],
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildWeeklyView(
    BuildContext context,
    DateTime selectedDate,
    List<Appointment> weekAppointments,
    Clinic? selectedClinic,
    Map<String, PatientAbsenceSummary> absenceMap, {
    Map<String, Patient> patientById = const {},
    bool canManageAgenda = true,
  }) {
    final cs = Theme.of(context).colorScheme;
    final monday = AppointmentViewModel.startOfWeek(selectedDate);
    final days = List.generate(7, (i) => monday.add(Duration(days: i)));
    final today = DateTime.now();

    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: days.map((day) {
          final dayAppts = weekAppointments.where((a) {
            final local = a.startTime.isUtc ? a.startTime.toLocal() : a.startTime;
            return local.year == day.year && local.month == day.month && local.day == day.day;
          }).toList()
            ..sort((a, b) {
              final timeCmp = a.startTime.compareTo(b.startTime);
              if (timeCmp != 0) return timeCmp;
              return a.patientName.toLowerCase().compareTo(b.patientName.toLowerCase());
            });

          final isToday = day.year == today.year && day.month == today.month && day.day == today.day;
          final dayName = DateFormat('EEE', 'pt_BR').format(day).toUpperCase();

          return Container(
            width: 225,
            margin: const EdgeInsets.only(right: 12),
            decoration: BoxDecoration(
              color: cs.surface,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(
                color: isToday ? cs.primary : cs.outlineVariant,
                width: isToday ? 1.5 : 1,
              ),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  decoration: BoxDecoration(
                    color: isToday
                        ? cs.primary.withValues(alpha: 0.14)
                        : cs.surfaceContainerHigh,
                    borderRadius: const BorderRadius.vertical(top: Radius.circular(13)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$dayName • ${DateFormat('dd/MM').format(day)}',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12.5,
                              color: isToday ? cs.primary : cs.onSurface,
                            ),
                          ),
                          Text(
                            '${dayAppts.length} consulta(s)',
                            style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                          ),
                        ],
                      ),
                      if (canManageAgenda)
                        IconButton(
                          tooltip: 'Agendar neste dia',
                          visualDensity: VisualDensity.compact,
                          icon: Icon(Icons.add_circle_outline, size: 19, color: cs.primary),
                          onPressed: () => context.push(
                            '/dashboard/agenda/add',
                            extra: {
                              'clinic': selectedClinic,
                              'time': DateTime(
                                day.year,
                                day.month,
                                day.day,
                                selectedClinic?.startHour ?? 8,
                                0,
                              ),
                            },
                          ),
                        ),
                    ],
                  ),
                ),
                if (dayAppts.isEmpty)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 36, horizontal: 12),
                    child: Center(
                      child: Text(
                        'Sem agendamentos',
                        style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                      ),
                    ),
                  )
                else
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (var idx = 0; idx < dayAppts.length; idx++) ...[
                          if (idx > 0) const SizedBox(height: 8),
                          Builder(
                            builder: (context) {
                              final appt = dayAppts[idx];
                              final localStart = appt.startTime.isUtc ? appt.startTime.toLocal() : appt.startTime;
                              final absence = absenceMap[appt.patientId];
                              final code = appt.patientProntuarioCode ??
                                  patientById[appt.patientId]?.displayProntuarioCode;
                              return InkWell(
                                borderRadius: BorderRadius.circular(10),
                                onTap: () => _showAppointmentDetails(appt),
                                child: Container(
                                  padding: const EdgeInsets.all(10),
                                  decoration: BoxDecoration(
                                    color: cs.surfaceContainerHigh,
                                    borderRadius: BorderRadius.circular(10),
                                    border: Border.all(color: cs.outlineVariant),
                                  ),
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                                        children: [
                                          Text(
                                            DateFormat('HH:mm').format(localStart),
                                            style: TextStyle(
                                              fontWeight: FontWeight.bold,
                                              fontSize: 12,
                                              color: cs.primary,
                                            ),
                                          ),
                                          _buildStatusChip(appt.status),
                                        ],
                                      ),
                                      const SizedBox(height: 5),
                                      Text(
                                        appt.patientName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: TextStyle(
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12.5,
                                          color: cs.onSurface,
                                        ),
                                      ),
                                      if (code != null && code.isNotEmpty)
                                        Padding(
                                          padding: const EdgeInsets.only(top: 2),
                                          child: Text(
                                            code,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 10,
                                              fontWeight: FontWeight.w700,
                                              color: cs.primary,
                                            ),
                                          ),
                                        ),
                                      if (appt.procedureName != null && appt.procedureName!.isNotEmpty)
                                        Text(
                                          appt.procedureName!,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
                                        ),
                                      if (absence != null && absence.hasAbsences) ...[
                                        const SizedBox(height: 5),
                                        AbsenceBadge(summary: absence),
                                      ],
                                    ],
                                  ),
                                ),
                              );
                            },
                          ),
                        ],
                      ],
                    ),
                  ),
              ],
            ),
          );
        }).toList(),
      ),
    );
  }

  Widget _buildClinicSelector(AppointmentState state, AppointmentViewModel notifier) {
    final cs = Theme.of(context).colorScheme;
    final vmClinics = ref.watch(clinicsViewModelProvider).valueOrNull
        ?.where((c) => c.isActive)
        .toList();
    final effectiveClinics = state.clinics.isNotEmpty
        ? state.clinics
        : (vmClinics ?? const <Clinic>[]);
    final safeSelectedClinic = state.selectedClinic != null &&
            effectiveClinics.contains(state.selectedClinic)
        ? state.selectedClinic
        : null;
    return Container(
      decoration: BoxDecoration(
        color: cs.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: cs.outlineVariant),
      ),
      padding: const EdgeInsets.symmetric(horizontal: 14),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<Clinic?>(
          value: safeSelectedClinic,
          isExpanded: true,
          dropdownColor: cs.surface,
          icon: Icon(Icons.expand_more, color: cs.primary),
          items: [
            DropdownMenuItem<Clinic?>(
              value: null,
              child: Row(
                children: [
                  Icon(Icons.auto_awesome_motion, size: 20, color: cs.primary),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(
                      'VISÃO GERAL (TODAS AS CLÍNICAS)',
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(fontWeight: FontWeight.bold, color: cs.primary),
                    ),
                  ),
                ],
              ),
            ),
            ...effectiveClinics.map(
              (clinic) => DropdownMenuItem<Clinic?>(
                value: clinic,
                child: Row(
                  children: [
                    Icon(Icons.local_hospital_outlined, size: 20, color: cs.onSurfaceVariant),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        clinic.name,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: cs.onSurface),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
          onChanged: (clinic) => notifier.selectClinic(clinic),
        ),
      ),
    );
  }

  Widget _buildDateNavigator(
    DateTime selectedDate,
    AgendaViewMode viewMode,
    AppointmentViewModel notifier,
  ) {
    final cs = Theme.of(context).colorScheme;
    final stepDays = viewMode == AgendaViewMode.week ? 7 : 1;

    final String formattedDate;
    if (viewMode == AgendaViewMode.week) {
      final monday = AppointmentViewModel.startOfWeek(selectedDate);
      final sunday = monday.add(const Duration(days: 6));
      formattedDate =
          'Semana: ${DateFormat('dd/MM').format(monday)} a ${DateFormat('dd/MM/yyyy').format(sunday)}';
    } else {
      final dayOfWeek = DateFormat('EEEE', 'pt_BR').format(selectedDate);
      final monthName = DateFormat('MMMM', 'pt_BR').format(selectedDate);
      formattedDate =
          '${dayOfWeek[0].toUpperCase()}${dayOfWeek.substring(1)}, ${selectedDate.day} de ${monthName[0].toUpperCase()}${monthName.substring(1)}';
    }

    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        IconButton.filledTonal(
          icon: const Icon(Icons.arrow_back_ios_new, size: 18),
          onPressed: () => notifier.selectDate(selectedDate.subtract(Duration(days: stepDays))),
        ),
        Expanded(
          child: InkWell(
            borderRadius: BorderRadius.circular(10),
            onTap: () => _selectDate(context, selectedDate, notifier),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              child: Column(
                children: [
                  Text(
                    formattedDate,
                    textAlign: TextAlign.center,
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: cs.onSurface),
                  ),
                  Text(
                    'Toque para escolher outra data',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
        ),
        IconButton.filledTonal(
          icon: const Icon(Icons.arrow_forward_ios, size: 18),
          onPressed: () => notifier.selectDate(selectedDate.add(Duration(days: stepDays))),
        ),
      ],
    );
  }

  Widget _buildSummaryDashboard(Map<String, dynamic> stats, {int waitingCount = 0}) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final dangerColor = AppTheme.dangerColor(context);

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          _StatTile(label: 'Agendados', value: '${stats['total']}', color: cs.primary, icon: Icons.people_outline),
          const SizedBox(width: 8),
          _StatTile(label: 'Na Recepção', value: '$waitingCount', color: const Color(0xFF818CF8), icon: Icons.hail_rounded),
          const SizedBox(width: 8),
          _StatTile(label: 'Atendidos', value: '${stats['completed']}', color: successColor, icon: Icons.task_alt),
          const SizedBox(width: 8),
          _StatTile(label: 'Faltas', value: '${stats['missed']}', color: dangerColor, icon: Icons.person_off_outlined),
        ],
      ),
    );
  }

  Widget _buildFreeSlotCard(
    TimeSlot slot,
    Clinic? selectedClinic, {
    bool canManageAgenda = true,
  }) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: successColor.withValues(alpha: 0.28)),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          leading: Container(
            width: 52,
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: successColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text(
              DateFormat('HH:mm').format(slot.startTime),
              style: TextStyle(fontWeight: FontWeight.bold, color: successColor),
            ),
          ),
          title: Text(
            slot.totalChairs > 1
                ? 'Horário Disponível (${slot.availableChairs}/${slot.totalChairs} cadeiras)'
                : 'Horário Disponível',
            style: TextStyle(color: successColor, fontWeight: FontWeight.bold, fontSize: 13),
          ),
          trailing: canManageAgenda
              ? Icon(Icons.add_circle_outline, color: successColor, size: 20)
              : null,
          onTap: canManageAgenda
              ? () => context.push(
                    '/dashboard/agenda/add',
                    extra: {'clinic': selectedClinic, 'time': slot.startTime},
                  )
              : null,
        ),
      ),
    );
  }

  Widget _buildAppointmentCard(
    Appointment appt, {
    required bool showClinic,
    PatientAbsenceSummary? absenceSummary,
    String? prontuarioCode,
    bool canManageAgenda = true,
  }) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final dangerColor = AppTheme.dangerColor(context);
    final notifier = ref.read(appointmentViewModelProvider.notifier);
    final now = DateTime.now();
    final timing = computePatientTimingMetrics(appt, now: now);
    final bool isLate = (appt.status == AppointmentStatus.scheduled ||
            appt.status == AppointmentStatus.confirmed) &&
        appt.arrivalTime == null &&
        appt.startTime.toLocal().isBefore(now);
    final clinics = ref.read(appointmentViewModelProvider).clinics;
    final clinicLabel = Clinic.resolveDisplayName(
      clinicId: appt.clinicId,
      clinicName: appt.clinicName,
      clinics: clinics,
    );
    final displayPatient = appt.patientName.trim().isNotEmpty
        ? appt.patientName.toUpperCase()
        : 'PACIENTE NÃO INFORMADO';

    final leadColor = isLate ? dangerColor : cs.primary;
    final currentUser = ref.read(authViewModelProvider).user;
    final isStudent = currentUser?.role == UserRole.aluno;
    final isUnassigned = appt.studentId == null || appt.studentId!.isEmpty;
    final isTerminal = appt.status == AppointmentStatus.completed ||
        appt.status == AppointmentStatus.cancelled ||
        appt.status == AppointmentStatus.noShow ||
        appt.status == AppointmentStatus.missed;
    final canQuickCheckIn = canManageAgenda &&
        appt.arrivalTime == null &&
        (appt.status == AppointmentStatus.scheduled || appt.status == AppointmentStatus.confirmed);
    final canQuickClaim = isStudent && isUnassigned && appt.status == AppointmentStatus.arrived;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: isLate ? dangerColor.withValues(alpha: 0.6) : cs.outlineVariant,
          width: isLate ? 1.5 : 1,
        ),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: ListTile(
          contentPadding: const EdgeInsets.all(12),
          leading: Container(
            width: 54,
            padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
            alignment: Alignment.center,
            decoration: BoxDecoration(
              color: leadColor.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(9),
            ),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    DateFormat('HH:mm').format(appt.startTime.toLocal()),
                    style: TextStyle(fontWeight: FontWeight.bold, color: leadColor, fontSize: 14),
                  ),
                  Text(
                    DateFormat('HH:mm').format(appt.endTime.toLocal()),
                    style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
          title: Wrap(
            spacing: 6,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Text(
                displayPatient,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                  color: cs.onSurface,
                ),
              ),
              if (prontuarioCode != null && prontuarioCode.isNotEmpty)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    prontuarioCode,
                    style: TextStyle(
                      fontSize: 10,
                      fontFamily: 'monospace',
                      fontWeight: FontWeight.w800,
                      color: cs.primary,
                    ),
                  ),
                ),
              if (isUnassigned && !isTerminal)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.amber.shade700.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(color: Colors.amber.shade700.withValues(alpha: 0.4)),
                  ),
                  child: Text(
                    'Aguardando aluno',
                    style: TextStyle(
                      color: Colors.amber.shade800,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              if (absenceSummary != null && absenceSummary.hasAbsences)
                AbsenceBadge(summary: absenceSummary),
              if (timing.isWaiting)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: const Color(0xFF818CF8).withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    timing.waitingLabel!,
                    style: const TextStyle(
                      color: Color(0xFF4F46E5),
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              if (timing.isPatientLate)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: dangerColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    timing.delayLabel!,
                    style: TextStyle(color: dangerColor, fontSize: 10, fontWeight: FontWeight.bold),
                  ),
                ),
            ],
          ),
          subtitle: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 4),
              Text(
                appt.procedureName ?? 'Avaliação',
                style: TextStyle(color: cs.onSurfaceVariant, fontSize: 12),
              ),
              Text(
                'Local: $clinicLabel',
                style: TextStyle(fontSize: 11.5, color: cs.primary, fontWeight: FontWeight.w700),
              ),
              Text(
                'Responsável (Dupla): ${appt.studentName ?? "Aguardando aluno"}',
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
              ),
              if (appt.arrivalTime != null)
                Text(
                  'Chegada: ${DateFormat('HH:mm').format(appt.arrivalTime!.toLocal())}',
                  style: TextStyle(fontSize: 10.5, color: successColor, fontWeight: FontWeight.bold),
                ),
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (canQuickClaim)
                IconButton(
                  tooltip: 'Assumir Atendimento',
                  icon: const Icon(Icons.assignment_ind_outlined, color: Color(0xFF006494), size: 21),
                  onPressed: () async {
                    final claimed = await showClaimAppointmentDialog(
                      context: context,
                      ref: ref,
                      appointment: appt,
                    );
                    if (claimed && mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(
                        SnackBar(
                          content: Text('Atendimento de ${appt.patientName} assumido! Prontuário liberado.'),
                          backgroundColor: Colors.green,
                        ),
                      );
                    }
                  },
                ),
              if (canQuickCheckIn)
                IconButton(
                  tooltip: 'Check-in Recepção (Paciente Chegou)',
                  icon: Icon(Icons.hail_rounded, color: cs.tertiary, size: 20),
                  onPressed: () async {
                    try {
                      await notifier.registerArrival(appt.id);
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text('Chegada de ${appt.patientName} registrada na recepção!'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    } catch (e) {
                      if (mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Erro: $e'), backgroundColor: Colors.red),
                        );
                      }
                    }
                  },
                ),
              _buildStatusChip(appt.status),
            ],
          ),
          onTap: () => _showAppointmentDetails(appt),
        ),
      ),
    );
  }

  Future<void> _openWhatsAppConfirmation(
    Appointment appt,
    String clinicLabel,
  ) async {
    final patients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    Patient? patient = patients.where((p) => p.id == appt.patientId).firstOrNull;
    if (patient == null) {
      try {
        patient = await ref.read(patientRepositoryProvider).getPatientById(appt.patientId);
      } catch (_) {}
    }
    if (!mounted) return;
    final message = WhatsAppLauncher.buildAppointmentReminderMessage(
      patientName: appt.patientName,
      startTime: appt.startTime,
      clinicName: clinicLabel,
      procedureName: appt.procedureName,
      studentName: appt.studentName,
    );

    final uri = WhatsAppLauncher.buildWhatsAppUri(
      phone: patient?.phone,
      message: message,
    );

    if (uri == null) {
      if (!mounted) return;
      await Clipboard.setData(ClipboardData(text: message));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Paciente sem telefone válido cadastrado. A mensagem de confirmação foi copiada para a área de transferência.',
          ),
          backgroundColor: Colors.orange,
          duration: Duration(seconds: 5),
        ),
      );
      return;
    }

    final opened = await WhatsAppLauncher.openUri(uri);
    if (!mounted) return;
    if (opened) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Abrindo WhatsApp para ${appt.patientName}...'),
          backgroundColor: const Color(0xFF16A34A),
        ),
      );
    } else {
      await Clipboard.setData(ClipboardData(text: '$message\n\nLink: $uri'));
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Não foi possível abrir o WhatsApp automaticamente. Link e mensagem copiados para a área de transferência.',
          ),
          backgroundColor: Colors.orange,
          duration: Duration(seconds: 5),
        ),
      );
    }
  }

  void _showAppointmentDetails(Appointment appt) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final warningColor = AppTheme.warningColor(context);
    final dangerColor = AppTheme.dangerColor(context);
    final notifier = ref.read(appointmentViewModelProvider.notifier);
    final clinics = ref.read(appointmentViewModelProvider).clinics;
    final currentUser = ref.read(authViewModelProvider).user;
    final role = currentUser?.role;
    final canManageAgenda = role?.canManageAgenda ?? false;
    final canStartFinish = role?.canStartFinishAppointment ?? false;
    final isStudent = role == UserRole.aluno;
    final isUnassigned = appt.studentId == null || appt.studentId!.isEmpty;
    final isAssignedToMe = !isUnassigned && currentUser != null && appt.studentId == currentUser.id;
    final isTerminal = appt.status == AppointmentStatus.completed ||
        appt.status == AppointmentStatus.cancelled ||
        appt.status == AppointmentStatus.noShow ||
        appt.status == AppointmentStatus.missed;
    final canStudentClaim = isStudent && isUnassigned && appt.status == AppointmentStatus.arrived;
    final canActOnStartFinish = canManageAgenda || (canStartFinish && isAssignedToMe);
    final absenceSummary = ref.read(patientAbsenceMapProvider)[appt.patientId];
    final patients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    final matchedPatient = patients.where((p) => p.id == appt.patientId).firstOrNull;
    final resolvedCode = appt.patientProntuarioCode ?? matchedPatient?.displayProntuarioCode;
    final clinicLabel = Clinic.resolveDisplayName(
      clinicId: appt.clinicId,
      clinicName: appt.clinicName,
      clinics: clinics,
    );
    final displayPatient = appt.patientName.trim().isNotEmpty
        ? appt.patientName.toUpperCase()
        : 'PACIENTE NÃO INFORMADO';

    final timing = computePatientTimingMetrics(appt);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(24))),
      builder: (context) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    displayPatient,
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: cs.primary),
                  ),
                ),
                _buildStatusChip(appt.status),
              ],
            ),
            if (timing.isWaiting || timing.isPatientLate) ...[
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  if (timing.isWaiting)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: const Color(0xFF818CF8).withValues(alpha: 0.16),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(Icons.hourglass_top_rounded, size: 14, color: Color(0xFF4F46E5)),
                          const SizedBox(width: 4),
                          Text(
                            timing.waitingLabel!,
                            style: const TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: Color(0xFF4F46E5),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (timing.isPatientLate)
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: dangerColor.withValues(alpha: 0.14),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.schedule_outlined, size: 14, color: dangerColor),
                          const SizedBox(width: 4),
                          Text(
                            timing.delayLabel!,
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: dangerColor,
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ],
            if (absenceSummary != null && absenceSummary.hasAbsences) ...[
              const SizedBox(height: 12),
              AbsenceBadge(summary: absenceSummary, detailed: true),
            ],
            const SizedBox(height: 18),
            if (resolvedCode != null && resolvedCode.isNotEmpty)
              _infoRow(
                Icons.badge_outlined,
                'Prontuário',
                resolvedCode,
              ),
            _infoRow(Icons.local_hospital_outlined, 'Local (Clínica)', clinicLabel),
            _infoRow(Icons.access_time, 'Horário', '${DateFormat('dd/MM/yyyy HH:mm').format(appt.startTime.toLocal())} às ${DateFormat('HH:mm').format(appt.endTime.toLocal())}'),
            _infoRow(Icons.medical_services_outlined, 'Procedimento', appt.procedureName ?? 'Avaliação Geral'),
            _infoRow(Icons.school_outlined, 'Responsável (Dupla / Aluno)', appt.studentName ?? 'Aguardando aluno'),
            _infoRow(Icons.person_outline, 'Supervisor (Professor)', appt.professorName ?? 'Não atribuído'),
            if (appt.notes != null && appt.notes!.isNotEmpty) _infoRow(Icons.notes, 'Observações', appt.notes!),
            const SizedBox(height: 20),
            Text('Ações do Agendamento', style: TextStyle(fontWeight: FontWeight.bold, color: cs.onSurfaceVariant)),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _ActionBtn(
                  icon: Icons.folder_shared_outlined,
                  label: 'Abrir Prontuário',
                  color: cs.primary,
                  onPressed: () {
                    Navigator.pop(context);
                    _openPatientProntuario(appt);
                  },
                ),
                if (canStudentClaim)
                  _ActionBtn(
                    icon: Icons.assignment_ind_outlined,
                    label: 'Assumir Atendimento',
                    color: Colors.teal.shade700,
                    onPressed: () async {
                      Navigator.pop(context);
                      final claimed = await showClaimAppointmentDialog(
                        context: this.context,
                        ref: ref,
                        appointment: appt,
                      );
                      if (claimed && mounted) {
                        ScaffoldMessenger.of(this.context).showSnackBar(
                          SnackBar(
                            content: Text('Atendimento de ${appt.patientName} assumido! Prontuário liberado.'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    },
                  ),
                if (canManageAgenda && !isTerminal)
                  _ActionBtn(
                    icon: Icons.school_outlined,
                    label: isUnassigned ? 'Atribuir Aluno' : 'Trocar Aluno',
                    color: const Color(0xFF006494),
                    onPressed: () async {
                      Navigator.pop(context);
                      final assigned = await showAssignStudentDialog(
                        context: this.context,
                        ref: ref,
                        appointment: appt,
                      );
                      if (assigned && mounted) {
                        ScaffoldMessenger.of(this.context).showSnackBar(
                          const SnackBar(
                            content: Text('Aluno atribuído ao agendamento com sucesso.'),
                            backgroundColor: Colors.green,
                          ),
                        );
                      }
                    },
                  ),
                if (canManageAgenda &&
                    _canUseWhatsApp(role) &&
                    appt.status != AppointmentStatus.completed &&
                    appt.status != AppointmentStatus.cancelled)
                  _ActionBtn(
                    icon: Icons.chat_outlined,
                    label: 'Confirmar via WhatsApp',
                    color: const Color(0xFF22C55E),
                    onPressed: () {
                      Navigator.pop(context);
                      _openWhatsAppConfirmation(appt, clinicLabel);
                    },
                  ),
                if (canManageAgenda &&
                    (appt.status == AppointmentStatus.scheduled ||
                        appt.status == AppointmentStatus.confirmed))
                  _ActionBtn(
                    icon: Icons.notifications_active_outlined,
                    label: 'Registrar Lembrete',
                    color: const Color(0xFF0EA5E9),
                    onPressed: () {
                      Navigator.pop(context);
                      _sendAppointmentReminder(appt, clinicLabel);
                    },
                  ),
                if (canManageAgenda &&
                    appt.status != AppointmentStatus.completed &&
                    appt.status != AppointmentStatus.cancelled)
                  _ActionBtn(
                    icon: Icons.edit_calendar_outlined,
                    label: 'Reagendar',
                    color: const Color(0xFFA78BFA),
                    onPressed: () {
                      Navigator.pop(context);
                      _showRescheduleDialog(appt, notifier);
                    },
                  ),
                if (canManageAgenda &&
                    appt.arrivalTime == null &&
                    !isTerminal)
                  _ActionBtn(
                    icon: Icons.hail,
                    label: 'Registrar Chegada',
                    color: cs.tertiary,
                    onPressed: () => _runAppointmentAction(
                      sheetContext: context,
                      action: () => notifier.registerArrival(appt.id),
                      successMessage: 'Chegada registrada com sucesso.',
                    ),
                  ),
                if (canActOnStartFinish &&
                    (appt.status == AppointmentStatus.scheduled ||
                        appt.status == AppointmentStatus.confirmed ||
                        appt.status == AppointmentStatus.arrived))
                  _ActionBtn(
                    icon: Icons.play_arrow,
                    label: 'Iniciar Atendimento',
                    color: warningColor,
                    onPressed: () => _runAppointmentAction(
                      sheetContext: context,
                      action: () => notifier.registerStart(appt.id),
                      successMessage: 'Atendimento iniciado.',
                    ),
                  ),
                if (canActOnStartFinish && appt.status == AppointmentStatus.inProgress)
                  _ActionBtn(
                    icon: Icons.done_all,
                    label: 'Finalizar Atendimento',
                    color: successColor,
                    onPressed: () => _runAppointmentAction(
                      sheetContext: context,
                      action: () => notifier.registerFinish(appt.id),
                      successMessage: 'Atendimento finalizado.',
                    ),
                  ),
                if (canManageAgenda && appt.status == AppointmentStatus.scheduled)
                  _ActionBtn(
                    icon: Icons.check_circle,
                    label: 'Confirmar',
                    color: cs.secondary,
                    onPressed: () => _runAppointmentAction(
                      sheetContext: context,
                      action: () => notifier.updateStatus(appt.id, AppointmentStatus.confirmed),
                      successMessage: 'Agendamento confirmado.',
                    ),
                  ),
                if (canManageAgenda &&
                    appt.status != AppointmentStatus.noShow &&
                    appt.status != AppointmentStatus.missed &&
                    appt.status != AppointmentStatus.completed)
                  _ActionBtn(
                    icon: Icons.person_off,
                    label: 'Falta',
                    color: dangerColor,
                    onPressed: () => _runAppointmentAction(
                      sheetContext: context,
                      action: () => notifier.updateStatus(appt.id, AppointmentStatus.noShow),
                      successMessage: 'Falta registrada com sucesso.',
                      onSuccess: () => _offerWaitListSuggestions(appt, clinics),
                    ),
                  ),
                if (canManageAgenda &&
                    appt.status != AppointmentStatus.inProgress &&
                    appt.status != AppointmentStatus.completed)
                  _ActionBtn(
                    icon: Icons.hourglass_top_rounded,
                    label: 'Adicionar à Lista de Espera',
                    color: const Color(0xFFD97706),
                    onPressed: () {
                      Navigator.pop(context);
                      showAddWaitListEntryDialog(
                        this.context,
                        ref,
                        initialClinicId: appt.clinicId,
                        initialPatientId: appt.patientId,
                        initialPatientName: appt.patientName,
                        providerClinicScope:
                            ref.read(appointmentViewModelProvider).selectedClinic?.id ?? '',
                      );
                    },
                  ),
                if (canManageAgenda &&
                    appt.status != AppointmentStatus.cancelled &&
                    appt.status != AppointmentStatus.completed)
                  _ActionBtn(
                    icon: Icons.cancel,
                    label: 'Cancelar',
                    color: cs.onSurfaceVariant,
                    onPressed: () => _runAppointmentAction(
                      sheetContext: context,
                      action: () => notifier.updateStatus(appt.id, AppointmentStatus.cancelled),
                      successMessage: 'Agendamento cancelado.',
                      onSuccess: () => _offerWaitListSuggestions(appt, clinics),
                    ),
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Future<void> _openAppointmentForWaitListEntry(
    WaitListEntry entry,
    AppointmentState state,
  ) async {
    final byId = <String, Appointment>{};
    for (final a in state.appointments.valueOrNull ?? const <Appointment>[]) {
      byId[a.id] = a;
    }
    for (final a in state.institutionalAppointments.valueOrNull ?? const <Appointment>[]) {
      byId[a.id] = a;
    }
    final List<Appointment> allAppts;
    final cachedAll = ref.read(allAppointmentsProvider).valueOrNull;
    if (cachedAll != null) {
      allAppts = cachedAll;
    } else {
      List<Appointment> loaded;
      try {
        loaded = await ref.read(allAppointmentsProvider.future);
      } catch (_) {
        loaded = const <Appointment>[];
      }
      allAppts = loaded;
    }
    if (!mounted) return;
    for (final a in allAppts) {
      byId.putIfAbsent(a.id, () => a);
    }

    final matched = findBestAppointmentForWaitListEntry(
      entry,
      byId.values,
      state.clinics,
    );
    if (matched != null) {
      _showAppointmentDetails(matched);
      return;
    }

    _showWaitListEntryFallbackSheet(entry, state);
  }

  void _showWaitListEntryFallbackSheet(
    WaitListEntry entry,
    AppointmentState state,
  ) {
    final cs = Theme.of(context).colorScheme;
    final canManageAgenda =
        ref.read(authViewModelProvider).user?.role.canManageAgenda ?? false;
    final patients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    final matchedPatient = patients.where((p) => p.id == entry.patientId).firstOrNull;
    final clinicLabel = Clinic.resolveDisplayName(
      clinicId: entry.clinicId,
      clinicName: entry.clinicName,
      clinics: state.clinics,
    );
    final clinicScope = state.selectedClinic?.id ?? '';
    final displayPatient = entry.patientName.trim().isNotEmpty
        ? entry.patientName.toUpperCase()
        : 'PACIENTE NÃO INFORMADO';

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Expanded(
                  child: Text(
                    displayPatient,
                    style: TextStyle(fontSize: 19, fontWeight: FontWeight.bold, color: cs.primary),
                  ),
                ),
                const Chip(
                  label: Text(
                    'Lista de Espera',
                    style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            if (matchedPatient != null)
              _infoRow(Icons.badge_outlined, 'Prontuário', matchedPatient.displayProntuarioCode),
            _infoRow(Icons.local_hospital_outlined, 'Local (Clínica)', clinicLabel),
            _infoRow(Icons.medical_services_outlined, 'Especialidade', entry.displaySpecialty),
            _infoRow(Icons.flag_outlined, 'Prioridade', entry.priority),
            if (entry.observation != null && entry.observation!.trim().isNotEmpty)
              _infoRow(Icons.notes, 'Observações', entry.observation!.trim()),
            const SizedBox(height: 12),
            Text(
              'Este paciente ainda não possui agendamento vinculado na agenda.',
              style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
            ),
            const SizedBox(height: 18),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                _ActionBtn(
                  icon: Icons.folder_shared_outlined,
                  label: 'Abrir Prontuário',
                  color: cs.primary,
                  onPressed: () {
                    Navigator.pop(sheetCtx);
                    _openPatientProntuarioById(entry.patientId, cachedPatient: matchedPatient);
                  },
                ),
                if (canManageAgenda)
                  _ActionBtn(
                    icon: Icons.calendar_today_outlined,
                    label: 'Agendar Agora',
                    color: AppTheme.successColor(context),
                    onPressed: () {
                      Navigator.pop(sheetCtx);
                      final matchedClinic =
                          state.clinics.where((c) => c.id == entry.clinicId).firstOrNull;
                      context.push(
                        '/dashboard/agenda/add',
                        extra: {
                          if (matchedClinic != null) 'clinic': matchedClinic,
                          'patientId': entry.patientId,
                          'patientName': entry.patientName,
                        },
                      );
                    },
                  ),
                if (canManageAgenda)
                  _ActionBtn(
                    icon: Icons.delete_outline,
                    label: 'Remover da Fila',
                    color: AppTheme.dangerColor(context),
                    onPressed: () async {
                      Navigator.pop(sheetCtx);
                      try {
                        await ref
                            .read(waitListViewModelProvider(clinicScope).notifier)
                            .resolve(entry.id, entryClinicId: entry.clinicId);
                      } catch (e) {
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Erro ao atualizar fila: $e'),
                              backgroundColor: Colors.red,
                            ),
                          );
                        }
                      }
                    },
                  ),
              ],
            ),
            const SizedBox(height: 16),
          ],
        ),
      ),
    );
  }

  Future<void> _openPatientProntuarioById(String patientId, {Patient? cachedPatient}) async {
    Patient? patient = cachedPatient;
    if (patient == null) {
      final patients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
      patient = patients.where((p) => p.id == patientId).firstOrNull;
    }
    if (patient == null) {
      try {
        patient = await ref.read(patientRepositoryProvider).getPatientById(patientId);
      } catch (_) {}
    }
    if (!mounted) return;
    if (patient == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Não foi possível carregar os dados cadastrais completos do paciente.'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }
    context.push('/dashboard/patients/prontuario', extra: patient);
  }

  Future<void> _openPatientProntuario(Appointment appt) =>
      _openPatientProntuarioById(appt.patientId);

  Future<void> _showRescheduleDialog(Appointment appt, AppointmentViewModel notifier) async {
    final localStart = appt.startTime.isUtc ? appt.startTime.toLocal() : appt.startTime;
    final duration = appt.endTime.difference(appt.startTime);
    final safeDuration = duration.inMinutes > 0 ? duration : const Duration(hours: 1);

    final firstDate = DateTime(2000);
    final lastDate = DateTime(2100);
    final clampedStart = localStart.isBefore(firstDate)
        ? firstDate
        : (localStart.isAfter(lastDate) ? lastDate : localStart);

    final pickedDate = await showDatePicker(
      context: context,
      initialDate: clampedStart,
      firstDate: firstDate,
      lastDate: lastDate,
      locale: const Locale('pt', 'BR'),
    );
    if (pickedDate == null || !mounted) return;

    final pickedTime = await showTimePicker(
      context: context,
      initialTime: TimeOfDay.fromDateTime(localStart),
    );
    if (pickedTime == null || !mounted) return;

    final newStart = DateTime(
      pickedDate.year,
      pickedDate.month,
      pickedDate.day,
      pickedTime.hour,
      pickedTime.minute,
    );
    final newEnd = newStart.add(safeDuration);

    final allAppts = ref.read(allAppointmentsProvider).valueOrNull ?? const <Appointment>[];
    final clinics = ref.read(appointmentViewModelProvider).clinics;
    final matchedClinic = clinics.where((c) => c.id == appt.clinicId).firstOrNull;
    final conflicts = detectScheduleConflicts(
      start: newStart,
      end: newEnd,
      clinicId: appt.clinicId,
      clinicName: appt.clinicName ?? matchedClinic?.name,
      clinicCapacity: matchedClinic?.capacity ?? 1,
      existingAppointments: allAppts,
      patientId: appt.patientId,
      studentId: appt.studentId,
      studentName: appt.studentName,
      professorId: appt.professorId,
      professorName: appt.professorName,
      ignoreAppointmentId: appt.id,
    );
    if (conflicts.isNotEmpty) {
      final proceed = await showDialog<bool>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Text('Conflito de Horário no Reagendamento'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Foram detectados os seguintes conflitos:'),
              const SizedBox(height: 8),
              ...conflicts.map((c) => Text('• ${c.message}', style: const TextStyle(fontSize: 13))),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx, false),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(dialogCtx, true),
              child: const Text('Tentar mesmo assim'),
            ),
          ],
        ),
      );
      if (proceed != true || !mounted) return;
    }

    try {
      await notifier.reschedule(appt.id, newStart, newEnd);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Consulta reagendada para ${DateFormat('dd/MM/yyyy HH:mm').format(newStart)}.'),
            backgroundColor: Colors.green,
          ),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _runAppointmentAction({
    required BuildContext sheetContext,
    required Future<void> Function() action,
    required String successMessage,
    Future<void> Function()? onSuccess,
  }) async {
    Navigator.pop(sheetContext);
    try {
      await action();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(successMessage), backgroundColor: Colors.green),
        );
      }
      if (onSuccess != null && mounted) {
        await onSuccess();
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(e.toString().replaceFirst('Exception: ', '')),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _sendAppointmentReminder(Appointment appt, String clinicLabel) async {
    try {
      final result = await ref.read(appointmentRepositoryProvider).sendReminder(appt.id);
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (dialogCtx) => AlertDialog(
          title: const Row(
            children: [
              Icon(Icons.notifications_active_rounded, color: Color(0xFF0EA5E9)),
              SizedBox(width: 8),
              Expanded(child: Text('Lembrete Registrado')),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Paciente: ${result.patientName}',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              if (result.patientPhone != null && result.patientPhone!.trim().isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Text('Telefone: ${result.patientPhone}'),
                ),
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: Theme.of(dialogCtx).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: SelectableText(result.reminderMessage),
              ),
            ],
          ),
          actions: [
            OutlinedButton.icon(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: result.reminderMessage));
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(
                      content: Text('Mensagem de lembrete copiada.'),
                      backgroundColor: Colors.green,
                    ),
                  );
                }
              },
              icon: const Icon(Icons.copy_rounded, size: 18),
              label: const Text('Copiar'),
            ),
            if (result.patientPhone != null && result.patientPhone!.trim().isNotEmpty)
              FilledButton.icon(
                onPressed: () {
                  Navigator.pop(dialogCtx);
                  _openWhatsAppConfirmation(appt, clinicLabel);
                },
                icon: const Icon(Icons.chat_outlined, size: 18),
                label: const Text('WhatsApp'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(dialogCtx),
              child: const Text('Fechar'),
            ),
          ],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Erro ao registrar lembrete: ${e.toString().replaceFirst('Exception: ', '')}'),
            backgroundColor: Colors.red,
          ),
        );
      }
    }
  }

  Future<void> _offerWaitListSuggestions(
    Appointment freedAppt,
    List<Clinic> clinics,
  ) async {
    List<WaitListSuggestion> suggestions;
    try {
      suggestions = await ref.read(waitListRepositoryProvider).getSuggestions(
            freedAppt.clinicId,
            procedureName: freedAppt.procedureName,
            excludePatientId: freedAppt.patientId,
            limit: 5,
          );
    } catch (_) {
      return;
    }

    if (!mounted || suggestions.isEmpty) return;

    final matchedClinic = clinics.where((c) => c.id == freedAppt.clinicId).firstOrNull;
    final timeFormatted = DateFormat('dd/MM HH:mm').format(freedAppt.startTime.toLocal());

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) => Padding(
        padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.auto_awesome_rounded, color: Color(0xFF0EA5E9)),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Vaga Liberada ($timeFormatted) — Sugestões da Fila',
                    style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close),
                  onPressed: () => Navigator.pop(sheetCtx),
                ),
              ],
            ),
            const SizedBox(height: 6),
            const Text(
              'Pacientes compatíveis da fila de espera ordenados por compatibilidade, prioridade e tempo de espera:',
              style: TextStyle(fontSize: 12, color: Colors.grey),
            ),
            const SizedBox(height: 12),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 360),
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: suggestions.length,
                separatorBuilder: (_, __) => const Divider(height: 1),
                itemBuilder: (_, idx) {
                  final s = suggestions[idx];
                  final prioLower = s.priority.toLowerCase();
                  final isUrgent = prioLower.contains('urg') ||
                      prioLower.contains('alta') ||
                      prioLower.contains('priorit') ||
                      prioLower.contains('prefer');
                  return ListTile(
                    contentPadding: const EdgeInsets.symmetric(vertical: 4),
                    leading: CircleAvatar(
                      backgroundColor: isUrgent
                          ? Colors.red.withValues(alpha: 0.14)
                          : Theme.of(sheetCtx).colorScheme.primaryContainer,
                      child: Text(
                        '${idx + 1}',
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: isUrgent ? Colors.red : Theme.of(sheetCtx).colorScheme.primary,
                        ),
                      ),
                    ),
                    title: Text(
                      s.patientName,
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      '${s.compatibilityReason} • Prioridade: ${s.priority} • Espera: ${s.waitDays}d'
                      '${s.patientPhone != null && s.patientPhone!.isNotEmpty ? ' • Tel: ${s.patientPhone}' : ''}',
                    ),
                    trailing: FilledButton.tonal(
                      onPressed: () {
                        Navigator.pop(sheetCtx);
                        context.push(
                          '/dashboard/agenda/add',
                          extra: {
                            if (matchedClinic != null) 'clinic': matchedClinic,
                            'time': freedAppt.startTime.toLocal(),
                            'patientId': s.patientId,
                            'patientName': s.patientName,
                          },
                        );
                      },
                      child: const Text('Encaixar'),
                    ),
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(IconData icon, String label, String value) {
    final cs = Theme.of(context).colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: cs.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label, style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant, fontWeight: FontWeight.bold)),
                Text(value, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w500, color: cs.onSurface)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusChip(AppointmentStatus status) {
    final cs = Theme.of(context).colorScheme;
    final Color color;
    switch (status) {
      case AppointmentStatus.scheduled:
        color = cs.tertiary;
        break;
      case AppointmentStatus.confirmed:
        color = cs.primary;
        break;
      case AppointmentStatus.arrived:
        color = const Color(0xFF818CF8);
        break;
      case AppointmentStatus.inProgress:
        color = AppTheme.warningColor(context);
        break;
      case AppointmentStatus.completed:
        color = AppTheme.successColor(context);
        break;
      case AppointmentStatus.cancelled:
        color = cs.onSurfaceVariant;
        break;
      case AppointmentStatus.noShow:
      case AppointmentStatus.missed:
        color = AppTheme.dangerColor(context);
        break;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        status.displayName,
        style: TextStyle(color: color, fontSize: 10, fontWeight: FontWeight.bold),
      ),
    );
  }

  Widget _buildEmptyState() {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.event_note, size: 64, color: cs.outlineVariant),
          const SizedBox(height: 16),
          Text('Nenhum agendamento para este dia.', style: TextStyle(color: cs.onSurfaceVariant, fontSize: 15)),
        ],
      ),
    );
  }

  Widget _buildErrorState(
    String error,
    AppointmentViewModel notifier, {
    VoidCallback? onRetry,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.cloud_off, color: cs.error, size: 48),
            const SizedBox(height: 16),
            Text(
              'Erro na conexão: $error',
              style: TextStyle(color: cs.error),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: onRetry ?? () => notifier.refresh(),
              child: const Text('Tentar Novamente'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _selectDate(BuildContext context, DateTime selectedDate, AppointmentViewModel notifier) async {
    final firstDate = DateTime(2000);
    final lastDate = DateTime(2100);
    final clampedInitial = selectedDate.isBefore(firstDate)
        ? firstDate
        : (selectedDate.isAfter(lastDate) ? lastDate : selectedDate);
    final picked = await showDatePicker(
      context: context,
      initialDate: clampedInitial,
      firstDate: firstDate,
      lastDate: lastDate,
      locale: const Locale('pt', 'BR'),
    );
    if (picked != null && mounted) notifier.selectDate(picked);
  }
}

class _StatTile extends StatelessWidget {
  final String label;
  final String value;
  final Color color;
  final IconData icon;
  const _StatTile({required this.label, required this.value, required this.color, required this.icon});
  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Expanded(
      child: Container(
        padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
        decoration: BoxDecoration(
          color: cs.surface,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: cs.outlineVariant),
        ),
        child: Column(
          children: [
            Icon(icon, size: 15, color: color),
            const SizedBox(height: 4),
            Text(value, style: TextStyle(fontWeight: FontWeight.bold, color: color, fontSize: 17)),
            Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 9.5, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
  }
}

class _ActionBtn extends StatelessWidget {
  final IconData icon;
  final String label;
  final Color color;
  final VoidCallback onPressed;
  const _ActionBtn({required this.icon, required this.label, required this.color, required this.onPressed});
  @override
  Widget build(BuildContext context) {
    return OutlinedButton.icon(
      onPressed: onPressed,
      icon: Icon(icon, size: 18),
      label: Text(label, style: const TextStyle(fontSize: 12)),
      style: OutlinedButton.styleFrom(
        foregroundColor: color,
        side: BorderSide(color: color),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
    );
  }
}
