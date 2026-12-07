#!/usr/bin/env bash
# release.sh  -  build and release one version of the Semantius extension.
#
#   ./release.sh v0.5.0             # check, show the plan, then ask before doing it
#   ./release.sh v0.5.0 --dry-run   # check and show the plan, then stop
#   ./release.sh v0.5.0 --confirm   # skip the prompt (non-interactive use)
#   ./release.sh v0.5.0 --release-status stable
#                                   # META.json release_status for PGXN:
#                                   # stable, testing or unstable. Without it
#                                   # the version keeps the status
#                                   # extension/versions.json records, and a
#                                   # new version starts at testing.
#
# The argument is the tag: v0.5.0. A bare 0.5.0 is accepted too - it is the same
# thing, and it is what the extension itself is versioned as (default_version,
# META.json, pg_semantius--0.5.0.sql). One version for the whole repo; the `v` is
# only how git names it. Pre-releases are ordinary versions with semver
# precedence: v0.6.0-rc.1 < v0.6.0, so cutting the final over an rc is a NEW
# version and the rc is frozen from then on.
#
# The version argument decides everything:
#
#   lower than the current build   ->  rejected, immediately
#   equal to the current build     ->  refresh the artifacts (a re-release)
#   higher                         ->  build a new version (+ an upgrade script)
#
# "Current" is the highest version in extension/versions.json - the manifest is
# what the generator's own frozen-version guard reads, and a version is built
# before it is ever tagged. The git tags are cross-checked: a tag ABOVE the
# manifest means something was published that the manifest cannot see, and every
# guard downstream is then blind, so that is refused.
#
# WHAT THIS SCRIPT DOES NOT DO: publish. No `gh release create`, no `docker push`,
# no PGXN. It verifies, commits, tags and pushes; pushing the tag starts
# .github/workflows/extension-release.yml, which publishes the GitHub Release and
# the GHCR image. PGXN is a separate manual step, ./scripts/pgxn-release.sh, run
# after the GitHub Release exists.
#
# The duplication with CI is deliberate and is the whole design: the harnesses run
# HERE to prove the current working tree is green, and CI re-runs them from a
# clean checkout to prove the result is REPRODUCIBLE rather than green only on
# this machine. The porcelain guard is that same check for the artifacts.
#
# See RELEASE.md for the rules.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR"

# Version ordering is semver, NOT `sort -V`: GNU version sort puts 0.6.0 before
# 0.6.0-beta, i.e. it treats a pre-release as HIGHER, which would make cutting
# 0.6.0 after 0.6.0-rc1 look like a downgrade and get it rejected.
. "$SCRIPT_DIR/scripts/semver.sh"

NAME="pg_semantius"
EXT_DIR="extension"
MANIFEST="$EXT_DIR/versions.json"

die() { echo "release.sh: $*" >&2; FINISHED=1; exit 1; }

# A release script that stops without saying so is the worst thing it can do:
# the build looks finished, nothing is tagged, and CI never runs. `die` reports
# itself, but `set -e` does not - it just exits. This trap catches every other
# way out and says where it got to, so an unexplained stop can never look like
# success again.
FINISHED=0
on_exit() {
  local rc=$?
  [ "$FINISHED" = "1" ] && return 0
  [ "$rc" = "0" ] && return 0
  echo >&2
  echo "release.sh: STOPPED at \"${STAGE:-startup}\" (exit $rc) without completing." >&2
  echo "  Nothing was tagged or pushed unless a line above says otherwise." >&2
  if [ -n "${RELEASE_COMMIT:-}" ]; then
    echo "  The build IS committed as $(git rev-parse --short HEAD 2>/dev/null)." >&2
    echo "  Re-run ./release.sh ${TARGET:-<version>} to finish, or undo with:" >&2
    echo "    git reset --hard HEAD~1" >&2
  fi
  return 0
}
trap on_exit EXIT
STAGE="startup"

# ---------------------------------------------------------------- arguments
TARGET=""
CONFIRM=0
DRY_RUN=0
SKIP_TESTS=0
NO_IMAGE=0
ALLOW_EDITED=0
RERUN_CI=0
RELEASE_STATUS=""

while [ $# -gt 0 ]; do
  case "$1" in
    --release-status)
      [ $# -ge 2 ] || die "--release-status needs a value: stable, testing or unstable"
      RELEASE_STATUS="$2"; shift ;;
    --release-status=*)         RELEASE_STATUS="${1#--release-status=}" ;;
    --confirm)                  CONFIRM=1 ;;
    --dry-run|-n)               DRY_RUN=1 ;;
    --skip-tests)               SKIP_TESTS=1 ;;
    --no-image)                 NO_IMAGE=1 ;;
    --allow-edited-migrations)  ALLOW_EDITED=1 ;;
    --rerun-ci)                 RERUN_CI=1 ;;
    -h|--help)
      awk 'NR>1 && /^#/ { sub(/^# ?/, ""); print; next } NR>1 { exit }' "$0"
      exit 0 ;;
    -*) die "unknown option: $1 (see ./release.sh --help)" ;;
    *)
      [ -z "$TARGET" ] || die "unexpected argument: $1 (one version only)"
      TARGET="$1" ;;
  esac
  shift
done

[ -n "$TARGET" ] || die "a version is required, e.g. ./release.sh v0.5.0"

# The tag is `v<version>`; the extension is versioned without the v. Accept
# either spelling and canonicalize to the bare version, which is what the
# generator, the manifest and every filename use.
TARGET="${TARGET#v}"
TAG="v$TARGET"

# Dotted numbers only. compareVersions() in the generator does split(".") + Number,
# so a suffix like -rc1 yields NaN and silently disables the frozen-version guard.
semver_valid "$TARGET" || die "invalid version \"$TARGET\".
  Dotted numbers with an optional semver pre-release: v1.2.3, v1.2.3-rc.1.
  Build metadata (+sha) is refused because semver says it does not affect
  precedence, which would make two distinct versions compare equal; \"--\" is
  the separator in the upgrade-script filename; a trailing \"-\" is rejected by
  PostgreSQL."

case "$RELEASE_STATUS" in
  ""|stable|testing|unstable) ;;
  *) die "invalid --release-status \"$RELEASE_STATUS\"; one of: stable, testing, unstable" ;;
