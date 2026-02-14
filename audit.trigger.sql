-- 1) Cria um schema dedicado para auditoria (organiza e isola objetos)
CREATE SCHEMA IF NOT EXISTS audit;

-- 2) Tabela central de logs de auditoria
CREATE TABLE IF NOT EXISTS audit.audit_logs (
  id BIGSERIAL PRIMARY KEY, schema_name TEXT NOT NULL, table_name TEXT NOT NULL,
  operation TEXT NOT NULL CHECK (operation IN ('INSERT', 'UPDATE', 'DELETE')), -- tipo da operação
  actor_id UUID, actor_raw TEXT, request_id TEXT, app_name TEXT, -- contexto de quem fez
  txid BIGINT NOT NULL DEFAULT txid_current(), changed_at TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(), -- rastreabilidade
  old_values JSONB, new_values JSONB, -- snapshot antes/depois
  diff_values JSONB NOT NULL DEFAULT '{}'::jsonb, changed_columns TEXT[] NOT NULL DEFAULT ARRAY[]::TEXT[] -- somente campos alterados
);

-- 3) Índices para consultas comuns (tempo, tabela e ator)
CREATE INDEX IF NOT EXISTS idx_audit_logs_changed_at ON audit.audit_logs (changed_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_table_changed_at ON audit.audit_logs (schema_name, table_name, changed_at DESC);
CREATE INDEX IF NOT EXISTS idx_audit_logs_actor_changed_at ON audit.audit_logs (actor_id, changed_at DESC);
-- Busca eficiente dentro do JSON de diferenças
CREATE INDEX IF NOT EXISTS idx_audit_logs_diff_gin ON audit.audit_logs USING GIN (diff_values);

-- 4) Converte texto para UUID sem quebrar a transação se vier valor inválido
CREATE OR REPLACE FUNCTION audit.safe_uuid(value TEXT) RETURNS UUID
LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
  IF value IS NULL OR btrim(value) = '' THEN RETURN NULL; END IF;
  BEGIN
    RETURN value::UUID;
  EXCEPTION WHEN others THEN RETURN NULL;
  END;
END;
$$;

-- 5) Calcula diff real entre OLD e NEW (por coluna)
CREATE OR REPLACE FUNCTION audit.jsonb_diff(old_row JSONB, new_row JSONB) RETURNS JSONB
LANGUAGE sql IMMUTABLE AS $$
  SELECT COALESCE(jsonb_object_agg(d.key, jsonb_build_object('old', d.old_value, 'new', d.new_value)), '{}'::jsonb)
  FROM (
    SELECT COALESCE(o.key, n.key) AS key, o.value AS old_value, n.value AS new_value
    FROM jsonb_each(COALESCE(old_row, '{}'::jsonb)) AS o
    FULL OUTER JOIN jsonb_each(COALESCE(new_row, '{}'::jsonb)) AS n
      ON n.key = o.key
    WHERE o.value IS DISTINCT FROM n.value
  ) AS d;
$$;

-- 6) Função de trigger que grava auditoria automaticamente
CREATE OR REPLACE FUNCTION audit.log_row_change() RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = pg_catalog, audit AS $$
DECLARE
  actor_raw_value TEXT := current_setting('app.current_user_id', true);
  actor_uuid UUID := audit.safe_uuid(actor_raw_value);
  request_id_value TEXT := current_setting('app.request_id', true);
  old_row JSONB; new_row JSONB; diff_row JSONB;
BEGIN
  -- Evita log inútil quando UPDATE não muda nada
  IF TG_OP = 'UPDATE' AND NEW IS NOT DISTINCT FROM OLD THEN RETURN NEW; END IF;

  -- Monta snapshots OLD/NEW conforme o tipo da operação
  IF TG_OP = 'INSERT' THEN
    old_row := NULL; new_row := to_jsonb(NEW);
  ELSIF TG_OP = 'DELETE' THEN
    old_row := to_jsonb(OLD); new_row := NULL;
  ELSE
    old_row := to_jsonb(OLD); new_row := to_jsonb(NEW);
  END IF;

  diff_row := audit.jsonb_diff(old_row, new_row);

  -- Registra evento de auditoria
  INSERT INTO audit.audit_logs
    (schema_name, table_name, operation, actor_id, actor_raw, request_id, app_name, old_values, new_values, diff_values, changed_columns)
  VALUES
    (TG_TABLE_SCHEMA, TG_TABLE_NAME, TG_OP, actor_uuid, actor_raw_value, request_id_value, current_setting('application_name', true),
     old_row, new_row, diff_row, (SELECT COALESCE(array_agg(k ORDER BY k), ARRAY[]::TEXT[]) FROM jsonb_object_keys(diff_row) AS k));

  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;

  RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION audit.log_row_change() FROM PUBLIC;

-- 7) Exemplo: aplica em uma tabela crítica
DROP TRIGGER IF EXISTS trg_audit_products ON public.products;
CREATE TRIGGER trg_audit_products
AFTER INSERT OR UPDATE OR DELETE ON public.products
FOR EACH ROW
EXECUTE FUNCTION audit.log_row_change();

-- 8) Opcional: definir contexto por request na sessão do Postgres
-- SELECT set_config('app.current_user_id', '00000000-0000-0000-0000-000000000000', true);
-- SELECT set_config('app.request_id', 'req-123456', true);
