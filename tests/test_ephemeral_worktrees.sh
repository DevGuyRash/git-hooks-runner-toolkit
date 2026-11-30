#!/bin/sh
set -eu
ROOT=$(CDPATH='' cd -- "$(dirname "$0")/.." && pwd -P)
INSTALLER=${INSTALLER:-$ROOT/install.sh}
S=$(mktemp -d "${TMPDIR:-/tmp}/githooks-worktrees.XXXXXX")
trap 'rm -rf "$S"' EXIT HUP INT TERM
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null
export GIT_AUTHOR_NAME=Test GIT_COMMITTER_NAME=Test
export GIT_AUTHOR_EMAIL=test@example.invalid GIT_COMMITTER_EMAIL=test@example.invalid
export TRACE="$S/trace"
REAL_MV=$(command -v mv)
export REAL_MV
mkdir "$S/bin"
cat > "$S/bin/mv" <<'SH'
#!/bin/sh
case $* in
  *manifest.sh.tmp.*) echo 'injected manifest failure' >&2; exit 73 ;;
esac
exec "$REAL_MV" "$@"
SH
chmod +x "$S/bin/mv"

hook() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\nprintf "%%s\\n" "%s" >> "$TRACE"\nexit 42\n' "$2" > "$1"
  chmod +x "$1"
}
setup() {
  base="$S/$1"
  main="$base/main"
  a="$base/linked A"
  b="$base/linked B"
  git init -q "$main"
  git -C "$main" commit --allow-empty -qm seed
  git -C "$main" worktree add -qb a "$a"
  git -C "$main" worktree add -qb b "$b"
  hook "$base/shared hooks/pre-commit" shared
  git -C "$main" config --local core.hooksPath "$base/shared hooks"
  git -C "$main" config extensions.worktreeConfig true
  cp "$main/.git/config" "$base/shared.config"
  target=$a
  original=shared
}
select_target() {
  target=$1
  gitdir=$(git -C "$target" rev-parse --absolute-git-dir)
  managed="$gitdir/.githooks"
}
prior() {
  case $1 in
    absent) original=shared ;;
    empty) git -C "$target" config --worktree core.hooksPath ''; original=disabled ;;
    custom)
      hook "$base/prior hooks/pre-commit" custom
      git -C "$target" config --worktree core.hooksPath "$base/prior hooks"
      original=custom
      ;;
  esac
}
run_installer() {
  (cd "$target" && "$INSTALLER" "$@" --mode ephemeral) > "$S/install.log" 2>&1 || {
    cat "$S/install.log" >&2
    return 1
  }
}
commit() {
  tree=$1
  want=$2
  : > "$TRACE"
  before=$(git -C "$tree" rev-parse HEAD)
  status=0
  git -C "$tree" commit --allow-empty -qm probe > "$S/commit.log" 2>&1 || status=$?
  if [ "$want" = disabled ]; then
    [ "$status" -eq 0 ] && [ ! -s "$TRACE" ]
  else
    [ "$status" -ne 0 ] && [ "$(cat "$TRACE")" = "$want" ] &&
      [ "$(git -C "$tree" rev-parse HEAD)" = "$before" ]
  fi || {
    cat "$S/commit.log" >&2
    printf 'Expected %s hook in %s; status=%s trace=<%s>\n' "$want" "$tree" "$status" "$(cat "$TRACE")" >&2
    exit 1
  }
}
all_commits() {
  for tree in "$main" "$a" "$b"; do
    want=shared
    if [ "$tree" = "$target" ]; then want=$1; fi
    commit "$tree" "$want"
  done
  cmp "$base/shared.config" "$main/.git/config"
}
activate() {
  run_installer install --hooks pre-commit
  hook "$managed/parts/pre-commit.d/10-block.sh" active
  [ "$(git -C "$target" config --worktree --get core.hooksPath)" = "$managed" ]
  grep -qx "CORE_HOOKS_PATH_SCOPE='worktree'" "$managed/manifest.sh"
}
original_config() {
  case $original in
    shared) ! git -C "$target" config --worktree --get core.hooksPath ;;
    disabled) [ "$(git -C "$target" config --worktree --get core.hooksPath)" = '' ] ;;
    custom) [ "$(git -C "$target" config --worktree --get core.hooksPath)" = "$base/prior hooks" ] ;;
  esac
}
fail_publication() {
  if (PATH="$S/bin:$PATH"; export PATH; run_installer "$@"); then
    echo 'Expected manifest failure' >&2
    exit 1
  fi
  grep -q 'injected manifest failure' "$S/install.log"
}