esac

# ==========================================================================
# Phase 0 - decide. No side effects: the reject case must be instant.
# ==========================================================================
command -v jq >/dev/null 2>&1 || die "jq is required (it reads $MANIFEST)"
[ -f "$MANIFEST" ] || die "$MANIFEST not found - is this the repo root?"

# jq, not grep: the per-migration keys inside `files` sit at the same nesting
# depth as the version keys and a pattern match would pick them up too.
# What has been RELEASED is the floor. `extension/versions.json` records what has
# been BUILT, which is a different thing: `deno task extension 0.9.0` run once by
# hand puts 0.9.0 in there with no tag, no GitHub Release and nothing depending
# on it. Using the manifest as the floor would then block every version below -
# including the pre-release you would normally cut first.
RELEASED="$(git tag -l 'v*' | semver_max_of)"
BUILT="$(jq -r '.versions | keys_unsorted[]' "$MANIFEST" 2>/dev/null | semver_max_of)"

# Manifest entries that sort at or above the target but were never released.
# They are stale build artifacts, not history: no tag points at them, no upgrade
# script leads to them, nothing was published from them. They have to go, or the
# generator's frozen-version guard refuses the target.
UNRELEASED_AHEAD=""
if [ -n "$BUILT" ]; then
  for v in $(jq -r '.versions | keys_unsorted[]' "$MANIFEST" 2>/dev/null | tr -d '\r'); do
    # Strictly above: the target's own entry is what we are about to rewrite.
    if [ "$(semver_cmp "$v" "$TARGET")" != "1" ]; then continue; fi
    if git rev-parse -q --verify "refs/tags/v$v" >/dev/null 2>&1; then continue; fi
    UNRELEASED_AHEAD="$UNRELEASED_AHEAD $v"
  done
  UNRELEASED_AHEAD="${UNRELEASED_AHEAD# }"
fi

TAG_EXISTS=0
git rev-parse -q --verify "refs/tags/v$TARGET" >/dev/null 2>&1 && TAG_EXISTS=1

if [ "$TAG_EXISTS" = "1" ]; then
  # Already released. Re-releasing is allowed only while nothing higher is out.
  if [ -n "$RELEASED" ] && [ "$(semver_cmp "$TARGET" "$RELEASED")" = "-1" ]; then
    cat >&2 <<EOF
release.sh: v$TARGET is released, but v$RELEASED is higher.

  A released version is frozen once a higher one is out: its artifacts are
  published, its upgrade chain is depended on, and regenerating it would move
  default_version backwards.

  To re-release the highest: ./release.sh v$RELEASED
  To cut a new one:          ./release.sh v<higher than $RELEASED>
EOF
    FINISHED=1; exit 1
  fi
  MODE=refresh
elif [ -n "$RELEASED" ] && [ "$(semver_cmp "$TARGET" "$RELEASED")" != "1" ]; then
  # Not released, and not above what is released: it is in the past.
  target_core="${TARGET%%-*}"
  target_pre=""
  case "$TARGET" in *-*) target_pre="${TARGET#*-}" ;; esac
  cat >&2 <<EOF
release.sh: $TARGET is not above the highest released version $RELEASED.

  Nothing was ever released as v$TARGET, and it does not sort above v$RELEASED,
  so there is nothing to refresh and nothing to cut.
EOF
  if [ -n "$target_pre" ] && [ "$(semver_cmp "$target_core" "$RELEASED")" != "1" ]; then
    cat >&2 <<EOF

  Note that $TARGET is a PRE-RELEASE of $target_core and therefore sorts BEFORE
  it: $TARGET < $target_core. A pre-release only helps on a core that is still
  ahead of what is released.
EOF
  fi
  echo >&2
  echo "  Released so far: $(git tag -l 'v*' | tr '\n' ' ')" >&2
  FINISHED=1; exit 1
else
  MODE=new
fi

echo "== release.sh: $TARGET ($MODE; released ${RELEASED:-none}, built ${BUILT:-none}) =="

if [ -n "$UNRELEASED_AHEAD" ]; then
  echo
  echo "Note: $MANIFEST holds unreleased build(s) at or above $TARGET:$UNRELEASED_AHEAD"
  echo "      No tag points at them, so nothing depends on them. They will be"
  echo "      dropped from the manifest so $TARGET can be built."
fi

# ==========================================================================
# Phase 1 - read-only preflight. Accumulate, so one dry run shows every
# blocker instead of one per invocation.
# ==========================================================================
fail_n=0
bad() { echo "  FAIL  $*" >&2; fail_n=$((fail_n + 1)); }
ok()  { echo "  ok    $*"; }

echo
STAGE="preflight"
echo "== [1/10] Preflight =="

for t in deno docker git jq curl; do
  command -v "$t" >/dev/null 2>&1 && ok "$t present" || bad "$t is not installed"
done

# The pg_semantius binary this script builds and smoke-tests must come out of
# the same compiler CI uses for the five it publishes; otherwise the one that
# was tested here is not the one that ships. aarch64-pc-windows-msvc is a
# `deno compile` target only from 2.9.3 on, which is what sets the floor.
DENO_MIN="2.9.3"
# `|| true` inside the substitution: under `set -e` a failing command in an
# assignment kills the script at this line, which would abort the whole
# preflight on a missing deno instead of accumulating it as one more FAIL.
DENO_HAVE="$(deno --version 2>/dev/null | sed -nE '1s/^deno ([0-9][0-9.]*).*/\1/p' || true)"
if [ -z "$DENO_HAVE" ]; then
  bad "could not read the deno version"
elif [ "$(semver_cmp "$DENO_HAVE" "$DENO_MIN")" = "-1" ]; then
  bad "deno $DENO_HAVE cannot build every released target; $DENO_MIN or newer
  is required. Upgrade with:  deno upgrade"
else
  ok "deno $DENO_HAVE (>= $DENO_MIN)"
fi

BRANCH="$(git rev-parse --abbrev-ref HEAD)"
if [ "$BRANCH" = "HEAD" ]; then
  bad "detached HEAD; check out a branch"
else
  ok "on branch $BRANCH"
fi

