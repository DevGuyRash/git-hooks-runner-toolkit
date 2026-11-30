#!/usr/bin/env bats

load '../helpers/git_repo.sh'
load '../helpers/assertions.sh'

setup() {
  git_repo_setup
  git_repo_init
  installer=$(git_repo_installer_path)
  target="$GIT_REPO_BASE/target checkout"
  sibling="$GIT_REPO_BASE/sibling checkout"
  shared_old="$GIT_REPO_BASE/shared old hooks"
  shared_new="$GIT_REPO_BASE/shared new hooks"
  target_old="$GIT_REPO_BASE/target old hooks"
  target_new="target new hooks"
}

teardown() {
  git_repo_teardown
}

write_hook() {
  mkdir -p "$1"
  printf '#!/bin/sh\nprintf "%%s\\n" "%s"\n' "$2" >"$1/pre-commit"
  chmod +x "$1/pre-commit"
}

prepare_linked() {
  git_repo_git worktree add -qb config-target "$target"
  git_repo_git worktree add -qb config-sibling "$sibling"
  write_hook "$shared_old" shared-old
  write_hook "$shared_new" shared-new
  write_hook "$target_old" target-old
  write_hook "$target/$target_new" target-new
  git_repo_git config --local core.hooksPath "$shared_old"
}

enable_target_override() {
  git_repo_git config --local extensions.worktreeConfig true
  git_repo_git -C "$target" config --worktree core.hooksPath "$target_old"
}

dispatch() {
  git_repo_git -C "$1" hook run pre-commit 2>&1
}

assert_linked_dispatch() {
  [ "$(dispatch "$GIT_REPO_WORK")" = "$1" ]
  [ "$(dispatch "$target")" = "$2" ]
  [ "$(dispatch "$sibling")" = "$3" ]
}

snapshot_checkouts() {
  for checkout in "$GIT_REPO_WORK" "$target" "$sibling"; do
    [ -d "$checkout" ] || continue
    find "$checkout" -type d -print
    find "$checkout" -type f -exec cksum {} ';'
  done | LC_ALL=C sort
}

@test 'standalone unscoped config still previews and writes the repository hooks path' {
  local previous="$GIT_REPO_WORK/.git/hooks"
  write_hook "$previous" plain-old
  write_hook "$GIT_REPO_WORK/plain new hooks" plain-new
  [ "$(dispatch "$GIT_REPO_WORK")" = plain-old ]
  snapshot_checkouts >"$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" --dry-run config set hooks-path 'plain new hooks'
  assert_success
  assert_output_contains 'DRY-RUN'
  snapshot_checkouts >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
  run git_repo_exec "$installer" config set hooks-path 'plain new hooks'
  assert_success
  [ "$(git_repo_git config --local --get core.hooksPath)" = 'plain new hooks' ]
  [ "$(dispatch "$GIT_REPO_WORK")" = plain-new ]
}

@test 'an unscoped masked linked write refuses before touching the target or siblings' {
  prepare_linked
  enable_target_override
  assert_linked_dispatch shared-old target-old shared-old
  snapshot_checkouts >"$GIT_REPO_BASE/before"
  for mode in preview actual; do
    if [ "$mode" = preview ]; then
      run git_repo_exec "$installer" --repo "$target" --dry-run config set hooks-path "$target_new"
    else
      run git_repo_exec "$installer" --repo "$target" config set hooks-path "$target_new"
    fi
    assert_failure
    assert_output_contains 'worktree override'
    assert_output_contains '--worktree'
    assert_output_contains '--local'
    snapshot_checkouts >"$GIT_REPO_BASE/after"
    cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
    assert_linked_dispatch shared-old target-old shared-old
  done
}

@test 'a masked primary checkout also refuses before changing linked siblings' {
  prepare_linked
  git_repo_git config --local extensions.worktreeConfig true
  git_repo_git config --worktree core.hooksPath "$target_old"
  assert_linked_dispatch target-old shared-old shared-old
  snapshot_checkouts >"$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" config set hooks-path "$shared_new"
  assert_failure
  assert_output_contains 'worktree override'
  snapshot_checkouts >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
  assert_linked_dispatch target-old shared-old shared-old
}

