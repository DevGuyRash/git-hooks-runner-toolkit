# Ephemeral Mode

## Overview

**Ephemeral Mode** installs the Git Hooks Runner Toolkit under **`.git/.githooks/`** so you can enable hook automation **without committing toolkit files**. It persists across `git pull`, `git reset --hard`, and other worktree rewrites, and it can **overlay** (combine) with a tracked `.githooks/` directory when you want local parts and versioned parts to run together.

- Runner & stubs live in: **`.git/.githooks/`**
- Your **hook parts** can remain versioned in: **`.githooks/`** *(recommended)*  
- You control which root runs first via **overlay precedence**  
  (`ephemeral-first` *(default)*, `versioned-first`, or `merge`)

```mermaid
graph TD
  classDef ephemeral fill:#eef6ff,stroke:#6aa0ff,stroke-width:1px
  classDef versioned fill:#fff7e6,stroke:#ffb21e,stroke-width:1px
  classDef runner fill:#eef,stroke:#88f,stroke-width:1px
  classDef note fill:#f5f5f5,stroke:#ccc,stroke-width:1px

  subgraph roots ["Hook Roots:"]
    direction TB
    E[".git/.githooks (ephemeral)"]:::ephemeral
    V[".githooks (versioned)"]:::versioned
  end

  R(("Runner")):::runner -->|"overlay: 'ephemeral-first'"| E
  R(("Runner")):::runner -->|"overlay: 'versioned-first'"| V
  R(("Runner")):::runner -->|"overlay: 'merge'"| E
  R(("Runner")):::runner -->|"overlay: 'merge'"| V
  N["&quot;Parts from both roots run in lexical order within each root&quot;"]:::note
```

## When to Use It

- You **cannot** or **prefer not** to commit tooling to the repository.
- You want to **layer local automation** on top of versioned hooks.
- You need a **reversible** install that **restores** `core.hooksPath` on uninstall.

## Prerequisites

- A writable Git repository (worktree or bare).
- `/bin/sh` (POSIX shell) and the Git CLI on `PATH`.
- A copy of this toolkit either **vendored** in the repo or **checked out elsewhere**.

## Quick Start

### A) From a vendored copy (`.githooks/`)

```bash
# Inside the target repository:
.githooks/install.sh install \
  --mode ephemeral \
  --hooks pre-commit,post-merge \
  --overlay ephemeral-first   # or: versioned-first, merge

# Inspect the active configuration:
.githooks/install.sh config show
```

### B) Without vendoring (shared checkout)

```bash
# Fetch (or update) a shared toolkit checkout once:
git clone https://github.com/DevGuyRash/git-hooks-runner-toolkit.git \
  "$HOME/.cache/git-hooks-runner-toolkit"

# Install into any repository by changing CWD:
cd /path/to/target-repo
"$HOME/.cache/git-hooks-runner-toolkit/install.sh" install \
  --mode ephemeral \
  --hooks pre-commit,post-merge \
  --overlay versioned-first
```

## Overlay Precedence

Choose how ephemeral and versioned parts are layered:

- `ephemeral-first` *(default)* — local ephemeral parts run before versioned parts.
- `versioned-first` — versioned parts run before ephemeral parts.
- `merge` — both roots stay active in their **native** ordering; runner records the relationship.

You can set the mode via:

- CLI flag: `--overlay <mode>`
- Environment: `GITHOOKS_EPHEMERAL_PRECEDENCE=<mode>`
- Git config (persisted): `git config --local githooks.ephemeral.precedence <mode>`

## Lifecycle & Manifest

On the first install, the toolkit snapshots the `core.hooksPath` value and whether
that key was set in the selected configuration scope. Repeated installs and
`update --mode ephemeral` preserve this original snapshot. Uninstall restores it, including an explicitly
empty value. If no local key existed, uninstall removes the toolkit's override so
Git can use the inherited setting or its default hooks directory.

A failed install or update restores the local setting from immediately before that
operation, rather than prematurely restoring the original uninstall target.
Uninstall restores configuration before deleting assets, so a locked Git config
leaves the active runner, support files and manifest available for a retry.
Uninstall never removes support files from an inherited hooks directory.

An existing path at the expected ephemeral root is only managed when it has a
valid toolkit ephemeral manifest. Install, update, and uninstall refuse an
unowned directory or a symlinked root or manifest, including on dry runs and
when using `--force`. If native hooks already use that location or a manifest is
missing, preserve the files and inspect the hooks path before moving or repairing
anything. An absent ephemeral root is a no-op for update and uninstall.

`stage add` uses the same ownership check for the active Ephemeral Mode root.
Newly created dispatchers are recorded as managed, so `update --mode ephemeral`
can recreate them without changing staged parts or claiming existing native hooks.

Older manifests without `PREVIOUS_CORE_HOOKS_PATH_SET` remain supported: a nonempty
saved path is restored, and an empty path is treated as unset. They cannot identify
an originally explicit empty value. If an older reinstall has already overwritten
the original path with `.git/.githooks`, that lost setting cannot be reconstructed;
restore the known original path manually rather than guessing.

