import 'package:flutter_riverpod/flutter_riverpod.dart';
import '../network/api_client.dart';
import '../security/storage_service.dart';
import '../database/local_database.dart';
export '../network/api_client.dart' show apiClientProvider;
export '../security/storage_service.dart' show storageServiceProvider;
export '../database/local_database.dart' show databaseProvider;
import '../../features/auth/domain/repositories/i_auth_repository.dart';
import '../../features/auth/data/repositories/auth_repository.dart';
import '../../features/patients/domain/repositories/i_patient_repository.dart';
import '../../features/patients/data/repositories/patient_repository.dart';
import '../../features/agenda/domain/repositories/i_appointment_repository.dart';
import '../../features/agenda/data/repositories/appointment_repository.dart';
import '../../features/prontuario/domain/repositories/i_prontuario_repository.dart';
import '../../features/prontuario/data/repositories/prontuario_repository.dart';
import '../../features/users/domain/repositories/i_user_management_repository.dart';
import '../../features/users/data/repositories/user_management_repository.dart';
import '../../features/dashboard/domain/repositories/i_dashboard_repository.dart';
import '../../features/dashboard/data/repositories/dashboard_repository.dart';
import '../../features/prontuario/domain/repositories/i_attachment_repository.dart';
import '../../features/prontuario/data/repositories/attachment_repository.dart';
import '../../features/notifications/domain/repositories/i_notification_repository.dart';
import '../../features/notifications/data/repositories/notification_repository.dart';
import '../../features/audit/domain/repositories/i_audit_repository.dart';
import '../../features/audit/data/repositories/audit_repository.dart';
import '../../features/agenda/domain/repositories/i_wait_list_repository.dart';
import '../../features/agenda/data/repositories/wait_list_repository.dart';
import '../../features/procedures/domain/repositories/i_procedures_repository.dart';
import '../../features/procedures/data/repositories/procedures_repository.dart';
import '../../features/reports/domain/repositories/i_reports_repository.dart';
import '../../features/reports/data/repositories/reports_repository.dart';
import '../../features/academic/data/repositories/academic_repository.dart';

import '../../features/auth/presentation/viewmodels/auth_viewmodel.dart';
import '../../features/prontuario/presentation/viewmodels/responsible_pair_provider.dart';

/// Centralização de Provedores de Repositório (Injeção de Dependência).

/// Contador monotonicamente crescente incrementado em login, logout e sync manual
/// para forçar recarregamento limpo dos providers `.autoDispose` clínicos.
final sessionEpochProvider = StateProvider<int>((ref) => 0);

/// Contador incrementado quando um aluno assume um atendimento (claim),
/// revalidando apenas os providers clínicos/prontuário sem destruir a Agenda.
final clinicalAccessEpochProvider = StateProvider<int>((ref) => 0);

final authRepositoryProvider = Provider<IAuthRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final storage = ref.watch(storageServiceProvider);
  return AuthRepository(apiClient, storage);
});

Future<bool> Function() _buildQueueOwnerCheck(Ref ref, String? currentUserId) {
  return () async {
    if (currentUserId == null || currentUserId.isEmpty) {
      return false;
    }
    final ownerId = await ref.read(storageServiceProvider).getPendingQueueOwnerId();
    if (ownerId == null || ownerId.isEmpty) {
      return true;
    }
    return ownerId == currentUserId;
  };
}

final patientRepositoryProvider = Provider<IPatientRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final localDb = ref.watch(databaseProvider);
  final currentUserId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return PatientRepository(
    apiClient,
    localDb,
    (patientId) => ref.read(effectiveResponsiblePairProvider(patientId)),
    _buildQueueOwnerCheck(ref, currentUserId),
  );
});

final appointmentRepositoryProvider = Provider<IAppointmentRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final localDb = ref.watch(databaseProvider);
  final currentUserId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return AppointmentRepository(
    apiClient,
    localDb,
    _buildQueueOwnerCheck(ref, currentUserId),
  );
});

final prontuarioRepositoryProvider = Provider<IProntuarioRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final localDb = ref.watch(databaseProvider);
  final currentUser = ref.watch(authViewModelProvider.select((s) => s.user));
  return ProntuarioRepository(
    apiClient,
    localDb,
    currentUser,
    (patientId) => ref.read(effectiveResponsiblePairProvider(patientId)),
    () => ref.read(storageServiceProvider).getPendingQueueOwnerId(),
  );
});

final userManagementRepositoryProvider = Provider<IUserManagementRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final localDb = ref.watch(databaseProvider);
  return UserManagementRepository(apiClient, localDb);
});

final dashboardRepositoryProvider = Provider<IDashboardRepository>((ref) {
  final localDb = ref.watch(databaseProvider);
  final apiClient = ref.watch(apiClientProvider);
  final currentUserId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return DashboardRepository(localDb, apiClient, _buildQueueOwnerCheck(ref, currentUserId));
});

final attachmentRepositoryProvider = Provider<IAttachmentRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final localDb = ref.watch(databaseProvider);
  final currentUserId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return AttachmentRepository(
    apiClient,
    localDb,
    (patientId) => ref.read(effectiveResponsiblePairProvider(patientId)),
    _buildQueueOwnerCheck(ref, currentUserId),
    () => ref.read(authViewModelProvider).user?.role,
  );
});

final notificationRepositoryProvider = Provider<INotificationRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  return NotificationRepository(apiClient);
});

final auditRepositoryProvider = Provider<IAuditRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final localDb = ref.watch(databaseProvider);
  // Evita dependência circular (CircularDependencyError) com authViewModelProvider,
  // que invoca auditRepositoryProvider em login(), logout() e changePassword().
  return AuditRepository(apiClient, localDb, () async {
    final storage = ref.read(storageServiceProvider);
    final lastUserId = await storage.getLastUserId();
    if (lastUserId == null || lastUserId.isEmpty) {
      return false;
    }
    final ownerId = await storage.getPendingQueueOwnerId();
    if (ownerId == null || ownerId.isEmpty) {
      return true;
    }
    return ownerId == lastUserId;
  });
});

final waitListRepositoryProvider = Provider<IWaitListRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final localDb = ref.watch(databaseProvider);
  final currentUserId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return WaitListRepository(
    apiClient,
    localDb,
    _buildQueueOwnerCheck(ref, currentUserId),
  );
});

final proceduresRepositoryProvider = Provider<IProceduresRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final localDb = ref.watch(databaseProvider);
  final currentUserId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return ProceduresRepository(
    apiClient,
    localDb,
    _buildQueueOwnerCheck(ref, currentUserId),
  );
});

final reportsRepositoryProvider = Provider<IReportsRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  final localDb = ref.watch(databaseProvider);
  final currentUserId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return ReportsRepository(apiClient, localDb, _buildQueueOwnerCheck(ref, currentUserId));
});

final academicRepositoryProvider = Provider<IAcademicRepository>((ref) {
  final apiClient = ref.watch(apiClientProvider);
  return AcademicRepository(apiClient);
});
