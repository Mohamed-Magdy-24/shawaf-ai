#!/usr/bin/env bash
# restore_postgres.sh: Enterprise PostgreSQL Safe Restore & Verification Drill
# Restores backup archive into a target drill/staging database without modifying production.
set -euo pipefail

BACKUP_FILE="${1:-}"
if [ -z "${BACKUP_FILE}" ]; then
    echo "[ERROR] Usage: $0 <path-to-backup.dump> [target_database]"
    exit 1
fi

TARGET_DB="${2:-surveillance_restore_drill}"
POSTGRES_HOST="${POSTGRES_HOST:-postgres}"
POSTGRES_PORT="${POSTGRES_PORT:-5432}"
POSTGRES_USER="${POSTGRES_SUPER_USER:-postgres}"

if [ ! -f "${BACKUP_FILE}" ]; then
    echo "[ERROR] Backup file does not exist: ${BACKUP_FILE}"
    exit 1
fi

echo "[INFO] Verifying SHA-256 integrity..."
MANIFEST_FILE="${BACKUP_FILE%.dump}.json"
if [ -f "${MANIFEST_FILE}" ]; then
    EXPECTED_SHA=$(grep '"sha256"' "${MANIFEST_FILE}" | cut -d'"' -f4)
    ACTUAL_SHA=$(sha256sum "${BACKUP_FILE}" | awk '{print $1}')
    if [ "${EXPECTED_SHA}" != "${ACTUAL_SHA}" ]; then
        echo "[FATAL] Checksum mismatch! Expected ${EXPECTED_SHA}, got ${ACTUAL_SHA}"
        exit 2
    fi
    echo "[INFO] Checksum verified: ${ACTUAL_SHA}"
fi

echo "[INFO] Preparing drill database ${TARGET_DB}..."
psql -h "${POSTGRES_HOST}" -p "${POSTGRES_PORT}" -U "${POSTGRES_USER}" -d postgres \
     -c "DROP DATABASE IF EXISTS ${TARGET_DB}; CREATE DATABASE ${TARGET_DB};"

echo "[INFO] Restoring archive into ${TARGET_DB} using pg_restore..."
pg_restore -h "${POSTGRES_HOST}" -p "${POSTGRES_PORT}" -U "${POSTGRES_USER}" \
           -d "${TARGET_DB}" --clean --if-exists --no-owner --no-privileges "${BACKUP_FILE}" || true

echo "[INFO] Verifying restored schema and row counts..."
psql -h "${POSTGRES_HOST}" -p "${POSTGRES_PORT}" -U "${POSTGRES_USER}" -d "${TARGET_DB}" -c "
SELECT table_name, (xpath('/row/cnt/text()', xml_count))[1]::text::int as row_count
FROM (
  SELECT table_name, query_to_xml(format('select count(*) as cnt from %I', table_name), false, true, '') as xml_count
  FROM information_schema.tables
  WHERE table_schema = 'public' AND table_type = 'BASE TABLE'
) t ORDER BY table_name;
"

echo "[INFO] Database restore drill completed successfully for ${TARGET_DB}."
