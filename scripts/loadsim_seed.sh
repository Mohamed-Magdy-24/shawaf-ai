#!/bin/sh
# Creates a throw-away site "SIMLOAD" with N simulated cameras (sim0..simN-1) for backend/cmd/loadsim.
# usage: loadsim_seed.sh N   (needs psql and a superuser connection in PGHOST/PGUSER/PGDATABASE)
set -eu
N="${1:-100}"
SITE=$(psql -tAc "SELECT id FROM sites WHERE code='SIMLOAD'")
[ -n "$SITE" ] || SITE=$(psql -tAc "INSERT INTO sites(id,name,location,code,timezone,is_active) VALUES(gen_random_uuid(),'Load simulation','sim','SIMLOAD','UTC',true) RETURNING id" | head -1)
psql -qc "INSERT INTO cameras(site_id,camera_id,name,rtsp_sub_url) SELECT '$SITE','sim'||g,'Sim '||g,'enc:x' FROM generate_series(0,$N-1) g ON CONFLICT DO NOTHING"
echo "$SITE"
