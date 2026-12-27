#!/usr/bin/env python3
"""HEVC configuration and access-unit checks against an independent writer.

Bitstreams are written here from ITU-T H.265 7.3 and ISO/IEC 14496-15 8.3.3.
Slice data is opaque and never reaches a decoder.
"""
import argparse
import hashlib
import json
from pathlib import Path
import platform
import random
import struct
import subprocess
from lamp_test import MACOS, ROOT, WINDOWS, compile_c, mac_library, native_object, out_dir

IRAP, IDR, BLA, RASL, DISPOSABLE = 1, 2, 4, 8, 16


class Bits:
    def __init__(self):
        self.text = ''

    def u(self, value, width):
        assert 0 <= value < 1 << width
        self.text += format(value, f'0{width}b') if width else ''
        return self

    def ue(self, value):
        return self.u(value+1, 2*(value+1).bit_length()-1)

    def rbsp(self):
        text = self.text+'1'
        text += '0'*(-len(text) % 8)
        return bytes(int(text[i:i+8], 2) for i in range(0, len(text), 8))


def nal(kind, payload, layer=0, temporal=0):
    out, zeros = bytearray(), 0
    for byte in payload:   # emulation prevention
        if zeros == 2 and byte <= 3:
            out.append(3)
            zeros = 0
        out.append(byte)
        zeros = zeros+1 if byte == 0 else 0
    return struct.pack('>H', kind << 9 | layer << 3 | temporal+1)+bytes(out)


def sps(width=320, height=184, crop=None, depth=8, chroma_depth=None, chroma=1, profile=1, space=0, compatible=None,
        sublayers=1, present=(), ident=0, tail=True):
    b = Bits().u(0, 4).u(sublayers-1, 3).u(1, 1)
    compatible = 1 << (31-profile) if compatible is None else compatible
    b.u(space, 2).u(0, 1).u(profile, 5).u(compatible, 32).u(0b1001, 4).u(0, 43).u(0, 1).u(93, 8)
    if sublayers > 1:
        flags = [(i in present, i in present or i % 2 == 0) for i in range(sublayers-1)]
        for profile_flag, level_flag in flags:
            b.u(profile_flag, 1).u(level_flag, 1)
        b.u(0, 2*(8-(sublayers-1)))
        for profile_flag, level_flag in flags:
            if profile_flag:
                b.u(0x21, 8).u(0x60000000, 32).u(0, 48)
            if level_flag:
                b.u(60, 8)
    b.ue(ident).ue(chroma)
    if chroma == 3:
        b.u(0, 1)
    b.ue(width).ue(height).u(crop is not None, 1)
    for value in crop or ():
        b.ue(value)
    b.ue(depth-8).ue((chroma_depth or depth)-8)
    if tail:
        b.ue(4).u(0, 1).ue(4).ue(2).ue(0).ue(0).ue(3).ue(0).ue(3).ue(0).ue(0)
    return nal(33, b.rbsp())


VPS, PPS = nal(32, bytes.fromhex('0c01ffff016000000300900000030000030078959809')), nal(34, bytes.fromhex('c172b46240'))


def configuration(arrays=None, *, length=4, version=1, count=None, **kw):
    arrays = [(32, [VPS]), (33, [sps(**kw)]), (34, [PPS])] if arrays is None else arrays
    data = bytes([version, 1])+struct.pack('>I', 0x60000000)+bytes([0x90, 0, 0, 0, 0, 0, 93, 0xF0, 0, 0xFC, 0xFD, 0xF8, 0xF8, 0, 0, 0x0C | length-1])
    data += bytes([len(arrays) if count is None else count])
    sets = []
    for kind, units in arrays:
        data += bytes([0x80 | kind])+struct.pack('>H', len(units))
        for unit in units:
            data += struct.pack('>H', len(unit))
            if kind in (32, 33, 34):
                sets.append([len(data), len(unit)])
            data += unit
    return data, sets


def unit(data, length=4):
    return len(data).to_bytes(length, 'big')+data


def picture(kind, *extra, temporal=0, segments=1, length=4, before=()):
    """One access unit: units before it, its slice segments and units after it."""
    body = b''.join(unit(x, length) for x in before)
    for i in range(segments):
        body += unit(nal(kind, bytes([0x80 if i == 0 else 0x20])+bytes(range(1, 9)), temporal=temporal), length)
    return body+b''.join(unit(x, length) for x in extra)


