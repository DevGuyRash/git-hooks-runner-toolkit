#!/bin/sh
# Verify standard runtime collisions through the CLI and real Git commits.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
BASE=$(mktemp -d "${TMPDIR:-/tmp}/githooks-collision-test.XXXXXX")
trap 'rm -rf "$BASE"' EXIT
mkdir -p "$BASE/home" "$BASE/parts"
export HOME="$BASE/home" GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_COUNT=0
export GIT_AUTHOR_NAME='Hook Fixture' GIT_COMMITTER_NAME='Hook Fixture'
export GIT_AUTHOR_EMAIL=fixture@example.invalid GIT_COMMITTER_EMAIL=fixture@example.invalid
INSTALLER="$ROOT/install.sh"

fail() { printf 'not ok - %s\n' "$*" >&2; cat "$BASE/output" >&2; exit 1; }
init_fixture() {
  git init -q "$BASE/$1"
  cd "$BASE/$1"
}
commit_fixture() {
  git commit -q --allow-empty -m "$1" >> "$BASE/output" 2>&1
}
assert_conflict() {
  conflict_target=$1
  shift
  if "$@" > "$BASE/output" 2>&1; then
    commit_fixture 'check Git after unexpected success' || fail "$* succeeded and broke the native Git hook"
    fail "$* succeeded despite the conflict at $conflict_target"
  fi
  grep -Fq "$conflict_target" "$BASE/output" || fail 'conflict omitted its destination'
  grep -Fq -- '--force' "$BASE/output" || fail 'conflict omitted the explicit replacement option'
}

cat > "$BASE/parts/10-record.sh" <<'PART'
#!/bin/sh
# githooks-stage: pre-commit
echo 'toolkit hook ran' >> managed.log
PART
chmod +x "$BASE/parts/10-record.sh"

case_id=0
for kind in helper runner; do
  for verb in install update stage; do
    init_fixture "$kind-$verb"
    hooks=.git/hooks
    if [ "$kind" = runner ]; then
      hooks='.team hooks'
      git config --local core.hooksPath "$hooks"
    fi
    mkdir -p "$hooks/lib"
    if [ "$kind" = helper ]; then
      target="$hooks/lib/common.sh"
      cat > "$target" <<'LIB'
record_native() { echo 'native hook ran' >> native.log; }
LIB
      cat > "$hooks/pre-commit" <<'HOOK'
#!/bin/sh
. "$(dirname "$0")/lib/common.sh"
record_native
HOOK
    else
      target="$hooks/_runner.sh"
      cat > "$target" <<'RUNNER'
#!/bin/sh
echo 'native hook ran' >> native.log
RUNNER
      chmod +x "$target"
      cat > "$hooks/pre-commit" <<'HOOK'
#!/bin/sh
exec "$(dirname "$0")/_runner.sh" "$@"
HOOK
    fi
    chmod +x "$hooks/pre-commit"
    cp "$target" "$BASE/native-before"
    cp "$hooks/pre-commit" "$BASE/stub-before"
    cp .git/config "$BASE/config-before"
    commit_fixture before || fail 'native hook did not run before the operation'
    case "$verb" in
      install) set -- "$INSTALLER" install --hooks post-merge ;;
      update) set -- "$INSTALLER" update ;;
      stage) set -- "$INSTALLER" stage add "$BASE/parts" ;;
    esac
    assert_conflict "$PWD/$target" "$@" --dry-run
    assert_conflict "$PWD/$target" "$@"
    cmp -s "$BASE/native-before" "$target" || fail 'conflict changed the native support file'
    cmp -s "$BASE/stub-before" "$hooks/pre-commit" || fail 'conflict changed the native hook'
    cmp -s "$BASE/config-before" .git/config || fail 'conflict changed Git settings'
    [ ! -e .githooks ] && [ ! -e "$hooks/post-merge" ] &&
      [ ! -e .git/githooks-runner-standard-helpers ] || fail 'conflict left a partial installation'
    case "$kind" in
      helper) [ ! -e "$hooks/_runner.sh" ] || fail 'conflict left a runner' ;;
      runner) [ ! -e "$hooks/lib/common.sh" ] || fail 'conflict left a library' ;;
    esac
    commit_fixture after || fail 'protected native hook stopped working'
    [ "$(wc -l < native.log | tr -d '[:space:]')" = 2 ] || fail 'native hook did not run before and after'
    case_id=$((case_id + 1))
    printf 'ok %d - %s refuses a native %s without changing the repository\n' "$case_id" "$verb" "$kind"
  done
done

new="$BASE/new toolkit"
mkdir "$new"
cp "$ROOT/install.sh" "$ROOT/_runner.sh" "$new/"
cp -R "$ROOT/lib" "$new/"
for name in _runner.sh lib/common.sh lib/watch-configured-actions.sh; do
  printf '\n# fixture toolkit update\n' >> "$new/$name"
