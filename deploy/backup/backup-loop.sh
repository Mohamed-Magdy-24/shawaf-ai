#!/bin/sh
# Automatic PostgreSQL backups. Runs inside the backup container for as long as the stack runs.
#   backup-loop.sh        wait, then back up every BACKUP_EVERY_HOURS hours
#   backup-loop.sh once   back up now and exit
# Each dump is checked with pg_restore --list before it is kept, and gets a .sha256 file.
# Only the newest BACKUP_KEEP dumps are kept. Dumps hold the encrypted photos but NOT the
# encryption key (EDGED_ENCRYPTION_KEY in .env). Keep that key somewhere else, or the photos
# and saved camera passwords in a restored database cannot be opened.
set -u
DIR="${BACKUP_DIR:-/backups}"
KEEP="${BACKUP_KEEP:-14}"
EVERY="${BACKUP_EVERY_HOURS:-24}"
FIRST="${BACKUP_FIRST_DELAY_SECONDS:-120}"
DB="${PGDATABASE:-surveillance}"

one() {
	ts=$(date -u +%Y%m%d_%H%M%SZ)
	f="$DIR/shawaf_${ts}.dump"
	if ! pg_dump -Fc -d "$DB" -f "$f.partial"; then
		echo "[backup] FAILED: pg_dump did not finish"
		rm -f "$f.partial"
		return 1
	fi
	if ! pg_restore --list "$f.partial" >/dev/null 2>&1; then
		echo "[backup] FAILED: the dump is not readable, discarded"
		rm -f "$f.partial"
		return 1
	fi
	mv "$f.partial" "$f"
	(cd "$DIR" && sha256sum "$(basename "$f")" > "$(basename "$f").sha256")
	echo "[backup] ok: $(basename "$f") $(wc -c < "$f") bytes"
	ls -1t "$DIR"/shawaf_*.dump 2>/dev/null | tail -n +$((KEEP + 1)) | while read -r old; do
		rm -f "$old" "$old.sha256"
		echo "[backup] removed old: $(basename "$old")"
	done
}

mkdir -p "$DIR" || exit 1
if [ "${1:-}" = "once" ]; then
	one
	exit $?
fi
echo "[backup] first backup in ${FIRST}s, then every ${EVERY}h, keeping ${KEEP}"
sleep "$FIRST"
while true; do
	one || true
	sleep $((EVERY * 3600))
done
