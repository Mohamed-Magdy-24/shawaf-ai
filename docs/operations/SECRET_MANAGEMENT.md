# Secret Management & Cryptographic Key Operations
# Shawaf AI Platform — Operations Manual

## 1. Principles of Least Privilege & Key Separation
Per Security Architecture requirements and CTO Review recommendations:
1. **Zero Secret Sharing Across Boundaries**: The operator token signing key (`TOKEN_SIGNING_KEY`) MUST NOT be shared with the worker gRPC ingestion token (`EDGED_WORKER_SHARED_TOKEN`).
2. **Database Role Password Isolation**: The `app_runtime` database role has strict DML permissions only. `app_migrator` (DDL) and `postgres` (Superuser) MUST have distinct, high-entropy secrets.
3. **Burned Credentials Disclaimer**: All default credentials appearing in `.env.example`, historical commits, or test fixtures (e.g. `dev_shared_secret_token_change_in_prod`) are classified as **BURNED** and strictly forbidden from production environments.

---

## 2. Production Secret Inventory

| Secret Identifier | Target Service | Usage | Minimum Entropy | Production Storage |
| :--- | :--- | :--- | :--- | :--- |
| `token_signing_key` | `edged` | HMAC-SHA256 signature for operator JWTs & WS tickets | 32 bytes (256-bit) | Docker Secret / Vault |
| `edged_encryption_key` | `edged` | AES-256-GCM encryption of camera RTSP credentials | 32 bytes (256-bit) | Docker Secret / Vault |
| `worker_shared_token` | `edged`, `ai-worker` | gRPC metadata bearer authentication for ingestion | 32 bytes (256-bit) | Docker Secret / Vault |
| `postgres_runtime_pw` | `edged`, `postgres` | `app_runtime` role password (RLS-enforced DML) | 24+ alphanumeric chars | Docker Secret / Vault |
| `postgres_migrator_pw` | `migrator`, `postgres`| `app_migrator` role password (DDL schema migrations)| 24+ alphanumeric chars | Docker Secret / Vault |
| `postgres_super_pw` | `postgres` | Superuser administrative password (disaster recovery) | 32+ alphanumeric chars | Air-gapped physical vault |

---

## 3. Secret Generation Procedure

Generate high-entropy cryptographically secure secrets using standard tooling:

```bash
# Generate 32-byte hex keys (for TOKEN_SIGNING_KEY, EDGED_ENCRYPTION_KEY, WORKER_TOKEN)
openssl rand -hex 32 > secrets/token_signing_key.txt
openssl rand -hex 32 > secrets/edged_encryption_key.txt
openssl rand -hex 32 > secrets/worker_shared_token.txt

# Generate 32-character random database passwords
openssl rand -base64 24 | tr -dc 'a-zA-Z0-9' | head -c 32 > secrets/postgres_runtime_password.txt
openssl rand -base64 24 | tr -dc 'a-zA-Z0-9' | head -c 32 > secrets/postgres_migrator_password.txt
openssl rand -base64 24 | tr -dc 'a-zA-Z0-9' | head -c 32 > secrets/postgres_super_password.txt

# Ensure restrictive file permissions (chmod 0400 / read-only by deploy user)
chmod 0400 secrets/*.txt
```

---

## 4. Docker Secrets Integration (`deploy/docker-compose.prod.yml`)

In production, secrets are mounted into `/run/secrets/` as in-memory files (tmpfs) rather than environment variables, preventing inspection via `docker inspect` or `/proc/[pid]/environ`:

```yaml
services:
  edged:
    secrets:
      - token_signing_key
      - edged_encryption_key
      - worker_shared_token
      - postgres_runtime_password
    environment:
      TOKEN_SIGNING_KEY_FILE: /run/secrets/token_signing_key
      EDGED_ENCRYPTION_KEY_FILE: /run/secrets/edged_encryption_key
      EDGED_WORKER_SHARED_TOKEN_FILE: /run/secrets/worker_shared_token
      POSTGRES_PASSWORD_FILE: /run/secrets/postgres_runtime_password

secrets:
  token_signing_key:
    file: ./secrets/token_signing_key.txt
  edged_encryption_key:
    file: ./secrets/edged_encryption_key.txt
  worker_shared_token:
    file: ./secrets/worker_shared_token.txt
  postgres_runtime_password:
    file: ./secrets/postgres_runtime_password.txt
```

---

## 5. Emergency Secret Rotation Procedures

### 5.1 Operator Token Signing Key Rotation
1. Generate new signing key: `openssl rand -hex 32 > secrets/token_signing_key_new.txt`
2. Update deployment with dual-key verification (accept old or new during 1-hour grace period).
3. If compromised, perform **Instant Invalidation**:
   - Replace `token_signing_key.txt` with new key.
   - Restart `edged`: `docker compose -f deploy/docker-compose.prod.yml restart edged`.
   - All existing operator tokens immediately fail HMAC verification (HTTP 401). Operators re-authenticate.

### 5.2 PostgreSQL Runtime Password Rotation
1. Update database role password via psql:
   ```sql
   ALTER ROLE app_runtime WITH PASSWORD 'new_generated_password_here';
   ```
2. Update secret file: `echo "new_generated_password_here" > secrets/postgres_runtime_password.txt`
3. Restart `edged` to re-establish connection pool.

### 5.3 Worker Shared Token Rotation
1. Update secret file `worker_shared_token.txt`.
2. Restart `ai-worker` and `edged` in lockstep:
   ```bash
   docker compose -f deploy/docker-compose.prod.yml restart edged ai-worker
   ```
