#!/usr/bin/env python3
"""VP9 superframe and frame-header checks against an independent writer.

Headers are written here from the VP9 Bitstream Specification v0.7, 6.2 and
Annex B. Compressed data is opaque and never reaches a decoder.
"""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import random
from lamp_test import ROOT
from packet_check import Bits, IDR, IRAP, Oracle

KEY, INTER, INTRA, REPEAT = range(4)
BODY = bytes(range(1, 30))


def frame(kind=INTER, *, show=1, w=320, h=180, profile=0, ten=0, space=2, full=0, refresh=1, refs=(0, 1, 2), resilient=0, found=0,
          render=None, slot=0, marker=2, sync=0x498342, sub=(1, 1), rgb=False, body=BODY):
    b = Bits().u(marker, 2).u(profile & 1, 1).u(profile >> 1, 1)
    if profile == 3:
        b.u(0, 1)
    if kind == REPEAT:
        return b.u(1, 1).u(slot, 3).data()
    b.u(0, 1).u(0 if kind == KEY else 1, 1).u(show, 1).u(resilient, 1)

    def color():
        if profile >= 2:
            b.u(ten, 1)   # 0 ten bits, 1 twelve
        b.u(7 if rgb else space, 3)
        if not rgb:
            b.u(full, 1)
            if profile & 1:
                b.u(sub[0], 1).u(sub[1], 1).u(0, 1)
        elif profile & 1:
            b.u(0, 1)

    def size():
        b.u(w-1, 16).u(h-1, 16)
        rendered()

    def rendered():
        b.u(render is not None, 1)
        if render:
            b.u(render[0]-1, 16).u(render[1]-1, 16)
    if kind == KEY:
        b.u(sync, 24)
        color()
        size()
    else:
        if not show:
            b.u(kind == INTRA, 1)
        if not resilient:
            b.u(0, 2)
        if kind == INTRA:
            b.u(sync, 24)
            if profile > 0:
                color()
            b.u(refresh, 8)
            size()
        else:
            b.u(refresh, 8)
            for i, r in enumerate(refs):
                b.u(r, 3).u(i & 1, 1)
            for i in range(3):
                b.u(i == found, 1)
                if i == found:
                    break
            if found >= 3:
                b.u(w-1, 16).u(h-1, 16)
            rendered()
    return b.u(1, 1).data(body)


def superframe(*frames, width=2, count=None, sizes=None, marker=None):
    sizes = sizes or [len(f) for f in frames]
    m = 0xC0 | width-1 << 3 | (count or len(frames))-1
    index = bytes([m])+b''.join(s.to_bytes(width, 'little') for s in sizes)+bytes([m if marker is None else marker])
    return b''.join(frames)+index


