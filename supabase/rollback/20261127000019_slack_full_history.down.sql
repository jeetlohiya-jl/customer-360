-- Reverse of 20261127000019_slack_full_history.sql.
drop function if exists private.worker_slack_fact_span(uuid, uuid[]);
drop function if exists private.worker_slack_facts_find(uuid, uuid[], boolean, integer, boolean, text);
