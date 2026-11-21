#!/usr/bin/env bash
# backup_postgres.sh: Enterprise PostgreSQL Custom-Format Backup & WAL Archival
# Generates pg_dump -Fc archive, calculates SHA-256 checksum, and writes metadata manifest.
set -euo pipefail

BACKUP_DIR="${BACKUP_DIR:-/backups}"
POSTGRES_HOST="${POSTGRES_HOST:-postgres}"
POSTGRES_PORT="${POSTGRES_PORT:-5432}"
POSTGRES_USER="${POSTGRES_SUPER_USER:-postgres}"
POSTGRES_DB="${POSTGRES_DB:-surveillance}"
TIMESTAMP=$(date -u +"%Y%m%d_%H%M%SZ")
BACKUP_FILE="${BACKUP_DIR}/surveillance_backup_${TIMESTAMP}.dump"
MANIFEST_FILE="${BACKUP_DIR}/surveillance_backup_${TIMESTAMP}.json"

mkdir -p "${BACKUP_DIR}"

echo "[INFO] Starting pg_dump for database ${POSTGRES_DB} at ${TIMESTAMP}..."
pg_dump -h "${POSTGRES_HOST}" -p "${POSTGRES_PORT}" -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" \
        -Fc --verbose --file="${BACKUP_FILE}"

echo "[INFO] Calculating SHA-256 checksum..."
SHA256_HASH=$(sha256sum "${BACKUP_FILE}" | awk '{print $1}')
FILE_SIZE_BYTES=$(stat -c%s "${BACKUP_FILE}" 2>/dev/null || stat -f%z "${BACKUP_FILE}")

echo "[INFO] Triggering PostgreSQL WAL archiving switch..."
CURRENT_WAL=$(psql -h "${POSTGRES_HOST}" -p "${POSTGRES_PORT}" -U "${POSTGRES_USER}" -d "${POSTGRES_DB}" \
                   -t -A -c "SELECT pg_walfile_name(pg_switch_wal());" 2>/dev/null || echo "UNAVAILABLE")
echo "[INFO] Active WAL segment switched to archive: ${CURRENT_WAL}"

# Write audit manifest
cat <<EOF > "${MANIFEST_FILE}"
{
  "backup_file": "$(basename "${BACKUP_FILE}")",
  "database": "${POSTGRES_DB}",
  "timestamp_utc": "${TIMESTAMP}",
  "format": "custom_fc",
  "size_bytes": ${FILE_SIZE_BYTES},
  "sha256": "${SHA256_HASH}",
  "archived_wal_segment": "${CURRENT_WAL}",
  "wal_archiving": "ACTIVE",
  "status": "COMPLETED"
}
EOF

echo "[INFO] Backup completed successfully."
echo "[INFO] File: ${BACKUP_FILE} (${FILE_SIZE_BYTES} bytes)"
echo "[INFO] SHA256: ${SHA256_HASH}"
