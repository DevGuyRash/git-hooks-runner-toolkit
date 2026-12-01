#!/bin/sh
# TAP tests covering CLI ergonomics for install.sh subcommand-based staging (add).

set -eu

TEST_DIR=$(CDPATH= cd -- "$(dirname "$0")" && pwd)
REPO_ROOT=$(CDPATH= cd -- "${TEST_DIR}/.." && pwd)
LIB_PATH="${REPO_ROOT}/tests/lib/git_test_helpers.sh"
INSTALLER="${REPO_ROOT}/install.sh"

if [ ! -f "${LIB_PATH}" ]; then
  printf '1..0\n'
  printf '# Bail out! missing helper library at %s\n' "${LIB_PATH}" >&2
  exit 127
fi
if [ ! -x "${INSTALLER}" ]; then
  printf '1..0\n'
  printf '# Bail out! missing installer at %s\n' "${INSTALLER}" >&2
  exit 127
fi

. "${LIB_PATH}"

PASS=0
FAIL=0
TOTAL=0
TEST_FAILURE_DIAG=''

diag() {
  printf '# %s\n' "$*"
}

ok() {
  PASS=$((PASS + 1))
  printf 'ok %d - %s\n' "$TOTAL" "$1"
}

not_ok() {
  FAIL=$((FAIL + 1))
  printf 'not ok %d - %s\n' "$TOTAL" "$1"
  if [ "${2:-}" != '' ]; then
    diag "$2"
  fi
}

tap_plan() {
  printf '1..%d\n' "$1"
}

parse_tuple() {
  tuple_value=$1
  old_ifs=$IFS
  IFS='|'
  set -- $tuple_value
  IFS=$old_ifs
  parsed_base=$1
  parsed_repo=$2
  parsed_remote=$3
  parsed_home=$4
}

cleanup_and_return() {
  cleanup_target=$1
  cleanup_status=$2
  trap - EXIT
  ghr_cleanup_sandbox "$cleanup_target"
  return "$cleanup_status"
}

test_add_examples_sources_parts() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples; then
      TEST_FAILURE_DIAG='installer add examples failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    target="$parsed_repo/.githooks/pre-commit.d/git-crypt-enforce.sh"
    if [ ! -x "$target" ]; then
      TEST_FAILURE_DIAG='expected pre-commit example was not staged via add examples'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_add_for_specific_hook_filters() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --hook pre-commit; then
      TEST_FAILURE_DIAG='installer stage add examples with --hook failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    target="$parsed_repo/.githooks/pre-commit.d/git-crypt-enforce.sh"
    if [ ! -x "$target" ]; then
      TEST_FAILURE_DIAG='expected staged file missing after stage add with --hook pre-commit'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_stage_rejects_incomplete_source_traversal() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  scan_source="$parsed_base/custom source"
  scan_hidden="$scan_source/denied nested directory"
  scan_tmp="$parsed_base/stage-tmp"
  scan_parts="$parsed_repo/.githooks/pre-commit.d"
  scan_visible="$scan_source/10-visible.sh"
  scan_staged="$scan_parts/10-visible.sh"
  scan_out="$parsed_base/scan.out"
  scan_err="$parsed_base/scan.err"
  trap 'chmod u+rwx "$scan_hidden" 2>/dev/null || :; ghr_cleanup_sandbox "$parsed_base"' EXIT

  if ! ghr_git "$parsed_repo" "$parsed_home" init -q --template= ||
    ! mkdir -p "$scan_hidden" "$scan_tmp" "$scan_parts"; then
    TEST_FAILURE_DIAG='failed to prepare protected source fixture'
    cleanup_and_return "$parsed_base" 1
    return 1
  fi
  printf '#!/bin/sh\n# githooks-stage: pre-commit\nexit 0\n' >"$scan_visible"
  cp "$scan_visible" "$scan_hidden/20-hidden.sh"
  cp "$scan_visible" "$scan_staged"
  chmod u+x "$scan_visible" "$scan_hidden/20-hidden.sh" "$scan_staged"
  chmod 000 "$scan_hidden"
  if (cd "$scan_hidden") 2>/dev/null; then
    diag 'protected-source permission check skipped: this process can traverse mode 000'
    chmod u+rwx "$scan_hidden"
    cleanup_and_return "$parsed_base" 0
    return 0
  fi
  if LC_ALL=C find -L "$scan_source" -type f -perm -u+x -name '*.sh' -print >"$scan_out" 2>"$scan_err" ||
    ! grep -Fxq "$scan_visible" "$scan_out" ||
    ! grep -Fq 'Permission denied' "$scan_err"; then
    TEST_FAILURE_DIAG='native find did not produce partial results with a permission error'
    chmod u+rwx "$scan_hidden"
    cleanup_and_return "$parsed_base" 1
    return 1
  fi

  scan_rc=0
  for scan_mode in preview apply; do
    set --
    if [ "$scan_mode" = preview ]; then
      set -- --dry-run
    fi
    for scan_verb in add unstage; do
      scan_exit=0
      ghr_in_repo "$parsed_repo" "$parsed_home" TMPDIR="$scan_tmp" "$INSTALLER" \
        stage "$scan_verb" "$scan_source" --hook pre-commit "$@" >"$scan_out" 2>"$scan_err" ||
        scan_exit=$?
      if [ "$scan_exit" -ne 1 ]; then
        TEST_FAILURE_DIAG="stage $scan_verb $scan_mode did not fail on partial enumeration"
        scan_rc=1
        break
      fi
      if ! grep -Fq "unable to scan stage source: $scan_source" "$scan_err" ||
        ! grep -Fq 'Permission denied' "$scan_err"; then
        TEST_FAILURE_DIAG="stage $scan_verb $scan_mode did not report its traversal error"
        scan_rc=1
        break
      fi
      if grep -Eq 'PLAN:|dry-run complete|stage complete|unstage complete' "$scan_out" ||
        ! cmp -s "$scan_visible" "$scan_staged" ||
        [ -e "$parsed_repo/.githooks/_runner.sh" ] ||
        [ -e "$parsed_repo/.git/hooks/pre-commit" ] ||
        [ -n "$(find "$scan_tmp" -mindepth 1 -maxdepth 1 -print)" ]; then
        TEST_FAILURE_DIAG="stage $scan_verb $scan_mode retained or applied partial work"
        scan_rc=1
        break
      fi
    done
    [ "$scan_rc" -eq 0 ] || break
  done

  chmod u+rwx "$scan_hidden"
  cleanup_and_return "$parsed_base" "$scan_rc"
}

