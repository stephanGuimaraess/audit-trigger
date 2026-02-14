# PostgreSQL Audit Trigger (Base Reutilizável)

Trigger genérica para auditoria de dados no PostgreSQL, com foco em tabelas críticas.

## O que esta base faz

- Audita `INSERT`, `UPDATE` e `DELETE` automaticamente.
- Salva `old_values`, `new_values` e `diff_values` (somente campos alterados).
- Registra contexto de execução (`actor_id`, `request_id`, `txid`, `app_name`, `changed_at`).
- Evita log desnecessário em `UPDATE` sem mudança real.
- Inclui índices prontos para consulta em produção.

Arquivo principal: `audit.trigger.sql`

## Estrutura gerada

- Schema: `audit`
- Tabela: `audit.audit_logs`
- Funções:
  - `audit.safe_uuid(text)`
  - `audit.jsonb_diff(jsonb, jsonb)`
  - `audit.log_row_change()`
- Trigger de exemplo:
  - `trg_audit_products` em `public.products`

## Requisitos

- PostgreSQL 12+ (recomendado 13+)
- Permissão para criar schema, tabela, funções e trigger

## Instalação

Execute o script:

```sql
\i audit.trigger.sql
```

Ou cole o conteúdo completo no seu client SQL e rode.

## Como aplicar em outra tabela

Troque o exemplo final do script:

```sql
DROP TRIGGER IF EXISTS trg_audit_orders ON public.orders;
CREATE TRIGGER trg_audit_orders
AFTER INSERT OR UPDATE OR DELETE ON public.orders
FOR EACH ROW
EXECUTE FUNCTION audit.log_row_change();
```

## Como enviar contexto da aplicação (importante)

Sem contexto, a auditoria ainda funciona, mas `actor_id`/`request_id` podem ficar nulos.

```sql
SELECT set_config('app.current_user_id', '00000000-0000-0000-0000-000000000000', true);
SELECT set_config('app.request_id', 'req-123456', true);
```

No backend, defina isso no início da transação/request.

## Consultas úteis

Últimas alterações de uma tabela:

```sql
SELECT changed_at, operation, actor_id, changed_columns, diff_values
FROM audit.audit_logs
WHERE schema_name = 'public' AND table_name = 'products'
ORDER BY changed_at DESC
LIMIT 50;
```

Histórico de uma linha específica (ex.: `id`):

```sql
SELECT changed_at, operation, diff_values
FROM audit.audit_logs
WHERE schema_name = 'public'
  AND table_name = 'products'
  AND (
    old_values ->> 'id' = '123'
    OR new_values ->> 'id' = '123'
  )
ORDER BY changed_at DESC;
```

## Decisões técnicas desta base

- `TIMESTAMPTZ`: horário com timezone.
- `txid_current()`: correlaciona eventos da mesma transação.
- `SECURITY DEFINER` + `search_path` fixo: reduz risco de permissão e spoofing.
- `safe_uuid()`: não quebra transação se `app.current_user_id` vier inválido.
- `jsonb_diff()`: facilita auditoria humana e investigação.

## Limitações conhecidas

- Auditoria por linha (não gera resumo por statement).
- Pode aumentar custo de escrita em tabelas de alto throughput.
- Não inclui particionamento/retention por padrão (recomendado em alto volume).
- Não substitui trilha de segurança externa (SIEM/log centralizado).

## Recomendações para produção

- Particionar `audit.audit_logs` por data em cenários de alto volume.
- Definir política de retenção (ex.: 6, 12, 24 meses).
- Restringir `SELECT` na tabela de auditoria para perfis autorizados.
- Monitorar crescimento da tabela e tamanho dos índices GIN.

## Licença

Você pode usar como base no seu projeto e adaptar livremente.
