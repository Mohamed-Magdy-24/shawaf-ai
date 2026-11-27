# Deploying a release

There is no company server yet, so nothing deploys automatically. The release workflow (`.github/workflows/release.yml`) only builds files. You deploy them yourself, on your own PC for the supervised one-camera trial, or later on a server.

## What a release contains
The Releases page carries only the Android APKs and their `SHA256SUMS.txt`, built by `release-android.yml`. Push a tag such as `v0.2.0` and `release.yml` also builds the web console zip, the backend (`edged`) for Windows and Linux, the backend and worker container images, a worker zip and a deploy zip. Those are kept as artifacts of that workflow run for 90 days, not as release files. Open GitHub, Actions, the `Release (CD)` run for the tag, and download the `web`, `backend`, `images`, `bundle` and `checksums` artifacts at the bottom of the run page. Download them within 90 days; after that, re-run the workflow from the Actions tab.

```
git tag v0.2.0
git push origin v0.2.0
```

You can also start the workflow by hand from the Actions tab. That builds everything and keeps the files as run artifacts.

## On your PC today (unchanged way)
1. `git pull`
2. `docker compose -f deploy/docker-compose.local.yml up -d --build`
3. Run `deploy/windows/provision-local.ps1` for new database migrations.
4. Build the web console (`cd mobile-app; flutter build web --release --no-web-resources-cdn`) and run `python serve_web.py`, or unzip `shawaf-ai-web.zip` into `mobile-app/build/web`.

## When a server exists (not done, not tested)
1. Download the run artifacts (see above), put them in one folder and check them: `sha256sum -c SHA256SUMS-release.txt`.
2. Load the images: `gunzip -c shawaf-edged-image.tar.gz | docker load` and the same for the worker image.
3. Unzip `shawaf-ai-deploy.zip`, create the `.env` from `config.example`, and bring the stack up with the compose file.
4. Apply database migrations before starting the new backend. Keep the encryption key and a database backup. Never use `down -v` as an upgrade step.
5. Keep the previous release's images so you can go back: load them and bring the stack up again.

A real server deploy step (SSH, registry, restart) will be added here once there is a server and its access is agreed. Until then this file is the whole procedure.
