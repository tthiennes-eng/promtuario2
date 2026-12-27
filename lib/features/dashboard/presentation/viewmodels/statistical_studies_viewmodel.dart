import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:promt/core/providers/providers.dart';
import 'package:promt/features/auth/presentation/viewmodels/auth_viewmodel.dart';
import 'package:promt/features/dashboard/data/repositories/statistical_studies_repository.dart';

DateTime _subtractMonthsClamped(DateTime base, int monthsToSubtract) {
  final totalMonths = base.year * 12 + (base.month - 1) - monthsToSubtract;
  final targetYear = totalMonths ~/ 12;
  final targetMonth = (totalMonths % 12) + 1;
  final lastDayOfTargetMonth = DateTime(targetYear, targetMonth + 1, 0).day;
  final clampedDay = base.day > lastDayOfTargetMonth ? lastDayOfTargetMonth : base.day;
  return DateTime(targetYear, targetMonth, clampedDay);
}

enum StatisticalPeriodFilter {
  all('Todo o período'),
  days30('Últimos 30 dias'),
  days90('Últimos 90 dias'),
  months6('Últimos 6 meses'),
  year1('Último ano');

  final String label;
  const StatisticalPeriodFilter(this.label);

  DateTime? get startDate {
    final now = DateTime.now();
    switch (this) {
      case StatisticalPeriodFilter.all:
        return null;
      case StatisticalPeriodFilter.days30:
        return now.subtract(const Duration(days: 30));
      case StatisticalPeriodFilter.days90:
        return now.subtract(const Duration(days: 90));
      case StatisticalPeriodFilter.months6:
        return _subtractMonthsClamped(now, 6);
      case StatisticalPeriodFilter.year1:
        return _subtractMonthsClamped(now, 12);
    }
  }
}

class StatisticalFilter {
  final StatisticalPeriodFilter period;
  final String? clinicId;

  const StatisticalFilter({
    this.period = StatisticalPeriodFilter.all,
    this.clinicId,
  });

  StatisticalFilter copyWith({
    StatisticalPeriodFilter? period,
    String? clinicId,
    bool clearClinic = false,
  }) {
    return StatisticalFilter(
      period: period ?? this.period,
      clinicId: clearClinic ? null : (clinicId ?? this.clinicId),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is StatisticalFilter &&
          period == other.period &&
          clinicId == other.clinicId;

  @override
  int get hashCode => Object.hash(period, clinicId);
}

final statisticalStudiesRepositoryProvider = Provider<StatisticalStudiesRepository>((ref) {
  final api = ref.watch(apiClientProvider);
  final db = ref.watch(databaseProvider);
  final currentUserId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  return StatisticalStudiesRepository(
    api,
    db,
    getCurrentRole: () => ref.read(authViewModelProvider).user?.role,
    canUseUnsyncedLocal: () async {
      if (currentUserId == null || currentUserId.isEmpty) {
        return false;
      }
      final ownerId = await ref.read(storageServiceProvider).getPendingQueueOwnerId();
      if (ownerId == null || ownerId.isEmpty) {
        return true;
      }
      return ownerId == currentUserId;
    },
  );
});

final statisticalFilterProvider = StateProvider<StatisticalFilter>((ref) {
  return const StatisticalFilter();
});

final statisticalStudiesProvider = FutureProvider.autoDispose<Map<String, dynamic>>((ref) async {
  ref.watch(sessionEpochProvider);
  final userId = ref.watch(authViewModelProvider.select((s) => s.user?.id));
  if (userId == null || userId.isEmpty) {
    return const <String, dynamic>{};
  }
  final repo = ref.watch(statisticalStudiesRepositoryProvider);
  final filter = ref.watch(statisticalFilterProvider);
  return repo.getStatisticalStudies(
    start: filter.period.startDate,
    end: filter.period == StatisticalPeriodFilter.all ? null : DateTime.now(),
    clinicId: filter.clinicId,
  );
});
