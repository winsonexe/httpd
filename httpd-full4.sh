#!/bin/bash
# What the review of PR 2 still asked for:
#   1. restart tests with STRESS_TEST=1 on unmodified trunk, PR 1 and PR 2
#   2. pytest_suite and core tests of PR 2 with a multicast route in the sandbox,
#      so that mod_heartbeat works and its test and the shutdown checks can pass
#   3. more build configurations of .github/workflows/linux.yml: maintainer mode with
#      -Werror, UBSan, everything linked statically, worker linked statically
# Ordinary user, unprivileged sandbox, no sudo. Deletes nothing. Network: git fetch of
# the public fork and python packages. New files: work/g-*, work/full/{s,n,g}-*.
set -u
. <(sed '/^bwrap --unshare-user/,$d' "$HOME/httpd-ci-20261229/httpd-ci.sh")
NEW=eea67ed701b6cf5c89a431955e436d6d5bd0a440
F=$W/work/full; MINFREE=${MINFREE:-1400}; NEWTREE=${NEWTREE:-f-new-eea}
LOGS=(); SIZE=(); bwrap --help 2>&1 | grep -q -- '--size' && SIZE=(--size 1000000000)
eval "$(declare -f box | sed 's#--bind $W/work /work#--bind $W/work /work "${LOGS[@]}"#')"
declare -f box | grep -q LOGS || die "cannot add the log mount to box()"
cat > $F/mcast.py <<'PY'
# add a multicast route over lo in this network namespace and check that it works
import ctypes, fcntl, socket, struct
dev = ctypes.create_string_buffer(b"lo")
sa = lambda a: struct.pack("HH4s8x", socket.AF_INET, 0, socket.inet_aton(a))
rt = struct.pack("L16s16s16sHhLPhPLLH", 0, sa("224.0.0.0"), sa("0.0.0.0"), sa("240.0.0.0"),
                 1, 0, 0, 0, 0, ctypes.addressof(dev), 0, 0, 0).ljust(120, b"\0")
fcntl.ioctl(socket.socket(socket.AF_INET, socket.SOCK_DGRAM), 0x890B, rt)
r = socket.socket(socket.AF_INET, socket.SOCK_DGRAM); r.bind(("", 27998)); r.settimeout(3)
r.setsockopt(socket.IPPROTO_IP, socket.IP_ADD_MEMBERSHIP,
             socket.inet_aton("239.0.0.1") + socket.inet_aton("0.0.0.0"))
socket.socket(socket.AF_INET, socket.SOCK_DGRAM).sendto(b"x", ("239.0.0.1", 27998))
assert r.recv(8) == b"x"
print("multicast over lo works")
PY
# the same sandbox; CAP_NET_ADMIN counts only for its own network and is dropped before the tests
eval "$(declare -f box | sed '1s/box/mbox/; s#--unshare-net)#--unshare-net --cap-add CAP_NET_ADMIN)#; s#bash -ec "\$\*"#bash -ec "python3 /work/full/mcast.py; exec setpriv --ambient-caps=-all --inh-caps=-all bash -ec \\"\\$0\\"" "$*"#')"
declare -f mbox | grep -q 'CAP_NET_ADMIN' && declare -f mbox | grep -q setpriv || die "cannot build mbox()"

