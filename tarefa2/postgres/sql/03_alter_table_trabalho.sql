ALTER TABLE trabalho
ADD COLUMN IF NOT EXISTS data_entrega DATE NULL;

UPDATE trabalho t
SET data_entrega = '2026-12-13'
WHERE t.id = '22222222-2222-2222-2222-222222222222'
  AND t.data_entrega IS NULL;

ALTER TABLE trabalho
ALTER COLUMN data_entrega SET NOT NULL;
