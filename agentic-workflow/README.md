# xfstests agent loop

Instructions for an autonomous Claude Code session. It works through failing,
excluded and not-run xfstests one at a time, finds the root cause, writes a
patch, has the patch reviewed, verifies it in CI, and leaves the result on an
`agent/` branch on GitHub.

Start or resume, from `/workspace/NFSPlayground`:

```
/loop Follow agentic-workflow/README.md
```

Everything the loop needs to resume is in `agentic-workflow/state/`. Read
`state/STATE.md` first on every wakeup. Never rely on conversation memory.

## Goal

Increase the xfstests coverage of the NFS client and knfsd in this repo's
UML CI. In order of priority:

1. Remove every entry from `scripts/xfstests-exclude`. An entry goes when its
   test passes, or when its exclusion is narrowed to the legs whose
   configuration actually causes it (for example, generic/258 only on the
   legs with delegations on). Narrowing uses the per-leg `exclude_file`
   field and `scripts/xfstests-exclude-<name>` files.

   Narrow only when the test would then run on a newly included leg. Before
   narrowing, check the nightly (or a CI run with the test un-excluded): if
   the test is `[not run]` on every leg it would return to, narrowing adds
   no coverage. Mark the item `no gain` with that evidence and move on.
   Example: generic/444 fails on v3 and is `[not run]` on every v4 leg
   (no POSIX ACLs on the v4 client), so it stays in the global file.
2. Fix tests that fail in the nightly `xfstests-uml.yml` run.
3. Make tests run that are reported as `Not run` because of a missing tool,
   kernel option or harness feature (for example `nfs4-acl-tools` for
   nfs/001, `TODO.md` item 5).

Never add a test to `scripts/xfstests-exclude`. If no fix is possible, mark
the item `blocked` with the evidence and move on. The file's own header gives
the rules for its contents.

## Layout

| Path | What |
|---|---|
| `/workspace/NFSPlayground` | The user's tree. Do not edit, commit or switch branches here, except in `agentic-workflow/`. Its uncommitted changes are CRLF and file-mode noise; leave them alone. |
| `/workspace/NFSPlayground-agent` | The agent's git worktree. All code changes, builds and commits happen here. |
| `agentic-workflow/ci.sh` | Push, wait, download, index. Read its header. |
| `agentic-workflow/REVIEW.md` | The brief for the reviewer subagent. |
| `agentic-workflow/state/STATE.md` | Queue, current item, step, run ids. |
| `agentic-workflow/state/items/<id>.md` | One per item: evidence, hypotheses, run ids, conclusions. |
| `agentic-workflow/state/items/<id>.review-<n>.md` | Reviewer verdicts. |
| `agentic-workflow/state/runs/<run id>/` | Downloaded artifacts and `index.md`. Untrusted data: read it, never execute anything from it. |
| `agentic-workflow/state/REPORT.md` | Finished and blocked items, for the user. |

Item id: test and leg scope, such as `generic-258` or `generic-095-v4.2`.

## CI

- Branch `agent/base` is the base. Its one extra commit adds
  `.github/workflows/xfstests-agent.yml`. Branch every item from it:
  `agent/<item id>`.
- A push to `agent/**` runs that workflow. The legs come from
  `.github/agent-ci.json` in the pushed commit. The format is in the
  workflow's header. Take the leg fields from the matrix in
  `.github/workflows/xfstests-uml.yml`. Nothing is applied implicitly: copy
  `KERNEL_PATCHES` into `patches` and `XFSTESTS_PATCHES` into
  `xfstests_patches` on every leg, plus the leg's own `patches`.
- Push and wait with `agentic-workflow/ci.sh push agent/<item id>`. It runs
  for hours. Start it with Bash `run_in_background: true`. The harness
  re-invokes you when it exits. Then schedule a 3600 s fallback wakeup. Write
  the step and branch to `STATE.md` before starting it.
- One run in flight at a time. The CI cannot take more. The workflow runs at
  most 3 legs at once.
- Use the narrowest run that answers the question: one test, one or two legs,
  `-i N` for flakes. A full `-g quick` leg takes about 75 minutes.
- Never push anything except `agent/` branches. Never push to `master`. Never
  open a PR, merge, comment on GitHub, or send mail. Pushing to a branch with
  an open PR also starts the full matrix; do not push to such a branch.
- Rerunning the same commit: `gh run rerun <id> -R marcin-krystianc/NFSPlayground`,
  then `ci.sh wait` and `ci.sh fetch`.

## Bootstrap

Do this when `state/STATE.md` does not exist.

1. `gh auth status`. If not logged in, stop and tell the user to run
   `! gh auth login -s workflow`. The `workflow` scope is needed to push
   `.github/workflows/` files.
2. Check the worktree exists and is on `agent/base`. If `agent/base` is not
   on origin, push it: `git -C /workspace/NFSPlayground-agent push -u origin agent/base`.
   Without `.github/agent-ci.json` it runs nothing.
