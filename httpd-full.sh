#!/bin/bash
# Full pytest suites on Linux, the way .github/workflows/linux.yml runs them:
#   f-new    PR 2
#   f-base   PR 1, which PR 2 is stacked on, with the new restart tests
#   f-trunk  trunk without either
# Ordinary user, unprivileged sandbox, no network for builds and tests, no sudo.
# Network use: git fetch of the public fork, python packages for the test venv.
# To undo: delete $W/work/f-* and $W/work/full.
set -u
. <(sed '/^bwrap --unshare-user/,$d' "$HOME/httpd-ci-20261229/httpd-ci.sh")
N=a6165b25b15aba61577109bf17ad9e283f1d2c41
SHA[f-new]=$N; SHA[f-asan]=$N
SHA[f-base]=37d39cf577c77ccac9600759456fcfd007ab413e
SHA[f-trunk]=ad788f2a608e8b109cdee3f80b172eaf51e65881
LDAPSHA=e989de0527b2ce5013cf128df390599596944ee2
F=$W/work/full; mkdir -p $F/tmp
CLASSIC="test_build.py pytest_suite/tests modules/core"

suite() { # suite <label> <tree> <mpm> <seconds> <pytest arguments>
    local s=$SECONDS rc
    [ -s $F/$1.xml ] && { say "$1: already done"; return 0; }
    box 1000 nonet "cd /work/$2 && export MPM=$3 TMPDIR=/work/full/tmp && timeout -k 30 $4 make check-all-pytest PYTEST_ARGS='-v --junitxml=/work/full/$1.xml $5'" > $F/$1.log 2>&1 < /dev/null; rc=$?
    say "$1: rc=$rc $((SECONDS-s))s $(grep -E '^=+ .*(passed|failed|error).* =+$' $F/$1.log | tail -1 | tr -d =)"
}
clients() { box 1000 nonet "cd /work/$1/test/clients && make"; }
asan() {
    box 1000 nonet "cd /work/f-asan && ./buildconf --with-apr=/usr/bin/apr-1-config &&
        NOTEST_CFLAGS='-ggdb -fsanitize=address -fno-sanitize-recover=address -fno-omit-frame-pointer' ./configure --prefix=/work/inst-f-asan \
            --enable-mods-shared=reallyall --with-mpm=event --enable-mpms-shared=all --with-apr=/usr --with-apr-util=/usr && make -j2"
}

# 1. LDAP cache cleanup with its adjusted test (tree of the earlier run)
git -C $W/work/ldap fetch -q --depth=1 $REPO $LDAPSHA && git -C $W/work/ldap checkout -q FETCH_HEAD -- modules/ldap test/modules/ldap || die "ldap checkout"
box 1000 nonet "cd /work/ldap && make -j2" > $F/ldap-make.log 2>&1 < /dev/null || { tail -15 $F/ldap-make.log; die "ldap make"; }
for m in event worker prefork motorz; do suite ldap-$m ldap $m 900 modules/ldap; done

# 2. the three trees, all built in the same environment
for t in f-new f-trunk f-base; do
    stage source-$t source_ $t
    if [ $t = f-base ]; then
        git -C $W/work/$t fetch -q --depth=1 $REPO $N && git -C $W/work/$t checkout -q FETCH_HEAD -- test/modules/core/test_008_restart.py || die "base test"
    fi
    stage venv-$t venv $t; stage build-$t build $t; stage clients-$t clients $t
done
grep -hE 'warning:' $W/log/build-f-new.log | grep -E 'server/mpm|mpm_unix|mpm_common' | head

# 3. everything with event; the classic suite and the core tests with the other MPMs
for t in new trunk base; do suite event-$t f-$t event 5400 ""; done
for m in motorz worker prefork; do for t in new trunk base; do suite $m-$t f-$t $m 3000 "$CLASSIC"; done; done

# 4. what differs between the trees, five times more in each
python3 $W/httpd-cmp.py $F lists $W/work/f-new/test
for m in event motorz worker prefork; do for t in new trunk base; do
    [ -s $F/rerun-$m-$t.txt ] || continue
    for i in 1 2 3 4 5; do suite r$i-$m-$t f-$t $m 1800 "$(tr '\n' ' ' < $F/rerun-$m-$t.txt)"; done
done; done
python3 $W/httpd-cmp.py $F reruns

# 5. PR 2 with AddressSanitizer: core tests, four MPMs
stage source-f-asan source_ f-asan; stage venv-f-asan venv f-asan; stage build-f-asan asan
for m in event worker prefork motorz; do
    rm -f $W/work/f-asan/asan.log.*
    [ -s $F/asan-$m.xml ] || box 1000 nonet "cd /work/f-asan && export MPM=$m TMPDIR=/work/full/tmp ASAN_OPTIONS=log_path=/work/f-asan/asan.log:detect_leaks=0:disable_coredump=0 && timeout -k 30 1800 make check-all-pytest PYTEST_ARGS='-v --junitxml=/work/full/asan-$m.xml test_build.py modules/core'" > $F/asan-$m.log 2>&1 < /dev/null
    say "asan-$m: $(grep -E '^=+ .*(passed|failed|error).* =+$' $F/asan-$m.log | tail -1 | tr -d =) sanitizer reports: $(cat $W/work/f-asan/asan.log.* 2>/dev/null | grep -c 'ERROR: AddressSanitizer')"
    grep -E '^(FAILED|ERROR) ' $F/asan-$m.log | cut -c1-200
done
say FULL-DONE; du -sm $W; df -h $W | tail -1
