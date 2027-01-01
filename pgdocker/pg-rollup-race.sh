#!/usr/bin/env bash
# pg-rollup-race.sh - proves that overlapping child writes all reach a rollup, which
# the pgTAP suite cannot show because it runs in one session:
#   * two inserts under one parent both count, whether or not they add the same amount;
#   * a lower value inserted while the maximum is being deleted becomes the maximum;
#   * a rollup over attached_to, which moves at COMMIT, counts overlapping writers too,
#     moves its parent once per transaction, and undoes the transaction when a rule of
#     the parent refuses the total;
#   * a request cannot end up approved with an open approval, whichever of the approval
#     of the request and the new approval task commits first.
# It ends with the time 1,000 changed records of one parent take, for information.
#
# Runs against a database that has been migrated, on the plain CLI container
# (pg-cli-create.sh). It removes the entities it creates.
set -euo pipefail

CONTAINER="${CONTAINER:-postgres18-cli}"
DB="${DB:-appdb}"
FAILED=0

psqlq()   { docker exec "$CONTAINER" psql -U postgres -d "$DB" -qtAc "$1" 2>&1; }
psqlrun() { docker exec -e PGOPTIONS='-c client_min_messages=warning' "$CONTAINER" psql -U postgres -d "$DB" -v ON_ERROR_STOP=1 -qc "$1" >/dev/null; }
check()   { # check <description> <actual> <expected>
  if [ "$2" = "$3" ]; then echo "  ok: $1"; else echo "  FAILED: $1 (got '$2', wanted '$3')"; FAILED=1; fi
}

cleanup() {
  psqlrun "DELETE FROM public.fields WHERE (table_name = 'race_parents' AND field_name IN ('total', 'line_count')) OR (table_name = 'race_peaks' AND field_name = 'top')" 2>/dev/null || true
  psqlrun "DELETE FROM public.entities WHERE table_name IN ('race_lines', 'race_peak_lines')" 2>/dev/null || true
  psqlrun "DELETE FROM public.entities WHERE table_name IN ('race_parents', 'race_peaks')" 2>/dev/null || true
  psqlrun "UPDATE public.entities SET validation_rules = '[]' WHERE table_name = 'race_requests'" 2>/dev/null || true
  psqlrun "DELETE FROM public.race_signoffs" 2>/dev/null || true
  psqlrun "DELETE FROM public.fields WHERE table_name = 'race_requests' AND ctype = 'rollup'" 2>/dev/null || true
  psqlrun "DELETE FROM public.entity_attachables WHERE attachable IN ('race_jobs', 'race_signoffs')" 2>/dev/null || true
  psqlrun "DELETE FROM public.entities WHERE table_name = 'race_signoffs'" 2>/dev/null || true
  psqlrun "DELETE FROM public.entities WHERE table_name IN ('race_jobs', 'race_requests')" 2>/dev/null || true
}
trap cleanup EXIT

psqlrun "INSERT INTO public.entities (table_name, singular_label, plural_label, module_id)
         VALUES ('race_parents', 'Parent', 'Parents', 1), ('race_lines', 'Line', 'Lines', 1),
                ('race_peaks', 'Peak', 'Peaks', 1), ('race_peak_lines', 'Peak line', 'Peak lines', 1);
         INSERT INTO public.fields (table_name, field_name, title, format, reference_table, reference_delete_mode)
         VALUES ('race_lines', 'parent_id', 'Parent', 'reference', 'race_parents', 'restrict'),
                ('race_lines', 'amount', 'Amount', 'number', '', ''),
                ('race_peak_lines', 'peak_id', 'Peak', 'reference', 'race_peaks', 'restrict'),
                ('race_peak_lines', 'amount', 'Amount', 'number', '', '');"
psqlrun "INSERT INTO public.fields (table_name, field_name, title, format, rollup) VALUES
         ('race_parents', 'total', 'Total', 'number', '{\"link_field\": \"race_lines.parent_id\", \"function\": \"sum\", \"value_field\": \"amount\"}'),
         ('race_parents', 'line_count', 'Lines', 'int64', '{\"link_field\": \"race_lines.parent_id\", \"function\": \"count\"}'),
         ('race_peaks', 'top', 'Top', 'number', '{\"link_field\": \"race_peak_lines.peak_id\", \"function\": \"max\", \"value_field\": \"amount\"}');"

new_parent() { psqlq "INSERT INTO public.race_parents (label) VALUES ('p') RETURNING id"; }

is_true() { [ "$(psqlq "$1")" = "t" ]; }
wait_for() { # wait_for <description> <command...>: runs the command until it succeeds
  local what=$1
  shift
  for _ in $(seq 100); do
    "$@" && return
    sleep 0.1
  done
  echo "  FAILED: timed out waiting for $what"
  exit 1
}
second_settled() { # second_settled <pid>: the second writer has finished or waits for a lock
  ! kill -0 "$1" 2>/dev/null || is_true "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name = 'race_second' AND wait_event_type = 'Lock')"
}