@test 'a masked standalone default refuses ordinary and preview writes' {
  write_hook "$shared_old" shared-old
  write_hook "$shared_new" shared-new
  write_hook "$target_old" target-old
  git_repo_git config --local extensions.worktreeConfig true
  git_repo_git config --local core.hooksPath "$shared_old"
  git_repo_git config --worktree core.hooksPath "$target_old"
  [ "$(dispatch "$GIT_REPO_WORK")" = target-old ]
  snapshot_checkouts >"$GIT_REPO_BASE/before"
  for preview in --dry-run ''; do
    run git_repo_exec "$installer" ${preview:+"$preview"} config set hooks-path "$shared_new"
    assert_failure
    assert_output_contains 'worktree override'
    snapshot_checkouts >"$GIT_REPO_BASE/after"
    cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
    [ "$(dispatch "$GIT_REPO_WORK")" = target-old ]
  done
}

@test 'a linked worktree empty override still masks repository configuration' {
  prepare_linked
  enable_target_override
  git_repo_git -C "$target" config --worktree core.hooksPath ''
  snapshot_checkouts >"$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" --repo "$target" config set hooks-path "$target_new"
  assert_failure
  assert_output_contains 'worktree override'
  snapshot_checkouts >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
  [ -z "$(git_repo_git -C "$target" config --worktree --get core.hooksPath)" ]
}

@test 'an included linked worktree override is not mistaken for unmasked local config' {
  prepare_linked
  git_repo_git config --local extensions.worktreeConfig true
  local included="$GIT_REPO_BASE/included worktree config"
  git_repo_git config --file "$included" core.hooksPath "$target_old"
  git_repo_git -C "$target" config --worktree include.path "$included"
  assert_linked_dispatch shared-old target-old shared-old
  snapshot_checkouts >"$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" --repo "$target" config set hooks-path "$target_new"
  assert_failure
  assert_output_contains 'worktree override'
  snapshot_checkouts >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
}

@test 'explicit worktree scope changes only the selected linked checkout' {
  prepare_linked
  enable_target_override
  snapshot_checkouts >"$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" --repo "$target" --dry-run config set --worktree hooks-path "$target_new"
  assert_success
  assert_output_contains 'DRY-RUN'
  assert_output_contains '--worktree'
  snapshot_checkouts >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"

  local target_config
  target_config="$(git_repo_git -C "$target" rev-parse --absolute-git-dir)/config.worktree"
  cp "$GIT_REPO_WORK/.git/config" "$GIT_REPO_BASE/shared-before"
  run git_repo_exec "$installer" --repo "$target" config set hooks-path "$target_new" --worktree
  assert_success
  [ -f "$target_config" ]
  [ "$(git_repo_git -C "$target" config --worktree --get core.hooksPath)" = "$target_new" ]
  cmp "$GIT_REPO_BASE/shared-before" "$GIT_REPO_WORK/.git/config"
  snapshot_checkouts >"$GIT_REPO_BASE/after"
  diff -u <(grep -Fv "$target_config" "$GIT_REPO_BASE/before") <(grep -Fv "$target_config" "$GIT_REPO_BASE/after")
  assert_linked_dispatch shared-old target-new shared-old
}

@test 'explicit local scope changes the shared value intentionally without overwriting the linked override' {
  prepare_linked
  enable_target_override
  local target_config
  target_config="$(git_repo_git -C "$target" rev-parse --absolute-git-dir)/config.worktree"
  cp "$target_config" "$GIT_REPO_BASE/target-before"
  run git_repo_exec "$installer" --repo "$target" config set --local hooks-path "$shared_new"
  assert_success
  [ "$(git_repo_git config --local --get core.hooksPath)" = "$shared_new" ]
  cmp "$GIT_REPO_BASE/target-before" "$target_config"
  assert_linked_dispatch shared-new target-old shared-new
}

