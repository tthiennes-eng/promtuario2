import 'package:dio/dio.dart';
import 'package:promt/core/demo/offline_demo_seeder.dart';
import 'package:promt/core/network/api_client.dart';
import 'package:promt/core/security/offline_policy.dart';
import '../../domain/entities/academic_models.dart';

abstract class IAcademicRepository {
  Future<List<AcademicSemester>> getSemesters();
  Future<AcademicSemester> createSemester({
    required String name,
    required DateTime startDate,
    required DateTime endDate,
    bool isActive = false,
  });
  Future<void> activateSemester(String id);
  Future<void> deleteSemester(String id);

  Future<List<StudentPair>> getPairs({String? semesterId, String? clinicId});
  Future<StudentPair> createPair({
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required String studentAId,
    String? studentBId,
    String? displayName,
  });
  Future<({int enrolledCount, int skippedCount})> enrollClinicStudents({
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required List<String> studentIds,
  });
  Future<StudentPair> updatePair({
    required String id,
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required String studentAId,
    String? studentBId,
    String? displayName,
    bool isActive = true,
  });
  Future<void> splitPair(String id);
  Future<void> deletePair(String id);
  Future<int> clearPairs({required String semesterId, String? clinicId});

  Future<List<AcademicGoal>> getGoals({String? semesterId, String? clinicId, String? studentId});
  Future<AcademicGoal> createGoal({
    required String semesterId,
    required String clinicId,
    required String procedureName,
    required int requiredCount,
    String? description,
    String? studentId,
  });
  Future<void> deleteGoal(String id);

  Future<AcademicProgressSummary> getGoalsProgress({String? semesterId, String? clinicId});
}

class AcademicRepository implements IAcademicRepository {
  final ApiClient _apiClient;

  AcademicRepository(this._apiClient);

  static final Options _noCacheOptions = Options(
    headers: const {
      'Cache-Control': 'no-cache',
      'Pragma': 'no-cache',
    },
  );

  Never _rethrowWithOfflineCheck(Object e) {
    if (e is DioException && !OfflinePolicy.isOfflineModeEnabled && OfflinePolicy.isConnectivityError(e)) {
      throw const OfflineDisabledException();
    }
    throw e;
  }

