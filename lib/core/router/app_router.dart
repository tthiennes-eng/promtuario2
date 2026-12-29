import 'dart:async';
import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../../features/auth/presentation/views/login_screen.dart';
import '../../features/auth/presentation/views/change_password_screen.dart';
import '../../features/academic/presentation/views/academic_management_screen.dart';
import '../../features/dashboard/presentation/views/dashboard_screen.dart';
import '../../features/auth/domain/entities/user.dart';
import '../../features/auth/presentation/viewmodels/auth_viewmodel.dart';
import '../../features/patients/presentation/views/patient_list_screen.dart';
import '../../features/patients/presentation/views/add_patient_screen.dart';
import '../../features/prontuario/presentation/views/prontuario_screen.dart';
import '../../features/patients/domain/entities/patient.dart';
import '../../features/users/presentation/views/user_list_screen.dart';
import '../../features/users/presentation/views/add_user_screen.dart';
import '../../features/agenda/presentation/views/agenda_screen.dart';
import '../../features/agenda/presentation/views/add_appointment_screen.dart';
import '../../features/agenda/presentation/views/wait_list_screen.dart';
import '../../features/agenda/presentation/views/institutional_agenda_screen.dart';
import '../../features/procedures/presentation/views/clinic_management_screen.dart';
import '../../features/procedures/domain/entities/clinic.dart';
import '../../features/prontuario/presentation/views/prescription_screen.dart';
import '../../features/prontuario/presentation/views/certificate_screen.dart';
import '../../features/prontuario/presentation/views/anamnese_screen.dart';
import '../../features/prontuario/presentation/views/treatment_plan_screen.dart';
import '../../features/prontuario/presentation/views/endodontia_screen.dart';
import '../../features/prontuario/presentation/views/odontogram_screen.dart';
import '../../features/prontuario/presentation/views/periograma_screen.dart';
import '../../features/prontuario/presentation/views/ppr_screen.dart';
import '../../features/prontuario/presentation/views/dtm_screen.dart';
import '../../features/prontuario/presentation/views/odontopediatria_screen.dart';
import '../../features/prontuario/presentation/views/exame_extraoral_screen.dart';
import '../../features/prontuario/presentation/views/exame_intraoral_screen.dart';
import '../../features/prontuario/presentation/views/exame_oclusal_screen.dart';
import '../../features/prontuario/presentation/views/exams_screen.dart';
import '../../features/prontuario/presentation/views/tcle_screen.dart';
import '../../features/prontuario/presentation/views/clinical_timeline_screen.dart';
import '../../features/prontuario/presentation/views/blood_pressure_history_screen.dart';
import '../../features/prontuario/presentation/views/pending_approvals_screen.dart';
import '../../features/reports/presentation/views/reports_screen.dart';
import '../../features/settings/presentation/views/settings_screen.dart';
import '../../features/notifications/presentation/views/notification_list_screen.dart';
import '../../features/audit/presentation/views/audit_log_screen.dart';
import '../../features/patients/presentation/views/patient_history_screen.dart';
import '../../features/prontuario/presentation/widgets/clinical_sheet_error_view.dart';
import '../providers/providers.dart';
import '../widgets/app_shell.dart';

/// Adaptador para converter o stream do Riverpod em um Listenable para o GoRouter.
class RouterRefreshStream extends ChangeNotifier {
  RouterRefreshStream(Stream<dynamic> stream) {
    notifyListeners();
    _subscription = stream.asBroadcastStream().listen((_) => notifyListeners());
  }

  late final StreamSubscription<dynamic> _subscription;

  @override
  void dispose() {
    _subscription.cancel();
    super.dispose();
  }
}

/// Sub-rotas clínicas do prontuário restritas a perfis com `canEditClinicalSheets`.
const Set<String> _clinicalSheetSubroutes = {
  'anamnese',
  'odontogram',
  'periograma',
  'treatment-plan',
  'evolution',
  'endodontia',
  'ppr',
  'dtm',
  'oclusal',
  'exame-oclusal',
  'odontopediatria',
  'extraoral',
  'exame-extraoral',
  'intraoral',
  'exame-intraoral',
  'timeline',
  'blood-pressure',
};

