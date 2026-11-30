#!/usr/bin/env bats

load '../helpers/git_repo.sh'
load '../helpers/assertions.sh'

setup() {
  git_repo_setup
  git_repo_init
  installer=$(git_repo_installer_path)
}

teardown() {
  git_repo_teardown
}

make_part() {
  printf '#!/bin/sh\n# githooks-stage: pre-commit\n# %s\nexit 0\n' "$2" >"$1"
  chmod 755 "$1"
}

@test 'a quoted absolute stage source ignores its shorter sibling directory' {
  source_dir="$GIT_REPO_BASE/chosen parts"
  sibling="$GIT_REPO_BASE/chosen"
  mkdir "$source_dir" "$sibling"
  make_part "$source_dir/21-intended.sh" selected
  make_part "$sibling/21-other.sh" untouched
  staged="$GIT_REPO_WORK/.githooks/pre-commit.d"

  run git_repo_exec "$installer" stage add "$source_dir" --dry-run
  assert_success
  assert_output_contains "name=21-intended.sh source=$source_dir"
  assert_output_not_contains '21-other.sh'
  assert_file_not_exists "$staged"

  run git_repo_exec "$installer" stage add "$source_dir"
  assert_success
  cmp "$source_dir/21-intended.sh" "$staged/21-intended.sh"
  assert_file_not_exists "$staged/21-other.sh"
}

@test 'unstage from a path with spaces removes only parts selected by that path' {
  source_dir="$GIT_REPO_BASE/parts to remove"
  sibling="$GIT_REPO_BASE/parts"
  staged="$GIT_REPO_WORK/.githooks/pre-commit.d"
  mkdir -p "$source_dir" "$sibling" "$staged"
  make_part "$source_dir/21-selected.sh" selected
  make_part "$sibling/21-adjacent.sh" adjacent
  cp "$source_dir/21-selected.sh" "$sibling/21-adjacent.sh" "$staged/"

  run git_repo_exec "$installer" stage unstage "$source_dir" --dry-run
  assert_success
  assert_output_contains "name=21-selected.sh source=$source_dir"
  assert_output_not_contains '21-adjacent.sh'
  assert_file_exists "$staged/21-selected.sh"
  assert_file_exists "$staged/21-adjacent.sh"

  run git_repo_exec "$installer" stage unstage "$source_dir"
  assert_success
  assert_file_not_exists "$staged/21-selected.sh"
  cmp "$sibling/21-adjacent.sh" "$staged/21-adjacent.sh"
}

@test 'aliases and relative sources still stage from a vendored toolkit in a spaced checkout' {
  export GIT_REPO_WORK="$GIT_REPO_BASE/project repository"
  mkdir "$GIT_REPO_WORK"
  git_repo_init
  run git_repo_exec "$installer" bootstrap
  assert_success
  toolkit="$GIT_REPO_WORK/.githooks"
  staged="$toolkit/pre-commit.d"

  run git_repo_exec "$toolkit/install.sh" stage add examples --name sample-generated-config.sh
  assert_success
  cmp "$toolkit/examples/sample-generated-config.sh" "$staged/sample-generated-config.sh"

  mkdir "$toolkit/relative parts"
  cat >"$toolkit/relative parts/40-marker.sh" <<'PART'
#!/bin/sh
# githooks-stage: pre-commit
printf 'hook ran\n' >>"$GITHOOKS_REPO_ROOT/hook-marker"
PART
  chmod 755 "$toolkit/relative parts/40-marker.sh"
  run git_repo_exec "$toolkit/install.sh" stage add 'relative parts'
  assert_success
  run git_repo_git commit -q --allow-empty -m 'test: dispatch staged part'
  assert_success
  [ "$(cat "$GIT_REPO_WORK/hook-marker")" = 'hook ran' ]

  run git_repo_exec "$toolkit/install.sh" stage unstage 'relative parts'
  assert_success
  assert_file_not_exists "$staged/40-marker.sh"
  run git_repo_git commit -q --allow-empty -m 'test: verify removal'
  assert_success
  [ "$(cat "$GIT_REPO_WORK/hook-marker")" = 'hook ran' ]
}

@test 'stage all keeps its existing examples-then-hooks precedence with spaced source paths' {
  # The same basename is staged twice in source order on an ordinary install.
  toolkit="$GIT_REPO_BASE/toolkit copy"
  mkdir -p "$toolkit/examples" "$toolkit/hooks"
  cp "$installer" "$(git_repo_project_root)/_runner.sh" "$toolkit/"
  cp -R "$(git_repo_project_root)/lib" "$toolkit/"
  make_part "$toolkit/examples/21-shared.sh" examples
  make_part "$toolkit/hooks/21-shared.sh" hooks
  staged="$GIT_REPO_WORK/.githooks/pre-commit.d/21-shared.sh"

  run git_repo_exec "$toolkit/install.sh" stage add all --name 21-shared.sh --dry-run
  assert_success
  [ "$(printf '%s\n' "$output" | sed -n 's/.*PLAN: hook=pre-commit name=21-shared.sh source=\([^ ]*\) .*/\1/p')" = "$(printf 'examples\nhooks')" ]
  assert_file_not_exists "$staged"

  run git_repo_exec "$toolkit/install.sh" stage add all --name 21-shared.sh
  assert_success
  cmp "$toolkit/hooks/21-shared.sh" "$staged"
}
