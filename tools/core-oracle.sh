#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
unset FILLING_DEFAULT FILLING_TILESIZE PUZZLES_SHOW_CURSOR
mkdir -p .build/core-oracle
cc -O2 -Ivendor/puzzles tools/core-oracle.c vendor/puzzles/random.c \
    vendor/puzzles/misc.c vendor/puzzles/malloc.c vendor/puzzles/dsf.c \
    vendor/puzzles/nullfe.c -lm -o .build/core-oracle/core-oracle

python3 - <<'PY'
from datetime import date, timedelta
import json
from pathlib import Path
import random
from subprocess import check_output

root = Path('fixtures/core-v1')
traces = root / 'traces'
bad = root / 'saves/bad'
traces.mkdir(parents=True, exist_ok=True)
bad.mkdir(parents=True, exist_ok=True)


def oracle(*args):
    return check_output(['.build/core-oracle/core-oracle', *args])


with (root / 'rng.jsonl').open('wb') as out:
    for seed in ['', '0', 'test', '123456789012345', '雪と氷', 'a' * 65, 'filling-daily-v1-2024-02-29']:
        out.write(oracle('rng', seed, '512'))

with (root / 'generate.jsonl').open('wb') as out:
    for size in ['9x7', '13x9', '17x13']:
        for variant, count in [(size, 60), (size + 'g', 20)]:
            for i in range(count):
                seed = ['', 'test', '雪と氷', '0', '0123456789'][i] if i < 5 else f'oracle-{i}'
                out.write(oracle('generate', variant, seed))
    for size in ['1x1', '2x2', '3x3', '1x9', '5x1', '20x20', '30x30']:
        for seed in ['test', '0', '314159265358979']:
            out.write(oracle('generate', size, seed))
    dates = {date(2024, 2, 29), date(2026, 12, 31), date(2027, 1, 1)}
    dates.update(date(2026, 11, 8) + timedelta(days=i) for i in range(64))
    for day in sorted(dates):
        out.write(oracle('generate', '13x9', f'filling-daily-v1-{day}'))


small = '3x3:a21a321b'


def trace(name, commands, game=small):
    source = traces / f'{name}.trace'
    source.write_text(f'id {game}\n' + commands.replace('; ', '\n') + '\n', encoding='utf8')
    result = oracle('trace', source)
    source.with_suffix('.jsonl').write_bytes(result)
    return result


trace('single', 'set 0 2; set 0 2; undo; redo; set 0 0; set 0 0; undo; redo')
trace('drag', 'set 7,3,4,0,3 3; set 0,3,8 3; set 8,7,3,0 0; undo; redo')
trace('clues', 'set 1,2,4,5,6 1; set 4,3,7 3; set 1,2,3 0; set 1 0')
trace('errors', 'set 1,2 1; set 1,2,3 3; undo; reload; redo', '2x2:1c')
trace('blocked', 'set 0 3; set 3 1; set 3 0; set 0 0; undo; redo')
trace('large-digit', 'set 3,7 9; hint - -; set 0 4; set 3 3; undo; redo')
trace('two-by-two', 'set 0,3 4; set 0,3 3; hint - -; undo; redo', '2x2#test')
trace('hint-selection', 'hint 7,3,4 0; hint 3,7 8; undo; redo; hint 4,5 8')
trace('hint-cursor', 'hint - 8; undo; hint - -; hint - 6; hint - 0; hint - 7')
trace('hint-wrong', 'set 7,8 1; hint 7 8; hint 7 8; hint 6 -; hint - -')
trace('hint-full', 'solve; hint - -; hint 0,3 7; undo; hint - -; redo')
trace('hint-unsolved', 'hint - -; hint 0 1; set 1,2 1; hint 0 -', '3x3:i')
trace('edit-solution', 'solve; set 0 1; undo; redo; set 3 0; reload; hint - -; restart')
trace('solve-again', 'solve; solve; undo; undo; redo; redo; reload')
trace('redo-cut', 'set 0 2; set 3 3; undo; set 8 2; redo; undo; hint - -; redo')
trace('restart', 'restart; undo; redo; hint - -; restart; undo; redo; restart; undo; redo')
trace('history', 'set 0 2; hint - 7; solve; restart; undo; undo; undo; undo; redo; redo; redo; redo')
trace('reload', 'reload; set 0 2; reload; hint - -; undo; reload; redo; solve; reload; restart; reload')
trace('manual', 'set 7,3 3; set 0 2; set 8 2; undo; redo; hint - -; reload')
trace('explicit-id', 'hint - -; id 3x3#test; undo; redo; id 3x3:a21a321b; undo')
trace('new-game', 'hint - -; new; undo; undo; redo; redo; new; undo; redo')
trace('new-branch', 'set 0 2; hint - -; undo; new; undo; set 3 3; redo')
trace('clear-undo', 'new; clear-history; undo; hint - -; clear-history; undo; redo')
trace('clear-redo', 'new; undo; clear-history; redo; new; reload; undo')
trace('clueless', 'hint 12,2,1 4; solve; undo; redo; restart; reload', '9x7g#test')
trace('clueless-large', 'hint - 100; hint - -; solve; undo; reload; redo', '17x13g#test')
trace('unicode', 'hint - -; reload; new; undo; redo', '5x1#雪と氷')
trace('escaped-seed', 'reload; hint - -; restart', '1x9#"quoted"\\:#seed')
trace('empty-seed', 'reload; solve; restart; undo', '1x1#')
trace('daily', 'hint - -; solve; undo; redo; reload', '13x9#filling-daily-v1-2024-02-29')

