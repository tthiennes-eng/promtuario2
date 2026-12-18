import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:promt/core/theme/app_theme.dart';
import 'package:promt/core/utils/whatsapp_launcher.dart';
import 'package:promt/core/widgets/sync_now_button.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/services/agenda_helpers.dart';
import 'package:promt/features/agenda/presentation/viewmodels/appointment_viewmodel.dart';
import 'package:promt/features/agenda/presentation/widgets/absence_badge.dart';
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

  bool _canUseWhatsApp(UserRole? role) {
    return role == null ||
        role == UserRole.admin ||
        role == UserRole.coordenador ||
        role == UserRole.recepcionista ||
        role == UserRole.professor;
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    final state = ref.watch(appointmentViewModelProvider);
    final notifier = ref.read(appointmentViewModelProvider.notifier);
    final stats = notifier.getDayStats();
    final absenceMap = ref.watch(patientAbsenceMapProvider);

    final List<Appointment> loadedAppointments = state.appointments.value ?? const [];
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
    final canManageAgenda =
        ref.watch(authViewModelProvider).user?.role.canManageAgenda ?? true;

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
            },
          ),
        ],
      ),
      body: Column(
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
                      'Modo Aluno: agenda somente leitura — você pode abrir o prontuário e marcar início ou fim do atendimento.',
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
                Row(
                  children: [
                    Expanded(child: _buildClinicSelector(state, notifier)),
                    const SizedBox(width: 12),
                    SegmentedButton<AgendaViewMode>(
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
                      ],
                      selected: {state.viewMode},
                      onSelectionChanged: (sel) => notifier.setViewMode(sel.first),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                _buildDateNavigator(state.selectedDate, state.viewMode, notifier),
              ],
            ),
          ),
          _buildSummaryDashboard(stats, waitingCount: waitingPatients.length),
          if (waitingPatients.isNotEmpty)
            _buildWaitingRoomBanner(
              waitingPatients,
              notifier,
              state.clinics,
              canStartFinish: ref.watch(authViewModelProvider).user?.role.canStartFinishAppointment ?? true,
            ),
          const Divider(height: 1),
          Expanded(
            child: state.appointments.when(
              data: (_) {
                if (state.viewMode == AgendaViewMode.week) {
                  return _buildWeeklyView(
                    context,
                    state.selectedDate,
                    loadedAppointments,
                    state.selectedClinic,
                    absenceMap,
                    canManageAgenda: canManageAgenda,
                  );
                }
                return displayItems.isEmpty
                    ? _buildEmptyState()
                    : Scrollbar(
                        controller: _scrollController,
                        thumbVisibility: true,
                        child: ListView.builder(
                          controller: _scrollController,
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
                          itemCount: displayItems.length,
                          itemBuilder: (context, index) {
                            final item = displayItems[index];
                            if (item is Appointment) {
                              return _buildAppointmentCard(
                                item,
                                showClinic: state.selectedClinic == null,
                                absenceSummary: absenceMap[item.patientId],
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
                                      canManageAgenda: canManageAgenda,
                                    );
                            }
                            return const SizedBox.shrink();
                          },
                        ),
                      );
              },
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, stack) => _buildErrorState(err.toString(), notifier),
            ),
          ),
        ],
      ),
      floatingActionButton: canManageAgenda
          ? FloatingActionButton.extended(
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
            )
          : null,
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
              Text(
                'SALA DE ESPERA — ${waiting.length} paciente(s) aguardando na recepção',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                  color: waitingColor,
                  letterSpacing: 0.3,
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          SizedBox(
            height: 46,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: waiting.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (itemCtx, idx) {
                final appt = waiting[idx];
                final arrivedAt = (appt.arrivalTime ?? appt.startTime).toLocal();
                final waitMins = now.difference(arrivedAt).inMinutes.clamp(0, 999);
                final clinicLabel = Clinic.resolveDisplayName(
                  clinicId: appt.clinicId,
                  clinicName: appt.clinicName,
                  clinics: clinics,
                );
                return Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: cs.surface,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: waitingColor.withValues(alpha: 0.45)),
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
                            style: TextStyle(fontWeight: FontWeight.bold, fontSize: 12, color: cs.onSurface),
                          ),
                          Text(
                            '$clinicLabel • ${waitMins}min de espera',
                            style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                          ),
                        ],
                      ),
                      if (canStartFinish) ...[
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
            ..sort((a, b) => a.startTime.compareTo(b.startTime));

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
                Expanded(
                  child: dayAppts.isEmpty
                      ? Center(
                          child: Text(
                            'Sem agendamentos',
                            style: TextStyle(fontSize: 11.5, color: cs.onSurfaceVariant),
                          ),
                        )
                      : ListView.separated(
                          padding: const EdgeInsets.all(8),
                          itemCount: dayAppts.length,
                          separatorBuilder: (_, __) => const SizedBox(height: 8),
                          itemBuilder: (context, idx) {
                            final appt = dayAppts[idx];
                            final localStart = appt.startTime.isUtc ? appt.startTime.toLocal() : appt.startTime;
                            final absence = absenceMap[appt.patientId];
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
        InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => _selectDate(context, selectedDate, notifier),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Column(
              children: [
                Text(
                  formattedDate,
                  style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: cs.onSurface),
                ),
                Text(
                  'Toque para escolher outra data',
                  style: TextStyle(fontSize: 10.5, color: cs.onSurfaceVariant),
                ),
              ],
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
            'Horário Disponível',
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
    bool canManageAgenda = true,
  }) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final dangerColor = AppTheme.dangerColor(context);
    final notifier = ref.read(appointmentViewModelProvider.notifier);
    final now = DateTime.now();
    final bool isLate = appt.status == AppointmentStatus.scheduled && appt.startTime.isBefore(now);
    final clinics = ref.read(appointmentViewModelProvider).clinics;
    final clinicLabel = Clinic.resolveDisplayName(
      clinicId: appt.clinicId,
      clinicName: appt.clinicName,
      clinics: clinics,
    );
    final displayPatient = appt.patientName.trim().isNotEmpty
        ? appt.patientName.toUpperCase()
        : 'PACIENTE NÃO INFORMADO';

    int? delayMinutes;
    if (appt.actualStartTime != null) {
      delayMinutes = appt.actualStartTime!.difference(appt.startTime).inMinutes;
    } else if (appt.arrivalTime != null) {
      delayMinutes = appt.arrivalTime!.difference(appt.startTime).inMinutes;
    }

    final leadColor = isLate ? dangerColor : cs.primary;
    final canQuickCheckIn = canManageAgenda &&
        appt.arrivalTime == null &&
        (appt.status == AppointmentStatus.scheduled || appt.status == AppointmentStatus.confirmed);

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
                    DateFormat('HH:mm').format(appt.startTime),
                    style: TextStyle(fontWeight: FontWeight.bold, color: leadColor, fontSize: 14),
                  ),
                  Text(
                    DateFormat('HH:mm').format(appt.endTime),
                    style: TextStyle(fontSize: 10, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
            ),
          ),
          title: Wrap(
            spacing: 8,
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
              if (absenceSummary != null && absenceSummary.hasAbsences)
                AbsenceBadge(summary: absenceSummary),
              if (delayMinutes != null && delayMinutes > 0)
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: dangerColor.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(6),
                  ),
                  child: Text(
                    '+$delayMinutes min',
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
                'Responsável: ${appt.studentName ?? "Não inf."}',
                style: TextStyle(fontSize: 11, color: cs.onSurfaceVariant),
              ),
              if (appt.arrivalTime != null)
                Text(
                  'Chegada: ${DateFormat('HH:mm').format(appt.arrivalTime!)}',
                  style: TextStyle(fontSize: 10.5, color: successColor, fontWeight: FontWeight.bold),
                ),
            ],
          ),
          trailing: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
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
    final patient = patients.where((p) => p.id == appt.patientId).firstOrNull;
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
    final role = ref.read(authViewModelProvider).user?.role;
    final canManageAgenda = role?.canManageAgenda ?? true;
    final canStartFinish = role?.canStartFinishAppointment ?? true;
    final absenceSummary = ref.read(patientAbsenceMapProvider)[appt.patientId];
    final clinicLabel = Clinic.resolveDisplayName(
      clinicId: appt.clinicId,
      clinicName: appt.clinicName,
      clinics: clinics,
    );
    final displayPatient = appt.patientName.trim().isNotEmpty
        ? appt.patientName.toUpperCase()
        : 'PACIENTE NÃO INFORMADO';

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
            if (absenceSummary != null && absenceSummary.hasAbsences) ...[
              const SizedBox(height: 12),
              AbsenceBadge(summary: absenceSummary, detailed: true),
            ],
            const SizedBox(height: 18),
            _infoRow(Icons.local_hospital_outlined, 'Local (Clínica)', clinicLabel),
            _infoRow(Icons.access_time, 'Horário', '${DateFormat('dd/MM/yyyy HH:mm').format(appt.startTime)} às ${DateFormat('HH:mm').format(appt.endTime)}'),
            _infoRow(Icons.medical_services_outlined, 'Procedimento', appt.procedureName ?? 'Avaliação Geral'),
            _infoRow(Icons.school_outlined, 'Responsável (Aluno)', appt.studentName ?? 'Não atribuído'),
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
                    appt.status != AppointmentStatus.completed &&
                    appt.status != AppointmentStatus.cancelled &&
                    appt.status != AppointmentStatus.noShow &&
                    appt.status != AppointmentStatus.missed)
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
                if (canStartFinish &&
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
                if (canStartFinish && appt.status == AppointmentStatus.inProgress)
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
                    ),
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

  void _openPatientProntuario(Appointment appt) {
    final patients = ref.read(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    final matched = patients.where((p) => p.id == appt.patientId).firstOrNull;
    final patient = matched ??
        Patient(
          id: appt.patientId,
          fullName: appt.patientName,
          cpf: '',
          birthDate: DateTime(2000, 1, 1),
          createdAt: DateTime.now(),
        );
    context.push('/dashboard/patients/prontuario', extra: patient);
  }

  Future<void> _showRescheduleDialog(Appointment appt, AppointmentViewModel notifier) async {
    final localStart = appt.startTime.isUtc ? appt.startTime.toLocal() : appt.startTime;
    final duration = appt.endTime.difference(appt.startTime);
    final safeDuration = duration.inMinutes > 0 ? duration : const Duration(hours: 1);

    final pickedDate = await showDatePicker(
      context: context,
      initialDate: localStart,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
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
  }) async {
    Navigator.pop(sheetContext);
    try {
      await action();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(successMessage), backgroundColor: Colors.green),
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

  Widget _buildErrorState(String error, AppointmentViewModel notifier) {
    final cs = Theme.of(context).colorScheme;
    return Center(
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Icon(Icons.cloud_off, color: cs.error, size: 48),
          const SizedBox(height: 16),
          Text('Erro na conexão: $error', style: TextStyle(color: cs.error)),
          TextButton(onPressed: () => notifier.refresh(), child: const Text('Tentar Novamente')),
        ],
      ),
    );
  }

  Future<void> _selectDate(BuildContext context, DateTime selectedDate, AppointmentViewModel notifier) async {
    final picked = await showDatePicker(
      context: context,
      initialDate: selectedDate,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      locale: const Locale('pt', 'BR'),
    );
    if (picked != null) notifier.selectDate(picked);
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
