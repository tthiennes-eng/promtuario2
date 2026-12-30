# SIGOdonto — Sistema de Gestão de Clínicas Escola Odontológicas

Sistema completo para gerenciamento de clínicas-escola odontológicas, com prontuário eletrônico integrado, agenda multi-clínica, gestão acadêmica (semestres, duplas e produção), conformidade LGPD e suporte a operação híbrida (**Offline-First em Desktop** e **Online-Only em dispositivos móveis**).

---

## Arquitetura e Tecnologias

### Frontend (Flutter — raiz do repositório)
- **Framework**: Flutter 3.x (Material 3 — Desktop Linux/macOS/Windows, Android, iOS e Web)
- **Estado**: Flutter Riverpod
- **Navegação**: GoRouter
- **Persistência Local (Desktop)**: Drift (SQLite) com WAL mode, migrações estritamente incrementais/não destrutivas, backup físico pré-migração (`chmod 600` em POSIX) e verificação de integridade (`PRAGMA quick_check`)
- **Rede & Tempo Real**: Dio (JWT + Refresh automático) e SignalR (`/hubs/clinic`)
- **Segurança Local**: Flutter Secure Storage (tokens) e `OfflinePolicy` (purga artefatos locais em Android/iOS para impedir armazenamento de PHI em dispositivos móveis)

### Backend (ASP.NET Core — `backend/`)
- **Runtime**: .NET 9 (ASP.NET Core Web API)
- **ORM & Banco**: Entity Framework Core 9 + PostgreSQL (`Npgsql`)
- **Autenticação & Sessões**: JWT Bearer + Refresh Token Rotation com validação em tempo real de usuário ativo, perfis e revogação de sessão (`UserSessions`), BCrypt e troca obrigatória de senha (`MustChangePassword`)
- **Concorrência Multi-Instância**: Travas híbridas (`SemaphoreSlim` local + `pg_advisory_lock` distribuído no PostgreSQL com chaves determinísticas SHA-256/UTC) e constraint parcial `EXCLUDE USING gist` em `public.agendamentos`
- **Auditoria Resiliente (LGPD)**: `ResilientAuditService` com retentativas controladas, idempotência por chave primária, Outbox durável em disco (JSONL `0600`) com reenvio automático em background (`AuditOutboxBackgroundService`) e Health Check dedicado
- **Escala Horizontal (Opcional)**: Redis para rate limiting distribuído (com disjuntor/circuit breaker, fallback conservador por réplica e opção `FailClosedOnSensitiveAuth`) e backplane SignalR
- **Armazenamento de Anexos**: Abstração `IStorageService` com suporte a disco local (`LocalStorageService`) ou S3/MinIO (`S3CompatibleStorageService`)
- **Observabilidade**: Logs estruturados em JSON via Serilog com `RequestId` (`X-Request-Id`), mascaramento de PII (`PiiMasker`) e endpoints `/health/live` e `/health/ready`

---

## Estrutura Real do Repositório

```text
promtuario2/
├── backend/
│   ├── DentalClinic.sln
│   ├── DentalClinic.Core/            # Entidades de domínio, Value Objects, interfaces, DTOs, serviços de aplicação e PiiMasker
│   ├── DentalClinic.Infrastructure/  # ApplicationDbContext, configurações EF, Migrations, repositórios, segurança (JWT/BCrypt) e Storage (Local/S3)
│   ├── DentalClinic.Api/             # Controllers, Middlewares (HTTPS/SecurityHeaders, Correlation, Exception), Filters (Audit), Hubs SignalR e Infraestrutura (Locks, Redis, Outbox, HealthChecks)
│   └── DentalClinic.Tests/           # Suíte automatizada xUnit (domínio, segurança, concorrência, auditoria, Redis, paginação e regressões)
├── lib/
│   ├── core/                         # database (Drift/SQLite), network (Dio/SignalR), router, security (OfflinePolicy/Storage), providers, theme, utils, widgets
│   └── features/                     # Módulos funcionais: academic, agenda, audit, auth, dashboard, notifications, patients, procedures, prontuario, reports, settings, users
├── test/                             # Suíte automatizada Flutter (unit, widget, sincronização e migrações SQLite)
├── scripts/                          # Rotinas de backup criptografado (backup_sigodonto.sh) e restauração (restore_sigodonto.sh)
└── .github/workflows/                # Pipeline CI (ci.yml) e build macOS (build-macos.yml)
```

---

## Sincronização Offline e Política por Plataforma

- **Desktop (Linux / macOS / Windows)**: Opera em modo **Offline-First**. Os registros clínicos locais (pacientes, agendamentos, fila de espera, odontogramas, anamneses, evoluções, planos de tratamento, anexos e auditoria local) ficam em `db.sqlite` sob `AppDatabase` (Drift).
  - Atualizações de schema executam migrações estritamente incrementais (sem `DROP TABLE` destrutivo), criam backup preventivo `.bak` com permissão `0600` (mantendo os 3 mais recentes), validam `PRAGMA quick_check` antes/depois e preservam todos os registros com `isSynced = false`.
  - A sincronização incremental usa endpoints paginados com ordenação determinística (`LastModifiedAt`, `Id`) e reconciliação por ID.