for location in main linked; do
  for state in absent empty custom; do
    setup "$location-$state"
    if [ "$location" = main ]; then select_target "$main"; else select_target "$a"; fi
    prior "$state"
    all_commits "$original"
    activate
    all_commits active
    run_installer install --hooks pre-commit
    all_commits active
    run_installer update
    all_commits active
    cp "$managed/manifest.sh" "$base/manifest"
    cp "$gitdir/config.worktree" "$base/worktree.config"
    run_installer update --dry-run
    run_installer uninstall --dry-run
    grep -q 'DRY-RUN: remove' "$S/install.log"
    if grep -Eq 'hooks path cleared|core.hooksPath restored to its original configuration' "$S/install.log"; then
      echo 'Uninstall preview claimed to have changed configuration' >&2
      exit 1
    fi
    cmp "$base/manifest" "$managed/manifest.sh"
    cmp "$base/worktree.config" "$gitdir/config.worktree"
    all_commits active
    run_installer uninstall
    grep -q 'core.hooksPath restored to its original configuration' "$S/install.log"
    [ ! -e "$managed" ]
    original_config
    all_commits "$original"
    run_installer uninstall
    original_config
    all_commits "$original"
    printf 'ok - %s %s scope survives install/reinstall/update/uninstall without changing siblings\n' "$location" "$state"
  done
done

for state in absent empty custom; do
  setup "fail-$state"
  select_target "$a"
  prior "$state"
  fail_publication install --hooks pre-commit
  [ ! -e "$managed" ]
  original_config
  all_commits "$original"
  activate
  cp "$managed/manifest.sh" "$base/manifest"
  for action in install update; do
    fail_publication "$action"
    [ "$(git -C "$target" config --worktree --get core.hooksPath)" = "$managed" ]
    cmp "$base/manifest" "$managed/manifest.sh"
    all_commits active
  done
  mkdir -p "$managed/config"
  cp "$ROOT/examples/config/watch-configured-actions.yml" "$managed/config/watch-configured-actions.yml"
  : > "$gitdir/config.worktree.lock"
  for action in update uninstall; do
    if run_installer "$action"; then echo 'Expected locked config failure' >&2; exit 1; fi
    cmp "$ROOT/examples/config/watch-configured-actions.yml" "$managed/config/watch-configured-actions.yml"
    cmp "$base/manifest" "$managed/manifest.sh"
    all_commits active
  done
  rm "$gitdir/config.worktree.lock"
  run_installer uninstall
  original_config
  all_commits "$original"
  printf 'ok - %s scoped publication failure and config-lock retry\n' "$state"
done

setup inherited-support
select_target "$a"
mkdir -p "$base/shared hooks/config"
cp "$ROOT/examples/config/watch-configured-actions.yml" "$base/shared hooks/config/watch-configured-actions.yml"
for state in absent empty custom; do
  git -C "$target" config --worktree --unset core.hooksPath 2>/dev/null || true
  prior "$state"
  run_installer uninstall
  grep -q 'Ephemeral Mode not installed; nothing to uninstall' "$S/install.log"
  if grep -Eq 'hooks path cleared|core.hooksPath restored to its original configuration' "$S/install.log"; then
    echo 'Absent ephemeral root claimed to have changed configuration' >&2
    exit 1
  fi
  original_config
  all_commits "$original"
  cmp "$ROOT/examples/config/watch-configured-actions.yml" "$base/shared hooks/config/watch-configured-actions.yml"
  activate
  run_installer uninstall
  run_installer uninstall
  original_config
  all_commits "$original"
  cmp "$ROOT/examples/config/watch-configured-actions.yml" "$base/shared hooks/config/watch-configured-actions.yml"
