#!/usr/bin/env bash
# pg-file-race.sh - proves what the pgTAP suite cannot show because it runs in
# one session (the file fields of 0160_dd_functions.sql): two concurrent
# inserts of the same supplied key, each with a different file of the same
# size, never leave a record that names one file while <t>_blobs holds the
# other. The insert trigger e_file_blobs cannot see the other transaction's
# uncommitted record, so both store their bytes; the second waits for the
# first's row of <t>_blobs and then writes over it. Then:
#   * a plain insert fails on the record's key (23505), and its bytes go with
#     its statement;
#   * an insert ON CONFLICT DO NOTHING skips its record row and would commit
#     its bytes under the first record: zz_blob_check refuses it at commit
#     (90291), since the stored file's sha256 is not the one the record names.
# Same size on purpose: the check compares hashes, not lengths.
# Correct at READ COMMITTED, the default and PostgREST's level.
#
# Runs against a database that has been migrated, on the plain CLI container
# (pg-cli-create.sh). It removes the entity it creates.
set -euo pipefail

CONTAINER="${CONTAINER:-postgres18-cli}"
DB="${DB:-appdb}"
FAILED=0

# base64 and sha256 of the two files, five bytes each.
HELLO_B64='aGVsbG8='
WORLD_B64='d29ybGQ='
HELLO_SHA='2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824'

psqlq()   { docker exec "$CONTAINER" psql -U postgres -d "$DB" -qtAc "$1" 2>&1; }
psqlrun() { docker exec -e PGOPTIONS='-c client_min_messages=warning' "$CONTAINER" psql -U postgres -d "$DB" -v ON_ERROR_STOP=1 -qc "$1" >/dev/null; }
check()   { # check <description> <actual> <expected>
  if [ "$2" = "$3" ]; then echo "  ok: $1"; else echo "  FAILED: $1 (got '$2', wanted '$3')"; FAILED=1; fi
}

cleanup() {
  psqlrun "DELETE FROM public.race_files" 2>/dev/null || true
  psqlrun "DELETE FROM public.entities WHERE table_name = 'race_files'" 2>/dev/null || true
}
trap cleanup EXIT

psqlrun "INSERT INTO public.entities (table_name, singular_label, plural_label, module_id, id_type)
         VALUES ('race_files', 'File', 'Files', 1, 'text');
         INSERT INTO public.fields (table_name, field_name, title, format, field_order)
         VALUES ('race_files', 'doc', 'Document', 'file', 30);"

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
# uncommitted, and commits the first only once the second has finished or waits for
# a lock, as pg-attach-race.sh does. The second's outcome is left in SECOND_RESULT:
# ok, or the SQLSTATE it failed with, at its statement or at its commit.
overlap() {
  exec 3> >(docker exec -i -e PGOPTIONS='-c client_min_messages=warning' "$CONTAINER" psql -U postgres -d "$DB" -q >/dev/null)
  echo "BEGIN; $1; SET LOCAL application_name = 'race_first';" >&3
  wait_for "the first writer's statement" is_true "SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name = 'race_first')"
  local out
  out=$(mktemp)
  ( docker exec -e PGAPPNAME=race_second -e PGOPTIONS='-c client_min_messages=warning' \
      "$CONTAINER" psql -U postgres -d "$DB" -v ON_ERROR_STOP=1 -v VERBOSITY=verbose -qc "$2" >/dev/null 2>"$out" ) &
  local second=$!
  wait_for "the second writer" second_settled "$second"
  echo "COMMIT;" >&3
  exec 3>&-
  if wait "$second"; then SECOND_RESULT=ok; else SECOND_RESULT=$(grep -oE 'ERROR:  [0-9A-Z]{5}' "$out" | head -1 | cut -c9-); fi
  rm -f "$out"
  wait_for "the first writer's commit" is_true "SELECT NOT EXISTS (SELECT 1 FROM pg_stat_activity WHERE application_name = 'race_first')"
}

stored() { # stored <key>: the record's sha256 and the stored file's, and the stored bytes
  psqlq "SELECT (r.doc ->> 'sha256') || ' ' || b.sha256 || ' ' || encode(b.content, 'escape')
           FROM public.race_files r JOIN public.race_files_blobs b ON b.record_id = r.id AND b.field_name = 'doc'
          WHERE r.id = '$1'"
}

echo "Two inserts of one key: the second fails on the key"
overlap "INSERT INTO public.race_files (id, label, doc) VALUES ('k1', 'first', '{\"content\": \"$HELLO_B64\"}')" \
        "INSERT INTO public.race_files (id, label, doc) VALUES ('k1', 'second', '{\"content\": \"$WORLD_B64\"}')"
check "the second insert fails on the key (23505)" "$SECOND_RESULT" "23505"
check "the record and the stored file are the first's" "$(stored k1)" "$HELLO_SHA $HELLO_SHA hello"

echo "Two inserts of one key: the second, ON CONFLICT DO NOTHING, is refused at commit"
overlap "INSERT INTO public.race_files (id, label, doc) VALUES ('k2', 'first', '{\"content\": \"$HELLO_B64\"}')" \
        "INSERT INTO public.race_files (id, label, doc) VALUES ('k2', 'second', '{\"content\": \"$WORLD_B64\"}') ON CONFLICT DO NOTHING"
check "the second transaction is refused at commit (90291)" "$SECOND_RESULT" "90291"
check "the record and the stored file are the first's" "$(stored k2)" "$HELLO_SHA $HELLO_SHA hello"

exit "$FAILED"
