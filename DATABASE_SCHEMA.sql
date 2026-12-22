CREATE TABLE IF NOT EXISTS "__EFMigrationsHistory" (
    "MigrationId" character varying(150) NOT NULL,
    "ProductVersion" character varying(32) NOT NULL,
    CONSTRAINT "PK___EFMigrationsHistory" PRIMARY KEY ("MigrationId")
);

START TRANSACTION;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE clinicas (
        id uuid NOT NULL,
        nome character varying(255) NOT NULL,
        descricao text NOT NULL,
        especialidade integer NOT NULL DEFAULT 8,
        localizacao character varying(255) NOT NULL DEFAULT '',
        capacidade integer NOT NULL DEFAULT 1,
        ativo boolean NOT NULL DEFAULT TRUE,
        horario_abertura character varying(10) NOT NULL DEFAULT '08:00',
        horario_fechamento character varying(10) NOT NULL DEFAULT '18:00',
        duracao_slot_minutos integer NOT NULL DEFAULT 60,
        metadata_json jsonb,
        criado_em timestamp with time zone NOT NULL,
        atualizado_em timestamp with time zone,
        CONSTRAINT "PK_clinicas" PRIMARY KEY (id)
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE pacientes (
        id uuid NOT NULL,
        nome_completo character varying(255) NOT NULL,
        nome_social character varying(255),
        cpf character varying(14) NOT NULL,
        numero_sus character varying(15),
        codigo_prontuario character varying(20),
        ordem_cadastro integer NOT NULL DEFAULT 0,
        email character varying(255),
        telefone character varying(20),
        data_nascimento timestamp with time zone NOT NULL,
        sexo character varying(1),
        endereco_rua text,
        endereco_numero text,
        endereco_complemento text,
        endereco_bairro text,
        endereco_cidade text,
        endereco_estado text,
        endereco_cep text,
        consentimento_lgpd boolean NOT NULL DEFAULT FALSE,
        ativo boolean NOT NULL DEFAULT TRUE,
        ultima_modificacao timestamp with time zone NOT NULL DEFAULT (CURRENT_TIMESTAMP),
        criado_em timestamp with time zone NOT NULL,
        atualizado_em timestamp with time zone,
        CONSTRAINT "PK_pacientes" PRIMARY KEY (id)
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE procedimentos (
        id uuid NOT NULL,
        nome character varying(200) NOT NULL,
        codigo character varying(50) NOT NULL,
        valor_base numeric(12,2) NOT NULL DEFAULT 0.0,
        especialidade integer,
        tempo_estimado_minutos integer NOT NULL DEFAULT 60,
        criado_em timestamp with time zone NOT NULL,
        atualizado_em timestamp with time zone,
        CONSTRAINT "PK_procedimentos" PRIMARY KEY (id)
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE usuarios (
        id uuid NOT NULL,
        nome_completo character varying(255) NOT NULL,
        email character varying(255) NOT NULL,
        senha_hash text NOT NULL,
        cpf character varying(11),
        data_nascimento timestamp with time zone,
        telefone character varying(20),
        perfis_json jsonb NOT NULL,
        ativo boolean NOT NULL DEFAULT TRUE,
        "EmailConfirmed" boolean NOT NULL,
        tentativas_falhas integer NOT NULL,
        ultimo_login timestamp with time zone,
        bloqueado_ate timestamp with time zone,
        criado_em timestamp with time zone NOT NULL,
        atualizado_em timestamp with time zone,
        CONSTRAINT "PK_usuarios" PRIMARY KEY (id)
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE "Attachments" (
        "Id" uuid NOT NULL,
        "PatientId" uuid NOT NULL,
        "MedicalRecordId" uuid,
        "FileName" character varying(255) NOT NULL,
        "FileType" character varying(50) NOT NULL,
        "Url" character varying(500) NOT NULL,
        "Description" character varying(500),
        "UploadDate" timestamp with time zone NOT NULL,
        "UploadedByUserId" uuid,
        CONSTRAINT "PK_Attachments" PRIMARY KEY ("Id"),
        CONSTRAINT "FK_Attachments_pacientes_PatientId" FOREIGN KEY ("PatientId") REFERENCES pacientes (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE lista_espera (
        id uuid NOT NULL,
        paciente_id uuid NOT NULL,
        clinica_id uuid NOT NULL,
        especialidade integer,
        prioridade character varying(50) NOT NULL,
        observacao text,
        resolvido boolean NOT NULL DEFAULT FALSE,
        criado_em timestamp with time zone NOT NULL,
        "UpdatedAt" timestamp with time zone,
        CONSTRAINT "PK_lista_espera" PRIMARY KEY (id),
        CONSTRAINT "FK_lista_espera_clinicas_clinica_id" FOREIGN KEY (clinica_id) REFERENCES clinicas (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_lista_espera_pacientes_paciente_id" FOREIGN KEY (paciente_id) REFERENCES pacientes (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE "MedicalRecords" (
        "Id" uuid NOT NULL,
        "PatientId" uuid NOT NULL,
        "DateOpened" timestamp with time zone NOT NULL,
        "Status" character varying(20) NOT NULL,
        CONSTRAINT "PK_MedicalRecords" PRIMARY KEY ("Id"),
        CONSTRAINT "FK_MedicalRecords_pacientes_PatientId" FOREIGN KEY ("PatientId") REFERENCES pacientes (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE odontogramas (
        id uuid NOT NULL,
        paciente_id uuid NOT NULL,
        dados_dentes_json jsonb NOT NULL,
        atualizado_por uuid NOT NULL,
        dupla_responsavel character varying(255),
        criado_em timestamp with time zone NOT NULL,
        atualizado_em timestamp with time zone,
        CONSTRAINT "PK_odontogramas" PRIMARY KEY (id),
        CONSTRAINT "FK_odontogramas_pacientes_paciente_id" FOREIGN KEY (paciente_id) REFERENCES pacientes (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE patient_change_logs (
        id uuid NOT NULL,
        patient_id uuid NOT NULL,
        user_id uuid NOT NULL,
        user_name character varying(255) NOT NULL,
        timestamp timestamp with time zone NOT NULL DEFAULT (CURRENT_TIMESTAMP),
        changes_json jsonb NOT NULL,
        dupla_responsavel character varying(255),
        CONSTRAINT "PK_patient_change_logs" PRIMARY KEY (id),
        CONSTRAINT "FK_patient_change_logs_pacientes_patient_id" FOREIGN KEY (patient_id) REFERENCES pacientes (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE prontuario_fichas (
        id uuid NOT NULL,
        paciente_id uuid NOT NULL,
        tipo character varying(64) NOT NULL,
        dados_json jsonb NOT NULL,
        versao integer NOT NULL,
        criado_por uuid NOT NULL,
        dupla_responsavel character varying(255),
        criado_em timestamp with time zone NOT NULL,
        atualizado_em timestamp with time zone,
        CONSTRAINT "PK_prontuario_fichas" PRIMARY KEY (id),
        CONSTRAINT "FK_prontuario_fichas_pacientes_paciente_id" FOREIGN KEY (paciente_id) REFERENCES pacientes (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE agendamentos (
        "Id" uuid NOT NULL,
        "PatientId" uuid NOT NULL,
        "DoctorId" uuid NOT NULL,
        "StartTime" timestamp with time zone NOT NULL,
        "EndTime" timestamp with time zone NOT NULL,
        "Status" integer NOT NULL,
        "ProcedureName" character varying(255),
        "Notes" character varying(1000),
        "ClinicId" uuid NOT NULL,
        "StudentId" uuid,
        "StudentName" text,
        "ProfessorId" uuid,
        "ProfessorName" text,
        "ArrivalTime" timestamp with time zone,
        "ActualStartTime" timestamp with time zone,
        "ActualEndTime" timestamp with time zone,
        "CreatedAt" timestamp with time zone NOT NULL,
        "UpdatedAt" timestamp with time zone,
        CONSTRAINT "PK_agendamentos" PRIMARY KEY ("Id"),
        CONSTRAINT "FK_agendamentos_pacientes_PatientId" FOREIGN KEY ("PatientId") REFERENCES pacientes (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_agendamentos_usuarios_DoctorId" FOREIGN KEY ("DoctorId") REFERENCES usuarios (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE anamneses (
        id uuid NOT NULL,
        paciente_id uuid NOT NULL,
        respostas_json jsonb NOT NULL,
        criado_por_id uuid NOT NULL,
        criado_em timestamp with time zone NOT NULL,
        atualizado_em timestamp with time zone,
        CONSTRAINT "PK_anamneses" PRIMARY KEY (id),
        CONSTRAINT "FK_anamneses_pacientes_paciente_id" FOREIGN KEY (paciente_id) REFERENCES pacientes (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_anamneses_usuarios_criado_por_id" FOREIGN KEY (criado_por_id) REFERENCES usuarios (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE anexos (
        "Id" uuid NOT NULL,
        "PacienteId" uuid NOT NULL,
        "Tipo" character varying(50) NOT NULL,
        "Nome" character varying(255) NOT NULL,
        "Url" character varying(500) NOT NULL,
        "Tamanho" bigint NOT NULL,
        "MetaData" text,
        "CriadoPorId" uuid,
        dupla_responsavel character varying(255),
        "CreatedAt" timestamp with time zone NOT NULL,
        "UpdatedAt" timestamp with time zone,
        CONSTRAINT "PK_anexos" PRIMARY KEY ("Id"),
        CONSTRAINT "FK_anexos_pacientes_PacienteId" FOREIGN KEY ("PacienteId") REFERENCES pacientes (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_anexos_usuarios_CriadoPorId" FOREIGN KEY ("CriadoPorId") REFERENCES usuarios (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE atestados (
        "Id" uuid NOT NULL,
        "PatientId" uuid NOT NULL,
        "DoctorId" uuid NOT NULL,
        "Content" text NOT NULL,
        "DaysOfRest" integer NOT NULL,
        "CID" character varying(10) NOT NULL,
        "ClinicId" uuid NOT NULL,
        dupla_responsavel character varying(255),
        "CreatedAt" timestamp with time zone NOT NULL,
        "UpdatedAt" timestamp with time zone,
        CONSTRAINT "PK_atestados" PRIMARY KEY ("Id"),
        CONSTRAINT "FK_atestados_pacientes_PatientId" FOREIGN KEY ("PatientId") REFERENCES pacientes (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_atestados_usuarios_DoctorId" FOREIGN KEY ("DoctorId") REFERENCES usuarios (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE evolucoes (
        id uuid NOT NULL,
        prontuario_id uuid NOT NULL,
        aluno_id uuid NOT NULL,
        professor_id uuid NOT NULL,
        clinica_id uuid NOT NULL,
        descricao text NOT NULL,
        assinatura_professor_digital text NOT NULL DEFAULT '',
        assinado_em timestamp with time zone,
        dupla_responsavel character varying(255),
        data_atendimento timestamp with time zone NOT NULL,
        atualizado_em timestamp with time zone,
        CONSTRAINT "PK_evolucoes" PRIMARY KEY (id),
        CONSTRAINT "FK_evolucoes_clinicas_clinica_id" FOREIGN KEY (clinica_id) REFERENCES clinicas (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_evolucoes_pacientes_prontuario_id" FOREIGN KEY (prontuario_id) REFERENCES pacientes (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_evolucoes_usuarios_aluno_id" FOREIGN KEY (aluno_id) REFERENCES usuarios (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_evolucoes_usuarios_professor_id" FOREIGN KEY (professor_id) REFERENCES usuarios (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE logs_auditoria (
        id uuid NOT NULL,
        usuario_id uuid,
        acao character varying(100) NOT NULL,
        recurso character varying(100),
        detalhes jsonb,
        ip_address character varying(45),
        user_agent text,
        data_hora timestamp with time zone NOT NULL DEFAULT (CURRENT_TIMESTAMP),
        CONSTRAINT "PK_logs_auditoria" PRIMARY KEY (id),
        CONSTRAINT "FK_logs_auditoria_usuarios_usuario_id" FOREIGN KEY (usuario_id) REFERENCES usuarios (id) ON DELETE SET NULL
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE notificacoes (
        id uuid NOT NULL,
        usuario_id uuid NOT NULL,
        titulo character varying(200) NOT NULL,
        mensagem character varying(2000) NOT NULL,
        lida boolean NOT NULL DEFAULT FALSE,
        tipo integer NOT NULL,
        entidade_relacionada_id character varying(100),
        criado_em timestamp with time zone NOT NULL,
        atualizado_em timestamp with time zone,
        CONSTRAINT "PK_notificacoes" PRIMARY KEY (id),
        CONSTRAINT "FK_notificacoes_usuarios_usuario_id" FOREIGN KEY (usuario_id) REFERENCES usuarios (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE receitas (
        "Id" uuid NOT NULL,
        "PatientId" uuid NOT NULL,
        "DoctorId" uuid NOT NULL,
        "Observations" character varying(1000),
        "Items" jsonb NOT NULL,
        "ClinicId" uuid NOT NULL,
        dupla_responsavel character varying(255),
        "CreatedAt" timestamp with time zone NOT NULL,
        "UpdatedAt" timestamp with time zone,
        CONSTRAINT "PK_receitas" PRIMARY KEY ("Id"),
        CONSTRAINT "FK_receitas_pacientes_PatientId" FOREIGN KEY ("PatientId") REFERENCES pacientes (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_receitas_usuarios_DoctorId" FOREIGN KEY ("DoctorId") REFERENCES usuarios (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE "TreatmentPlans" (
        "Id" uuid NOT NULL,
        "PatientId" uuid NOT NULL,
        "Description" text NOT NULL,
        "CreatedByUserId" uuid NOT NULL,
        "Status" integer NOT NULL,
        "ResponsiblePair" character varying(255),
        "CreatedAt" timestamp with time zone NOT NULL,
        "UpdatedAt" timestamp with time zone,
        CONSTRAINT "PK_TreatmentPlans" PRIMARY KEY ("Id"),
        CONSTRAINT "FK_TreatmentPlans_pacientes_PatientId" FOREIGN KEY ("PatientId") REFERENCES pacientes (id) ON DELETE RESTRICT,
        CONSTRAINT "FK_TreatmentPlans_usuarios_CreatedByUserId" FOREIGN KEY ("CreatedByUserId") REFERENCES usuarios (id) ON DELETE RESTRICT
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE "UserSessions" (
        "Id" uuid NOT NULL,
        "UserId" uuid NOT NULL,
        "Token" character varying(128) NOT NULL,
        "ExpiryDate" timestamp with time zone NOT NULL,
        "IsRevoked" boolean NOT NULL DEFAULT FALSE,
        "CreatedByIp" character varying(45) NOT NULL,
        "CreatedAt" timestamp with time zone NOT NULL,
        "UpdatedAt" timestamp with time zone,
        CONSTRAINT "PK_UserSessions" PRIMARY KEY ("Id"),
        CONSTRAINT "FK_UserSessions_usuarios_UserId" FOREIGN KEY ("UserId") REFERENCES usuarios (id) ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE TABLE "TreatmentItems" (
        "Id" uuid NOT NULL,
        "TreatmentPlanId" uuid NOT NULL,
        "ProcedureId" uuid NOT NULL,
        "ProcedureName" character varying(255) NOT NULL,
        "Value" numeric(12,2) NOT NULL,
        "ToothNumber" integer,
        "Observation" character varying(1000),
        "Status" integer NOT NULL,
        "CreatedAt" timestamp with time zone NOT NULL,
        "UpdatedAt" timestamp with time zone,
        CONSTRAINT "PK_TreatmentItems" PRIMARY KEY ("Id"),
        CONSTRAINT "FK_TreatmentItems_TreatmentPlans_TreatmentPlanId" FOREIGN KEY ("TreatmentPlanId") REFERENCES "TreatmentPlans" ("Id") ON DELETE CASCADE
    );
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_agendamentos_ClinicId" ON agendamentos ("ClinicId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_agendamentos_DoctorId" ON agendamentos ("DoctorId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_agendamentos_PatientId" ON agendamentos ("PatientId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_agendamentos_StartTime_EndTime" ON agendamentos ("StartTime", "EndTime");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_anamneses_criado_por_id" ON anamneses (criado_por_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE UNIQUE INDEX "IX_anamneses_paciente_id" ON anamneses (paciente_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_anexos_CriadoPorId" ON anexos ("CriadoPorId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_anexos_PacienteId" ON anexos ("PacienteId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_atestados_DoctorId" ON atestados ("DoctorId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_atestados_PatientId" ON atestados ("PatientId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_Attachments_PatientId" ON "Attachments" ("PatientId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_evolucoes_aluno_id" ON evolucoes (aluno_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_evolucoes_assinatura_professor_digital" ON evolucoes (assinatura_professor_digital);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_evolucoes_clinica_id" ON evolucoes (clinica_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_evolucoes_data_atendimento" ON evolucoes (data_atendimento);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_evolucoes_professor_id" ON evolucoes (professor_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_evolucoes_prontuario_id" ON evolucoes (prontuario_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_lista_espera_clinica_id_resolvido" ON lista_espera (clinica_id, resolvido);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_lista_espera_paciente_id" ON lista_espera (paciente_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_lista_espera_resolvido" ON lista_espera (resolvido);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_logs_auditoria_acao" ON logs_auditoria (acao);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_logs_auditoria_data_hora" ON logs_auditoria (data_hora);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_logs_auditoria_usuario_id" ON logs_auditoria (usuario_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_MedicalRecords_PatientId" ON "MedicalRecords" ("PatientId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_notificacoes_usuario_id_lida" ON notificacoes (usuario_id, lida);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE UNIQUE INDEX "IX_odontogramas_paciente_id" ON odontogramas (paciente_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE UNIQUE INDEX "IX_pacientes_codigo_prontuario" ON pacientes (codigo_prontuario) WHERE codigo_prontuario IS NOT NULL AND codigo_prontuario <> '';
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE UNIQUE INDEX "IX_pacientes_cpf" ON pacientes (cpf);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_pacientes_nome_completo" ON pacientes (nome_completo);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE UNIQUE INDEX "IX_pacientes_ordem_cadastro" ON pacientes (ordem_cadastro) WHERE ordem_cadastro > 0;
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_pacientes_ultima_modificacao" ON pacientes (ultima_modificacao);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_patient_change_logs_patient_id" ON patient_change_logs (patient_id);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_patient_change_logs_patient_id_timestamp" ON patient_change_logs (patient_id, timestamp);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_procedimentos_codigo" ON procedimentos (codigo);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE UNIQUE INDEX "IX_prontuario_fichas_paciente_id_tipo_versao" ON prontuario_fichas (paciente_id, tipo, versao);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_receitas_CreatedAt" ON receitas ("CreatedAt");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_receitas_DoctorId" ON receitas ("DoctorId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_receitas_PatientId" ON receitas ("PatientId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_TreatmentItems_TreatmentPlanId" ON "TreatmentItems" ("TreatmentPlanId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_TreatmentPlans_CreatedByUserId" ON "TreatmentPlans" ("CreatedByUserId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_TreatmentPlans_PatientId" ON "TreatmentPlans" ("PatientId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE UNIQUE INDEX "IX_UserSessions_Token" ON "UserSessions" ("Token");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_UserSessions_UserId" ON "UserSessions" ("UserId");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE INDEX "IX_UserSessions_UserId_IsRevoked_ExpiryDate" ON "UserSessions" ("UserId", "IsRevoked", "ExpiryDate");
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE UNIQUE INDEX "IX_usuarios_cpf" ON usuarios (cpf);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    CREATE UNIQUE INDEX "IX_usuarios_email" ON usuarios (email);
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219062306_ConsolidatedInitialSchema') THEN
    INSERT INTO "__EFMigrationsHistory" ("MigrationId", "ProductVersion")
    VALUES ('20261219062306_ConsolidatedInitialSchema', '9.0.0');
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219134629_FixUserSessionIsRevokedInsert') THEN
    ALTER TABLE "UserSessions" ALTER COLUMN "IsRevoked" DROP DEFAULT;
    END IF;
END $EF$;

DO $EF$
BEGIN
    IF NOT EXISTS(SELECT 1 FROM "__EFMigrationsHistory" WHERE "MigrationId" = '20261219134629_FixUserSessionIsRevokedInsert') THEN
    INSERT INTO "__EFMigrationsHistory" ("MigrationId", "ProductVersion")
    VALUES ('20261219134629_FixUserSessionIsRevokedInsert', '9.0.0');
    END IF;
END $EF$;
COMMIT;


-- Sequência atômica para ordem de cadastro de pacientes (MED-01)
CREATE SEQUENCE IF NOT EXISTS public.pacientes_ordem_cadastro_seq START WITH 1 INCREMENT BY 1;
