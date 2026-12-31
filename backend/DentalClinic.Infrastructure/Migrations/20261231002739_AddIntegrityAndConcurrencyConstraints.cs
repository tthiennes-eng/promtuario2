using Microsoft.EntityFrameworkCore.Migrations;

#nullable disable

namespace DentalClinic.Infrastructure.Migrations
{
    /// <inheritdoc />
    public partial class AddIntegrityAndConcurrencyConstraints : Migration
    {
        /// <inheritdoc />
        protected override void Up(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.Sql(@"
                -- 1. Extensão btree_gist e sequência atômica de ordem de cadastro de pacientes
                CREATE EXTENSION IF NOT EXISTS btree_gist;
                CREATE SEQUENCE IF NOT EXISTS public.pacientes_ordem_cadastro_seq START WITH 1 INCREMENT BY 1;

                DO $$
                DECLARE
                    v_max_ord bigint;
                BEGIN
                    IF to_regclass('public.pacientes') IS NOT NULL THEN
                        SELECT COALESCE(MAX(ordem_cadastro), 0) INTO v_max_ord FROM public.pacientes;
                        IF v_max_ord > 0 THEN
                            PERFORM setval('public.pacientes_ordem_cadastro_seq', v_max_ord, true);
                        ELSE
                            PERFORM setval('public.pacientes_ordem_cadastro_seq', 1, false);
                        END IF;
                    END IF;
                END $$;

                -- 2. Ajuste não destrutivo de comprimento máximo de StudentName/ProfessorName
                --    (nunca trunca registros legados; emite NOTICE se houver valor legado > 255 chars)
                DO $$
                BEGIN
                    IF to_regclass('public.agendamentos') IS NOT NULL THEN
                        IF NOT EXISTS (SELECT 1 FROM public.agendamentos WHERE ""StudentName"" IS NOT NULL AND char_length(""StudentName"") > 255) THEN
                            ALTER TABLE public.agendamentos ALTER COLUMN ""StudentName"" TYPE character varying(255);
                        ELSE
                            RAISE NOTICE 'Valores legados > 255 chars encontrados em agendamentos.StudentName; alteração de tipo adiada sem truncar dados.';
                        END IF;

                        IF NOT EXISTS (SELECT 1 FROM public.agendamentos WHERE ""ProfessorName"" IS NOT NULL AND char_length(""ProfessorName"") > 255) THEN
                            ALTER TABLE public.agendamentos ALTER COLUMN ""ProfessorName"" TYPE character varying(255);
                        ELSE
                            RAISE NOTICE 'Valores legados > 255 chars encontrados em agendamentos.ProfessorName; alteração de tipo adiada sem truncar dados.';
                        END IF;
                    END IF;
                END $$;

                -- 3. Índices não-únicos auxiliares (idempotentes)
                CREATE INDEX IF NOT EXISTS ""IX_receitas_ClinicId"" ON public.receitas (""ClinicId"");
                CREATE INDEX IF NOT EXISTS ""IX_atestados_ClinicId"" ON public.atestados (""ClinicId"");
                CREATE INDEX IF NOT EXISTS ""IX_agendamentos_ProfessorId_StartTime"" ON public.agendamentos (""ProfessorId"", ""StartTime"");

                -- 4. Índices únicos parciais e case-insensitive (com guarda contra duplicatas legadas sem apagar dados)
                DROP INDEX IF EXISTS public.""IX_lista_espera_paciente_id"";

                DO $$
                BEGIN
                    IF to_regclass('public.lista_espera') IS NOT NULL
                       AND NOT EXISTS (
                           SELECT 1 FROM pg_indexes
                           WHERE schemaname = 'public' AND tablename = 'lista_espera'
                             AND lower(indexname) = lower('IX_lista_espera_paciente_clinica_ativo')
                       ) THEN
                        IF NOT EXISTS (
                            SELECT 1 FROM public.lista_espera
                            WHERE resolvido = false
                            GROUP BY paciente_id, clinica_id
                            HAVING count(*) > 1
                        ) THEN
                            CREATE UNIQUE INDEX ""IX_lista_espera_paciente_clinica_ativo""
                                ON public.lista_espera (paciente_id, clinica_id)
                                WHERE resolvido = false;
                        ELSE
                            RAISE NOTICE 'Duplicatas ativas legadas encontradas em lista_espera; índice único IX_lista_espera_paciente_clinica_ativo adiado para saneamento manual.';
                        END IF;
                    END IF;

                    IF to_regclass('public.semestres_letivos') IS NOT NULL
                       AND NOT EXISTS (
                           SELECT 1 FROM pg_indexes
                           WHERE schemaname = 'public' AND tablename = 'semestres_letivos'
                             AND lower(indexname) = lower('IX_semestres_letivos_ativo_unico')
                       ) THEN
                        IF (SELECT count(*) FROM public.semestres_letivos WHERE ativo = true) <= 1 THEN
                            CREATE UNIQUE INDEX ""IX_semestres_letivos_ativo_unico""
                                ON public.semestres_letivos (ativo)
                                WHERE ativo = true;
                        ELSE
                            RAISE NOTICE 'Múltiplos semestres ativos legados encontrados em semestres_letivos; índice IX_semestres_letivos_ativo_unico adiado para saneamento manual.';
                        END IF;
                    END IF;

                    IF to_regclass('public.metas_academicas') IS NOT NULL
                       AND NOT EXISTS (
                           SELECT 1 FROM pg_indexes
                           WHERE schemaname = 'public' AND tablename = 'metas_academicas'
                             AND lower(indexname) = lower('IX_metas_academicas_semestre_clinica_proc_global')
                       ) THEN
                        IF NOT EXISTS (
                            SELECT 1 FROM public.metas_academicas
                            WHERE aluno_id IS NULL
                            GROUP BY semestre_id, clinica_id, procedimento
                            HAVING count(*) > 1
                        ) THEN
                            CREATE UNIQUE INDEX ""IX_metas_academicas_semestre_clinica_proc_global""
                                ON public.metas_academicas (semestre_id, clinica_id, procedimento)
                                WHERE aluno_id IS NULL;
                        ELSE
                            RAISE NOTICE 'Metas globais duplicadas (aluno_id IS NULL) encontradas em metas_academicas; índice IX_metas_academicas_semestre_clinica_proc_global adiado para saneamento manual.';
                        END IF;
                    END IF;

                    IF to_regclass('public.clinicas') IS NOT NULL
                       AND NOT EXISTS (
                           SELECT 1 FROM pg_indexes
                           WHERE schemaname = 'public' AND tablename = 'clinicas'
                             AND lower(indexname) = 'ix_clinicas_nome_lower_unique'
                       ) THEN
                        IF NOT EXISTS (
                            SELECT 1 FROM public.clinicas
                            GROUP BY lower(trim(nome))
                            HAVING count(*) > 1
                        ) THEN
                            CREATE UNIQUE INDEX ix_clinicas_nome_lower_unique
                                ON public.clinicas (lower(trim(nome)));
                        ELSE
                            RAISE NOTICE 'Nomes de clínicas duplicados legados encontrados; índice ix_clinicas_nome_lower_unique adiado para saneamento manual.';
                        END IF;
                    END IF;
                END $$;

                -- 5. Substitui FKs CASCADE legadas em Attachments e MedicalRecords por ON DELETE RESTRICT (CRIT-02)
                DO $$
                BEGIN
                    IF to_regclass('public.""Attachments""') IS NOT NULL THEN
                        ALTER TABLE public.""Attachments"" DROP CONSTRAINT IF EXISTS ""FK_Attachments_pacientes_PatientId"";
                        ALTER TABLE public.""Attachments""
                            ADD CONSTRAINT ""FK_Attachments_pacientes_PatientId""
                            FOREIGN KEY (""PatientId"") REFERENCES public.pacientes (id) ON DELETE RESTRICT NOT VALID;
                        IF NOT EXISTS (
                            SELECT 1 FROM public.""Attachments"" a
                            LEFT JOIN public.pacientes p ON p.id = a.""PatientId""
                            WHERE p.id IS NULL
                        ) THEN
                            ALTER TABLE public.""Attachments"" VALIDATE CONSTRAINT ""FK_Attachments_pacientes_PatientId"";
                        ELSE
                            RAISE NOTICE 'Órfãos legados em Attachments.PatientId; FK mantida como NOT VALID (bloqueia novas gravações inválidas sem apagar dados).';
                        END IF;
                    END IF;

                    IF to_regclass('public.""MedicalRecords""') IS NOT NULL THEN
                        ALTER TABLE public.""MedicalRecords"" DROP CONSTRAINT IF EXISTS ""FK_MedicalRecords_pacientes_PatientId"";
                        ALTER TABLE public.""MedicalRecords""
                            ADD CONSTRAINT ""FK_MedicalRecords_pacientes_PatientId""
                            FOREIGN KEY (""PatientId"") REFERENCES public.pacientes (id) ON DELETE RESTRICT NOT VALID;
                        IF NOT EXISTS (
                            SELECT 1 FROM public.""MedicalRecords"" m
                            LEFT JOIN public.pacientes p ON p.id = m.""PatientId""
                            WHERE p.id IS NULL
                        ) THEN
                            ALTER TABLE public.""MedicalRecords"" VALIDATE CONSTRAINT ""FK_MedicalRecords_pacientes_PatientId"";
                        ELSE
                            RAISE NOTICE 'Órfãos legados em MedicalRecords.PatientId; FK mantida como NOT VALID (bloqueia novas gravações inválidas sem apagar dados).';
                        END IF;
                    END IF;
                END $$;

                -- 6. Foreign keys faltantes com ON DELETE RESTRICT (NOT VALID + validação condicional segura)
                DO $$
                BEGIN
                    IF to_regclass('public.agendamentos') IS NOT NULL THEN
                        IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'FK_agendamentos_clinicas_ClinicId' AND conrelid = 'public.agendamentos'::regclass) THEN
                            ALTER TABLE public.agendamentos
                                ADD CONSTRAINT ""FK_agendamentos_clinicas_ClinicId""
                                FOREIGN KEY (""ClinicId"") REFERENCES public.clinicas (id) ON DELETE RESTRICT NOT VALID;
                            IF NOT EXISTS (
                                SELECT 1 FROM public.agendamentos a
                                LEFT JOIN public.clinicas c ON c.id = a.""ClinicId""
                                WHERE c.id IS NULL
                            ) THEN
                                ALTER TABLE public.agendamentos VALIDATE CONSTRAINT ""FK_agendamentos_clinicas_ClinicId"";
                            ELSE
                                RAISE NOTICE 'Órfãos legados em agendamentos.ClinicId; FK criada como NOT VALID sem apagar dados.';
                            END IF;
                        END IF;

                        IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'FK_agendamentos_usuarios_StudentId' AND conrelid = 'public.agendamentos'::regclass) THEN
                            ALTER TABLE public.agendamentos
                                ADD CONSTRAINT ""FK_agendamentos_usuarios_StudentId""
                                FOREIGN KEY (""StudentId"") REFERENCES public.usuarios (id) ON DELETE RESTRICT NOT VALID;
                            IF NOT EXISTS (
                                SELECT 1 FROM public.agendamentos a
                                LEFT JOIN public.usuarios u ON u.id = a.""StudentId""
                                WHERE a.""StudentId"" IS NOT NULL AND u.id IS NULL
                            ) THEN
                                ALTER TABLE public.agendamentos VALIDATE CONSTRAINT ""FK_agendamentos_usuarios_StudentId"";
                            ELSE
                                RAISE NOTICE 'Órfãos legados em agendamentos.StudentId; FK criada como NOT VALID sem apagar dados.';
                            END IF;
                        END IF;