UPSTREAM="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null || true)"
if [ -z "$UPSTREAM" ]; then
  bad "$BRANCH has no upstream; the push at the end would fail"
else
  git fetch --quiet origin "$BRANCH" 2>/dev/null || true
  BEHIND="$(git rev-list --count "HEAD..$UPSTREAM" 2>/dev/null || echo 0)"
  [ "$BEHIND" = "0" ] && ok "up to date with $UPSTREAM" \
    || bad "$BEHIND commit(s) behind $UPSTREAM; pull first"
fi

# All paths but plans/: "the tag points at exactly what was tested" is the
# property everything else rests on. release.sh commits only what it generates.
# plans/ is disposable working notes (AGENTS.md); nothing is built or tested
# from it, so a plan in progress does not block a release.
if [ -z "$(git status --porcelain -- . ':(exclude)plans')" ]; then
  ok "working tree clean (plans/ ignored)"
else
  git status --porcelain -- . ':(exclude)plans' >&2
  bad "working tree is dirty; commit your source changes first"
fi

# A pre-release ships the notes of the release it is a pre-release OF: the
# 0.5.0 section covers 0.5.0-beta1, 0.5.0-rc1 and 0.5.0, refined as it goes.
# Requiring a heading per pre-release would mean renaming it on every cut.
CHANGES_HEADING="$TARGET"
if ! grep -q "^## $TARGET\$" "$EXT_DIR/CHANGES.md" 2>/dev/null    && [ "${TARGET%%-*}" != "$TARGET" ]    && grep -q "^## ${TARGET%%-*}\$" "$EXT_DIR/CHANGES.md" 2>/dev/null; then
  CHANGES_HEADING="${TARGET%%-*}"
fi
if grep -q "^## $CHANGES_HEADING\$" "$EXT_DIR/CHANGES.md" 2>/dev/null; then
  ok "CHANGES.md has a ## $CHANGES_HEADING section"
else
  if [ "${TARGET%%-*}" != "$TARGET" ]; then
    bad "$EXT_DIR/CHANGES.md has neither a '## $TARGET' nor a '## ${TARGET%%-*}' section; the release notes ship in the archive"
  else
    bad "$EXT_DIR/CHANGES.md has no '## $TARGET' section; the release notes ship in the archive"
  fi
fi

if deno task check >/dev/null 2>&1; then
  ok "deno check passes"
else
  bad "deno check fails (deno task check)"
fi

if docker info >/dev/null 2>&1; then
  ok "docker daemon reachable"
else
  bad "docker daemon is not reachable"
fi

TAG_EXISTED=0
if git rev-parse -q --verify "refs/tags/v$TARGET" >/dev/null 2>&1; then
  TAG_EXISTED=1
  if [ "$MODE" = "new" ]; then
    bad "tag v$TARGET already exists, but $TARGET is not the current build"
  else
    ok "tag v$TARGET exists (it will be moved)"
  fi
else
  ok "tag v$TARGET does not exist yet"
fi

# Release mode gives every file whose text changed one new ts, and keeps the
# released ts of every file whose text the tag still has; the runners compare
# those ts values to refuse a database a newer build migrated. It reads them
# from the versions.json of the release this one follows: the version's own
# tag for a re-release, otherwise the highest released tag below it. A
# re-release is only allowed of the highest released version, so both are
# v$RELEASED.
if [ -z "$RELEASED" ]; then
  bad "no version is tagged, so release mode has no $MANIFEST to compare with"
elif git cat-file -e "v$RELEASED:$MANIFEST" 2>/dev/null; then
  ok "release mode compares with $MANIFEST of v$RELEASED"
else
  bad "v$RELEASED has no $MANIFEST for release mode to compare with"
fi

