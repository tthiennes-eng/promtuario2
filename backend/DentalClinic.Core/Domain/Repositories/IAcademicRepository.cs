using DentalClinic.Core.Domain.Entities;

namespace DentalClinic.Core.Domain.Repositories;

public interface IAcademicRepository
{
    Task<IEnumerable<AcademicSemester>> GetSemestersAsync();
    Task<AcademicSemester?> GetSemesterByIdAsync(Guid id);
    Task<AcademicSemester?> GetActiveSemesterAsync();
    Task AddSemesterAsync(AcademicSemester semester);
    Task UpdateSemesterAsync(AcademicSemester semester);
    Task SetActiveSemesterAsync(Guid semesterId);
    Task<(int PairsCount, int GoalsCount)> CountSemesterDependenciesAsync(Guid semesterId);
    Task DeleteSemesterAsync(AcademicSemester semester);
    Task DeleteSemesterWithDependenciesAsync(AcademicSemester semester);
    Task<(int RemovedPairsCount, int RemovedGoalsCount)> ClearPairsAndGoalsAsync(Guid semesterId, Guid? clinicId = null);

    Task<IEnumerable<StudentPair>> GetPairsAsync(Guid? semesterId = null, Guid? clinicId = null, bool includeInactive = false);
    Task<StudentPair?> GetPairByIdAsync(Guid id);
    Task<IEnumerable<StudentPair>> GetActivePairsForStudentAsync(Guid studentId, Guid? clinicId = null);
    Task<HashSet<Guid>> GetActivePartnerStudentIdsAsync(Guid studentId);
    Task AddPairAsync(StudentPair pair);
    Task UpdatePairAsync(StudentPair pair);
    Task SavePairAndRemoveRedundantAsync(StudentPair pair, bool isNew, IReadOnlyCollection<Guid> redundantPairIds);
    Task SplitPairAsync(StudentPair updatedPairA, StudentPair? individualB);
    Task DeletePairAsync(StudentPair pair);

    Task<IEnumerable<AcademicGoal>> GetGoalsAsync(Guid? semesterId = null, Guid? clinicId = null, Guid? studentId = null);
    Task<AcademicGoal?> GetGoalByIdAsync(Guid id);
    Task AddGoalAsync(AcademicGoal goal);
    Task UpdateGoalAsync(AcademicGoal goal);
    Task DeleteGoalAsync(AcademicGoal goal);
}
