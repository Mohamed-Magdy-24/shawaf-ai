-- 00026: the IT admin can delete test violations and their evidence from the app (Clean).
-- Incidents left without any violation are removed with them. Nothing else gains a new right:
-- audit_logs stays append-only and the runtime role still cannot run DDL.
GRANT DELETE ON incidents TO app_runtime;
