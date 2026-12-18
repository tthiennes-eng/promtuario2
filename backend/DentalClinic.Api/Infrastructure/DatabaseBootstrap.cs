using System.Data;
using System.Text;
using DentalClinic.Core.Application.Interfaces;
using DentalClinic.Core.Domain.Entities;
using DentalClinic.Core.Domain.Repositories;
using DentalClinic.Infrastructure.Persistence;
using Microsoft.EntityFrameworkCore;

namespace DentalClinic.Api.Infrastructure;

/// <summary>
/// Responsável pela inicialização idempotente do schema, migração de dados legados
/// e seed seguro do usuário administrador inicial.
/// </summary>
public static class DatabaseBootstrap
{
    public static async Task InitializeAsync(WebApplication app)
    {
        using var scope = app.Services.CreateScope();
        var services = scope.ServiceProvider;
        var context = services.GetRequiredService<ApplicationDbContext>();
        var hasher = services.GetRequiredService<IPasswordHasher>();
        var config = services.GetRequiredService<IConfiguration>();
        var env = services.GetRequiredService<IWebHostEnvironment>();
        var logger = services.GetRequiredService<ILoggerFactory>().CreateLogger("DatabaseBootstrap");

    try {
        // Se o banco estiver completamente vazio, cria diretamente o schema atual do modelo EF Core
        // (evita rodar migrations legadas incompatíveis em bancos novos).
        try
        {
            context.Database.EnsureCreated();
        }
        catch (Exception ensureEx)
        {
            logger.LogWarning(ensureEx, "Aviso ao executar EnsureCreated(); prosseguindo com DDL idempotente.");
        }

        try
        {
            context.Database.ExecuteSqlRaw(@"
                CREATE TABLE IF NOT EXISTS ""__EFMigrationsHistory"" (
                    ""MigrationId"" character varying(150) NOT NULL PRIMARY KEY,
                    ""ProductVersion"" character varying(32) NOT NULL
                );

                ALTER TABLE IF EXISTS pacientes
                    ADD COLUMN IF NOT EXISTS ultima_modificacao timestamp with time zone,
                    ADD COLUMN IF NOT EXISTS nome_social character varying(255),
                    ADD COLUMN IF NOT EXISTS numero_sus character varying(15),
                    ADD COLUMN IF NOT EXISTS endereco_rua character varying(255),
                    ADD COLUMN IF NOT EXISTS endereco_numero character varying(20),
                    ADD COLUMN IF NOT EXISTS endereco_complemento text,
                    ADD COLUMN IF NOT EXISTS endereco_bairro character varying(100),
                    ADD COLUMN IF NOT EXISTS endereco_cidade character varying(100),
                    ADD COLUMN IF NOT EXISTS endereco_estado character varying(2),
                    ADD COLUMN IF NOT EXISTS endereco_cep character varying(10),
                    ADD COLUMN IF NOT EXISTS ativo boolean NOT NULL DEFAULT true;
                ALTER TABLE IF EXISTS pacientes
                    ALTER COLUMN ultima_modificacao SET DEFAULT now();
                DO $$
                BEGIN
                    IF to_regclass('public.pacientes') IS NOT NULL THEN
                        UPDATE pacientes SET ultima_modificacao = COALESCE(ultima_modificacao, now())
                            WHERE ultima_modificacao IS NULL;
                    END IF;
                END $$;

                -- CORREÇÃO: remove restrições NOT NULL legadas de colunas que hoje
                -- são opcionais na entidade Patient (email/telefone). Sem isso, o
                -- INSERT de um paciente vindo do app sem e-mail falhava no banco,
                -- o paciente ficava só no SQLite local e o agendamento retornava
                -- paciente selecionado inexistente no servidor
                ALTER TABLE IF EXISTS pacientes
                    ALTER COLUMN email DROP NOT NULL,
                    ALTER COLUMN telefone DROP NOT NULL,
                    ALTER COLUMN sexo DROP NOT NULL,
                    ALTER COLUMN nome_social DROP NOT NULL,
                    ALTER COLUMN numero_sus DROP NOT NULL,
                    ALTER COLUMN endereco_rua DROP NOT NULL,
                    ALTER COLUMN endereco_numero DROP NOT NULL,
                    ALTER COLUMN endereco_complemento DROP NOT NULL,
                    ALTER COLUMN endereco_bairro DROP NOT NULL,
                    ALTER COLUMN endereco_cidade DROP NOT NULL,
                    ALTER COLUMN endereco_estado DROP NOT NULL,
                    ALTER COLUMN endereco_cep DROP NOT NULL;

                INSERT INTO ""__EFMigrationsHistory"" (""MigrationId"", ""ProductVersion"")
                SELECT migration_id, '9.0.0'
                FROM (VALUES
                    ('20260720024143_FixForeignKeysAndTypes'),
                    ('20260720025121_InitialCreate'),
                    ('20260720065402_FixRelations_v2')
                ) AS applied(migration_id)
                WHERE to_regclass('public.clinicas') IS NOT NULL
                  AND to_regclass('public.pacientes') IS NOT NULL
                  AND to_regclass('public.agendamentos') IS NOT NULL
                ON CONFLICT (""MigrationId"") DO NOTHING;

                INSERT INTO ""__EFMigrationsHistory"" (""MigrationId"", ""ProductVersion"")
                SELECT '20261121060519_AddPatientSocialNameAndSusNumber', '9.0.0'
                WHERE to_regclass('public.pacientes') IS NOT NULL
                  AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'pacientes' AND column_name = 'nome_social')
                  AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'pacientes' AND column_name = 'numero_sus')
                ON CONFLICT (""MigrationId"") DO NOTHING;

                INSERT INTO ""__EFMigrationsHistory"" (""MigrationId"", ""ProductVersion"")
                SELECT '20261121082236_AddAppointmentResponsiblesAndTimes', '9.0.0'
                WHERE to_regclass('public.agendamentos') IS NOT NULL
                  AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'agendamentos' AND column_name = 'StudentId')
                  AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'agendamentos' AND column_name = 'ProfessorId')
                  AND EXISTS (SELECT 1 FROM information_schema.columns WHERE table_name = 'agendamentos' AND column_name = 'ArrivalTime')
                ON CONFLICT (""MigrationId"") DO NOTHING;
            ");
        }
        catch (Exception pacientesDdlEx)
        {
            logger.LogWarning(pacientesDdlEx, "Aviso ao ajustar schema legado de pacientes/migrations; prosseguindo.");
        }

        try
        {
            context.Database.Migrate();
        }
        catch (Exception migrateEx)
        {
            logger.LogWarning(migrateEx, "Aviso ao executar EF Core Migrate(); prosseguindo com DDL idempotente.");
        }

        // Executa DDL bruto via ADO.NET (DbCommand) para evitar que ExecuteSqlRaw tente aplicar
        // string.Format sobre chaves literais como '{}'::jsonb (que causava System.FormatException
        // e impedia a criação de prontuario_fichas e TreatmentPlans em bancos legados).
        void ExecRawDdl(string sql, string step)
        {
            try
            {
                var conn = context.Database.GetDbConnection();
                var shouldClose = conn.State != ConnectionState.Open;
                if (shouldClose) conn.Open();
                try
                {
                    using var cmd = conn.CreateCommand();
                    cmd.CommandText = sql;
                    cmd.CommandTimeout = 30;
                    cmd.ExecuteNonQuery();
                }
                finally
                {
                    if (shouldClose && conn.State == ConnectionState.Open) conn.Close();
                }
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "Aviso ao garantir tabela/schema auxiliar ({Step}); prosseguindo.", step);
            }
        }

        // Garante que todas as tabelas e colunas do Prontuário, Notificações, Procedimentos e Auditoria existam mesmo em bancos legados
        ExecRawDdl(@"
            ALTER TABLE IF EXISTS public.pacientes
                ADD COLUMN IF NOT EXISTS codigo_prontuario character varying(20) NULL,
                ADD COLUMN IF NOT EXISTS ordem_cadastro integer NOT NULL DEFAULT 0;
            CREATE UNIQUE INDEX IF NOT EXISTS ix_pacientes_codigo_prontuario
                ON public.pacientes (codigo_prontuario)
                WHERE codigo_prontuario IS NOT NULL AND codigo_prontuario <> '';
        ", "pacientes_prontuario_code_order");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.prontuario_fichas (
                id uuid PRIMARY KEY,
                paciente_id uuid NOT NULL,
                tipo character varying(64) NOT NULL,
                dados_json jsonb NOT NULL DEFAULT '{}'::jsonb,
                versao integer NOT NULL DEFAULT 1,
                criado_por uuid NOT NULL,
                dupla_responsavel character varying(255) NULL,
                criado_em timestamp with time zone NOT NULL DEFAULT now(),
                atualizado_em timestamp with time zone NULL
            );
            ALTER TABLE IF EXISTS public.prontuario_fichas
                ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;
            CREATE INDEX IF NOT EXISTS ix_prontuario_fichas_paciente_tipo
                ON public.prontuario_fichas (paciente_id, tipo, versao DESC);
        ", "prontuario_fichas");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.odontogramas (
                id uuid PRIMARY KEY,
                paciente_id uuid NOT NULL,
                dados_dentes_json jsonb NOT NULL DEFAULT '[]'::jsonb,
                atualizado_por uuid NOT NULL,
                dupla_responsavel character varying(255) NULL,
                criado_em timestamp with time zone NOT NULL DEFAULT now(),
                atualizado_em timestamp with time zone NULL
            );
        ", "odontogramas");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.anamneses (
                id uuid PRIMARY KEY,
                paciente_id uuid NOT NULL,
                criado_por_id uuid NOT NULL,
                respostas_json jsonb NOT NULL DEFAULT '{}'::jsonb,
                criado_em timestamp with time zone NOT NULL DEFAULT now(),
                atualizado_em timestamp with time zone NULL
            );
        ", "anamneses");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.receitas (
                ""Id"" uuid PRIMARY KEY,
                ""PatientId"" uuid NOT NULL,
                ""DoctorId"" uuid NOT NULL,
                ""Observations"" character varying(1000) NULL,
                ""Items"" jsonb NOT NULL DEFAULT '[]'::jsonb,
                ""ClinicId"" uuid NOT NULL,
                dupla_responsavel character varying(255) NULL,
                ""CreatedAt"" timestamp with time zone NOT NULL DEFAULT now(),
                ""UpdatedAt"" timestamp with time zone NULL
            );
        ", "receitas");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.atestados (
                ""Id"" uuid PRIMARY KEY,
                ""PatientId"" uuid NOT NULL,
                ""DoctorId"" uuid NOT NULL,
                ""Content"" text NOT NULL,
                ""DaysOfRest"" integer NOT NULL DEFAULT 1,
                ""CID"" character varying(10) NOT NULL DEFAULT '',
                ""ClinicId"" uuid NOT NULL,
                dupla_responsavel character varying(255) NULL,
                ""CreatedAt"" timestamp with time zone NOT NULL DEFAULT now(),
                ""UpdatedAt"" timestamp with time zone NULL
            );
        ", "atestados");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.""TreatmentPlans"" (
                ""Id"" uuid PRIMARY KEY,
                ""PatientId"" uuid NOT NULL,
                ""Description"" text NOT NULL DEFAULT '',
                ""CreatedByUserId"" uuid NOT NULL,
                ""Status"" integer NOT NULL DEFAULT 1,
                ""ResponsiblePair"" character varying(255) NULL,
                ""CreatedAt"" timestamp with time zone NOT NULL DEFAULT now(),
                ""UpdatedAt"" timestamp with time zone NULL
            );
            ALTER TABLE IF EXISTS public.""TreatmentPlans""
                ADD COLUMN IF NOT EXISTS ""ResponsiblePair"" character varying(255) NULL;
            DO $$
            BEGIN
                IF EXISTS (
                    SELECT 1 FROM information_schema.columns
                    WHERE table_schema = 'public' AND table_name = 'TreatmentPlans' AND column_name = 'CreatedById'
                ) THEN
                    UPDATE public.""TreatmentPlans""
                       SET ""CreatedByUserId"" = ""CreatedById""
                     WHERE ""CreatedById"" IS NOT NULL
                       AND (""CreatedByUserId"" IS NULL OR ""CreatedByUserId"" = '00000000-0000-0000-0000-000000000000');
                    ALTER TABLE public.""TreatmentPlans"" ALTER COLUMN ""CreatedById"" DROP NOT NULL;
                END IF;
            END $$;
        ", "TreatmentPlans");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.""TreatmentItems"" (
                ""Id"" uuid PRIMARY KEY,
                ""TreatmentPlanId"" uuid NOT NULL,
                ""ProcedureId"" uuid NOT NULL,
                ""ProcedureName"" text NOT NULL DEFAULT '',
                ""Value"" numeric NOT NULL DEFAULT 0,
                ""ToothNumber"" integer NULL,
                ""Observation"" text NULL,
                ""Status"" integer NOT NULL DEFAULT 1,
                ""CreatedAt"" timestamp with time zone NOT NULL DEFAULT now(),
                ""UpdatedAt"" timestamp with time zone NULL
            );
            ALTER TABLE IF EXISTS public.""TreatmentItems""
                ADD COLUMN IF NOT EXISTS ""Observation"" text NULL;
        ", "TreatmentItems");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.patient_change_logs (
                id uuid PRIMARY KEY,
                patient_id uuid NOT NULL,
                user_id uuid NOT NULL,
                user_name character varying(255) NOT NULL DEFAULT '',
                timestamp timestamp with time zone NOT NULL DEFAULT CURRENT_TIMESTAMP,
                changes_json jsonb NOT NULL DEFAULT '{}'::jsonb,
                dupla_responsavel character varying(255) NULL
            );
            CREATE INDEX IF NOT EXISTS ix_patient_change_logs_patient_id
                ON public.patient_change_logs (patient_id, timestamp DESC);
        ", "patient_change_logs");

        // Garante que tabelas legadas já existentes antes da criação deste bootstrap também recebam dupla_responsavel
        ExecRawDdl(@"
            ALTER TABLE IF EXISTS public.odontogramas ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;
            ALTER TABLE IF EXISTS public.evolucoes ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;
            ALTER TABLE IF EXISTS public.anexos ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;
            ALTER TABLE IF EXISTS public.receitas ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;
            ALTER TABLE IF EXISTS public.atestados ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;
            ALTER TABLE IF EXISTS public.patient_change_logs ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;
            ALTER TABLE IF EXISTS public.""TreatmentPlans"" ADD COLUMN IF NOT EXISTS ""ResponsiblePair"" character varying(255) NULL;
        ", "dupla_responsavel_columns");

        // Garante sequência atômica no PostgreSQL para ordem_cadastro de pacientes (evita colisão multi-computador)
        ExecRawDdl(@"
            CREATE SEQUENCE IF NOT EXISTS public.pacientes_ordem_cadastro_seq START WITH 1 INCREMENT BY 1;
            DO $$
            DECLARE
                max_ord bigint;
            BEGIN
                IF to_regclass('public.pacientes') IS NOT NULL THEN
                    SELECT COALESCE(MAX(ordem_cadastro), 0) INTO max_ord FROM public.pacientes;
                    IF max_ord > 0 THEN
                        PERFORM setval('public.pacientes_ordem_cadastro_seq', max_ord, true);
                    ELSE
                        PERFORM setval('public.pacientes_ordem_cadastro_seq', 1, false);
                    END IF;
                END IF;
            END $$;
        ", "pacientes_ordem_cadastro_seq");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.notificacoes (
                id uuid PRIMARY KEY,
                usuario_id uuid NOT NULL,
                titulo character varying(200) NOT NULL,
                mensagem character varying(2000) NOT NULL,
                lida boolean NOT NULL DEFAULT false,
                tipo integer NOT NULL DEFAULT 4,
                entidade_relacionada_id character varying(100) NULL,
                criado_em timestamp with time zone NOT NULL DEFAULT now(),
                atualizado_em timestamp with time zone NULL
            );
            CREATE INDEX IF NOT EXISTS ix_notificacoes_usuario_lida
                ON public.notificacoes (usuario_id, lida);
        ", "notificacoes");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.procedimentos (
                id uuid PRIMARY KEY,
                nome character varying(200) NOT NULL,
                codigo character varying(50) NOT NULL DEFAULT '',
                valor_base numeric(12,2) NOT NULL DEFAULT 0,
                especialidade integer NULL,
                tempo_estimado_minutos integer NOT NULL DEFAULT 60,
                criado_em timestamp with time zone NOT NULL DEFAULT now(),
                atualizado_em timestamp with time zone NULL
            );
            CREATE INDEX IF NOT EXISTS ix_procedimentos_codigo
                ON public.procedimentos (codigo);
        ", "procedimentos");

        // Bloco isolado: executa CADA comando DDL/UPDATE de public.clinicas em transação independente
        // para garantir que nenhum erro em uma coluna faça rollback da criação das demais (ex: horario_fechamento).
        void ExecClinicSql(string sql, string step)
        {
            try
            {
                context.Database.ExecuteSqlRaw(sql);
            }
            catch (Exception ex)
            {
                logger.LogWarning(ex, "Aviso no ajuste de public.clinicas ({Step}); prosseguindo.", step);
            }
        }

        ExecClinicSql(@"
            CREATE TABLE IF NOT EXISTS public.clinicas (
                id uuid PRIMARY KEY,
                nome character varying(255) NOT NULL,
                descricao text NOT NULL DEFAULT '',
                especialidade integer NOT NULL DEFAULT 0,
                localizacao character varying(255) NOT NULL DEFAULT '',
                capacidade integer NOT NULL DEFAULT 1,
                horario_abertura character varying(10) NOT NULL DEFAULT '08:00',
                horario_fechamento character varying(10) NOT NULL DEFAULT '18:00',
                duracao_slot_minutos integer NOT NULL DEFAULT 60,
                ativo boolean NOT NULL DEFAULT true,
                criado_em timestamp with time zone NOT NULL DEFAULT now(),
                atualizado_em timestamp with time zone NULL
            );", "create_table");

        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ALTER COLUMN nome TYPE character varying(255);", "widen_nome");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS descricao text NOT NULL DEFAULT '';", "add_descricao");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS especialidade integer NOT NULL DEFAULT 0;", "add_especialidade");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS localizacao character varying(255) NOT NULL DEFAULT '';", "add_localizacao");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS capacidade integer NOT NULL DEFAULT 1;", "add_capacidade");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS horario_abertura character varying(10) NOT NULL DEFAULT '08:00';", "add_horario_abertura");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS horario_fechamento character varying(10) NOT NULL DEFAULT '18:00';", "add_horario_fechamento");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS duracao_slot_minutos integer NOT NULL DEFAULT 60;", "add_duracao_slot_minutos");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS ativo boolean NOT NULL DEFAULT true;", "add_ativo");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS criado_em timestamp with time zone NOT NULL DEFAULT now();", "add_criado_em");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS atualizado_em timestamp with time zone NULL;", "add_atualizado_em");

        ExecClinicSql(@"
            DO $$
            DECLARE v_esp_type text;
            BEGIN
                SELECT data_type INTO v_esp_type
                  FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'clinicas' AND column_name = 'especialidade';
                IF v_esp_type IS NOT NULL AND v_esp_type <> 'integer' THEN
                    ALTER TABLE public.clinicas ALTER COLUMN especialidade DROP DEFAULT;
                    ALTER TABLE public.clinicas ALTER COLUMN especialidade TYPE integer
                        USING (CASE WHEN trim(COALESCE(especialidade::text, '')) ~ '^[0-9]+$' THEN trim(especialidade::text)::integer ELSE 0 END);
                    ALTER TABLE public.clinicas ALTER COLUMN especialidade SET DEFAULT 0;
                END IF;
            END $$;", "convert_especialidade");

        ExecClinicSql(@"
            DO $$
            DECLARE v_open_type text;
            BEGIN
                SELECT data_type INTO v_open_type
                  FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'clinicas' AND column_name = 'horario_abertura';
                IF v_open_type IS NOT NULL AND v_open_type NOT IN ('character varying', 'text') THEN
                    ALTER TABLE public.clinicas ALTER COLUMN horario_abertura TYPE character varying(10)
                        USING substring(COALESCE(horario_abertura::text, '08:00') from 1 for 5);
                END IF;
            END $$;", "convert_horario_abertura");

        ExecClinicSql(@"
            DO $$
            DECLARE v_close_type text;
            BEGIN
                SELECT data_type INTO v_close_type
                  FROM information_schema.columns
                 WHERE table_schema = 'public' AND table_name = 'clinicas' AND column_name = 'horario_fechamento';
                IF v_close_type IS NOT NULL AND v_close_type NOT IN ('character varying', 'text') THEN
                    ALTER TABLE public.clinicas ALTER COLUMN horario_fechamento TYPE character varying(10)
                        USING substring(COALESCE(horario_fechamento::text, '18:00') from 1 for 5);
                END IF;
            END $$;", "convert_horario_fechamento");

        ExecClinicSql("UPDATE public.clinicas SET nome = 'Clínica' WHERE nome IS NULL OR trim(nome) = '';", "fill_nome");
        ExecClinicSql("UPDATE public.clinicas SET descricao = '' WHERE descricao IS NULL;", "fill_descricao");
        ExecClinicSql("UPDATE public.clinicas SET especialidade = 0 WHERE especialidade IS NULL;", "fill_especialidade");
        ExecClinicSql("UPDATE public.clinicas SET localizacao = '' WHERE localizacao IS NULL;", "fill_localizacao");
        ExecClinicSql("UPDATE public.clinicas SET capacidade = 1 WHERE capacidade IS NULL OR capacidade < 1;", "fill_capacidade");
        ExecClinicSql("UPDATE public.clinicas SET horario_abertura = '08:00' WHERE horario_abertura IS NULL OR trim(horario_abertura) = '';", "fill_horario_abertura");
        ExecClinicSql("UPDATE public.clinicas SET horario_fechamento = '18:00' WHERE horario_fechamento IS NULL OR trim(horario_fechamento) = '';", "fill_horario_fechamento");
        ExecClinicSql("UPDATE public.clinicas SET duracao_slot_minutos = 60 WHERE duracao_slot_minutos IS NULL OR duracao_slot_minutos <= 0;", "fill_duracao_slot_minutos");
        ExecClinicSql("UPDATE public.clinicas SET ativo = true WHERE ativo IS NULL;", "fill_ativo");
        ExecClinicSql("UPDATE public.clinicas SET criado_em = now() WHERE criado_em IS NULL;", "fill_criado_em");

        foreach (var legacyCol in new[] { "endereco_rua", "endereco_numero", "endereco_bairro", "endereco_cidade", "endereco_estado", "endereco_cep", "CoordinatorUserId" })
        {
            ExecClinicSql($@"
                DO $$
                BEGIN
                    IF EXISTS (
                        SELECT 1 FROM information_schema.columns
                         WHERE table_schema = 'public' AND table_name = 'clinicas' AND column_name = '{legacyCol}'
                    ) THEN
                        ALTER TABLE public.clinicas ALTER COLUMN ""{legacyCol}"" DROP NOT NULL;
                    END IF;
                END $$;", $"drop_not_null_{legacyCol}");
        }

        // Bloco isolado: FK de TreatmentItems -> TreatmentPlans
        try
        {
            context.Database.ExecuteSqlRaw(@"
                DO $$
                BEGIN
                    IF to_regclass('public.""TreatmentItems""') IS NOT NULL
                       AND to_regclass('public.""TreatmentPlans""') IS NOT NULL THEN
                        DELETE FROM public.""TreatmentItems"" ti
                         WHERE NOT EXISTS (
                             SELECT 1 FROM public.""TreatmentPlans"" tp WHERE tp.""Id"" = ti.""TreatmentPlanId""
                         );
                        IF NOT EXISTS (
                            SELECT 1 FROM pg_constraint WHERE conname = 'fk_treatment_items_treatment_plans'
                        ) THEN
                            ALTER TABLE public.""TreatmentItems""
                                ADD CONSTRAINT fk_treatment_items_treatment_plans
                                FOREIGN KEY (""TreatmentPlanId"")
                                REFERENCES public.""TreatmentPlans"" (""Id"")
                                ON DELETE CASCADE;
                        END IF;
                    END IF;
                END $$;
            ");
        }
        catch (Exception treatmentFkEx)
        {
            logger.LogWarning(treatmentFkEx, "Aviso ao garantir FK de TreatmentItems.");
        }

        // Bloco isolado: ajustes legados em public.evolucoes
        try
        {
            context.Database.ExecuteSqlRaw(@"
                ALTER TABLE IF EXISTS public.evolucoes
                    ADD COLUMN IF NOT EXISTS assinado_em timestamp with time zone NULL;
                DO $$
                BEGIN
                    IF EXISTS (
                        SELECT 1
                        FROM information_schema.columns
                        WHERE table_schema = 'public'
                          AND table_name = 'evolucoes'
                          AND column_name = 'assinatura_professor_digital'
                    ) THEN
                        UPDATE public.evolucoes
                           SET assinatura_professor_digital = ''
                         WHERE assinatura_professor_digital IS NULL;
                        ALTER TABLE public.evolucoes
                            ALTER COLUMN assinatura_professor_digital SET DEFAULT '';
                    END IF;
                END $$;

                DO $$
                BEGIN
                    IF EXISTS (
                        SELECT 1
                        FROM pg_constraint con
                        JOIN pg_class rel ON rel.oid = con.conrelid
                        JOIN pg_class ref ON ref.oid = con.confrelid
                        WHERE rel.relname = 'evolucoes'
                          AND ref.relname = 'prontuarios'
                          AND con.conname = 'evolucoes_prontuario_id_fkey'
                    ) THEN
                        ALTER TABLE public.evolucoes DROP CONSTRAINT evolucoes_prontuario_id_fkey;
                    END IF;
                END $$;
            ");
        }
        catch (Exception evolucoesDdlEx)
        {
            logger.LogWarning(evolucoesDdlEx, "Aviso ao ajustar schema de public.evolucoes.");
        }

        // Limpeza única de pacientes, agendamentos e dados vinculados (mantém usuários e clínicas).
        try
        {
            context.Database.ExecuteSqlRaw(@"
                CREATE TABLE IF NOT EXISTS public.system_maintenance_log (
                    key text PRIMARY KEY,
                    executed_at timestamp with time zone NOT NULL DEFAULT now()
                );

                DO $$
                DECLARE
                    tbl text;
                BEGIN
                    IF NOT EXISTS (
                        SELECT 1 FROM public.system_maintenance_log
                        WHERE key = 'clear_patients_and_appointments_20261126'
                    ) THEN
                        FOREACH tbl IN ARRAY ARRAY[
                            'public.agendamentos',
                            'public.lista_espera',
                            'public.patient_change_logs',
                            'public.anamneses',
                            'public.anexos',
                            'public.""Attachments""',
                            'public.evolucoes',
                            'public.prontuarios',
                            'public.atestados',
                            'public.""MedicalRecords""',
                            'public.odontogramas',
                            'public.receitas',
                            'public.""TreatmentItems""',
                            'public.pacientes'
                        ] LOOP
                            IF to_regclass(tbl) IS NOT NULL THEN
                                EXECUTE 'TRUNCATE TABLE ' || tbl || ' RESTART IDENTITY CASCADE';
                            END IF;
                        END LOOP;

                        INSERT INTO public.system_maintenance_log (key)
                        VALUES ('clear_patients_and_appointments_20261126');
                    END IF;
                END $$;
            ");
        }
        catch (Exception maintenanceEx)
        {
            logger.LogWarning(maintenanceEx, "Aviso na rotina de manutenção inicial; prosseguindo.");
        }

        try
        {
            var testPatients = await context.Patients
                .Where(p => p.FullName.ToLower().Replace(" ", "").Contains("testecadastro"))
                .Select(p => new { p.Id, p.FullName })
                .ToListAsync();

            if (testPatients.Count > 0)
            {
                var patientRepo = services.GetRequiredService<IPatientRepository>();
                foreach (var testPatient in testPatients)
                {
                    await patientRepo.DeleteAsync(testPatient.Id);
                    Console.WriteLine($">>> Paciente de teste removido na inicialização: {testPatient.FullName} ({testPatient.Id})");
                }
            }
        }
        catch (Exception cleanupEx)
        {
            Console.WriteLine($">>> AVISO ao remover paciente de teste: {cleanupEx.Message}");
        }

        try
        {
            var allPatientsOrdered = await context.Patients
                .OrderBy(p => p.CreatedAt)
                .ThenBy(p => p.Id)
                .ToListAsync();

            var usedCodes = new HashSet<string>(
                allPatientsOrdered
                    .Where(p => DentalClinic.Core.Common.ProntuarioCodeGenerator.IsValid(p.ProntuarioCode))
                    .Select(p => DentalClinic.Core.Common.ProntuarioCodeGenerator.Normalize(p.ProntuarioCode!)),
                StringComparer.OrdinalIgnoreCase);

            var nextOrder = allPatientsOrdered.Count > 0
                ? allPatientsOrdered.Max(p => p.RegistrationOrder)
                : 0;
            var changedAny = false;

            foreach (var p in allPatientsOrdered)
            {
                if (!DentalClinic.Core.Common.ProntuarioCodeGenerator.IsValid(p.ProntuarioCode))
                {
                    var salt = 0;
                    string candidate;
                    do
                    {
                        candidate = DentalClinic.Core.Common.ProntuarioCodeGenerator.GenerateDeterministic(p.Id, salt++);
                    } while (!usedCodes.Add(candidate));
                    p.ProntuarioCode = candidate;
                    changedAny = true;
                }
                else
                {
                    var normalized = DentalClinic.Core.Common.ProntuarioCodeGenerator.Normalize(p.ProntuarioCode!);
                    if (p.ProntuarioCode != normalized)
                    {
                        p.ProntuarioCode = normalized;
                        changedAny = true;
                    }
                }

                if (p.RegistrationOrder <= 0)
                {
                    nextOrder++;
                    p.RegistrationOrder = nextOrder;
                    changedAny = true;
                }
            }

            if (changedAny)
            {
                await context.SaveChangesAsync();
                logger.LogInformation("Códigos de prontuário e ordem de cadastro normalizados para pacientes existentes.");
            }
        }
        catch (Exception backfillEx)
        {
            logger.LogWarning(backfillEx, "Aviso ao preencher códigos de prontuário/ordem de cadastro; prosseguindo.");
        }

        var defaultClinicNames = new[]
        {
            "Clinica I",
            "Clinica II",
            "Clinica III",
            "Clinica IV",
            "Clinica V",
            "Clinica Integrada Infantil",
            "Clinica de Emergência",
            "Clinica Integrada Adulto I",
            "Clinica Integrada Adulto II",
            "Clinica de DTM",
            "Clinica de Odontopediatria"
        };

        static string NormalizeClinicName(string? name)
        {
            if (string.IsNullOrWhiteSpace(name)) return string.Empty;
            var decomposed = name.Trim().Normalize(NormalizationForm.FormD);
            var sb = new StringBuilder(decomposed.Length);
            foreach (var ch in decomposed)
            {
                if (System.Globalization.CharUnicodeInfo.GetUnicodeCategory(ch) != System.Globalization.UnicodeCategory.NonSpacingMark)
                {
                    sb.Append(char.ToLowerInvariant(ch));
                }
            }
            return System.Text.RegularExpressions.Regex.Replace(sb.ToString(), @"\s+", " ");
        }

        try
        {
            var allClinics = await context.Clinics.AsNoTracking().ToListAsync();
            var defaultNameSet = new HashSet<string>(defaultClinicNames, StringComparer.Ordinal);
            var duplicateGroups = allClinics
                .GroupBy(c => NormalizeClinicName(c.Name), StringComparer.Ordinal)
                .Where(g => !string.IsNullOrEmpty(g.Key) && g.Count() > 1)
                .ToList();

            if (duplicateGroups.Count > 0)
            {
                var conn = context.Database.GetDbConnection();
                if (conn.State != System.Data.ConnectionState.Open)
                {
                    await conn.OpenAsync();
                }

                var clinicRefColumns = new List<(string TableName, string ColumnName)>();
                await using (var metaCmd = conn.CreateCommand())
                {
                    metaCmd.CommandText = @"
                        SELECT DISTINCT table_name, column_name
                        FROM information_schema.columns
                        WHERE table_schema = 'public'
                          AND table_name <> 'clinicas'
                          AND data_type = 'uuid'
                          AND lower(column_name) IN ('clinica_id', 'clinicaid', 'clinic_id', 'clinicid');";
                    await using var reader = await metaCmd.ExecuteReaderAsync();
                    while (await reader.ReadAsync())
                    {
                        clinicRefColumns.Add((reader.GetString(0), reader.GetString(1)));
                    }
                }

                foreach (var group in duplicateGroups)
                {
                    var keeper = group
                        .OrderByDescending(c => c.IsActive)
                        .ThenBy(c => defaultNameSet.Contains(c.Name) ? 0 : 1)
                        .ThenBy(c => c.CreatedAt)
                        .First();

                    foreach (var dup in group.Where(c => c.Id != keeper.Id))
                    {
                        foreach (var (tbl, col) in clinicRefColumns)
                        {
                            await using var updCmd = conn.CreateCommand();
                            var pKeeper = updCmd.CreateParameter();
                            pKeeper.ParameterName = "@keeper";
                            pKeeper.Value = keeper.Id;
                            updCmd.Parameters.Add(pKeeper);
                            var pDup = updCmd.CreateParameter();
                            pDup.ParameterName = "@dup";
                            pDup.Value = dup.Id;
                            updCmd.Parameters.Add(pDup);

                            var qTbl = "\"" + tbl.Replace("\"", "\"\"") + "\"";
                            var qCol = "\"" + col.Replace("\"", "\"\"") + "\"";
                            updCmd.CommandText = $"UPDATE \"public\".{qTbl} SET {qCol} = @keeper WHERE {qCol} = @dup;";
                            await updCmd.ExecuteNonQueryAsync();
                        }

                        await using var delCmd = conn.CreateCommand();
                        var pDel = delCmd.CreateParameter();
                        pDel.ParameterName = "@dup";
                        pDel.Value = dup.Id;
                        delCmd.Parameters.Add(pDel);
                        delCmd.CommandText = "DELETE FROM \"public\".\"clinicas\" WHERE \"id\" = @dup;";
                        await delCmd.ExecuteNonQueryAsync();

                        Console.WriteLine($">>> Clínica duplicada removida: {dup.Name} ({dup.Id}) -> mantida {keeper.Name} ({keeper.Id})");
                    }
                }
            }
        }
        catch (Exception dedupEx)
        {
            Console.WriteLine($">>> AVISO ao deduplicar clínicas: {dedupEx.Message}");
        }

        try
        {
            var existingNormalizedClinics = new HashSet<string>(
                (await context.Clinics.AsNoTracking().Select(c => c.Name).ToListAsync())
                    .Select(NormalizeClinicName),
                StringComparer.Ordinal);

            foreach (var clinicName in defaultClinicNames)
            {
                var normalized = NormalizeClinicName(clinicName);
                if (!existingNormalizedClinics.Contains(normalized))
                {
                    context.Clinics.Add(Clinic.CreateBasic(clinicName, "Clínica Escola", 1, 8, 18));
                    existingNormalizedClinics.Add(normalized);
                }
            }
            await context.SaveChangesAsync();
            logger.LogInformation("Clínicas disponíveis no banco: {Count}", existingNormalizedClinics.Count);
        }
        catch (Exception seedClinicsEx)
        {
            logger.LogWarning(seedClinicsEx, "Aviso ao semear clínicas padrão.");
        }

        // Migra agendamentos/registros vinculados a IDs legados (UUIDv5 determinístico do app)
        // ou clínicas-fantasma ("Clínica selecionada") para o ID real da clínica correspondente.
        try
        {
            var legacyDeterministicClinics = new Dictionary<Guid, string>
            {
                [Guid.Parse("d502762e-ea17-58c8-a6f1-c6411b2fc980")] = "Clinica I",
                [Guid.Parse("60a9416e-1abd-57d5-9f47-fa96c248e9b8")] = "Clinica II",
                [Guid.Parse("290d2cd7-1c89-573b-a963-22a7ab246a4d")] = "Clinica III",
                [Guid.Parse("6b26aa0d-aa35-5ce6-af4b-425473ad9cae")] = "Clinica IV",
                [Guid.Parse("d4d1d4be-420e-5e7e-aa97-3e0f3a10dbfd")] = "Clinica V",
                [Guid.Parse("5b634cc2-2e86-5dd6-8087-65083457185a")] = "Clinica Integrada Infantil",
                [Guid.Parse("4c63ead2-3450-5e19-abe9-d4bfd2cbc048")] = "Clinica de Emergência",
                [Guid.Parse("5c2d2861-af19-5b42-960b-e733383c2005")] = "Clinica Integrada Adulto I",
                [Guid.Parse("c51bd540-63b7-55ac-a5b3-3dff10456bc7")] = "Clinica Integrada Adulto II",
                [Guid.Parse("a1c3ab4d-0cc3-57c4-8959-5104e5265ec1")] = "Clinica de DTM",
                [Guid.Parse("c4a77fa1-57e0-5685-b28c-a0ef2193f222")] = "Clinica de Odontopediatria"
            };

            var canonicalClinics = await context.Clinics.AsNoTracking().ToListAsync();
            var conn = context.Database.GetDbConnection();
            if (conn.State != System.Data.ConnectionState.Open)
            {
                await conn.OpenAsync();
            }

            var refCols = new List<(string TableName, string ColumnName)>();
            await using (var metaCmd = conn.CreateCommand())
            {
                metaCmd.CommandText = @"
                    SELECT DISTINCT table_name, column_name
                    FROM information_schema.columns
                    WHERE table_schema = 'public'
                      AND table_name <> 'clinicas'
                      AND data_type = 'uuid'
                      AND lower(column_name) IN ('clinica_id', 'clinicaid', 'clinic_id', 'clinicid');";
                await using var reader = await metaCmd.ExecuteReaderAsync();
                while (await reader.ReadAsync())
                {
                    refCols.Add((reader.GetString(0), reader.GetString(1)));
                }
            }

            foreach (var (legacyId, targetName) in legacyDeterministicClinics)
            {
                var targetKey = NormalizeClinicName(targetName);
                var canonical = canonicalClinics.FirstOrDefault(c =>
                    c.Id != legacyId && NormalizeClinicName(c.Name) == targetKey);
                if (canonical == null) continue;

                var movedRows = 0;
                foreach (var (tbl, col) in refCols)
                {
                    await using var updCmd = conn.CreateCommand();
                    var pCanonical = updCmd.CreateParameter();
                    pCanonical.ParameterName = "@canonical";
                    pCanonical.Value = canonical.Id;
                    updCmd.Parameters.Add(pCanonical);
                    var pLegacy = updCmd.CreateParameter();
                    pLegacy.ParameterName = "@legacy";
                    pLegacy.Value = legacyId;
                    updCmd.Parameters.Add(pLegacy);

                    var qTbl = "\"" + tbl.Replace("\"", "\"\"") + "\"";
                    var qCol = "\"" + col.Replace("\"", "\"\"") + "\"";
                    updCmd.CommandText = $"UPDATE \"public\".{qTbl} SET {qCol} = @canonical WHERE {qCol} = @legacy;";
                    movedRows += await updCmd.ExecuteNonQueryAsync();
                }

                await using var delCmd = conn.CreateCommand();
                var pDel = delCmd.CreateParameter();
                pDel.ParameterName = "@legacy";
                pDel.Value = legacyId;
                delCmd.Parameters.Add(pDel);
                delCmd.CommandText = "DELETE FROM \"public\".\"clinicas\" WHERE \"id\" = @legacy;";
                var deletedClinics = await delCmd.ExecuteNonQueryAsync();

                if (movedRows > 0 || deletedClinics > 0)
                {
                    Console.WriteLine($">>> Migrados {movedRows} registro(s) do ID legado {legacyId} para {canonical.Name} ({canonical.Id}).");
                }
            }
        }
        catch (Exception legacyClinicEx)
        {
            Console.WriteLine($">>> AVISO ao migrar clínicas legadas: {legacyClinicEx.Message}");
        }


        var enableDefaultAdmin = config.GetValue<bool?>("Seed:EnableDefaultAdmin") ?? env.IsDevelopment();
        if (enableDefaultAdmin)
        {
            var adminEmail = config["Seed:AdminEmail"] ?? "admin@odontoclinica.edu.br";
            var adminPassword = Environment.GetEnvironmentVariable("SEED_ADMIN_PASSWORD")
                ?? config["Seed:AdminPassword"]
                ?? (env.IsDevelopment() ? "admin123" : null);
            var resetPassword = config.GetValue<bool>("Seed:ResetAdminPassword");

            if (!string.IsNullOrWhiteSpace(adminPassword))
            {
                var user = await context.Users.FirstOrDefaultAsync(u => u.EmailAddress.Value == adminEmail);
                if (user == null)
                {
                    user = User.Create(
                        name: "Administrador Inicial",
                        email: adminEmail,
                        cpf: "",
                        dateOfBirth: null,
                        phone: null,
                        address: null,
                        role: UserRole.Admin
                    );
                    user.SetPasswordHash(hasher.HashPassword(adminPassword));
                    user.ConfirmEmail();
                    user.Activate();
                    context.Users.Add(user);
                    await context.SaveChangesAsync();
                    logger.LogInformation("Usuário administrador inicial criado: {Email}", adminEmail);
                }
                else if (resetPassword)
                {
                    user.SetPasswordHash(hasher.HashPassword(adminPassword));
                    user.Activate();
                    context.Users.Update(user);
                    await context.SaveChangesAsync();
                    logger.LogInformation("Senha do administrador redefinida via configuração: {Email}", adminEmail);
                }
            }
        }

        var enableDefaultStudent = config.GetValue<bool?>("Seed:EnableDefaultStudent") ?? enableDefaultAdmin;
        if (enableDefaultStudent)
        {
            var studentEmail = config["Seed:StudentEmail"] ?? "aluno@odontoclinica.edu.br";
            var studentPassword = Environment.GetEnvironmentVariable("SEED_STUDENT_PASSWORD")
                ?? config["Seed:StudentPassword"]
                ?? (env.IsDevelopment() ? "aluno123" : null);
            var resetStudentPassword = config.GetValue<bool>("Seed:ResetStudentPassword");

            if (!string.IsNullOrWhiteSpace(studentPassword))
            {
                var student = await context.Users.FirstOrDefaultAsync(u => u.EmailAddress.Value == studentEmail);
                if (student == null)
                {
                    student = User.Create(
                        name: "Aluno Padrão",
                        email: studentEmail,
                        cpf: "",
                        dateOfBirth: null,
                        phone: null,
                        address: null,
                        role: UserRole.Student
                    );
                    student.SetPasswordHash(hasher.HashPassword(studentPassword));
                    student.ConfirmEmail();
                    student.Activate();
                    context.Users.Add(student);
                    await context.SaveChangesAsync();
                    logger.LogInformation("Usuário aluno inicial criado: {Email}", studentEmail);
                }
                else if (resetStudentPassword)
                {
                    student.SetPasswordHash(hasher.HashPassword(studentPassword));
                    student.Activate();
                    context.Users.Update(student);
                    await context.SaveChangesAsync();
                    logger.LogInformation("Senha do aluno padrão redefinida via configuração: {Email}", studentEmail);
                }
            }
        }

        logger.LogInformation("Backend inicializado com sucesso. Swagger disponível em /swagger.");
    }
    catch (Exception ex)
    {
        logger.LogError(ex, "Erro crítico durante a inicialização do banco de dados.");
    }
    }
}
