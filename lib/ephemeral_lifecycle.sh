#!/bin/sh
# Ephemeral Mode lifecycle helpers. Provides install, refresh, and uninstall
# flows that keep toolkit assets under .git/.githooks without touching tracked
# files, while snapshotting and restoring the prior hooks configuration.

# shellcheck disable=SC2155
GITHOOKS_EPHEMERAL_VERSION=${GITHOOKS_EPHEMERAL_VERSION:-1}

# Return 0 when global DRY_RUN flag is enabled.
ephemeral_in_dry_run() {
  if [ "${DRY_RUN:-0}" -eq 1 ]; then
    return 0
  fi
  return 1
}

# Resolve the toolkit root for runner/library sources.
ephemeral_toolkit_root() {
  if [ -n "${GITHOOKS_EPHEMERAL_TOOLKIT_DIR:-}" ]; then
    printf '%s\n' "${GITHOOKS_EPHEMERAL_TOOLKIT_DIR}"
    return 0
  fi
  if [ -n "${SCRIPT_DIR:-}" ]; then
    printf '%s\n' "${SCRIPT_DIR}"
    return 0
  fi
  githooks_die "Ephemeral lifecycle requires SCRIPT_DIR or GITHOOKS_EPHEMERAL_TOOLKIT_DIR"
}

# Determine the on-disk root (absolute) hosting ephemeral artefacts.
ephemeral_root_dir() {
  _ephemeral_git_dir=$(githooks_repo_git_dir)
  printf '%s/.githooks\n' "${_ephemeral_git_dir%/}"
}

ephemeral_manifest_path() {
  printf '%s/manifest.sh\n' "$(ephemeral_root_dir)"
}

ephemeral_root_present() {
  [ -e "$1" ] || [ -L "$1" ]
}

# The reserved path is not proof of ownership. Never adopt an existing
# native directory, or follow a linked root/manifest to claim its contents.
ephemeral_check_root_ownership() {
  EPHEMERAL_ROOT_OWNED=0
  _ephemeral_ownership_root=$(ephemeral_root_dir)
  if ! ephemeral_root_present "${_ephemeral_ownership_root}"; then
    return 0
  fi
  _ephemeral_ownership_manifest="${_ephemeral_ownership_root}/manifest.sh"
  if [ -L "${_ephemeral_ownership_root}" ] || [ ! -d "${_ephemeral_ownership_root}" ] ||
    [ -L "${_ephemeral_ownership_manifest}" ] || [ ! -f "${_ephemeral_ownership_manifest}" ] ||
    [ "$(ephemeral_manifest_get INSTALL_MODE || true)" != ephemeral ] ||
    [ -z "$(ephemeral_manifest_get VERSION || true)" ] ||
    [ -z "$(ephemeral_manifest_get ACTIVE_CORE_HOOKS_PATH || true)" ] ||
    ! ephemeral_manifest_get PREVIOUS_CORE_HOOKS_PATH >/dev/null ||
    ! ephemeral_manifest_get MANAGED_HOOKS >/dev/null; then
    githooks_die "Refusing Ephemeral Mode changes at ${_ephemeral_ownership_root}: the existing path has no valid toolkit-owned ephemeral manifest. Preserve it or move it aside manually before trying again. No files or settings were changed."
  fi
  EPHEMERAL_ROOT_OWNED=1
}

