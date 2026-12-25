import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/domain/models/dashboard_summary.dart';

/// Provider manual para evitar a dependência de geração de código durante a recuperação do ambiente.
final dashboardSummaryProvider = StreamProvider<DashboardSummary>((ref) {
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(serverIpProvider);
  ref.watch(sessionEpochProvider);
  final auth = ref.read(authViewModelProvider);
  if ((auth.isLoggingOut || (auth.isInitialized && auth.user == null)) &&
      !OfflineDemoSession.isActive) {
    return Stream.value(
      const DashboardSummary(totalPacientes: 0, agendamentosHoje: 0, atendimentos: 0),
    );
  }
  final repository = ref.watch(dashboardRepositoryProvider);
  return repository.watchSummary();
});
