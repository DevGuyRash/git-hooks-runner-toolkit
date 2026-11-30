#!/usr/bin/env bats

load '../helpers/git_repo.sh'
load '../helpers/assertions.sh'

setup() {
  git_repo_setup
  installer=$(git_repo_installer_path)
}

teardown() {
  git_repo_teardown
}

write_hook() {
  printf '#!/bin/sh\nexit 0\n' >"$1"
  chmod "$2" "$1"
}

summary() {
  printf '%s\n' 'HOOK                STUB  PARTS'
  while [ "$#" -ge 3 ]; do
    printf '%-18s %-4s  %d\n' "$1" "$2" "$3"
    shift 3
  done
}

@test 'fresh Git templates do not appear as installed stubs' {
  template="$GIT_REPO_BASE/git template"
  mkdir -p "$template/hooks"
  write_hook "$template/hooks/pre-commit.sample" 755
  write_hook "$template/hooks/pre-push.sample" 755
  git_repo_git init -q --template="$template"
  [ -x "$GIT_REPO_WORK/.git/hooks/pre-commit.sample" ]

  run git_repo_exec "$installer" hooks list
  assert_success
  [ "$output" = '[hook-runner] INFO: no hooks detected' ]

  run git_repo_exec "$installer" hooks list pre-commit.sample
  assert_success
  [ "$output" = '[hook-runner] INFO: no hooks detected' ]
}

@test 'standard inventory lists a stub with staged parts exactly once and hides the runner' {
  git_repo_init
  git_repo_exec "$installer" install --hooks pre-commit
  [ -x "$GIT_REPO_WORK/.git/hooks/_runner.sh" ]
  write_hook "$GIT_REPO_WORK/.githooks/pre-commit.d/10-test.sh" 755
  write_hook "$GIT_REPO_WORK/.githooks/pre-commit.d/20-inactive.sh" 644
  mkdir -p "$GIT_REPO_WORK/.githooks/pre-push.d"
  write_hook "$GIT_REPO_WORK/.githooks/pre-push.d/10-staged.sh" 755
  expected=$(summary pre-commit yes 1 pre-push no 1)

  run git_repo_exec "$installer" hooks list
  assert_success
  [ "$output" = "$expected" ]

  run git_repo_exec "$installer" hooks
  assert_success
  [ "$output" = "$expected" ]

  run git_repo_exec "$installer" hooks list pre-commit
  assert_success
  [ "$output" = "$(summary pre-commit yes 1)" ]

  run git_repo_exec "$installer" hooks list _runner.sh
  assert_success
  [ "$output" = '[hook-runner] INFO: no hooks detected' ]
}

@test 'custom hooks path reports executable native hooks including symlinks and no inactive stubs' {
  git_repo_init
  git_repo_git config core.hooksPath 'active hooks'
  active="$GIT_REPO_WORK/active hooks"
  mkdir "$active"
  write_hook "$active/native-helper.sh" 755
  write_hook "$active/pre-commit" 755
  ln -s native-helper.sh "$active/post-checkout"
  write_hook "$active/commit-msg" 644
  write_hook "$GIT_REPO_WORK/.git/hooks/pre-push" 755

  run git_repo_exec "$installer" hooks list
  assert_success
  [ "$output" = "$(summary post-checkout yes 0 pre-commit yes 0)" ]

  run git_repo_exec "$installer" hooks list commit-msg
  assert_success
  [ "$output" = "$(summary commit-msg no 0)" ]

  run git_repo_exec "$installer" hooks list pre-push
  assert_success
  [ "$output" = "$(summary pre-push no 0)" ]
}

@test 'default and explicitly generated custom stubs remain visible without staged parts' {
  git_repo_init
  git_repo_exec "$installer" install
  run git_repo_exec "$installer" hooks list
  assert_success
  [ "$output" = "$(summary commit-msg yes 0 post-checkout yes 0 post-commit yes 0 post-merge yes 0 \
    post-rewrite yes 0 pre-commit yes 0 pre-push yes 0 prepare-commit-msg yes 0)" ]

  git_repo_exec "$installer" install --hooks developer-check
  rmdir "$GIT_REPO_WORK/.githooks/developer-check.d"
  run git_repo_exec "$installer" hooks list
  assert_success
  assert_output_contains 'developer-check    yes   0'
}