# A database a release built is updated by every later release, and no runner
# runs a run-once file a second time. So the migrations of a final release are
# frozen once it is out: a run-once file changed in place reaches fresh
# installs only, a removed or renamed file leaves its objects behind (and a
# renamed one runs again), and a file added before the release's last file
# runs mid-sequence on a fresh install but last on an update. The 9900 files
# run last on every path, so they may be added anywhere. A pre-release is
# exempt: a database it built may be replaced instead of updated. So is a
# final release re-tagged with --allow-edited-migrations before anyone kept a
# database of it: the edited run-once files make every runner refuse its
# databases with "replace the database with a fresh install".
#
# The comparison is with the working tree, which is what this run builds; the
# clean-tree check above makes it HEAD.
CORE_MIGRATIONS="apps/_core/migrations"
is_migration_name() { case "$1" in */*) return 1 ;; *.sql|*.jsonc) return 0 ;; esac; return 1; }
is_once_name()      { case "$1" in *.once.sql|*.once.jsonc) return 0 ;; esac; return 1; }
is_final_name()     { case "$1" in 99[0-9][0-9]_*) return 0 ;; esac; return 1; }
# migration_findings <tag>: one line per change since <tag> that a database
# <tag> built cannot follow; nothing when there is none.
migration_findings() {
  local tag="$1" last="" f status a b
  for f in $(git ls-tree --name-only "$tag" -- "$CORE_MIGRATIONS/" | tr -d '\r'); do
    f="${f#"$CORE_MIGRATIONS"/}"
    if is_migration_name "$f" && ! is_final_name "$f"; then
      if [ -z "$last" ] || [ "$(printf '%s\n%s\n' "$f" "$last" | LC_ALL=C sort | tail -1)" = "$f" ]; then
        last="$f"
      fi
    fi
  done
  git diff --name-status -M "$tag" -- "$CORE_MIGRATIONS" | tr -d '\r' \
    | while IFS=$'\t' read -r status a b; do
        a="${a#"$CORE_MIGRATIONS"/}"
        b="${b#"$CORE_MIGRATIONS"/}"
        case "$status" in
          R*)
            if is_migration_name "$a"; then
              echo "$a was renamed to $b"
              continue
            fi
            status=A; a="$b" ;;
        esac
        is_migration_name "$a" || continue
        case "$status" in
          M|T) if is_once_name "$a"; then echo "run-once file $a changed"; fi ;;
          D)   echo "$a was removed" ;;
          A)   if ! is_final_name "$a" && [ -n "$last" ] && [ "$a" != "$last" ] \
                  && [ "$(printf '%s\n%s\n' "$a" "$last" | LC_ALL=C sort | head -1)" = "$a" ]; then
                 echo "$a was added and sorts before $last, the last file $tag shipped"
               fi ;;
          *)   echo "$a: unexpected change (git status $status)" ;;
        esac
      done
}
report_findings() { # report_findings <stream> <findings>: indented, below the line they belong to
  if [ "$1" = err ]; then printf '%s\n' "$2" | sed 's/^/          /' >&2
  else printf '%s\n' "$2" | sed 's/^/          /'; fi
}

FINAL_RELEASED="$(git tag -l 'v*' | semver_finals | semver_max_of)"
if [ "$MODE" = "refresh" ] && ! semver_is_prerelease "$TARGET"; then
  findings="$(migration_findings "v$TARGET")"
  if [ -z "$findings" ]; then
    ok "re-release check: the migrations extend those v$TARGET shipped"
  elif [ "$ALLOW_EDITED" = "1" ]; then
    ok "re-release check against v$TARGET: waived by --allow-edited-migrations;
  every database v$TARGET built is refused with \"replace the database with a
  fresh install\":"
    report_findings out "$findings"
  else
    bad "re-release check: v$TARGET is a final release, so its migrations are frozen;
  a re-release would leave every database v$TARGET built behind:"
    report_findings err "$findings"
    echo "  To re-tag v$TARGET before anyone kept a database of it, pass
  --allow-edited-migrations; every database it built is then refused with
  \"replace the database with a fresh install\"." >&2
  fi
elif [ "$MODE" = "refresh" ]; then
  ok "re-release check: skipped, v$TARGET is a pre-release"
else
  ok "re-release check: skipped, $TARGET is a new version"
fi

if [ -z "$FINAL_RELEASED" ]; then
  ok "final-tag check: skipped, no final release is tagged yet"
elif [ "$MODE" = "refresh" ] && [ "$FINAL_RELEASED" = "$TARGET" ]; then
  ok "final-tag check: covered by the re-release check against v$TARGET"
else
  findings="$(migration_findings "v$FINAL_RELEASED")"
  if [ -z "$findings" ]; then
    ok "final-tag check: the migrations extend those v$FINAL_RELEASED shipped"
  elif [ "$ALLOW_EDITED" = "1" ]; then
    ok "final-tag check against v$FINAL_RELEASED: waived by --allow-edited-migrations:"
    report_findings out "$findings"
  else
    bad "final-tag check: v$FINAL_RELEASED is the highest final release, and every
  database it built must update to $TARGET:"
    report_findings err "$findings"
    echo "  To hot-patch a released run-once file on purpose, pass
  --allow-edited-migrations; every database built before the patch is then
  refused with \"replace the database with a fresh install\"." >&2
  fi
fi

# A PGXN release is permanent: a re-release of a version PGXN already has would
# publish different artifacts under a version PGXN keeps serving as it was.
# Only a clear answer passes: 404 (the distribution does not exist) or the
# distribution's release list without this version. Any other answer, or none,
# refuses, since it says nothing about what is published.
PGXN_DIST_URL="${PGXN_DIST_URL:-https://api.pgxn.org/dist/$NAME.json}"
if [ "$MODE" = "refresh" ]; then
  pgxn_body="$(mktemp)"
  pgxn_code="$(curl -sS --max-time 30 -o "$pgxn_body" -w '%{http_code}' "$PGXN_DIST_URL" 2>"$pgxn_body.err" || true)"
  case "$pgxn_code" in
    200)
      pgxn_listed="$(jq -r --arg v "$TARGET" \
        'if (.releases | type) == "object"
         then [.releases | (.stable, .testing, .unstable) | (. // [])[] | .version] | any(. == $v)
         else "no release list" end' \
        "$pgxn_body" 2>/dev/null | tr -d '\r' || true)"
      case "$pgxn_listed" in
        false) ok "PGXN check: $TARGET is not among the published releases of $NAME" ;;
        true)  bad "PGXN check: $TARGET is published on PGXN, which keeps a release forever;
  a re-release cannot replace it. Release a higher version instead." ;;
        *)     bad "PGXN check: the answer of $PGXN_DIST_URL is not a release list;
  cannot tell whether $TARGET is published there" ;;
      esac ;;
    404)
      ok "PGXN check: $NAME is not on PGXN, so $TARGET is not published there" ;;
    000|"")
      bad "PGXN check: no answer from $PGXN_DIST_URL ($(tr -d '\r' < "$pgxn_body.err" | head -1));
  cannot tell whether $TARGET is published there" ;;
    *)
      bad "PGXN check: $PGXN_DIST_URL answered HTTP $pgxn_code;
  cannot tell whether $TARGET is published there" ;;
  esac
  rm -f "$pgxn_body" "$pgxn_body.err"
else
  ok "PGXN check: skipped, $TARGET is a new version"
fi

[ "$fail_n" -eq 0 ] || die "preflight failed ($fail_n problem(s) above); nothing was changed"

# ==========================================================================
# The confirm gate. Everything above is read-only.
# ==========================================================================
NEW_VERSION_NOTE=""
if [ "$MODE" = "new" ] && [ -n "$BUILT" ]; then
  NEW_VERSION_NOTE=", write the $BUILT -> $TARGET upgrade script and prune the $BUILT full install"
fi
UPDATE_TEST_NOTE=""
if semver_is_prerelease "$RELEASED"; then
  UPDATE_TEST_NOTE="; v$RELEASED is a pre-release, so a
                          refusal with \"replace\" that changes nothing passes"
elif [ "$ALLOW_EDITED" = "1" ]; then
  UPDATE_TEST_NOTE="; --allow-edited-migrations, so a
                          refusal with \"replace\" that changes nothing passes"
fi

# The status the generator will write (resolveReleaseStatus in
# packages/cli/commands/extension.ts), shown here because PGXN keeps it forever.
RECORDED_STATUS="$(jq -r --arg v "$TARGET" '.versions[$v].release_status // empty' "$MANIFEST" | tr -d '\r')"
if [ -n "$RELEASE_STATUS" ]; then
  STATUS_NOTE="$RELEASE_STATUS (--release-status)"
elif [ -n "$RECORDED_STATUS" ]; then
  STATUS_NOTE="$RECORDED_STATUS (recorded in $MANIFEST)"
else
  STATUS_NOTE="testing (the default; --release-status sets another)"
fi

echo
cat >&2 <<EOF
release.sh will release $NAME $TARGET ($MODE), in order:

  1. regenerate $EXT_DIR/ at $TARGET$NEW_VERSION_NOTE, in release
     mode against $MANIFEST of v$RELEASED: every file whose text has no
     released ts gets the ts of this run. META.json release_status:
     $STATUS_NOTE
  2. write $TARGET into packages/cli/deno.json and package.json - the CLI
     reports its version from the first of those, and CI refuses a tag whose
     copy disagrees
  3. regenerate the packages/*/src/migrations-bundle.ts copies (build output,
     untracked; a smoke check that they still generate)
  4. build the pg_semantius binary for THIS platform and check that it reports
     $TARGET and that the SQL compiled into it matches the checkout (CI builds
     and publishes the other four)
  5. WIPE BOTH LOCAL DATABASES and run the full suite on each:
       pg-ext-retest.sh   docker compose down -v on semantius-ext (the data
                          volume is destroyed) and rebuilds the base image,
                          which compiles pg_oidc_validator from GitHub
       pg-cli-retest.sh   deno task retest --confirm, i.e. dropall on the CLI
                          stack, then migrate + pgTAP; then deno task docgen
                          regenerates schema.md from that database
       pg-ext-lifecycle.sh  install, dump/restore, drop, uninstall, refusals
       pg-compare-installs.sh --upgrade and --upgrade-ext v$RELEASED
                          a database v$RELEASED built, updated through the CLI
                          and through the extension, must equal a fresh
                          install$UPDATE_TEST_NOTE
  6. build ghcr.io/semantius/postgres:$TARGET-pg<major> locally - no push, no
     registry login, but it does retag your local :latest when $TARGET is the
     highest version
  7. commit $EXT_DIR/, schema.md and the two version files, then regenerate a second time
     and require no diff - the same porcelain guard CI runs, which is what
     proves the generator is deterministic
  8. tag v$TARGET and push $BRANCH and the tag to origin

  Step 8 is the point of no return. Nothing before it leaves this machine.
  Pushing the tag starts .github/workflows/extension-release.yml, which
  publishes the GitHub Release and the GHCR image.
EOF
if [ "$MODE" = "refresh" ]; then
  cat >&2 <<EOF

  This is a RE-RELEASE of $TARGET:
    - CI runs 'gh release delete v$TARGET' and recreates it, so the existing
      release's download counts and any hand-edited notes are destroyed.
    - The GHCR image for $TARGET is overwritten.
    - There is no $TARGET -> $TARGET upgrade path, so ALTER EXTENSION UPDATE
      leaves a database that installed $TARGET as it was. It gets the
      re-release through DROP EXTENSION, CREATE EXTENSION and
      CALL semantius.migrate(), or through the CLI's next migrate. A
      pre-release's run-once files may have changed in place; a database
      that recorded one with its earlier text is then refused with
      "replace the database with a fresh install". See RELEASE.md.
EOF
fi
cat >&2 <<EOF

  It does NOT publish to PGXN. That is ./scripts/pgxn-release.sh, by hand, after
  the GitHub Release exists - PGXN releases are permanent.

EOF

# The checks and the plan are printed FIRST, then the decision is asked for.
# A flag-only gate would mean re-running everything to answer a question about a
# result you can no longer see - and the second run's preflight is not the one
# you approved.
if [ "$DRY_RUN" = "1" ]; then
  echo "Dry run: nothing was changed." >&2
  FINISHED=1; exit 0
fi

if [ "$CONFIRM" != "1" ]; then
  if [ ! -t 0 ]; then
    die "not a terminal, so there is nobody to ask. Re-run with --confirm to
  proceed without the prompt, or --dry-run to stop after the checks."
  fi
  printf 'Proceed with the release of %s? [y/N] ' "$TARGET" >&2
  read -r answer
  case "$answer" in
    y|Y|yes|YES) ;;
    *) echo "Canceled. Nothing was changed." >&2; exit 0 ;;
  esac
