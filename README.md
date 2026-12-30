# NFSPlayground

Runs upstream [xfstests](https://git.kernel.org/pub/scm/fs/xfs/xfstests-dev.git)
against the Linux NFS client and knfsd, for different kernel branches and
different mount and server configurations.

Each run builds a User Mode Linux kernel from the chosen kernel ref and runs
xfstests inside it. The NFS client and knfsd under test are that kernel's.
No VM and no separate server machine are needed.

## Running locally

```sh
git submodule update --init xfstests
scripts/fetch-sources.sh                     # ./linux, default nfsd-testing
bash scripts/00-run-xfstests-in-uml.sh -g quick
```

Arguments are passed to xfstests' `check`. With none, the runner uses
`-g attr -g acl -g dir`. It exits with xfstests' own status.

The guest runs the host's userspace over hostfs, so xfstests' build
dependencies, `nfs-kernel-server`, `nfs-common` and, for the krb5
configurations, the KDC packages must be installed on the host. The
"Install dependencies" step of
[.github/actions/xfstests-uml/action.yml](.github/actions/xfstests-uml/action.yml)
has the Ubuntu 24.04 package list.

### Kernel ref

`scripts/fetch-sources.sh` checks out `LINUX_REF` from `LINUX_URL` into
`./linux`. `LINUX_REF` can be a branch, a tag or a commit SHA. The default is
`nfsd-testing` from the GitHub copy of the NFSD tree
(`https://github.com/chucklever/linux.git`).

```sh
LINUX_URL=https://github.com/gregkh/linux.git LINUX_REF=master scripts/fetch-sources.sh
```

### Configuration

Environment variables of `scripts/00-run-xfstests-in-uml.sh`:

| Variable | Default | Meaning |
|---|---|---|
| `NFS_VERS` | `4.2` | NFS version to mount: `3`, `4.0`, `4.1` or `4.2`. |
| `NFS_MOUNT_OPTS` | empty | Extra mount options, comma-separated, such as `nconnect=4`. |
| `NFS_SEC` | empty (`sec=sys`) | `krb5`, `krb5i` or `krb5p`. Runs a KDC in the guest. |
| `NFS_DELEGATIONS` | `1` | `0` disables knfsd delegations in the guest. |
| `KCONFIG_EXTRA` | empty | Extra Kconfig symbols, space-separated. |
| `TRACE_EVENTS` | empty | tracefs events to record in the guest, written to `uml-run/trace.txt`. |
| `EXCLUDE_FILE` | `scripts/xfstests-exclude` | Tests to skip, in `check -E` format. |
| `EXCLUDE_FILE_EXTRA` | empty | A second exclude file for one configuration. |
| `COVERAGE` | `0` | `1` builds with gcov and writes `coverage/xfstests-uml/coverage.info`. |

The header of the script documents the rest.

## CI

[.github/workflows/xfstests-uml.yml](.github/workflows/xfstests-uml.yml) runs
`-g quick` on every push to `master`, on pull requests and nightly. Its
matrix is one job per kernel ref and configuration pair.

- Kernel refs: `linux_ref` in the matrix. It is `nfsd-testing` now. `master`
  and `nfsd-next` are commented out. Refs starting with `nfsd-` come from
  the NFSD tree, other refs from the stable tree.
- Configurations: `delegations-off`, `delegations-on`, `v4.1`, `v4.0`, `v3`,
  `nconnect-4`, `krb5i`, `krb5p`. To add one, add a `cfg` entry with a
  unique `name` and the fields that differ: `vers`, `opts`, `sec`,
  `delegations`, `patches`, `check_args`.

[.github/workflows/coverage.yml](.github/workflows/coverage.yml) runs the same
configurations on `nfsd-testing` with gcov, merges the results and publishes
the report from `master` at
[marcin-krystianc.github.io/NFSPlayground](https://marcin-krystianc.github.io/NFSPlayground/).

## Patches and excluded tests

- `patches/` holds kernel patches. `xfstests-uml.yml` applies the files in
  `KERNEL_PATCHES` to every job, and a `cfg` entry's `patches` to that job
  only. `coverage.yml` applies `COVERAGE_PATCHES`. No workflow applies
  `svc-send-account-reply-pages.patch`.
- `patches/xfstests/` holds fixes to the xfstests submodule, applied on
  every job through `XFSTESTS_PATCHES`.
- [scripts/xfstests-exclude](scripts/xfstests-exclude) lists the excluded
  tests, each with its reason.

## Fixes these tests found

knfsd bugs first seen here as xfstests failures, and where the fix landed.
All three fixes are in Chuck Lever's `nfsd-testing` and `nfsd-next`
branches and have not reached mainline yet.

- **RPCSEC_GSS privacy left the decode stream stale.** After `gss_unwrap()`
  shortens the head iovec by the GSS token header and the confounder,
  `svcauth_gss_unwrap_priv()` adjusted only `xdr->nwords`, leaving
  `xdr->end` 32 bytes past the plaintext. An argument spanning the head and
  the page array was then consumed out of step, and nfsd decoded the next
  COMPOUND operation from argument data and returned `NFS4ERR_OP_ILLEGAL`.
  Found with `generic/486` under `sec=krb5p`, which failed in that
  configuration and nowhere else.
  Fix by us: [`97bf905e837e`](https://git.kernel.org/pub/scm/linux/kernel/git/cel/linux.git/commit/?id=97bf905e837e345107c2ed3efb2e65108e081e0e)
  "SUNRPC: reset the svc decode stream after unwrapping a privacy request"
  ([posting](https://patch.msgid.link/20261007204917.1818086-1-marcin.krystianc@gmail.com)).
  `Fixes: 42140718ea26`, so the bug dates from v6.3.

- **The GSS integrity checksum was written past `rq_next_page`.** The MIC is
  encoded after the last operation, onto a page beyond `rq_next_page`, so
  `svc_rqst_release_pages()` never releases it and the next reply from the
  same nfsd thread overwrites it while TCP still holds a `MSG_SPLICE_PAGES`
  reference to the previous one. The client receives another reply's token.
  Found here as NFS reads over `sec=krb5i` failing with `EIO`; the analysis
  and the evidence are in
  [docs/krb5i-reply-page-reuse.md](docs/krb5i-reply-page-reuse.md).
  Fix by Abhinandan Ekande:
  [`10cbdb3691a6`](https://git.kernel.org/pub/scm/linux/kernel/git/cel/linux.git/commit/?id=10cbdb3691a67c97ff8761965caa0e46a911094d)
  "SUNRPC: in svcauth_gss_wrap_integ() resync rq_next_page after the GSS
  wrap"
  ([posting](https://patch.msgid.link/20260922134858.2219136-1-aekande@redhat.com)).
  Found independently of this repo: that commit credits mmap and
  fscache workloads, carries no `Reported-by`, and blames
  `d7de37d6d7cc` where the analysis here blamed `5df5dd03a8f7`. It resyncs
  in `svcauth_gss_wrap_integ()` rather than in `svc_send()`, which is where
  `patches/svc-send-account-reply-pages.patch` does it.

- **NFS_ACL SETACL rejected an empty access ACL.** The xdrgen SETACL
  decoders in `nfsd-testing` answer `ACL3ERR_INVAL` to a request that sets
  `NA_ACL` with zero entries. The Linux NFSv3 client sends that request
  when it creates a directory under a default ACL whose inherited access
  ACL is equivalent to the mode, so `mkdir` fails with `EINVAL`. Found with
  `generic/319` and `generic/697` on the `v3` leg.
  Fix: [series 1220861](https://patchwork.kernel.org/series/1220861/).

Bugs found here that are still unfixed are tracked in [TODO.md](TODO.md).

## Also here

- [TODO.md](TODO.md) lists the patches waiting to be sent and the bugs found
  so far.
- [docs/xfstests-vs-pynfs.md](docs/xfstests-vs-pynfs.md) describes what each
  suite tests and where they differ.
- `scripts/00-run-xfstests-on-vm-and-docker.sh` runs xfstests with the host
  kernel's NFS client against NFS servers in Docker.
  except the `generic-313-unpatched` leg.
  `0002-src-t_truncate_cmtime-compare-full-timestamps.patch` makes
  generic/313 compare full timestamps instead of whole seconds. The
  intermittent "ctime not updated after ftruncate" failures reproduced
  locally (NFSv4.2, delegations on) were caused by the whole-second
  comparison. The CI failures (krb5i, delegations-on, delegations-off)
  show the same message but no timestamps. The `generic-313-patched` and
  `generic-313-unpatched` legs of `xfstests-uml.yml` run generic/313 200
  times with and without the patch.

## Layout

`xfstests/`, `pynfs/` and `nfs-utils/` are git submodules. `linux/` is
gitignored and fetched by `scripts/fetch-sources.sh`.