def main():
    argparse.ArgumentParser(description=__doc__).parse_args()
    oracle = Oracle('vp9')
    run = lambda name, packets, mode='--check': oracle.run(name, b'', packets, mode)
    ff = 0xFF
    key, start = [KEY, IRAP | IDR, ff], frame(KEY)
    good = {
        'plain': ([start, frame(), frame(refs=(7, 0, 3), refresh=0), frame(found=3)], [key, [INTER, 0, ff], [INTER, 0, ff], [INTER, 0, ff]]),
        'hidden': ([start, superframe(frame(show=0, refresh=4), frame()), frame(REPEAT, slot=2)], [key, [INTER, 0, ff], [REPEAT, 0, ff]]),
        'many-hidden': ([start, superframe(*[frame(show=0)]*7, frame(REPEAT, slot=5))], [key, [REPEAT, 0, ff]]),
        'intra-only': ([start, superframe(frame(INTRA, show=0), frame())], [key, [INTER, 0, ff]]),
        'resilient': ([start, frame(resilient=1), superframe(frame(INTRA, show=0, resilient=1), frame(resilient=1))], [key, [INTER, 0, ff], [INTER, 0, ff]]),
        'key-and-hidden': ([superframe(frame(KEY, show=0), frame())], [[INTER, IRAP | IDR, ff]]),
        'hidden-then-key': ([start, superframe(frame(show=0), frame(KEY))], [key, [KEY, 0, ff]]),
        'one-in-index': ([superframe(start, width=4)], [key]),
        'render-size': ([frame(KEY, render=(640, 360)), frame(render=(1, 1))], [key, [INTER, 0, ff]]),
        'marker-in-data': ([frame(KEY, body=bytes([0xC9])), frame(body=BODY+bytes([0xDF]))], [key, [INTER, 0, ff]]),
        'keys': ([start, start, frame(KEY, resilient=1)], [key]*3),
        'slack-before-index': ([superframe(frame(show=0) and start, sizes=[len(start)-3])], [key]),
    }
    pictures = 0
    for name, (packets, expected) in good.items():
        a = run(name, packets)
        assert a['packets'] == expected and a['size'] == a['visible'] == [320, 180] and a['depth'] == 8, (name, a)
        pictures += len(packets)
    for width in (1, 2, 3, 4):
        assert run(f'index-{width}', [start, superframe(frame(show=0), frame(show=0), frame(), width=width)])['packets'][1] == [INTER, 0, ff]
    rng = random.Random(0x767039)
    for i in range(150):
        w, h, profile = rng.randrange(16, 8193), rng.randrange(16, 8193), rng.choice([0, 2])
        kw = dict(w=w, h=h, profile=profile, space=rng.randrange(7), full=rng.randrange(2))
        packets = [frame(KEY, **kw)]
        for _ in range(rng.randrange(6)):
            hidden = [frame(rng.choice([INTER, INTRA]), show=0, refresh=rng.randrange(256), resilient=rng.randrange(2), **kw) for _ in range(rng.randrange(3))]
            last = frame(refs=[rng.randrange(8) for _ in range(3)], found=rng.randrange(4), refresh=rng.randrange(256), **kw)
            packets.append(superframe(*hidden, last, width=rng.choice([2, 3, 4])) if hidden else last)
        a = run(f'random-{i:03}', packets)
        assert len(a['packets']) == len(packets) and a['packets'][0] == key and a['size'] == [w, h], (i, a)
        assert a['depth'] == (10 if profile else 8) and a['extra'][:3] == [kw['full'], profile, kw['space']], (i, a, kw)
        pictures += len(packets)
    bad = [('empty', b'', 1), ('marker', frame(marker=1), 1), ('sync', frame(KEY, sync=0x498343), 1), ('header-cut', frame()[:3], 1), ('resized', frame(KEY, w=640), 2),
           ('resized-inter', frame(found=3, h=182), 2), ('hidden-alone', frame(show=0), 2), ('two-shown', superframe(frame(), frame()), 2), ('last-hidden', superframe(frame(show=0), frame(show=0)), 2),
           ('zero-size', superframe(frame(show=0), frame(), sizes=[0, 8]), 1), ('oversize', superframe(frame(show=0), frame(), sizes=[8, 5000]), 1), ('ten-later', frame(KEY, profile=2), 2),
           ('profile-1', frame(KEY, profile=1), 2), ('profile-3', frame(KEY, profile=3), 2), ('rgb', frame(KEY, rgb=True), 2), ('range-changes', frame(KEY, full=1), 2), ('intra-size', superframe(frame(INTRA, show=0, w=640), frame()), 2)]
    for name, packet, error in bad:
        assert run('bad-'+name, [start, packet, start])['packets'] == [key, error], (name, error, run('bad-'+name, [start, packet, start]))
    first = [('inter-first', frame(), 1), ('intra-first', superframe(frame(INTRA, show=0), frame()), 1), ('repeat-first', frame(REPEAT), 1), ('twelve', frame(KEY, profile=2, ten=1), 2),
             ('tiny', frame(KEY, w=15), 2), ('wide', frame(KEY, w=8193), 2)]
    for name, packet, error in first:
        assert run('first-'+name, [packet])['packets'] == [error], (name, error, run('first-'+name, [packet]))
    guard = run('guard', [start, superframe(frame(show=0, refresh=4), frame(INTRA, show=0), frame(found=3)), frame(REPEAT, slot=2), frame(refs=(5, 6, 7))], '--guard')
    print(f'{pictures+8} pictures, {len(bad)+len(first)} refusals, {guard["tried"]} damaged packets on protected memory')
    sha = lambda x: hashlib.sha256(Path(x).read_bytes()).hexdigest()
    report = dict(result='passed', platform=platform.platform(), cpu_only=True, pictures=pictures+8, refusals=[x[0] for x in bad+first], guard=guard,
                  sources={s: sha(ROOT/s) for s in ('src/vp9.s', 'src/vp9.inc', 'src/packet_check.inc', 'src/packet_bits.inc', 'tests/packet-check-oracle.c', 'tests/packet_check.py', 'tests/verify-vp9.py')}, object_sha256=sha(oracle.object))
    (oracle.out/'vp9-verification.json').write_text(json.dumps(report, indent=2)+'\n')
    print('Passed')


if __name__ == '__main__':
    main()
