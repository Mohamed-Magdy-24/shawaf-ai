-- Per-zone allowlist: in an AUTHORIZED_ONLY zone, only employees of these departments may be inside.
-- An empty list keeps the old meaning (any enrolled employee is allowed).
ALTER TABLE zones
    ADD COLUMN IF NOT EXISTS allowed_departments TEXT[] NOT NULL DEFAULT '{}';