test_add_dry_run_prevents_changes() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --dry-run; then
      :
    else
      TEST_FAILURE_DIAG='installer add examples --dry-run failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if [ -e "$parsed_repo/.githooks" ] || [ -e "$parsed_repo/.git/hooks/pre-commit" ]; then
      TEST_FAILURE_DIAG='dry-run still created staged artefacts'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_add_with_for_hook_filters_sources() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --hook pre-commit; then
      TEST_FAILURE_DIAG='stage add with --hook command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    expected="$parsed_repo/.githooks/pre-commit.d/git-crypt-enforce.sh"
    if [ ! -x "$expected" ]; then
      TEST_FAILURE_DIAG='expected staged file missing for granular flags'
      rc=1
    fi
    if [ -e "$parsed_repo/.githooks/post-merge.d/dependency-sync.sh" ]; then
      TEST_FAILURE_DIAG='unexpected dependency-sync staged when filtering by hook pre-commit'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_add_dry_run_emits_plan_summary() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0
  summary_file="$parsed_repo/summary.out"

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --dry-run >"$summary_file"; then
      TEST_FAILURE_DIAG='stage add examples --dry-run summary command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    plan_lines=$(grep 'PLAN:' "$summary_file" || true)
    if [ -z "$plan_lines" ]; then
      TEST_FAILURE_DIAG='summary output missing PLAN lines'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_add_no_legacy_warnings() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0
  log_file="$parsed_repo/legacy.log"

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --dry-run >"$log_file" 2>&1; then
      :
    else
      TEST_FAILURE_DIAG='stage add examples --dry-run failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if grep -qi 'legacy' "$log_file"; then
      TEST_FAILURE_DIAG='unexpected legacy warning printed'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_add_with_csv_hook_filters() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --hook post-merge,post-rewrite; then
      TEST_FAILURE_DIAG='installer add examples with CSV hooks failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    post_merge_part="$parsed_repo/.githooks/post-merge.d/dependency-sync.sh"
    post_rewrite_part="$parsed_repo/.githooks/post-rewrite.d/dependency-sync.sh"
    meta_post_merge="$parsed_repo/.githooks/post-merge.d/metadata-apply.sh"
    meta_post_rewrite="$parsed_repo/.githooks/post-rewrite.d/metadata-apply.sh"
    if [ ! -x "$post_merge_part" ] || [ ! -x "$post_rewrite_part" ]; then
      TEST_FAILURE_DIAG='CSV hook filter did not stage dependency-sync for both hooks'
      rc=1
    elif [ ! -x "$meta_post_merge" ] || [ ! -x "$meta_post_rewrite" ]; then
      TEST_FAILURE_DIAG='CSV hook filter missed metadata apply script for one or more hooks'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_add_with_name_filter_selects_single_part() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --name git-crypt-enforce; then
      TEST_FAILURE_DIAG='stage add with --name git-crypt-enforce failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    target="$parsed_repo/.githooks/pre-commit.d/git-crypt-enforce.sh"
    if [ ! -x "$target" ]; then
      TEST_FAILURE_DIAG='name filter did not stage expected part'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    unexpected="$parsed_repo/.githooks/post-merge.d/dependency-sync.sh"
    if [ -e "$unexpected" ]; then
      TEST_FAILURE_DIAG='name filter staged unexpected dependency-sync part'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    meta_post_merge="$parsed_repo/.githooks/post-merge.d/metadata-apply.sh"
    if [ -e "$meta_post_merge" ]; then
      TEST_FAILURE_DIAG='name filter staged metadata apply despite mismatch'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

