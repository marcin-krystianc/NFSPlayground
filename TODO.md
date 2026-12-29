# TODO

Open work, with a pointer to the evidence for each item. Updated 2026-11-20.

## Patches to send upstream

### 1. krb5i reply-page accounting

`patches/svc-send-account-reply-pages.patch`. Analysis in
`docs/krb5i-reply-page-reuse.md`. NFS reads over `sec=krb5i` fail with EIO
because the GSS integrity checksum lands on a page past `rq_next_page`,
which is reused while the socket still holds it.

Before sending:

- Replace the placeholder `Fixes:` with `5df5dd03a8f7` ("sunrpc: Use
  sendmsg(MSG_SPLICE_PAGES) rather then sendpage").
- Decide on `Cc: stable@vger.kernel.org` and `Assisted-by:`. Neither is there.
- In the doc's "Rejected alternatives", give the real reason the fix is not
  in `svcauth_gss_wrap_integ()`: the backchannel. `svc_process_bc()` replies
  from a buffer with `pages == NULL` (`net/sunrpc/svc.c:1723`), reaches
  `svc_authorise()`, and never reaches `svc_send()`. Also name
  `svc_rdma_save_io_pages()` (`net/sunrpc/xprtrdma/svc_rdma_sendto.c:1006`),
  which takes exactly `[rq_respages, rq_next_page)`.
- The doc justifies the conditional with `fs/nfsd/nfs3proc.c:598`, but that
  reservation is trimmed before `svc_send()` on success
  (`fs/nfsd/nfs3proc.c:628`). Cite a surviving error path instead: READLINK
  (`:193`) or READDIRPLUS `goto out` (`:670`).

### 3. xfstests: `_compare_range` leaves readers running (generic/118)

`patches/xfstests/0001-common-reflink-reap-_compare_range-readers.patch`,
applied in CI. Fixes the `test-118: Directory not empty` cleanup failure.
Before sending: add `Signed-off-by`.

### 3a. xfstests: generic/313 compares whole seconds

`patches/xfstests/0002-src-t_truncate_cmtime-compare-full-timestamps.patch`,
applied in CI. generic/313 failed 1 in 100 and 1 in 300 local iterations
(UML, NFSv4.2, delegations on) with `ctime not updated after ftruncate`.
The coarse clock can advance less than the test's `sleep(1)`. When the
first stamp falls within a tick after a second boundary, both stamps are
in the same second. The patch's commit message has the measurements. Not
shown: that the CI failures (krb5i, delegations-on, delegations-off; kernel
02b8b9287 in run 48260384531) have the same cause, since those logs have
no timestamps, and that the coarse clock lags this way outside UML.
Before sending: add `Signed-off-by`.

## Issues found, no patch

### 5. nfs/001 under krb5i and krb5p

Setting a large NFSv4 ACL fails with `EINVAL`, per
`docs/krb5i-reply-page-reuse.md`. Not investigated. CI skips it
(`nfs4_setfacl utility required`): the `xfstests-uml` action does not install
`nfs4-acl-tools`.

## Known upstream, excluded

Reasons are in `scripts/xfstests-exclude` and, for the v3 legs only,
`scripts/xfstests-exclude-v3`.

- generic/258, generic/634: timestamps lost under an NFSv4.2 delegation. Jeff
  Layton's backdated-timestamp series covers 258; 634's future dates stay
  clamped.
- generic/444, v3 legs only: NFSv3 MKDIR cannot carry an ACL. On the v4 legs
  it is not run, since NFSv4 has no POSIX ACLs here ("ACLs not supported").
