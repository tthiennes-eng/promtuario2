namespace DentalClinic.Api.Infrastructure;

/// <summary>
/// Travas determinísticas por paciente compartilhadas entre agendamento (AppointmentsController.Create)
/// e anonimização/exclusão LGPD (PatientsController.Delete).
/// Regra de ordenação anti-deadlock: adquirir SEMPRE o lock de paciente ANTES dos locks de data (BookingLocks).
/// </summary>
internal static class AppointmentBookingLocks
{
    private const int PatientLockStripeCount = 64;
    private static readonly SemaphoreSlim[] PatientLocks =
        Enumerable.Range(0, PatientLockStripeCount).Select(_ => new SemaphoreSlim(1, 1)).ToArray();

    private sealed class SemaphoreReleaser : IDisposable
    {
        private readonly SemaphoreSlim _semaphore;
        private bool _disposed;

        public SemaphoreReleaser(SemaphoreSlim semaphore) => _semaphore = semaphore;

        public void Dispose()
        {
            if (_disposed) return;
            _disposed = true;
            _semaphore.Release();
        }
    }

    public static async Task<IDisposable> AcquirePatientLockAsync(Guid patientId)
    {
        var stripe = (int)((uint)patientId.GetHashCode() % (uint)PatientLockStripeCount);
        var gate = PatientLocks[stripe];
        await gate.WaitAsync();
        return new SemaphoreReleaser(gate);
    }
}
