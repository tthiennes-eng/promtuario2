using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace DentalClinic.Infrastructure.Migrations
{
    /// <inheritdoc />
    public partial class AddAppointmentConcurrencyIndexes : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.Sql(@"
                DROP INDEX IF EXISTS public.""IX_agendamentos_PatientId"";
                CREATE INDEX IF NOT EXISTS ""IX_agendamentos_ClinicId_StartTime_EndTime""
                    ON public.agendamentos (""ClinicId"", ""StartTime"", ""EndTime"");
                CREATE INDEX IF NOT EXISTS ""IX_agendamentos_PatientId_StartTime""
                    ON public.agendamentos (""PatientId"", ""StartTime"");
                CREATE INDEX IF NOT EXISTS ""IX_agendamentos_StudentId_StartTime""
                    ON public.agendamentos (""StudentId"", ""StartTime"");
            ");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.Sql(@"
                DROP INDEX IF EXISTS public.""IX_agendamentos_ClinicId_StartTime_EndTime"";
                DROP INDEX IF EXISTS public.""IX_agendamentos_PatientId_StartTime"";
                DROP INDEX IF EXISTS public.""IX_agendamentos_StudentId_StartTime"";
                CREATE INDEX IF NOT EXISTS ""IX_agendamentos_PatientId""
                    ON public.agendamentos (""PatientId"");
            ");
        }
    }
}
