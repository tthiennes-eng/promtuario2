import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/reports/domain/entities/report_data.dart';
import 'package:promt/features/procedures/domain/entities/clinic.dart';
import 'package:promt/core/providers/providers.dart';

/// Estado do ViewModel de Relatórios.
class ReportsState {
  final AsyncValue<ClinicPerformanceMetrics?> metrics;
  final AsyncValue<List<AcademicProductionItem>> academicProduction;
  final DateTime startDate;
  final DateTime endDate;
  final Clinic? selectedClinic;
  final List<Clinic> clinics;

  ReportsState({
    required this.metrics,
    this.academicProduction = const AsyncValue.data([]),
    required this.startDate,
    required this.endDate,
    this.selectedClinic,
    this.clinics = const [],
  });

  ReportsState copyWith({
    AsyncValue<ClinicPerformanceMetrics?>? metrics,
    AsyncValue<List<AcademicProductionItem>>? academicProduction,
    DateTime? startDate,
    DateTime? endDate,
    Clinic? selectedClinic,
    bool clearClinic = false,
    List<Clinic>? clinics,
  }) {
    return ReportsState(
      metrics: metrics ?? this.metrics,
      academicProduction: academicProduction ?? this.academicProduction,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      selectedClinic: clearClinic ? null : (selectedClinic ?? this.selectedClinic),
      clinics: clinics ?? this.clinics,
    );
  }
}

/// Gerencia relatórios e estatísticas filtrados por clínica e período.
class ReportsViewModel extends StateNotifier<ReportsState> {
  ReportsViewModel(this.ref)
      : super(ReportsState(
          metrics: const AsyncValue.loading(),
          academicProduction: const AsyncValue.loading(),
          startDate: DateTime(DateTime.now().year, DateTime.now().month, 1),
          endDate: DateTime.now(),
        )) {
    _init();
  }

  final Ref ref;

  Future<void> _loadClinics() async {
    try {
      final proceduresRepo = ref.read(proceduresRepositoryProvider);
      final clinics = await proceduresRepo.getClinics(onlyActive: false);
      if (!mounted) return;
      final keepSelected = state.selectedClinic != null && clinics.contains(state.selectedClinic);
      state = state.copyWith(
        clinics: clinics,
        selectedClinic: keepSelected ? state.selectedClinic : null,
        clearClinic: !keepSelected,
      );
    } catch (_) {
      // Prossegue para carregar métricas mesmo se a listagem de clínicas falhar
    }
  }

  Future<void> _init() async {
    await _loadClinics();
    if (!mounted) return;
    await refresh();
  }

  Future<void> selectClinic(Clinic? clinic) async {
    state = state.copyWith(selectedClinic: clinic, clearClinic: clinic == null);
    await refresh();
  }

  Future<void> setPeriod(DateTime start, DateTime end) async {
    final effectiveEnd = (end.hour == 0 && end.minute == 0 && end.second == 0 && end.millisecond == 0)
        ? DateTime(end.year, end.month, end.day, 23, 59, 59)
        : end;
    state = state.copyWith(startDate: start, endDate: effectiveEnd);
    await refresh();
  }

  Future<void> refresh() async {
    if (!mounted) return;
    state = state.copyWith(
      metrics: const AsyncValue.loading(),
      academicProduction: const AsyncValue.loading(),
    );
    if (state.clinics.isEmpty) {
      await _loadClinics();
      if (!mounted) return;
    }
    final repo = ref.read(reportsRepositoryProvider);
    final metricsFuture = AsyncValue.guard(() => repo.getClinicMetrics(
          start: state.startDate,
          end: state.endDate,
          clinicId: state.selectedClinic?.id,
        ));
    final academicFuture = AsyncValue.guard(() => repo.getAcademicProduction(
          start: state.startDate,
          end: state.endDate,
          clinicId: state.selectedClinic?.id,
        ));
    final results = await Future.wait([metricsFuture, academicFuture]);
    if (!mounted) return;
    state = state.copyWith(
      metrics: results[0] as AsyncValue<ClinicPerformanceMetrics?>,
      academicProduction: results[1] as AsyncValue<List<AcademicProductionItem>>,
    );
  }
}

final reportsViewModelProvider = StateNotifierProvider<ReportsViewModel, ReportsState>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return ReportsViewModel(ref);
});
