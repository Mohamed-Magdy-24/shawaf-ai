-- 00025: remember which cameras the operator left running. After a worker or machine restart the
-- API starts exactly these again. An operator STOP clears the flag. No pictures, one boolean.
ALTER TABLE cameras ADD COLUMN IF NOT EXISTS inference_desired BOOLEAN NOT NULL DEFAULT FALSE;
