using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace DentalClinic.Infrastructure.Migrations
{
    /// <inheritdoc />
    public partial class AddWaitListQueueNumber : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.AddColumn<int>(
                name: "senha_numero",
                table: "lista_espera",
                type: "integer",
                nullable: false,
                defaultValue: 0);

            migrationBuilder.CreateIndex(
                name: "IX_lista_espera_senha_numero",
                table: "lista_espera",
                column: "senha_numero",
                filter: "senha_numero > 0");

            migrationBuilder.Sql(@"
                CREATE SEQUENCE IF NOT EXISTS public.lista_espera_senha_seq START WITH 1 INCREMENT BY 1;

                DO $$
                DECLARE
                    v_max_num bigint;
                BEGIN
                    WITH ordered AS (
                        SELECT id,
                               ROW_NUMBER() OVER (ORDER BY criado_em ASC, id ASC) AS seq_num
                        FROM public.lista_espera
                        WHERE senha_numero <= 0
                    ),
                    base_offset AS (
                        SELECT COALESCE(MAX(senha_numero), 0) AS max_existing
                        FROM public.lista_espera
                        WHERE senha_numero > 0
                    )
                    UPDATE public.lista_espera AS w
                    SET senha_numero = (SELECT max_existing FROM base_offset) + o.seq_num
                    FROM ordered o
                    WHERE w.id = o.id;

                    SELECT COALESCE(MAX(senha_numero), 0) INTO v_max_num FROM public.lista_espera;
                    IF v_max_num > 0 THEN
                        PERFORM setval('public.lista_espera_senha_seq', v_max_num, true);
                    ELSE
                        PERFORM setval('public.lista_espera_senha_seq', 1, false);
                    END IF;
                END $$;
            ");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.Sql(@"DROP SEQUENCE IF EXISTS public.lista_espera_senha_seq;");

            migrationBuilder.DropIndex(
                name: "IX_lista_espera_senha_numero",
                table: "lista_espera");

            migrationBuilder.DropColumn(
                name: "senha_numero",
                table: "lista_espera");
        }
    }
}