stage_name_expect_plan() {
  name_expected=$1
  shift
  if ! ghr_in_repo "$parsed_repo" "$parsed_home" TMPDIR="$name_tmp" "$INSTALLER" \
    "$@" >"$name_out" 2>"$name_err"; then
    TEST_FAILURE_DIAG="name-filter preview failed: $*"
    return 1
  fi
  name_found=$(sed -n 's/.*PLAN: hook=\([^ ]*\) name=\([^ ]*\) source=.*/\1 \2/p' "$name_out")
  if [ "$name_found" != "$name_expected" ]; then
    TEST_FAILURE_DIAG="unexpected name-filter plan: $*"
    return 1
  fi
  if [ -s "$name_err" ] || [ -e "$parsed_repo/.githooks" ] ||
    [ -e "$parsed_repo/.git/hooks/pre-commit" ] ||
    [ -n "$(find "$name_tmp" -mindepth 1 -maxdepth 1 -print)" ]; then
    TEST_FAILURE_DIAG="name-filter preview unexpectedly changed state: $*"
    return 1
  fi
}

test_stage_name_filter_lists_match_individual_patterns() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  name_source="$parsed_base/name sources"
  name_tmp="$parsed_base/name-tmp"
  name_out="$parsed_base/names.out"
  name_err="$parsed_base/names.err"
  if ! ghr_git "$parsed_repo" "$parsed_home" init -q --template= ||
    ! mkdir -p "$name_source" "$name_tmp"; then
    TEST_FAILURE_DIAG='failed to prepare name filter fixture'
    cleanup_and_return "$parsed_base" 1
    return 1
  fi
  printf '#!/bin/sh\n# githooks-stage: pre-push\nexit 0\n' >"$name_source/20-second.sh"
  printf '#!/bin/sh\n# githooks-stage: pre-commit\nexit 0\n' >"$name_source/10-first.sh"
  cp "$name_source/10-first.sh" "$name_source/30-omit.sh"
  chmod u+x "$name_source/10-first.sh" "$name_source/20-second.sh" "$name_source/30-omit.sh"
  : >"$parsed_repo/20-decoy.txt"
  name_both='pre-commit 10-first.sh
pre-push 20-second.sh'
  name_second='pre-push 20-second.sh'

  name_rc=0
  if ! stage_name_expect_plan "$name_both" stage add "$name_source" --name '20-*, 10-*' --dry-run ||
    ! stage_name_expect_plan "$name_both" stage add "$name_source" --part=20-second --name 10-first.sh --dry-run ||
    ! stage_name_expect_plan "$name_second" stage add "$name_source" --part '20-*,20-*' --dry-run ||
    ! stage_name_expect_plan "$name_second" stage add "$name_source" --name '20-*,10-*' --hook pre-push --dry-run ||
    ! stage_name_expect_plan "$name_both" stage unstage "$name_source" --name '10-first,20-second.sh' --dry-run ||
    ! stage_name_expect_plan '' stage unstage "$name_source" --name 'missing-*,absent-*' --dry-run; then
    name_rc=1
  fi
  cleanup_and_return "$parsed_base" "$name_rc"
}

