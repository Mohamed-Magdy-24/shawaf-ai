#!/usr/bin/env bash
# ==============================================================================
# archive_wal.sh: Enterprise PostgreSQL Write-Ahead Log (WAL) Archiving Script
# Governing: ORDER 3 (Production Hardening), docs/operations/PRODUCTION_READINESS_PLAN.md Section 4.1
#
# Supports:
# 1. PostgreSQL archive_command invocation:
#    archive_command = '/scripts/archive_wal.sh %p %f [/target/archive/dir]'
# 2. Continuous WAL stream reception via pg_receivewal:
#    /scripts/archive_wal.sh --receivewal [/target/archive/dir]
# 3. Retention pruning of expired WAL segments (default 30 days):
#    /scripts/archive_wal.sh --prune [keep_days] [/target/archive/dir]
# 4. Archival health & capacity status audit:
#    /scripts/archive_wal.sh --status [/target/archive/dir]
# ==============================================================================
set -euo pipefail

WAL_ARCHIVE_DIR="${WAL_ARCHIVE_DIR:-/backups/wal}"
POSTGRES_HOST="${POSTGRES_HOST:-postgres}"
POSTGRES_PORT="${POSTGRES_PORT:-5432}"
POSTGRES_USER="${POSTGRES_SUPER_USER:-postgres}"

# Helper: Log with UTC timestamp
log() {
    echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] [WAL-ARCHIVE] $*"
}

# Mode 1: Status audit
if [ "${1:-}" = "--status" ]; then
    TARGET_DIR="${2:-${WAL_ARCHIVE_DIR}}"
    if [ ! -d "${TARGET_DIR}" ]; then
        log "[STATUS] Archive directory does not exist: ${TARGET_DIR}"
        exit 0
    fi
    WAL_COUNT=$(find "${TARGET_DIR}" -type f -name "[0-9A-F]*" ! -name "*.sha256" 2>/dev/null | wc -l || echo 0)
    TOTAL_SIZE=$(du -sh "${TARGET_DIR}" 2>/dev/null | awk '{print $1}' || echo "0B")
    log "[STATUS] Archive Directory: ${TARGET_DIR} | Total Segments: ${WAL_COUNT} | Disk Usage: ${TOTAL_SIZE}"
    exit 0
fi

# Mode 2: Prune old WAL segments
if [ "${1:-}" = "--prune" ]; then
    KEEP_DAYS="${2:-30}"
    TARGET_DIR="${3:-${WAL_ARCHIVE_DIR}}"
    log "[PRUNE] Purging WAL segments older than ${KEEP_DAYS} days from ${TARGET_DIR}..."
    if [ -d "${TARGET_DIR}" ]; then
        find "${TARGET_DIR}" -type f -mtime "+${KEEP_DAYS}" -exec rm -f {} +
        log "[PRUNE] Purge completed successfully."
    else
        log "[PRUNE] Target directory does not exist: ${TARGET_DIR}"
    fi
    exit 0
fi

# Mode 3: Continuous streaming via pg_receivewal
if [ "${1:-}" = "--receivewal" ]; then
    TARGET_DIR="${2:-${WAL_ARCHIVE_DIR}}"
    mkdir -p "${TARGET_DIR}"
    log "[RECEIVEWAL] Starting pg_receivewal streaming to ${TARGET_DIR} from ${POSTGRES_HOST}:${POSTGRES_PORT}..."
    exec pg_receivewal -h "${POSTGRES_HOST}" -p "${POSTGRES_PORT}" -U "${POSTGRES_USER}" \
                       -D "${TARGET_DIR}" --synchronous --verbose
fi

# Mode 4: Invoked by PostgreSQL archive_command (%p %f)
if [ $# -lt 2 ]; then
    echo "Usage:"
    echo "  archive_command mode:  $0 <wal_source_path> <wal_filename> [archive_dir]"
    echo "  Stream daemon mode:    $0 --receivewal [archive_dir]"
    echo "  Prune retention mode:  $0 --prune [keep_days] [archive_dir]"
    echo "  Status report mode:    $0 --status [archive_dir]"
    exit 1
fi

WAL_SOURCE="$1"
WAL_NAME="$2"
TARGET_DIR="${3:-${WAL_ARCHIVE_DIR}}"

if [ ! -f "${WAL_SOURCE}" ]; then
    log "[ERROR] Source WAL segment not found: ${WAL_SOURCE}"
    exit 1
fi

mkdir -p "${TARGET_DIR}"
DEST_TMP="${TARGET_DIR}/${WAL_NAME}.tmp.$$"
DEST_FINAL="${TARGET_DIR}/${WAL_NAME}"
DEST_SHA="${TARGET_DIR}/${WAL_NAME}.sha256"

# Atomic copy to prevent corrupted half-written WAL segments
cp "${WAL_SOURCE}" "${DEST_TMP}"
sync "${DEST_TMP}" 2>/dev/null || true
mv -f "${DEST_TMP}" "${DEST_FINAL}"

# Compute SHA-256 integrity hash
SHA256_HASH=$(sha256sum "${DEST_FINAL}" | awk '{print $1}')
echo "${SHA256_HASH}  ${WAL_NAME}" > "${DEST_SHA}"

# Audit log entry
AUDIT_LOG="${TARGET_DIR}/wal_archive_audit.log"
echo "[$(date -u +"%Y-%m-%dT%H:%M:%SZ")] ARCHIVED segment=${WAL_NAME} sha256=${SHA256_HASH}" >> "${AUDIT_LOG}"

log "[INFO] Successfully archived WAL segment ${WAL_NAME} (SHA256: ${SHA256_HASH})"
exit 0