# Git's --local config is shared by linked worktrees. Never migrate that
# shared configuration implicitly, or let --worktree silently fall back to it.
ephemeral_prepare_config_scope() {
  _ephemeral_common=$(git rev-parse --git-common-dir) || return 1
  _ephemeral_common=$(CDPATH='' cd -- "${_ephemeral_common}" && pwd -P) || return 1
  _ephemeral_git=$(CDPATH='' cd -- "$(githooks_repo_git_dir)" && pwd -P) || return 1
  _ephemeral_shared=0
  if [ "${_ephemeral_git}" != "${_ephemeral_common}" ]; then
    _ephemeral_shared=1
  else
    for _ephemeral_worktree in "${_ephemeral_common}"/worktrees/*; do
      if [ -f "${_ephemeral_worktree}/gitdir" ]; then
        _ephemeral_shared=1
        break
      fi
    done
  fi
  _ephemeral_worktree_config=$(git config --local --bool --get extensions.worktreeConfig 2>/dev/null || true)
  if [ "${_ephemeral_shared}" -eq 1 ] && [ "${_ephemeral_worktree_config}" != true ]; then
    githooks_die 'Ephemeral Mode with linked worktrees requires extensions.worktreeConfig=true. Review Git worktree configuration first; no settings were migrated. See docs/ephemeral-mode.md.'
  fi
  if [ -f "$(ephemeral_manifest_path)" ]; then
    EPHEMERAL_CONFIG_SCOPE=$(ephemeral_manifest_get CORE_HOOKS_PATH_SCOPE || printf 'local')
  elif [ "${_ephemeral_worktree_config}" = true ]; then
    EPHEMERAL_CONFIG_SCOPE=worktree
  else
    EPHEMERAL_CONFIG_SCOPE=local
  fi
  case ${EPHEMERAL_CONFIG_SCOPE} in
    worktree)
      if [ "${_ephemeral_worktree_config}" != true ]; then
        githooks_die 'This installation requires extensions.worktreeConfig=true; refusing to write shared config while it is disabled.'
      fi
      ;;
    local)
      if [ "${_ephemeral_shared}" -eq 1 ]; then
        githooks_die 'Legacy shared-scope ephemeral installation in a repository with linked worktrees. Recover its original shared hooks configuration before reinstalling; see docs/ephemeral-mode.md.'
      fi
      ;;
    *) githooks_die 'Invalid CORE_HOOKS_PATH_SCOPE in ephemeral manifest' ;;
  esac
}

ephemeral_git_config() {
  git config "--${EPHEMERAL_CONFIG_SCOPE}" "$@"
}

# Value to store in core.hooksPath for non-bare and bare repositories.
ephemeral_hooks_config_value() {
  if [ "${EPHEMERAL_CONFIG_SCOPE}" = worktree ] ||
    { ! githooks_is_bare_repo && [ ! -d "$(githooks_repo_top)/.git" ]; }; then
    ephemeral_root_dir
    return 0
  fi
  if githooks_is_bare_repo; then
    printf '%s\n' '.githooks'
    return 0
  fi
  printf '%s\n' '.git/.githooks'
}

# Absolute directory Git will read hook scripts from after install.
ephemeral_hooks_path_absolute() {
  _ephemeral_git_dir=$(githooks_repo_git_dir)
  if githooks_is_bare_repo; then
    printf '%s/.githooks\n' "${_ephemeral_git_dir%/}"
    return 0
  fi
  printf '%s/.githooks\n' "${_ephemeral_git_dir%/}"
}


ephemeral_manifest_roots() {
  if command -v ephemeral_overlay_roots_serialized >/dev/null 2>&1; then
    _ephemeral_overlay_serial=$(ephemeral_overlay_roots_serialized)
    if [ -n "${_ephemeral_overlay_serial}" ]; then
      printf '%s\n' "${_ephemeral_overlay_serial}"
      return 0
    fi
  fi
  _ephemeral_primary_root=$(ephemeral_root_dir)
  printf '%s\n' "${_ephemeral_primary_root}"
}

ephemeral_runner_target() {
  printf '%s/_runner.sh\n' "$(ephemeral_root_dir)"
}

ephemeral_common_library_target() {
  printf '%s/lib/common.sh\n' "$(ephemeral_root_dir)"
}

ephemeral_lib_dir() {
  printf '%s/lib\n' "$(ephemeral_root_dir)"
}

ephemeral_current_hooks_path() {
  ephemeral_git_config --get core.hooksPath 2>/dev/null
}

ephemeral_shell_quote() {
  _ephemeral_value=${1-}
  printf "'%s'\n" "$(printf '%s' "${_ephemeral_value}" | sed "s/'/'\"'\"'/g")"
}

ephemeral_manifest_get() {
  _ephemeral_key=$1
  _ephemeral_manifest=$(ephemeral_manifest_path)
  # Some CLI paths consult the manifest before checking lifecycle ownership.
  # Even these read-only lookups must not follow an unowned link.
  if [ -L "${_ephemeral_manifest%/*}" ] || [ -L "${_ephemeral_manifest}" ] || [ ! -f "${_ephemeral_manifest}" ]; then
    return 1
  fi
  _ephemeral_line=$(grep -E "^${_ephemeral_key}=" "${_ephemeral_manifest}" 2>/dev/null | tail -1 || true)
  if [ -z "${_ephemeral_line}" ]; then
    return 1
  fi
  _ephemeral_value=${_ephemeral_line#*=}
  _ephemeral_value=${_ephemeral_value#\'}
  _ephemeral_value=${_ephemeral_value%\'}
  printf '%s\n' "$(printf '%s' "${_ephemeral_value}" | sed "s/'\"'\"'/'/g")"
  return 0
}

# Older manifests did not distinguish an unset local key from an empty value.
# Retain their historical empty-means-unset interpretation, without recapturing
# the active toolkit path on refresh. New manifests record presence explicitly.
ephemeral_manifest_previous_hooks_path_set() {
  if _ephemeral_saved_set=$(ephemeral_manifest_get PREVIOUS_CORE_HOOKS_PATH_SET); then
    case ${_ephemeral_saved_set} in
      0|1) printf '%s\n' "${_ephemeral_saved_set}" ;;
      *) githooks_die 'Invalid PREVIOUS_CORE_HOOKS_PATH_SET in ephemeral manifest' ;;
    esac
  elif [ -n "${1-}" ]; then
    printf '1\n'
  else
    printf '0\n'
  fi
}

ephemeral_manifest_write() {
  _ephemeral_previous=$1
  _ephemeral_active=$2
  _ephemeral_hooks=$3
  _ephemeral_action=$4
  _ephemeral_previous_set=$5
  _ephemeral_manifest=$(ephemeral_manifest_path)
  if ephemeral_in_dry_run; then
    githooks_log_info "DRY-RUN: write manifest ${_ephemeral_manifest}"
    return 0
  fi
  _ephemeral_root_dir=$(ephemeral_root_dir)
  if [ ! -d "${_ephemeral_root_dir}" ]; then
    githooks_mkdir_p "${_ephemeral_root_dir}"
  fi
  _ephemeral_timestamp=$(date -u '+%Y-%m-%dT%H:%M:%SZ' 2>/dev/null || date '+%Y-%m-%dT%H:%M:%SZ')
  _ephemeral_tmp="${_ephemeral_manifest}.tmp.$$"
  _ephemeral_precedence=$(ephemeral_precedence_mode)
  _ephemeral_roots=$(ephemeral_manifest_roots)
  {
    printf 'VERSION=%s\n' "$(ephemeral_shell_quote "${GITHOOKS_EPHEMERAL_VERSION}")"
    printf 'INSTALL_MODE=%s\n' "'ephemeral'"
    printf 'LAST_ACTION=%s\n' "$(ephemeral_shell_quote "${_ephemeral_action}")"
    printf 'UPDATED_AT=%s\n' "$(ephemeral_shell_quote "${_ephemeral_timestamp}")"
    printf 'CORE_HOOKS_PATH_SCOPE=%s\n' "$(ephemeral_shell_quote "${EPHEMERAL_CONFIG_SCOPE}")"
    printf 'PREVIOUS_CORE_HOOKS_PATH_SET=%s\n' "$(ephemeral_shell_quote "${_ephemeral_previous_set}")"
    printf 'PREVIOUS_CORE_HOOKS_PATH=%s\n' "$(ephemeral_shell_quote "${_ephemeral_previous}")"
    printf 'ACTIVE_CORE_HOOKS_PATH=%s\n' "$(ephemeral_shell_quote "${_ephemeral_active}")"
    printf 'MANAGED_HOOKS=%s\n' "$(ephemeral_shell_quote "${_ephemeral_hooks}")"
    printf 'PRECEDENCE_MODE=%s\n' "$(ephemeral_shell_quote "${_ephemeral_precedence}")"
    printf 'ROOTS=%s\n' "$(ephemeral_shell_quote "${_ephemeral_roots}")"
  } >"${_ephemeral_tmp}" || githooks_die "Failed to build manifest ${_ephemeral_tmp}"
  mv "${_ephemeral_tmp}" "${_ephemeral_manifest}" || githooks_die "Failed to publish manifest ${_ephemeral_manifest}"
  githooks_chmod 600 "${_ephemeral_manifest}"
}

# Staging may enroll a new dispatcher only in the active installation whose
# own config scope still points to the recorded path.
ephemeral_stage_manifest() (
  _stage_root=$(ephemeral_root_dir)
  _stage_manifest="${_stage_root}/manifest.sh"
  [ "$1" = "${_stage_root}" ] ||
    githooks_die 'The active hooks path is not this Ephemeral Mode installation; restore its hooks path before staging.'
  ephemeral_check_root_ownership || return 1
  [ "${EPHEMERAL_ROOT_OWNED}" -eq 1 ] ||
    githooks_die 'Ephemeral Mode staging requires its own regular manifest.'
  # The shared guard admits valid owned roots; rewriting the manifest also
  # needs exactly one line so it cannot change an ambiguous managed list.
  [ "$(grep -c '^MANAGED_HOOKS=' "${_stage_manifest}")" = 1 ] ||
    githooks_die 'Invalid Ephemeral Mode manifest; cannot record staged dispatchers.'
  ephemeral_prepare_config_scope || return 1
  _stage_recorded_path=$(ephemeral_manifest_get ACTIVE_CORE_HOOKS_PATH) ||
    githooks_die 'Ephemeral Mode manifest does not record an active hooks path.'
  if [ -z "${_stage_recorded_path}" ] || [ "$(ephemeral_current_hooks_path)" != "${_stage_recorded_path}" ]; then
    githooks_die 'The recorded active hooks path is not configured in this Ephemeral Mode scope.'
  fi
  printf '%s\n' "${_stage_manifest}"
)

# Update only the managed list. Do not re-snapshot the original Git config
# or rewrite neighboring manifest fields as a side effect of staging.
ephemeral_record_staged_dispatcher() (
  _stage_manifest=$(ephemeral_stage_manifest "$1") || return 1
  _stage_managed=$(ephemeral_manifest_get MANAGED_HOOKS) || return 1
  case " ${_stage_managed} " in
    *" $2 "*) return 0 ;;
  esac
  _stage_managed="${_stage_managed:+${_stage_managed} }$2"
  _stage_temp=$(mktemp "${_stage_manifest}.stage.XXXXXX") || return 1
  trap 'rm -f "${_stage_temp}"' EXIT
  STAGED_MANAGED_LINE="MANAGED_HOOKS=$(ephemeral_shell_quote "${_stage_managed}")" awk '
    /^MANAGED_HOOKS=/ { print ENVIRON["STAGED_MANAGED_LINE"]; next }
    { print }
  ' "${_stage_manifest}" >"${_stage_temp}" || return 1
  [ ! -L "${_stage_manifest}" ] && [ -f "${_stage_manifest}" ] || return 1
  mv "${_stage_temp}" "${_stage_manifest}"
)

ephemeral_set_core_hooks_path() {
  _ephemeral_target=$1
  if ephemeral_in_dry_run; then
    githooks_log_info "DRY-RUN: set core.hooksPath -> ${_ephemeral_target}"
    return 0
  fi
  if ! ephemeral_git_config core.hooksPath "${_ephemeral_target}"; then
    githooks_die "Failed to set core.hooksPath to ${_ephemeral_target}"
  fi
}

ephemeral_restore_previous_hooks_path() {
  _ephemeral_previous=$1
  _ephemeral_previous_set=$2
  if ephemeral_in_dry_run; then
    if [ "${_ephemeral_previous_set}" -eq 1 ]; then
      githooks_log_info "DRY-RUN: restore core.hooksPath -> ${_ephemeral_previous}"
    else
      githooks_log_info 'DRY-RUN: unset core.hooksPath'
    fi
    return 0
  fi
  if [ "${_ephemeral_previous_set}" -eq 1 ]; then
    if ! ephemeral_git_config core.hooksPath "${_ephemeral_previous}"; then
      githooks_die "Failed to restore core.hooksPath to ${_ephemeral_previous}"
    fi
    return 0
  fi
  if ephemeral_git_config --get core.hooksPath >/dev/null 2>&1; then
    ephemeral_git_config --unset core.hooksPath || githooks_die 'Failed to unset core.hooksPath'
  fi
}

ephemeral_prepare_directory() {
  _ephemeral_dir=$1
  if [ -z "${_ephemeral_dir}" ]; then
    githooks_die 'ephemeral_prepare_directory requires directory path'
  fi
  if ephemeral_in_dry_run; then
    githooks_log_info "DRY-RUN: ensure directory ${_ephemeral_dir}"
    return 0
  fi
  if [ ! -d "${_ephemeral_dir}" ]; then
    githooks_mkdir_p "${_ephemeral_dir}"
  fi
  githooks_chmod 700 "${_ephemeral_dir}"
}

ephemeral_copy_runner_assets() {
  _ephemeral_root=$(ephemeral_root_dir)
  _ephemeral_lib_dir=$(ephemeral_lib_dir)
  _ephemeral_runner_src="$(ephemeral_toolkit_root)/_runner.sh"
  _ephemeral_common_src="$(ephemeral_toolkit_root)/lib/common.sh"
  _ephemeral_watch_src="$(ephemeral_toolkit_root)/lib/watch-configured-actions.sh"
  _ephemeral_overlay_src="$(ephemeral_toolkit_root)/lib/ephemeral_overlay.sh"
  if [ ! -f "${_ephemeral_runner_src}" ]; then
    githooks_die "Missing runner source at ${_ephemeral_runner_src}"
  fi
  if [ ! -f "${_ephemeral_common_src}" ]; then
    githooks_die "Missing shared library at ${_ephemeral_common_src}"
  fi
  if [ ! -f "${_ephemeral_watch_src}" ]; then
    githooks_die "Missing watch-configured-actions library at ${_ephemeral_watch_src}"
  fi
  if [ ! -f "${_ephemeral_overlay_src}" ]; then
    githooks_die "Missing overlay library at ${_ephemeral_overlay_src}"
  fi
  ephemeral_prepare_directory "${_ephemeral_root}"
  ephemeral_prepare_directory "${_ephemeral_lib_dir}"
  _ephemeral_runner_dst="${_ephemeral_root%/}/_runner.sh"
  _ephemeral_common_dst="${_ephemeral_lib_dir%/}/common.sh"
  _ephemeral_watch_dst="${_ephemeral_lib_dir%/}/watch-configured-actions.sh"
  _ephemeral_overlay_dst="${_ephemeral_lib_dir%/}/ephemeral_overlay.sh"
  if ephemeral_in_dry_run; then
    githooks_log_info "DRY-RUN: copy runner to ${_ephemeral_runner_dst}"
    githooks_log_info "DRY-RUN: copy library to ${_ephemeral_common_dst}"
    githooks_log_info "DRY-RUN: copy watch-configured-actions library to ${_ephemeral_watch_dst}"
    githooks_log_info "DRY-RUN: copy overlay library to ${_ephemeral_overlay_dst}"
    return 0
  fi
  githooks_copy_file "${_ephemeral_runner_src}" "${_ephemeral_runner_dst}"
  githooks_chmod 755 "${_ephemeral_runner_dst}"
  githooks_copy_file "${_ephemeral_common_src}" "${_ephemeral_common_dst}"
  githooks_chmod 644 "${_ephemeral_common_dst}"
  githooks_copy_file "${_ephemeral_watch_src}" "${_ephemeral_watch_dst}"
  githooks_chmod 644 "${_ephemeral_watch_dst}"
  githooks_copy_file "${_ephemeral_overlay_src}" "${_ephemeral_overlay_dst}"
  githooks_chmod 644 "${_ephemeral_overlay_dst}"
}

ephemeral_write_stub() {
  _ephemeral_hook=${1-}
  if [ -z "${_ephemeral_hook}" ]; then
    githooks_die 'ephemeral_write_stub requires hook name'
  fi
  _ephemeral_root=$(ephemeral_root_dir)
  _ephemeral_stub="${_ephemeral_root%/}/${_ephemeral_hook}"
  if ephemeral_in_dry_run; then
    githooks_log_info "DRY-RUN: write stub ${_ephemeral_stub}"
    return 0
  fi
  _ephemeral_tmp="${_ephemeral_stub}.tmp.$$"
  githooks_stub_body '$(dirname "$0")/_runner.sh' "${_ephemeral_hook}" >"${_ephemeral_tmp}" || githooks_die "Failed to create stub for ${_ephemeral_hook}"
  mv "${_ephemeral_tmp}" "${_ephemeral_stub}" || githooks_die "Failed to install stub ${_ephemeral_stub}"
  githooks_chmod 755 "${_ephemeral_stub}"
}

ephemeral_install_cleanup() {
  if [ "${EPHEMERAL_INSTALL_GUARD:-0}" -eq 0 ]; then
    return 0
  fi
  trap - EXIT INT TERM HUP
  if [ "${EPHEMERAL_INSTALL_CONFIG_UPDATED:-0}" -eq 1 ]; then
    ephemeral_restore_previous_hooks_path "${EPHEMERAL_INSTALL_PREVIOUS_CONFIG:-}" "${EPHEMERAL_INSTALL_PREVIOUS_CONFIG_SET:-0}"
  fi
  if [ "${EPHEMERAL_INSTALL_ROOT_CREATED:-0}" -eq 1 ] && ! ephemeral_in_dry_run; then
    _ephemeral_root=$(ephemeral_root_dir)
    rm -rf "${_ephemeral_root}" 2>/dev/null || true
  fi
  EPHEMERAL_INSTALL_GUARD=0
}

ephemeral_install_common() {
  ephemeral_check_root_ownership
  ephemeral_prepare_config_scope
  _ephemeral_action=$1
  shift
  _ephemeral_hooks=""
  if [ "$#" -gt 0 ]; then
    _ephemeral_hooks=$*
  else
    _ephemeral_hooks=$(ephemeral_manifest_get MANAGED_HOOKS || true)
  fi
  if [ -n "${_ephemeral_hooks}" ]; then
    _ephemeral_hooks=$(printf '%s' "${_ephemeral_hooks}" | tr '\n' ' ' | sed -e 's/[[:space:]]\+/ /g' -e 's/^ //; s/ $//')
  fi
  # Rollback restores the configuration immediately before this operation;
  # uninstall restores the original pre-install snapshot from the manifest.
  EPHEMERAL_INSTALL_PREVIOUS_CONFIG_SET=0
  if EPHEMERAL_INSTALL_PREVIOUS_CONFIG=$(ephemeral_current_hooks_path); then
    EPHEMERAL_INSTALL_PREVIOUS_CONFIG_SET=1
  fi
  if [ -f "$(ephemeral_manifest_path)" ]; then
    _ephemeral_previous=$(ephemeral_manifest_get PREVIOUS_CORE_HOOKS_PATH || true)
    _ephemeral_previous_set=$(ephemeral_manifest_previous_hooks_path_set "${_ephemeral_previous}") || return 1
  else
    _ephemeral_previous=${EPHEMERAL_INSTALL_PREVIOUS_CONFIG}
    _ephemeral_previous_set=${EPHEMERAL_INSTALL_PREVIOUS_CONFIG_SET}
  fi
  EPHEMERAL_INSTALL_GUARD=1
  EPHEMERAL_INSTALL_CONFIG_UPDATED=0
  EPHEMERAL_INSTALL_ROOT_CREATED=0
  trap 'ephemeral_install_cleanup' EXIT INT TERM HUP

  _ephemeral_root=$(ephemeral_root_dir)
  if [ "${EPHEMERAL_ROOT_OWNED}" -eq 0 ] && ! ephemeral_in_dry_run; then
    # Reserve a fresh path without mkdir -p: a directory that appeared
    # after the ownership check must not be adopted or removed on rollback.
    mkdir -m 700 "${_ephemeral_root}" ||
      githooks_die "Could not create a fresh Ephemeral Mode root at ${_ephemeral_root}; no existing files were adopted."
    EPHEMERAL_INSTALL_ROOT_CREATED=1
  fi
  ephemeral_copy_runner_assets

  _ephemeral_hook_list="${_ephemeral_hooks}"
  if [ -n "${_ephemeral_hook_list}" ]; then
    for _ephemeral_hook in ${_ephemeral_hook_list}; do
      ephemeral_write_stub "${_ephemeral_hook}"
    done
  fi

  _ephemeral_target=$(ephemeral_hooks_config_value)
  ephemeral_set_core_hooks_path "${_ephemeral_target}"
  EPHEMERAL_INSTALL_CONFIG_UPDATED=1

  ephemeral_manifest_write "${_ephemeral_previous}" "${_ephemeral_target}" "${_ephemeral_hook_list}" "${_ephemeral_action}" "${_ephemeral_previous_set}"

  EPHEMERAL_INSTALL_GUARD=0
  trap - EXIT INT TERM HUP
  githooks_log_info "Ephemeral Mode ${_ephemeral_action} complete"
}

ephemeral_install() {
  ephemeral_install_common install "${1-}"
}

ephemeral_refresh() {
  ephemeral_install_common refresh "${1-}"
}

ephemeral_uninstall_cleanup() {
  if [ "${EPHEMERAL_UNINSTALL_GUARD:-0}" -eq 0 ]; then
    return 0
  fi
  trap - EXIT INT TERM HUP
  if [ "${EPHEMERAL_UNINSTALL_CONFIG_SET:-0}" -eq 1 ]; then
    ephemeral_restore_previous_hooks_path "${EPHEMERAL_UNINSTALL_TARGET_CONFIG:-}" "${EPHEMERAL_UNINSTALL_TARGET_CONFIG_SET:-0}"
  fi
  EPHEMERAL_UNINSTALL_GUARD=0
}

ephemeral_uninstall() {
  ephemeral_check_root_ownership
  _ephemeral_manifest=$(ephemeral_manifest_path)
  _ephemeral_root=$(ephemeral_root_dir)
  if [ "${EPHEMERAL_ROOT_OWNED}" -eq 0 ]; then
    githooks_log_info 'Ephemeral Mode not installed; nothing to uninstall'
    return 0
  fi
  ephemeral_prepare_config_scope
  _ephemeral_previous=$(ephemeral_manifest_get PREVIOUS_CORE_HOOKS_PATH || true)
  _ephemeral_previous_set=$(ephemeral_manifest_previous_hooks_path_set "${_ephemeral_previous}") || return 1
  EPHEMERAL_UNINSTALL_GUARD=1
  EPHEMERAL_UNINSTALL_CONFIG_SET=0
  EPHEMERAL_UNINSTALL_TARGET_CONFIG=${_ephemeral_previous}
  EPHEMERAL_UNINSTALL_TARGET_CONFIG_SET=${_ephemeral_previous_set}
  trap 'ephemeral_uninstall_cleanup' EXIT INT TERM HUP

  # A locked/unwritable config must not leave Git pointing at removed assets.
  ephemeral_restore_previous_hooks_path "${_ephemeral_previous}" "${_ephemeral_previous_set}"
  EPHEMERAL_UNINSTALL_CONFIG_SET=1

  if [ -d "${_ephemeral_root}" ]; then
    if ephemeral_in_dry_run; then
      githooks_log_info "DRY-RUN: remove ${_ephemeral_root}"
    else
      rm -rf "${_ephemeral_root}" || githooks_die "Failed to remove ${_ephemeral_root}"
    fi
  fi

  if [ -f "${_ephemeral_manifest}" ] && ! ephemeral_in_dry_run; then
    rm -f "${_ephemeral_manifest}" 2>/dev/null || true
  fi

  EPHEMERAL_UNINSTALL_GUARD=0
  trap - EXIT INT TERM HUP
  if ephemeral_in_dry_run; then
    githooks_log_info 'Ephemeral Mode uninstall preview complete; no files or settings changed'
  else
    githooks_log_info "Ephemeral Mode hooks path cleared: ${_ephemeral_root}"
    githooks_log_info 'core.hooksPath restored to its original configuration'
    githooks_log_info 'Ephemeral Mode uninstall complete'
  fi
}