  @override
  Future<List<AcademicSemester>> getSemesters() async {
    if (OfflineDemoSession.isActive) return const [];
    try {
      final response = await _apiClient.instance.get(
        '/academic/semesters',
        options: _noCacheOptions,
      );
      final list = response.data is List ? response.data as List : const [];
      return list
          .whereType<Map>()
          .map((m) => AcademicSemester.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<AcademicSemester> createSemester({
    required String name,
    required DateTime startDate,
    required DateTime endDate,
    bool isActive = false,
  }) async {
    try {
      final startUtcDate = DateTime.utc(startDate.year, startDate.month, startDate.day);
      final endUtcDate = DateTime.utc(endDate.year, endDate.month, endDate.day);
      final response = await _apiClient.instance.post('/academic/semesters', data: {
        'name': name.trim(),
        'startDate': startUtcDate.toIso8601String(),
        'endDate': endUtcDate.toIso8601String(),
        'isActive': isActive,
      });
      return AcademicSemester.fromJson(Map<String, dynamic>.from(response.data as Map));
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<void> activateSemester(String id) async {
    try {
      await _apiClient.instance.patch('/academic/semesters/$id/activate');
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<void> deleteSemester(String id) async {
    try {
      await _apiClient.instance.delete('/academic/semesters/$id');
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<List<StudentPair>> getPairs({String? semesterId, String? clinicId}) async {
    if (OfflineDemoSession.isActive) return const [];
    try {
      final response = await _apiClient.instance.get(
        '/academic/pairs',
        queryParameters: {
          if (semesterId != null && semesterId.isNotEmpty) 'semesterId': semesterId,
          if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
        },
        options: _noCacheOptions,
      );
      final list = response.data is List ? response.data as List : const [];
      return list
          .whereType<Map>()
          .map((m) => StudentPair.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<StudentPair> createPair({
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required String studentAId,
    String? studentBId,
    String? displayName,
  }) async {
    try {
      final response = await _apiClient.instance.post('/academic/pairs', data: {
        'semesterId': semesterId,
        'clinicId': clinicId,
        'classGroup': classGroup.trim(),
        'studentAId': studentAId,
        if (studentBId != null && studentBId.isNotEmpty) 'studentBId': studentBId,
        if (displayName != null && displayName.trim().isNotEmpty) 'displayName': displayName.trim(),
      });
      return StudentPair.fromJson(Map<String, dynamic>.from(response.data as Map));
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<({int enrolledCount, int skippedCount})> enrollClinicStudents({
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required List<String> studentIds,
  }) async {
    try {
      final response = await _apiClient.instance.post('/academic/pairs/enroll-students', data: {
        'semesterId': semesterId,
        'clinicId': clinicId,
        'classGroup': classGroup.trim(),
        'studentIds': studentIds,
      });
      final map = response.data is Map ? Map<String, dynamic>.from(response.data as Map) : const <String, dynamic>{};
      final enrolled = (map['enrolledCount'] as num?)?.toInt() ?? 0;
      final skipped = (map['skippedCount'] as num?)?.toInt() ?? 0;
      return (enrolledCount: enrolled, skippedCount: skipped);
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<StudentPair> updatePair({
    required String id,
    required String semesterId,
    required String clinicId,
    required String classGroup,
    required String studentAId,
    String? studentBId,
    String? displayName,
    bool isActive = true,
  }) async {
    try {
      final response = await _apiClient.instance.put('/academic/pairs/$id', data: {
        'semesterId': semesterId,
        'clinicId': clinicId,
        'classGroup': classGroup.trim(),
        'studentAId': studentAId,
        if (studentBId != null && studentBId.isNotEmpty) 'studentBId': studentBId,
        if (displayName != null && displayName.trim().isNotEmpty) 'displayName': displayName.trim(),
        'isActive': isActive,
      });
      return StudentPair.fromJson(Map<String, dynamic>.from(response.data as Map));
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<void> splitPair(String id) async {
    try {
      await _apiClient.instance.post('/academic/pairs/$id/split');
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<void> deletePair(String id) async {
    try {
      await _apiClient.instance.delete('/academic/pairs/$id');
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<int> clearPairs({required String semesterId, String? clinicId}) async {
    try {
      final response = await _apiClient.instance.delete(
        '/academic/pairs/clear',
        queryParameters: {
          'semesterId': semesterId,
          if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
        },
      );
      final map = response.data is Map ? Map<String, dynamic>.from(response.data as Map) : const <String, dynamic>{};
      return (map['removedPairsCount'] as num?)?.toInt() ?? 0;
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<List<AcademicGoal>> getGoals({String? semesterId, String? clinicId, String? studentId}) async {
    if (OfflineDemoSession.isActive) return const [];
    try {
      final response = await _apiClient.instance.get(
        '/academic/goals',
        queryParameters: {
          if (semesterId != null && semesterId.isNotEmpty) 'semesterId': semesterId,
          if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
          if (studentId != null && studentId.isNotEmpty) 'studentId': studentId,
        },
        options: _noCacheOptions,
      );
      final list = response.data is List ? response.data as List : const [];
      return list
          .whereType<Map>()
          .map((m) => AcademicGoal.fromJson(Map<String, dynamic>.from(m)))
          .toList();
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<AcademicGoal> createGoal({
    required String semesterId,
    required String clinicId,
    required String procedureName,
    required int requiredCount,
    String? description,
    String? studentId,
  }) async {
    try {
      final response = await _apiClient.instance.post('/academic/goals', data: {
        'semesterId': semesterId,
        'clinicId': clinicId,
        'procedureName': procedureName.trim(),
        'requiredCount': requiredCount,
        if (description != null && description.trim().isNotEmpty) 'description': description.trim(),
        if (studentId != null && studentId.isNotEmpty) 'studentId': studentId,
      });
      return AcademicGoal.fromJson(Map<String, dynamic>.from(response.data as Map));
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<void> deleteGoal(String id) async {
    try {
      await _apiClient.instance.delete('/academic/goals/$id');
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }

  @override
  Future<AcademicProgressSummary> getGoalsProgress({String? semesterId, String? clinicId}) async {
    if (OfflineDemoSession.isActive) {
      return const AcademicProgressSummary(semester: null, goals: [], pairProgress: [], studentProgress: []);
    }
    try {
      final response = await _apiClient.instance.get(
        '/academic/goals/progress',
        queryParameters: {
          if (semesterId != null && semesterId.isNotEmpty) 'semesterId': semesterId,
          if (clinicId != null && clinicId.isNotEmpty) 'clinicId': clinicId,
        },
        options: _noCacheOptions,
      );
      return AcademicProgressSummary.fromJson(Map<String, dynamic>.from(response.data as Map));
    } catch (e) {
      _rethrowWithOfflineCheck(e);
    }
  }
}