fi

# ==========================================================================
# Phase 2 - generate
# ==========================================================================
if [ -n "$UNRELEASED_AHEAD" ]; then
  echo
  echo "== Dropping unreleased build(s) from the manifest:$UNRELEASED_AHEAD =="
  # Nothing points at these: no tag, no GitHub Release, no upgrade script leading
  # to them. Left in place, the generator's frozen-version guard would refuse the
  # target. The generator rewrites versions.json wholesale straight after, so this
  # only has to be valid JSON.
  for v in $UNRELEASED_AHEAD; do
    jq --arg v "$v" 'del(.versions[$v])' "$MANIFEST" > "$MANIFEST.tmp" \
      || die "could not rewrite $MANIFEST"
    mv "$MANIFEST.tmp" "$MANIFEST"
    echo "  dropped $v"
  done
fi

echo
STAGE="generate"
echo "== [2/10] Regenerating $EXT_DIR/ at $TARGET =="
# Release mode, against the manifest of v$RELEASED (see the preflight): this
# is the one run that gives changed files a real ts.
echo "  release mode, against $MANIFEST of v$RELEASED"
REL_MANIFEST_FILE="$(mktemp)"
git show "v$RELEASED:$MANIFEST" > "$REL_MANIFEST_FILE" \
  || { rm -f "$REL_MANIFEST_FILE"; die "could not read $MANIFEST of v$RELEASED"; }
# Deno takes a native path; Git Bash's mktemp gives a POSIX one.
REL_MANIFEST_ARG="$(cygpath -m "$REL_MANIFEST_FILE" 2>/dev/null || echo "$REL_MANIFEST_FILE")"
GEN_ARGS=(--release "$REL_MANIFEST_ARG")
[ "$ALLOW_EDITED" = "1" ] && GEN_ARGS+=(--allow-edited-migrations)
# Only this run passes the status: it records it in versions.json, and the
# reproducibility check below, CI and pgxn-release.sh read it back from there.
[ -n "$RELEASE_STATUS" ] && GEN_ARGS+=(--release-status "$RELEASE_STATUS")
gen_rc=0
deno task extension "$TARGET" "${GEN_ARGS[@]}" || gen_rc=$?
rm -f "$REL_MANIFEST_FILE"
[ "$gen_rc" = "0" ] || die "deno task extension $TARGET --release failed (exit $gen_rc, see above)"

