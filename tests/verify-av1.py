#!/usr/bin/env python3
"""AV1 configuration and temporal-unit checks against an independent writer.

Headers are written here from the AV1 Bitstream Specification 5.3-5.9 and the
ISO media binding's av1C record. Tile data is opaque and never reaches a decoder.
"""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import random
from lamp_test import ROOT
from packet_check import Bits, DISPOSABLE, IDR, IRAP, Oracle

KEY, INTER, INTRA, SWITCH, REPEAT = range(5)
BODY = bytes(range(1, 24))


def leb128(n, width=0):
    out = bytearray()
    while n >> 7 or len(out)+1 < width:
        out.append(n & 127 | 128)
        n >>= 7
    return bytes(out)+bytes([n])


def obu(kind, payload=b'', *, sized=True, layer=None, width=0, forbidden=0):
    head = bytes([forbidden << 7 | kind << 3 | (layer is not None) << 2 | sized << 1])
    if layer is not None:
        head += bytes([layer[0] << 5 | layer[1] << 3])
    return head+(leb128(len(payload), width) if sized else b'')+payload


DEFAULT = dict(w=320, h=180, profile=0, reduced=0, timing=0, equal=0, ticks=0, model=0, delay_bits=5, removal_bits=7, present_bits=9, initial=0,
               points=((0, 4, 0, 0),), w_bits=None, h_bits=None, ids=0, delta_len=2, id_extra=1, order=7, choose_screen=1, screen=0, choose_integer=1, integer=0,
               superres=0, high=0, mono=0, color=None, full=0, grain=0)


def sequence(**kw):
    """-> the settings with derived field lengths, and the OBU payload."""
    s = dict(DEFAULT, **kw)
    unknown = set(kw)-set(DEFAULT)
    assert not unknown, unknown
    b = Bits().u(s['profile'], 3).u(s['reduced'], 1).u(s['reduced'], 1)
    if s['reduced']:
        b.u(4, 5)
        s.update(timing=0, model=0, points=((0, 4, 0, 0),), ids=0, order=0)
    else:
        b.u(s['timing'], 1)
        if s['timing']:
            b.u(1, 32).u(30, 32).u(s['equal'], 1)
            if s['equal']:   # uvlc
                n = s['ticks']+1
                b.u(n, 2*n.bit_length()-1)
            b.u(s['model'], 1)
            if s['model']:
                b.u(s['delay_bits']-1, 5).u(1, 32).u(s['removal_bits']-1, 5).u(s['present_bits']-1, 5)
        else:
            s['model'] = 0
        b.u(s['initial'], 1).u(len(s['points'])-1, 5)
        for idc, level, tier, has_model in s['points']:
            b.u(idc, 12).u(level, 5)
            if level > 7:
                b.u(tier, 1)
            if s['model']:
                b.u(has_model, 1)
                if has_model:
                    b.u(1, s['delay_bits']).u(1, s['delay_bits']).u(0, 1)
            if s['initial']:
                b.u(idc & 1, 1)
                if idc & 1:
                    b.u(3, 4)
    s['w_bits'] = s['w_bits'] or max(1, (s['w']-1).bit_length())
    s['h_bits'] = s['h_bits'] or max(1, (s['h']-1).bit_length())
    b.u(s['w_bits']-1, 4).u(s['h_bits']-1, 4).u(s['w']-1, s['w_bits']).u(s['h']-1, s['h_bits'])
    if not s['reduced']:
        b.u(s['ids'], 1)
        if s['ids']:
            b.u(s['delta_len']-2, 4).u(s['id_extra']-1, 3)
    s['id_bits'] = s['delta_len']+s['id_extra'] if s['ids'] else 0
    b.u(0, 3)
    s['screen_mode'] = s['integer_mode'] = 2
    if not s['reduced']:
        b.u(0b1010, 4).u(s['order'] > 0, 1)
        if s['order']:
            b.u(0b11, 2)
        b.u(s['choose_screen'], 1)
        if not s['choose_screen']:
            b.u(s['screen'], 1)
            s['screen_mode'] = s['screen']
        if s['screen_mode']:
            b.u(s['choose_integer'], 1)
            if not s['choose_integer']:
                b.u(s['integer'], 1)
                s['integer_mode'] = s['integer']
        if s['order']:
            b.u(s['order']-1, 3)
    b.u(s['superres'], 1).u(0b11, 2).u(s['high'], 1)
    if s['profile'] == 2 and s['high']:
        b.u(0, 1)
    if s['profile'] != 1:
        b.u(s['mono'], 1)
    b.u(s['color'] is not None, 1)
    for v in s['color'] or ():
        b.u(v, 8)
    b.u(s['full'], 1)
    if not s['mono']:
        b.u(0, 2).u(0, 1)
    b.u(s['grain'], 1)
    return s, b.data(stop=True)


