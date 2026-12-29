using System;
using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace DentalClinic.Infrastructure.Migrations
{
    /// <inheritdoc />
    public partial class AddSecurityAndAcademicEntities : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.Sql(@"
                ALTER TABLE IF EXISTS public.usuarios
                    ADD COLUMN IF NOT EXISTS exige_troca_senha boolean NOT NULL DEFAULT false;

                CREATE TABLE IF NOT EXISTS public.semestres_letivos (
                    id uuid NOT NULL,
                    nome character varying(80) NOT NULL,
                    data_inicio timestamp with time zone NOT NULL,
                    data_fim timestamp with time zone NOT NULL,
                    ativo boolean NOT NULL DEFAULT false,
                    criado_em timestamp with time zone NOT NULL DEFAULT now(),
                    atualizado_em timestamp with time zone NULL,
                    CONSTRAINT ""PK_semestres_letivos"" PRIMARY KEY (id)
                );

                CREATE TABLE IF NOT EXISTS public.duplas_academicas (
                    id uuid NOT NULL,
                    semestre_id uuid NOT NULL,
                    clinica_id uuid NOT NULL,
                    turma character varying(80) NOT NULL,
                    aluno_a_id uuid NOT NULL,
                    aluno_b_id uuid NULL,
                    nome_dupla character varying(255) NOT NULL,
                    ativo boolean NOT NULL DEFAULT true,
                    criado_em timestamp with time zone NOT NULL DEFAULT now(),
                    atualizado_em timestamp with time zone NULL,
                    CONSTRAINT ""PK_duplas_academicas"" PRIMARY KEY (id),
                    CONSTRAINT ""FK_duplas_academicas_clinicas_clinica_id"" FOREIGN KEY (clinica_id) REFERENCES public.clinicas (id) ON DELETE RESTRICT,
                    CONSTRAINT ""FK_duplas_academicas_semestres_letivos_semestre_id"" FOREIGN KEY (semestre_id) REFERENCES public.semestres_letivos (id) ON DELETE RESTRICT,
                    CONSTRAINT ""FK_duplas_academicas_usuarios_aluno_a_id"" FOREIGN KEY (aluno_a_id) REFERENCES public.usuarios (id) ON DELETE RESTRICT,
                    CONSTRAINT ""FK_duplas_academicas_usuarios_aluno_b_id"" FOREIGN KEY (aluno_b_id) REFERENCES public.usuarios (id) ON DELETE RESTRICT
                );

                CREATE TABLE IF NOT EXISTS public.metas_academicas (
                    id uuid NOT NULL,
                    semestre_id uuid NOT NULL,
                    clinica_id uuid NOT NULL,
                    procedimento character varying(200) NOT NULL,
                    quantidade_minima integer NOT NULL DEFAULT 1,
                    descricao character varying(500) NULL,
                    criado_em timestamp with time zone NOT NULL DEFAULT now(),
                    atualizado_em timestamp with time zone NULL,
                    CONSTRAINT ""PK_metas_academicas"" PRIMARY KEY (id),
                    CONSTRAINT ""FK_metas_academicas_clinicas_clinica_id"" FOREIGN KEY (clinica_id) REFERENCES public.clinicas (id) ON DELETE RESTRICT,
                    CONSTRAINT ""FK_metas_academicas_semestres_letivos_semestre_id"" FOREIGN KEY (semestre_id) REFERENCES public.semestres_letivos (id) ON DELETE RESTRICT
                );

                CREATE INDEX IF NOT EXISTS ""IX_duplas_academicas_aluno_a_id"" ON public.duplas_academicas (aluno_a_id);
                CREATE INDEX IF NOT EXISTS ""IX_duplas_academicas_aluno_b_id"" ON public.duplas_academicas (aluno_b_id);
                CREATE INDEX IF NOT EXISTS ""IX_duplas_academicas_clinica_id"" ON public.duplas_academicas (clinica_id);

                DO $$
                BEGIN
                    IF NOT EXISTS (
                        SELECT 1 FROM pg_indexes
                        WHERE schemaname = 'public' AND lower(tablename) = 'duplas_academicas'
                          AND lower(indexname) IN ('ix_duplas_semestre_clinica_a', 'ix_duplas_academicas_semestre_id_clinica_id_aluno_a_id')
                    ) THEN
                        CREATE INDEX ""IX_duplas_academicas_semestre_id_clinica_id_aluno_a_id"" ON public.duplas_academicas (semestre_id, clinica_id, aluno_a_id);
                    END IF;

                    IF NOT EXISTS (
                        SELECT 1 FROM pg_indexes
                        WHERE schemaname = 'public' AND lower(tablename) = 'duplas_academicas'
                          AND lower(indexname) IN ('ix_duplas_semestre_clinica_b', 'ix_duplas_academicas_semestre_id_clinica_id_aluno_b_id')
                    ) THEN
                        CREATE INDEX ""IX_duplas_academicas_semestre_id_clinica_id_aluno_b_id"" ON public.duplas_academicas (semestre_id, clinica_id, aluno_b_id);
                    END IF;

                    IF NOT EXISTS (
                        SELECT 1 FROM pg_indexes
                        WHERE schemaname = 'public' AND lower(tablename) = 'metas_academicas'
                          AND lower(indexname) = 'ix_metas_academicas_clinica_id'
                    ) THEN
                        CREATE INDEX ""IX_metas_academicas_clinica_id"" ON public.metas_academicas (clinica_id);
                    END IF;

                    IF NOT EXISTS (
                        SELECT 1 FROM pg_indexes
                        WHERE schemaname = 'public' AND lower(tablename) = 'metas_academicas'
                          AND lower(indexname) IN ('ix_metas_semestre_clinica_proc', 'ix_metas_academicas_semestre_id_clinica_id_procedimento')
                    ) THEN
                        CREATE UNIQUE INDEX ""IX_metas_academicas_semestre_id_clinica_id_procedimento"" ON public.metas_academicas (semestre_id, clinica_id, procedimento);
                    END IF;

                    IF NOT EXISTS (
                        SELECT 1 FROM pg_indexes
                        WHERE schemaname = 'public' AND lower(tablename) = 'semestres_letivos'
                          AND lower(indexname) = 'ix_semestres_letivos_nome'
                    ) THEN
                        CREATE UNIQUE INDEX ""IX_semestres_letivos_nome"" ON public.semestres_letivos (nome);
                    END IF;
                END $$;
            ");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.DropTable(
                name: "duplas_academicas");

            migrationBuilder.DropTable(
                name: "metas_academicas");

            migrationBuilder.DropTable(
                name: "semestres_letivos");

            migrationBuilder.DropColumn(
                name: "exige_troca_senha",
                table: "usuarios");
        }
    }
}