echo
STAGE="version"
echo "== [3/10] Writing the version =="
# cli.ts imports packages/cli/deno.json, so `pg_semantius --version` is exactly
# what that file says - a compiled binary has no other way to know which
# release it is. Writing it in the run that also regenerates, tests, commits
# and tags is what keeps the tag, the extension and the binary on one version.
# CI refuses a tag whose committed copy disagrees.
for vf in packages/cli/deno.json package.json; do
  jq --arg v "$TARGET" '.version = $v' "$vf" > "$vf.tmp" \
    || { rm -f "$vf.tmp"; die "could not rewrite $vf"; }
  mv "$vf.tmp" "$vf"
  echo "  $vf -> $TARGET"
done
# jq writes CRLF on Windows, where this script normally runs, while the
# repository is LF throughout (.gitattributes). One reformat settles both that
# and any indentation jq chose differently.
deno fmt packages/cli/deno.json package.json >/dev/null
deno fmt --check packages/cli/deno.json package.json >/dev/null \
  || die "packages/cli/deno.json or package.json is still unformatted after the
  version write; nothing was committed"

echo
echo "== [4/10] Regenerating the migrations bundles =="
# Build output, not artifacts: untracked, and the header carries a generation
# timestamp so the result is not reproducible. Run here only to prove they still
# generate against the current migrations.
deno task bundle-sql

echo
STAGE="cli binary"
echo "== [5/10] Building and smoke-testing the host binary =="
# Runs even under --skip-tests: this is not a database test. It is the check
# that the release's other artifact - the self-contained CLI - still compiles
# and carries the right SQL, and the only one of the five targets that can be
# RUN here. CI builds all five and runs the Linux and Windows ones.
#
# A dedicated output directory so exactly one file lands in it: `deno task
# build-cli` names the file after the host, and globbing dist/ would otherwise
# pick up a stale binary from an earlier `build-cli:all`. dist/ is gitignored.
SMOKE_OUT="dist/release-smoke"
rm -rf "$SMOKE_OUT"
deno task build-cli --out "$SMOKE_OUT"
# `|| true`: without it `set -e` kills the script on the empty glob and the
# die() below - the message that actually says what went wrong - never runs.
HOST_BIN="$(ls "$SMOKE_OUT"/pg_semantius-* 2>/dev/null | head -1 || true)"
[ -n "$HOST_BIN" ] || die "deno task build-cli produced no binary in $SMOKE_OUT"

GOT_VERSION="$("$SCRIPT_DIR/$HOST_BIN" --version)"
[ "$GOT_VERSION" = "$NAME $TARGET" ] \
  || die "the binary reports \"$GOT_VERSION\", not \"$NAME $TARGET\".
  packages/cli/deno.json is what it reads; CI would refuse this tag."
echo "  $HOST_BIN reports $GOT_VERSION"

# The binary reads the apps/ compiled INTO it, so it is exercised from a
# directory that has none. Byte equality with the checkout's own output is what
# proves the embedded SQL is this version's SQL and not a stale copy.
SMOKE_DIR="$(mktemp -d)"
deno task migrate --apps _core --script >/dev/null
( cd "$SMOKE_DIR" && "$SCRIPT_DIR/$HOST_BIN" migrate --apps _core --script >/dev/null ) \
  || { rm -rf "$SMOKE_DIR"; die "the binary failed to generate a migration script"; }
if ! cmp -s migrate.sql "$SMOKE_DIR/migrate.sql"; then
  rm -rf "$SMOKE_DIR"
  die "the SQL embedded in the binary differs from apps/ in this checkout;
  nothing was committed"
fi
rm -rf "$SMOKE_DIR" migrate.sql
echo "  the embedded SQL matches apps/ in this checkout"

# ==========================================================================
# Phase 3 - verify locally
# ==========================================================================
if [ "$SKIP_TESTS" = "1" ]; then
  echo
  echo "== [6/10] Tests SKIPPED (--skip-tests) =="
  echo "  schema.md is NOT regenerated: docgen reads the database Path A migrates"
