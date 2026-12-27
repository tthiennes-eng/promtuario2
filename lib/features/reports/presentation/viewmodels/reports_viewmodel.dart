import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/features/auth/domain/entities/user.dart';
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
  /// 0 = Personalizado, 1 = 1º Semestre, 2 = 2º Semestre
  final int selectedAcademicPeriod;

  ReportsState({
    required this.metrics,
    this.academicProduction = const AsyncValue.data([]),
    required this.startDate,
    required this.endDate,
    this.selectedClinic,
    this.clinics = const [],
    this.selectedAcademicPeriod = 0,
  });

  ReportsState copyWith({
    AsyncValue<ClinicPerformanceMetrics?>? metrics,
    AsyncValue<List<AcademicProductionItem>>? academicProduction,
    DateTime? startDate,
    DateTime? endDate,
    Clinic? selectedClinic,
    bool clearClinic = false,
    List<Clinic>? clinics,
    int? selectedAcademicPeriod,
  }) {
    return ReportsState(
      metrics: metrics ?? this.metrics,
      academicProduction: academicProduction ?? this.academicProduction,
      startDate: startDate ?? this.startDate,
      endDate: endDate ?? this.endDate,
      selectedClinic: clearClinic ? null : (selectedClinic ?? this.selectedClinic),
      clinics: clinics ?? this.clinics,
      selectedAcademicPeriod: selectedAcademicPeriod ?? this.selectedAcademicPeriod,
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
  int _requestSeq = 0;

  bool _canLoadClinicMetrics() {
    final user = ref.read(authViewModelProvider).user;
    return user != null && (user.role == UserRole.admin || user.role == UserRole.coordenador);
  }

  bool _canLoadAcademicProduction() {
    final user = ref.read(authViewModelProvider).user;
    return user != null &&
        (user.role == UserRole.admin ||
            user.role == UserRole.coordenador ||
            user.role == UserRole.professor);
  }

  Future<void> _loadClinics() async {
    if (!mounted || !_canLoadAcademicProduction()) return;
    try {
      final proceduresRepo = ref.read(proceduresRepositoryProvider);
      final clinics = await proceduresRepo.getClinics(onlyActive: false);
      if (!mounted) return;
      final selectedId = state.selectedClinic?.id;
      final refreshedSelected = selectedId == null
          ? null
          : clinics.where((c) => c.id == selectedId).firstOrNull;
      state = state.copyWith(
        clinics: clinics,
        selectedClinic: refreshedSelected,
        clearClinic: refreshedSelected == null,
      );
    } catch (_) {
      // Prossegue para carregar métricas mesmo se a listagem de clínicas falhar
    }
  }

  Future<void> _init() async {
    if (!_canLoadAcademicProduction()) {
      state = state.copyWith(
        metrics: const AsyncValue.data(null),
        academicProduction: const AsyncValue.data(<AcademicProductionItem>[]),
      );
      return;
    }
    await _loadClinics();
    if (!mounted) return;
    await refresh();
  }

  Future<void> selectClinic(Clinic? clinic) async {
    if (!mounted) return;
    state = state.copyWith(selectedClinic: clinic, clearClinic: clinic == null);
    await refresh();
  }

  Future<void> setPeriod(DateTime start, DateTime end, {int academicPeriod = 0}) async {
    if (!mounted) return;
    final effectiveEnd = (end.hour == 0 && end.minute == 0 && end.second == 0 && end.millisecond == 0)
        ? DateTime(end.year, end.month, end.day, 23, 59, 59)
        : end;
    state = state.copyWith(
      startDate: start,
      endDate: effectiveEnd,
      selectedAcademicPeriod: academicPeriod,
    );
    await refresh();
  }

  Future<void> refresh() async {
    if (!mounted) return;
    if (!_canLoadAcademicProduction()) {
      state = state.copyWith(
        metrics: const AsyncValue.data(null),
        academicProduction: const AsyncValue.data(<AcademicProductionItem>[]),
      );
      return;
    }

    final seq = ++_requestSeq;
    final loadMetrics = _canLoadClinicMetrics();
    state = state.copyWith(
      metrics: loadMetrics ? const AsyncValue.loading() : const AsyncValue.data(null),
      academicProduction: const AsyncValue.loading(),
    );
    if (state.clinics.isEmpty) {
      await _loadClinics();
      if (!mounted || seq != _requestSeq) return;
    }
    final repo = ref.read(reportsRepositoryProvider);
    final start = state.startDate;
    final end = state.endDate;
    final clinicId = state.selectedClinic?.id;
    final academicFuture = AsyncValue.guard(() => repo.getAcademicProduction(
          start: start,
          end: end,
          clinicId: clinicId,
        ));
    if (!loadMetrics) {
      final academicResult = await academicFuture;
      if (!mounted || seq != _requestSeq) return;
      state = state.copyWith(
        metrics: const AsyncValue.data(null),
        academicProduction: academicResult,
      );
      return;
    }
    final metricsFuture = AsyncValue.guard(() => repo.getClinicMetrics(
          start: start,
          end: end,
          clinicId: clinicId,
        ));
    final results = await Future.wait([metricsFuture, academicFuture]);
    if (!mounted || seq != _requestSeq) return;
    state = state.copyWith(
      metrics: results[0] as AsyncValue<ClinicPerformanceMetrics?>,
      academicProduction: results[1] as AsyncValue<List<AcademicProductionItem>>,
    );
  }
}

final reportsViewModelProvider = StateNotifierProvider<ReportsViewModel, ReportsState>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  return ReportsViewModel(ref);
});