- **Mobile (Android / iOS)**: Opera em modo **Online-Only** (`OfflinePolicy`). O banco SQLite em disco não é persistido e eventuais artefatos locais são removidos para conformidade LGPD.

---

## Segurança, RBAC, HTTPS e Privacidade (LGPD)

### Perfis de Acesso (RBAC)
1. **Admin**: Gestão completa do sistema, usuários, clínicas, auditoria, prontuários e exportação de documentos clínicos.
2. **Coordenador**: Gestão acadêmica (semestres, duplas, produção), relatórios, agenda, prontuários e exportação de documentos clínicos.
3. **Professor**: Supervisão clínica, assinatura de evoluções/planos de tratamento, visualização de prontuários e agenda.
4. **Aluno**: Acesso estrito horizontal aos próprios pacientes/agendamentos (e aos da dupla acadêmica ativa), registro clínico sob supervisão e fila de chegada aberta para assunção atômica.
5. **Secretaria** / **Recepcionista**: Cadastro administrativo de pacientes, gestão de agenda, registro de chegada e fila de espera (sem acesso às fichas clínicas/prontuário).

### HTTPS, Proxy Reverso e Logs
- **Desenvolvimento (`ASPNETCORE_ENVIRONMENT=Development`)**: Preserva acesso HTTP local na porta `5000` (`http://0.0.0.0:5000`) e Swagger em `/swagger`.
- **Produção**:
  - `ProductionHttpsAndSecurityHeadersMiddleware` exige HTTPS (`Security:EnforceHttpsInProduction = true`), ativa HSTS (`Security:EnableHsts = true`) e adiciona `X-Content-Type-Options: nosniff`, `X-Frame-Options: DENY` e `Referrer-Policy: no-referrer`.
  - Probes internos `/health/live` e `/health/ready` permanecem acessíveis para orquestradores.
  - Em arquiteturas com terminação TLS em proxy reverso (Nginx/Traefik/Caddy/Cloud LB), configure explicitamente `ForwardedHeaders:KnownProxies` (IPs) e/ou `ForwardedHeaders:KnownNetworks` (CIDRs, ex.: `172.16.0.0/12`). Cabeçalhos `X-Forwarded-*` de origens não confiáveis são ignorados.
- **Privacidade de Logs**: Endereços de e-mail em logs operacionais, chaves de rate-limit e auditoria de autenticação são mascarados (`jo***@dominio.edu.br`) e correlacionados via fingerprint determinístico SHA-256 (`fp:...`), sem expor senhas, tokens ou PII em texto claro.

---

## Configuração Rápida

### Pré-requisitos
- **.NET 9 SDK** (ou superior com suporte ao target `net9.0`)
- **Flutter SDK** (3.x estável)
- **PostgreSQL 15+** (com extensão `btree_gist` recomendada para a constraint de exclusão de agendamentos)
- **Redis** (opcional — recomendado para implantações com múltiplas réplicas da API)

### 1. Variáveis Principais do Backend (`backend/DentalClinic.Api/appsettings.json` ou Env Vars)
- `ConnectionStrings:DefaultConnection` (ou `CONNECTION_STRING`): string de conexão PostgreSQL
- `Jwt:Key`: segredo HMAC com mínimo de 32 caracteres (obrigatório fora de Development)
- `Storage:Provider`: `Local` (padrão) ou `S3`/`MinIO` (com `Storage:S3:*`)
- `Redis:ConnectionString`: opcional; habilita rate limiting distribuído e backplane SignalR
  - `Redis:EstimatedReplicas` (padrão `2`), `Redis:CircuitBreakSeconds` (padrão `30`), `Redis:FailureThreshold` (padrão `3`), `Redis:FailClosedOnSensitiveAuth` (padrão `false`)
- `Audit:OutboxPath` e `Audit:OutboxFlushIntervalSeconds` (padrão `15`)
- `ForwardedHeaders:KnownProxies` / `ForwardedHeaders:KnownNetworks`
- `Security:EnforceHttpsInProduction`, `Security:EnableHsts`, `Security:RedirectHttpGetToHttps`

### 2. Executar o Backend
```bash
# Compilar solução
dotnet build backend/DentalClinic.sln

# Executar API (aplica migrations e bootstrap idempotente automaticamente na inicialização)
dotnet run --project backend/DentalClinic.Api/DentalClinic.Api.csproj
```

### 3. Executar o Frontend (Flutter)
```bash
# Instalar dependências
flutter pub get

# (Se alterar tabelas Drift/Freezed/Riverpod) gerar código
dart run build_runner build --delete-conflicting-outputs

# Executar aplicativo
flutter run
```

### 4. Executar Testes Automatizados e Análise Estática
```bash
# Backend (.NET)
dotnet test backend/DentalClinic.Tests/DentalClinic.Tests.csproj

# Frontend (Flutter)
flutter analyze --no-fatal-infos
flutter test
```

### 5. Health Checks & Backup
- **Liveness**: `GET /health/live`
- **Readiness**: `GET /health/ready` (verifica `postgresql`, `storage`, `audit` e, quando configurado, `redis`)
- **Backup/Restore**: utilize `scripts/backup_sigodonto.sh` e `scripts/restore_sigodonto.sh` para rotinas criptografadas do PostgreSQL e anexos.

---

## Licença
Projeto de uso institucional.