@test 'ephemeral inventory reports active stubs and counts in its staging root' {
  git_repo_init
  git_repo_exec "$installer" install --mode ephemeral --hooks pre-commit
  parts="$GIT_REPO_WORK/.git/.githooks/parts"
  mkdir -p "$parts/pre-commit.d" "$parts/post-merge.d"
  write_hook "$parts/pre-commit.d/10-test.sh" 755
  write_hook "$parts/post-merge.d/10-staged.sh" 755

  run git_repo_exec "$installer" hooks list
  assert_success
  [ "$output" = "$(summary post-merge no 1 pre-commit yes 1)" ]

  run git_repo_exec "$installer" hooks list post-merge
  assert_success
  [ "$output" = "$(summary post-merge no 1)" ]
}

@test 'bare repository inventory joins hooks and parts in the same root without duplicates' {
  git_repo_git init --bare -q "$GIT_REPO_REMOTE"
  ghr_in_repo "$GIT_REPO_REMOTE" "$GIT_REPO_HOME" "$installer" install --hooks pre-receive
  write_hook "$GIT_REPO_REMOTE/hooks/pre-receive.d/10-check.sh" 755
  write_hook "$GIT_REPO_REMOTE/hooks/update" 755

  run ghr_in_repo "$GIT_REPO_REMOTE" "$GIT_REPO_HOME" "$installer" hooks list
  assert_success
  [ "$output" = "$(summary pre-receive yes 1 update yes 0)" ]
}

write_native_marker() {
  mkdir -p "${1%/*}"
  printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$2" >"$1"
  chmod +x "$1"
}

prepare_linked_native_inspection() {
  git_repo_init
  linked="$GIT_REPO_BASE/linked checkout"
  git_repo_git worktree add -qb inspection "$linked"
  nested="$linked/deep folder"
  mkdir "$nested"
  linked_git=$(git_repo_git -C "$linked" rev-parse --absolute-git-dir)
  native_root="$GIT_REPO_WORK/.git/hooks"
  private_root="$linked_git/hooks"
  write_native_marker "$native_root/pre-commit" common-native
  write_native_marker "$private_root/post-merge" inactive-private
}

inspection_snapshot() {
  for directory in "$@"; do
    find "$directory" -type d -print
    find "$directory" -type f -exec cksum {} ';'
  done | LC_ALL=C sort
}

@test 'linked unset config show displays the native common hooks directory from a subdirectory' {
  prepare_linked_native_inspection
  inspection_snapshot "$GIT_REPO_WORK" "$linked" >"$GIT_REPO_BASE/before"
  [ "$(git_repo_git -C "$nested" hook run pre-commit 2>&1)" = common-native ]
  [ "$(git_repo_git -C "$nested" rev-parse --path-format=absolute --git-path hooks)" = "$native_root" ]
  for subcommand in show alias; do
    if [ "$subcommand" = alias ]; then
      run git_repo_exec "$installer" --repo "$nested" config
    else
      run git_repo_exec "$installer" --repo "$nested" config show
    fi
    assert_success
    assert_output_contains "core.hooksPath=<unset>"
    assert_output_contains "hooks_root=$native_root"
    assert_output_not_contains "hooks_root=$private_root"
  done
  inspection_snapshot "$GIT_REPO_WORK" "$linked" >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
}

@test 'linked unset inventory shows actual common dispatch and omits misleading private hooks' {
  prepare_linked_native_inspection
  git_repo_git config --local extensions.worktreeConfig true
  inspection_snapshot "$GIT_REPO_WORK" "$linked" >"$GIT_REPO_BASE/before"
  [ "$(git_repo_git -C "$linked" hook run pre-commit 2>&1)" = common-native ]
  run git_repo_git -C "$linked" hook run post-merge
  assert_failure
  run git_repo_exec "$installer" --repo "$linked" hooks list
  assert_success
  [ "$output" = "$(summary pre-commit yes 0)" ]
  run git_repo_exec "$installer" --repo "$linked" hooks
  assert_success
  [ "$output" = "$(summary pre-commit yes 0)" ]
  run git_repo_exec "$installer" --repo "$linked" hooks list pre-commit
  assert_success
  [ "$output" = "$(summary pre-commit yes 0)" ]
  run git_repo_exec "$installer" --repo "$linked" hooks list post-merge
  assert_success
  [ "$output" = "$(summary post-merge no 0)" ]
  inspection_snapshot "$GIT_REPO_WORK" "$linked" >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
}

