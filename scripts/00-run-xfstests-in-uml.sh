#!/bin/bash
# Run upstream xfstests against NFS inside a User Mode Linux kernel built from
# ./linux. The NFS client and knfsd under test are that tree's, so any kernel
# ref fetch-sources.sh can check out is testable.
#
# The guest's root filesystem is the host's own, over hostfs, so xfstests and
# xfsprogs are whatever the host has installed and nothing is copied into an
# image. nfs-utils is the exception: it is built from the ./nfs-utils
# submodule, and the guest runs that build, not a host package.
# scripts/xfstests-uml-init.sh is the guest's PID 1: it mounts tmpfs over
# every directory it writes, so the host's /etc and /run are never changed.
# The two NFS exports are xfs on UML block
# devices backed by sparse files in RUN_DIR.
#
# xfstests runs as a child of the guest's init, in the initial pid namespace,
# so /proc/locks and friends behave as on bare metal (see generic/504).
#
# UML runs as the invoking user, not root. hostfs writes go through that
# user's permissions, which is what keeps guest root from modifying the host.
#
# Usage: bash scripts/00-run-xfstests-in-uml.sh
#        bash scripts/00-run-xfstests-in-uml.sh generic/001 generic/504
#        bash scripts/00-run-xfstests-in-uml.sh -g quick
#
# Exits with xfstests' own status.

set -euo pipefail

REPO_ROOT="${REPO_ROOT:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
LINUX_DIR="${LINUX_DIR:-${REPO_ROOT}/linux}"
XFSTESTS_DIR="${XFSTESTS_DIR:-${REPO_ROOT}/xfstests}"
BUILD_DIR="${BUILD_DIR:-${LINUX_DIR}/.xfstests-uml}"
NFS_UTILS_DIR="${NFS_UTILS_DIR:-${REPO_ROOT}/nfs-utils}"
# Where the nfs-utils build is installed. The guest reads it at this path.
NFS_UTILS_PREFIX="${NFS_UTILS_PREFIX:-${REPO_ROOT}/nfs-utils-install}"
RUN_DIR="${RUN_DIR:-${REPO_ROOT}/uml-run}"

UML_MEM="${UML_MEM:-2G}"
# Sparse, so this is a ceiling. generic/103 fills one to it.
NFS_IMG_SIZE="${NFS_IMG_SIZE:-8G}"
NFS_VERS="${NFS_VERS:-4.2}"
# Extra mount options, comma-separated, appended to vers= for every NFS
# mount in the guest (for example "nconnect=4").
NFS_MOUNT_OPTS="${NFS_MOUNT_OPTS:-}"
# krb5, krb5i or krb5p: run a KDC in the guest and export and mount with
# that security flavour (scripts/xfstests-uml-init.sh). Empty: sec=sys.
NFS_SEC="${NFS_SEC:-}"
# 0 turns off fs.leases-enable in the guest, which disables knfsd
# delegations. The sysctl is the guest kernel's, so nothing needs restoring.
NFS_DELEGATIONS="${NFS_DELEGATIONS:-1}"
# Space-separated tracefs events ("system:event") to record in the guest,
# for example "nfs4:nfs4_set_delegation nfsd:nfsd_vfs_setattr". Empty means
# no tracing and no tracing in the kernel config. The ring buffer overwrites,
# so RUN_DIR/trace.txt holds the last TRACE_BUFFER_KB of events.
TRACE_EVENTS="${TRACE_EVENTS:-}"
TRACE_BUFFER_KB="${TRACE_BUFFER_KB:-65536}"
# 1 builds the kernel with UML's gcov support and, after the run, writes
# COVERAGE_DIR/coverage.info. UML is an ordinary host process, so the .gcda
# files land in BUILD_DIR when it exits. No HTML: it is ~250 MB, and
# genhtml -o html coverage.info makes it when wanted. nfs-utils is built
# with --coverage too, and its tracefile is COVERAGE_DIR/nfs-utils.info.
COVERAGE="${COVERAGE:-0}"
COVERAGE_DIR="${COVERAGE_DIR:-${REPO_ROOT}/coverage/xfstests-uml}"