The lifecycle is **idempotent**:

```mermaid
graph TD
  classDef step fill:#eef6ff,stroke:#6aa0ff,stroke-width:1px
  classDef manifest fill:#fff7e6,stroke:#ffb21e,stroke-width:1px

  S1["run: install.sh install --mode ephemeral"]:::step --> S2["create .git/.githooks/ (runner, stubs)"]:::step
  S2 --> S3["record manifest: .git/.githooks/manifest.sh"]:::manifest
  S3 --> S4["save prior core.hooksPath & selected hooks, precedence"]:::manifest
  S4 --> S5["hooks run via runner with chosen overlay"]:::step

  U1["run: install.sh uninstall --mode ephemeral"]:::step --> U2["restore previous core.hooksPath from manifest"]:::manifest
  U2 ---x U3["remove .git/.githooks/"]:::step
```

**Commands you’ll use most:**

```bash
# Install (ephemeral):
install.sh install --mode ephemeral --hooks pre-commit --overlay ephemeral-first

# Inspect:
install.sh config show

# Uninstall (restore previous hooksPath and remove ephemeral assets):
install.sh uninstall --mode ephemeral

# Dry-run any install/uninstall:
install.sh install  --mode ephemeral --dry-run
install.sh uninstall --mode ephemeral --dry-run
```

## Compatibility Notes

- Works with **bare repos**, separate Git directories, and **linked worktrees**
  configured as described below.
- Does **not** modify tracked files; assets live in a `.githooks/` directory under
  the worktree's Git metadata directory, with restrictive permissions.
- Existing `.githooks/` directories remain untouched and are combined according to your **overlay** setting.
- Re-running the ephemeral install is **safe**; stubs and manifest are refreshed idempotently.

## Linked worktrees and configuration scope

Ephemeral assets belong to one worktree. When `extensions.worktreeConfig=true` is
already enabled, new installations use `git config --worktree` and an absolute
hooks path pointing to that worktree's Git directory. The manifest records
`CORE_HOOKS_PATH_SCOPE='worktree'`; reinstall, update, rollback and uninstall use
that same scope. Sibling worktrees keep their own hooks and shared configuration.
An absent worktree key is restored by removing only that key, exposing the current
inherited setting. An explicitly empty key remains empty.

Without worktree configuration enabled, the installer refuses lifecycle changes
in linked worktrees and primary repositories with linked siblings before modifying
files or configuration. Git's `--local` setting is shared, so changing it could
silently redirect or disable another worktree's hooks. The toolkit does not enable
extensions or migrate shared settings. Consult `git help worktree`, under
CONFIGURATION FILE, before enabling the extension. In particular, shared
`core.worktree` and `core.bare=true` need Git's documented migration; do not blindly
flip the extension flag.

Legacy installations without a scope field retain their original `local` scope
in single-worktree repositories. In repositories with linked worktrees, those
shared-scope manifests are ambiguous and lifecycle changes are refused. Review
the saved original path and every worktree's actual hooks configuration, recover
the known original shared setting and obsolete assets manually, then reinstall
with worktree configuration prepared. Do not infer a lost original path from the
currently active toolkit path. Disabling the extension while a worktree-scoped
installation exists also blocks changes rather than falling back to shared config.

Single-worktree repositories without the extension keep using local configuration.
Separate Git directories and submodule-style `.git` files use absolute paths;
ordinary and bare repositories without worktree configuration retain their
existing relative paths.
After relocating external Git metadata, refresh the installation to update its
absolute hooks path.

## Uninstall

```bash
# Inside the target repository:
install.sh uninstall --mode ephemeral

# Optional: dry-run first
install.sh uninstall --mode ephemeral --dry-run
```

The uninstall restores the original `core.hooksPath` state in its saved scope,
then removes its managed `.githooks/` directory and manifest.

## Troubleshooting

- **Which hooks path is active?**
  Run:

  ```bash
  install.sh config show
  ```

  It prints `core.hooksPath`, the resolved shared runner path, and derived directories.

- **Overlay confusion?**
  Re-run install with an explicit overlay:

  ```bash
  install.sh install --mode ephemeral --overlay versioned-first
  ```

- **Uninstall didn’t restore my previous hooks?**
  Check the manifest:

  ```bash
  cat .git/.githooks/manifest.sh
  ```

  Read `PREVIOUS_CORE_HOOKS_PATH` and `PREVIOUS_CORE_HOOKS_PATH_SET` as data; do
  not execute the manifest. Fix any reported Git config write error before
  retrying uninstall. Reinstall/update preserves the original snapshot, even if
  another tool has since changed `core.hooksPath`.

- **Bare repo behavior?**
  Supported. The ephemeral directory is provisioned inside the shared Git metadata area, and stubs are created accordingly.
