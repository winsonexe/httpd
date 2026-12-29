"""Compare the junit files of httpd-full2.sh.

httpd-cmp2.py <dir> selfcheck <label>           no error but heartbeat noise?
httpd-cmp2.py <dir> pair <new test> <trunk test>  f-new against f-base
httpd-cmp2.py <dir> reruns                      the repeated runs

The sandbox has no network, so mod_heartbeat warns every second. A test which
passed and only failed in teardown because of these warnings counts as passed.
"""
import collections
import os
import re
import sys
import xml.etree.ElementTree as ET

D, MODE = sys.argv[1], sys.argv[2]
MPMS = ('event', 'motorz', 'worker', 'prefork')
BAD = ('failed', 'error')
LOGLINE = re.compile(r'\[\w{3} \w{3} +\d+ [\d:.]+ \d{4}\] \[[^\n]*')
HEAD = re.compile(r'apache logged (\d+) errors and (\d+) warnings during this test')


def is_noise(elem):
    text = elem.text or ''
    head, lines = HEAD.search(text), LOGLINE.findall(text)
    return bool(head and head.group(1) == '0' and lines
                and len(set(lines)) == int(head.group(2))
                and all('AH02099: ' in x for x in lines))


def load(name):
    """({test: outcome}, number of ignored errors), or (None, 0)"""
    try:
        root = ET.parse(os.path.join(D, name + '.xml')).getroot()
    except (OSError, ET.ParseError):
        return None, 0
    res, noise = {}, 0
    for c in root.iter('testcase'):
        key = (c.get('classname') or '', c.get('name') or '')
        out = 'passed'
        for x in c:
            if x.tag == 'skipped' and out == 'passed':
                out = 'skipped'
            elif x.tag == 'failure':
                out = 'failed'
            elif x.tag == 'error':
                if is_noise(x):
                    noise += 1
                elif out != 'failed':
                    out = 'error'
        # an error in teardown can be a second entry for the same test
        if res.get(key) not in BAD and not (out == 'passed' and key in res):
            res[key] = out
    return res, noise


def nodeid(key, top):
    parts = key[0].split('.')
    for i in range(len(parts), 0, -1):
        path = '/'.join(parts[:i]) + '.py'
        if os.path.exists(os.path.join(top, path)):
            func = key[1].split('[')[0]
            with open(os.path.join(top, path), encoding='utf-8') as fd:
                if not re.search(rf'def {re.escape(func)}\(', fd.read()):
                    return None
            return '::'.join([path] + parts[i:] + [func])
    return None


def show(name, res, noise):
    if res is None:
        print(f'   {name}: NO RESULT')
    else:
        print(f'   {name}: {len(res)} tests', dict(collections.Counter(res.values())),
              f'(ignored {noise} heartbeat errors)')


def write(name, keys, top):
    ids = sorted({n for n in (nodeid(k, top) for k in keys) if n})
    if ids:
        with open(os.path.join(D, name), 'w') as fd:
            fd.write('\n'.join(ids) + '\n')


def pair(new_top, trunk_top):
    for m in MPMS:
        print(f'== {m}')
        runs = {}
        for t in ('new', 'base'):
            runs[t], noise = load(f'{m}-{t}')
            show(f'{m}-{t}', runs[t], noise)
        if None in runs.values():
            continue
        diff, same = [], []
        for k in sorted(set(runs['new']) | set(runs['base'])):
            n, b = runs['new'].get(k, 'absent'), runs['base'].get(k, 'absent')
            if n != b:
                diff.append(k)
                print('   DIFFERS', '.'.join(k), f'new={n} base={b}')
            elif n in BAD:
                same.append(k)
                print('   SAME   ', '.'.join(k), n)
        write(f'trunk-{m}.txt', diff + same, trunk_top)
        if len(diff) > 40:
            print(f'   {len(diff)} differences: too many to repeat')
            continue
        for t, top in (('new', new_top), ('base', new_top), ('trunk', trunk_top)):
            write(f'again-{m}-{t}.txt', diff, top)


def reruns():
    for m in MPMS:
        res, noise = load(f'only-{m}-trunk')
        if res:
            show(f'only-{m}-trunk', res, noise)
            for k, o in sorted(res.items()):
                print('     ', '.'.join(k), o)
        bad, ran = collections.Counter(), collections.Counter()
        for t in ('new', 'base', 'trunk'):
            for i in range(1, 6):
                for k, o in (load(f'r{i}-{m}-{t}')[0] or {}).items():
                    ran[k, t] += o != 'skipped'
                    bad[k, t] += o in BAD
        for k in sorted({k for k, _ in ran}):
            print(f'== {m}', '.'.join(k), {t: f'{bad[k, t]} of {ran[k, t]} bad'
                                           for t in ('new', 'base', 'trunk') if (k, t) in ran})


def selfcheck(label):
    res, noise = load(label)
    show(label, res, noise)
    left = [k for k, o in (res or {}).items() if o == 'error']
    for k in left[:20]:
        print('   NOT EXPLAINED', '.'.join(k))
    sys.exit(res is None or bool(left))


{'selfcheck': selfcheck, 'pair': pair, 'reruns': reruns}[MODE](*sys.argv[3:])