DEFAULT_CHECK_ARGS=(-g attr -g acl -g dir)
# See the file for the rules.
EXCLUDE_FILE="${EXCLUDE_FILE:-${REPO_ROOT}/scripts/xfstests-exclude}"
# A second exclude file, for tests that fail in one configuration only (for
# example scripts/xfstests-exclude-krb5p). Same format and the same rules.
EXCLUDE_FILE_EXTRA="${EXCLUDE_FILE_EXTRA:-}"

# Everything the guest needs, built in. UML loads no modules here: the guest
# sees the host's /lib/modules, which belongs to a different kernel.
KCONFIG_ENABLE=(
    HOSTFS BLK_DEV BLK_DEV_UBD BLK_DEV_LOOP
    XFS_FS XFS_POSIX_ACL
    NETWORK_FILESYSTEMS NFS_FS NFS_V3 NFS_V3_ACL NFS_V4 NFS_V4_1 NFS_V4_2 NFS_SWAP
    NFSD NFSD_V3_ACL NFSD_V4
    FILE_LOCKING FS_POSIX_ACL TMPFS TMPFS_POSIX_ACL TMPFS_XATTR
    DEVTMPFS PROC_FS SYSFS MAGIC_SYSRQ
    NET INET IPV6 UNIX
    SWAP AIO IO_URING FHANDLE INOTIFY_USER FANOTIFY
)
[ -z "$TRACE_EVENTS" ] || KCONFIG_ENABLE+=(FTRACE ENABLE_DEFAULT_TRACERS EVENT_TRACING)
# Extra Kconfig symbols, space-separated. For gdb:
# KCONFIG_EXTRA="DEBUG_KERNEL DEBUG_INFO DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT"
KCONFIG_ENABLE+=(${KCONFIG_EXTRA:-})
# UML's own GCOV symbol (arch/um/Kconfig.debug), which needs debug info.
[ "$COVERAGE" != 1 ] ||
    KCONFIG_ENABLE+=(DEBUG_KERNEL DEBUG_INFO DEBUG_INFO_DWARF_TOOLCHAIN_DEFAULT GCOV)

log()  { printf '\n==> %s\n' "$*"; }
die()  { printf 'error: %s\n' "$*" >&2; exit 1; }