@test 'an unmasked linked default retains the repository-wide behavior with or without the extension' {
  prepare_linked
  run git_repo_exec "$installer" --repo "$target" config set hooks-path "$shared_new"
  assert_success
  assert_linked_dispatch shared-new shared-new shared-new
  git_repo_git config --local extensions.worktreeConfig true
  run git_repo_exec "$installer" --repo "$target" config set hooks-path "$shared_old"
  assert_success
  assert_linked_dispatch shared-old shared-old shared-old
  [ ! -e "$(git_repo_git -C "$target" rev-parse --absolute-git-dir)/config.worktree" ]
}

@test 'a temporary command-scope path is not reported as an effective worktree override' {
  prepare_linked
  enable_target_override
  run git_repo_exec GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.hooksPath \
    "GIT_CONFIG_VALUE_0=$shared_old" "$installer" --repo "$target" config set hooks-path "$shared_new"
  assert_success
  # The temporary command configuration was only present during the setter.
  # Outside that call, the target keeps its worktree setting; the explicit
  # inherited configuration still follows the ordinary repository-local write.
  assert_linked_dispatch shared-new target-old shared-new
}

@test 'older Git without scope reporting still guards an override and allows an unmasked default' {
  prepare_linked
  enable_target_override
  local shims="$GIT_REPO_BASE/git-bin" real_git
  real_git=$(command -v git)
  mkdir "$shims"
  cat >"$shims/git" <<'SH'
#!/bin/sh
if [ "$1" = config ] && [ "$2" = --show-scope ]; then
  exit 129
fi
exec "$REAL_GIT" "$@"
SH
  chmod +x "$shims/git"
  snapshot_checkouts >"$GIT_REPO_BASE/before"
  run git_repo_exec "PATH=$shims:$PATH" "REAL_GIT=$real_git" "$installer" \
    --repo "$target" config set hooks-path "$shared_new"
  assert_failure
  assert_output_contains 'worktree override'
  snapshot_checkouts >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"

  git_repo_git -C "$target" config --worktree --unset core.hooksPath
  run git_repo_exec "PATH=$shims:$PATH" "REAL_GIT=$real_git" "$installer" \
    --repo "$target" config set hooks-path "$shared_new"
  assert_success
  assert_linked_dispatch shared-new shared-new shared-new
}

@test 'worktree scope requires a pre-enabled extension without changing either repository type' {
  for checkout in "$GIT_REPO_WORK" "$target"; do
    if [ "$checkout" = "$target" ]; then
      prepare_linked
    fi
    snapshot_checkouts >"$GIT_REPO_BASE/before"
    run git_repo_exec "$installer" --repo "$checkout" config set --worktree hooks-path "$target_new"
    assert_failure
    assert_output_contains 'extensions.worktreeConfig'
    snapshot_checkouts >"$GIT_REPO_BASE/after"
    cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
  done
}

@test 'conflicting scope flags are rejected without touching configuration' {
  prepare_linked
  enable_target_override
  snapshot_checkouts >"$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" --repo "$target" config set --local hooks-path "$target_new" --worktree
  assert_failure
  assert_output_contains 'mutually exclusive'
  snapshot_checkouts >"$GIT_REPO_BASE/after"
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_BASE/after"
}

@test 'explicit worktree scope also works in an opted-in standalone checkout' {
  write_hook "$GIT_REPO_WORK/plain worktree hooks" plain-worktree
  git_repo_git config --local extensions.worktreeConfig true
  cp "$GIT_REPO_WORK/.git/config" "$GIT_REPO_BASE/before"
  run git_repo_exec "$installer" config set --worktree hooks-path 'plain worktree hooks'
  assert_success
  cmp "$GIT_REPO_BASE/before" "$GIT_REPO_WORK/.git/config"
  [ "$(git_repo_git config --worktree --get core.hooksPath)" = 'plain worktree hooks' ]
  [ "$(dispatch "$GIT_REPO_WORK")" = plain-worktree ]
}