def header(s, kind=INTER, *, show=1, showable=1, resilient=0, refresh=1, refs=(0, 1, 2, 3, 4, 5, 6), short=0, override=0, found=0, w=None, h=None,
           scale=0, slot=0, temporal=0, removal=0, screen=0, integer=1):
    b = Bits()
    everything = kind == SWITCH or kind == KEY and show

    def size():
        if override:
            b.u((w or s['w'])-1, s['w_bits']).u((h or s['h'])-1, s['h_bits'])

    def scaled():
        if s['superres']:
            b.u(scale, 1)
            if scale:
                b.u(3, 3)
    if s['reduced']:
        kind, show, resilient, everything, override = KEY, 1, 1, True, 0
    else:
        b.u(kind == REPEAT, 1)
        if kind == REPEAT:
            b.u(slot, 3)
            if s['model'] and not s['equal']:
                b.u(5 & (1 << s['present_bits'])-1, s['present_bits'])
            return b.u(int(s['id_bits'] > 0), s['id_bits'])
        b.u(kind, 2).u(show, 1)
        if show and s['model'] and not s['equal']:
            b.u(5 & (1 << s['present_bits'])-1, s['present_bits'])
        if not show:
            b.u(showable, 1)
        if everything:
            resilient = 1
        else:
            b.u(resilient, 1)
    b.u(0, 1)
    allowed = s['screen_mode']
    if allowed == 2:
        b.u(screen, 1)
        allowed = screen
    if allowed and s['integer_mode'] == 2:
        b.u(integer, 1)
    b.u(int(s['id_bits'] > 0), s['id_bits'])
    if kind == SWITCH:
        override = 1
    elif not s['reduced']:
        b.u(override, 1)
    b.u(int(s['order'] > 0), s['order'])
    intra = kind in (KEY, INTRA)
    if not intra and not resilient:
        b.u(1, 3)
    if s['model']:
        b.u(removal, 1)
        if removal:
            for idc, _, _, has_model in s['points']:
                if has_model and (idc == 0 or idc >> temporal & 1 and idc >> 8 & 1):
                    b.u(3 & (1 << s['removal_bits'])-1, s['removal_bits'])
    if everything:
        refresh = 255
    else:
        b.u(refresh, 8)
    if (not intra or refresh != 255) and resilient and s['order']:
        for _ in range(8):
            b.u(1, s['order'])
    if intra:
        size()
        scaled()
        return b.u(0, 1)
    if s['order']:
        b.u(short, 1)
        if short:
            b.u(refs[0], 3).u(refs[3], 3)
    for r in refs:
        if not s['order'] or not short:
            b.u(r, 3)
        b.u(s['ids'], s['delta_len'] if s['ids'] else 0)
    if override and not resilient:
        for i in range(7):
            b.u(i == found, 1)
            if i == found:
                break
        if found >= 7:
            size()
    else:
        size()
    scaled()
    return b


def coded(s, kind=INTER, split=False, **kw):
    """One frame as OBU_FRAME, or as a header and tile groups."""
    layer = (kw['temporal'], 0) if kw.get('temporal') else None
    data = header(s, kind, **kw).data()
    if kind == REPEAT:
        return obu(3, data, layer=layer)
    if split:
        return obu(3, data, layer=layer)+obu(4, BODY, layer=layer)+obu(7, data, layer=layer)+obu(4, BODY, layer=layer)
    return obu(6, data+BODY, layer=layer)


def record(payload=None, head=0x81):
    return bytes([head, 4, 12, 0])+(obu(1, payload) if payload is not None else b'')