else
  echo
  echo "== [6/10] Path B: extension install + pgTAP suite =="
  ./pgdocker/pg-ext-retest.sh

  echo
  echo "== [7/10] Path A: migrate install + pgTAP suite =="
  ./pgdocker/pg-cli-retest.sh

  # schema.md documents the _core metadata, which only exists in a migrated
  # database. Path A's is fresh and just passed the suite, and it is a sound
  # source: docgen reads only module 1, nwind keeps its entities in its own
  # module, and the pgTAP files roll back - the one committed write
  # (9900_cleanup.sql) clears users.last_seen, which schema.md does not show.
  # The URL is built from pgdocker/.env exactly as pg-cli-retest.sh builds it.
  STAGE="schema.md"
  echo "  regenerating schema.md from the Path A database..."
  read_pg_env() { grep -E "^$1=" pgdocker/.env 2>/dev/null | tail -1 | cut -d '=' -f2- | tr -d '\r' || true; }
  DOCGEN_PW="$(read_pg_env POSTGRES_PASSWORD)"
  DOCGEN_DB="$(read_pg_env POSTGRES_DB)"; DOCGEN_DB="${DOCGEN_DB:-appdb}"
  DOCGEN_PORT="$(read_pg_env POSTGRES_PORT)"; DOCGEN_PORT="${DOCGEN_PORT:-5432}"
  [ -n "$DOCGEN_PW" ] || die "no POSTGRES_PASSWORD in pgdocker/.env, so schema.md cannot be
  regenerated; nothing was committed"
  deno task docgen --database-url "postgresql://postgres:${DOCGEN_PW}@localhost:${DOCGEN_PORT}/${DOCGEN_DB}" >/dev/null \
    || die "deno task docgen failed; nothing was committed"
  echo "  schema.md regenerated"

  echo
  echo "== [8/10] Extension lifecycle =="
  # pg-ext-lifecycle.sh reports an unrunnable step as ok("skipped: ...") and
  # ok() increments the pass counter, so a missing container turns the
  # extension-vs-migrate equivalence check into a silent pass. Assert the
  # precondition here rather than editing that 37 KB script.
  for c in postgres18-ext postgres18-cli; do
    docker exec "$c" psql -U postgres -d appdb -tAc 'SELECT 1' >/dev/null 2>&1 \
      || die "$c/appdb is not reachable; pg-ext-lifecycle.sh would silently skip
  the extension-vs-migrate equivalence check instead of failing"
  done
  ./pgdocker/pg-ext-lifecycle.sh

  echo
  STAGE="update test"
  echo "== [8b/10] Update test: a database v$RELEASED built, updated to $TARGET =="
  # The way a deployment updates: through the CLI on the CLI container, and
  # through the extension on the extension container. Each must give the
  # database a fresh install gives. A pre-release's run-once files may still
  # change in place, so a database it built may be refused with "replace the
  # database with a fresh install" instead, which passes only when it left the
  # database unchanged. --allow-edited-migrations makes that refusal the
  # expected outcome for a final too: the waiver is the decision to strand
  # every database v$RELEASED built, and without the same allowance the update
  # test could never pass on a run that took it.
  REF_PRERELEASE=0
  semver_is_prerelease "$RELEASED" && REF_PRERELEASE=1
  [ "$ALLOW_EDITED" = "1" ] && REF_PRERELEASE=1
  REF_PRERELEASE="$REF_PRERELEASE" ./pgdocker/pg-compare-installs.sh --upgrade "v$RELEASED"
  REF_PRERELEASE="$REF_PRERELEASE" ./pgdocker/pg-compare-installs.sh --upgrade-ext "v$RELEASED"
fi

if [ "$NO_IMAGE" = "1" ]; then
  echo
  echo "== [9/10] Local image build SKIPPED (--no-image) =="
else
  echo
  echo "== [9/10] Local image build (no push) =="
  ./docker-postgres/build.sh "$TARGET"
fi

echo
echo "== PGXN manifest =="
bash scripts/check-pgxn-meta.sh "$EXT_DIR/META.json"

# ==========================================================================
# Phase 4 - commit, then prove the build is reproducible
# ==========================================================================
echo
STAGE="commit"
echo "== [10/10] Committing the build =="

# Stage the manifest-derived file set, never `git add -A extension`: extension/
# has no gitignore coverage, so -A would silently commit an orphaned upgrade
# script or a stray file, and from there it reaches the published archive.
bash scripts/archive-manifest.sh "$TARGET" --check > /tmp/release-manifest.$$ \
  || { rm -f /tmp/release-manifest.$$; die "the archive file set is not clean (see above); $EXT_DIR/ is regenerated but nothing was committed"; }