def main():
    argparse.ArgumentParser(description=__doc__).parse_args()
    out = out_dir()
    if MACOS:
        mac_library(out)
    work = out/'hevc'
    work.mkdir(parents=True, exist_ok=True)
    oracle = work/('hevc-oracle'+('.exe' if WINDOWS else ''))
    checker = native_object(out, 'hevc')
    compile_c(oracle, [ROOT/'tests/hevc-oracle.c'], objects=[checker])

    def run(name, config, packets=(), mode='--check'):
        path = work/(name+'.bin')
        path.write_bytes(struct.pack('<I', len(config))+config+b''.join(struct.pack('<I', len(p))+p for p in packets))
        r = subprocess.run([str(oracle), str(path), mode], capture_output=True, timeout=120,
                           **({'creationflags': subprocess.CREATE_NO_WINDOW} if WINDOWS else {}))
        assert r.returncode == 0, (name, r.returncode, r.stderr[-300:])
        return json.loads(r.stdout)

    # Parameter sets.
    rng = random.Random(0x68766331)
    configs = [('plain', {}), ('ten', dict(depth=10, profile=2)), ('still', dict(profile=3)),
               ('range', dict(profile=4)), ('compatible', dict(profile=5, compatible=0x20000000)), ('crop', dict(crop=(0, 0, 0, 2))),
               ('crop-origin', dict(crop=(3, 5, 1, 2))), ('smallest', dict(width=16, height=16)),
               ('largest', dict(width=8192, height=8192)), ('sublayers-7', dict(sublayers=7, present=(0, 2, 5))),
               ('sublayers-2', dict(sublayers=2)), ('last-id', dict(ident=15))]
    for i in range(200):
        w, h = 8*rng.randrange(2, 1025), 8*rng.randrange(2, 1025)
        crop = tuple(rng.randrange(0, (w if k < 2 else h)//4) for k in range(4)) if rng.random() < .7 else None
        if crop and (2*(crop[0]+crop[1]) >= w or 2*(crop[2]+crop[3]) >= h):
            crop = None
        layers = rng.randrange(1, 8)
        depth = rng.choice([8, 10])
        configs.append((f'random-{i:03}', dict(width=w, height=h, crop=crop, depth=depth, profile=2 if depth == 10 else 1, sublayers=layers,
                                               present=[k for k in range(layers-1) if rng.random() < .4], ident=rng.randrange(16))))
    for i, (name, kw) in enumerate(configs):
        length = (1, 2, 4)[i % 3]
        data, sets = configuration(length=length, **kw)
        a = run(name, data)
        w, h = kw.get('width', 320), kw.get('height', 184)
        left, right, top, bottom = kw.get('crop') or (0, 0, 0, 0)
        expected = dict(length=length, coded=[w, h], visible=[w-2*(left+right), h-2*(top+bottom)], origin=[2*left, 2*top],
                        depth=kw.get('depth', 8), layers=kw.get('sublayers', 1), sets=sets, packets=[])
        a.pop('checks')
        assert a == expected, (name, a, expected)

    # Arrays: other kinds are ignored, other layers are kept but not read.
    other = nal(33, b'\xff\xff', layer=1)
    arrays = [('sei', [(39, [nal(39, b'\x05\x01\x02')]), (32, [VPS]), (33, [sps()]), (34, [PPS])]),
              ('many-pps', [(32, [VPS]), (33, [sps()]), (34, [PPS]*30)]),
              ('split-pps', [(34, [PPS]), (33, [sps()]), (32, [VPS]), (34, [PPS])]),
              ('alpha', [(32, [VPS]), (33, [sps(), other]), (34, [PPS, nal(34, b'\xc0', layer=1)])])]
    for name, value in arrays:
        data, sets = configuration(value)
        assert run(name, data)['sets'] == sets, name
    good = configuration()[0]
    refused = [('chroma-422', configuration(chroma=2)[0], 2), ('chroma-444', configuration(chroma=3)[0], 2), ('mono', configuration(chroma=0)[0], 2),
               ('twelve', configuration(depth=12)[0], 2), ('nine', configuration(depth=9)[0], 2), ('mixed-depth', configuration(depth=8, chroma_depth=10)[0], 2),
               ('depth-17', configuration(depth=17)[0], 1), ('profile', configuration(profile=5)[0], 2), ('space', configuration(space=1)[0], 2),
               ('chroma-4', configuration(chroma=4)[0], 1), ('width-unaligned', configuration(width=324)[0], 1), ('too-wide', configuration(width=8200)[0], 3),
               ('too-small', configuration(height=8)[0], 2), ('crop-all', configuration(crop=(80, 80, 0, 0))[0], 1), ('crop-huge', configuration(crop=(0, 4097, 0, 0))[0], 1),
               ('sps-id', configuration(ident=16)[0], 1), ('version', configuration(version=2)[0], 2), ('length-3', configuration(length=3)[0], 1),
               ('two-sps', configuration([(32, [VPS]), (33, [sps(), sps()]), (34, [PPS])])[0], 2), ('two-vps', configuration([(32, [VPS, VPS]), (33, [sps()]), (34, [PPS])])[0], 2),
               ('no-sps', configuration([(32, [VPS]), (34, [PPS])])[0], 2), ('no-sets', configuration([])[0], 2), ('no-pps', configuration([(32, [VPS]), (33, [sps()])])[0], 2),
               ('only-other-layer', configuration([(32, [VPS]), (33, [other]), (34, [PPS])])[0], 2),
               ('33-sets', configuration([(32, [VPS]), (33, [sps()]), (34, [PPS]*31)])[0], 3), ('wrong-array', configuration([(32, [VPS]), (33, [PPS]), (34, [PPS])])[0], 1),
               ('sps-cut', configuration([(32, [VPS]), (33, [sps(tail=False)[:-2]]), (34, [PPS])])[0], 1), ('array-missing', configuration(count=4)[0], 1),
               ('truncated', good[:-1], 1), ('header', good[:22], 1), ('forbidden', configuration([(32, [b'\xc0'+VPS[1:]]), (33, [sps()]), (34, [PPS])])[0], 1),
               ('temporal-0', configuration([(32, [VPS[:1]+b'\0'+VPS[2:]]), (33, [sps()]), (34, [PPS])])[0], 1), ('huge', good+bytes(65536), 3)]
    for name, data, error in refused:
        assert run('refuse-'+name, data) == dict(error=error), (name, error, run('refuse-'+name, data))

    # Pictures. Even types below 16 are sub-layer non-reference pictures; only the
    # highest sub-layer makes them disposable.
    def kinds(layers, length):
        packets, expected = [], []
        for kind in [*range(10), *range(16, 22)]:
            for temporal in range(layers if kind < 16 else 1):
                packets.append(picture(kind, temporal=temporal, segments=1+kind % 3, length=length))
                flags = 0
                if kind >= 16:
                    flags = IRAP | (BLA if kind <= 18 else IDR if kind <= 20 else 0)
                else:
                    flags |= DISPOSABLE if kind % 2 == 0 and temporal == layers-1 else 0
                    flags |= RASL if kind in (8, 9) else 0
                expected.append([kind, flags])
        return packets, expected
    pictures = 0
    for layers in (1, 2, 5):
        for length in (1, 2, 4):
            packets, expected = kinds(layers, length)
            a = run(f'types-{layers}-{length}', configuration(length=length, sublayers=layers)[0], packets)
            assert a['packets'] == expected, (layers, length, a['packets'], expected)
            pictures += len(expected)
    sei, aud = nal(39, b'\x01\x02\x80'), nal(35, b'\x50')
    alpha = nal(20, b'\x80\x01', layer=1)
    around = [picture(20, sei, before=[aud, VPS, sps(), PPS, sei]), picture(1, nal(40, b'\x01\x80'), nal(36, b'')), picture(1, alpha), picture(0, before=[alpha])]
    assert run('surroundings', good, around)['packets'] == [[20, 3], [1, 0], [1, 0], [0, 16]]
    bad = [('empty', b'', 1), ('no-picture', unit(sei), 1), ('two-pictures', picture(1)+picture(1), 1), ('mixed-types', picture(1)+unit(nal(0, b'\x20\x01')), 1),
           ('starts-inside', unit(nal(1, b'\x20\x01')), 1), ('zero-length', unit(b'')+picture(1), 1), ('one-byte', unit(b'\x02')+picture(1), 1),
           ('cut', picture(1)[:-1], 1), ('length-only', picture(1)+b'\0\0', 1), ('reserved', picture(12), 2), ('reserved-irap', picture(22), 2),
           ('new-pps', picture(20, before=[nal(34, b'\xc0\x01')]), 2), ('changed-sps', picture(20, before=[sps(width=640)]), 2),
           ('forbidden', unit(b'\x82\x01\x80\x01'), 1), ('temporal-0', unit(b'\x02\x00\x80\x01'), 1), ('header-only', unit(b'\x02\x01'), 1)]
    for name, packet, error in bad:
        assert run('bad-'+name, good, [picture(20), packet, picture(1)])['packets'] == [[20, 3], error], name

    guards = []
    for name, kw, length in [('plain', {}, 4), ('crop-sublayers', dict(crop=(3, 5, 1, 2), sublayers=5, present=(0, 3), depth=10, profile=2), 2)]:
        packets = [picture(20, sei, before=[aud, VPS, sps(**kw), PPS], segments=3, length=length), picture(1, length=length), picture(8, alpha, length=length),
                   picture(9, segments=2, length=length), picture(21, length=length), picture(0, length=length)]
        guards.append(dict(name=name, **run('guard-'+name, configuration(length=length, **kw)[0], packets, '--guard')))
    print(f'{len(configs)+len(arrays)} configurations, {len(refused)} refusals; {pictures+len(around)} pictures, {len(bad)} bad packets')
    print(f'{sum(g["packets"] for g in guards)+2*20000} damaged inputs on protected memory')
    sha = lambda x: hashlib.sha256(Path(x).read_bytes()).hexdigest()
    sources = ['src/hevc.s', 'src/hevc.inc', 'tests/hevc-oracle.c', 'tests/verify-hevc.py']
    report = dict(result='passed', platform=platform.platform(), cpu_only=True, configurations=len(configs)+len(arrays), refusals=[x[0] for x in refused],
                  pictures=pictures+len(around), bad_packets=[x[0] for x in bad], guards=guards, sources={s: sha(ROOT/s) for s in sources}, object_sha256=sha(checker))
    (out/'hevc-verification.json').write_text(json.dumps(report, indent=2)+'\n')
    print('Passed')


if __name__ == '__main__':
    main()
