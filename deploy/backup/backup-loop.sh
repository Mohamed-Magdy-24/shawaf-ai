#!/bin/sh
# Automatic PostgreSQL backups. Runs inside the backup container for as long as the stack runs.
#   backup-loop.sh        wait, then back up every BACKUP_EVERY_HOURS hours
#   backup-loop.sh once   back up now and exit
# Each dump is checked with pg_restore --list before it is kept, and gets a .sha256 file.
# Only the newest BACKUP_KEEP dumps are kept. Dumps hold the encrypted photos but NOT the
# encryption key (EDGED_ENCRYPTION_KEY in .env). Keep that key somewhere else, or the photos
# and saved camera passwords in a restored database cannot be opened.
set -u
# Dumps hold password hashes and encrypted credentials: only the backup user may read them.
umask 077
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

# Evidence files (alert snapshots, clips, employee photo ciphertext) are not in the database dump.
# They are packed into a tar.gz too. Only the newest EVID_KEEP archives are kept.
EVID_DIR="${EVIDENCE_DIR:-/evidence}"
EVID_KEEP="${BACKUP_EVIDENCE_KEEP:-3}"
evidence() {
	[ "${BACKUP_EVIDENCE:-true}" = "true" ] && [ -d "$EVID_DIR" ] || return 0
	f="$DIR/shawaf_evidence_$(date -u +%Y%m%d_%H%M%SZ).tar.gz"
	if tar -czf "$f.partial" -C "$EVID_DIR" . 2>/dev/null && tar -tzf "$f.partial" >/dev/null 2>&1; then
		mv "$f.partial" "$f"
		(cd "$DIR" && sha256sum "$(basename "$f")" > "$(basename "$f").sha256")
		echo "[backup] ok: $(basename "$f") $(wc -c < "$f") bytes"
	else
		rm -f "$f.partial"
		echo "[backup] FAILED: evidence archive"
		return 1
	fi
	ls -1t "$DIR"/shawaf_evidence_*.tar.gz 2>/dev/null | tail -n +$((EVID_KEEP + 1)) | while read -r old; do
		rm -f "$old" "$old.sha256"
		echo "[backup] removed old: $(basename "$old")"
	done
}

mkdir -p "$DIR" || exit 1
if [ "${1:-}" = "once" ]; then
	one; r=$?
	evidence || r=1
	exit $r
fi
echo "[backup] first backup in ${FIRST}s, then every ${EVERY}h, keeping ${KEEP}"
sleep "$FIRST"
while true; do
	one || true
	evidence || true
	sleep $((EVERY * 3600))
done