                        IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'FK_agendamentos_usuarios_ProfessorId' AND conrelid = 'public.agendamentos'::regclass) THEN
                            ALTER TABLE public.agendamentos
                                ADD CONSTRAINT ""FK_agendamentos_usuarios_ProfessorId""
                                FOREIGN KEY (""ProfessorId"") REFERENCES public.usuarios (id) ON DELETE RESTRICT NOT VALID;
                            IF NOT EXISTS (
                                SELECT 1 FROM public.agendamentos a
                                LEFT JOIN public.usuarios u ON u.id = a.""ProfessorId""
                                WHERE a.""ProfessorId"" IS NOT NULL AND u.id IS NULL
                            ) THEN
                                ALTER TABLE public.agendamentos VALIDATE CONSTRAINT ""FK_agendamentos_usuarios_ProfessorId"";
                            ELSE
                                RAISE NOTICE 'Órfãos legados em agendamentos.ProfessorId; FK criada como NOT VALID sem apagar dados.';
                            END IF;
                        END IF;
                    END IF;

                    IF to_regclass('public.receitas') IS NOT NULL
                       AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'FK_receitas_clinicas_ClinicId' AND conrelid = 'public.receitas'::regclass) THEN
                        ALTER TABLE public.receitas
                            ADD CONSTRAINT ""FK_receitas_clinicas_ClinicId""
                            FOREIGN KEY (""ClinicId"") REFERENCES public.clinicas (id) ON DELETE RESTRICT NOT VALID;
                        IF NOT EXISTS (
                            SELECT 1 FROM public.receitas r
                            LEFT JOIN public.clinicas c ON c.id = r.""ClinicId""
                            WHERE c.id IS NULL
                        ) THEN
                            ALTER TABLE public.receitas VALIDATE CONSTRAINT ""FK_receitas_clinicas_ClinicId"";
                        ELSE
                            RAISE NOTICE 'Órfãos legados em receitas.ClinicId; FK criada como NOT VALID sem apagar dados.';
                        END IF;
                    END IF;

                    IF to_regclass('public.atestados') IS NOT NULL
                       AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'FK_atestados_clinicas_ClinicId' AND conrelid = 'public.atestados'::regclass) THEN
                        ALTER TABLE public.atestados
                            ADD CONSTRAINT ""FK_atestados_clinicas_ClinicId""
                            FOREIGN KEY (""ClinicId"") REFERENCES public.clinicas (id) ON DELETE RESTRICT NOT VALID;
                        IF NOT EXISTS (
                            SELECT 1 FROM public.atestados at
                            LEFT JOIN public.clinicas c ON c.id = at.""ClinicId""
                            WHERE c.id IS NULL
                        ) THEN
                            ALTER TABLE public.atestados VALIDATE CONSTRAINT ""FK_atestados_clinicas_ClinicId"";
                        ELSE
                            RAISE NOTICE 'Órfãos legados em atestados.ClinicId; FK criada como NOT VALID sem apagar dados.';
                        END IF;
                    END IF;
                END $$;

                -- 7. CHECK constraints de invariantes estruturais (NOT VALID + validação condicional)
                DO $$
                BEGIN
                    IF to_regclass('public.agendamentos') IS NOT NULL
                       AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_agendamentos_time_range' AND conrelid = 'public.agendamentos'::regclass) THEN
                        ALTER TABLE public.agendamentos
                            ADD CONSTRAINT chk_agendamentos_time_range CHECK (""EndTime"" > ""StartTime"") NOT VALID;
                        IF NOT EXISTS (SELECT 1 FROM public.agendamentos WHERE ""EndTime"" <= ""StartTime"") THEN
                            ALTER TABLE public.agendamentos VALIDATE CONSTRAINT chk_agendamentos_time_range;
                        END IF;
                    END IF;

                    IF to_regclass('public.clinicas') IS NOT NULL THEN
                        IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_clinicas_capacidade' AND conrelid = 'public.clinicas'::regclass) THEN
                            ALTER TABLE public.clinicas
                                ADD CONSTRAINT chk_clinicas_capacidade CHECK (capacidade >= 1) NOT VALID;
                            IF NOT EXISTS (SELECT 1 FROM public.clinicas WHERE capacidade < 1) THEN
                                ALTER TABLE public.clinicas VALIDATE CONSTRAINT chk_clinicas_capacidade;
                            END IF;
                        END IF;

                        IF NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_clinicas_duracao_slot' AND conrelid = 'public.clinicas'::regclass) THEN
                            ALTER TABLE public.clinicas
                                ADD CONSTRAINT chk_clinicas_duracao_slot CHECK (duracao_slot_minutos > 0) NOT VALID;
                            IF NOT EXISTS (SELECT 1 FROM public.clinicas WHERE duracao_slot_minutos <= 0) THEN
                                ALTER TABLE public.clinicas VALIDATE CONSTRAINT chk_clinicas_duracao_slot;
                            END IF;
                        END IF;
                    END IF;

                    IF to_regclass('public.""TreatmentItems""') IS NOT NULL
                       AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_treatment_items_value_non_negative' AND conrelid = 'public.""TreatmentItems""'::regclass) THEN
                        ALTER TABLE public.""TreatmentItems""
                            ADD CONSTRAINT chk_treatment_items_value_non_negative CHECK (""Value"" >= 0) NOT VALID;
                        IF NOT EXISTS (SELECT 1 FROM public.""TreatmentItems"" WHERE ""Value"" < 0) THEN
                            ALTER TABLE public.""TreatmentItems"" VALIDATE CONSTRAINT chk_treatment_items_value_non_negative;
                        END IF;
                    END IF;

                    IF to_regclass('public.semestres_letivos') IS NOT NULL
                       AND NOT EXISTS (SELECT 1 FROM pg_constraint WHERE conname = 'chk_semestres_letivos_date_range' AND conrelid = 'public.semestres_letivos'::regclass) THEN
                        ALTER TABLE public.semestres_letivos
                            ADD CONSTRAINT chk_semestres_letivos_date_range CHECK (data_fim > data_inicio) NOT VALID;
                        IF NOT EXISTS (SELECT 1 FROM public.semestres_letivos WHERE data_fim <= data_inicio) THEN
                            ALTER TABLE public.semestres_letivos VALIDATE CONSTRAINT chk_semestres_letivos_date_range;
                        END IF;
                    END IF;
                END $$;

                -- 8. Restrições de exclusão (EXCLUDE USING GIST) no PostgreSQL para agendamentos simultâneos
                --    Status bloqueantes: 1 (Scheduled), 2 (Confirmed), 3 (Arrived), 4 (InProgress), 5 (Completed).
                --    Status não-bloqueantes: 6 (Cancelled), 7 (NoShow), 8 (Missed).
                --    Regras preservadas integralmente:
                --      a) Mesmo paciente nunca pode ter dois agendamentos bloqueantes sobrepostos.
                --      b) Mesmo aluno (quando informado) nunca pode ter dois agendamentos bloqueantes sobrepostos.
                --      c) Mesmo professor (quando informado) pode supervisionar múltiplos atendimentos na MESMA clínica,
                --         mas nunca em CLÍNICAS DIFERENTES em horários sobrepostos.
                DO $$
                DECLARE
                    v_start_type text;
                BEGIN
                    IF to_regclass('public.agendamentos') IS NULL THEN
                        RETURN;
                    END IF;
                    IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'btree_gist') THEN
                        RAISE NOTICE 'Extensão btree_gist indisponível; constraints EXCLUDE USING GIST adiadas.';
                        RETURN;
                    END IF;

                    SELECT data_type INTO v_start_type
                      FROM information_schema.columns
                     WHERE table_schema = 'public' AND table_name = 'agendamentos' AND column_name = 'StartTime';

                    -- 8a) Exclusão de sobreposição por Paciente
                    IF NOT EXISTS (
                        SELECT 1 FROM pg_constraint
                         WHERE conname = 'uq_agendamentos_patient_active_overlap'
                           AND conrelid = 'public.agendamentos'::regclass
                    ) THEN
                        IF NOT EXISTS (
                            SELECT 1
                              FROM public.agendamentos a1
                              JOIN public.agendamentos a2
                                ON a1.""PatientId"" = a2.""PatientId""
                               AND a1.""Id"" < a2.""Id""
                               AND a1.""Status"" IN (1, 2, 3, 4, 5)
                               AND a2.""Status"" IN (1, 2, 3, 4, 5)
                               AND a1.""EndTime"" > a1.""StartTime""
                               AND a2.""EndTime"" > a2.""StartTime""
                               AND a1.""StartTime"" < a2.""EndTime""
                               AND a2.""StartTime"" < a1.""EndTime""
                        ) THEN
                            IF v_start_type = 'timestamp with time zone' THEN
                                ALTER TABLE public.agendamentos
                                    ADD CONSTRAINT uq_agendamentos_patient_active_overlap
                                    EXCLUDE USING gist (
                                        ""PatientId"" WITH =,
                                        tstzrange(""StartTime"", ""EndTime"", '[)') WITH &&
                                    )
                                    WHERE (""Status"" IN (1, 2, 3, 4, 5) AND ""EndTime"" > ""StartTime"");
                            ELSIF v_start_type = 'timestamp without time zone' THEN
                                ALTER TABLE public.agendamentos
                                    ADD CONSTRAINT uq_agendamentos_patient_active_overlap
                                    EXCLUDE USING gist (
                                        ""PatientId"" WITH =,
                                        tsrange(""StartTime"", ""EndTime"", '[)') WITH &&
                                    )
                                    WHERE (""Status"" IN (1, 2, 3, 4, 5) AND ""EndTime"" > ""StartTime"");
                            END IF;
                        ELSE
                            RAISE NOTICE 'Conflitos legados por paciente encontrados em agendamentos; constraint uq_agendamentos_patient_active_overlap adiada sem remover dados.';
                        END IF;
                    END IF;

                    -- 8b) Exclusão de sobreposição por Aluno/Dupla (StudentId)
                    IF NOT EXISTS (
                        SELECT 1 FROM pg_constraint
                         WHERE conname = 'uq_agendamentos_student_active_overlap'
                           AND conrelid = 'public.agendamentos'::regclass
                    ) THEN
                        IF NOT EXISTS (
                            SELECT 1
                              FROM public.agendamentos a1
                              JOIN public.agendamentos a2
                                ON a1.""StudentId"" = a2.""StudentId""
                               AND a1.""StudentId"" IS NOT NULL
                               AND a1.""Id"" < a2.""Id""
                               AND a1.""Status"" IN (1, 2, 3, 4, 5)
                               AND a2.""Status"" IN (1, 2, 3, 4, 5)
                               AND a1.""EndTime"" > a1.""StartTime""
                               AND a2.""EndTime"" > a2.""StartTime""
                               AND a1.""StartTime"" < a2.""EndTime""
                               AND a2.""StartTime"" < a1.""EndTime""
                        ) THEN
                            IF v_start_type = 'timestamp with time zone' THEN
                                ALTER TABLE public.agendamentos
                                    ADD CONSTRAINT uq_agendamentos_student_active_overlap
                                    EXCLUDE USING gist (
                                        ""StudentId"" WITH =,
                                        tstzrange(""StartTime"", ""EndTime"", '[)') WITH &&
                                    )
                                    WHERE (""StudentId"" IS NOT NULL AND ""Status"" IN (1, 2, 3, 4, 5) AND ""EndTime"" > ""StartTime"");
                            ELSIF v_start_type = 'timestamp without time zone' THEN
                                ALTER TABLE public.agendamentos
                                    ADD CONSTRAINT uq_agendamentos_student_active_overlap
                                    EXCLUDE USING gist (
                                        ""StudentId"" WITH =,
                                        tsrange(""StartTime"", ""EndTime"", '[)') WITH &&
                                    )
                                    WHERE (""StudentId"" IS NOT NULL AND ""Status"" IN (1, 2, 3, 4, 5) AND ""EndTime"" > ""StartTime"");
                            END IF;
                        ELSE
                            RAISE NOTICE 'Conflitos legados por aluno encontrados em agendamentos; constraint uq_agendamentos_student_active_overlap adiada sem remover dados.';
                        END IF;
                    END IF;

                    -- 8c) Exclusão de sobreposição por Professor em clínicas diferentes (mesma clínica continua permitida)
                    IF NOT EXISTS (
                        SELECT 1 FROM pg_constraint
                         WHERE conname = 'uq_agendamentos_professor_cross_clinic_overlap'
                           AND conrelid = 'public.agendamentos'::regclass
                    ) THEN
                        IF NOT EXISTS (
                            SELECT 1
                              FROM public.agendamentos a1
                              JOIN public.agendamentos a2
                                ON a1.""ProfessorId"" = a2.""ProfessorId""
                               AND a1.""ProfessorId"" IS NOT NULL
                               AND a1.""ClinicId"" <> a2.""ClinicId""
                               AND a1.""Id"" < a2.""Id""
                               AND a1.""Status"" IN (1, 2, 3, 4, 5)
                               AND a2.""Status"" IN (1, 2, 3, 4, 5)
                               AND a1.""EndTime"" > a1.""StartTime""
                               AND a2.""EndTime"" > a2.""StartTime""
                               AND a1.""StartTime"" < a2.""EndTime""
                               AND a2.""StartTime"" < a1.""EndTime""
                        ) THEN
                            IF v_start_type = 'timestamp with time zone' THEN
                                ALTER TABLE public.agendamentos
                                    ADD CONSTRAINT uq_agendamentos_professor_cross_clinic_overlap
                                    EXCLUDE USING gist (
                                        ""ProfessorId"" WITH =,
                                        ""ClinicId"" WITH <>,
                                        tstzrange(""StartTime"", ""EndTime"", '[)') WITH &&
                                    )
                                    WHERE (""ProfessorId"" IS NOT NULL AND ""Status"" IN (1, 2, 3, 4, 5) AND ""EndTime"" > ""StartTime"");
                            ELSIF v_start_type = 'timestamp without time zone' THEN
                                ALTER TABLE public.agendamentos
                                    ADD CONSTRAINT uq_agendamentos_professor_cross_clinic_overlap
                                    EXCLUDE USING gist (
                                        ""ProfessorId"" WITH =,
                                        ""ClinicId"" WITH <>,
                                        tsrange(""StartTime"", ""EndTime"", '[)') WITH &&
                                    )
                                    WHERE (""ProfessorId"" IS NOT NULL AND ""Status"" IN (1, 2, 3, 4, 5) AND ""EndTime"" > ""StartTime"");
                            END IF;
                        ELSE
                            RAISE NOTICE 'Conflitos legados por professor em clínicas distintas encontrados em agendamentos; constraint uq_agendamentos_professor_cross_clinic_overlap adiada sem remover dados.';
                        END IF;
                    END IF;
                END $$;
            ");
        }

        /// <inheritdoc />
        protected override void Down(MigrationBuilder migrationBuilder)
        {
            migrationBuilder.Sql(@"
                -- Remove constraints de exclusão e CHECK
                ALTER TABLE IF EXISTS public.agendamentos
                    DROP CONSTRAINT IF EXISTS uq_agendamentos_professor_cross_clinic_overlap,
                    DROP CONSTRAINT IF EXISTS uq_agendamentos_student_active_overlap,
                    DROP CONSTRAINT IF EXISTS uq_agendamentos_patient_active_overlap,
                    DROP CONSTRAINT IF EXISTS chk_agendamentos_time_range;

                ALTER TABLE IF EXISTS public.clinicas
                    DROP CONSTRAINT IF EXISTS chk_clinicas_capacidade,
                    DROP CONSTRAINT IF EXISTS chk_clinicas_duracao_slot;

                ALTER TABLE IF EXISTS public.""TreatmentItems""
                    DROP CONSTRAINT IF EXISTS chk_treatment_items_value_non_negative;

                ALTER TABLE IF EXISTS public.semestres_letivos
                    DROP CONSTRAINT IF EXISTS chk_semestres_letivos_date_range;

                -- Remove FKs adicionadas
                ALTER TABLE IF EXISTS public.agendamentos
                    DROP CONSTRAINT IF EXISTS ""FK_agendamentos_clinicas_ClinicId"",
                    DROP CONSTRAINT IF EXISTS ""FK_agendamentos_usuarios_ProfessorId"",
                    DROP CONSTRAINT IF EXISTS ""FK_agendamentos_usuarios_StudentId"";

                ALTER TABLE IF EXISTS public.atestados
                    DROP CONSTRAINT IF EXISTS ""FK_atestados_clinicas_ClinicId"";

                ALTER TABLE IF EXISTS public.receitas
                    DROP CONSTRAINT IF EXISTS ""FK_receitas_clinicas_ClinicId"";

                -- Restaura FKs anteriores de Attachments e MedicalRecords
                DO $$
                BEGIN
                    IF to_regclass('public.""Attachments""') IS NOT NULL THEN
                        ALTER TABLE public.""Attachments"" DROP CONSTRAINT IF EXISTS ""FK_Attachments_pacientes_PatientId"";
                        ALTER TABLE public.""Attachments""
                            ADD CONSTRAINT ""FK_Attachments_pacientes_PatientId""
                            FOREIGN KEY (""PatientId"") REFERENCES public.pacientes (id) ON DELETE CASCADE;
                    END IF;

                    IF to_regclass('public.""MedicalRecords""') IS NOT NULL THEN
                        ALTER TABLE public.""MedicalRecords"" DROP CONSTRAINT IF EXISTS ""FK_MedicalRecords_pacientes_PatientId"";
                        ALTER TABLE public.""MedicalRecords""
                            ADD CONSTRAINT ""FK_MedicalRecords_pacientes_PatientId""
                            FOREIGN KEY (""PatientId"") REFERENCES public.pacientes (id) ON DELETE CASCADE;
                    END IF;
                END $$;

                -- Remove índices adicionados e restaura índice anterior de lista_espera
                DROP INDEX IF EXISTS public.""IX_semestres_letivos_ativo_unico"";
                DROP INDEX IF EXISTS public.""IX_receitas_ClinicId"";
                DROP INDEX IF EXISTS public.""IX_metas_academicas_semestre_clinica_proc_global"";
                DROP INDEX IF EXISTS public.""IX_lista_espera_paciente_clinica_ativo"";
                DROP INDEX IF EXISTS public.""IX_atestados_ClinicId"";
                DROP INDEX IF EXISTS public.""IX_agendamentos_ProfessorId_StartTime"";
                DROP INDEX IF EXISTS public.ix_clinicas_nome_lower_unique;

                CREATE INDEX IF NOT EXISTS ""IX_lista_espera_paciente_id"" ON public.lista_espera (paciente_id);

                -- Restaura tipo text das colunas StudentName/ProfessorName
                ALTER TABLE IF EXISTS public.agendamentos
                    ALTER COLUMN ""StudentName"" TYPE text,
                    ALTER COLUMN ""ProfessorName"" TYPE text;
            ");
        }
    }
}