final routerProvider = Provider<GoRouter>((ref) {
  final authNotifier = ref.watch(authViewModelProvider.notifier);
  final refreshStream = RouterRefreshStream(authNotifier.stream);

  final router = GoRouter(
    initialLocation: '/login',
    refreshListenable: refreshStream,
    redirect: (context, state) {
      final authState = ref.read(authViewModelProvider);
      final location = state.matchedLocation;
      final isLoggingIn = location == '/login';
      final isLoggedIn = authState.user != null;

      if (!isLoggedIn && !isLoggingIn) return '/login';
      if (isLoggedIn) {
        final user = authState.user!;
        if (user.mustChangePassword) {
          return location == '/change-password' ? null : '/change-password';
        }
        if (isLoggingIn) return '/dashboard';

        final role = user.role;
        if (location.startsWith('/dashboard/audit-logs') && role != UserRole.admin) {
          return '/dashboard';
        }
        final isAdminOrCoordinator =
            role == UserRole.admin || role == UserRole.coordenador;
        final isSupervisor = isAdminOrCoordinator || role == UserRole.professor;
        if ((location.startsWith('/dashboard/pending-approvals') ||
                location.startsWith('/dashboard/reports')) &&
            !isSupervisor) {
          return '/dashboard';
        }
        if (location.startsWith('/dashboard/academic') && !role.canEditClinicalSheets) {
          return '/dashboard';
        }
        if ((location.startsWith('/dashboard/users') ||
                location.startsWith('/dashboard/clinics')) &&
            !isAdminOrCoordinator) {
          return '/dashboard';
        }
        if (location.startsWith('/dashboard/patients/add') && !role.canManagePatients) {
          return '/dashboard/patients';
        }
        if ((location.startsWith('/dashboard/agenda/add') ||
                location.startsWith('/dashboard/agenda/wait-list')) &&
            !role.canManageAgenda) {
          return '/dashboard/agenda';
        }

        // RBAC do Prontuário:
        // - Fichas clínicas, Receitas e Atestados (emissão restrita a docentes/gestores na tela;
        //   Alunos possuem visualização somente leitura): restritos a `canEditClinicalSheets`.
        // - Histórico Cadastral (`/history`): restrito a `canManagePatients` (bloqueado para Aluno).
        // - Recepcionista/Secretária mantêm acesso apenas a `/tcle`, `/exams` e `/history`.
        const prontuarioPrefix = '/dashboard/patients/prontuario/';
        if (location.startsWith(prontuarioPrefix)) {
          final subroute = location.substring(prontuarioPrefix.length).split('/').first;
          if (subroute == 'history' && !role.canManagePatients) {
            return '/dashboard/patients';
          }
          if ((subroute == 'prescription' ||
                  subroute == 'certificate' ||
                  _clinicalSheetSubroutes.contains(subroute)) &&
              !role.canEditClinicalSheets) {
            return '/dashboard/patients';
          }
        }
      }

      return null;
    },
    routes: [
      GoRoute(path: '/login', builder: (context, state) => const LoginScreen()),
      GoRoute(path: '/change-password', builder: (context, state) => const ChangePasswordScreen()),
      ShellRoute(
        builder: (context, state, child) => AppShell(
          location: state.matchedLocation,
          child: child,
        ),
        routes: [
          GoRoute(
            path: '/dashboard',
            builder: (context, state) => const DashboardScreen(),
            routes: [
              GoRoute(
                path: 'patients',
                builder: (context, state) => const PatientListScreen(),
                routes: [
                  GoRoute(
                    path: 'add',
                    builder: (context, state) => AddPatientScreen(
                      patient: state.extra is Patient ? state.extra as Patient : null,
                    ),
                  ),
                  GoRoute(
                    path: 'prontuario',
                    builder: (context, state) {
                      final patient = state.extra is Patient ? state.extra as Patient : null;
                      if (patient != null) {
                        return ProntuarioScreen(patient: patient);
                      }
                      final patientId = state.uri.queryParameters['patientId']?.trim();
                      if (patientId != null && patientId.isNotEmpty) {
                        return _ProntuarioRouteResolver(
                          key: ValueKey(patientId),
                          patientId: patientId,
                        );
                      }
                      return const PatientListScreen();
                    },
                    routes: [
                      GoRoute(path: 'odontogram', builder: (context, state) => OdontogramScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'evolution', builder: (context, state) => TreatmentPlanScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente', initialEvolutionDescription: state.uri.queryParameters['initialDescription'])),
                      GoRoute(path: 'exams', builder: (context, state) => ExamsScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'prescription', builder: (context, state) => PrescriptionScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'certificate', builder: (context, state) => CertificateScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'anamnese', builder: (context, state) => AnamneseScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'extraoral', builder: (context, state) => ExameExtraoralScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'intraoral', builder: (context, state) => ExameIntraoralScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'oclusal', builder: (context, state) => ExameOclusalScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'periograma', builder: (context, state) => PeriogramaScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'endodontia', builder: (context, state) => EndodontiaScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'blood-pressure', builder: (context, state) => BloodPressureHistoryScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'ppr', builder: (context, state) => PprScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'dtm', builder: (context, state) => DtmScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'odontopediatria', builder: (context, state) => OdontopediatriaScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'treatment-plan', builder: (context, state) => TreatmentPlanScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente', initialEvolutionDescription: state.uri.queryParameters['initialDescription'])),
                      GoRoute(path: 'tcle', builder: (context, state) => TcleScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'timeline', builder: (context, state) => ClinicalTimelineScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                      GoRoute(path: 'history', builder: (context, state) => PatientHistoryScreen(patientId: state.uri.queryParameters['patientId'] ?? '', patientName: state.uri.queryParameters['patientName'] ?? 'Paciente')),
                    ],
                  ),
                ],
              ),
              GoRoute(
                path: 'users',
                builder: (context, state) => const UserListScreen(),
                routes: [GoRoute(path: 'add', builder: (context, state) => const AddUserScreen())],
              ),
              GoRoute(
                path: 'agenda',
                builder: (context, state) => const AgendaScreen(),
                routes: [
                  GoRoute(
                    path: 'add',
                    builder: (context, state) {
                      if (state.extra is Map) {
                        final extra = state.extra as Map;
                        return AddAppointmentScreen(
                          initialClinic: extra['clinic'] is Clinic ? extra['clinic'] as Clinic : null,
                          initialDateTime: extra['time'] is DateTime ? extra['time'] as DateTime : null,
                          initialPatientId: extra['patientId']?.toString(),
                          initialPatientName: extra['patientName']?.toString(),
                        );
                      }
                      return AddAppointmentScreen(initialClinic: state.extra is Clinic ? state.extra as Clinic : null);
                    },
                  ),
                  GoRoute(path: 'institutional', builder: (context, state) => const InstitutionalAgendaScreen()),
                  GoRoute(
                    path: 'wait-list',
                    builder: (context, state) => WaitListScreen(
                      clinicId: state.uri.queryParameters['clinicId'] ?? '',
                      clinicName: state.uri.queryParameters['clinicName'] ?? 'Clínica',
                    ),
                  ),
                ],
              ),
              GoRoute(path: 'academic', builder: (context, state) => const AcademicManagementScreen()),
              GoRoute(path: 'clinics', builder: (context, state) => const ClinicManagementScreen()),
              GoRoute(path: 'reports', builder: (context, state) => const ReportsScreen()),
              GoRoute(path: 'pending-approvals', builder: (context, state) => const PendingApprovalsScreen()),
              GoRoute(path: 'settings', builder: (context, state) => const SettingsScreen()),
              GoRoute(path: 'notifications', builder: (context, state) => const NotificationListScreen()),
              GoRoute(path: 'audit-logs', builder: (context, state) => const AuditLogScreen()),
            ],
          ),
        ],
      ),
    ],
  );

  ref.onDispose(() {
    refreshStream.dispose();
    router.dispose();
  });

  return router;
});

/// Resolve o prontuário quando a rota `/dashboard/patients/prontuario` é aberta
/// diretamente por URL/recarregamento sem `state.extra`, buscando o paciente real pelo `patientId`.
class _ProntuarioRouteResolver extends ConsumerStatefulWidget {
  final String patientId;

  const _ProntuarioRouteResolver({super.key, required this.patientId});

  @override
  ConsumerState<_ProntuarioRouteResolver> createState() =>
      _ProntuarioRouteResolverState();
}

class _ProntuarioRouteResolverState extends ConsumerState<_ProntuarioRouteResolver> {
  late Future<Patient> _patientFuture;

  @override
  void initState() {
    super.initState();
    _patientFuture = _loadPatient();
  }

  @override
  void didUpdateWidget(covariant _ProntuarioRouteResolver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.patientId != widget.patientId) {
      _patientFuture = _loadPatient();
    }
  }

  Future<Patient> _loadPatient() {
    return ref.read(patientRepositoryProvider).getPatientById(widget.patientId);
  }

  void _retry() {
    setState(() {
      _patientFuture = _loadPatient();
    });
  }

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Patient>(
      future: _patientFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Scaffold(
            body: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasError) {
          return Scaffold(
            appBar: AppBar(title: const Text('Prontuário')),
            body: ClinicalSheetErrorView(
              error: snapshot.error!,
              onRetry: _retry,
            ),
          );
        }
        final patient = snapshot.data;
        if (patient != null) {
          return ProntuarioScreen(patient: patient);
        }
        return Scaffold(
          appBar: AppBar(title: const Text('Prontuário')),
          body: Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.person_search_outlined, size: 56, color: Colors.grey),
                const SizedBox(height: 12),
                const Text(
                  'Paciente não encontrado para o prontuário solicitado.',
                  textAlign: TextAlign.center,
                ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed: () => context.go('/dashboard/patients'),
                  icon: const Icon(Icons.people_outline),
                  label: const Text('Voltar para Lista de Pacientes'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}