free() { df -Pm $W | awk 'NR==2{print $4}'; }
guarded() { # guarded <log> <box|mbox> <command>
    local p a; LOW=$(free); [ $LOW -ge $MINFREE ] || die "only $LOW MB free before $1"
    $2 1000 nonet "$3" > $1 2>&1 < /dev/null & p=$!
    while kill -0 $p 2>/dev/null; do
        a=$(free); [ $a -lt $LOW ] && LOW=$a
        if [ $a -lt $MINFREE ]; then pkill -TERM -P $p; wait $p; die "$a MB free during $1"; fi
        sleep 5
    done
    wait $p
}
bad() { python3 - "$1" <<'PY'
import sys, xml.etree.ElementTree as E
for c in E.parse(sys.argv[1]).iter("testcase"):
    for x in c:
        if x.tag in ("failure", "error"):
            m = " ".join((x.get("message") or "").split())
            print("      %s %s.%s: %s" % (x.tag, c.get("classname"), c.get("name"), m[:300]))
PY
}
suite() { # suite <label> <box|mbox> <tree> <mpm> <seconds> <environment> <pytest arguments>
    local s=$SECONDS rc=-
    [ -d $W/work/$3 ] || { say "$1: no tree $3"; return 0; }
    LOGS=(); [ -d $W/work/$3/test/pytest_suite/t/logs ] && LOGS=("${SIZE[@]}" --tmpfs /work/$3/test/pytest_suite/t/logs)
    if [ ! -s $F/$1.xml ]; then
        guarded $F/$1.log $2 "cd /work/$3 && export MPM=$4 TMPDIR=/work/full/tmp $6 && timeout -k 30 $5 make check-all-pytest PYTEST_ARGS='-v --junitxml=/work/full/$1.xml $7'"; rc=$?
    fi
    say "$1: rc=$rc $((SECONDS-s))s $(grep -E '^=+ .*(passed|failed|error).* =+$' $F/$1.log | tail -1 | tr -d =)"
    [ -s $F/$1.xml ] && bad $F/$1.xml || tail -5 $F/$1.log
}
st() { # like stage(), for smaller trees; a failure is reported and does not end the script
    local n=$1; shift; LOGS=()
    [ -e $W/done/$n ] && return 0
    [ $(free) -gt 1900 ] || { say "$n skipped: only $(free) MB free"; return 1; }
    say "begin $n"; "$@" > $W/log/$n.log 2>&1 || { say "$n FAILED"; grep -E 'error:|Error ' $W/log/$n.log | head -20; tail -5 $W/log/$n.log; return 1; }
    touch $W/done/$n; say "end   $n, $(free) MB free"
}
src4() { local d=$W/work/$1; [ ! -e $d ] || { echo "$d exists"; return 1; }
    git init -q $d && git -C $d fetch -q --depth=1 $REPO $NEW && git -C $d checkout -q FETCH_HEAD && [ $(git -C $d rev-parse HEAD) = $NEW ]; }
conf() { # conf <tree> <environment> <configure arguments>
    box 1000 nonet "cd /work/$1 && ./buildconf --with-apr=/usr/bin/apr-1-config --with-errors && $2 ./configure --prefix=/work/inst-$1 $3 --with-apr=/usr --with-apr-util=/usr && make -j2"; }

[ -d $W/work/$NEWTREE ] || die "no $NEWTREE"
( cd $W/work/f-new && cat server/mpm_unix.c server/mpm/*/*.c include/mpm_common.h | sha256sum; cd ../$NEWTREE && cat server/mpm_unix.c server/mpm/*/*.c include/mpm_common.h | sha256sum )
mbox 1000 nonet "id -u; grep CapEff /proc/self/status" || die "no multicast in the sandbox"

say "== 1. STRESS_TEST=1"
R="test_build.py modules/core/test_002_restarts.py modules/core/test_008_restart.py"
for m in event worker prefork motorz; do for t in f-trunk f-base $NEWTREE; do suite s-$m-$t box $t $m 1200 STRESS_TEST=1 "$R"; done; done

say "== 2. with multicast"
suite n-heartbeat mbox $NEWTREE event 300 X=1 "pytest_suite/tests/t/modules/test_heartbeat.py"
for m in event worker prefork motorz; do suite n-$m mbox $NEWTREE $m 3000 X=1 "test_build.py pytest_suite/tests modules/core"; done

say "== 3. build configurations"
A="--enable-mods-shared=reallyall"
st src-g-werror src4 g-werror && st build-g-werror conf g-werror "NOTEST_CFLAGS='-Werror -O2'" "$A --enable-maintainer-mode --with-mpm=event --enable-mpms-shared=all"
ls -la $W/work/g-werror/server/mpm/*/.libs/*.so 2>/dev/null | awk '{print "   ",$5,$NF}'
if st src-g-ubsan src4 g-ubsan && st venv-g-ubsan venv g-ubsan && st build-g-ubsan conf g-ubsan "NOTEST_CFLAGS='-fsanitize=undefined -fno-sanitize-recover=undefined' NOTEST_LIBS=-lubsan" "$A --disable-http2 --with-mpm=event --enable-mpms-shared=all"; then
    for m in event worker prefork motorz; do
        suite g-ubsan-$m box g-ubsan $m 1200 "UBSAN_OPTIONS=log_path=/work/full/ubsan-$m.report" "test_build.py modules/core"
        say "   sanitizer reports: $(cat $F/ubsan-$m.report.* 2>/dev/null | grep -c 'runtime error')"
    done
fi
if st src-g-static src4 g-static && st venv-g-static venv g-static && st build-g-static conf g-static "" "--enable-mods-static=reallyall"; then
    suite g-static-event box g-static event 1200 X=1 "test_build.py modules/core"; fi
if st src-g-worker src4 g-worker && st venv-g-worker venv g-worker && st build-g-worker conf g-worker "" "$A --with-mpm=worker"; then
    suite g-worker-static box g-worker worker 1200 X=1 "test_build.py modules/core"; fi
say FULL4-DONE; du -sm $W/work/g-* 2>/dev/null; df -h $W | tail -1