# overlap <first statement> <second statement>: runs the second while the first is
# uncommitted. A hold of a fixed length does not guarantee that: on a slow machine the
# second writer starts after the hold ended, runs alone, and the check passes on code that
# has the race. So the first session reads from a pipe, and commits only once the second
# has finished or is waiting for a lock.
overlap() {
  exec 3> >(docker exec -i -e PGOPTIONS='-c client_min_messages=warning' "$CONTAINER" psql -U postgres -d "$DB" -q >/dev/null)
  echo "BEGIN; $1; SET LOCAL application_name = 'race_first';" >&3
  wait_for "the first writer's statement" is_true "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name = 'race_first')"
  docker exec -e PGAPPNAME=race_second -e PGOPTIONS='-c client_min_messages=warning' "$CONTAINER" psql -U postgres -d "$DB" -v ON_ERROR_STOP=1 -qc "$2" >/dev/null &
  local second=$!
  wait_for "the second writer" second_settled "$second"
  echo "COMMIT;" >&3
  exec 3>&-
  wait "$second"
  wait_for "the first writer's commit" is_true "SELECT NOT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name = 'race_first')"
}

stored() { psqlq "SELECT round(total)::int || ' / ' || line_count FROM public.race_parents WHERE id = $1"; }
actual() { psqlq "SELECT round(sum(amount))::int || ' / ' || count(*) FROM public.race_lines WHERE parent_id = $1"; }

echo "Two inserts under one parent both count (total / count)"
for amounts in "5 7" "5 5"; do
  set -- $amounts
  parent=$(new_parent)
  overlap "INSERT INTO public.race_lines (label, parent_id, amount) VALUES ('l', $parent, $1)" \
          "INSERT INTO public.race_lines (label, parent_id, amount) VALUES ('l', $parent, $2)"
  check "amounts $1 and $2" "$(stored "$parent")" "$(actual "$parent")"
done

# The max has a link of its own because a sum or a count beside it moves on every insert:
# the insert would then reach the parent row and the guard would correct the max, with or
# without the lock. Alone, the insert computes the max it can see, 10, finds it unchanged,
# and without the lock leaves the row to the delete, which cannot see the 3.
echo "A lower value inserted while the maximum is deleted becomes the maximum"
peak=$(psqlq "INSERT INTO public.race_peaks (label) VALUES ('p') RETURNING id")
psqlrun "INSERT INTO public.race_peak_lines (label, peak_id, amount) VALUES ('l', $peak, 10), ('l', $peak, 1)"
overlap "DELETE FROM public.race_peak_lines WHERE peak_id = $peak AND amount = 10" \
        "INSERT INTO public.race_peak_lines (label, peak_id, amount) VALUES ('l', $peak, 3)"
check "delete 10, insert 3" "$(psqlq "SELECT round(top)::int FROM public.race_peaks WHERE id = $peak")" "3"

# race_signoffs is an is_a of the attachable race_jobs, as approval tasks are of tasks.
# The rule is about the state, so it also judges a task that arrives later.
psqlrun "INSERT INTO public.entities (table_name, singular_label, plural_label, module_id)
         VALUES ('race_requests', 'Request', 'Requests', 1);
         INSERT INTO public.entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix,
                                      attachable, attach_permission, attach_on_target_delete)
         VALUES ('race_jobs', 'Job', 'Jobs', 1, 'typeid', 'racejob', TRUE, 'view', 'cascade');
         INSERT INTO public.fields (table_name, field_name, title, format, enum_values, default_value)
         VALUES ('race_jobs', 'status', 'Status', 'enum', '[\"open\", \"done\"]', 'open'),
                ('race_requests', 'state', 'State', 'enum', '[\"draft\", \"approved\"]', 'draft');
         INSERT INTO public.entities (table_name, singular_label, plural_label, module_id, id_type, type_prefix, id_refentity)
         VALUES ('race_signoffs', 'Signoff', 'Signoffs', 1, 'is_a', 'racesign', 'race_jobs');
         INSERT INTO public.fields (table_name, field_name, title, format, enum_values, default_value)
         VALUES ('race_signoffs', 'decision', 'Decision', 'enum', '[\"none\", \"approved\"]', 'none');
         INSERT INTO public.entity_attachables (target, attachable) VALUES ('race_requests', 'race_jobs'), ('race_requests', 'race_signoffs');"
psqlrun "INSERT INTO public.fields (table_name, field_name, title, format, rollup) VALUES
         ('race_requests', 'open_count', 'Open', 'int64', '{\"link_field\": \"race_signoffs.attached_to\", \"function\": \"count\", \"filter\": {\"==\": [{\"var\": \"status\"}, \"open\"]}, \"include_hidden_rows\": true}'),
         ('race_requests', 'approved_count', 'Approved', 'int64', '{\"link_field\": \"race_signoffs.attached_to\", \"function\": \"count\", \"filter\": {\"==\": [{\"var\": \"decision\"}, \"approved\"]}, \"include_hidden_rows\": true}'),
         ('race_requests', 'all_count', 'All', 'int64', '{\"link_field\": \"race_signoffs.attached_to\", \"function\": \"count\", \"include_hidden_rows\": true}');"
