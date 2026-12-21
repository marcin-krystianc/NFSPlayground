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

## Issues found, no patch

### 4. read() returns EBUSY on NFS

`docs/nfs-read-ebusy.md`. `nfs_file_read()` propagates an
`invalidate_inode_pages2()` failure that `nfs_file_write()` ignores.
Triggered by `cce0be6eb497`. Precedent: `874f946376de`.

- Report to linux-nfs with the reproducer.
- Move the instrumentation from the VM (`~/gssdbg/ebusy-probes.diff`) into
  the repo.

### 5. nfs/001 under krb5i and krb5p

Setting a large NFSv4 ACL fails with `EINVAL`, per
`docs/krb5i-reply-page-reuse.md`. Not investigated. CI skips it
(`nfs4_setfacl utility required`): the `xfstests-uml` action does not install
`nfs4-acl-tools`.

## Known upstream, excluded

The reason is in `scripts/xfstests-exclude`.
`scripts/xfstests-exclude-v3`.

- generic/444, v3 legs only: NFSv3 MKDIR cannot carry an ACL. On the v4 legs

## Candidate fixes, not sent

- generic/258, generic/634 with delegations on: times set with utimensat()
  under a timestamp delegation were lost at DELEGRETURN.
  `patches/nfs-send-explicit-times-in-setattr-under-timestamp-delegation.patch`
  sends them in a SETATTR; 258 passed with it alone.
  `patches/nfsd-keep-times-holder-set-with-setattr.patch` keeps them
  against the delegated times and the restamp of a written file. In local
  UML runs (2026-12-10) 634's times survived the remount only with both
  patches; its year-2147483647 file was not checked there (the host's
  uutils touch cannot parse the date). Before sending:
  - add `Signed-off-by`, and a `Fixes:` tag if one applies (not found:
    the local nfsd-testing tree is shallow);
  - check against Jeff Layton's delegated-timestamp rework (linux-nfs,
    "[PATCH 0/5] nfsd: more fixes for delegated timestamp issues",
    2026-12-02, says it is in progress);
  - known gaps: a read delegation with delegated atime records no atime at
    grant, so a future atime set by the holder is still clamped there; an
    mtime set back to exactly its value at grant after a WRITE is still
    restamped at DELEGRETURN (as before the patch);
  - the CB_GETATTR part of the nfsd patch (a GETATTR from another client
    during the delegation) is not exercised by 258 or 634; test it, for
    example with pynfs.

## CI and harness

### 6. generic/095 and item 4

In `-g quick` and not excluded, so any NFSv4.2 leg can flake on item 4.
Leave it, or exclude it with a link once item 4 is reported.