done
printf 'ok - no-install and repeated uninstall preserve inherited shared support config\n'

for scope in inherited worktree; do
  setup "unowned-$scope"
  select_target "$a"
  original=shared
  if [ "$scope" = inherited ]; then
    git -C "$main" config --local core.hooksPath "$managed"
  else
    git -C "$target" config --worktree core.hooksPath "$managed"
    original=native
    cp "$gitdir/config.worktree" "$base/worktree.config"
  fi
  cp "$main/.git/config" "$base/shared.config"
  hook "$managed/pre-commit" "$original"
  cp "$managed/pre-commit" "$base/owned-hook"
  printf 'native user configuration\n' > "$managed/native.conf"
  cp "$managed/native.conf" "$base/owned-support"
  [ ! -e "$managed/manifest.sh" ]
  all_commits "$original"
  for action in uninstall install update; do
    for preview in dry-run actual; do
      if [ "$preview" = dry-run ]; then set -- --dry-run; else set --; fi
      if [ "$action" = install ] || [ "$action" = update ]; then set -- "$@" --force; fi
      if run_installer "$action" "$@"; then
        echo "Unowned $scope root accepted $action ($preview)" >&2
        exit 1
      fi
      grep -q 'Refusing Ephemeral Mode changes' "$S/install.log"
      cmp "$base/owned-hook" "$managed/pre-commit"
      cmp "$base/owned-support" "$managed/native.conf"
      [ -x "$managed/pre-commit" ] && [ ! -e "$managed/manifest.sh" ] && [ ! -e "$managed/_runner.sh" ]
      if [ "$scope" = inherited ]; then
        [ ! -e "$gitdir/config.worktree" ]
      else
        cmp "$base/worktree.config" "$gitdir/config.worktree"
      fi
      all_commits "$original"
    done
  done
  printf 'ok - unowned %s native root refuses lifecycle changes without disabling Git hooks\n' "$scope"
done

for shape in invalid-manifest linked-manifest linked-root dangling-root; do
  setup "$shape"
  select_target "$a"
  hook "$base/native storage/pre-commit" native
  authored="$base/toolkit-looking manifest"
  {
    printf "VERSION='1'\nINSTALL_MODE='ephemeral'\nCORE_HOOKS_PATH_SCOPE='worktree'\n"
    printf "ACTIVE_CORE_HOOKS_PATH='%s'\n" "$managed"
    printf "PREVIOUS_CORE_HOOKS_PATH=''\n"
  } > "$authored"
  cp "$authored" "$base/manifest.backup"
  case $shape in
    invalid-manifest)
      hook "$managed/pre-commit" native
      printf "INSTALL_MODE='ephemeral'\n" > "$managed/manifest.sh"
      cp "$managed/manifest.sh" "$base/invalid.backup"
      ;;
    linked-manifest)
      hook "$managed/pre-commit" native
      ln -s "$authored" "$managed/manifest.sh"
      ;;
    linked-root)
      cp "$authored" "$base/native storage/manifest.sh"
      ln -s "$base/native storage" "$managed"
      ;;
    dangling-root) ln -s "$base/missing native root" "$managed" ;;
  esac
  # Keep dispatch through the repository's original shared path; the
  # unexpected destination need not be active to deserve preservation.
  for action in install update uninstall; do
    if run_installer "$action"; then echo "$shape accepted $action" >&2; exit 1; fi
    grep -q 'Refusing Ephemeral Mode changes' "$S/install.log"
    cmp "$base/manifest.backup" "$authored"
    [ ! -e "$gitdir/config.worktree" ] && [ ! -e "$managed/_runner.sh" ]
    case $shape in
      invalid-manifest) cmp "$base/invalid.backup" "$managed/manifest.sh" ;;
      linked-manifest) [ -L "$managed/manifest.sh" ] ;;
      linked-root) [ -L "$managed" ] && cmp "$authored" "$managed/manifest.sh" ;;
      dangling-root) [ -L "$managed" ] && [ ! -e "$managed" ] ;;
    esac
    all_commits shared
  done
  printf 'ok - %s stays unowned through all lifecycle commands\n' "$shape"
