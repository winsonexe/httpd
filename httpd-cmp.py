"""Compare the junit files of httpd-full.sh between the trees.

httpd-cmp.py <dir> lists <test dir>   first runs; writes rerun-<mpm>-<tree>.txt
httpd-cmp.py <dir> reruns             the repeated runs
"""
import collections
import os
import sys
import xml.etree.ElementTree as ET

D, MODE = sys.argv[1], sys.argv[2]
MPMS = ('event', 'motorz', 'worker', 'prefork')
TREES = ('new', 'trunk', 'base')
BAD = ('failed', 'error')


def load(name):
    try:
        root = ET.parse(os.path.join(D, name + '.xml')).getroot()
    except (OSError, ET.ParseError):
        return None
    res = {}
    for c in root.iter('testcase'):
        key = (c.get('classname') or '', c.get('name') or '')
        tags = {x.tag for x in c}
        out = ('error' if 'error' in tags else 'failed' if 'failure' in tags
               else 'skipped' if 'skipped' in tags else 'passed')
        # an error in teardown is a second entry for the same test
        if res.get(key) not in BAD:
            res[key] = out
    return res


def nodeid(key, top):
    parts = key[0].split('.')
    for i in range(len(parts), 0, -1):
        path = '/'.join(parts[:i]) + '.py'
        if os.path.exists(os.path.join(top, path)):
            return '::'.join([path] + parts[i:] + [key[1].split('[')[0]])
    return None


def lists(top):
    for m in MPMS:
        runs = {t: load(f'{m}-{t}') for t in TREES}
        print(f'== {m}')
        for t, r in runs.items():
            if r is None:
                print(f'   {t}: NO RESULT')
            else:
                print(f'   {t}: {len(r)} tests', dict(collections.Counter(r.values())))
        runs = {t: r for t, r in runs.items() if r}
        keys = sorted({k for r in runs.values() for k in r})
        diff = []
        for k in keys:
            outs = {t: r.get(k, 'absent') for t, r in runs.items()}
            seen = {o for o in outs.values() if o != 'absent'}
            if len(seen) > 1:
                diff.append(k)
                print('   DIFFERS', '.'.join(k), outs)
            elif seen & set(BAD):
                print('   SAME   ', '.'.join(k), outs)
            elif 'absent' in outs.values():
                print('   ONLY IN', '.'.join(k), outs)
        if len(diff) > 40:
            print(f'   {len(diff)} differences: too many to repeat')
            continue
        for t, r in runs.items():
            ids = sorted({n for n in (nodeid(k, top) for k in diff if k in r) if n})
            if ids:
                with open(os.path.join(D, f'rerun-{m}-{t}.txt'), 'w') as fd:
                    fd.write('\n'.join(ids) + '\n')


def reruns():
    for m in MPMS:
        bad, ran = collections.Counter(), collections.Counter()
        for t in TREES:
            for i in range(1, 6):
                for k, o in (load(f'r{i}-{m}-{t}') or {}).items():
                    ran[k, t] += o != 'skipped'
                    bad[k, t] += o in BAD
        for k in sorted({k for k, _ in ran}):
            print(f'== {m}', '.'.join(k), {t: f'{bad[k, t]} of {ran[k, t]} bad' for t in TREES if (k, t) in ran})


lists(sys.argv[3]) if MODE == 'lists' else reruns()
