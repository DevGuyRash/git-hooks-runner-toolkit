#!/usr/bin/env bats

load '../helpers/git_repo.sh'
load '../helpers/assertions.sh'

setup() {
  git_repo_setup
  git_repo_init
  installer=$(git_repo_installer_path)
}

teardown() {
  if [ -n "${restricted_dir:-}" ]; then
    chmod u+rwx "$restricted_dir"
  fi
  git_repo_teardown
}

make_part() {
  printf '#!/bin/sh\n# githooks-stage: %s\nexit 0\n' "$2" >"$1"
  chmod 755 "$1"
}

@test 'stage list succeeds with no staged parts after a default install' {
  run git_repo_exec "$installer" stage list
  assert_success
  assert_output_contains 'no hook parts staged'

  git_repo_exec "$installer" install
  [ -d "$GIT_REPO_WORK/.githooks/commit-msg.d" ]
  [ -d "$GIT_REPO_WORK/.githooks/pre-commit.d" ]
  run git_repo_exec "$installer" stage list
  assert_success
  [ "$output" = '[hook-runner] INFO: no hook parts staged' ]
}

@test 'stage list reports sorted parts across empty hooks including through the alias and global dry-run' {
  git_repo_exec "$installer" install
  parts="$GIT_REPO_BASE/local"
  mkdir "$parts"
  make_part "$parts/20-second.sh" post-merge
  make_part "$parts/10-first.sh" post-merge
  make_part "$parts/30-third.sh" pre-commit
  git_repo_exec "$installer" stage add "$parts"
  [ -d "$GIT_REPO_WORK/.githooks/commit-msg.d" ]
  [ -d "$GIT_REPO_WORK/.githooks/post-rewrite.d" ]
  [ -d "$GIT_REPO_WORK/.githooks/pre-push.d" ]

  expected=$(printf 'HOOK\tPART\npost-merge\t10-first.sh\npost-merge\t20-second.sh\npre-commit\t30-third.sh')
  run git_repo_exec "$installer" stage list
  assert_success
  [ "$output" = "$expected" ]

  run git_repo_exec "$installer" stage
  assert_success
  [ "$output" = "$expected" ]

  run git_repo_exec "$installer" --dry-run stage list
  assert_success
  [ "$output" = "$expected" ]
}

@test 'filtered stage list distinguishes populated and genuinely empty or missing hooks' {
  git_repo_exec "$installer" install
  parts="$GIT_REPO_BASE/local"
  mkdir "$parts"
  make_part "$parts/10-matching.sh" pre-commit
  git_repo_exec "$installer" stage add "$parts"

  run git_repo_exec "$installer" stage list pre-commit
  assert_success
  [ "$output" = "$(printf 'HOOK\tPART\npre-commit\t10-matching.sh')" ]

  run git_repo_exec "$installer" stage list commit-msg
  assert_success
  assert_output_contains 'no hook parts staged for commit-msg'

  run git_repo_exec "$installer" stage list pre-rebase
  assert_success
  assert_output_contains 'no hook parts staged for pre-rebase'
}

@test 'ephemeral stage list still reports the other hook after unstaging the first' {
  git_repo_exec "$installer" install --mode ephemeral --hooks commit-msg,pre-commit
  parts="$GIT_REPO_BASE/local"
  mkdir "$parts"
  make_part "$parts/10-earlier.sh" commit-msg
  make_part "$parts/20-later.sh" pre-commit
  git_repo_exec "$installer" stage add "$parts"
  run git_repo_exec "$installer" stage list
  assert_success
  [ "$output" = "$(printf 'HOOK\tPART\ncommit-msg\t10-earlier.sh\npre-commit\t20-later.sh')" ]

  git_repo_exec "$installer" stage unstage "$parts" --hook commit-msg
  [ -d "$GIT_REPO_WORK/.git/.githooks/parts/commit-msg.d" ]
  run git_repo_exec "$installer" stage list
  assert_success
  [ "$output" = "$(printf 'HOOK\tPART\npre-commit\t20-later.sh')" ]
}

@test 'stage list does not report unreadable hook parts as empty' {
  [ "$(id -u)" -ne 0 ] || skip 'requires normal user directory permissions'
  git_repo_exec "$installer" install --hooks pre-commit
  restricted_dir="$GIT_REPO_WORK/.githooks/pre-commit.d"
  make_part "$restricted_dir/10-unreadable.sh" pre-commit
  chmod 300 "$restricted_dir"

  run git_repo_exec "$installer" stage list
  assert_failure
  assert_output_contains 'unable to enumerate hook parts'
  assert_output_not_contains 'no hook parts staged'

  run git_repo_exec "$installer" stage list pre-commit
  assert_failure
  assert_output_contains 'unable to enumerate hook parts'
  assert_output_not_contains 'no hook parts staged'
}

@test 'stage list propagates a failed scan of the shared root' {
  [ "$(id -u)" -ne 0 ] || skip 'requires normal user directory permissions'
  git_repo_exec "$installer" install
  restricted_dir="$GIT_REPO_WORK/.githooks"
  chmod 300 "$restricted_dir"

  run git_repo_exec "$installer" stage list
  assert_failure
  assert_output_contains 'unable to enumerate staged hook directories'
  assert_output_not_contains 'no hook parts staged'

  run git_repo_exec "$installer" stage
  assert_failure
  assert_output_contains 'unable to enumerate staged hook directories'
}
