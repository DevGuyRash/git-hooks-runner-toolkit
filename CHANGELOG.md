# Changelog

## [Unreleased]

### Fixed
- Standard install, update, and stage refuse to clobber unmanaged or modified
  runner and library files without an explicit override, including on dry runs.
- Standard uninstall preserves user-owned, edited, checked-in, symlinked, and
  unrecorded helper libraries; unchanged installed copies are still cleaned up.
- Standard uninstall removes all generated hook stubs and the installed runner,
  including non-default hooks and custom hooks paths, without removing user hooks.
- Distinguish absent optional hook directories from inaccessible ancestors,
  dangling links, and non-directory paths before dispatch. Follow hook-directory
  symlinks without following symlinked child parts.
- Reject failed hook-part enumeration or sorting instead of silently skipping
  hooks or dispatching a partial list. Optional absent directories remain valid.
- Preserve the original local `core.hooksPath` value and presence across repeated
  ephemeral installs and updates, so uninstall restores default, inherited, custom,
  and explicitly empty configurations correctly.
- Install and refresh every hook in Ephemeral Mode's comma-separated `--hooks`
  selection instead of silently keeping only the first hook.
- Record dispatchers created by staging in the active Ephemeral Mode manifest
  so refresh can restore them without taking ownership of an existing native hook.
- Roll back failed installs/updates to their immediate prior configuration, and
  retain active hook assets when uninstall cannot restore a locked Git config.
- Refuse to adopt or remove an existing Ephemeral Mode root without a valid
  toolkit manifest, preserving native hooks and their configuration.
- Let `config set` choose repository-local or worktree scope explicitly, and
  refuse an ambiguous shared write masked by an effective worktree override.
- Report Git's common default hooks directory in read-only configuration and
  hook inventory for linked checkouts without a hooks path override.
- Fail a selected YAML watch configuration without jq even if yq is also
  missing, preserving the existing JSON and unconfigured fallback behavior.

### Added
- Expanded CLI help to document Ephemeral Mode prerequisites, overlay
  precedence options, and uninstall behavior.
- Refreshed `docs/ephemeral-mode.md` with step-by-step installation guidance,
  compatibility notes, troubleshooting tips, and POSIX-compliant examples.
- Highlighted Ephemeral Mode in the release notes so the new workflow is easy
  to spot when preparing upgrades.
