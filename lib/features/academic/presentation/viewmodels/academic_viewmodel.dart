import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import '../../domain/entities/academic_models.dart';

class AcademicState {
  final List<AcademicSemester> semesters;
  final List<StudentPair> pairs;
  final AcademicProgressSummary? progress;
  final String? selectedSemesterId;
  final String? selectedClinicId;
  final bool isLoading;
  final String? error;

  const AcademicState({
    this.semesters = const [],
    this.pairs = const [],
    this.progress,
    this.selectedSemesterId,
    this.selectedClinicId,
    this.isLoading = false,
    this.error,
  });

  AcademicSemester? get selectedSemester {
    if (selectedSemesterId != null) {
      for (final s in semesters) {
        if (s.id == selectedSemesterId) return s;
      }
    }
    for (final s in semesters) {
      if (s.isActive) return s;
    }
    return semesters.isNotEmpty ? semesters.first : null;
  }

  AcademicState copyWith({
    List<AcademicSemester>? semesters,
    List<StudentPair>? pairs,
    AcademicProgressSummary? progress,
    String? selectedSemesterId,
    bool clearSelectedSemester = false,
    String? selectedClinicId,
    bool clearSelectedClinic = false,
    bool? isLoading,
    String? error,
    bool clearError = false,
  }) {
    return AcademicState(
      semesters: semesters ?? this.semesters,
      pairs: pairs ?? this.pairs,
      progress: progress ?? this.progress,
      selectedSemesterId: clearSelectedSemester ? null : (selectedSemesterId ?? this.selectedSemesterId),
      selectedClinicId: clearSelectedClinic ? null : (selectedClinicId ?? this.selectedClinicId),
      isLoading: isLoading ?? this.isLoading,
      error: clearError ? null : (error ?? this.error),
    );
  }
}

class AcademicViewModel extends StateNotifier<AcademicState> {
  final Ref ref;
  int _loadSeq = 0;

  AcademicViewModel(this.ref) : super(const AcademicState(isLoading: true)) {
    loadAll();
  }

  Future<void> loadAll() async {
    if (!mounted) return;
    final seq = ++_loadSeq;
    if (ref.read(authViewModelProvider).user == null) {
      state = const AcademicState();
      return;
    }
    state = state.copyWith(isLoading: true, clearError: true);
    try {
      final repo = ref.read(academicRepositoryProvider);
      final semesters = await repo.getSemesters();
      if (!mounted || seq != _loadSeq) return;

      String? semId = state.selectedSemesterId;
      if (semId == null || !semesters.any((s) => s.id == semId)) {
        final active = semesters.where((s) => s.isActive).firstOrNull;
        semId = active?.id ?? (semesters.isNotEmpty ? semesters.first.id : null);
      }

      final clinicId = state.selectedClinicId;
      final pairs = semId != null
          ? await repo.getPairs(semesterId: semId, clinicId: clinicId)
          : const <StudentPair>[];
      if (!mounted || seq != _loadSeq) return;
      final progress = semId != null
          ? await repo.getGoalsProgress(semesterId: semId, clinicId: clinicId)
          : const AcademicProgressSummary(semester: null, goals: [], pairProgress: []);
      if (!mounted || seq != _loadSeq) return;

      state = state.copyWith(
        semesters: semesters,
        pairs: pairs,
        progress: progress,
        selectedSemesterId: semId,
        clearSelectedSemester: semId == null,
        isLoading: false,
        clearError: true,
      );
    } catch (e) {
      if (!mounted || seq != _loadSeq) return;
      state = state.copyWith(isLoading: false, error: e.toString());
    }
  }

  Future<void> selectSemester(String? semesterId) async {
    state = state.copyWith(
      selectedSemesterId: semesterId,
      clearSelectedSemester: semesterId == null,
    );
    await loadAll();
  }

  Future<void> selectClinic(String? clinicId) async {
    state = state.copyWith(
      selectedClinicId: clinicId,
      clearSelectedClinic: clinicId == null,
    );
    await loadAll();
  }

  Future<void> createSemester({
    required String name,
    required DateTime startDate,
    required DateTime endDate,
    bool isActive = false,
  }) async {
    await ref.read(academicRepositoryProvider).createSemester(
          name: name,
          startDate: startDate,
          endDate: endDate,
          isActive: isActive,
        );
    await loadAll();
  }