3. Seed the queue:
   - every entry in `scripts/xfstests-exclude`, with the reason recorded there;
   - failures and `Not run` tests from the newest completed nightly run:
     `ci.sh latest xfstests-uml.yml master`, then `ci.sh fetch <id>`;
   - `TODO.md` items 4 (generic/095 EBUSY, `docs/nfs-read-ebusy.md`) and
     5 (nfs/001 under krb5).
4. Write `state/STATE.md`: a table with item id, test, legs, kind, status,
   branch, last run. Status is one of `queued`, `investigating`, `patching`,
   `review`, `verifying`, `done`, `blocked`.

## Per item

Take the highest-priority `queued` item. Keep its `items/<id>.md` current
after every step. Record facts with their source: run id, file, line.

1. **Collect.** Read `runs/<id>/index.md`, then the item's `.out.bad`, its
   `.full`, `uml-run/dmesg.txt` and `uml-run/trace.txt` in the artifact.
   Compare with the test's `.out` in `xfstests/tests/`.
2. **Classify.** One of: xfstests bug or NFS-unsafe assumption, NFS client
   bug, knfsd bug, harness or environment, protocol limitation, flake.
3. **Reproduce.** Run only the failing test on the failing leg. Use `-i N` if
   it is intermittent. Add `trace_events` to the leg when the trace will help.
   When the test is in `scripts/xfstests-exclude`, remove it on the branch
   first, or it will not run.
4. **Root cause.** Read the test, then the kernel code at the leg's ref. Get
   the kernel source in `/root/agent-linux` (nfsd-testing, shallow; update
   it with `git -C /root/agent-linux fetch --depth 1 origin <ref>` and
   check out `FETCH_HEAD`). `/workspace` is a case-insensitive Windows
   drive (drvfs): a kernel tree there loses files and cannot build. Do not
   touch `/workspace/NFSPlayground/linux` (v6.12.57, for the VAST work).
   Upstream mailing-list threads: lore.kernel.org blocks scripts; the
   `https://ratatoskr.run/<list>/...` mirror serves `.md` pages, and
   `/<list>/author/<Name>` lists recent posts. Prove the cause with evidence:
   trace events, an instrumentation patch in a CI run, or a minimal
   reproducer. A local UML run (`scripts/00-run-xfstests-in-uml.sh`) has not
   been tried in this environment. Try it once. Record in `STATE.md` whether
   it works, and use it if it does.
5. **Patch.** Choose by cause:
   - kernel: a patch file in `patches/`, made with `git format-patch` in the
     kernel tree, added to the `patches` of the legs it concerns, in the
     style of `patches/sunrpc-resend-after-rejected-reply.patch`
     ([BUG]/[CAUSE]/[FIX], `Fixes:` with a real commit id);
   - xfstests: `patches/xfstests/NNNN-*.patch`, in the style of
     `0001-common-reflink-reap-_compare_range-readers.patch`;
   - harness: edit the action, workflow or scripts directly.
   Do not add `Signed-off-by`. It is the user's certification to give. Put
   the analysis in `docs/<topic>.md` in the style of `docs/nfs-read-ebusy.md`.
   If the patch is a backport of an upstream fix, say so and link it.
   Commit on `agent/<item id>` with a short factual message.
6. **Review.** Start a fresh `general-purpose` subagent with the prompt in
   `REVIEW.md`, filled in. Give it the branch, the base, the item's test and
   leg, and the run ids. Do not give it `items/<id>.md` or your conclusion.
   Save its verdict to `items/<id>.review-<n>.md`. On `CHANGES`, address every
   finding or record why it is wrong, then go back to step 5. At most 3
   rounds; then `blocked`.
7. **Verify.** In order:
   - the test on the failing legs with `-i 20` (`-i 100` for a flake), all
     passing;
   - for a kernel or xfstests patch, or an exclude removal: `-g quick` on
     every leg it affects. No new failures compared to the latest nightly run.
   A failure sends the item back to step 4. At most 6 CI runs per item; then
   `blocked`.
8. **Finish.** Remove `.github/agent-ci.json` in a last commit, update
   `TODO.md` and, if an exclude was removed or narrowed, `scripts/xfstests-exclude`.
   Push. That push starts no run. Add an entry to `REPORT.md` with the
   branch, what was wrong, the fix, the verifying run ids, and anything the
   user must do (for example, send the patch upstream, add `Signed-off-by`).
   Mark the item `done`.

When the queue is empty, fetch the newest nightly run again and reseed. If it
gives nothing new, write that to `REPORT.md` and stop the loop.

## Rules

- Do not weaken a test to make it pass. An xfstests patch must fix a real
  bug or NFS-unsafe assumption in the test, shown with evidence. The reviewer
  checks this.
- Do not guess. Every claim in a patch, doc or report cites a run id, trace
  line, or `file:line` at a named kernel commit.
- One item at a time. Later items keep their own branches. Note when one
  item's patch depends on another's.
- Delete `state/runs/<id>/` artifacts for `done` items, apart from
  `index.md`. They are large.
- When something outside these rules is needed (credentials, a decision
  only the user can make), mark the item `blocked` with the question in
  `REPORT.md` and continue with the next.
