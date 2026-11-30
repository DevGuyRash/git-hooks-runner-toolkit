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