psqlrun "UPDATE public.entities SET validation_rules = '[
           {\"code\": \"99001\", \"message\": \"every signoff is open or approved\", \"jsonlogic\": {\"==\": [{\"+\": [{\"var\": \"open_count\"}, {\"var\": \"approved_count\"}]}, {\"var\": \"all_count\"}]}},
           {\"code\": \"99002\", \"message\": \"an approved request has no open signoff\", \"jsonlogic\": {\"or\": [{\"!=\": [{\"var\": \"state\"}, \"approved\"]}, {\"==\": [{\"var\": \"open_count\"}, 0]}]}}]'
          WHERE table_name = 'race_requests'"

new_request() { psqlq "INSERT INTO public.race_requests (label) VALUES ('r') RETURNING id"; }
signoff()     { echo "INSERT INTO public.race_signoffs (label, attached_to) VALUES ('s', 'race_requests:$1')"; }
request()     { psqlq "SELECT state || ' open ' || open_count || ' approved ' || approved_count || ' all ' || all_count FROM public.race_requests WHERE id = $1"; }
settle="SET CONSTRAINTS ALL IMMEDIATE" # what COMMIT does, with the transaction left open

echo "A rollup over attached_to moves at COMMIT, once"
request=$(new_request)
psqlrun "INSERT INTO public.race_signoffs (label, attached_to) SELECT 's', 'race_requests:$request' FROM generate_series(1, 5)"
check "five signoffs" "$(request "$request")" "draft open 5 approved 0 all 5"
# Each signoff is stored in two tables. A total taken in between would break rule 99001.
psqlrun "UPDATE public.race_signoffs SET status = 'done', decision = 'approved' WHERE attached_to = 'race_requests:$request'"
check "a bulk edit of both levels" "$(request "$request")" "draft open 0 approved 5 all 5"
if psqlrun "UPDATE public.race_signoffs SET status = 'open' WHERE attached_to = 'race_requests:$request'" 2>/dev/null; then refused=no; else refused=yes; fi
check "an edit whose totals break the rule is refused at COMMIT" "$refused" "yes"
check "and undone" "$(psqlq "SELECT count(*) FROM public.race_signoffs WHERE attached_to = 'race_requests:$request' AND status = 'open'")" "0"

echo "Two signoffs under one request both count"
request=$(new_request)
overlap "$(signoff "$request"); $settle" "$(signoff "$request")"
check "the first has locked the request" "$(request "$request")" "draft open 2 approved 0 all 2"
overlap "$(signoff "$request")" "$(signoff "$request")"
check "the first commits after the second" "$(request "$request")" "draft open 4 approved 0 all 4"

# The writer that loses is refused, so its status is not the script's.
echo "A request is never approved with an open signoff"
approve() { echo "UPDATE public.race_requests SET state = 'approved' WHERE id = $1"; }
request=$(new_request)
overlap "$(approve "$request")" "$(signoff "$request")" 2>/dev/null || true
check "approved first: the signoff is refused" "$(request "$request")" "approved open 0 approved 0 all 0"
request=$(new_request)
overlap "$(signoff "$request"); $settle" "$(approve "$request")" 2>/dev/null || true
check "signoff first: the approval is refused" "$(request "$request")" "draft open 1 approved 0 all 1"
request=$(new_request)
overlap "$(signoff "$request")" "$(approve "$request")" 2>/dev/null || true
check "signoff written first, approval committed first" "$(request "$request")" "approved open 0 approved 0 all 0"
check "and that signoff is gone" "$(psqlq "SELECT count(*) FROM public.race_signoffs WHERE attached_to = 'race_requests:$request'")" "0"
check "nothing stays pending" "$(psqlq "SELECT count(*) FROM common.rollup_pending")" "0"

echo "1,000 signoffs of one request (ms, for information)"
request=$(new_request)
timing() { # timing <description> <statements>: the time of the statements and of COMMIT
  docker exec -i "$CONTAINER" psql -U postgres -d "$DB" -qAt <<<"\\timing on
BEGIN; $2 COMMIT;" | awk -v what="$1" '/^Time/ { last = $2; sum += $2 } END { printf "  %s: statements %.0f, COMMIT %.0f\n", what, sum - last, last }'
}
timing "insert in one statement" "INSERT INTO public.race_signoffs (label, attached_to) SELECT 's', 'race_requests:$request' FROM generate_series(1, 1000);"
timing "update in one statement" "UPDATE public.race_signoffs SET status = 'done', decision = 'approved' WHERE attached_to = 'race_requests:$request';"
timing "update in 1,000 statements" "DO \$\$ DECLARE r record; BEGIN FOR r IN SELECT id FROM public.race_signoffs WHERE attached_to = 'race_requests:$request' LOOP UPDATE public.race_signoffs SET label = 'x', status = 'done' WHERE id = r.id; END LOOP; END \$\$;"
check "the totals are right" "$(request "$request")" "draft open 0 approved 1000 all 1000"

exit "$FAILED"