rng = random.Random(0xF111)
for size, area in [('3x3g', 9), ('5x4', 20), ('9x7', 63)]:
    commands = []
    for _ in range(220):
        action = rng.choice(['set'] * 8 + ['hint'] * 4 + ['undo'] * 3 + ['redo'] * 2 +
                            ['new', 'solve', 'restart', 'clear-history', 'reload'])
        if action in ('set', 'hint'):
            cells = ','.join(str(i) for i in rng.sample(range(area), rng.randint(1, 5)))
            if action == 'set':
                action = f'set {cells} {rng.randrange(10)}'
            else:
                cursor = rng.choice(['-', str(rng.randrange(area))])
                action = f'hint {rng.choice([cells, "-"])} {cursor}'
        commands.append(action)
    trace(f'random-{size}', '\n'.join(commands), f'{size}#random')

result = trace('save-source', 'set 0 2; hint - 7; solve; restart; undo')
save = json.loads(result.splitlines()[-1])['save']
cases = {f'truncated-{n}': save[:n] for n in (0, 5, 11, 40, 60, 100, 140, len(save)-3, len(save)-1)}
cases['trailing-data'] = save + 'garbage\n'


def change(name, old, new):
    assert old in save, old
    cases[name] = save.replace(old, new, 1)


change('magic', 'Simon', 'Timon')
change('version', 'VERSION :1:1', 'VERSION :1:2')
change('game', 'Filling', 'Bridges')
change('separator', 'VERSION :', 'VERSION ;')
change('long-field', 'GAME    :7:', 'GAME    :70:')
change('short-field', 'GAME    :7:', 'GAME    :6:')
change('negative-length', 'VERSION :1:', 'VERSION :-1:')
change('nondecimal-length', 'VERSION :1:', 'VERSION :x:')
change('no-desc', 'DESC    :8:a21a321b\n', '')
change('short-desc', 'a21a321b', 'a21a321a')
change('long-desc', 'a21a321b', 'a21a321z')
change('no-params', 'PARAMS  :3:3x3\n', '')
change('no-cparams', 'CPARAMS :3:3x3\n', '')
change('zero-width', '3x3', '0x3')
change('zero-position', 'STATEPOS:1:4', 'STATEPOS:1:0')
change('past-end', 'STATEPOS:1:4', 'STATEPOS:1:6')
change('no-position', 'STATEPOS:1:4\n', '')
change('no-count', 'NSTATES :1:5\n', '')
change('few-states', 'NSTATES :1:5', 'NSTATES :1:4')
change('extra-states', 'NSTATES :1:5', 'NSTATES :1:6')
change('zero-states', 'NSTATES :1:5', 'NSTATES :1:0')
change('duplicate-count', 'NSTATES :1:5', 'NSTATES :1:5\nNSTATES :1:5')
change('move-index', '0_2', '9_2')
change('move-separator', '0_2', '0,2')
change('move-digit', '0_2', '0_x')
change('move-large', 'MOVE    :3:0_2', 'MOVE    :4:0_10')
change('hint-index', 'H7_3', 'H9_3')
change('solve-length', '10:s221332132', '9:s22133213')
change('restart-desc', 'RESTART :8:a21a321b', 'RESTART :8:a21a321z')
with (root / 'saves/bad.jsonl').open('wb') as out:
    for name, text in sorted(cases.items()):
        path = bad / f'{name}.sav'
        path.write_bytes(text.encode('ascii'))
        out.write(oracle('check-save', path))
PY
