# Edged and the AI worker run as non-root

Since v0.3.0 the default local stack (`deploy/docker-compose.local.yml`) runs edged and the AI
worker as uid 10001 with every Linux capability dropped and `no-new-privileges`. The old overlay
file is gone; nothing to add to the command.

Status: written and checked as valid YAML. **Not run under Docker by the author.** Run the
checklist below once on your PC.

## What makes it work

The evidence volume (`evidence_data`) already exists from earlier runs and its files belong to
root. The one-shot `evidence-init` container runs first, changes ownership to 10001 only on
entries not already owned by it, then exits. It is safe to run twice, deletes nothing and does not
touch the database. edged and ai-worker wait for it to finish.

## Start

```powershell
cd deploy
docker compose -f docker-compose.local.yml up -d --build
```

## Checklist (all must pass)

1. `docker compose ps -a`: `surv_evidence_init` is `Exited (0)`; the other services are running or healthy.
2. `docker exec surv_edged id` prints `uid=10001`. Same for `surv_ai_worker`.
3. Open the app, sign in, add the camera. The live video opens.
4. Trigger a detection. An alert appears with a real snapshot.
5. Add an employee with a photo. It saves.
6. Old snapshots from before the change still load.
7. `docker logs surv_edged` and `docker logs surv_ai_worker` show no `permission denied`.

## If something fails

Send the output of `docker logs surv_ai_worker` and `docker logs surv_edged`. Root can read
everything the init step re-owned, so nothing is lost. postgres, go2rtc, mediamtx and the proxy
still use their image defaults (all capabilities dropped except what each needs).
