# Running edged and the AI worker as non-root

By default the containers run as root with all Linux capabilities dropped (`cap_drop: ALL`) and
`no-new-privileges`. The overlay `deploy/docker-compose.nonroot.yml` goes one step further and runs
both services as uid 10001.

Status: written and checked as valid YAML. **Not run under Docker by the author.** Treat it as
opt-in until the checklist below passes on your machine.

## Why a separate step is needed

The evidence volume (`evidence_data`) already exists from earlier runs and its files belong to
root. A non-root process cannot write there, and a root process with every capability dropped
cannot write into directories owned by another user either. So the overlay runs a one-shot
`evidence-init` container first. It runs `chown 10001:10001` only on entries not already owned by
10001, then exits. It is safe to run twice, it does not delete or rewrite files, and it does not
touch the database.

## Start

```powershell
cd deploy
docker compose -f docker-compose.local.yml -f docker-compose.nonroot.yml up -d --build
```

## Checklist (all must pass)

1. `docker compose ps -a`: `surv_evidence_init` is `Exited (0)`; edged, ai-worker, postgres, go2rtc are healthy or running.
2. `docker exec surv_edged id` prints `uid=10001`. Same for `surv_ai_worker`.
3. Open the app, sign in, and add the camera. The live video opens.
4. Trigger a detection (walk through the zone). An alert appears with a real snapshot (the worker wrote the file, edged served it).
5. Add an employee with a photo. It saves (edged wrote under `evidence/<site>/employees`).
6. Open the previous alert snapshots from before the switch. They still load (old root-owned files, now re-owned).
7. `docker logs surv_edged` and `docker logs surv_ai_worker` show no `permission denied`.

## If something fails

Start again without the overlay file:

```powershell
docker compose -f docker-compose.local.yml up -d
```

Root can read everything the init step re-owned, so nothing is lost. Send the output of
`docker logs surv_ai_worker` and `docker logs surv_edged` for the failing step.
