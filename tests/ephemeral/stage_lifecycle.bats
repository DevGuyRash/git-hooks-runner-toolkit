#!/usr/bin/env bats

load '../helpers/git_repo.sh'
load '../helpers/assertions.sh'

setup() {
  git_repo_setup
  git_repo_init
  installer=$(git_repo_installer_path)
  active="$GIT_REPO_WORK/.git/.githooks"
  manifest="$active/manifest.sh"
  source_parts="$GIT_REPO_BASE/stage input"
  mkdir "$source_parts"
  printf '#!/bin/sh\n# githooks-stage: post-merge\nprintf "staged merge\\n"\n' >"$source_parts/10-merge.sh"
  chmod +x "$source_parts/10-merge.sh"
  git_repo_exec "$installer" install --mode ephemeral --hooks pre-commit
}

teardown() {
  git_repo_teardown
}

@test 'stage-created ephemeral dispatchers are recorded and repaired by update' {
  cp "$manifest" "$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" stage add "$source_parts" --dry-run
  assert_success
  cmp -s "$manifest" "$GIT_REPO_BASE/before"
  [ ! -e "$active/post-merge" ]
  run git_repo_exec "$installer" stage add "$source_parts"
  assert_success
  grep -Fxq "MANAGED_HOOKS='pre-commit post-merge'" "$manifest"
  diff -u <(grep -v '^MANAGED_HOOKS=' "$GIT_REPO_BASE/before") <(grep -v '^MANAGED_HOOKS=' "$manifest")
  cp "$manifest" "$GIT_REPO_BASE/after"
  run git_repo_exec "$installer" stage add "$source_parts"
  assert_success
  cmp -s "$manifest" "$GIT_REPO_BASE/after"
  run git_repo_git hook run post-merge -- 0
  assert_success
  assert_output_contains 'staged merge'
  mv "$active/post-merge" "$GIT_REPO_BASE/removed-generated-stub"
  run git_repo_exec "$installer" update --mode ephemeral
  assert_success
  grep -Fxq "MANAGED_HOOKS='pre-commit post-merge'" "$manifest"
  cmp -s "$source_parts/10-merge.sh" "$active/parts/post-merge.d/10-merge.sh"
  run git_repo_git hook run post-merge -- 0
  assert_success
  assert_output_contains 'staged merge'
}

@test 'staging does not enroll a pre-existing native hook' {
  printf '#!/bin/sh\nprintf "native merge\\n"\n' >"$active/post-merge"
  chmod +x "$active/post-merge"
  cp "$manifest" "$GIT_REPO_BASE/before"
  cp "$active/post-merge" "$GIT_REPO_BASE/native"
  run git_repo_exec "$installer" stage add "$source_parts"
  assert_success
  assert_output_contains 'replace unmanaged stub'
  cmp -s "$manifest" "$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" update --mode ephemeral
  assert_success
  cmp -s "$active/post-merge" "$GIT_REPO_BASE/native"
  run git_repo_git hook run post-merge -- 0
  assert_success
  assert_output_contains 'native merge'
  assert_output_not_contains 'staged merge'
}

@test 'a failed ownership write leaves no unrecorded dispatcher and permits staging again' {
  local failing_bin="$GIT_REPO_BASE/failing-bin"
  local real_mv
  real_mv=$(command -v mv)
  mkdir "$failing_bin"
  cat >"$failing_bin/mv" <<'SH'
#!/bin/sh
case "$1" in
  */manifest.sh.stage.*) exit 75 ;;
esac
exec "$REAL_MV" "$@"
SH
  chmod +x "$failing_bin/mv"
  cp "$manifest" "$GIT_REPO_BASE/before"
  run git_repo_exec "PATH=$failing_bin:$PATH" "REAL_MV=$real_mv" "$installer" stage add "$source_parts"
  assert_failure
  assert_output_contains 'could not record the staged dispatcher'
  cmp -s "$manifest" "$GIT_REPO_BASE/before"
  [ ! -e "$active/post-merge" ]
  [ -z "$(find "$active" -maxdepth 1 -name 'manifest.sh.stage.*' -print)" ]
  run git_repo_exec "$installer" stage add "$source_parts"
  assert_success
  grep -Fxq "MANAGED_HOOKS='pre-commit post-merge'" "$manifest"
  run git_repo_git hook run post-merge -- 0
  assert_success
  assert_output_contains 'staged merge'
}

@test 'stage refuses an inactive ephemeral installation before writing' {
  local native='.git/active elsewhere'
  mkdir -p "$GIT_REPO_WORK/$native"
  git_repo_git config --local core.hooksPath "$native"
  cp "$manifest" "$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" stage add "$source_parts"
  assert_failure
  assert_output_contains 'active hooks path'
  cmp -s "$manifest" "$GIT_REPO_BASE/before"
  [ ! -e "$active/parts/post-merge.d" ]
  [ ! -e "$GIT_REPO_WORK/$native/post-merge" ]
  [ "$(git_repo_git config --local --get core.hooksPath)" = "$native" ]
}

@test 'stage refuses an invalid ephemeral config scope before writing' {
  sed "s/^CORE_HOOKS_PATH_SCOPE='local'$/CORE_HOOKS_PATH_SCOPE='invalid'/" "$manifest" >"$GIT_REPO_BASE/invalid"
  cp "$GIT_REPO_BASE/invalid" "$manifest"
  run git_repo_exec "$installer" stage add "$source_parts"
  assert_failure
  assert_output_contains 'Invalid CORE_HOOKS_PATH_SCOPE'
  cmp -s "$manifest" "$GIT_REPO_BASE/invalid"
  [ ! -e "$active/parts/post-merge.d" ]
  [ ! -e "$active/post-merge" ]
  [ "$(git_repo_git config --local --get core.hooksPath)" = '.git/.githooks' ]
}

assert_stage_refuses_manifest_without_changes() {
  local expected="$1"
  cp -a "$active" "$GIT_REPO_BASE/before-root"
  cp "$GIT_REPO_WORK/.git/config" "$GIT_REPO_BASE/before-config"
  run git_repo_exec "$installer" stage add "$source_parts"
  assert_failure
  assert_output_contains "$expected"
  diff -r "$GIT_REPO_BASE/before-root" "$active"
  cmp -s "$GIT_REPO_BASE/before-config" "$GIT_REPO_WORK/.git/config"
  [ ! -e "$active/parts/post-merge.d" ]
  [ ! -e "$active/post-merge" ]
}

@test 'stage refuses an ephemeral manifest without its required version' {
  sed '/^VERSION=/d' "$manifest" >"$GIT_REPO_BASE/incomplete"
  cat "$GIT_REPO_BASE/incomplete" >"$manifest"
  assert_stage_refuses_manifest_without_changes 'no valid toolkit-owned ephemeral manifest'
}

@test 'stage refuses an ephemeral manifest without the previous hooks path record' {
  sed '/^PREVIOUS_CORE_HOOKS_PATH=/d' "$manifest" >"$GIT_REPO_BASE/incomplete"
  cat "$GIT_REPO_BASE/incomplete" >"$manifest"
  assert_stage_refuses_manifest_without_changes 'no valid toolkit-owned ephemeral manifest'
}

@test 'stage refuses multiple managed hook fields rather than rewriting an ambiguous manifest' {
  printf "MANAGED_HOOKS='pre-commit'\n" >>"$manifest"
  assert_stage_refuses_manifest_without_changes 'Invalid Ephemeral Mode manifest'
}