done

init_fixture edited-install
"$INSTALLER" install --hooks commit-msg > "$BASE/output" 2>&1
hooks=.git/hooks
cat >> "$hooks/lib/common.sh" <<'LIB'
record_native() { echo 'native hook ran' >> native.log; }
LIB
cat > "$hooks/pre-commit" <<'HOOK'
#!/bin/sh
. "$(dirname "$0")/lib/common.sh"
record_native
HOOK
chmod +x "$hooks/pre-commit"
cp "$hooks/lib/common.sh" "$BASE/edited-before"
cp "$hooks/_runner.sh" "$BASE/runner-before"
cp .git/githooks-runner-standard-helpers "$BASE/receipts-before"
commit_fixture before || fail 'native hook did not use the edited helper'
assert_conflict "$PWD/$hooks/lib/common.sh" "$new/install.sh" update --dry-run
assert_conflict "$PWD/$hooks/lib/common.sh" "$new/install.sh" update
cmp -s "$BASE/edited-before" "$hooks/lib/common.sh" || fail 'update clobbered the edited helper'
cmp -s "$BASE/runner-before" "$hooks/_runner.sh" || fail 'a helper conflict partially refreshed the runner'
cmp -s "$BASE/receipts-before" .git/githooks-runner-standard-helpers || fail 'a conflict modified the receipts'
commit_fixture after || fail 'protected project edit no longer works'
[ "$(wc -l < native.log | tr -d '[:space:]')" = 2 ] || fail 'native hook failed to run twice'
printf 'ok 7 - edited managed libraries are protected before any other artifact is refreshed\n'

for kind in recorded legacy; do
  init_fixture "$kind"
  "$INSTALLER" stage add "$BASE/parts" > "$BASE/output" 2>&1
  commit_fixture before || fail 'original managed hook did not run'
  if [ "$kind" = legacy ]; then
    # Prior installs wrote these same assets and stubs but had no receipts.
    rm -f .git/githooks-runner-standard-helpers
    cd "$BASE"
    mv "$BASE/legacy" "$BASE/moved legacy"
    cd "$BASE/moved legacy"
  fi
  "$new/install.sh" update --dry-run > "$BASE/output" 2>&1 || fail "dry run could not plan $kind upgrade"
  cmp -s "$ROOT/_runner.sh" .git/hooks/_runner.sh || fail 'dry run changed runner'
  "$new/install.sh" update > "$BASE/output" 2>&1 || fail "could not upgrade $kind install"
  cmp -s "$new/_runner.sh" .git/hooks/_runner.sh || fail 'managed runner was not upgraded'
  for name in common.sh watch-configured-actions.sh; do
    for lib in .git/hooks/lib .githooks/lib; do
      cmp -s "$new/lib/$name" "$lib/$name" || fail "managed $lib/$name was not upgraded"
    done
  done
  commit_fixture after || fail 'upgraded managed hook failed'
  [ "$(wc -l < managed.log | tr -d '[:space:]')" = 2 ] || fail 'managed part did not run across upgrade'
done
printf 'ok 8 - recorded and recognized legacy installs remain upgradeable, including after relocation\n'

init_fixture forced
mkdir -p .git/hooks/lib
printf 'local regular helper\n' > .git/hooks/lib/common.sh
printf 'local regular runner\n' > .git/hooks/_runner.sh
"$INSTALLER" install --hooks pre-commit --force --dry-run > "$BASE/output" 2>&1 || fail 'force preview'
[ "$(cat .git/hooks/lib/common.sh)" = 'local regular helper' ] || fail 'force preview changed a helper'
"$INSTALLER" install --hooks pre-commit --force > "$BASE/output" 2>&1 || fail 'force install'
cmp -s "$ROOT/_runner.sh" .git/hooks/_runner.sh || fail 'force did not replace the runner'
cmp -s "$ROOT/lib/common.sh" .git/hooks/lib/common.sh || fail 'force did not replace the helper'
commit_fixture after || fail 'explicit force replacement did not leave Git usable'
printf 'ok 9 - --force still permits deliberate replacement of conflicting regular files\n'

init_fixture linked
mkdir -p .git/hooks/lib
printf 'repository owner data\n' > "$BASE/linked-file"
ln -s "$BASE/linked-file" .git/hooks/lib/common.sh
if "$INSTALLER" install --hooks pre-commit --force > "$BASE/output" 2>&1; then
  fail 'force accepted a linked collision'
fi
[ -L .git/hooks/lib/common.sh ] && [ "$(cat "$BASE/linked-file")" = 'repository owner data' ] &&
  [ ! -e .git/hooks/_runner.sh ] && [ ! -e .githooks ] || fail 'linked conflict touched the repository'
printf 'ok 10 - force does not follow symlinks to replace file contents\n'
printf '1..10\n'
