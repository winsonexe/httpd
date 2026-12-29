#!/bin/bash
# Third part of httpd-full.sh: httpd-full2.sh with the logs of pytest_suite in memory.
# pytest_suite appends to t/logs/error_log and never empties it, 460 MB a run; a tmpfs
# keeps the old files as they are, uses no disk space and is gone after each run.
#   f-new against f-base (PR 1) shows what PR 2 changes; f-trunk only runs the
#   core tests and whatever differs or fails, to tell what trunk does.
# Needs the trees which httpd-full.sh built. Ordinary user, no network, no sudo.
# Removes nothing itself; pyhttpd starts every group of tests with empty logs.
set -u
. <(sed '/^bwrap --unshare-user/,$d' "$HOME/httpd-ci-20261229/httpd-ci.sh")
SHA[f-asan]=a6165b25b15aba61577109bf17ad9e283f1d2c41
F=$W/work/full; MINFREE=${MINFREE:-1400}
CLASSIC="test_build.py pytest_suite/tests modules/core"
CMP="python3 $W/httpd-cmp2.py $F"

LOGS=(); SIZE=(); bwrap --help 2>&1 | grep -q -- '--size' && SIZE=(--size 1000000000)
eval "$(declare -f box | sed 's#--bind $W/work /work#--bind $W/work /work "${LOGS[@]}"#')"
declare -f box | grep -q LOGS || die "cannot add the log mount to box()"

free() { df -Pm $W | awk 'NR==2{print $4}'; }
guarded() { # guarded <log> <command>: run in the sandbox, stop when the disk fills up
    local p a; LOW=$(free)
    [ $LOW -ge $MINFREE ] || die "only $LOW MB free before $1"
    box 1000 nonet "$2" > $1 2>&1 < /dev/null & p=$!
    while kill -0 $p 2>/dev/null; do
        a=$(free); [ $a -lt $LOW ] && LOW=$a
        if [ $a -lt $MINFREE ]; then pkill -TERM -P $p; wait $p; die "$a MB free during $1"; fi
        sleep 5
    done
    wait $p
}
suite() { # suite <label> <tree> <mpm> <seconds> <pytest arguments>
    local s=$SECONDS rc
    [ -s $F/$1.xml ] && { say "$1: already done"; return 0; }
    LOGS=(); [ -d $W/work/$2/test/pytest_suite/t/logs ] && LOGS=("${SIZE[@]}" --tmpfs /work/$2/test/pytest_suite/t/logs)
    guarded $F/$1.log "cd /work/$2 && export MPM=$3 TMPDIR=/work/full/tmp && timeout -k 30 $4 make check-all-pytest PYTEST_ARGS='-v --junitxml=/work/full/$1.xml $5'"; rc=$?
    say "$1: rc=$rc $((SECONDS-s))s lowest free ${LOW}MB $(grep -E '^=+ .*(passed|failed|error).* =+$' $F/$1.log | tail -1 | tr -d =) no-space messages: $(grep -c 'No space left' $F/$1.log)"
}
asan() {
    box 1000 nonet "cd /work/f-asan && ./buildconf --with-apr=/usr/bin/apr-1-config &&
        NOTEST_CFLAGS='-ggdb -fsanitize=address -fno-sanitize-recover=address -fno-omit-frame-pointer' ./configure --prefix=/work/inst-f-asan \
            --enable-mods-shared=reallyall --with-mpm=event --enable-mpms-shared=all --with-apr=/usr --with-apr-util=/usr && make -j2"
}

# 0. the filter for the noise of mod_heartbeat has to explain every error of the first run
$CMP selfcheck event-new || die "event-new has errors which are not heartbeat noise"

# 1. trunk, core tests
for m in event worker prefork motorz; do suite trunkcore-$m f-trunk $m 1800 "test_build.py modules/core"; done

# 2. PR 2 against PR 1
suite event-base f-base event 5400 ""
for m in motorz worker prefork; do for t in new base; do suite $m-$t f-$t $m 3000 "$CLASSIC"; done; done
$CMP pair $W/work/f-new/test $W/work/f-trunk/test

# 3. what fails or differs: once in trunk; what differs: five times more in each
for m in event motorz worker prefork; do
    [ -s $F/trunk-$m.txt ] && suite only-$m-trunk f-trunk $m 1800 "$(tr '\n' ' ' < $F/trunk-$m.txt)"
    for t in new base trunk; do
        [ -s $F/again-$m-$t.txt ] || continue
        for i in 1 2 3 4 5; do suite r$i-$m-$t f-$t $m 1800 "$(tr '\n' ' ' < $F/again-$m-$t.txt)"; done
    done
done
$CMP reruns

# 4. PR 2 with AddressSanitizer: core tests, four MPMs
LOGS=(); [ -e $W/done/build-f-asan ] || [ $(free) -gt 3000 ] || { say "FULL3-DONE, ASan skipped: only $(free) MB free"; exit 0; }
stage source-f-asan source_ f-asan; stage venv-f-asan venv f-asan; stage build-f-asan asan
for m in event worker prefork motorz; do
    [ -s $F/asan-$m.xml ] || guarded $F/asan-$m.log "cd /work/f-asan && export MPM=$m TMPDIR=/work/full/tmp ASAN_OPTIONS=log_path=/work/full/asan-$m.report:detect_leaks=0:disable_coredump=0 && timeout -k 30 1800 make check-all-pytest PYTEST_ARGS='-v --junitxml=/work/full/asan-$m.xml test_build.py modules/core'"
    say "asan-$m: $(grep -E '^=+ .*(passed|failed|error).* =+$' $F/asan-$m.log | tail -1 | tr -d =) sanitizer reports: $(cat $F/asan-$m.report.* 2>/dev/null | grep -c 'ERROR: AddressSanitizer')"
    grep -E '^(FAILED|ERROR) ' $F/asan-$m.log | cut -c1-200
done
say FULL3-DONE; du -sm $W; df -h $W | tail -1
