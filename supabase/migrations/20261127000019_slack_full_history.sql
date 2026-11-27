-- Migration 0019: the Slack assistant can search a customer's WHOLE fact history.
--
-- Why (2026-11-27): "when was the first sample discussion with DiLuigi?" was
-- answered from 15 Apr 2026, but DiLuigi has facts back to Aug 2024. The
-- assistant reads at most the newest 1,000 facts (0016), and for a busy
-- customer those only reach back a few months.
--
-- Now the worker can also ask for (a) the OLDEST facts first and (b) facts
-- that mention a word from the question ("sample"), across all years, plus
-- (c) the true span of a customer's stored facts (count, first and last date),
-- so answers say exactly how far back Customer 360 goes. Who may see which
-- fact is unchanged: the same rule as private.worker_slack_facts.
--
-- Reverse: supabase/rollback/20261127000019_slack_full_history.down.sql

create or replace function private.worker_slack_facts_find(p_user uuid, p_customers uuid[], p_show_owner boolean, p_limit integer,
                                                          p_oldest_first boolean, p_keyword text)
returns table (
  fact_id uuid, customer_id uuid, customer_name text, fact_type text, stance text, party text, basis text,
  status text, status_basis text, stale boolean, product text, quantity numeric, unit text, unit_price numeric,
  currency text, price_basis text, due_date date, due_text text, reference text, summary text, evidence_quote text,
  confidence numeric, review_state text, message_at timestamptz, direction text, is_mine boolean,
  source_owner_email text, mailbox_email text, gmail_message_id text
)
language sql
stable
security definer
set search_path = ''
as $$
  select f.id, f.customer_id, c.canonical_name, f.fact_type, f.stance, f.party, f.basis,
         f.status, f.status_basis,
         (f.status = 'open' and f.message_at < now() - interval '30 days'
          and not exists (select 1 from private.customer_facts g where g.resolves_fact_id = f.id)),
         f.product, f.quantity, f.unit, f.unit_price, f.currency, f.price_basis,
         f.due_date, f.due_text, f.reference, f.summary, f.evidence_quote, f.confidence,
         f.review_state, f.message_at, f.direction, f.owner_id = p_user,
         case when f.owner_id = p_user or coalesce(p_show_owner, false) then u.email end,
         case when f.owner_id = p_user then u.email end,
         case when f.owner_id = p_user then f.gmail_message_id end
    from private.customer_facts f
    join public.customers c on c.id = f.customer_id
    join public.app_users u on u.id = f.owner_id
    cross join (
      select a.id, a.role = 'admin' as admin,
             coalesce((select value from private.settings where key = 'facts_visibility'), 'reviewers') = 'all' as see_all
        from public.app_users a
       where a.id = p_user and a.status = 'active'
    ) me
   where f.customer_id = any (coalesce(p_customers, '{}'))
     and cardinality(p_customers) between 1 and 5
     and ((f.review_state in ('auto', 'confirmed', 'corrected') and (f.owner_id = me.id or me.admin or me.see_all))
          or (f.review_state = 'needs_review' and (f.owner_id = me.id or me.admin)))
     and (p_keyword is null
          or (length(p_keyword) between 3 and 40
              and lower(f.summary || ' ' || coalesce(f.product, '') || ' ' || coalesce(f.reference, '') || ' ' || coalesce(f.evidence_quote, ''))
                  like '%' || private.like_escape(lower(p_keyword)) || '%'))
   order by case when coalesce(p_oldest_first, false) then f.message_at end asc,
            f.message_at desc, f.id
   limit least(greatest(coalesce(p_limit, 100), 1), 1000)
$$;

-- How far back a customer's stored facts go, as this person may see them.
create or replace function private.worker_slack_fact_span(p_user uuid, p_customers uuid[])
returns table (facts bigint, first_at timestamptz, last_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select count(*), min(f.message_at), max(f.message_at)
    from private.customer_facts f
    cross join (
      select a.id, a.role = 'admin' as admin,
             coalesce((select value from private.settings where key = 'facts_visibility'), 'reviewers') = 'all' as see_all
        from public.app_users a
       where a.id = p_user and a.status = 'active'
    ) me
   where f.customer_id = any (coalesce(p_customers, '{}'))
     and cardinality(p_customers) between 1 and 5
     and ((f.review_state in ('auto', 'confirmed', 'corrected') and (f.owner_id = me.id or me.admin or me.see_all))
          or (f.review_state = 'needs_review' and (f.owner_id = me.id or me.admin)))
$$;

revoke all on function private.worker_slack_facts_find(uuid, uuid[], boolean, integer, boolean, text),
                       private.worker_slack_fact_span(uuid, uuid[])
  from public, anon, authenticated;
grant execute on function private.worker_slack_facts_find(uuid, uuid[], boolean, integer, boolean, text),
                          private.worker_slack_fact_span(uuid, uuid[])
  to c360_worker;
