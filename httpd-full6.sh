#!/bin/bash
# The all-static build (--enable-mods-static=reallyall) again. mod_ssl_ct is linked in and
# refuses to start without CTSCTStorage; the pytest_suite configuration sets it, the one
# of pyhttpd does not. This adds the directive to the test copy, runs the core tests and
# pytest_suite, and builds unmodified trunk the same way if a core test still fails.
# Ordinary user, unprivileged sandbox, no sudo. Deletes nothing.
set -u
. <(sed '/^\[ -d \$W\/work\/\$NEWTREE \]/,$d' "$HOME/httpd-ci-20261229/httpd-full5.sh")
TRUNK=$(git -C $W/work/f-trunk rev-parse HEAD) || die "no f-trunk"
sct() { # the directive that test/pytest_suite/t/conf/extra.conf.in has as well
    local c=$W/work/$1/test/pyhttpd/conf/httpd.conf.template
    grep -q CTSCTStorage $c || printf '\n<IfModule mod_ssl_ct.c>\n    CTSCTStorage .\n</IfModule>\n' >> $c
    git -C $W/work/$1 diff --stat; mkdir -p $W/work/$1/test/pytest_suite/t/logs
}
say "eea67ed: $(git -C $W/work/g-static rev-parse HEAD), trunk: $TRUNK"
sct g-static
suite g-static-sct-event box g-static event 1200 X=1 "test_build.py modules/core"
suite g-static-suite-event box g-static event 3000 X=1 "test_build.py pytest_suite/tests" | cut -c1-260 > $F/full6-suite.txt
grep -v AH02099 $F/full6-suite.txt; say "teardown errors with AH02099: $(grep -c AH02099 $F/full6-suite.txt)"
if grep -Eq '<(failure|error)' $F/g-static-sct-event.xml; then
    NEW=$TRUNK
    if st src-g-static-trunk src4 g-static-trunk && st venv-g-static-trunk venv g-static-trunk && st build-g-static-trunk conf g-static-trunk "" "--enable-mods-static=reallyall"; then
        sct g-static-trunk; suite g-static-trunk-sct-event box g-static-trunk event 1200 X=1 "test_build.py modules/core"; fi
fi
say FULL6-DONE; df -h $W | tail -1