@test 'linked configured relative and absolute roots and explicit empty behavior stay unchanged' {
  prepare_linked_native_inspection
  git_repo_git config --local extensions.worktreeConfig true
  local relative="configured hook folder" external="$GIT_REPO_BASE/absolute hook folder"
  write_native_marker "$linked/$relative/pre-commit" relative-native
  write_native_marker "$external/pre-commit" absolute-native

  git_repo_git -C "$linked" config --worktree core.hooksPath "$relative"
  inspection_snapshot "$GIT_REPO_WORK" "$linked" "$external" >"$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" --repo "$nested" config show
  assert_success
  assert_output_contains "hooks_root=$linked/$relative"
  run git_repo_exec "$installer" --repo "$nested" hooks list pre-commit
  assert_success
  [ "$output" = "$(summary pre-commit yes 0)" ]
  [ "$(git_repo_git -C "$nested" hook run pre-commit 2>&1)" = relative-native ]
  inspection_snapshot "$GIT_REPO_WORK" "$linked" "$external" >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"

  git_repo_git -C "$linked" config --worktree core.hooksPath "$external"
  inspection_snapshot "$GIT_REPO_WORK" "$linked" "$external" >"$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" --repo "$nested" config show
  assert_success
  assert_output_contains "hooks_root=$external"
  run git_repo_exec "$installer" --repo "$nested" hooks list pre-commit
  assert_success
  [ "$output" = "$(summary pre-commit yes 0)" ]
  [ "$(git_repo_git -C "$nested" hook run pre-commit 2>&1)" = absolute-native ]
  inspection_snapshot "$GIT_REPO_WORK" "$linked" "$external" >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"

  git_repo_git -C "$linked" config --worktree core.hooksPath ''
  inspection_snapshot "$GIT_REPO_WORK" "$linked" "$external" >"$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" --repo "$nested" config show
  assert_success
  assert_output_contains "hooks_root=$private_root"
  assert_output_not_contains "hooks_root=$native_root"
  run git_repo_exec "$installer" --repo "$nested" hooks list pre-commit
  assert_success
  [ "$output" = "$(summary pre-commit no 0)" ]
  inspection_snapshot "$GIT_REPO_WORK" "$linked" "$external" >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
}

@test 'ordinary, primary, bare, and separate metadata native defaults remain readable' {
  git_repo_init
  local separate="$GIT_REPO_BASE/separate checkout" metadata="$GIT_REPO_BASE/git metadata"
  local sibling="$GIT_REPO_BASE/sibling checkout" checkout expected
  git_repo_git init --bare -q "$GIT_REPO_REMOTE"
  git_repo_git init --separate-git-dir "$metadata" -q "$separate"
  write_native_marker "$GIT_REPO_WORK/.git/hooks/pre-commit" control-native
  write_native_marker "$GIT_REPO_REMOTE/hooks/pre-commit" control-native
  write_native_marker "$metadata/hooks/pre-commit" control-native

  for checkout in "$GIT_REPO_WORK" "$GIT_REPO_REMOTE" "$separate" "$GIT_REPO_WORK"; do
    expected=$(git_repo_git -C "$checkout" rev-parse --path-format=absolute --git-path hooks)
    inspection_snapshot "$checkout" "$metadata" >"$GIT_REPO_BASE/before"
    run git_repo_exec "$installer" --repo "$checkout" config show
    assert_success
    assert_output_contains "hooks_root=$expected"
    run git_repo_exec "$installer" --repo "$checkout" hooks list
    assert_success
    [ "$output" = "$(summary pre-commit yes 0)" ]
    [ "$(git_repo_git -C "$checkout" hook run pre-commit 2>&1)" = control-native ]
    inspection_snapshot "$checkout" "$metadata" >"$GIT_REPO_BASE/after"
    cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
    if [ "$checkout" = "$GIT_REPO_WORK" ] && [ ! -d "$sibling" ]; then
      git_repo_git worktree add -qb inspection-sibling "$sibling"
    fi
  done
}