done

for location in main linked; do
  setup "disabled-$location"
  if [ "$location" = main ]; then select_target "$main"; else select_target "$a"; fi
  git -C "$main" config --unset extensions.worktreeConfig
  cp "$main/.git/config" "$base/shared.config"
  if run_installer install --hooks pre-commit; then echo 'Unsafe shared install succeeded' >&2; exit 1; fi
  grep -q 'requires extensions.worktreeConfig=true' "$S/install.log"
  [ ! -e "$managed" ] && [ ! -e "$gitdir/config.worktree" ]
  all_commits shared
  printf 'ok - disabled extension refuses %s install without mutation\n' "$location"

  git -C "$main" config extensions.worktreeConfig true
  cp "$main/.git/config" "$base/shared.config"
  mkdir -p "$managed"
  {
    printf "VERSION='1'\nINSTALL_MODE='ephemeral'\n"
    printf "ACTIVE_CORE_HOOKS_PATH='%s'\n" "$managed"
    printf "PREVIOUS_CORE_HOOKS_PATH=''\nMANAGED_HOOKS='pre-commit'\n"
  } > "$managed/manifest.sh"
  cp "$managed/manifest.sh" "$base/manifest"
  for action in install update uninstall; do
    if run_installer "$action"; then echo 'Ambiguous legacy install accepted' >&2; exit 1; fi
    grep -q 'Legacy shared-scope' "$S/install.log"
    cmp "$base/manifest" "$managed/manifest.sh"
    [ ! -e "$managed/_runner.sh" ] && [ ! -e "$gitdir/config.worktree" ]
    all_commits shared
  done
  printf 'ok - legacy shared %s manifest refuses all lifecycle writes\n' "$location"
done

setup extension-removed
select_target "$a"
activate
git -C "$main" config --unset extensions.worktreeConfig
cp "$main/.git/config" "$base/shared.config"
cp "$managed/manifest.sh" "$base/manifest"
cp "$gitdir/config.worktree" "$base/worktree.config"
for action in install update uninstall; do
  if run_installer "$action"; then echo 'Disabled scoped installation accepted' >&2; exit 1; fi
  cmp "$base/manifest" "$managed/manifest.sh"
  cmp "$base/worktree.config" "$gitdir/config.worktree"
  all_commits shared
done
printf 'ok - disabling extension never falls back to shared config\n'

base="$S/separate"
target="$base/work"
mkdir -p "$base"
git init -q --separate-git-dir "$base/git metadata" "$target"
git -C "$target" commit --allow-empty -qm seed
select_target "$target"
hook "$gitdir/hooks/pre-commit" original
commit "$target" original
run_installer install --hooks pre-commit
hook "$managed/parts/pre-commit.d/10-block.sh" active
[ "$(git -C "$target" config --local --get core.hooksPath)" = "$managed" ]
commit "$target" active
run_installer update
commit "$target" active
run_installer uninstall
[ ! -e "$managed" ]
! git -C "$target" config --local --get core.hooksPath
! git -C "$target" config --get extensions.worktreeConfig
commit "$target" original
printf 'ok - separate Git directory uses an absolute path without enabling extensions\n'
