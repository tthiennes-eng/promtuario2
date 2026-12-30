import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/core/security/offline_policy.dart';
import 'package:promt/core/utils/date_utils.dart';
import 'package:promt/features/agenda/domain/entities/appointment.dart';
import 'package:promt/features/agenda/domain/services/agenda_helpers.dart';
import 'package:promt/features/agenda/domain/services/registration_order_helper.dart';
import 'package:promt/features/agenda/presentation/widgets/absence_badge.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/patients/domain/entities/patient.dart';
import 'package:promt/features/patients/presentation/viewmodels/patient_viewmodel.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/features/procedures/presentation/viewmodels/clinics_viewmodel.dart';
import 'package:promt/features/prontuario/data/services/prontuario_pdf_service.dart';
import 'package:promt/features/prontuario/domain/entities/anamnese_clinic_schema.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/endodontia_viewmodel.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/prontuario_summary_provider.dart';
import 'package:promt/features/prontuario/presentation/viewmodels/responsible_pair_provider.dart';
import 'package:promt/core/theme/app_theme.dart';
import '../widgets/clinic_referral_dialog.dart';
import '../widgets/clinical_sheet_error_view.dart';
import '../widgets/patient_menu_button.dart';

class ProntuarioScreen extends ConsumerWidget {
  final Patient patient;

  const ProntuarioScreen({super.key, required this.patient});

  void _handleMenuAction(BuildContext context, String actionId, Patient patient) {
    final String base = '/dashboard/patients/prontuario';
    final String encodedName = Uri.encodeQueryComponent(patient.fullName);
    final String query = '?patientId=${patient.id}&patientName=$encodedName';

    switch (actionId) {
      case 'anamnese': context.push('$base/anamnese$query', extra: patient); break;
      case 'extraoral': context.push('$base/extraoral$query', extra: patient); break;
      case 'intraoral': context.push('$base/intraoral$query', extra: patient); break;
      case 'oclusal': context.push('$base/oclusal$query', extra: patient); break;
      case 'periograma': context.push('$base/periograma$query', extra: patient); break;
      case 'endodontia': context.push('$base/endodontia$query', extra: patient); break;
      case 'ppr': context.push('$base/ppr$query', extra: patient); break;
      case 'dtm': context.push('$base/dtm$query', extra: patient); break;
      case 'odontopediatria': context.push('$base/odontopediatria$query', extra: patient); break;
      case 'plano': context.push('$base/treatment-plan$query', extra: patient); break;
      case 'tcle': context.push('$base/tcle$query', extra: patient); break;
      case 'timeline': context.push('$base/timeline$query', extra: patient); break;
      case 'receita': context.push('$base/prescription$query', extra: patient); break;
      case 'atestado': context.push('$base/certificate$query', extra: patient); break;
      case 'blood-pressure': context.push('$base/blood-pressure$query', extra: patient); break;
    }
  }

