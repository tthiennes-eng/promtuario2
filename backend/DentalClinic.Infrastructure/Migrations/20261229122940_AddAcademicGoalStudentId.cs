using System;
using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace DentalClinic.Infrastructure.Migrations
{
    /// <inheritdoc />
    public partial class AddAcademicGoalStudentId : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.Sql(@"
                DROP INDEX IF EXISTS public.ix_metas_semestre_clinica_proc;
                DROP INDEX IF EXISTS public.""IX_metas_academicas_semestre_id_clinica_id_procedimento"";

                ALTER TABLE public.metas_academicas
                    ADD COLUMN IF NOT EXISTS aluno_id uuid NULL;

                DO $$
                BEGIN
                    IF NOT EXISTS (
                        SELECT 1 FROM pg_constraint
                        WHERE conname = 'FK_metas_academicas_usuarios_aluno_id'
                    ) THEN
                        ALTER TABLE public.metas_academicas
                            ADD CONSTRAINT ""FK_metas_academicas_usuarios_aluno_id""
                            FOREIGN KEY (aluno_id) REFERENCES public.usuarios (id) ON DELETE RESTRICT;
                    END IF;

                    IF NOT EXISTS (
                        SELECT 1 FROM pg_indexes
                        WHERE schemaname = 'public' AND tablename = 'metas_academicas'
                          AND indexname IN ('ix_metas_aluno_id', 'IX_metas_academicas_aluno_id')
                    ) THEN
                        CREATE INDEX ""IX_metas_academicas_aluno_id"" ON public.metas_academicas (aluno_id);
                    END IF;

                    IF NOT EXISTS (
                        SELECT 1 FROM pg_indexes
                        WHERE schemaname = 'public' AND tablename = 'metas_academicas'
                          AND indexname IN ('ix_metas_semestre_clinica_proc_aluno', 'IX_metas_academicas_semestre_id_clinica_id_procedimento_aluno_~')
                    ) THEN
                        CREATE UNIQUE INDEX ""IX_metas_academicas_semestre_id_clinica_id_procedimento_aluno_~""
                            ON public.metas_academicas (semestre_id, clinica_id, procedimento, aluno_id);
                    END IF;
                END $$;
            ");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropForeignKey(
                name: "FK_metas_academicas_usuarios_aluno_id",
                table: "metas_academicas");

            migrationBuilder.DropIndex(
                name: "IX_metas_academicas_aluno_id",
                table: "metas_academicas");

            migrationBuilder.DropIndex(
                name: "IX_metas_academicas_semestre_id_clinica_id_procedimento_aluno_~",
                table: "metas_academicas");

            migrationBuilder.DropColumn(
                name: "aluno_id",
                table: "metas_academicas");

            migrationBuilder.CreateIndex(
                name: "IX_metas_academicas_semestre_id_clinica_id_procedimento",
                table: "metas_academicas",
                columns: new[] { "semestre_id", "clinica_id", "procedimento" },
                unique: true);
        }
    }
}
