-- 00042: operator teaching + assistant proposals.
-- teaching_classes/examples/assignments let the operator define and train
-- any class (not only model-queued detections), assign it to zones/cameras
-- with an action, and split examples train vs gold (gold is evaluation
-- only). assistant_actions holds chat-proposed writes until the operator
-- confirms; rows are single-use and expire. All tables are site-scoped
-- with forced RLS, mirroring 00034.
CREATE TABLE IF NOT EXISTS teaching_classes (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    slug VARCHAR(100) NOT NULL,
    display_name VARCHAR(200) NOT NULL,
    kind VARCHAR(20) NOT NULL DEFAULT 'object' CHECK (kind IN ('object','violation','count')),
    definition TEXT NOT NULL DEFAULT '',
    counts_when TEXT NOT NULL DEFAULT '',
    does_not_count TEXT NOT NULL DEFAULT '',
    synonyms JSONB NOT NULL DEFAULT '[]',
    safety BOOLEAN NOT NULL DEFAULT false,
    status VARCHAR(20) NOT NULL DEFAULT 'draft' CHECK (status IN ('draft','active','archived')),
    created_by VARCHAR(100) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    updated_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (site_id, slug)
);
CREATE TABLE IF NOT EXISTS teaching_examples (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    class_id UUID NOT NULL REFERENCES teaching_classes(id) ON DELETE CASCADE,
    source VARCHAR(20) NOT NULL DEFAULT 'upload' CHECK (source IN ('upload','review_item','evidence')),
    media_path TEXT NOT NULL,
    sha256 VARCHAR(64) NOT NULL DEFAULT '',
    boxes JSONB NOT NULL DEFAULT '[]',
    split VARCHAR(20) NOT NULL DEFAULT 'unassigned' CHECK (split IN ('unassigned','train','gold')),
    status VARCHAR(20) NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','approved','rejected')),
    note TEXT NOT NULL DEFAULT '',
    created_by VARCHAR(100) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE UNIQUE INDEX IF NOT EXISTS idx_teaching_examples_dedupe
    ON teaching_examples (site_id, class_id, sha256) WHERE sha256 <> '';
CREATE INDEX IF NOT EXISTS idx_teaching_examples_class
    ON teaching_examples (site_id, class_id, status, split);
CREATE TABLE IF NOT EXISTS teaching_class_assignments (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    class_id UUID NOT NULL REFERENCES teaching_classes(id) ON DELETE CASCADE,
    target_kind VARCHAR(20) NOT NULL CHECK (target_kind IN ('zone','camera','site')),
    target_id VARCHAR(200) NOT NULL DEFAULT '',
    action VARCHAR(20) NOT NULL CHECK (action IN ('watch','count','violation','ignore')),
    severity VARCHAR(20) NOT NULL DEFAULT 'routine' CHECK (severity IN ('routine','elevated','critical')),
    enabled BOOLEAN NOT NULL DEFAULT true,
    created_by VARCHAR(100) NOT NULL DEFAULT '',
    created_at TIMESTAMPTZ NOT NULL DEFAULT now(),
    UNIQUE (site_id, class_id, target_kind, target_id, action)
);
CREATE TABLE IF NOT EXISTS assistant_actions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    site_id UUID NOT NULL REFERENCES sites(id) ON DELETE CASCADE,
    actor_id VARCHAR(100) NOT NULL,
    intent VARCHAR(60) NOT NULL,
    summary TEXT NOT NULL DEFAULT '',
    params JSONB NOT NULL DEFAULT '{}',
    status VARCHAR(20) NOT NULL DEFAULT 'proposed' CHECK (status IN ('proposed','executed','rejected','expired')),
    expires_at TIMESTAMPTZ NOT NULL,
    created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX IF NOT EXISTS idx_assistant_actions_site_actor
    ON assistant_actions (site_id, actor_id, status, expires_at);
DO $$
DECLARE t TEXT;
BEGIN
  FOREACH t IN ARRAY ARRAY['teaching_classes','teaching_examples','teaching_class_assignments','assistant_actions'] LOOP
    EXECUTE format('ALTER TABLE %I ENABLE ROW LEVEL SECURITY', t);
    EXECUTE format('ALTER TABLE %I FORCE ROW LEVEL SECURITY', t);
    EXECUTE format('DROP POLICY IF EXISTS %I ON %I', t || '_site_isolation_policy', t);
    EXECUTE format($p$CREATE POLICY %I ON %I FOR ALL TO app_runtime
        USING (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)
        WITH CHECK (site_id = NULLIF(current_setting('app.site_id', true), '')::uuid)$p$, t || '_site_isolation_policy', t);
  END LOOP;
END $$;
GRANT SELECT, INSERT, UPDATE, DELETE ON teaching_classes, teaching_examples,
    teaching_class_assignments, assistant_actions TO app_runtime;
GRANT ALL ON teaching_classes, teaching_examples,
    teaching_class_assignments, assistant_actions TO app_migrator;