def main():
    argparse.ArgumentParser(description=__doc__).parse_args()
    oracle = Oracle('av1', ['PACKET_AV1'])
    run = oracle.run
    ff, first = 0xFF, [KEY, IRAP | IDR, 0xFF]
    s, q = sequence()
    start, plain = coded(s, KEY), [INTER, 0, ff]
    good = {
        'plain': (record(q), [start, coded(s), coded(s, refresh=0)], [first, plain, [INTER, DISPOSABLE, ff]]),
        'header-in-packet': (record(), [obu(1, q)+start, coded(s)], [first, plain]),
        'both': (record(q), [obu(2)+obu(1, q)+obu(5, b'\x01\x02')+start+obu(15, bytes(9)), coded(s)], [first, plain]),
        'split': (record(q), [coded(s, KEY, split=True), coded(s, show=0, split=True)+coded(s, split=True)], [first, plain]),
        'hidden': (record(q), [start, coded(s, show=0)*5+coded(s, refresh=0), coded(s, REPEAT)], [first, plain, [REPEAT, DISPOSABLE, ff]]),
        'forward-key': (record(q), [start, coded(s, KEY, show=0, refresh=8)+coded(s), coded(s, REPEAT, slot=3), coded(s)], [first, plain, [REPEAT, 0, ff], plain]),
        'key-overwritten': (record(q), [start, coded(s, KEY, show=0, refresh=8)+coded(s, refresh=8), coded(s, REPEAT, slot=3)], [first, plain, [REPEAT, DISPOSABLE, ff]]),
        'intra-and-switch': (record(q), [start, coded(s, INTRA, refresh=4), coded(s, SWITCH), coded(s, INTRA, refresh=0)], [first, [INTRA, 0, ff], [SWITCH, 0, ff], [INTRA, DISPOSABLE, ff]]),
        'short-references': (record(q), [start, coded(s, short=1), coded(s, resilient=1)], [first, plain, plain]),
        'explicit-size': (record(q), [coded(s, KEY, override=1), coded(s, override=1), coded(s, override=1, found=7), coded(s, override=1, resilient=1)], [first, plain, plain, plain]),
        'last-unsized': (record(q), [start, obu(6, header(s).data()+BODY, sized=False)], [first, plain]),
        'wide-leb128': (record(q), [obu(6, header(s, KEY).data()+BODY, width=8)], [first]),
        'reserved-unit': (record(q), [obu(11, b'x')+start+obu(9, b'y')], [first]),
    }
    r, rq = sequence(reduced=1)
    good['still'] = (record(rq), [coded(r), coded(r)], [first, first])
    # Another header in the stream counts; key frames without one then do not start.
    t, tq = sequence(order=5, ids=1, grain=1)
    good['stream-header'] = (record(q), [obu(1, tq)+coded(t, KEY), coded(t), coded(t, KEY), obu(1, tq)+coded(t, KEY)], [first, plain, [KEY, 0, ff], first])
    pictures = 0
    for name, (config, packets, expected) in good.items():
        a = run(name, config, packets)
        assert a['packets'] == expected and a['size'] == a['visible'] == [320, 180] and a['depth'] == 8, (name, a, expected)
        pictures += len(packets)
    rng = random.Random(0x61763031)
    pick = rng.randrange
    for i in range(400):
        w, h = pick(16, 8193), pick(16, 8193)
        points = [(pick(0, 8) | 0x100 if pick(2) else 0, pick(24), pick(2), pick(2)) for _ in range(pick(1, 4))]
        s, q = sequence(w=w, h=h, timing=pick(2), equal=pick(2), ticks=pick(200), model=pick(2), delay_bits=pick(1, 33), removal_bits=pick(1, 33), present_bits=pick(1, 33),
                        initial=pick(2), points=points, w_bits=pick((w-1).bit_length(), 17), h_bits=pick((h-1).bit_length(), 17), ids=pick(2), delta_len=pick(2, 16), id_extra=pick(1, 9),
                        order=pick(9), choose_screen=pick(2), screen=pick(2), choose_integer=pick(2), integer=pick(2), superres=pick(2), high=pick(2),
                        color=[pick(1, 256) for _ in range(3)] if pick(2) else None, full=pick(2), grain=pick(2))
        if s['id_bits'] > 16:   # a conforming identifier has at most 16 bits
            continue
        common = lambda: dict(screen=pick(2), integer=pick(2), removal=pick(2), temporal=pick(3), override=pick(2), split=bool(pick(2)))
        packets, expected = [obu(1, q)*pick(2)+coded(s, KEY, **common())], [first]
        key_slots = 255
        for _ in range(pick(6)):
            data, touched = b'', 0
            for n in range(pick(3), -1, -1):
                kind = rng.choice([INTER, INTER, INTRA, SWITCH, REPEAT] if n == 0 else [INTER, INTRA, KEY, SWITCH])
                refresh, slot = rng.choice([0, pick(255)]), pick(8)
                data += coded(s, kind, show=int(n == 0), showable=pick(2), resilient=pick(2), refresh=refresh, refs=[pick(8) for _ in range(7)], short=pick(2), found=pick(8), slot=slot, **common())
                if kind == REPEAT:
                    refresh = 255 if key_slots >> slot & 1 else 0
                    key_slots = 255 if refresh else key_slots
                else:
                    refresh = 255 if kind == SWITCH else refresh
                    key_slots = key_slots | refresh if kind == KEY else key_slots & ~refresh
                touched |= refresh
            packets.append(data)
            expected.append([kind, 0 if touched else DISPOSABLE, ff])
        a = run(f'random-{i:03}', record(q), packets)
        assert a['packets'] == expected and a['size'] == [w, h] and a['depth'] == 8+2*s['high'], (i, a, expected, s)
        assert a['extra'] == [s['full'], *(s['color'] or [2, 2, 2])], (i, a, s)
        pictures += len(packets)

    s, q = sequence()
    good_config = record(q)
    configs = [('version', record(q, head=0x82), 2), ('marker', record(q, head=1), 2), ('short', record()[:3], 1), ('cut', good_config[:-3], 1), ('forbidden', record()+obu(1, q, forbidden=1), 1),
               ('leb128', record()+b'\x0a'+b'\xff'*9, 1), ('empty-header', record(b''), 1)]
    configs += [(name, record(sequence(**kw)[1]), 2) for name, kw in [('profile-1', dict(profile=1)), ('profile-2', dict(profile=2, high=1)), ('mono', dict(mono=1)), ('tiny', dict(w=8)), ('wide', dict(w=8200)),
                ('identity', dict(color=(1, 13, 0))), ('two-layers', dict(points=((0x301, 4, 0, 0),)))]]
    for name, config, error in configs:
        assert run('config-'+name, config, []) == dict(error=error), (name, error, run('config-'+name, config, []))
    s2, _ = sequence(superres=1)
    changed = lambda **kw: obu(1, sequence(**kw)[1])+coded(sequence(**kw)[0], KEY)
    bad = [('empty', b'', 1), ('no-frame', obu(1, q), 1), ('hidden-alone', coded(s, show=0), 2), ('two-shown', coded(s)+coded(s), 2), ('after-shown', coded(s)+coded(s, show=0), 2),
           ('two-units', coded(s, show=0)+obu(2)+coded(s), 2), ('tile-list', obu(8, b'x')+coded(s), 2), ('stray-tiles', obu(4, BODY)+coded(s), 1), ('tiles-after-repeat', coded(s, REPEAT)+obu(4, BODY), 1),
           ('spatial-layer', obu(6, header(s).data()+BODY, layer=(0, 1)), 2), ('resized', coded(s, KEY, override=1, w=318), 2), ('resized-inter', coded(s, override=1, found=7, h=178), 2),
           ('intra-all', coded(s, INTRA, refresh=255), 1), ('header-cut', obu(6, header(s).data()[:3]), 1), ('forbidden', obu(6, header(s).data()+BODY, forbidden=1), 1), ('oversize', coded(s)[:-1], 1),
           ('new-size', changed(w=640), 2), ('new-depth', changed(high=1), 2), ('new-without-key', obu(1, sequence(order=5)[1])+coded(sequence(order=5)[0]), 1)]
    for name, packet, error in bad:
        assert run('bad-'+name, good_config, [start, packet, start])['packets'] == [first, error], (name, error, run('bad-'+name, good_config, [start, packet, start]))
    opening = [('inter-first', record(q), coded(s), 1), ('intra-first', record(q), coded(s, INTRA), 1), ('repeat-first', record(q), coded(s, REPEAT), 1), ('hidden-key-first', record(q), coded(s, KEY, show=0)+coded(s), 1),
               ('no-sequence', record(), start, 1), ('superres', record(sequence(superres=1)[1]), coded(s2, KEY, scale=1), 2)]
    for name, config, packet, error in opening:
        assert run('first-'+name, config, [packet])['packets'] == [error], (name, error, run('first-'+name, config, [packet]))
    assert run('superres-off', record(sequence(superres=1)[1]), [coded(s2, KEY), coded(s2)])['packets'] == [first, plain]
    assert run('superres-later', record(sequence(superres=1)[1]), [coded(s2, KEY), coded(s2, scale=1)])['packets'] == [first, 2]
    rich, rq = sequence(timing=1, model=1, points=((0x103, 9, 1, 1), (0x101, 4, 0, 1)), ids=1, superres=1, color=(9, 16, 9))
    guard = run('guard', record(rq), [obu(1, rq)+coded(rich, KEY, removal=1), coded(rich, show=0, override=1, found=7)+coded(rich, removal=1, temporal=1, split=True), coded(rich, REPEAT), coded(rich, SWITCH)], '--guard')
    print(f'{pictures+4} pictures, {len(configs)+len(bad)+len(opening)+1} refusals, {guard["tried"]} damaged packets on protected memory')
    sha = lambda x: hashlib.sha256(Path(x).read_bytes()).hexdigest()
    report = dict(result='passed', platform=platform.platform(), cpu_only=True, pictures=pictures+4, refusals=[x[0] for x in configs+bad+opening], guard=guard,
                  sources={n: sha(ROOT/n) for n in ('src/av1.s', 'src/av1.inc', 'src/packet_check.inc', 'src/packet_bits.inc', 'tests/packet-check-oracle.c', 'tests/packet_check.py', 'tests/verify-av1.py')}, object_sha256=sha(oracle.object))
    (oracle.out/'av1-verification.json').write_text(json.dumps(report, indent=2)+'\n')
    print('Passed')


if __name__ == '__main__':
    main()
