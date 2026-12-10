#!/bin/bash
# CI helper for the xfstests agent loop (README.md).
#
#   ci.sh push BRANCH        push BRANCH from the worktree, wait for its
#                            xfstests-agent run, fetch it; prints the run id
#   ci.sh wait RUN_ID        block until the run completes
#   ci.sh fetch RUN_ID       download artifacts and failed-job logs into
#                            state/runs/RUN_ID and write index.md there
#   ci.sh index DIR          write DIR/index.md from artifacts already in DIR
#   ci.sh latest WORKFLOW [BRANCH]
#                            id of the newest completed run of WORKFLOW
#                            (a file name such as xfstests-uml.yml)
#
# Self-check: ci.sh index on a copy of ../logs (see README.md).

set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
STATE="${STATE:-${HERE}/state}"
WT="${AGENT_WORKTREE:-/workspace/NFSPlayground-agent}"
REPO="${REPO:-marcin-krystianc/NFSPlayground}"

die() { printf 'error: %s\n' "$*" >&2; exit 1; }

cmd_wait() {
    # gh run watch prints a full status table every interval; only the exit
    # matters here, and the conclusion is read by fetch.
    gh run watch "$1" -R "$REPO" --interval 60 >/dev/null 2>&1 || true
    gh run view "$1" -R "$REPO" --json status,conclusion -q '"\(.status) \(.conclusion)"'
}

cmd_index() {
    local dir=$1 out=$1/index.md a name log
    shopt -s nullglob
    {
        [ ! -f "$dir/run.json" ] || jq -r '"# Run \(.databaseId) \(.workflowName)\n\n\(.url)\nbranch \(.headBranch) commit \(.headSha)\nconclusion: \(.conclusion)\n\n## Jobs\n" , (.jobs[] | "- \(.conclusion)  \(.name)")' "$dir/run.json"
        for a in "$dir"/*/; do
            name=$(basename "$a")
            log="$a/xfstests.log"
            printf '\n## %s\n\n' "$name"
            if [ -f "$log" ]; then
                sed -n '/^==> under test/,/^$/p' "$log"
                # Ran and Not run list hundreds of tests: count them here.
                if grep -qE '^(Failures|Failed|Passed)' "$log"; then
                    # -i N prints one trailer per iteration: count them.
                    grep -E '^(Failures|Failed|Passed)' "$log" | sort | uniq -c
                    # A leg with nothing skipped has no Not run line.
                    awk '/^Ran:/ {print "Ran:", NF - 1, "tests"}
                         /^Not run:/ {print "Not run:", NF - 2, "tests"}' "$log" | sort | uniq -c
                else
                    echo "NO RESULT TRAILER: the run did not finish. Last 30 lines:"; tail -n 30 "$log"
                fi
            else
                echo "no xfstests.log in this artifact"
            fi
            for f in "$a"xfstests/results/*/*.out.bad; do
                echo "- out.bad: ${f#"$dir"/}"
            done
        done
        [ ! -s "$dir/failed.log" ] || printf '\n## Failed steps\n\n%s/failed.log (gh run view --log-failed)\n' "$dir"
    } > "$out"
    echo "$out"
}

cmd_fetch() {
    local id=$1 dir=$STATE/runs/$1
    mkdir -p "$dir"
    gh run view "$id" -R "$REPO" \
        --json databaseId,workflowName,url,headBranch,headSha,status,conclusion,jobs > "$dir/run.json"
    # One subdirectory per artifact. Fails when the run uploaded none, which
    # happens when every job failed before the upload step.
    gh run download "$id" -R "$REPO" -D "$dir" || echo "no artifacts downloaded" >&2
    gh run view "$id" -R "$REPO" --log-failed > "$dir/failed.log" 2>/dev/null || true
    cmd_index "$dir"
}

cmd_push() {
    local branch=$1 sha id i
    [[ "$branch" == agent/* ]] || die "only agent/ branches are pushed: ${branch}"
    git -C "$WT" push --force-with-lease -u origin "$branch" >&2
    sha=$(git -C "$WT" rev-parse "$branch")
    # The run appears a few seconds after the push.
    for i in $(seq 30); do
        id=$(gh run list -R "$REPO" --workflow xfstests-agent.yml --commit "$sha" \
                 --json databaseId -q '.[0].databaseId')
        [ -z "$id" ] || break
        sleep 10
    done
    [ -n "$id" ] || die "no xfstests-agent run for ${sha} after 5 minutes"
    echo "run ${id}" >&2
    cmd_wait "$id" >&2
    cmd_fetch "$id" >&2
    echo "$id"
}

cmd_latest() {
    gh run list -R "$REPO" --workflow "$1" ${2:+--branch "$2"} --status completed \
        -L 1 --json databaseId -q '.[0].databaseId'
}

[ $# -ge 1 ] || die "usage: see the header of $0"
c=$1; shift
case "$c" in
    push|wait|fetch|index|latest) [ $# -ge 1 ] || die "${c}: missing argument"; "cmd_${c}" "$@" ;;
    *) die "unknown command: ${c}" ;;
esac