  Future<void> activateSemester(String id) async {
    await ref.read(academicRepositoryProvider).activateSemester(id);
    if (!mounted) return;
    state = state.copyWith(selectedSemesterId: id);
    await loadAll();
  }

  Future<void> deleteSemester(String id) async {
    await ref.read(academicRepositoryProvider).deleteSemester(id);
    if (!mounted) return;
    if (state.selectedSemesterId == id) {
      state = state.copyWith(clearSelectedSemester: true);
    }
    await loadAll();
  }

  Future<void> createPair({
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required String studentAId,
    String? studentBId,
    String? displayName,
  }) async {
    await ref.read(academicRepositoryProvider).createPair(
          semesterId: semesterId,
          clinicId: clinicId,
          classGroup: classGroup,
          studentAId: studentAId,
          studentBId: studentBId,
          displayName: displayName,
        );
    await loadAll();
  }

  Future<({int enrolledCount, int skippedCount})> enrollClinicStudents({
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required List<String> studentIds,
  }) async {
    final result = await ref.read(academicRepositoryProvider).enrollClinicStudents(
          semesterId: semesterId,
          clinicId: clinicId,
          classGroup: classGroup,
          studentIds: studentIds,
        );
    await loadAll();
    return result;
  }

  Future<void> updatePair({
    required String id,
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required String studentAId,
    String? studentBId,
    String? displayName,
    bool isActive = true,
  }) async {
    await ref.read(academicRepositoryProvider).updatePair(
          id: id,
          semesterId: semesterId,
          clinicId: clinicId,
          classGroup: classGroup,
          studentAId: studentAId,
          studentBId: studentBId,
          displayName: displayName,
          isActive: isActive,
        );
    await loadAll();
  }

  Future<void> splitPair(String id) async {
    await ref.read(academicRepositoryProvider).splitPair(id);
    await loadAll();
  }

  Future<void> deletePair(String id) async {
    await ref.read(academicRepositoryProvider).deletePair(id);
    await loadAll();
  }

  Future<int> clearPairs({required String semesterId, String? clinicId}) async {
    final removed = await ref.read(academicRepositoryProvider).clearPairs(
          semesterId: semesterId,
          clinicId: clinicId,
        );
    await loadAll();
    return removed;
  }

  Future<void> createGoal({
    required String semesterId,
    required String clinicId,
    required String procedureName,
    required int requiredCount,
    String? description,
    String? studentId,
  }) async {
    await ref.read(academicRepositoryProvider).createGoal(
          semesterId: semesterId,
          clinicId: clinicId,
          procedureName: procedureName,
          requiredCount: requiredCount,
          description: description,
          studentId: studentId,
        );
    await loadAll();
  }

  Future<void> deleteGoal(String id) async {
    await ref.read(academicRepositoryProvider).deleteGoal(id);
    await loadAll();
  }
}

final academicViewModelProvider = StateNotifierProvider<AcademicViewModel, AcademicState>((ref) {
  ref.watch(serverIpProvider);
  ref.watch(authViewModelProvider.select((s) => s.user?.id));
  ref.watch(sessionEpochProvider);
  return AcademicViewModel(ref);
});

/// Carrega todos os vínculos ativos (alunos individuais e duplas) do semestre ativo
/// em TODAS as clínicas — independente do filtro de clínica selecionado na aba Gestão Acadêmica.
final activeSemesterPairsProvider = FutureProvider.autoDispose<List<StudentPair>>((ref) async {
  ref.watch(serverIpProvider);
  ref.watch(sessionEpochProvider);
  final userId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  if (userId == null) return const [];

  // Reage automaticamente a alterações feitas na Gestão Acadêmica
  ref.watch(academicViewModelProvider.select((s) => s.pairs));

  try {
    final repo = ref.read(academicRepositoryProvider);
    final semesters = await repo.getSemesters();
    if (semesters.isEmpty) return const [];
    final active = semesters.where((s) => s.isActive).firstOrNull ?? semesters.first;
    final pairs = await repo.getPairs(semesterId: active.id);
    return pairs.where((p) => p.isActive).toList();
  } catch (_) {
    return ref.read(academicViewModelProvider).pairs.where((p) => p.isActive).toList();
  }
});
