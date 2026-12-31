#!/usr/bin/env bash
# ==============================================================================
# SIGOdonto - Restauração Segura de Backup Criptografado
# ==============================================================================
# Uso:
#   BACKUP_PASSPHRASE="..." DATABASE_URL="postgres://..." \
#     ./scripts/restore_sigodonto.sh /var/backups/sigodonto/sigodonto_backup_YYYYMMDDTHHMMSSZ.tar.enc
#
# Opções:
#   VERIFY_ONLY=1   - Apenas valida integridade (SHA-256 + descriptografia + manifesto) sem alterar banco/anexos
#   UPLOADS_DIR     - Diretório de destino para restauração de anexos locais
# ==============================================================================
set -euo pipefail
umask 077

if [[ $# -lt 1 ]]; then
  echo "Uso: $0 <caminho_arquivo_backup.tar.enc>" >&2
  exit 1
fi

ARCHIVE_ENC="$1"
if [[ ! -f "${ARCHIVE_ENC}" ]]; then
  echo "[ERRO] Arquivo de backup não encontrado: ${ARCHIVE_ENC}" >&2
  exit 1
fi

if [[ -z "${BACKUP_PASSPHRASE:-}" ]]; then
  echo "[ERRO] A variável de ambiente BACKUP_PASSPHRASE é obrigatória." >&2
  exit 1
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

CHECKSUM_FILE="${ARCHIVE_ENC}.sha256"
if [[ -f "${CHECKSUM_FILE}" ]]; then
  echo "[1/4] Verificando integridade SHA-256..."
  EXPECTED_SHA="$(awk 'NR==1 {print $1}' "${CHECKSUM_FILE}")"
  ACTUAL_SHA="$(compute_sha256 "${ARCHIVE_ENC}")"
  if [[ -z "${EXPECTED_SHA}" || "${EXPECTED_SHA}" != "${ACTUAL_SHA}" ]]; then
    echo "[ERRO] Falha na verificação SHA-256! Esperado: ${EXPECTED_SHA}, obtido: ${ACTUAL_SHA}" >&2
    exit 1
  fi
  echo "[OK] Checksum SHA-256 validado (${ACTUAL_SHA})."
else
  echo "[AVISO] Arquivo ${CHECKSUM_FILE} não encontrado; prosseguindo sem verificação externa de checksum."
fi

WORK_DIR="$(mktemp -d)"
cleanup() {
  rm -rf "${WORK_DIR}"
}
trap cleanup EXIT

echo "[2/4] Descriptografando e extraindo pacote de backup..."
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass env:BACKUP_PASSPHRASE -in "${ARCHIVE_ENC}" \
  | tar -xf - -C "${WORK_DIR}"

if [[ ! -f "${WORK_DIR}/database.dump" || ! -f "${WORK_DIR}/uploads.tar.gz" ]]; then
  echo "[ERRO] Pacote de backup inválido ou incompleto." >&2
  exit 1
fi

if [[ -f "${WORK_DIR}/manifest.json" ]]; then
  echo "Manifesto do backup:"
  cat "${WORK_DIR}/manifest.json"

  EXPECTED_DB_SHA="$(sed -n 's/.*"databaseSha256"[[:space:]]*:[[:space:]]*"\([0-9a-fA-F]\{64\}\)".*/\1/p' "${WORK_DIR}/manifest.json" | head -n 1)"
  EXPECTED_UPLOADS_SHA="$(sed -n 's/.*"uploadsSha256"[[:space:]]*:[[:space:]]*"\([0-9a-fA-F]\{64\}\)".*/\1/p' "${WORK_DIR}/manifest.json" | head -n 1)"

  if [[ -n "${EXPECTED_DB_SHA}" ]]; then
    ACTUAL_DB_SHA="$(compute_sha256 "${WORK_DIR}/database.dump")"
    if [[ "${EXPECTED_DB_SHA}" != "${ACTUAL_DB_SHA}" ]]; then
      echo "[ERRO] Divergência de SHA-256 em database.dump! Esperado: ${EXPECTED_DB_SHA}, obtido: ${ACTUAL_DB_SHA}" >&2
      exit 1
    fi
    echo "[OK] SHA-256 de database.dump validado (${ACTUAL_DB_SHA})."
  fi

  if [[ -n "${EXPECTED_UPLOADS_SHA}" ]]; then
    ACTUAL_UPLOADS_SHA="$(compute_sha256 "${WORK_DIR}/uploads.tar.gz")"
    if [[ "${EXPECTED_UPLOADS_SHA}" != "${ACTUAL_UPLOADS_SHA}" ]]; then
      echo "[ERRO] Divergência de SHA-256 em uploads.tar.gz! Esperado: ${EXPECTED_UPLOADS_SHA}, obtido: ${ACTUAL_UPLOADS_SHA}" >&2
      exit 1
    fi
    echo "[OK] SHA-256 de uploads.tar.gz validado (${ACTUAL_UPLOADS_SHA})."
  fi
fi

if [[ "${VERIFY_ONLY:-0}" == "1" ]]; then
  echo "[OK] VERIFY_ONLY=1: integridade e descriptografia validadas com sucesso."
  exit 0
fi

echo "[3/4] Restaurando banco PostgreSQL..."
if [[ -n "${DATABASE_URL:-}" ]]; then
  pg_restore --clean --if-exists --no-owner --no-privileges --dbname="${DATABASE_URL}" "${WORK_DIR}/database.dump"
else
  : "${PGHOST:?Defina DATABASE_URL ou PGHOST/PGDATABASE/PGUSER/PGPASSWORD}"
  : "${PGDATABASE:?Defina PGDATABASE}"
  : "${PGUSER:?Defina PGUSER}"
  pg_restore --clean --if-exists --no-owner --no-privileges --dbname="${PGDATABASE}" "${WORK_DIR}/database.dump"
fi

if [[ -n "${UPLOADS_DIR:-}" ]]; then
  echo "[4/4] Restaurando anexos em ${UPLOADS_DIR}..."
  mkdir -p "${UPLOADS_DIR}"
  tar -xzf "${WORK_DIR}/uploads.tar.gz" -C "${UPLOADS_DIR}"
else
  echo "[4/4] UPLOADS_DIR não definido; restauração de anexos locais ignorada."
fi

echo "[OK] Restauração do SIGOdonto concluída com sucesso."
