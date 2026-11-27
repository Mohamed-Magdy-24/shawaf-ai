#!/bin/sh
# Restore or check a backup made by backup-loop.sh.
#   restore.sh verify FILE    restore into a scratch database, count rows, drop it (changes nothing real)
#   restore.sh restore FILE   replace the live database with the dump (stop edged and the worker first)
# The dump is checked against its .sha256 file before anything is touched.
set -eu
MODE="${1:-}"; FILE="${2:-}"
DB="${PGDATABASE:-surveillance}"
[ -n "$MODE" ] && [ -f "$FILE" ] || { echo "usage: restore.sh verify|restore /backups/FILE.dump"; exit 2; }
if [ -f "$FILE.sha256" ]; then
	(cd "$(dirname "$FILE")" && sha256sum -c "$(basename "$FILE").sha256") || { echo "checksum mismatch, not restoring"; exit 1; }
elif [ "$MODE" = "restore" ] && [ "${ALLOW_UNVERIFIED_BACKUP:-}" != "1" ]; then
	echo "no .sha256 file next to the dump, refusing to replace the live database (set ALLOW_UNVERIFIED_BACKUP=1 to override)"
	exit 1
else
	echo "warning: no .sha256 file next to the dump"
fi
pg_restore --list "$FILE" >/dev/null || { echo "dump is not readable"; exit 1; }
counts() {
	psql -d "$1" -tA -c "SELECT 'sites='||(SELECT count(*) FROM sites)||' cameras='||(SELECT count(*) FROM cameras)||' employees='||(SELECT count(*) FROM employees)||' violations='||(SELECT count(*) FROM violations)||' operators='||(SELECT count(*) FROM operators)"
}
case "$MODE" in
verify)
	SCRATCH="restore_check_$$"
	psql -d postgres -qc "CREATE DATABASE $SCRATCH"
	trap 'psql -d postgres -qc "DROP DATABASE IF EXISTS $SCRATCH" >/dev/null 2>&1' EXIT
	pg_restore --single-transaction --exit-on-error -d "$SCRATCH" "$FILE"
	echo "restored copy:  $(counts "$SCRATCH")"
	echo "live database:  $(counts "$DB")"
	echo "verify ok: the backup restores cleanly"
	;;
restore)
	psql -d postgres -qc "SELECT pg_terminate_backend(pid) FROM pg_stat_activity WHERE datname='$DB' AND pid<>pg_backend_pid()" >/dev/null
	pg_restore --clean --if-exists --single-transaction --exit-on-error -d "$DB" "$FILE"
	echo "restored: $(counts "$DB")"
	;;
*) echo "mode must be verify or restore"; exit 2 ;;
esac
