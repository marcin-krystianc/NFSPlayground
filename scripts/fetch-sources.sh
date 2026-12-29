#!/bin/bash
# Fetch the Linux kernel tree the xfstests runs build.
#
# It lands in $SRC_DIR/linux (default: the repository root), which is
# gitignored. Re-running fetches and checks out LINUX_REF again, so switching
# it does not require `rm -rf ./linux` first.
#
# Usage: scripts/fetch-sources.sh [linux]

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC_DIR="${SRC_DIR:-${REPO_ROOT}}"

# The default is the nfsd-testing branch of the NFSD tree, cel/linux.git on
# git.kernel.org, fetched from its GitHub copy, chucklever/linux. A stable
# tag is not in the NFSD tree, so fetching one needs the stable tree:
#   LINUX_URL=https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git \
#   LINUX_REF=v6.12.57 scripts/fetch-sources.sh
LINUX_URL="${LINUX_URL:-https://github.com/chucklever/linux.git}"
LINUX_REF="${LINUX_REF:-nfsd-testing}"

log()  { printf '\n==> %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

# Shallow: one commit, not the whole history. `fetch --depth 1 <ref>` takes
# any ref shape (tag, branch, or a bare commit SHA) uniformly, unlike
# `clone --branch`, which rejects a bare SHA.
fetch_linux() {
    local dir="${SRC_DIR}/linux"

    if [ ! -d "$dir/.git" ]; then
        log "cloning linux"
        git init --quiet "$dir"
        git -C "$dir" remote add origin "$LINUX_URL"
    fi
    # ./linux may be left from a run against a different LINUX_URL, and the
    # clone above is skipped then, so re-point origin every run. Otherwise a
    # changed URL silently builds whatever the old remote still serves, and
    # both trees here have a "master".
    git -C "$dir" remote set-url origin "$LINUX_URL"

    log "checking out linux ${LINUX_REF} from ${LINUX_URL}"
    git -C "$dir" fetch --quiet --depth 1 origin "$LINUX_REF"
    git -C "$dir" checkout --quiet FETCH_HEAD

    log "linux: ${LINUX_REF} $(git -C "$dir" rev-parse --short=12 HEAD) ok"
}

for t in "${@:-linux}"; do
    [ "$t" = linux ] || die "unknown target: $t"
done
mkdir -p "$SRC_DIR"
fetch_linux
log "sources are in ${SRC_DIR}"
