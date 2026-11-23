#!/bin/sh
# Invoked as a file so Windows PowerShell never transports shell program text.
set -eu
case "${1:-}" in
    ready) exec pg_isready -h 127.0.0.1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" ;;
    dump) exec pg_dump -U "$POSTGRES_USER" -d "$POSTGRES_DB" --data-only --inserts --table=sites --table=users --table=operators ;;
    sql) exec psql -v ON_ERROR_STOP=1 -U "$POSTGRES_USER" -d "$POSTGRES_DB" ;;
    evidence)
        find /evidence -type f \( -iname '*.jpg' -o -iname '*.jpeg' -o -iname '*.png' -o -iname '*.webp' \) -delete
        test "$(find /evidence -type f | wc -l)" -eq 0
        ;;
    *) echo 'Unknown reset helper operation' >&2; exit 2 ;;
esac