  Future<void> _exportFullRecord(BuildContext context, WidgetRef ref, Patient activePatient) async {
    final canExport = ref.read(authViewModelProvider).user?.role.canExportProntuario ?? false;
    if (!canExport) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Apenas a Coordenação ou Administração pode exportar o prontuário em PDF.'),
            backgroundColor: Colors.red,
          ),
        );
      }
      return;
    }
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
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Gerando PDF completo do prontuário...')),
    );
    try {
      final repo = ref.read(prontuarioRepositoryProvider);
      final odontogram = await repo.getOdontogram(activePatient.id);
      final evolutions = await repo.getEvolutions(activePatient.id);
      final plans = await repo.getTreatmentPlans(activePatient.id);
      final prescriptions = await repo.getPrescriptionHistory(activePatient.id);
      final certificates = await repo.getCertificateHistory(activePatient.id);
      final anamnese = await repo.getEndodontia('anamnese_${activePatient.id}');
      final bloodPressure = await repo.getEndodontia('pressao_arterial_${activePatient.id}');
      final odontogramNotes = await repo.getEndodontia('odontograma_dentes_${activePatient.id}');
      final extraoral = await repo.getEndodontia('extraoral_${activePatient.id}');
      final intraoral = await repo.getEndodontia('intraoral_${activePatient.id}');
      final oclusal = await repo.getEndodontia('oclusal_${activePatient.id}');
      final tcle = await repo.getEndodontia('tcle_${activePatient.id}');
      final dtm = await repo.getEndodontia('dtm_${activePatient.id}');
      final ppr = await repo.getEndodontia('ppr_${activePatient.id}');
      final endodontia = await repo.getEndodontia(activePatient.id);
      final periograma = await repo.getPeriograma(activePatient.id);
      final odontopediatria = await repo.getEndodontia('odontopediatria_${activePatient.id}');
      final encaminhamentos = await repo.getEndodontia('encaminhamentos_${activePatient.id}');

      final file = await ProntuarioPdfService.generateFullProntuarioPdf(
        patient: activePatient,
        anamnese: anamnese,
        bloodPressure: bloodPressure,
        odontogram: odontogram,
        odontogramNotes: odontogramNotes,
        extraoral: extraoral,
        intraoral: intraoral,
        oclusal: oclusal,
        evolutions: evolutions,
        plans: plans,
        prescriptions: prescriptions,
        certificates: certificates,
        tcle: tcle,
        dtm: dtm,
        ppr: ppr,
        endodontia: endodontia,
        periograma: periograma,
        odontopediatria: odontopediatria,
        encaminhamentos: encaminhamentos,
      );

      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('Prontuário completo exportado em: ${file.path}'),
            backgroundColor: Colors.green,
            duration: const Duration(seconds: 6),
          ),
        );
      }
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Erro ao exportar prontuário: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final cs = Theme.of(context).colorScheme;
    final patientsList = ref.watch(patientViewModelProvider).valueOrNull ?? const <Patient>[];
    final activePatient = patientsList.firstWhere(
      (p) => p.id == patient.id,
      orElse: () => patient,
    );

    final currentRole = ref.watch(authViewModelProvider).user?.role;
    final isAdministrativeOnlyRole =
        currentRole != null && !currentRole.canEditClinicalSheets;
    final canManageDocs = currentRole?.canManageProntuarioDocuments ?? false;
    final canIssueClinicalDocs = currentRole?.canIssueClinicalDocuments ?? false;
    final canExportProntuario = currentRole?.canExportProntuario ?? false;
    final isDocsReadOnly = !canManageDocs;
    final isClinicalDocsReadOnly = !canIssueClinicalDocs;
    final canManagePatients = currentRole?.canManagePatients ?? false;

    final anamneseData = isAdministrativeOnlyRole
        ? null
        : ref.watch(endodontiaViewModelProvider('anamnese_${activePatient.id}')).valueOrNull;
    final pedData = isAdministrativeOnlyRole
        ? null
        : ref.watch(endodontiaViewModelProvider('odontopediatria_${activePatient.id}')).valueOrNull;
    final summaryAsync = isAdministrativeOnlyRole
        ? const AsyncValue<Map<String, dynamic>>.data(<String, dynamic>{})
        : ref.watch(prontuarioSummaryProvider(activePatient.id));
    final summary = summaryAsync.valueOrNull ?? const <String, dynamic>{};
    final allAppointments = ref.watch(allAppointmentsProvider).valueOrNull ?? const <Appointment>[];
    final clinics = ref.watch(clinicsViewModelProvider).valueOrNull ?? const <Clinic>[];

    final sheets = summary['sheets'] is Map
        ? Map<String, dynamic>.from(summary['sheets'] as Map)
        : const <String, dynamic>{};

    String? sheetBadge(String key) {
      final entry = sheets[key];
      if (entry is Map) {
        final ver = entry['version'];
        final dt = DateTime.tryParse((entry['updatedAt'] ?? '').toString())?.toLocal();
        if (dt != null) {
          return 'v${ver ?? 1} • ${DateFormat('dd/MM').format(dt)}';
        }
        return 'Preenchido';
      }
      return 'Pendente';
    }

    bool sheetFilled(String key) => sheets.containsKey(key);

    final evoCount = (summary['evolutionsCount'] as num?)?.toInt() ?? 0;
    final pendingSigs = (summary['pendingSignaturesCount'] as num?)?.toInt() ?? 0;
    final teethCount = (summary['odontogramTeethCount'] as num?)?.toInt() ?? 0;
    final examsCount = (summary['attachmentsCount'] as num?)?.toInt() ?? 0;
    final rxCount = (summary['prescriptionsCount'] as num?)?.toInt() ?? 0;
    final certCount = (summary['certificatesCount'] as num?)?.toInt() ?? 0;
    final planTotal = (summary['treatmentPlanTotalItems'] as num?)?.toInt() ?? 0;
    final planDone = (summary['treatmentPlanCompletedItems'] as num?)?.toInt() ?? 0;

    final registrationOrder = activePatient.registrationOrder ??
        computePatientRegistrationOrderMap(patientsList)[activePatient.id];

    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              activePatient.fullName,
              style: TextStyle(
                fontSize: 16.5,
                fontWeight: FontWeight.w700,
                color: cs.onSurface,
              ),
            ),
            Text(
              'Prontuário • Código ${activePatient.displayProntuarioCode}',
              style: TextStyle(
                fontSize: 11.5,
                color: cs.primary,
                fontWeight: FontWeight.w600,
                fontFamily: 'monospace',
              ),
            ),
          ],
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.swap_horiz_rounded),
            tooltip: isDocsReadOnly
                ? 'Encaminhamentos (Somente leitura)'
                : 'Encaminhar para outra Clínica',
            onPressed: () => showClinicReferralDialog(
              context: context,
              ref: ref,
              patient: activePatient,
            ),
          ),
          if (canExportProntuario)
            IconButton(
              icon: const Icon(Icons.picture_as_pdf_outlined),
              tooltip: 'Exportar Prontuário Completo (PDF)',
              onPressed: () => _exportFullRecord(context, ref, activePatient),
            ),
          if (canManagePatients)
            IconButton(
              icon: const Icon(Icons.edit_note),
              tooltip: 'Editar Dados Cadastrais',
              onPressed: () => context.push('/dashboard/patients/add', extra: activePatient),
            ),
          if (!isAdministrativeOnlyRole)
            PatientMenuButton(onActionSelected: (id) => _handleMenuAction(context, id, activePatient)),
          const SizedBox(width: 8),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final w = constraints.maxWidth;
          final gridCols = w > 1100 ? 5 : (w > 780 ? 4 : (w > 500 ? 3 : 2));
          final aspectRatio = w > 1100 ? 1.18 : (w > 780 ? 1.12 : 1.04);

          return SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _buildPatientHeaderCard(
                  context,
                  ref,
                  activePatient,
                  allAppointments,
                  clinics,
                  canManagePatients: canManagePatients,
                  canExportProntuario: canExportProntuario,
                  isAdministrativeOnlyRole: isAdministrativeOnlyRole,
                  registrationOrder: registrationOrder,
                ),
                const SizedBox(height: 16),
                if (!isAdministrativeOnlyRole && summaryAsync.hasError) ...[
                  Builder(
                    builder: (_) {
                      final info = ClinicalSheetErrorView.describeError(
                        summaryAsync.error!,
                        currentRole,
                      );
                      return Container(
                        width: double.infinity,
                        margin: const EdgeInsets.only(bottom: 16),
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: info.color.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(color: info.color.withValues(alpha: 0.45)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(info.icon, color: info.color, size: 22),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    info.title,
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13.5,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    info.message,
                                    style: TextStyle(fontSize: 12.5, color: cs.onSurfaceVariant),
                                  ),
                                  if (info.showAgendaShortcut) ...[
                                    const SizedBox(height: 10),
                                    FilledButton.icon(
                                      style: FilledButton.styleFrom(
                                        backgroundColor: const Color(0xFF006494),
                                        visualDensity: VisualDensity.compact,
                                      ),
                                      onPressed: () => context.go('/dashboard/agenda'),
                                      icon: const Icon(Icons.calendar_month_outlined, size: 16),
                                      label: const Text('Ir para a Agenda'),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ],
                if (!isAdministrativeOnlyRole) ...[
                  _buildComorbidityAlert(context, anamneseData, pedData),
                  _buildAllergyAlert(context, anamneseData, pedData),
                  const SizedBox(height: 8),
                  _buildSectionTitle(context, 'PRONTUÁRIO E FICHAS CLÍNICAS'),
                  GridView.count(
                    shrinkWrap: true,
                    physics: const NeverScrollableScrollPhysics(),
                    crossAxisCount: gridCols,
                    mainAxisSpacing: 14,
                    crossAxisSpacing: 14,
                    childAspectRatio: aspectRatio,
                    children: [
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Odontograma',
                        Icons.medical_services_outlined,
                        '/dashboard/patients/prontuario/odontogram',
                        badge: teethCount > 0 ? '$teethCount dente(s)' : 'Pendente',
                        isFilled: teethCount > 0,
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Plano de Tratamento e Evolução',
                        Icons.history_edu_outlined,
                        '/dashboard/patients/prontuario/treatment-plan',
                        badge: pendingSigs > 0
                            ? '$pendingSigs pend. assinatura'
                            : (planTotal > 0 || evoCount > 0
                                ? '$planDone/$planTotal proc. • $evoCount evol.'
                                : 'Pendente'),
                        isFilled: planTotal > 0 || evoCount > 0,
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Anamnese',
                        Icons.history,
                        '/dashboard/patients/prontuario/anamnese',
                        badge: sheetBadge('anamnese'),
                        isFilled: sheetFilled('anamnese'),
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Exame Extraoral',
                        Icons.face_retouching_natural,
                        '/dashboard/patients/prontuario/extraoral',
                        badge: sheetBadge('extraoral'),
                        isFilled: sheetFilled('extraoral'),
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Exame Intraoral',
                        Icons.medical_information,
                        '/dashboard/patients/prontuario/intraoral',
                        badge: sheetBadge('intraoral'),
                        isFilled: sheetFilled('intraoral'),
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Exame Oclusal',
                        Icons.compare_arrows_outlined,
                        '/dashboard/patients/prontuario/oclusal',
                        badge: sheetBadge('oclusal'),
                        isFilled: sheetFilled('oclusal'),
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Periograma',
                        Icons.table_chart_outlined,
                        '/dashboard/patients/prontuario/periograma',
                        badge: sheetBadge('periograma'),
                        isFilled: sheetFilled('periograma'),
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Endodontia',
                        Icons.healing,
                        '/dashboard/patients/prontuario/endodontia',
                        badge: sheetBadge('endodontia'),
                        isFilled: sheetFilled('endodontia'),
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'PPR',
                        Icons.architecture_outlined,
                        '/dashboard/patients/prontuario/ppr',
                        badge: sheetBadge('ppr'),
                        isFilled: sheetFilled('ppr'),
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'DTM',
                        Icons.monitor_heart_outlined,
                        '/dashboard/patients/prontuario/dtm',
                        badge: sheetBadge('dtm'),
                        isFilled: sheetFilled('dtm'),
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Odontopediatria',
                        Icons.child_care_outlined,
                        '/dashboard/patients/prontuario/odontopediatria',
                        badge: sheetBadge('odontopediatria'),
                        isFilled: sheetFilled('odontopediatria'),
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Linha do Tempo',
                        Icons.timeline_outlined,
                        '/dashboard/patients/prontuario/timeline',
                        badge: 'Histórico',
                        isFilled: true,
                      ),
                      if (canManagePatients)
                        _buildMenuCard(
                          context,
                          activePatient,
                          'Histórico Cadastral',
                          Icons.history_toggle_off,
                          '/dashboard/patients/prontuario/history',
                          badge: 'Auditoria',
                          isFilled: true,
                        ),
                    ],
                  ),
                  const SizedBox(height: 28),
                ],
                _buildSectionTitle(
                  context,
                  isDocsReadOnly
                      ? 'DOCUMENTOS, EXAMES E CONSENTIMENTO (SOMENTE LEITURA)'
                      : 'DOCUMENTOS, EXAMES E CONSENTIMENTO',
                ),
                GridView.count(
                  shrinkWrap: true,
                  physics: const NeverScrollableScrollPhysics(),
                  crossAxisCount: gridCols,
                  mainAxisSpacing: 14,
                  crossAxisSpacing: 14,
                  childAspectRatio: aspectRatio,
                  children: [
                    if (isAdministrativeOnlyRole)
                      _buildMenuCard(
                        context,
                        activePatient,
                        'Histórico Cadastral',
                        Icons.history_toggle_off,
                        '/dashboard/patients/prontuario/history',
                        badge: 'Auditoria',
                        isFilled: true,
                      ),
                    _buildMenuCard(
                      context,
                      activePatient,
                      'Exames & Fotos',
                      Icons.photo_library_outlined,
                      '/dashboard/patients/prontuario/exams',
                      badge: isDocsReadOnly
                          ? '$examsCount anexo(s) • Leitura'
                          : (isAdministrativeOnlyRole ? 'Gerenciar anexos' : '$examsCount anexo(s)'),
                      isFilled: isAdministrativeOnlyRole || examsCount > 0,
                    ),
                    if (!isAdministrativeOnlyRole) ...[
                      _buildMenuCard(
                        context,
                        activePatient,
                        isClinicalDocsReadOnly ? 'Receitas' : 'Emitir Receita',
                        Icons.description_outlined,
                        '/dashboard/patients/prontuario/prescription',
                        badge: isClinicalDocsReadOnly
                            ? '$rxCount emitida(s) • Leitura'
                            : '$rxCount emitida(s)',
                        isFilled: rxCount > 0,
                      ),
                      _buildMenuCard(
                        context,
                        activePatient,
                        isClinicalDocsReadOnly ? 'Atestados' : 'Emitir Atestado',
                        Icons.article_outlined,
                        '/dashboard/patients/prontuario/certificate',
                        badge: isClinicalDocsReadOnly
                            ? '$certCount emitido(s) • Leitura'
                            : '$certCount emitido(s)',
                        isFilled: certCount > 0,
                      ),
                    ],
                    _buildMenuCard(
                      context,
                      activePatient,
                      'TCLE / LGPD',
                      Icons.verified_user_outlined,
                      '/dashboard/patients/prontuario/tcle',
                      badge: isDocsReadOnly
                          ? '${sheetFilled('tcle') ? 'Assinado' : 'Pendente'} • Leitura'
                          : (isAdministrativeOnlyRole
                              ? 'Registrar / PDF'
                              : (sheetFilled('tcle') ? 'Assinado' : 'Pendente')),
                      isFilled: isAdministrativeOnlyRole || sheetFilled('tcle'),
                    ),
                    _buildActionCard(
                      context,
                      title: isDocsReadOnly ? 'Encaminhamentos' : 'Encaminhar Clínica',
                      icon: Icons.swap_horiz_rounded,
                      badge: isDocsReadOnly ? 'Somente leitura' : 'Fila + Guia PDF',
                      onTap: () => showClinicReferralDialog(
                        context: context,
                        ref: ref,
                        patient: activePatient,
                      ),
                    ),
                  ],
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Future<void> _showResponsiblePairDialog(
    BuildContext context,
    WidgetRef ref,
    Patient activePatient,
    String currentPair,
  ) async {
    final initialText =
        ref.read(activeResponsiblePairOverrideProvider(activePatient.id)) ?? currentPair;
    final result = await showDialog<String?>(
      context: context,
      builder: (_) => _ResponsiblePairDialog(initialText: initialText),
    );
    if (result == null) return;
    if (result == '__AUTO__' || result.isEmpty) {
      ref.read(activeResponsiblePairOverrideProvider(activePatient.id).notifier).state = null;
    } else {
      ref.read(activeResponsiblePairOverrideProvider(activePatient.id).notifier).state = result;
    }
    if (context.mounted) {
      final resolved = ref.read(effectiveResponsiblePairProvider(activePatient.id));
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            resolved.isNotEmpty
                ? 'Dupla responsável definida: $resolved'
                : 'Dupla responsável voltou para detecção automática.',
          ),
          behavior: SnackBarBehavior.floating,
        ),
      );
    }
  }

  Widget _buildPatientHeaderCard(
    BuildContext context,
    WidgetRef ref,
    Patient activePatient,
    List<Appointment> allAppointments,
    List<Clinic> clinics, {
    bool canManagePatients = true,
    bool canExportProntuario = false,
    bool isAdministrativeOnlyRole = false,
    int? registrationOrder,
  }) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final age = SafeDateParser.calculateAge(activePatient.birthDate);
    final patientApps = allAppointments.where((a) => a.patientId == activePatient.id).toList();
    final now = DateTime.now();
    final effectivePair = ref.watch(effectiveResponsiblePairProvider(activePatient.id));
    final prontuarioCode = activePatient.displayProntuarioCode;

    final past = patientApps
        .where((a) =>
            a.startTime.toLocal().isBefore(now) &&
            a.status != AppointmentStatus.cancelled &&
            a.status != AppointmentStatus.noShow)
        .toList()
      ..sort((a, b) => b.startTime.compareTo(a.startTime));
    final future = patientApps
        .where((a) =>
            a.startTime.toLocal().isAfter(now) &&
            a.status != AppointmentStatus.cancelled)
        .toList()
      ..sort((a, b) => a.startTime.compareTo(b.startTime));

    final lastApp = past.isNotEmpty ? past.first : null;
    final nextApp = future.isNotEmpty ? future.first : null;

    String formatApp(Appointment? a) {
      if (a == null) return 'Nenhum registro';
      final clinic = Clinic.resolveDisplayName(
        clinicId: a.clinicId,
        clinicName: a.clinicName,
        clinics: clinics,
      );
      return '${DateFormat('dd/MM/yyyy HH:mm').format(a.startTime.toLocal())} • $clinic';
    }

    final encodedName = Uri.encodeQueryComponent(activePatient.fullName);
    final planEvolutionRoute =
        '/dashboard/patients/prontuario/treatment-plan?patientId=${activePatient.id}&patientName=$encodedName';

    return Container(
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: cs.surface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.outlineVariant),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Wrap(
            spacing: 16,
            runSpacing: 14,
            alignment: WrapAlignment.spaceBetween,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  CircleAvatar(
                    radius: 26,
                    backgroundColor: cs.primary.withValues(alpha: 0.16),
                    child: Text(
                      activePatient.fullName.trim().isNotEmpty
                          ? activePatient.fullName.trim()[0].toUpperCase()
                          : 'P',
                      style: TextStyle(
                        color: cs.primary,
                        fontWeight: FontWeight.w800,
                        fontSize: 20,
                      ),
                    ),
                  ),
                  const SizedBox(width: 14),
                  Flexible(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Wrap(
                          spacing: 8,
                          runSpacing: 6,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            Text(
                              activePatient.fullName,
                              style: TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 17,
                                color: cs.onSurface,
                                letterSpacing: -0.2,
                              ),
                            ),
                            InkWell(
                              borderRadius: BorderRadius.circular(8),
                              onTap: () async {
                                await Clipboard.setData(ClipboardData(text: prontuarioCode));
                                if (context.mounted) {
                                  ScaffoldMessenger.of(context).showSnackBar(
                                    SnackBar(
                                      content: Text('Código do prontuário copiado: $prontuarioCode'),
                                      behavior: SnackBarBehavior.floating,
                                      duration: const Duration(seconds: 2),
                                    ),
                                  );
                                }
                              },
                              child: Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: cs.primary.withValues(alpha: 0.12),
                                  borderRadius: BorderRadius.circular(8),
                                  border: Border.all(color: cs.primary.withValues(alpha: 0.35)),
                                ),
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.qr_code_2_outlined, size: 13, color: cs.primary),
                                    const SizedBox(width: 4),
                                    Text(
                                      'Código: $prontuarioCode',
                                      style: TextStyle(
                                        fontSize: 11.5,
                                        fontWeight: FontWeight.w800,
                                        fontFamily: 'monospace',
                                        color: cs.primary,
                                      ),
                                    ),
                                    const SizedBox(width: 4),
                                    Icon(Icons.copy_rounded, size: 12, color: cs.primary),
                                  ],
                                ),
                              ),
                            ),
                            if (registrationOrder != null && registrationOrder > 0)
                              Container(
                                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                                decoration: BoxDecoration(
                                  color: cs.surfaceContainerHighest,
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  'Cadastro #$registrationOrder',
                                  style: TextStyle(
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            Builder(
                              builder: (context) {
                                final absence = computePatientAbsenceMap(allAppointments)[activePatient.id];
                                if (absence == null || !absence.hasAbsences) {
                                  return const SizedBox.shrink();
                                }
                                return AbsenceBadge(summary: absence);
                              },
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        if (activePatient.isPiiRedacted)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.lock_outline, size: 14, color: cs.onSurfaceVariant),
                              const SizedBox(width: 4),
                              Flexible(
                                child: Text(
                                  'Dados pessoais protegidos (assuma um atendimento para liberar)',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontStyle: FontStyle.italic,
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ),
                            ],
                          )
                        else
                          Wrap(
                            spacing: 12,
                            runSpacing: 4,
                            children: [
                              Text(
                                'CPF: ${activePatient.cpf}',
                                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                              ),
                              Text(
                                '$age anos (${DateFormat('dd/MM/yyyy').format(activePatient.birthDate)})',
                                style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                              ),
                              if (activePatient.susNumber != null && activePatient.susNumber!.isNotEmpty)
                                Text(
                                  'SUS: ${activePatient.susNumber}',
                                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                ),
                              if (activePatient.phone != null && activePatient.phone!.isNotEmpty)
                                Text(
                                  'Tel: ${activePatient.phone}',
                                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                                ),
                            ],
                          ),
                        const SizedBox(height: 8),
                        InkWell(
                          borderRadius: BorderRadius.circular(8),
                          onTap: () => _showResponsiblePairDialog(
                            context,
                            ref,
                            activePatient,
                            effectivePair,
                          ),
                          child: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                            decoration: BoxDecoration(
                              color: cs.secondaryContainer.withValues(alpha: 0.45),
                              borderRadius: BorderRadius.circular(8),
                              border: Border.all(color: cs.secondary.withValues(alpha: 0.35)),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(Icons.groups_outlined, size: 15, color: cs.secondary),
                                const SizedBox(width: 6),
                                Flexible(
                                  child: Text(
                                    'Dupla responsável: ${effectivePair.isNotEmpty ? effectivePair : "Definir dupla"}',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: cs.onSurface,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                Icon(Icons.edit_outlined, size: 13, color: cs.secondary),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (canExportProntuario)
                    OutlinedButton.icon(
                      onPressed: () => _exportFullRecord(context, ref, activePatient),
                      icon: const Icon(Icons.picture_as_pdf_outlined, size: 16),
                      label: const Text('Exportar PDF'),
                    ),
                  if (canManagePatients)
                    OutlinedButton.icon(
                      onPressed: () => context.push('/dashboard/patients/add', extra: activePatient),
                      icon: const Icon(Icons.edit_outlined, size: 16),
                      label: const Text('Editar'),
                    ),
                  if (!isAdministrativeOnlyRole)
                    FilledButton.icon(
                      onPressed: () => context.push(planEvolutionRoute, extra: activePatient),
                      icon: const Icon(Icons.history_edu_outlined, size: 17),
                      label: const Text('Plano e Evolução'),
                    ),
                ],
              ),
            ],
          ),
          const Divider(height: 24),
          Wrap(
            spacing: 24,
            runSpacing: 8,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.history, size: 15, color: cs.onSurfaceVariant),
                  const SizedBox(width: 6),
                  Text(
                    'Último atendimento: ${formatApp(lastApp)}',
                    style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                  ),
                ],
              ),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.event_available, size: 15, color: successColor),
                  const SizedBox(width: 6),
                  Text(
                    'Próximo agendamento: ${formatApp(nextApp)}',
                    style: TextStyle(
                      fontSize: 12,
                      color: successColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSectionTitle(BuildContext context, String title) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 14, left: 4),
      child: Text(
        title,
        style: TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
          letterSpacing: 1.0,
        ),
      ),
    );
  }

  Widget _buildComorbidityAlert(
    BuildContext context,
    Map<String, dynamic>? data, [
    Map<String, dynamic>? pedData,
  ]) {
    final comorbidades = <String>[
      ...AnamneseClinicSchema.extractComorbidityAlerts(data),
    ];

    if (pedData != null) {
      final pedFields = pedData['fields'] is Map
          ? Map<String, dynamic>.from(pedData['fields'] as Map)
          : pedData;
      String pedStr(String key) => pedFields[key]?.toString().trim() ?? '';

      if (pedStr('t5_hma_tratamento_medico') == '(1) Sim') {
        final detalhe = pedStr('t5_hma_tratamento_detalhe');
        final qual = detalhe.isNotEmpty ? detalhe : pedStr('t5_hma_tratamento_qual');
        comorbidades.add(qual.isEmpty
            ? 'Em tratamento médico (Odontopediatria)'
            : 'Tratamento médico (Pediatria): $qual');
      }

      final rawDoencas = pedFields['t5_hma_doencas_infancia'];
      final doencasInfancia = rawDoencas is List
          ? rawDoencas
              .map((e) => e?.toString().trim() ?? '')
              .where((s) => s.isNotEmpty)
              .join(', ')
          : pedStr('t5_hma_doencas_infancia');
      if (doencasInfancia.isNotEmpty && doencasInfancia != '[]') {
        comorbidades.add('Doenças da infância: $doencasInfancia');
      }

      final respiracao = pedStr('t5_hmat_respiracao');
      if (respiracao.toLowerCase().contains('bucal')) {
        comorbidades.add('Respiração: $respiracao (Pediatria)');
      }
    }

    if (comorbidades.isEmpty) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final warning = AppTheme.warningColor(context);
    final cs = Theme.of(context).colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: warning.withValues(alpha: isDark ? 0.14 : 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: warning.withValues(alpha: 0.48), width: 1.2),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(Icons.medical_information_outlined, color: warning, size: 24),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ALERTA DE COMORBIDADE',
                  style: TextStyle(
                    color: warning,
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  comorbidades.join(' • '),
                  style: TextStyle(color: cs.onSurface, fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAllergyAlert(
    BuildContext context,
    Map<String, dynamic>? data, [
    Map<String, dynamic>? pedData,
  ]) {
    final alergias = <String>[
      ...AnamneseClinicSchema.extractAllergyAlerts(data),
    ];

    if (pedData != null) {
      final pedFields = pedData['fields'] is Map
          ? Map<String, dynamic>.from(pedData['fields'] as Map)
          : pedData;
      String pedStr(String key) => pedFields[key]?.toString().trim() ?? '';

      if (pedStr('t4_hb_q17_alergia_anestesico') == '(1) Sim') {
        alergias.add('Alergia a anestésico (Odontopediatria)');
      }
      if (pedStr('t5_hma_alergia') == '(1) Sim') {
        final qual = pedStr('t5_hma_alergia_qual');
        final tipo = pedStr('t5_hmat_tipo_alergia');
        final detalhes = [qual, tipo].where((s) => s.isNotEmpty).join(' / ');
        alergias.add(
          detalhes.isEmpty
              ? 'Alergia informada na Odontopediatria'
              : '$detalhes (Odontopediatria)',
        );
      } else if (pedStr('t5_hmat_tipo_alergia').isNotEmpty) {
        alergias.add('${pedStr('t5_hmat_tipo_alergia')} (Odontopediatria)');
      }
    }

    if (alergias.isEmpty) return const SizedBox.shrink();

    final isDark = Theme.of(context).brightness == Brightness.dark;
    final danger = AppTheme.dangerColor(context);
    final cs = Theme.of(context).colorScheme;

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: danger.withValues(alpha: isDark ? 0.15 : 0.10),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: danger.withValues(alpha: 0.48), width: 1.2),
      ),
      child: Row(
        children: [
          Icon(Icons.warning_amber_rounded, color: danger, size: 24),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'ALERTA DE SAÚDE / ALERGIA',
                  style: TextStyle(
                    color: danger,
                    fontWeight: FontWeight.w800,
                    fontSize: 12.5,
                    letterSpacing: 0.3,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Alergia / sensibilidade: ${alergias.join(' • ')}',
                  style: TextStyle(color: cs.onSurface, fontSize: 13),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMenuCard(
    BuildContext context,
    Patient activePatient,
    String label,
    IconData icon,
    String route, {
    String? badge,
    bool isFilled = false,
  }) {
    final cs = Theme.of(context).colorScheme;
    final successColor = AppTheme.successColor(context);
    final encodedName = Uri.encodeQueryComponent(activePatient.fullName);
    final String fullRoute = '$route?patientId=${activePatient.id}&patientName=$encodedName';

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => context.push(fullRoute, extra: activePatient),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: isFilled ? 0.16 : 0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 26, color: cs.primary),
              ),
              const SizedBox(height: 10),
              Text(
                label,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              ),
              if (badge != null) ...[
                const SizedBox(height: 7),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: isFilled
                        ? successColor.withValues(alpha: 0.15)
                        : cs.surfaceContainerHigh,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    badge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: isFilled ? successColor : cs.onSurfaceVariant,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildActionCard(
    BuildContext context, {
    required String title,
    required IconData icon,
    required VoidCallback onTap,
    String? badge,
  }) {
    final cs = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Container(
                padding: const EdgeInsets.all(11),
                decoration: BoxDecoration(
                  color: cs.primary.withValues(alpha: 0.14),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, size: 26, color: cs.primary),
              ),
              const SizedBox(height: 10),
              Text(
                title,
                textAlign: TextAlign.center,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w600,
                  color: cs.onSurface,
                ),
              ),
              if (badge != null) ...[
                const SizedBox(height: 7),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
                  decoration: BoxDecoration(
                    color: cs.primary.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    badge,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      color: cs.primary,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

class _ResponsiblePairDialog extends StatefulWidget {
  final String initialText;

  const _ResponsiblePairDialog({required this.initialText});

  @override
  State<_ResponsiblePairDialog> createState() => _ResponsiblePairDialogState();
}

class _ResponsiblePairDialogState extends State<_ResponsiblePairDialog> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Row(
        children: [
          Icon(Icons.groups_outlined, color: Color(0xFF006494)),
          SizedBox(width: 8),
          Expanded(child: Text('Dupla Responsável')),
        ],
      ),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Informe o nome da dupla de alunos responsável pelas alterações registradas neste prontuário. Esse nome aparecerá automaticamente na Linha do Tempo.',
            style: TextStyle(fontSize: 12.5),
          ),
          const SizedBox(height: 12),
          TextField(
            controller: _controller,
            autofocus: true,
            decoration: const InputDecoration(
              labelText: 'Nome da dupla',
              hintText: 'Ex.: Ana Paula e Lucas Mendes (Dupla 04)',
              border: OutlineInputBorder(),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context, '__AUTO__'),
          child: const Text('Usar automático'),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context, null),
          child: const Text('Cancelar'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _controller.text.trim()),
          child: const Text('Salvar Dupla'),
        ),
      ],
    );
  }
}
