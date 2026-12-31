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

    Npgsql.NpgsqlConnection? advisoryLockConnection = null;
    var advisoryLocked = false;
    try {
        // Verifica conectividade básica antes de iniciar bootstrap (MED-01: não silenciar falhas fatais de conexão)
        if (!await context.Database.CanConnectAsync())
        {
            throw new InvalidOperationException("Não foi possível conectar ao banco de dados PostgreSQL na inicialização.");
        }

        // Mantém uma conexão dedicada aberta durante todo o bootstrap (migrations + DDL + backfill + seed)
        // para que o pg_advisory_lock de sessão permaneça ativo entre réplicas concorrentes.
        if (context.Database.IsNpgsql())
        {
            try
            {
                var dataSource = services.GetService<Npgsql.NpgsqlDataSource>();
                advisoryLockConnection = dataSource != null
                    ? await dataSource.OpenConnectionAsync()
                    : new Npgsql.NpgsqlConnection(context.Database.GetConnectionString());
                if (advisoryLockConnection.State != ConnectionState.Open)
                {
                    await advisoryLockConnection.OpenAsync();
                }
                await using var lockCmd = advisoryLockConnection.CreateCommand();
                lockCmd.CommandText = "SELECT pg_advisory_lock(728391045);";
                lockCmd.CommandTimeout = 180;
                await lockCmd.ExecuteNonQueryAsync();
                advisoryLocked = true;
            }
            catch (Exception lockEx)
            {
                logger.LogError(lockEx, "Falha ao adquirir pg_advisory_lock dedicado no bootstrap; abortando inicialização para evitar migrations concorrentes.");
                if (advisoryLockConnection != null)
                {
                    await advisoryLockConnection.DisposeAsync();
                    advisoryLockConnection = null;
                }
                throw;
            }
        }

        try
        {
            context.Database.ExecuteSqlRaw(@"
                CREATE TABLE IF NOT EXISTS ""__EFMigrationsHistory"" (
                    ""MigrationId"" character varying(150) NOT NULL PRIMARY KEY,
                    ""ProductVersion"" character varying(32) NOT NULL
                );

                -- Em bancos legados já populados com tabelas pré-existentes, registra a migration consolidada
                -- para evitar erro de tabela já existente ao executar Migrate(), mantendo DDL idempotente abaixo.
                INSERT INTO ""__EFMigrationsHistory"" (""MigrationId"", ""ProductVersion"")
                SELECT '20261219062306_ConsolidatedInitialSchema', '9.0.0'
                WHERE to_regclass('public.clinicas') IS NOT NULL
                  AND to_regclass('public.pacientes') IS NOT NULL
                  AND to_regclass('public.agendamentos') IS NOT NULL
                ON CONFLICT (""MigrationId"") DO NOTHING;

                -- Em bancos legados que já possuem a migration consolidada registrada mas não tinham UserSessions,
                -- garante a tabela antes das migrations incrementais. Em bancos novos/vazios, a própria migration
                -- ConsolidatedInitialSchema cria UserSessions com FKs e índices (evitando 42P07 relation already exists).
                DO $$
                BEGIN
                    IF EXISTS (
                        SELECT 1 FROM ""__EFMigrationsHistory""
                        WHERE ""MigrationId"" = '20261219062306_ConsolidatedInitialSchema'
                    ) THEN
                        CREATE TABLE IF NOT EXISTS public.""UserSessions"" (
                            ""Id"" uuid PRIMARY KEY,
                            ""UserId"" uuid NOT NULL,
                            ""Token"" character varying(512) NOT NULL,
                            ""ExpiryDate"" timestamp with time zone NOT NULL,
                            ""IsRevoked"" boolean NOT NULL DEFAULT false,
                            ""CreatedByIp"" character varying(45) NOT NULL DEFAULT '127.0.0.1',
                            ""CreatedAt"" timestamp with time zone NOT NULL DEFAULT now(),
                            ""UpdatedAt"" timestamp with time zone NULL
                        );
                    END IF;
                END $$;
            ");
        }
        catch (Exception migrationsHistoryEx)
        {
            logger.LogWarning(migrationsHistoryEx, "Aviso ao preparar __EFMigrationsHistory; prosseguindo.");
        }

        // Em bancos novos, aplica a migration consolidada completa sob o pg_advisory_lock dedicado acima
        context.Database.Migrate();

        // Executa DDL bruto via ADO.NET (DbCommand) para evitar que ExecuteSqlRaw tente aplicar
        // string.Format sobre chaves literais como '{}'::jsonb.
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

        // Helper idempotente que evita criar índices duplicados em bancos novos onde o EF Core já criou "IX_*"
        static string EnsureIndexSql(string tableName, string legacyIndexName, string efIndexName, string createIndexStatement) => $@"
            DO $$
            BEGIN
                IF NOT EXISTS (
                    SELECT 1 FROM pg_indexes
                    WHERE schemaname = 'public'
                      AND lower(tablename) = lower('{tableName}')
                      AND lower(indexname) IN (lower('{legacyIndexName}'), lower('{efIndexName}'))
                ) THEN
                    {createIndexStatement}
                END IF;
            END $$;";

        // Garante colunas opcionais e índices em bancos legados de pacientes
        ExecRawDdl(@"
            ALTER TABLE IF EXISTS public.pacientes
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
                ADD COLUMN IF NOT EXISTS ativo boolean NOT NULL DEFAULT true,
                ADD COLUMN IF NOT EXISTS codigo_prontuario character varying(20) NULL,
                ADD COLUMN IF NOT EXISTS ordem_cadastro integer NOT NULL DEFAULT 0;
            ALTER TABLE IF EXISTS public.pacientes
                ALTER COLUMN ultima_modificacao SET DEFAULT now();
            UPDATE public.pacientes SET ultima_modificacao = COALESCE(ultima_modificacao, now())
                WHERE ultima_modificacao IS NULL;
            ALTER TABLE IF EXISTS public.pacientes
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
        " + EnsureIndexSql(
            "pacientes",
            "ix_pacientes_codigo_prontuario",
            "IX_pacientes_codigo_prontuario",
            "CREATE UNIQUE INDEX ix_pacientes_codigo_prontuario ON public.pacientes (codigo_prontuario) WHERE codigo_prontuario IS NOT NULL AND codigo_prontuario <> '';"),
            "pacientes_schema");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.prontuario_fichas (
                id uuid PRIMARY KEY,
                paciente_id uuid NOT NULL REFERENCES public.pacientes(id) ON DELETE RESTRICT,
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
        " + EnsureIndexSql(
            "prontuario_fichas",
            "ix_prontuario_fichas_paciente_tipo_versao",
            "IX_prontuario_fichas_paciente_id_tipo_versao",
            "CREATE UNIQUE INDEX ix_prontuario_fichas_paciente_tipo_versao ON public.prontuario_fichas (paciente_id, tipo, versao);"),
            "prontuario_fichas");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.odontogramas (
                id uuid PRIMARY KEY,
                paciente_id uuid NOT NULL REFERENCES public.pacientes(id) ON DELETE RESTRICT,
                dados_dentes_json jsonb NOT NULL DEFAULT '[]'::jsonb,
                atualizado_por uuid NOT NULL,
                dupla_responsavel character varying(255) NULL,
                criado_em timestamp with time zone NOT NULL DEFAULT now(),
                atualizado_em timestamp with time zone NULL
            );
        " + EnsureIndexSql(
            "odontogramas",
            "ix_odontogramas_paciente_id",
            "IX_odontogramas_paciente_id",
            "CREATE UNIQUE INDEX ix_odontogramas_paciente_id ON public.odontogramas (paciente_id);"),
            "odontogramas");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.anamneses (
                id uuid PRIMARY KEY,
                paciente_id uuid NOT NULL REFERENCES public.pacientes(id) ON DELETE RESTRICT,
                criado_por_id uuid NOT NULL,
                respostas_json jsonb NOT NULL DEFAULT '{}'::jsonb,
                criado_em timestamp with time zone NOT NULL DEFAULT now(),
                atualizado_em timestamp with time zone NULL
            );
        " + EnsureIndexSql(
            "anamneses",
            "ix_anamneses_paciente_id",
            "IX_anamneses_paciente_id",
            "CREATE UNIQUE INDEX ix_anamneses_paciente_id ON public.anamneses (paciente_id);"),
            "anamneses");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.receitas (
                ""Id"" uuid PRIMARY KEY,
                ""PatientId"" uuid NOT NULL REFERENCES public.pacientes(id) ON DELETE RESTRICT,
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
                ""PatientId"" uuid NOT NULL REFERENCES public.pacientes(id) ON DELETE RESTRICT,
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

        // Garante CreatedByUserId ANTES do UPDATE legado (HIGH-14)
        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.""TreatmentPlans"" (
                ""Id"" uuid PRIMARY KEY,
                ""PatientId"" uuid NOT NULL REFERENCES public.pacientes(id) ON DELETE RESTRICT,
                ""Description"" text NOT NULL DEFAULT '',
                ""CreatedByUserId"" uuid NOT NULL,
                ""Status"" integer NOT NULL DEFAULT 1,
                ""ResponsiblePair"" character varying(255) NULL,
                ""ApprovedAt"" timestamp with time zone NULL,
                ""CreatedAt"" timestamp with time zone NOT NULL DEFAULT now(),
                ""UpdatedAt"" timestamp with time zone NULL
            );
            ALTER TABLE IF EXISTS public.""TreatmentPlans""
                ADD COLUMN IF NOT EXISTS ""CreatedByUserId"" uuid NULL,
                ADD COLUMN IF NOT EXISTS ""ResponsiblePair"" character varying(255) NULL,
                ADD COLUMN IF NOT EXISTS ""ApprovedAt"" timestamp with time zone NULL;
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
                UPDATE public.""TreatmentPlans""
                   SET ""CreatedByUserId"" = '00000000-0000-0000-0000-000000000000'
                 WHERE ""CreatedByUserId"" IS NULL;
                ALTER TABLE public.""TreatmentPlans"" ALTER COLUMN ""CreatedByUserId"" SET NOT NULL;
            END $$;
        " + EnsureIndexSql(
            "TreatmentPlans",
            "ix_treatment_plans_patient_id",
            "IX_TreatmentPlans_PatientId",
            @"CREATE INDEX ix_treatment_plans_patient_id ON public.""TreatmentPlans"" (""PatientId"");"),
            "TreatmentPlans");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.""TreatmentItems"" (
                ""Id"" uuid PRIMARY KEY,
                ""TreatmentPlanId"" uuid NOT NULL,
                ""ProcedureId"" uuid NOT NULL,
                ""ProcedureName"" character varying(255) NOT NULL DEFAULT '',
                ""Value"" numeric(12,2) NOT NULL DEFAULT 0,
                ""ToothNumber"" integer NULL,
                ""Observation"" character varying(1000) NULL,
                ""Status"" integer NOT NULL DEFAULT 1,
                ""CreatedAt"" timestamp with time zone NOT NULL DEFAULT now(),
                ""UpdatedAt"" timestamp with time zone NULL
            );
            ALTER TABLE IF EXISTS public.""TreatmentItems""
                ADD COLUMN IF NOT EXISTS ""Observation"" character varying(1000) NULL;
        " + EnsureIndexSql(
            "TreatmentItems",
            "ix_treatment_items_plan_id",
            "IX_TreatmentItems_TreatmentPlanId",
            @"CREATE INDEX ix_treatment_items_plan_id ON public.""TreatmentItems"" (""TreatmentPlanId"");"),
            "TreatmentItems");

        ExecRawDdl(@"
            CREATE TABLE IF NOT EXISTS public.patient_change_logs (
                id uuid PRIMARY KEY,
                patient_id uuid NOT NULL REFERENCES public.pacientes(id) ON DELETE RESTRICT,
                user_id uuid NOT NULL,
                user_name character varying(255) NOT NULL DEFAULT '',
                timestamp timestamp with time zone NOT NULL DEFAULT CURRENT_TIMESTAMP,
                changes_json jsonb NOT NULL DEFAULT '{}'::jsonb,
                dupla_responsavel character varying(255) NULL
            );
        " + EnsureIndexSql(
            "patient_change_logs",
            "ix_patient_change_logs_patient_id",
            "IX_patient_change_logs_patient_id_timestamp",
            "CREATE INDEX ix_patient_change_logs_patient_id ON public.patient_change_logs (patient_id, timestamp DESC);"),
            "patient_change_logs");

        // Garante que tabelas legadas recebam dupla_responsavel (cada comando isolado para evitar rollback em cascata)
        foreach (var (stepName, ddl) in new (string, string)[]
        {
            ("odontogramas_dupla", @"ALTER TABLE IF EXISTS public.odontogramas ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;"),
            ("evolucoes_dupla", @"ALTER TABLE IF EXISTS public.evolucoes ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;"),
            ("anexos_dupla", @"ALTER TABLE IF EXISTS public.anexos ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;"),
            ("receitas_dupla", @"ALTER TABLE IF EXISTS public.receitas ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;"),
            ("atestados_dupla", @"ALTER TABLE IF EXISTS public.atestados ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;"),
            ("change_logs_dupla", @"ALTER TABLE IF EXISTS public.patient_change_logs ADD COLUMN IF NOT EXISTS dupla_responsavel character varying(255) NULL;"),
            ("treatment_plans_pair", @"ALTER TABLE IF EXISTS public.""TreatmentPlans"" ADD COLUMN IF NOT EXISTS ""ResponsiblePair"" character varying(255) NULL;"),
        })
        {
            ExecRawDdl(ddl, stepName);
        }

        // Sequência atômica para ordem_cadastro (o setval definitivo ocorre APÓS o backfill abaixo - MED-01)
        ExecRawDdl(@"
            CREATE SEQUENCE IF NOT EXISTS public.pacientes_ordem_cadastro_seq START WITH 1 INCREMENT BY 1;
        ", "pacientes_ordem_cadastro_seq_create");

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
        " + EnsureIndexSql(
            "notificacoes",
            "ix_notificacoes_usuario_lida",
            "IX_notificacoes_usuario_id_lida",
            "CREATE INDEX ix_notificacoes_usuario_lida ON public.notificacoes (usuario_id, lida);"),
            "notificacoes");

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
        " + EnsureIndexSql(
            "procedimentos",
            "ix_procedimentos_codigo",
            "IX_procedimentos_codigo",
            "CREATE INDEX ix_procedimentos_codigo ON public.procedimentos (codigo);"),
            "procedimentos");

        // Bloco isolado: executa CADA comando DDL/UPDATE de public.clinicas em transação independente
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
                especialidade integer NOT NULL DEFAULT 8,
                localizacao character varying(255) NOT NULL DEFAULT '',
                capacidade integer NOT NULL DEFAULT 1,
                horario_abertura character varying(10) NOT NULL DEFAULT '08:00',
                horario_fechamento character varying(10) NOT NULL DEFAULT '18:00',
                duracao_slot_minutos integer NOT NULL DEFAULT 60,
                metadata_json jsonb NULL,
                ativo boolean NOT NULL DEFAULT true,
                criado_em timestamp with time zone NOT NULL DEFAULT now(),
                atualizado_em timestamp with time zone NULL
            );", "create_table");

        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ALTER COLUMN nome TYPE character varying(255);", "widen_nome");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS descricao text NOT NULL DEFAULT '';", "add_descricao");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS especialidade integer NOT NULL DEFAULT 8;", "add_especialidade");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS localizacao character varying(255) NOT NULL DEFAULT '';", "add_localizacao");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS capacidade integer NOT NULL DEFAULT 1;", "add_capacidade");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS horario_abertura character varying(10) NOT NULL DEFAULT '08:00';", "add_horario_abertura");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS horario_fechamento character varying(10) NOT NULL DEFAULT '18:00';", "add_horario_fechamento");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS duracao_slot_minutos integer NOT NULL DEFAULT 60;", "add_duracao_slot_minutos");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS metadata_json jsonb NULL;", "add_metadata_json");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS ativo boolean NOT NULL DEFAULT true;", "add_ativo");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS criado_em timestamp with time zone NOT NULL DEFAULT now();", "add_criado_em");
        ExecClinicSql("ALTER TABLE IF EXISTS public.clinicas ADD COLUMN IF NOT EXISTS atualizado_em timestamp with time zone NULL;", "add_atualizado_em");

        // Defaults e índices auxiliares executados isoladamente após criação das tabelas/colunas
        foreach (var (stepName, ddl) in new (string, string)[]
        {
            ("default_user_sessions_revoked", @"ALTER TABLE IF EXISTS public.""UserSessions"" ALTER COLUMN ""IsRevoked"" SET DEFAULT false;"),
            ("default_evolucoes_assinatura", @"ALTER TABLE IF EXISTS public.evolucoes ALTER COLUMN assinatura_professor_digital SET DEFAULT '';"),
            ("default_lista_espera_resolvido", @"ALTER TABLE IF EXISTS public.lista_espera ALTER COLUMN resolvido SET DEFAULT false;"),
            ("default_notificacoes_lida", @"ALTER TABLE IF EXISTS public.notificacoes ALTER COLUMN lida SET DEFAULT false;"),
            ("default_pacientes_lgpd", @"ALTER TABLE IF EXISTS public.pacientes ALTER COLUMN consentimento_lgpd SET DEFAULT false;"),
            ("default_pacientes_ordem", @"ALTER TABLE IF EXISTS public.pacientes ALTER COLUMN ordem_cadastro SET DEFAULT 0;"),
            ("default_pacientes_ativo", @"ALTER TABLE IF EXISTS public.pacientes ALTER COLUMN ativo SET DEFAULT true;"),
            ("default_procedimentos_valor", @"ALTER TABLE IF EXISTS public.procedimentos ALTER COLUMN valor_base SET DEFAULT 0;"),
            ("default_clinicas_localizacao", @"ALTER TABLE IF EXISTS public.clinicas ALTER COLUMN localizacao SET DEFAULT '';"),
            ("default_usuarios_ativo", @"ALTER TABLE IF EXISTS public.usuarios ALTER COLUMN ativo SET DEFAULT true;"),
            ("add_usuarios_exige_troca_senha", @"ALTER TABLE IF EXISTS public.usuarios ADD COLUMN IF NOT EXISTS exige_troca_senha boolean NOT NULL DEFAULT false;"),
            ("table_semestres_letivos", @"
                CREATE TABLE IF NOT EXISTS public.semestres_letivos (
                    id uuid PRIMARY KEY,
                    nome character varying(80) NOT NULL,
                    data_inicio timestamp with time zone NOT NULL,
                    data_fim timestamp with time zone NOT NULL,
                    ativo boolean NOT NULL DEFAULT false,
                    criado_em timestamp with time zone NOT NULL DEFAULT now(),
                    atualizado_em timestamp with time zone NULL
                );" + EnsureIndexSql("semestres_letivos", "ix_semestres_letivos_nome", "IX_semestres_letivos_nome", "CREATE UNIQUE INDEX ix_semestres_letivos_nome ON public.semestres_letivos (nome);")),
            ("table_duplas_academicas", @"
                CREATE TABLE IF NOT EXISTS public.duplas_academicas (
                    id uuid PRIMARY KEY,
                    semestre_id uuid NOT NULL REFERENCES public.semestres_letivos(id) ON DELETE RESTRICT,
                    clinica_id uuid NOT NULL REFERENCES public.clinicas(id) ON DELETE RESTRICT,
                    turma character varying(80) NOT NULL,
                    aluno_a_id uuid NOT NULL REFERENCES public.usuarios(id) ON DELETE RESTRICT,
                    aluno_b_id uuid NULL REFERENCES public.usuarios(id) ON DELETE RESTRICT,
                    nome_dupla character varying(255) NOT NULL,
                    ativo boolean NOT NULL DEFAULT true,
                    criado_em timestamp with time zone NOT NULL DEFAULT now(),
                    atualizado_em timestamp with time zone NULL
                );" + EnsureIndexSql("duplas_academicas", "ix_duplas_semestre_clinica_a", "IX_duplas_academicas_semestre_id_clinica_id_aluno_a_id", "CREATE INDEX ix_duplas_semestre_clinica_a ON public.duplas_academicas (semestre_id, clinica_id, aluno_a_id);")
                    + EnsureIndexSql("duplas_academicas", "ix_duplas_semestre_clinica_b", "IX_duplas_academicas_semestre_id_clinica_id_aluno_b_id", "CREATE INDEX ix_duplas_semestre_clinica_b ON public.duplas_academicas (semestre_id, clinica_id, aluno_b_id);")),
            ("table_metas_academicas", @"
                CREATE TABLE IF NOT EXISTS public.metas_academicas (
                    id uuid PRIMARY KEY,
                    semestre_id uuid NOT NULL REFERENCES public.semestres_letivos(id) ON DELETE RESTRICT,
                    clinica_id uuid NOT NULL REFERENCES public.clinicas(id) ON DELETE RESTRICT,
                    aluno_id uuid NULL REFERENCES public.usuarios(id) ON DELETE RESTRICT,
                    procedimento character varying(200) NOT NULL,
                    quantidade_minima integer NOT NULL DEFAULT 1,
                    descricao character varying(500) NULL,
                    criado_em timestamp with time zone NOT NULL DEFAULT now(),
                    atualizado_em timestamp with time zone NULL
                );
                ALTER TABLE IF EXISTS public.metas_academicas
                    ADD COLUMN IF NOT EXISTS aluno_id uuid NULL REFERENCES public.usuarios(id) ON DELETE RESTRICT;
                DROP INDEX IF EXISTS public.ix_metas_semestre_clinica_proc;
                DROP INDEX IF EXISTS public.""IX_metas_academicas_semestre_id_clinica_id_procedimento"";"
                + EnsureIndexSql("metas_academicas", "ix_metas_semestre_clinica_proc_aluno", "IX_metas_academicas_semestre_id_clinica_id_procedimento_aluno_~", "CREATE UNIQUE INDEX ix_metas_semestre_clinica_proc_aluno ON public.metas_academicas (semestre_id, clinica_id, procedimento, aluno_id);")
                + EnsureIndexSql("metas_academicas", "ix_metas_aluno_id", "IX_metas_academicas_aluno_id", "CREATE INDEX ix_metas_aluno_id ON public.metas_academicas (aluno_id);")),
            ("idx_user_sessions_token", EnsureIndexSql("UserSessions", "ix_user_sessions_token", "IX_UserSessions_Token", @"CREATE UNIQUE INDEX ix_user_sessions_token ON public.""UserSessions"" (""Token"");")),
            ("idx_user_sessions_user_id", EnsureIndexSql("UserSessions", "ix_user_sessions_user_id", "IX_UserSessions_UserId", @"CREATE INDEX ix_user_sessions_user_id ON public.""UserSessions"" (""UserId"");")),
            ("idx_logs_auditoria_data_hora", EnsureIndexSql("logs_auditoria", "ix_logs_auditoria_data_hora", "IX_logs_auditoria_data_hora", "CREATE INDEX ix_logs_auditoria_data_hora ON public.logs_auditoria (data_hora DESC);")),
            ("idx_lista_espera_resolvido", EnsureIndexSql("lista_espera", "ix_lista_espera_resolvido", "IX_lista_espera_resolvido", "CREATE INDEX ix_lista_espera_resolvido ON public.lista_espera (resolvido);")),
            ("idx_agendamentos_clinic_range", EnsureIndexSql("agendamentos", "ix_agendamentos_clinic_start_end", "IX_agendamentos_ClinicId_StartTime_EndTime", @"CREATE INDEX ix_agendamentos_clinic_start_end ON public.agendamentos (""ClinicId"", ""StartTime"", ""EndTime"");")),
            ("idx_agendamentos_patient_start", EnsureIndexSql("agendamentos", "ix_agendamentos_patient_start", "IX_agendamentos_PatientId_StartTime", @"CREATE INDEX ix_agendamentos_patient_start ON public.agendamentos (""PatientId"", ""StartTime"");")),
            ("idx_agendamentos_student_start", EnsureIndexSql("agendamentos", "ix_agendamentos_student_start", "IX_agendamentos_StudentId_StartTime", @"CREATE INDEX ix_agendamentos_student_start ON public.agendamentos (""StudentId"", ""StartTime"");")),
            ("ext_btree_gist", @"CREATE EXTENSION IF NOT EXISTS btree_gist;"),
            ("excl_agendamentos_patient_active_overlap", @"
                DO $$
                DECLARE
                    v_start_type text;
                    v_has_conflicts boolean;
                BEGIN
                    IF to_regclass('public.agendamentos') IS NULL THEN
                        RETURN;
                    END IF;
                    IF EXISTS (
                        SELECT 1 FROM pg_constraint
                         WHERE conname = 'uq_agendamentos_patient_active_overlap'
                           AND conrelid = 'public.agendamentos'::regclass
                    ) THEN
                        RETURN;
                    END IF;
                    IF NOT EXISTS (SELECT 1 FROM pg_extension WHERE extname = 'btree_gist') THEN
                        RETURN;
                    END IF;

                    SELECT EXISTS (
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
                    ) INTO v_has_conflicts;

                    IF v_has_conflicts THEN
                        RAISE NOTICE 'Conflitos legados encontrados em public.agendamentos; constraint uq_agendamentos_patient_active_overlap adiada sem remover dados.';
                        RETURN;
                    END IF;

                    SELECT data_type INTO v_start_type
                      FROM information_schema.columns
                     WHERE table_schema = 'public' AND table_name = 'agendamentos' AND column_name = 'StartTime';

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
                END $$;"),
        })
        {
            ExecRawDdl(ddl, stepName);
        }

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
                        USING (CASE WHEN trim(COALESCE(especialidade::text, '')) ~ '^[1-9][0-9]*$' THEN trim(especialidade::text)::integer ELSE 8 END);
                    ALTER TABLE public.clinicas ALTER COLUMN especialidade SET DEFAULT 8;
                ELSE
                    ALTER TABLE public.clinicas ALTER COLUMN especialidade SET DEFAULT 8;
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
        ExecClinicSql("UPDATE public.clinicas SET especialidade = 8 WHERE especialidade IS NULL OR especialidade < 1 OR especialidade > 9;", "fill_especialidade");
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

        // Bloco isolado: FK de TreatmentItems -> TreatmentPlans (não destrutivo: nunca apaga linhas órfãs automaticamente)
        try
        {
            context.Database.ExecuteSqlRaw(@"
                DO $$
                BEGIN
                    IF to_regclass('public.""TreatmentItems""') IS NOT NULL
                       AND to_regclass('public.""TreatmentPlans""') IS NOT NULL THEN
                        IF NOT EXISTS (
                            SELECT 1
                            FROM pg_constraint con
                            JOIN pg_class rel ON rel.oid = con.conrelid
                            JOIN pg_namespace ns ON ns.oid = rel.relnamespace
                            WHERE ns.nspname = 'public'
                              AND rel.relname = 'TreatmentItems'
                              AND con.contype = 'f'
                              AND lower(con.conname) IN ('fk_treatment_items_treatment_plans', 'fk_treatmentitems_treatmentplans_treatmentplanid')
                        ) THEN
                            ALTER TABLE public.""TreatmentItems""
                                ADD CONSTRAINT fk_treatment_items_treatment_plans
                                FOREIGN KEY (""TreatmentPlanId"")
                                REFERENCES public.""TreatmentPlans"" (""Id"")
                                ON DELETE CASCADE NOT VALID;
                            IF NOT EXISTS (
                                SELECT 1 FROM public.""TreatmentItems"" ti
                                LEFT JOIN public.""TreatmentPlans"" tp ON tp.""Id"" = ti.""TreatmentPlanId""
                                WHERE tp.""Id"" IS NULL
                            ) THEN
                                ALTER TABLE public.""TreatmentItems"" VALIDATE CONSTRAINT fk_treatment_items_treatment_plans;
                            ELSE
                                RAISE NOTICE 'Itens órfãos legados encontrados em TreatmentItems; FK criada como NOT VALID sem remover registros.';
                            END IF;
                        END IF;
                    END IF;
                END $$;
            ");
        }
        catch (Exception treatmentFkEx)
        {
            logger.LogWarning(treatmentFkEx, "Aviso ao garantir FK de TreatmentItems.");
        }

        // Bloco isolado: ajustes legados e FKs RESTRICT em public.evolucoes (CRIT-02, MED-04)
        ExecRawDdl(@"
            ALTER TABLE IF EXISTS public.evolucoes
                ADD COLUMN IF NOT EXISTS assinado_em timestamp with time zone NULL,
                ADD COLUMN IF NOT EXISTS atualizado_em timestamp with time zone NULL;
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
                        ALTER COLUMN assinatura_professor_digital SET DEFAULT '',
                        ALTER COLUMN assinatura_professor_digital SET NOT NULL;
                END IF;
            END $$;

            DO $$
            DECLARE r record;
            BEGIN
                -- Substitui quaisquer FKs CASCADE legadas em evolucoes por ON DELETE RESTRICT (CRIT-02)
                FOR r IN
                    SELECT con.conname,
                           att.attname AS col_name,
                           ref.relname AS ref_table
                    FROM pg_constraint con
                    JOIN pg_class rel ON rel.oid = con.conrelid
                    JOIN pg_class ref ON ref.oid = con.confrelid
                    JOIN pg_attribute att ON att.attrelid = con.conrelid AND att.attnum = ANY(con.conkey)
                    WHERE rel.relname = 'evolucoes'
                      AND con.contype = 'f'
                      AND con.confdeltype = 'c'
                LOOP
                    EXECUTE format('ALTER TABLE public.evolucoes DROP CONSTRAINT %I', r.conname);
                    IF r.ref_table IN ('pacientes', 'usuarios', 'clinicas') THEN
                        EXECUTE format(
                            'ALTER TABLE public.evolucoes ADD CONSTRAINT %I FOREIGN KEY (%I) REFERENCES public.%I(id) ON DELETE RESTRICT',
                            r.conname, r.col_name, r.ref_table);
                    END IF;
                END LOOP;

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
        " + EnsureIndexSql(
            "evolucoes",
            "ix_evolucoes_data_atendimento",
            "IX_evolucoes_data_atendimento",
            "CREATE INDEX ix_evolucoes_data_atendimento ON public.evolucoes (data_atendimento DESC);")
          + EnsureIndexSql(
            "evolucoes",
            "ix_evolucoes_assinatura",
            "IX_evolucoes_assinatura_professor_digital",
            "CREATE INDEX ix_evolucoes_assinatura ON public.evolucoes (assinatura_professor_digital);"),
            "evolucoes_schema");

        // Backfill idempotente de código de prontuário e ordem_cadastro (sem qualquer limpeza destrutiva - CRIT-01)
        try
        {
            var allPatientsOrdered = await context.Patients
                .Where(p => p.IsActive)
                .OrderBy(p => p.CreatedAt)
                .ThenBy(p => p.Id)
                .ToListAsync();

            var allExistingCodes = await context.Patients
                .AsNoTracking()
                .Where(p => p.ProntuarioCode != null)
                .Select(p => p.ProntuarioCode!)
                .ToListAsync();

            var usedCodes = new HashSet<string>(
                allExistingCodes
                    .Where(DentalClinic.Core.Common.ProntuarioCodeGenerator.IsValid)
                    .Select(DentalClinic.Core.Common.ProntuarioCodeGenerator.Normalize),
                StringComparer.OrdinalIgnoreCase);

            var maxExistingOrder = await context.Patients
                .Select(p => (int?)p.RegistrationOrder)
                .MaxAsync() ?? 0;
            var nextOrder = maxExistingOrder;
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

        // Sincroniza a sequência e cria índice UNIQUE em ordem_cadastro APÓS o backfill (MED-01)
        ExecRawDdl(@"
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
        " + EnsureIndexSql(
            "pacientes",
            "ix_pacientes_ordem_cadastro",
            "IX_pacientes_ordem_cadastro",
            "CREATE UNIQUE INDEX ix_pacientes_ordem_cadastro ON public.pacientes (ordem_cadastro) WHERE ordem_cadastro > 0;"),
            "pacientes_ordem_cadastro_seq_sync");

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
                var shouldClose = conn.State != ConnectionState.Open;
                if (shouldClose) await conn.OpenAsync();
                try
                {
                    await using var tx = await conn.BeginTransactionAsync();
                    try
                    {
                        var clinicRefColumns = new List<(string TableName, string ColumnName)>();
                        await using (var metaCmd = conn.CreateCommand())
                        {
                            metaCmd.Transaction = tx;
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
                                    updCmd.Transaction = tx;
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
                                delCmd.Transaction = tx;
                                var pDel = delCmd.CreateParameter();
                                pDel.ParameterName = "@dup";
                                pDel.Value = dup.Id;
                                delCmd.Parameters.Add(pDel);
                                delCmd.CommandText = "DELETE FROM \"public\".\"clinicas\" WHERE \"id\" = @dup;";
                                await delCmd.ExecuteNonQueryAsync();

                                logger.LogInformation("Clínica duplicada removida: {DupName} ({DupId}) -> mantida {KeeperName} ({KeeperId})", dup.Name, dup.Id, keeper.Name, keeper.Id);
                            }
                        }

                        await tx.CommitAsync();
                    }
                    catch
                    {
                        await tx.RollbackAsync();
                        throw;
                    }
                }
                finally
                {
                    if (shouldClose && conn.State == ConnectionState.Open)
                        await conn.CloseAsync();
                }
            }
        }
        catch (Exception dedupEx)
        {
            logger.LogWarning(dedupEx, "Aviso ao deduplicar clínicas.");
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
        // para o ID real da clínica correspondente, dentro de transação (MED-01).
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
            var shouldClose = conn.State != ConnectionState.Open;
            if (shouldClose) await conn.OpenAsync();
            try
            {
                await using var tx = await conn.BeginTransactionAsync();
                try
                {
                    var refCols = new List<(string TableName, string ColumnName)>();
                    await using (var metaCmd = conn.CreateCommand())
                    {
                        metaCmd.Transaction = tx;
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
                            updCmd.Transaction = tx;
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
                        delCmd.Transaction = tx;
                        var pDel = delCmd.CreateParameter();
                        pDel.ParameterName = "@legacy";
                        pDel.Value = legacyId;
                        delCmd.Parameters.Add(pDel);
                        delCmd.CommandText = "DELETE FROM \"public\".\"clinicas\" WHERE \"id\" = @legacy;";
                        var deletedClinics = await delCmd.ExecuteNonQueryAsync();

                        if (movedRows > 0 || deletedClinics > 0)
                        {
                            logger.LogInformation("Migrados {MovedRows} registro(s) do ID legado {LegacyId} para {CanonicalName} ({CanonicalId}).", movedRows, legacyId, canonical.Name, canonical.Id);
                        }
                    }

                    await tx.CommitAsync();
                }
                catch
                {
                    await tx.RollbackAsync();
                    throw;
                }
            }
            finally
            {
                if (shouldClose && conn.State == ConnectionState.Open)
                    await conn.CloseAsync();
            }
        }
        catch (Exception legacyClinicEx)
        {
            logger.LogWarning(legacyClinicEx, "Aviso ao migrar clínicas legadas.");
        }

        // Garante índice único case-insensitive em public.clinicas (apenas se não houver duplicatas legadas)
        ExecRawDdl(@"
            DO $$
            BEGIN
                IF to_regclass('public.clinicas') IS NOT NULL
                   AND NOT EXISTS (
                       SELECT 1 FROM pg_indexes
                       WHERE schemaname = 'public'
                         AND lower(tablename) = 'clinicas'
                         AND lower(indexname) = 'ix_clinicas_nome_lower_unique'
                   )
                   AND NOT EXISTS (
                       SELECT 1
                       FROM public.clinicas
                       GROUP BY lower(trim(nome))
                       HAVING count(*) > 1
                   ) THEN
                    CREATE UNIQUE INDEX ix_clinicas_nome_lower_unique
                        ON public.clinicas (lower(trim(nome)));
                END IF;
            END $$;
        ", "idx_clinicas_nome_lower_unique");

        // Seed de usuários opt-in estritamente via configuração/variáveis de ambiente (sem senhas hardcoded - CRIT-06)
        var enableDefaultAdmin = config.GetValue<bool>("Seed:EnableDefaultAdmin", false);
        if (enableDefaultAdmin)
        {
            var adminEmail = (config["Seed:AdminEmail"] ?? "admin@odontoclinica.edu.br").Trim().ToLowerInvariant();
            var adminPassword = Environment.GetEnvironmentVariable("SEED_ADMIN_PASSWORD");
            if (string.IsNullOrWhiteSpace(adminPassword))
                adminPassword = config["Seed:AdminPassword"];
            var resetPassword = config.GetValue<bool>("Seed:ResetAdminPassword", false);

            if (string.IsNullOrWhiteSpace(adminPassword) || adminPassword.Length < 8)
            {
                logger.LogWarning("Seed:EnableDefaultAdmin ativo, porém SEED_ADMIN_PASSWORD / Seed:AdminPassword não configurado (mínimo 8 caracteres). Seed ignorado.");
            }
            else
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
                    logger.LogInformation("Usuário administrador inicial criado: {EmailMasked}", DentalClinic.Core.Common.PiiMasker.FormatEmailForLog(adminEmail));
                }
                else if (resetPassword)
                {
                    user.SetPasswordHash(hasher.HashPassword(adminPassword));
                    user.Activate();
                    var activeSessions = await context.UserSessions
                        .Where(s => s.UserId == user.Id && !s.IsRevoked)
                        .ToListAsync();
                    foreach (var s in activeSessions)
                    {
                        s.Revoke();
                    }
                    await context.SaveChangesAsync();
                    logger.LogInformation("Senha do administrador redefinida e sessões anteriores revogadas via configuração: {EmailMasked}", DentalClinic.Core.Common.PiiMasker.FormatEmailForLog(adminEmail));
                }
            }
        }

        var enableDefaultStudent = config.GetValue<bool>("Seed:EnableDefaultStudent", false);
        if (enableDefaultStudent && env.IsDevelopment())
        {
            var studentEmail = (config["Seed:StudentEmail"] ?? "aluno@odontoclinica.edu.br").Trim().ToLowerInvariant();
            var studentPassword = Environment.GetEnvironmentVariable("SEED_STUDENT_PASSWORD");
            if (string.IsNullOrWhiteSpace(studentPassword))
                studentPassword = config["Seed:StudentPassword"];
            var resetStudentPassword = config.GetValue<bool>("Seed:ResetStudentPassword", false);

            if (string.IsNullOrWhiteSpace(studentPassword) || studentPassword.Length < 8)
            {
                logger.LogWarning("Seed:EnableDefaultStudent ativo, porém SEED_STUDENT_PASSWORD / Seed:StudentPassword não configurado (mínimo 8 caracteres). Seed ignorado.");
            }
            else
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
                    logger.LogInformation("Usuário aluno inicial criado: {EmailMasked}", DentalClinic.Core.Common.PiiMasker.FormatEmailForLog(studentEmail));
                }
                else if (resetStudentPassword)
                {
                    student.SetPasswordHash(hasher.HashPassword(studentPassword));
                    student.Activate();
                    var activeStudentSessions = await context.UserSessions
                        .Where(s => s.UserId == student.Id && !s.IsRevoked)
                        .ToListAsync();
                    foreach (var s in activeStudentSessions)
                    {
                        s.Revoke();
                    }
                    await context.SaveChangesAsync();
                    logger.LogInformation("Senha do aluno padrão redefinida e sessões anteriores revogadas via configuração: {EmailMasked}", DentalClinic.Core.Common.PiiMasker.FormatEmailForLog(studentEmail));
                }
            }
        }

        logger.LogInformation("Backend inicializado com sucesso.");
    }
    catch (Exception ex)
    {
        logger.LogCritical(ex, "Erro crítico durante a inicialização do banco de dados.");
        throw;
    }
    finally
    {
        if (advisoryLockConnection != null)
        {
            if (advisoryLocked && advisoryLockConnection.State == ConnectionState.Open)
            {
                try
                {
                    await using var unlockCmd = advisoryLockConnection.CreateCommand();
                    unlockCmd.CommandText = "SELECT pg_advisory_unlock(728391045);";
                    await unlockCmd.ExecuteNonQueryAsync();
                }
                catch { }
            }
            await advisoryLockConnection.DisposeAsync();
        }
    }
    }
}
