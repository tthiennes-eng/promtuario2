#!/usr/bin/env bash
# ==============================================================================
# SIGOdonto - Rotina de Backup Criptografado (PostgreSQL + Anexos Clínicos)
# ==============================================================================
# Requisitos: pg_dump, tar, gzip, openssl, sha256sum (opcional: aws cli para S3/MinIO)
#
# Variáveis de ambiente obrigatórias:
#   BACKUP_PASSPHRASE       - Chave secreta forte para criptografia AES-256-CBC (PBKDF2)
#   DATABASE_URL ou PGHOST/PGPORT/PGDATABASE/PGUSER/PGPASSWORD
#
# Variáveis opcionais:
#   BACKUP_DIR              - Diretório de destino local (padrão: /var/backups/sigodonto)
#   UPLOADS_DIR             - Diretório local de anexos (padrão: ./backend/DentalClinic.Api/wwwroot/uploads)
#   RETENTION_DAYS          - Dias de retenção local (padrão: 30)
#   S3_BACKUP_BUCKET        - Bucket S3/MinIO de destino offsite (ex: s3://sigodonto-backups/prod)
#   S3_ENDPOINT_URL         - Endpoint customizado (MinIO / R2 / DigitalOcean Spaces)
# ==============================================================================
set -euo pipefail
umask 077

if [[ -z "${BACKUP_PASSPHRASE:-}" ]]; then
  echo "[ERRO] A variável de ambiente BACKUP_PASSPHRASE é obrigatória para criptografar o backup." >&2
  exit 1
fi

if [[ ${#BACKUP_PASSPHRASE} -lt 16 ]]; then
  echo "[ERRO] BACKUP_PASSPHRASE deve ter pelo menos 16 caracteres." >&2
  exit 1
fi

BACKUP_DIR="${BACKUP_DIR:-/var/backups/sigodonto}"
UPLOADS_DIR="${UPLOADS_DIR:-./backend/DentalClinic.Api/wwwroot/uploads}"
RETENTION_DAYS="${RETENTION_DAYS:-30}"
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
BACKUP_NAME="sigodonto_backup_${TIMESTAMP}"

mkdir -p "${BACKUP_DIR}"
WORK_DIR="$(mktemp -d "${BACKUP_DIR}/.work_${TIMESTAMP}_XXXXXX")"

cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

echo "[$(date -u +%FT%TZ)] Iniciando backup criptografado SIGOdonto (${BACKUP_NAME})..."

# 1. Dump lógico do PostgreSQL em formato customizado comprimido
DB_DUMP_FILE="${WORK_DIR}/database.dump"
if [[ -n "${DATABASE_URL:-}" ]]; then
  pg_dump --format=custom --compress=6 --no-owner --no-privileges --dbname="${DATABASE_URL}" --file="${DB_DUMP_FILE}"
else
  : "${PGHOST:?Defina DATABASE_URL ou PGHOST/PGDATABASE/PGUSER/PGPASSWORD}"
  : "${PGDATABASE:?Defina PGDATABASE}"
  : "${PGUSER:?Defina PGUSER}"
  pg_dump --format=custom --compress=6 --no-owner --no-privileges --file="${DB_DUMP_FILE}"
fi

# 2. Arquivamento dos anexos clínicos locais (quando Storage:Provider = Local)
UPLOADS_TAR="${WORK_DIR}/uploads.tar.gz"
if [[ -d "${UPLOADS_DIR}" ]]; then
  tar -czf "${UPLOADS_TAR}" -C "${UPLOADS_DIR}" .
else
  echo "[AVISO] Diretório de anexos '${UPLOADS_DIR}' não encontrado; gerando manifesto vazio (storage S3/MinIO ou sem anexos)."
  mkdir -p "${WORK_DIR}/empty_uploads"
  tar -czf "${UPLOADS_TAR}" -C "${WORK_DIR}/empty_uploads" .
fi

compute_sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | awk '{print $1}'
  elif command -v shasum >/dev/null 2>&1; then
    shasum -a 256 "$1" | awk '{print $1}'
  else
    echo "[ERRO] Nem 'sha256sum' nem 'shasum' estão disponíveis no sistema." >&2
    exit 1
  fi
}

# 3. Manifesto com metadados de integridade
cat > "${WORK_DIR}/manifest.json" <<EOF
{
  "application": "SIGOdonto",
  "backupName": "${BACKUP_NAME}",
  "createdAtUtc": "$(date -u +%FT%TZ)",
  "hostname": "$(hostname -f 2>/dev/null || hostname)",
  "databaseSha256": "$(compute_sha256 "${DB_DUMP_FILE}")",
  "uploadsSha256": "$(compute_sha256 "${UPLOADS_TAR}")"
}
EOF

# 4. Empacotamento + Criptografia AES-256-CBC com PBKDF2 (200.000 iterações)
ARCHIVE_ENC="${BACKUP_DIR}/${BACKUP_NAME}.tar.enc"
CHECKSUM_FILE="${ARCHIVE_ENC}.sha256"

tar -cf - -C "${WORK_DIR}" database.dump uploads.tar.gz manifest.json \
  | openssl enc -aes-256-cbc -salt -pbkdf2 -iter 200000 -pass env:BACKUP_PASSPHRASE -out "${ARCHIVE_ENC}"

printf '%s  %s\n' "$(compute_sha256 "${ARCHIVE_ENC}")" "$(basename "${ARCHIVE_ENC}")" > "${CHECKSUM_FILE}"
chmod 600 "${ARCHIVE_ENC}" "${CHECKSUM_FILE}"

echo "[$(date -u +%FT%TZ)] Backup local gerado: ${ARCHIVE_ENC} ($(du -h "${ARCHIVE_ENC}" | awk '{print $1}'))"

# 5. Envio offsite opcional para S3/MinIO
if [[ -n "${S3_BACKUP_BUCKET:-}" ]]; then
  if ! command -v aws >/dev/null 2>&1; then
    echo "[ERRO] S3_BACKUP_BUCKET configurado, mas 'aws' CLI não está instalado." >&2
    exit 1
  fi
  AWS_ARGS=()
  if [[ -n "${S3_ENDPOINT_URL:-}" ]]; then
    AWS_ARGS+=(--endpoint-url "${S3_ENDPOINT_URL}")
  fi
  S3_TARGET="${S3_BACKUP_BUCKET%/}/${BACKUP_NAME}.tar.enc"
  echo "[$(date -u +%FT%TZ)] Enviando backup criptografado para ${S3_TARGET}..."
  aws "${AWS_ARGS[@]}" s3 cp "${ARCHIVE_ENC}" "${S3_TARGET}"
  aws "${AWS_ARGS[@]}" s3 cp "${CHECKSUM_FILE}" "${S3_TARGET}.sha256"
fi

# 6. Rotação de backups antigos conforme retenção configurada
if [[ "${RETENTION_DAYS}" =~ ^[0-9]+$ ]] && [[ "${RETENTION_DAYS}" -gt 0 ]]; then
  echo "[$(date -u +%FT%TZ)] Removendo backups locais com mais de ${RETENTION_DAYS} dias..."
  find "${BACKUP_DIR}" -maxdepth 1 -type f \( -name "sigodonto_backup_*.tar.enc" -o -name "sigodonto_backup_*.tar.enc.sha256" \) -mtime "+${RETENTION_DAYS}" -delete
fi

echo "[$(date -u +%FT%TZ)] Backup concluído com sucesso."