test_add_with_name_glob_matches_multiple_parts() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --name 'metadata-*'; then
      TEST_FAILURE_DIAG="stage add with --name 'metadata-*' failed"
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    meta_post_merge="$parsed_repo/.githooks/post-merge.d/metadata-apply.sh"
    meta_post_rewrite="$parsed_repo/.githooks/post-rewrite.d/metadata-apply.sh"
    if [ ! -x "$meta_post_merge" ] || [ ! -x "$meta_post_rewrite" ]; then
      TEST_FAILURE_DIAG='glob name filter did not stage metadata apply for expected hooks'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    unexpected="$parsed_repo/.githooks/pre-commit.d/git-crypt-enforce.sh"
    if [ -e "$unexpected" ]; then
      TEST_FAILURE_DIAG='glob name filter staged unrelated pre-commit part'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_add_from_vendored_toolkit_skips_duplicate_runner_copy() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0
  stdout_log="$parsed_repo/stage.out"
  stderr_log="$parsed_repo/stage.err"

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  vendor_dir="$parsed_repo/.githooks"

  if [ "$rc" -eq 0 ]; then
    if ! mkdir -p "$vendor_dir"; then
      TEST_FAILURE_DIAG='failed to create vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! cp "$REPO_ROOT/install.sh" "$vendor_dir/install.sh"; then
      TEST_FAILURE_DIAG='failed to copy install.sh into vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! cp "$REPO_ROOT/_runner.sh" "$vendor_dir/_runner.sh"; then
      TEST_FAILURE_DIAG='failed to copy runner into vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! cp -R "$REPO_ROOT/lib" "$vendor_dir/"; then
      TEST_FAILURE_DIAG='failed to copy lib directory into vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! cp -R "$REPO_ROOT/examples" "$vendor_dir/"; then
      TEST_FAILURE_DIAG='failed to copy examples directory into vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! chmod 755 "$vendor_dir/install.sh" "$vendor_dir/_runner.sh"; then
      TEST_FAILURE_DIAG='failed to mark vendored scripts executable'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ghr_in_repo "$parsed_repo" "$parsed_home" ./.githooks/install.sh stage add examples --name 'git-crypt-enforce' >"$stdout_log" 2>"$stderr_log"; then
      :
    else
      TEST_FAILURE_DIAG=$(printf 'vendored stage add failed\nstdout:\n%s\nstderr:\n%s' "$(ghr_read_or_empty "$stdout_log")" "$(ghr_read_or_empty "$stderr_log")")
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    staged_part="$parsed_repo/.githooks/pre-commit.d/git-crypt-enforce.sh"
    if [ ! -x "$staged_part" ]; then
      TEST_FAILURE_DIAG='vendored stage add did not stage expected part'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_stage_remove_by_name() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --hook pre-commit; then
      TEST_FAILURE_DIAG='stage add examples --hook pre-commit failed before remove'
      rc=1
    fi
  fi

  part_path="$parsed_repo/.githooks/pre-commit.d/git-crypt-enforce.sh"

  if [ "$rc" -eq 0 ] && [ ! -f "$part_path" ]; then
    TEST_FAILURE_DIAG='expected staged part missing before removal'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage remove pre-commit git-crypt-enforce; then
      TEST_FAILURE_DIAG='stage remove command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ] && [ -f "$part_path" ]; then
    TEST_FAILURE_DIAG='stage remove did not delete targeted part'
    rc=1
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_unstage_removes_matching_parts() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --name 'dependency-sync'; then
      TEST_FAILURE_DIAG='stage add dependency-sync failed before unstage'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    for hook in post-merge post-rewrite post-checkout post-commit; do
      part_path="$parsed_repo/.githooks/${hook}.d/dependency-sync.sh"
      if [ ! -x "$part_path" ]; then
        TEST_FAILURE_DIAG="expected staged part missing for $hook before unstage"
        rc=1
        break
      fi
    done
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage unstage examples --name 'dependency-sync'; then
      TEST_FAILURE_DIAG='stage unstage dependency-sync failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    for hook in post-merge post-rewrite post-checkout post-commit; do
      part_path="$parsed_repo/.githooks/${hook}.d/dependency-sync.sh"
      if [ -e "$part_path" ]; then
        TEST_FAILURE_DIAG="unstage left dependency-sync in $hook"
        rc=1
        break
      fi
    done
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_unstage_dry_run_preserves_files() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0
  plan_file="$parsed_repo/unstage-plan.out"

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --name 'dependency-sync'; then
      TEST_FAILURE_DIAG='stage add dependency-sync failed before dry-run'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage unstage examples --name 'dependency-sync' --dry-run >"$plan_file"; then
      TEST_FAILURE_DIAG='stage unstage --dry-run command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    plan_lines=$(grep 'PLAN:' "$plan_file" || true)
    if [ -z "$plan_lines" ]; then
      TEST_FAILURE_DIAG='unstage dry-run missing PLAN output'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    for hook in post-merge post-rewrite post-checkout post-commit; do
      part_path="$parsed_repo/.githooks/${hook}.d/dependency-sync.sh"
      if [ ! -x "$part_path" ]; then
        TEST_FAILURE_DIAG="unstage dry-run removed file from $hook"
        rc=1
        break
      fi
    done
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_uninstall_does_not_remove_vendored_library() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0
  vendor_dir="$parsed_repo/.githooks"

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! mkdir -p "$vendor_dir"; then
      TEST_FAILURE_DIAG='failed to create vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! cp "$REPO_ROOT/install.sh" "$vendor_dir/install.sh"; then
      TEST_FAILURE_DIAG='failed to copy install.sh into vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! cp "$REPO_ROOT/_runner.sh" "$vendor_dir/_runner.sh"; then
      TEST_FAILURE_DIAG='failed to copy runner into vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! cp -R "$REPO_ROOT/lib" "$vendor_dir/"; then
      TEST_FAILURE_DIAG='failed to copy lib directory into vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! cp -R "$REPO_ROOT/examples" "$vendor_dir/"; then
      TEST_FAILURE_DIAG='failed to copy examples directory into vendored directory'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! chmod 755 "$vendor_dir/install.sh" "$vendor_dir/_runner.sh"; then
      TEST_FAILURE_DIAG='failed to chmod vendored scripts'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" ./.githooks/install.sh uninstall; then
      TEST_FAILURE_DIAG='vendored uninstall command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if [ ! -f "$vendor_dir/lib/common.sh" ]; then
      TEST_FAILURE_DIAG='vendored uninstall removed lib/common.sh'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" ./.githooks/install.sh stage add examples --name 'git-crypt-enforce'; then
      TEST_FAILURE_DIAG='vendored stage add failed after uninstall'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    staged_part="$parsed_repo/.githooks/pre-commit.d/git-crypt-enforce.sh"
    if [ ! -x "$staged_part" ]; then
      TEST_FAILURE_DIAG='vendored stage add did not stage expected part after uninstall'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_stage_list_outputs_entries() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0
  list_file="$parsed_repo/list.out"

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --hook pre-commit; then
      TEST_FAILURE_DIAG='stage add for list verification failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage list >"$list_file"; then
      TEST_FAILURE_DIAG='stage list command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! grep -q '^HOOK[[:space:]]\{1,\}PART$' "$list_file"; then
      TEST_FAILURE_DIAG='stage list output missing header'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! grep -q '^pre-commit[[:space:]]\{1,\}git-crypt-enforce\.sh$' "$list_file"; then
      TEST_FAILURE_DIAG='stage list output missing expected entry'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_stage_list_matches_supported_directory_symlinks() {
  TEST_FAILURE_DIAG='failed to initialize staged-directory fixture'
  tuple=$(ghr_mk_sandbox) || return 1
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  list_log="$parsed_base/symlink-list.out"
  rc=0

  if ! (
    ghr_init_repo "$parsed_repo" "$parsed_home" || exit 1
    shared="$parsed_repo/.githooks"
    linked="$parsed_base/shared parts"
    hidden="$parsed_base/hidden parts"
    empty="$parsed_base/empty parts"
    mkdir -p "$linked/nested" "$hidden" "$empty" "$shared/post-merge.d" \
      "$shared/workspace-preflight.d" || exit 1
    for path in "$linked/20-later.sh" "$linked/10-first.sh" \
      "$linked/nested/99-nested.sh" "$hidden/05-hidden.sh" \
      "$shared/post-merge.d/30-ordinary.sh" \
      "$shared/workspace-preflight.d/40-custom.sh" "$parsed_base/ignored.sh"; do
      printf '#!/bin/sh\nexit 0\n' >"$path" && chmod 755 "$path" || exit 1
    done
    : >"$shared/not-a-dir.d" || exit 1
    ln -s "$linked" "$shared/pre-commit.d" &&
      ln -s "$hidden" "$shared/.private.d" &&
      ln -s "$empty" "$shared/empty-hook.d" &&
      ln -s "$parsed_base/missing" "$shared/broken.d" &&
      ln -s "$parsed_base/ignored.sh" "$shared/file-hook.d" &&
      ln -s "$parsed_base/ignored.sh" "$linked/00-symlinked-script.sh" || exit 1

    expected=$(printf 'HOOK\tPART\n.private\t05-hidden.sh\npost-merge\t30-ordinary.sh\npre-commit\t10-first.sh\npre-commit\t20-later.sh\nworkspace-preflight\t40-custom.sh')
    actual=$(ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage list) || exit 1
    if [ "$actual" != "$expected" ]; then
      printf 'unexpected unfiltered stage listing:\n%s\n' "$actual"
      exit 1
    fi
    actual=$(ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" --dry-run stage list) || exit 1
    [ "$actual" = "$expected" ] || exit 1
    actual=$(ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage list pre-commit) || exit 1
    [ "$actual" = "$(printf 'HOOK\tPART\npre-commit\t10-first.sh\npre-commit\t20-later.sh')" ] || exit 1
    actual=$(ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage list empty-hook) || exit 1
    [ "$actual" = '[hook-runner] INFO: no hook parts staged for empty-hook' ] || exit 1
    for hook in broken file-hook not-a-dir; do
      if actual=$(ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage list "$hook" 2>&1); then
        printf 'explicitly requested invalid hook directory succeeded: %s\n' "$hook"
        exit 1
      fi
      printf '%s\n' "$actual" | grep -q 'hook directory path is not a usable directory' || exit 1
    done
  ) >"$list_log" 2>&1; then
    TEST_FAILURE_DIAG=$(cat "$list_log")
    rc=1
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_global_help_and_version() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0
  version_file="$parsed_repo/version.out"
  help_file="$parsed_repo/help.out"

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" --version >"$version_file"; then
      TEST_FAILURE_DIAG='--version command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! grep -q 'githooks-runner' "$version_file"; then
      TEST_FAILURE_DIAG='--version output missing identifier'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" --help stage >"$help_file"; then
      TEST_FAILURE_DIAG='--help stage command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! grep -q '^NAME' "$help_file"; then
      TEST_FAILURE_DIAG='--help stage output missing NAME header'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! grep -q 'SUBCOMMANDS' "$help_file"; then
      TEST_FAILURE_DIAG='--help stage output missing subcommand section'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_hooks_list_specific() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0
  hooks_file="$parsed_repo/hooks.out"

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add examples --hook pre-commit; then
      TEST_FAILURE_DIAG='stage add for hooks list failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" hooks list pre-commit >"$hooks_file"; then
      TEST_FAILURE_DIAG='hooks list pre-commit command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! grep -q '^HOOK' "$hooks_file"; then
      TEST_FAILURE_DIAG='hooks list output missing header'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! grep -q '^pre-commit' "$hooks_file"; then
      TEST_FAILURE_DIAG='hooks list output missing target hook'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_hooks_list_specific_requires_search_not_read() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  inventory_dir="$parsed_repo/active hooks"
  inventory_out="$parsed_base/inventory.out"
  inventory_err="$parsed_base/inventory.err"
  trap 'chmod u+rwx "$inventory_dir" 2>/dev/null || :; ghr_cleanup_sandbox "$parsed_base"' EXIT

  if ! ghr_git "$parsed_repo" "$parsed_home" init -q --template= ||
    ! ghr_git "$parsed_repo" "$parsed_home" config --local core.hooksPath 'active hooks' ||
    ! mkdir "$inventory_dir" ||
    ! printf '#!/bin/sh\nexit 0\n' >"$inventory_dir/pre-commit" ||
    ! chmod 700 "$inventory_dir/pre-commit" ||
    ! chmod 100 "$inventory_dir"; then
    TEST_FAILURE_DIAG='failed to prepare inventory permissions fixture'
    chmod u+rwx "$inventory_dir" 2>/dev/null || :
    cleanup_and_return "$parsed_base" 1
    return 1
  fi

  inventory_rc=0
  if [ -x "$inventory_dir" ] && [ ! -r "$inventory_dir" ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" hooks list pre-commit >"$inventory_out" 2>"$inventory_err" ||
      ! grep -Eq '^pre-commit[[:space:]]+yes[[:space:]]+0$' "$inventory_out" ||
      [ -s "$inventory_err" ]; then
      TEST_FAILURE_DIAG='exact hook lookup failed in searchable, unreadable directory'
      inventory_rc=1
    fi
  else
    diag 'search-only inventory check skipped: this process does not observe mode 100'
  fi
  if [ "$inventory_rc" -eq 0 ]; then
    if ! chmod 000 "$inventory_dir"; then
      TEST_FAILURE_DIAG='failed to deny search access to configured hooks directory'
      inventory_rc=1
    elif [ -x "$inventory_dir" ]; then
      diag 'denied inventory check skipped: this process can search mode 000'
    elif ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" hooks list pre-commit >"$inventory_out" 2>"$inventory_err" ||
      [ -s "$inventory_out" ] ||
      ! grep -Fq "not searchable: $inventory_dir" "$inventory_err"; then
      TEST_FAILURE_DIAG='exact hook lookup did not report the unsearchable configured directory'
      inventory_rc=1
    fi
  fi
  chmod u+rwx "$inventory_dir"
  cleanup_and_return "$parsed_base" "$inventory_rc"
}

test_stage_help_subcommands() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0
  help_stage_add="$parsed_repo/help-stage-add.out"
  help_stage_add_arg="$parsed_repo/help-stage-add-arg.out"

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage help add >"$help_stage_add"; then
      TEST_FAILURE_DIAG='stage help add command failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! grep -q 'githooks stage add - Copy hook parts' "$help_stage_add"; then
      TEST_FAILURE_DIAG='stage help add output missing MAN-style heading'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" stage add help >"$help_stage_add_arg"; then
      TEST_FAILURE_DIAG='stage add help invocation failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    if ! grep -q 'OPTIONS' "$help_stage_add_arg"; then
      TEST_FAILURE_DIAG='stage add help output missing OPTIONS section'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_install_repo_flag_targets_repo() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT
  rc=0

  if [ "$rc" -eq 0 ] && ! ghr_init_repo "$parsed_repo" "$parsed_home"; then
    TEST_FAILURE_DIAG='git init failed'
    rc=1
  fi

  if [ "$rc" -eq 0 ]; then
    if ! (cd "$parsed_base" && HOME="$parsed_home" XDG_CONFIG_HOME="$parsed_home/.config" \
      GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0 LC_ALL=C \
      "$INSTALLER" --repo "$parsed_repo" install >/dev/null 2>&1); then
      TEST_FAILURE_DIAG='installer --repo install failed'
      rc=1
    fi
  fi

  if [ "$rc" -eq 0 ]; then
    target="$parsed_repo/.git/hooks/_runner.sh"
    if [ ! -f "$target" ]; then
      TEST_FAILURE_DIAG='expected runner missing after --repo install'
      rc=1
    fi
  fi

  cleanup_and_return "$parsed_base" "$rc"
}

test_hooks_inspection_preserves_literal_configured_root() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT

  nested="$parsed_repo/nested folder"
  if ! ghr_git "$parsed_repo" "$parsed_home" init -q --template= ||
    ! mkdir "$nested" "$parsed_repo/release hooks" "$parsed_repo/release hooks " "$parsed_repo/ release hooks" ||
    ! printf '#!/bin/sh\nexit 0\n' >"$parsed_repo/release hooks/pre-push" ||
    ! printf '#!/bin/sh\nexit 0\n' >"$parsed_repo/release hooks /pre-commit" ||
    ! printf '#!/bin/sh\nexit 0\n' >"$parsed_repo/ release hooks/pre-commit" ||
    ! chmod 700 "$parsed_repo/release hooks/pre-push" "$parsed_repo/release hooks /pre-commit" "$parsed_repo/ release hooks/pre-commit"; then
    TEST_FAILURE_DIAG='failed to create literal configured hooks fixture'
    cleanup_and_return "$parsed_base" 1
    return 1
  fi

  for literal in 'release hooks ' ' release hooks' "$parsed_repo/release hooks "; do
    if ! ghr_git "$parsed_repo" "$parsed_home" config --local core.hooksPath "$literal" ||
      ! native_root=$(ghr_git "$nested" "$parsed_home" rev-parse --path-format=absolute --git-path hooks) ||
      [ ! -x "$native_root/pre-commit" ]; then
      TEST_FAILURE_DIAG='native Git did not resolve the literal configured directory'
      cleanup_and_return "$parsed_base" 1
      return 1
    fi
    if ! config_out=$(ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" --repo "$nested" config show) ||
      ! printf '%s\n' "$config_out" | grep -Fxq "[hook-runner] INFO: hooks_root=$native_root"; then
      TEST_FAILURE_DIAG='config show did not preserve the native literal path'
      cleanup_and_return "$parsed_base" 1
      return 1
    fi
    if ! inventory_out=$(ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" --repo "$nested" hooks list) ||
      ! printf '%s\n' "$inventory_out" | grep -Eq '^pre-commit[[:space:]]+yes[[:space:]]+0$' ||
      printf '%s\n' "$inventory_out" | grep -q '^pre-push[[:space:]]'; then
      TEST_FAILURE_DIAG='hook inventory reported the trimmed sibling rather than the configured directory'
      cleanup_and_return "$parsed_base" 1
      return 1
    fi
  done

  cleanup_and_return "$parsed_base" 0
}

test_standard_install_refuses_divergent_literal_hooks_root() {
  TEST_FAILURE_DIAG=''
  tuple=$(ghr_mk_sandbox) || {
    TEST_FAILURE_DIAG='failed to create sandbox'
    return 1
  }
  parse_tuple "$tuple"
  trap 'ghr_cleanup_sandbox "$parsed_base"' EXIT

  target="$parsed_repo/explicit hooks "
  sibling="$parsed_repo/explicit hooks"
  preview_out="$parsed_base/preview.out"
  preview_err="$parsed_base/preview.err"
  if ! ghr_git "$parsed_repo" "$parsed_home" init -q --template= ||
    ! mkdir "$target" "$sibling" ||
    ! printf '%s\n' 'protected fixture runner, not executable' >"$target/_runner.sh" ||
    ! ghr_git "$parsed_repo" "$parsed_home" config --local core.hooksPath 'explicit hooks '; then
    TEST_FAILURE_DIAG='failed to create distinct explicit and trimmed hook paths'
    cleanup_and_return "$parsed_base" 1
    return 1
  fi

  if ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" install --hooks pre-commit --dry-run >"$preview_out" 2>"$preview_err" ||
    [ -s "$preview_out" ] ||
    ! grep -Fq "configured hooks directory <$target> differs from standard install target <$sibling>" "$preview_err"; then
    TEST_FAILURE_DIAG='standard installer did not refuse its divergent target before planning'
    cleanup_and_return "$parsed_base" 1
    return 1
  fi
  if [ -e "$sibling/_runner.sh" ] ||
    ! grep -Fxq 'protected fixture runner, not executable' "$target/_runner.sh"; then
    TEST_FAILURE_DIAG='refused install modified hooks directories'
    cleanup_and_return "$parsed_base" 1
    return 1
  fi

  if ! rmdir "$sibling" || ! ln -s 'explicit hooks ' "$sibling"; then
    TEST_FAILURE_DIAG='failed to create equivalent fixture alias'
    cleanup_and_return "$parsed_base" 1
    return 1
  fi
  if ghr_in_repo "$parsed_repo" "$parsed_home" "$INSTALLER" install --hooks pre-commit --dry-run >"$preview_out" 2>"$preview_err" ||
    ! grep -Fq 'standard runner asset conflicts with an unmanaged or edited file' "$preview_err"; then
    TEST_FAILURE_DIAG='a same-directory alias did not reach ordinary asset admission'
    cleanup_and_return "$parsed_base" 1
    return 1
  fi

  cleanup_and_return "$parsed_base" 0
}

TOTAL_TESTS=25

tap_plan "$TOTAL_TESTS"

run_test() {
  description=$1
  fn_name=$2
  TOTAL=$((TOTAL + 1))
  if "$fn_name"; then
    ok "$description"
  else
    not_ok "$description" "$TEST_FAILURE_DIAG"
  fi
  TEST_FAILURE_DIAG=''
}

run_test 'stage add examples sources parts' test_add_examples_sources_parts
run_test 'stage add for specific hook filters examples' test_add_for_specific_hook_filters
run_test 'stage add --dry-run avoids filesystem changes' test_add_dry_run_prevents_changes
run_test 'stage add and unstage abort incomplete enumeration' test_stage_rejects_incomplete_source_traversal
run_test 'stage add with --hook filters sources' test_add_with_for_hook_filters_sources
run_test 'stage add --dry-run emits plan summary lines' test_add_dry_run_emits_plan_summary
run_test 'stage add interface does not print legacy warnings' test_add_no_legacy_warnings
run_test 'stage add with CSV hooks stages matching examples' test_add_with_csv_hook_filters
run_test 'stage add with --name filters to one part' test_add_with_name_filter_selects_single_part
run_test 'stage add with glob name filter stages matching scripts' test_add_with_name_glob_matches_multiple_parts
run_test 'stage name filters match CSV and repeated patterns without cwd expansion' test_stage_name_filter_lists_match_individual_patterns
run_test 'stage add from vendored toolkit skips duplicate runner copy' test_add_from_vendored_toolkit_skips_duplicate_runner_copy
run_test 'stage remove accepts bare names' test_stage_remove_by_name
run_test 'stage unstage removes matching parts' test_unstage_removes_matching_parts
run_test 'stage unstage --dry-run reports plan without changes' test_unstage_dry_run_preserves_files
run_test 'uninstall retains vendored library for restaging' test_uninstall_does_not_remove_vendored_library
run_test 'stage list prints header and entries' test_stage_list_outputs_entries
run_test 'stage list includes supported directory links and keeps listing boundaries' test_stage_list_matches_supported_directory_symlinks
run_test 'global help and version flags respond' test_global_help_and_version
run_test 'hooks list pre-commit shows summary' test_hooks_list_specific
run_test 'hooks list pre-commit reports search denial without requiring directory read' test_hooks_list_specific_requires_search_not_read
run_test 'read-only hook inspection keeps literal native configuration paths' test_hooks_inspection_preserves_literal_configured_root
run_test 'standard install refuses a divergent literal path before planning' test_standard_install_refuses_divergent_literal_hooks_root
run_test 'stage help supports MAN output' test_stage_help_subcommands
run_test 'install --repo targets alternate working directory' test_install_repo_flag_targets_repo

diag "Pass=${PASS} Fail=${FAIL} Total=$((PASS+FAIL))"
if [ "$FAIL" -eq 0 ]; then
  exit 0
fi
exit 1