check_args=("$@")
[ ${#check_args[@]} -gt 0 ] || check_args=("${DEFAULT_CHECK_ARGS[@]}")
# The guest sees the host's filesystem, so the host paths work in there.
# check takes -E more than once and appends the lists. A named file that is
# missing is an error: silently excluding nothing is how a run goes
# mysteriously red.
for f in "$EXCLUDE_FILE" "$EXCLUDE_FILE_EXTRA"; do
    [ -n "$f" ] || continue
    [ -f "$f" ] || die "no exclude file at ${f}"
    grep -qvE '^\s*(#|$)' "$f" || continue
    check_args=(-E "$f" "${check_args[@]}")
done

[ -f "${LINUX_DIR}/init/main.c" ] ||
    die "${LINUX_DIR} is not a kernel tree -- run: scripts/fetch-sources.sh linux"
[ -f "${XFSTESTS_DIR}/check" ] ||
    die "no xfstests at ${XFSTESTS_DIR} -- git submodule update --init xfstests"
[ -f "${NFS_UTILS_DIR}/configure.ac" ] ||
    die "no nfs-utils at ${NFS_UTILS_DIR} -- git submodule update --init nfs-utils"
for cmd in mkfs.xfs rpcbind request-key ip; do
    command -v "$cmd" >/dev/null ||
        die "$cmd not found -- the guest runs the host's userspace, so install it here"
done
if [ "$COVERAGE" = 1 ]; then
    command -v lcov >/dev/null || die "COVERAGE=1 needs lcov (apt install lcov)"
    # UML's linker scripts keep only the plain .fini_array section, so gcov's
    # exit destructor, emitted into .fini_array.NNNNN, is dropped and no
    # .gcda is ever written.
    for lds in "${LINUX_DIR}/arch/um/include/asm/common.lds.S" \
               "${LINUX_DIR}/arch/um/kernel/dyn.lds.S"; do
        grep -qF '*(.fini_array.*)' "$lds" && continue
        sed -i 's/\*(\.fini_array)/*(.fini_array.*) *(.fini_array)/' "$lds"
        grep -qF '*(.fini_array.*)' "$lds" ||
            die "could not patch .fini_array in ${lds}"
    done
fi

# ---------------------------------------------------------------------------
# Kernel
# ---------------------------------------------------------------------------
log "configuring the UML kernel in ${BUILD_DIR}"
make -C "$LINUX_DIR" O="$BUILD_DIR" ARCH=um defconfig >/dev/null
enable_args=()
for sym in "${KCONFIG_ENABLE[@]}"; do enable_args+=(--enable "$sym"); done
# MODULES off: nothing is loaded (see KCONFIG_ENABLE), and UML's GCOV
# depends on !MODULES.
"${LINUX_DIR}/scripts/config" --file "${BUILD_DIR}/.config" "${enable_args[@]}" \
    --disable MODULES
make -C "$LINUX_DIR" O="$BUILD_DIR" ARCH=um olddefconfig >/dev/null

# olddefconfig silently drops a symbol whose dependencies are unmet. Say
# which, rather than boot a guest that cannot mount NFS. A symbol the tree
# does not define at all is fine: the list spans kernel versions, and for
# example NFS_V4_1 is gone on master, where v4.1 is always built.
missing=()
for sym in "${KCONFIG_ENABLE[@]}"; do
    grep -qx "CONFIG_${sym}=y" "${BUILD_DIR}/.config" && continue
    if grep -rqx --include='Kconfig*' "config ${sym}" "$LINUX_DIR"; then
        missing+=("$sym")
    else
        echo "  ${sym}: not defined in this tree, skipped"
    fi
done
[ ${#missing[@]} -eq 0 ] ||
    die "not enabled after olddefconfig: ${missing[*]}"

log "building the UML kernel"
make -C "$LINUX_DIR" O="$BUILD_DIR" ARCH=um -j"$(nproc)" >"${BUILD_DIR}/build.log" 2>&1 ||
    die "kernel build failed -- see ${BUILD_DIR}/build.log"

# ---------------------------------------------------------------------------
# xfstests, built on the host because the guest runs the host's binaries
# ---------------------------------------------------------------------------
if [ -x "${XFSTESTS_DIR}/ltp/fsstress" ]; then
    log "xfstests already built"
else
    log "building xfstests"
    make -C "$XFSTESTS_DIR" -j"$(nproc)" >/tmp/xfstests-build.log 2>&1 ||
        die "xfstests build failed -- see /tmp/xfstests-build.log"
fi

# ---------------------------------------------------------------------------
# nfs-utils, built from the submodule and installed into NFS_UTILS_PREFIX.
# scripts/xfstests-uml-init.sh puts these binaries in the guest's /usr/sbin.
# ---------------------------------------------------------------------------
# The files nfs-utils reads and writes at run time are compiled in. All of
# them are under /run here, which is tmpfs in the guest, so nothing of a
# host nfs-utils package is needed or read. Three of the paths have no
# configure option; the sources define each under #ifndef, so a header
# included ahead of every source file sets them.
mkdir -p "$NFS_UTILS_PREFIX"
cat > "${NFS_UTILS_PREFIX}/uml-paths.h" <<'EOF'
#define PATH_IDMAPDCONF "/run/idmapd.conf"
#define _PATH_IDMAPDCONF "/run/idmapd.conf"
#define EXP_LOCKFILE "/run/nfs/export-lock"
EOF
nfs_utils_configure=(
    --prefix="$NFS_UTILS_PREFIX"
    # libnfsidmap loads its plugins from /usr/lib/libnfsidmap otherwise.
    --with-pluginpath="${NFS_UTILS_PREFIX}/lib/libnfsidmap"
    --with-statedir=/run/nfs
    --with-nfsconfig=/run/nfs.conf
    --with-mountfile=/run/nfsmount.conf
    # mount.nfs goes to /sbin otherwise, whatever the prefix.
    --disable-sbin-override
    # Building nfsrahead rewrites tools/nfsrahead/99-nfs.rules, which is
    # tracked, and installs it under /usr/lib/udev.
    --disable-nfsrahead
    # configure.ac's first PKG_CHECK_MODULES is inside the nfsrahead branch,
    # so with that disabled configure never looks for pkg-config itself.
    PKG_CONFIG=pkg-config
    # rpc.svcgssd, for the krb5 variants. Off by default.
    --enable-svcgss
    "CPPFLAGS=-include ${NFS_UTILS_PREFIX}/uml-paths.h"
)
[ "$COVERAGE" != 1 ] || nfs_utils_configure+=('CFLAGS=-g -O0 --coverage')
nfs_utils_log="${NFS_UTILS_PREFIX}/build.log"
nfs_utils_stamp="${NFS_UTILS_PREFIX}/.configure-args"
# In-tree: nfs-utils does not build out of tree. Reconfigured only when the
# arguments change; make picks up source changes by itself.
if [ ! -f "${NFS_UTILS_DIR}/Makefile" ] ||
   [ "$(cat "$nfs_utils_stamp" 2>/dev/null)" != "${nfs_utils_configure[*]}" ]; then
    log "configuring nfs-utils"
    (
        cd "$NFS_UTILS_DIR"
        # Not distclean: it deletes files the submodule tracks.
        [ ! -f Makefile ] || make clean
        [ -x configure ] || ./autogen.sh
        ./configure "${nfs_utils_configure[@]}"
    ) >"$nfs_utils_log" 2>&1 || die "nfs-utils configure failed -- see ${nfs_utils_log}"
    echo "${nfs_utils_configure[*]}" > "$nfs_utils_stamp"
fi
log "building nfs-utils"
# statedir and statdpath are overridden for the install only: its hook
# creates the state files, which belong in the guest's tmpfs, not on the host.
{
    make -C "$NFS_UTILS_DIR" -j"$(nproc)" &&
    make -C "$NFS_UTILS_DIR" install \
        statedir="${NFS_UTILS_PREFIX}/var/lib/nfs" statdpath="${NFS_UTILS_PREFIX}/var/lib/nfs"
} >>"$nfs_utils_log" 2>&1 || die "nfs-utils build failed -- see ${nfs_utils_log}"
# Installed setuid, but owned by the invoking user: guest root running it
# would become that user and could not mount.
chmod 755 "${NFS_UTILS_PREFIX}/sbin/mount.nfs"

# ---------------------------------------------------------------------------
# Run directory: everything the guest reads, and where it reports back
# ---------------------------------------------------------------------------
log "preparing ${RUN_DIR}"
rm -rf "$RUN_DIR"
mkdir -p "$RUN_DIR"
for name in test scratch; do
    truncate -s "$NFS_IMG_SIZE" "${RUN_DIR}/${name}.img"
done

# NFSv4 paths are relative to the fsid=0 pseudo-root the guest exports.
# NFSv3 has no pseudo-root and mounts the exported directory's real path,
# which is scripts/xfstests-uml-init.sh's ${base}.
case "$NFS_VERS" in
    3*) nfs_root=/run/nfs-test-env ;;
    *)  nfs_root= ;;
esac
nfs_opts="vers=${NFS_VERS}${NFS_SEC:+,sec=${NFS_SEC}}${NFS_MOUNT_OPTS:+,${NFS_MOUNT_OPTS}}"
# Kerberos names the server by host name (nfs/uml.test), which the guest
# maps to 127.0.0.1.
nfs_server=127.0.0.1
[ -z "$NFS_SEC" ] || nfs_server=uml.test

cat > "${RUN_DIR}/local.config" <<EOF
# generated by 00-run-xfstests-in-uml.sh -- do not edit, it is overwritten
export FSTYP=nfs
export TEST_DEV=${nfs_server}:${nfs_root}/test
export TEST_DIR=/mnt/nfs-test-env/test
export SCRATCH_DEV=${nfs_server}:${nfs_root}/scratch
export SCRATCH_MNT=/mnt/nfs-test-env/scratch
export NFS_MOUNT_OPTIONS="-o ${nfs_opts}"
EOF

cat > "${RUN_DIR}/env" <<EOF
XFSTESTS_DIR='${XFSTESTS_DIR}'
NFS_UTILS_PREFIX='${NFS_UTILS_PREFIX}'
NFS_VERS='${NFS_VERS}'
NFS_OPTS='${nfs_opts}'
NFS_ROOT='${nfs_root}'
NFS_SERVER='${nfs_server}'
NFS_SEC='${NFS_SEC}'
NFS_DELEGATIONS='${NFS_DELEGATIONS}'
TRACE_EVENTS='${TRACE_EVENTS}'
TRACE_BUFFER_KB='${TRACE_BUFFER_KB}'
EOF
printf '%s\n' "${check_args[@]}" > "${RUN_DIR}/check-args"

log "under test"
echo "  kernel:       $(make -s -C "$LINUX_DIR" O="$BUILD_DIR" ARCH=um kernelrelease)"
echo "  source:       $(git -C "$LINUX_DIR" describe --always --dirty 2>/dev/null || echo unknown)"
echo "  nfs-utils:    $(git -C "$NFS_UTILS_DIR" describe --always --dirty 2>/dev/null || echo unknown)"
echo "  mount opts:   ${nfs_opts}"
echo "  delegations:  $([ "$NFS_DELEGATIONS" = 1 ] && echo on || echo off)"
echo "  trace events: ${TRACE_EVENTS:-(none)}"
echo "  coverage:     $([ "$COVERAGE" = 1 ] && echo "on (${COVERAGE_DIR})" || echo off)"
echo "  check args:   ${check_args[*]}"

# ---------------------------------------------------------------------------
# Boot. Arguments after "--" go to init: bash, with the script as its
# argument, so the script needs no exec bit. The guest powers itself off
# when check finishes; the status file is how its result gets out.
# ---------------------------------------------------------------------------
# Counters from an earlier run would otherwise be added to this one's.
[ "$COVERAGE" != 1 ] || find "$BUILD_DIR" "$NFS_UTILS_DIR" -name '*.gcda' -delete

log "booting the guest"
# UML_WRAPPER is a command prefix, for example "gdbserver :2345".
${UML_WRAPPER:-} "${BUILD_DIR}/linux" \
    mem="$UML_MEM" \
    rootfstype=hostfs rootflags=/ rw \
    ubd0="${RUN_DIR}/test.img" ubd1="${RUN_DIR}/scratch.img" \
    con0=fd:0,fd:1 con=null ssl=null \
    quiet \
    init=/bin/bash \
    -- "${REPO_ROOT}/scripts/xfstests-uml-init.sh" "$RUN_DIR" </dev/null || true

rm -f "${RUN_DIR}/test.img" "${RUN_DIR}/scratch.img"

if [ "$COVERAGE" = 1 ]; then
    log "collecting coverage into ${COVERAGE_DIR}"
    mkdir -p "$COVERAGE_DIR"
    # geninfo warns per source line; that goes to lcov.log, not the console.
    if ! lcov -q -t xfstests-uml -o "${COVERAGE_DIR}/coverage.info" -c -d "$BUILD_DIR" \
            --ignore-errors mismatch,negative,inconsistent 2>"${COVERAGE_DIR}/lcov.log"; then
        grep -v 'WARNING' "${COVERAGE_DIR}/lcov.log" | tail -n 20 >&2
        die "lcov failed -- the errors above are from ${COVERAGE_DIR}/lcov.log"
    fi
    lcov --summary "${COVERAGE_DIR}/coverage.info" 2>&1 | sed 's/^/  /'
    # The guest's nfs-utils processes wrote these .gcda files through hostfs.
    lcov -q -t xfstests-uml -o "${COVERAGE_DIR}/nfs-utils.info" -c -d "$NFS_UTILS_DIR" \
            --ignore-errors mismatch,negative,inconsistent 2>"${COVERAGE_DIR}/nfs-utils-lcov.log" ||
        die "lcov failed for nfs-utils -- see ${COVERAGE_DIR}/nfs-utils-lcov.log"
    lcov --summary "${COVERAGE_DIR}/nfs-utils.info" 2>&1 | sed 's/^/  /'
fi

[ -f "${RUN_DIR}/status" ] ||
    die "the guest exited without a result -- see the console output above and ${RUN_DIR}/dmesg.txt"
status="$(cat "${RUN_DIR}/status")"
if [ "$status" -eq 0 ]; then
    log "xfstests passed"
else
    log "xfstests failed (status $status) -- see ${XFSTESTS_DIR}/results/"
fi
exit "$status"