while read -r src _name; do
  case "$src" in "$EXT_DIR"/*) git add -- "$src" ;; esac
done < /tmp/release-manifest.$$
rm -f /tmp/release-manifest.$$
# Deletions inside extension/ (a pruned full install) are staged explicitly.
git add -u -- "$EXT_DIR"
# The version files travel with the build for the same reason the manifest
# does: the tag has to point at a tree whose CLI reports the version being
# released, or the build-cli job refuses to publish.
git add -- packages/cli/deno.json package.json
# The schema documentation travels with the build it describes.
git add -- schema.md

NOTHING_CHANGED=0
if git diff --cached --quiet; then
  NOTHING_CHANGED=1
  echo "  nothing to commit - $EXT_DIR/ already matches the generated build"
else
  if [ "$MODE" = "new" ]; then
    SUBJECT="Release v$TARGET: regenerate the extension build"
  else
    SUBJECT="Re-release v$TARGET: refresh the extension build"
  fi
  # Built into a variable, not a `{ ...; } | git commit` pipeline. A group whose
  # last command is a false AND-list exits 1, pipefail propagates that, and
  # set -e then kills the script AFTER the commit has already been made - which
  # is exactly how a release once ended with a commit, no tag and no error.
  COMMIT_MSG="$SUBJECT
"
  COMMIT_MSG="$COMMIT_MSG
Generated by ./release.sh $TARGET. Full install $NAME--$TARGET.sql;
default_version $TARGET."
  if [ "$ALLOW_EDITED" = "1" ]; then
    COMMIT_MSG="$COMMIT_MSG

Allow-edited-migrations: yes"
  fi
  printf '%s\n' "$COMMIT_MSG" | git commit -q -F -
  echo "  committed $(git rev-parse --short HEAD)"
fi
RELEASE_COMMIT="$(git rev-parse HEAD)"

if [ "$NOTHING_CHANGED" = "1" ]; then
  # Nothing to commit is NORMAL when finishing an interrupted release: the build
  # was committed by the run that stopped, and this run only has to tag and push
  # it. Release mode keeps every real ts that build recorded for unchanged text,
  # so the regeneration above wrote the same files although its clock moved on.
  # It is only wrong if the build for this version is genuinely absent - so
  # check for the artifacts rather than assuming a new version must produce a
  # diff, which is what used to make the recovery run die.
  [ -f "$EXT_DIR/$NAME--$TARGET.sql" ]     || die "internal: nothing to commit, but $EXT_DIR/$NAME--$TARGET.sql does not
  exist. The build for $TARGET was not produced; nothing was tagged."
  jq -e --arg v "$TARGET" '.versions | has($v)' "$MANIFEST" >/dev/null 2>&1     || die "internal: nothing to commit, but $MANIFEST does not list $TARGET.
  The build for $TARGET was not produced; nothing was tagged."
  echo "  the build for $TARGET is already committed - continuing to tag it"
fi

# The CI porcelain guard, run locally. It must come AFTER the commit: before it,
# the diff is the new build itself and the check would be vacuous. What it
# actually proves is that the generator is deterministic - which is the only
# reason the CI guard can work. It regenerates in development mode, as CI does:
# that mode keeps every stamped value whose hash still matches, so it rebuilds
# the release run's ts values byte for byte. A generated field that changes
# from run to run, such as a build time outside those values, would break it.
STAGE="reproducibility check"
echo "  verifying the build is reproducible..."
if [ "$ALLOW_EDITED" = "1" ]; then
  deno task extension "$TARGET" --allow-edited-migrations >/dev/null
else
  deno task extension "$TARGET" >/dev/null
fi
if [ -n "$(git status --porcelain -- "$EXT_DIR")" ]; then
  git status --porcelain -- "$EXT_DIR" >&2
  die "regenerating $TARGET a second time produced a different $EXT_DIR/.
  CI's porcelain guard would fail on this tag, so nothing was tagged.
  The build IS committed as $(git rev-parse --short HEAD).
  Recover with:  git checkout -- $EXT_DIR && git reset --hard HEAD~1"
fi
echo "  reproducible"

# ==========================================================================
# Phase 5 - tag and push
# ==========================================================================
tag_and_push() {
  STAGE="tag and push"
  # Preconditions restated here so a future reordering fails loudly instead of
  # publishing a tag whose extension/ was never committed.
  [ -n "${RELEASE_COMMIT:-}" ] || die "internal: tag_and_push before commit"
  [ "$(git rev-parse HEAD)" = "$RELEASE_COMMIT" ] \
    || die "HEAD moved after the release commit; refusing to tag"
  [ -z "$(git status --porcelain -- "$EXT_DIR")" ] \
    || die "$EXT_DIR/ is not committed; CI's porcelain guard would fail. Refusing to tag."
  [ -z "$(git status --porcelain -- schema.md)" ] \
    || die "schema.md is not committed; the tag would document an older schema. Refusing to tag."

  # The fast-forward check in phase 1 is tens of minutes stale by now.
  git fetch --quiet origin "$BRANCH" 2>/dev/null || true
  if [ -n "$UPSTREAM" ] && [ "$(git rev-list --count "HEAD..$UPSTREAM" 2>/dev/null || echo 0)" != "0" ]; then
    die "$UPSTREAM moved while the tests ran; the push would be rejected.
  The build is committed. Pull, re-run the harnesses, and re-run release.sh."
  fi

  if [ "$TAG_EXISTED" = "1" ]; then
    git tag -f "v$TARGET" >/dev/null
  else
    git tag "v$TARGET"
  fi
  echo "  tagged v$TARGET"

  # Branch first: a tag on a commit that is not on the branch still triggers the
  # workflow, which would then publish a release for an unreachable commit.
  if ! git push origin "$BRANCH"; then
    [ "$TAG_EXISTED" = "1" ] || git tag -d "v$TARGET" >/dev/null
    die "pushing $BRANCH was rejected; the local tag was removed so the next run
  does not force-push it. Pull, re-run the harnesses, and re-run release.sh."
  fi

  if [ "$TAG_EXISTED" = "1" ]; then
    git push --force origin "v$TARGET"
  else
    git push origin "v$TARGET"
  fi
  echo "  pushed v$TARGET"
}

echo
if [ "$SKIP_TESTS" = "1" ]; then
  cat >&2 <<EOF
--skip-tests was used, so nothing was proven locally.

  v$TARGET was NOT created and nothing was pushed. The regenerated build is
  committed as $(git rev-parse --short HEAD) and can be amended or reset:
    git reset --hard HEAD~1

  The split of responsibility is that the harnesses run HERE to prove the
  current state is green, and CI re-runs them to prove it is reproducible.
  Tagging without the local run makes CI the only check, which is exactly what
  the split exists to prevent.

  Re-run without --skip-tests to tag and push:
    ./release.sh $TARGET
EOF
  FINISHED=1; exit 1
fi

EXISTING_TAG_COMMIT=""
if [ "$TAG_EXISTED" = "1" ]; then
  EXISTING_TAG_COMMIT="$(git rev-parse "v$TARGET^{commit}")"
fi

if [ "$NOTHING_CHANGED" = "1" ] && [ "$EXISTING_TAG_COMMIT" = "$(git rev-parse HEAD)" ]; then
  if [ "$RERUN_CI" = "1" ]; then
    # Delete and re-push the remote tag rather than dispatching the workflow:
    # this produces a genuine push event and therefore runs the same code path a
    # real release does. A workflow_dispatch takes the other branch of "Resolve
    # version" and its bare actions/checkout would check out the default branch.
    echo "== Re-running CI for the existing v$TARGET =="
    git push origin ":refs/tags/v$TARGET"
    git push origin "v$TARGET"
    echo "  re-pushed v$TARGET; the workflow will run again"
  else
    cat >&2 <<EOF
release.sh: v$TARGET already points at HEAD ($(git rev-parse --short HEAD)) and
regenerating $TARGET changed nothing.

  Force-pushing a tag to the commit it already points at sends no ref update, so
  no push event is emitted, the release workflow does NOT run, and nothing would
  be republished. This run would be silently pointless.

  Pick one:
    - Nothing to do: the published v$TARGET already is this build.
    - Re-run the workflow against the same commit:
        ./release.sh $TARGET --rerun-ci
    - Change something first, then re-run release.sh.
EOF
    FINISHED=1; exit 1
  fi
else
  tag_and_push
fi

# ==========================================================================
# Hand over to CI
# ==========================================================================
# Two steps: sed -E has no lazy `+?`, so a single pattern keeps the `.git`.
REPO="$(git remote get-url origin 2>/dev/null | sed -E -e 's#\.git$##' -e 's#.*[:/]([^/]+/[^/]+)$#\1#' || true)"
cat <<EOF

Done locally. CI now rebuilds from a clean checkout and publishes.

  Watch it:      gh run watch --repo ${REPO:-<owner/repo>} \$(gh run list --repo ${REPO:-<owner/repo>} --workflow extension-release.yml --limit 1 --json databaseId -q '.[0].databaseId')
  Or open:       https://github.com/${REPO:-<owner/repo>}/actions/workflows/extension-release.yml
  When green:    gh release view v$TARGET --repo ${REPO:-<owner/repo>}

  The step to watch for is "Committed build must equal the regenerated one" -
  that is the reproducibility proof this whole split exists for.

  PGXN is NOT part of this and is permanent once done:
    ./scripts/pgxn-release.sh $TARGET
EOF

FINISHED=1
