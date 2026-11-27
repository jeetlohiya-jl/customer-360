-- Migration 0019: the Slack worker searches a customer's whole history. Synthetic data only.
begin;
create extension if not exists pgtap with schema extensions;
select plan(8);
grant c360_worker to current_user;
grant usage on schema extensions to c360_worker;  -- test-only, rolled back

insert into auth.users (id, email, raw_user_meta_data) values
  ('00000000-0000-4000-8000-0000000019a1', 't19.ann@gocirkla.com', '{"custom_claims":{"hd":"gocirkla.com"}}'),
  ('00000000-0000-4000-8000-0000000019b1', 't19.ben@gocirkla.com', '{"custom_claims":{"hd":"gocirkla.com"}}');
insert into public.customers (id, canonical_name) values ('00000000-0000-4000-8000-00000000c19a', 'T19 Nineteen Foods');
-- 1,500 facts: one a day back from 2026-11-25; the 2024 one mentions samples.
insert into private.message_links (owner_id, customer_id, gmail_message_id, message_at, direction, evidence, score, rules_version, link_status)
select '00000000-0000-4000-8000-0000000019a1', '00000000-0000-4000-8000-00000000c19a', 'm19-' || d, timestamptz '2026-11-25' - (d || ' days')::interval, 'inbound', '[]', 1, 'm2', 'auto'
  from generate_series(0, 1499) d;
insert into private.customer_facts (owner_id, customer_id, gmail_message_id, message_at, direction, fact_index, fact_type, stance,
  party, basis, status, status_basis, summary, confidence, review_state, model, prompt_version)
select l.owner_id, l.customer_id, l.gmail_message_id, l.message_at, 'inbound', 0, 'order', 'report', 'customer', 'explicit',
       'not_applicable', 'none',
       case when l.gmail_message_id = 'm19-1400' then 'Steven asked for SAMPLES of the 1.7 tray' else 'PO for 170,280 trays' end,
       0.9, 'auto', 'm', 'x7'
  from private.message_links l where l.gmail_message_id like 'm19-%';

select ok(not has_function_privilege('authenticated', 'private.worker_slack_facts_find(uuid, uuid[], boolean, integer, boolean, text)', 'execute'),
  'clients cannot call the history search');

set local role c360_worker;
select is((select min(message_at) from private.worker_slack_facts('00000000-0000-4000-8000-0000000019a1', array['00000000-0000-4000-8000-00000000c19a']::uuid[], true, 1000)) > '2024-01-01',
  true, 'the newest 1,000 facts do not reach back far enough (the problem)');
select is((select message_at from private.worker_slack_facts_find('00000000-0000-4000-8000-0000000019a1', array['00000000-0000-4000-8000-00000000c19a']::uuid[], true, 5, true, null) limit 1),
  timestamptz '2026-11-25' - interval '1499 days', 'oldest first starts at the very first fact');
select is((select gmail_message_id from private.worker_slack_facts_find('00000000-0000-4000-8000-0000000019a1', array['00000000-0000-4000-8000-00000000c19a']::uuid[], true, 50, true, 'sample')),
  'm19-1400', 'a word from the question finds the matching fact in any year (case-insensitive)');
select is((select count(*) from private.worker_slack_facts_find('00000000-0000-4000-8000-0000000019a1', array['00000000-0000-4000-8000-00000000c19a']::uuid[], true, 50, false, '%')),
  0::bigint, 'wildcards in a search word are literal');
select is((select facts from private.worker_slack_fact_span('00000000-0000-4000-8000-0000000019a1', array['00000000-0000-4000-8000-00000000c19a']::uuid[])),
  1500::bigint, 'the span counts every stored fact');
select is((select first_at from private.worker_slack_fact_span('00000000-0000-4000-8000-0000000019a1', array['00000000-0000-4000-8000-00000000c19a']::uuid[])),
  timestamptz '2026-11-25' - interval '1499 days', 'and knows the first date');
select is((select count(*) from private.worker_slack_facts_find('00000000-0000-4000-8000-0000000019b1', array['00000000-0000-4000-8000-00000000c19a']::uuid[], true, 50, true, null)),
  0::bigint, 'visibility is unchanged: a colleague sees nothing during the pilot');
reset role;

select * from finish();
rollback;
