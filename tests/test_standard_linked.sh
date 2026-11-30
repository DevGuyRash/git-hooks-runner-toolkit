#!/bin/sh
# Exercise standard hook entry points through real commits in disposable repositories.
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")/.." && pwd -P)
INSTALLER="${ROOT}/install.sh"
TMP=$(mktemp -d "${TMPDIR:-/tmp}/githooks-standard-linked.XXXXXX")
trap 'rm -rf "${TMP}"' EXIT
export HOME="${TMP}/home" GIT_CONFIG_NOSYSTEM=1
mkdir "${HOME}"

main="${TMP}/primary"
linked="${TMP}/linked name"
source="${TMP}/parts"
mkdir -p "${source}/pre-commit"
cat > "${source}/pre-commit/10-trace.sh" <<'PART'
#!/bin/sh
printf 'ran\n' >> "${TRACE}"
PART
chmod 700 "${source}/pre-commit/10-trace.sh"

create_commit() {
  git -C "$1" -c user.name=Fixture -c user.email=fixture@example.test \
    -c commit.gpgSign=false commit --allow-empty -qm "$2"
}

git init -q --template= "${main}"
create_commit "${main}" initial
git -C "${main}" worktree add -qb linked "${linked}"
gitdir=$(git -C "${linked}" rev-parse --absolute-git-dir)
common=$(git -C "${main}" rev-parse --absolute-git-dir)
mkdir "${common}/hooks"
printf '#!/bin/sh\nexit 0\n' > "${common}/hooks/pre-push"
chmod 755 "${common}/hooks/pre-push"

snapshot() {
  find "${main}" "${linked}" -type d -print | LC_ALL=C sort
  find "${main}" "${linked}" -type f -exec cksum {} ';' | LC_ALL=C sort
}

expect_refusal() {
  snapshot > "${TMP}/before"
  if "${INSTALLER}" --repo "${linked}" "$@" > "${TMP}/output" 2>&1; then
    cat "${TMP}/output" >&2
    printf 'Unexpected success: %s\n' "$*" >&2
    exit 1
  fi
  grep -q 'linked worktree requires a non-empty core.hooksPath' "${TMP}/output"
  grep -q 'Configure a worktree-specific path or use Ephemeral Mode' "${TMP}/output"
  snapshot > "${TMP}/after"
  cmp "${TMP}/before" "${TMP}/after"
}

expect_refusal install --hooks pre-commit
expect_refusal install --force --dry-run --hooks pre-commit
expect_refusal init --hooks pre-commit
expect_refusal
test ! -e "${gitdir}/hooks" && test ! -e "${linked}/.githooks"
printf 'ok - unset linked default refuses standard install before changes\n'

git -C "${main}" config --local extensions.worktreeConfig true
git -C "${linked}" config --worktree core.hooksPath ''
expect_refusal install --hooks pre-commit
printf 'ok - an explicitly empty linked hooks path also refuses before changes\n'

git -C "${linked}" config --worktree core.hooksPath '.custom hooks'
"${INSTALLER}" --repo "${linked}" install --hooks pre-commit > "${TMP}/output"
"${INSTALLER}" --repo "${linked}" stage add "${source}" >> "${TMP}/output"
"${INSTALLER}" --repo "${linked}" update >> "${TMP}/output"
test -x "${linked}/.custom hooks/pre-commit" && test ! -e "${common}/hooks/pre-commit"
export TRACE="${TMP}/linked-trace"
create_commit "${linked}" scoped
grep -qx ran "${TRACE}"
printf 'ok - explicit per-worktree path supports install, stage, update and actual Git dispatch\n'

git -C "${linked}" config --worktree --unset core.hooksPath
"${INSTALLER}" --repo "${linked}" config show > "${TMP}/output"
"${INSTALLER}" --repo "${linked}" uninstall --dry-run >> "${TMP}/output"
printf 'ok - read-only inspection and cleanup remain available with no linked path\n'

"${INSTALLER}" --repo "${main}" stage add "${source}" > "${TMP}/output"
TRACE="${TMP}/primary-trace"
create_commit "${main}" primary
grep -qx ran "${TRACE}"
printf 'ok - primary default still works with a linked sibling\n'

staged_linked="${TMP}/staged linked checkout"
git -C "${main}" worktree add -qb staged-linked "${staged_linked}"
"${INSTALLER}" --repo "${staged_linked}" stage add "${source}" > "${TMP}/output"
TRACE="${TMP}/staged-linked-trace"
create_commit "${staged_linked}" shared-default
grep -qx ran "${TRACE}"
printf 'ok - a linked checkout can still stage parts for its active common runner\n'

separate="${TMP}/separate checkout"
git init -q --template= --separate-git-dir "${TMP}/separate git metadata" "${separate}"
"${INSTALLER}" --repo "${separate}" stage add "${source}" > "${TMP}/output"
TRACE="${TMP}/separate-trace"
create_commit "${separate}" separate
grep -qx ran "${TRACE}"
printf 'ok - a separate Git directory is not mistaken for a linked worktree\n'

# Git follows the symlink before traversing ..; logical shell cd would not.
mkdir "${TMP}/aliases"
ln -s "${common}/objects" "${TMP}/aliases/objects"
physical_common="${TMP}/aliases/objects/.."
test "$(GIT_COMMON_DIR="${physical_common}" git -C "${main}" rev-parse HEAD)" = "$(git -C "${main}" rev-parse HEAD)"
GIT_COMMON_DIR="${physical_common}" "${INSTALLER}" --repo "${main}" install --hooks prepare-commit-msg > "${TMP}/output"
test -x "${common}/hooks/prepare-commit-msg"
TRACE="${TMP}/physical-common-trace"
GIT_COMMON_DIR="${physical_common}" create_commit "${main}" physical-common
grep -qx ran "${TRACE}"
printf 'ok - ordinary Git metadata reached through a symlink and .. remains ordinary\n'
