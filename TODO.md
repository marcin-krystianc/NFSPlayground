# TODO

Open work, with a pointer to the evidence for each item. Updated 2026-12-28.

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

### 5. nfs/001 under krb5i and krb5p

Setting a large NFSv4 ACL fails with `EINVAL`, per
`docs/krb5i-reply-page-reuse.md`. Not investigated. CI skips it
(`nfs4_setfacl utility required`): the `xfstests-uml` action does not install
`nfs4-acl-tools`.

## Known upstream, excluded

Reasons are in `scripts/xfstests-exclude` and, for the v3 legs only,
`scripts/xfstests-exclude-v3`.

- generic/444, v3 legs only: NFSv3 MKDIR cannot carry an ACL. On the v4 legs
  it is not run, since NFSv4 has no POSIX ACLs here ("ACLs not supported").
## Candidate fixes, not sent

- generic/258, generic/634 with delegations on: times set with utimensat()
  under a timestamp delegation were lost at DELEGRETURN.
  `patches/nfs-send-explicit-times-in-setattr-under-timestamp-delegation.patch`
  sends them in a SETATTR; 258 passed with it alone.
  `patches/nfsd-keep-times-holder-set-with-setattr.patch` keeps them
  against the delegated times and the restamp of a written file. In local
  UML runs (2026-12-10) 634's times survived the remount only with both
  patches; its year-2147483647 file was not checked there (the host's
  uutils touch cannot parse the date). On hold: fixes for the same bug
  are posted on linux-nfs, see "Upstream status" below. If sent anyway:
  - add `Signed-off-by`. Both posted client fixes use `Fixes: aba41e90aade`
    ("NFSv4.2: fix setattr caching of TIME_[MODIFY|ACCESS]_SET when
    timestamps are delegated"); Jeff Layton's nfsd patch uses
    `Fixes: 6ae30d6eb26b` ("nfsd: add support for delegated timestamps");
  - known gaps: a read delegation with delegated atime records no atime at
    grant, so a future atime set by the holder is still clamped there; an
    mtime set back to exactly its value at grant after a WRITE is still
    restamped at DELEGRETURN (as before the patch);
  - the CB_GETATTR part of the nfsd patch (a GETATTR from another client
    during the delegation) is not exercised by 258 or 634; test it, for
    example with pynfs.

  Upstream status, checked 2026-12-28. Nothing is merged: the subjects below
  are not in `torvalds/linux` master or `linux-next` master, and the nfsd one
  is not in `cel/linux` `nfsd-testing`, `nfsd-next` or `nfsd-fixes`. The NFS
  client maintainer trees were not checked directly. Links are under
  `https://lore.kernel.org/linux-nfs/`.

  - Bug report, Zorro Lang, 2026-12-13: "[BUG] NFSv4.2 delegated
    timestamps: explicit utimensat() times silently lost via
    FATTR4_TIME_DELEG_* on unmount" (`ax67vIXN5bMM6c6y@zlang-mailbox`).
    Found with generic/258. generic/634 is not mentioned on the list.
  - Client fix A, Jeff Layton, 2026-12-18: "[PATCH v3 12/26] NFS: send
    explicit timestamps to the server under a delegated mtime"
    (`20261218-nfs-write-congestion-v3-12-1da701b0b38a@kernel.org`). Same
    change as our client patch, except for mtime = now with an explicit
    atime: ours stamps mtime locally and sends only the atime, his sends
    both times to the server. He said the same day that he will send a
    smaller v4 of the series. No v4 found.
  - Client fix B, Zorro Lang, 2026-12-20: "[PATCH] NFSv4: stop proxying
    explicit utimensat times via TIME_DELEG"
    (`20261220204443.1696189-1-zlang@kernel.org`). Also returns the
    delegation before the SETATTR, so the explicit times are not sent
    again as delegated times. Reviewed-by Jeff Layton, 2026-12-21. One of
    A and B has to respin; Zorro offered a v2 on Jeff's branch.
  - Tests, Zorro Lang, 2026-12-20: "[PATCH 0/4] fstests: verify explicit
    utimensat under delegated timestamps"
    (`20261220211258.1701920-1-zlang@kernel.org`). Adds generic/999 and
    nfs/002.
  - Server fix, Jeff Layton, 2026-12-18: "[PATCH v4 11/13] nfsd: recall a
    timestamp delegation before its holder's plain time set"
    (`20261218-delegts-wt-v4-11-850eb03f1667@kernel.org`), in "nfsd: a
    pile of bugfixes". Not the mechanism of our nfsd patch: it recalls the
    holder's delegation before the set, ours drops a delegated time the
    inode already holds. It also targets a stale holder time that differs
    from the set, which ours does not handle. v1 and v2 ("ignore a stale
    holder time after the holder's plain time set") ignored holder times
    for a lag window instead. Chuck Lever's review questions on v4 11/13
    (2026-12-18) are unanswered. No v5 found.

  To watch:
  - Jeff Layton's v4 client series, Zorro Lang's v2, a v5 of the nfsd
    series, and "applied" replies from the maintainers.
  - When one lands in `nfsd-testing` or `linux-next`, run 258 and 634 on
    it and drop our patch if they pass.

  Not posted, worth a reply to the threads instead of a patch:
  - 634 needed a server-side change in our runs. Client fix A alone may
    not pass it against current knfsd. Client fix B may, without a server
    change. Neither is tested here.
  - The nfsd v4 11/13 commit message says the recall falls mainly on
    callers that don't own the file. With client fix A every owner's
    explicit utimensat() triggers it.
  - The mixed case where our client patch and fix A differ.
