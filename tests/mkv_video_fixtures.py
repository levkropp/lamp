"""Original test-only Matroska video layouts and timestamp expectations.

Written from RFC 9559/8794, independently of the reader and of FFmpeg. Payloads
are opaque bytes and never reach a decoder.
"""
import random
import struct

CONFIG = bytes.fromhex('0142001effe10002674201000268ce')
I64_MAX = 2**63-1


def size_bytes(n, width=None):
    width = width or next(w for w in range(1, 9) if n < (1 << 7*w)-1)
    return ((1 << 7*width) | n).to_bytes(width, 'big')


def element(ident, payload=b'', unknown=False, width=None):
    head = ident.to_bytes((ident.bit_length()+7)//8, 'big')
    return head+(b'\x01'+b'\xff'*7 if unknown else size_bytes(len(payload), width))+payload


def uint(ident, value, width=0):
    return element(ident, value.to_bytes(max(1, width, (value.bit_length()+7)//8), 'big'))


def picture(ticks, size=5, key=False, group=False, span=None, hidden=False, lacing=0):
    return dict(ticks=ticks, size=size, key=key, group=group, span=span, hidden=hidden, lacing=lacing)


def entry(number=1, kind=1, codec=b'V_MPEG4/ISO/AVC', private=CONFIG, extra=b''):
    return element(0xAE, uint(0xD7, number)+uint(0x83, kind)+element(0x86, codec)
                   + (element(0x63A2, private) if private is not None else b'')+extra)


def header(doctype=b'matroska'):
    return element(0x1A45DFA3, uint(0x4286, 1)+element(0x4282, doctype)+uint(0x4287, 4))


def expected(pictures, offsets, scale, delay, period):
    pts = [p['ticks']*scale-delay for p in pictures]
    average = (max(pts)-min(pts))//(len(pts)-1) if len(pts) > 1 else 41666667
    spans = [p['span']*scale if p['span'] is not None else period or average for p in pictures]
    display = list(spans)
    order = sorted(range(len(pts)), key=lambda i: (pts[i], i))
    for a, b in zip(order, order[1:]):
        display[a] = pts[b]-pts[a]
    result = []
    for i, p in enumerate(pictures):
        length = 0 if p['hidden'] else display[i]
        start = max(pts[i], 0)
        shown = max(0, min(pts[i]+length, I64_MAX)-start) if p['size'] else 0
        flags = (1 if p['key'] else 0) if p['size'] else 8
        flags |= (4 if spans[i] == 0 else 0) | (0 if shown else 2)
        result.append(dict(index=i, offset=offsets[i], size=p['size'], dts_ns=min(pts[i:]), pts_ns=pts[i],
                           decode_duration_ns=max(1, spans[i]), flags=flags, show_pts_ns=start,
                           show_duration_ns=shown, display_duration_ns=length))
    return result


def movie(pictures, *, scale=1000000, number=1, per_cluster=4, unknown=(), late_clock=False, late_info=False,
          delay=0, period=0, doctype=b'matroska', padding=False, foreign=False, entries=None, cues=False,
          info=None, tracks=None, wide=None, tail=b'', extra_entry=b'', patch=None):
    """Return (file, expected packets). patch(part, bytes) may damage one part."""
    patch = patch or (lambda part, data: data)
    information = element(0x1549A966, uint(0x2AD7B1, scale)) if info is None else info
    if entries is None:
        fields = extra_entry+(uint(0x56AA, delay) if delay else b'')+(uint(0x23E383, period) if period else b'')
        entries = entry(number, extra=fields)
        if foreign:
            entries = entry(9, 2, b'A_OPUS', None)+entries
    track_list = element(0x1654AE6B, entries) if tracks is None else tracks
    vint = size_bytes(number, wide)
    parts, marks = [], []
    void = element(0xEC, b'\0'*11) if padding else b''
    for at in range(0, len(pictures), per_cluster):
        group = pictures[at:at+per_cluster]
        base = max(0, min(p['ticks'] for p in group))
        clock = patch('clock', uint(0xE7, base))
        body, places = b'', []
        for p in group:
            payload = bytes((len(places)*7+j) % 251 for j in range(p['size']))
            flags = (0x80 if p['key'] and not p['group'] else 0) | (8 if p['hidden'] else 0) | p['lacing'] << 1
            block = vint+struct.pack('>hB', p['ticks']-base, flags)+payload
            if p['group']:
                span = uint(0x9B, p['span']) if p['span'] is not None else b''
                reference = b'' if p['key'] else element(0xFB, b'\xff')
                inner = element(0xA1, block)
                data = element(0xA0, patch('group', span+inner+reference))
                lead = data.find(inner)+len(inner)-p['size']   # absent in some refusals
            else:
                assert p['span'] is None
                data = element(0xA3, patch('block', block))
                lead = len(data)-p['size']
            if foreign:
                body += element(0xA3, b'\x89'+struct.pack('>hB', 0, 0x80)+b'other')
            places.append(len(body)+lead)
            body += data+void
        prefix = b'' if late_clock else clock
        cluster = element(0x1F43B675, prefix+body+(clock if late_clock else b''), unknown='cluster' in unknown)
        marks.append([len(cluster)-len(body)-(len(clock) if late_clock else 0)+x for x in places])
        parts.append(cluster)
        if cues:
            parts.append(element(0x1C53BB6B, b'\xbb\x80'))
            marks.append([])
    head = [information, void, track_list] if not late_info else [void, track_list]
    segment = b''.join(head)
    offsets = []
    for part, places in zip(parts, marks):
        offsets += [len(segment)+x for x in places]
        segment += part
    if late_info:
        segment += information
    opening = header(doctype)
    whole = element(0x18538067, segment, unknown='segment' in unknown)
    start = len(opening)+len(whole)-len(segment)
    data = patch('file', opening+whole+tail)
    return data, expected(pictures, [start+x for x in offsets], scale, delay, period)


def b_pictures(n, step=40, first=0):
    """Decode order I P B B ... with presentation ticks."""
    order, i = [0], 1
    while i < n:
        last = min(i+2, n-1)
        order += [last, *range(i, last)]
        i = last+1
    return [picture(first+k*step, size=3+k % 6, key=k == 0) for k in order]


def cases():
    plain = [picture(k*40, key=k % 5 == 0) for k in range(11)]
    yield 'simple', movie(plain)
    yield 'b-pictures', movie(b_pictures(14))
    yield 'groups', movie([picture(k*40, key=k == 0, group=True, span=40 if k == 9 else None) for k in range(10)])
    yield 'group-spans', movie([picture(k*50, key=k == 0, group=True, span=33+k) for k in range(7)], per_cluster=7)
    yield 'mixed-groups', movie([picture(k*17, key=k % 3 == 0, group=k % 2 == 1) for k in range(9)])
    yield 'one', movie([picture(1000, key=True)])
    yield 'one-span', movie([picture(5, key=True, group=True, span=21)])
    yield 'none', movie([])
    yield 'negative', movie([picture(k*20-50, key=k == 0) for k in range(9)], per_cluster=9)
    yield 'negative-b', movie(b_pictures(10, 30, -70), per_cluster=10)
    yield 'equal-times', movie([picture(t, key=True) for t in (0, 0, 10, 10, 10, 20)])
    yield 'zero-span', movie([picture(k, key=True, group=True, span=0) for k in range(4)])
    yield 'hidden', movie([picture(k*10, key=k == 0, hidden=k in (2, 7)) for k in range(8)])
    yield 'empty-picture', movie([picture(k*10, size=0 if k == 3 else 4, key=k == 0) for k in range(6)])
    yield 'period', movie(plain, period=41708333)
    yield 'delay', movie(plain, delay=90000000)
    yield 'scale-1', movie([picture(k*33, key=k == 0) for k in range(9)], scale=1)
    yield 'scale-odd', movie([picture(k*7, key=k == 0) for k in range(9)], scale=333667)
    yield 'late-clock', movie(b_pictures(9), late_clock=True)
    yield 'late-info', movie(b_pictures(9), late_info=True, scale=500000)
    yield 'unknown-clusters', movie(plain, unknown=('cluster',))
    yield 'unknown-cues', movie(plain, unknown=('cluster',), cues=True)
    yield 'unknown-both', movie(b_pictures(12), unknown=('cluster', 'segment'))
    yield 'unknown-late-clock', movie(plain, unknown=('cluster', 'segment'), late_clock=True)
    yield 'webm', movie(plain, doctype=b'webm\0\0')
    yield 'padding', movie(plain, padding=True, cues=True)
    yield 'foreign', movie(b_pictures(8), foreign=True, padding=True)
    yield 'wide-number', movie(plain, number=300)
    yield 'wide-vint', movie(plain, number=5, wide=8)
    yield 'trailing', movie(plain, tail=b'after the segment')
    rng = random.Random(0x6d6b76)
    for index in range(120):
        count = rng.randrange(1, 40)
        base = rng.choice([0, 0, 500, 10**6, 10**9])
        scale = rng.choice([1, 1000, 100000, 1000000, 1000000, 41666, 333667, 10**9 if base < 10**9 else 10**6])
        pictures = [picture(base+rng.randrange(-200 if base == 0 else 0, 2000), rng.randrange(0, 30),
                            rng.random() < .3, group := rng.random() < .5, rng.randrange(90) if group and rng.random() < .5 else None,
                            rng.random() < .1) for _ in range(count)]
        yield f'random-{index:03}', movie(
            pictures, scale=scale, per_cluster=rng.randrange(1, 12), number=rng.choice([1, 2, 126, 127, 5000]),
            unknown=[x for x in ('cluster', 'segment') if rng.random() < .3], late_clock=rng.random() < .2,
            late_info=rng.random() < .2, delay=rng.choice([0, 0, 1, 123456789]), period=rng.choice([0, 0, 33366700]),
            padding=rng.random() < .3, foreign=rng.random() < .3, cues=rng.random() < .3)


def video(*projection, colour=None):
    fields = uint(0xB0, 64)+uint(0xBA, 64)+(element(0x55B0, colour) if colour is not None else b'')
    return element(0xE0, fields+(element(0x7670, b''.join(projection)) if projection else b''))


def color_cases():
    """(name, file and packets, CICP code points)."""
    pictures = [picture(k*10, key=True) for k in range(3)]
    for name, colour, wanted in [('all', uint(0x55B1, 9)+uint(0x55BA, 16)+uint(0x55BB, 9), [9, 16, 9]), ('matrix', uint(0x55B1, 1)+uint(0x55B9, 2), [0, 0, 1]),
                                 ('empty', b'', [0, 0, 0]), ('huge', uint(0x55B1, 256)+uint(0x55BA, 255), [0, 255, 0])]:
        yield name, movie(pictures, extra_entry=video(colour=colour)), wanted
    yield 'none', movie(pictures), [0, 0, 0]
    first = entry(1, codec=b'V_THEORA', extra=video(colour=uint(0x55B1, 9)))
    yield 'other-track', movie(pictures, number=2, entries=first+entry(2)), [0, 0, 0]


def rotation_cases():
    """(name, file and packets, clockwise degrees). ProjectionPoseRoll is a
    counterclockwise angle in degrees."""
    pictures = [picture(k*10, key=True) for k in range(3)]
    single, double = (lambda v: element(0x7675, struct.pack('>f', v))), (lambda v: element(0x7675, struct.pack('>d', v)))
    flat, yaw, pitch = uint(0x7671, 0), 0x7673, 0x7674
    zero = element(yaw, struct.pack('>f', 0))+element(pitch, struct.pack('>f', -0.0))
    for name, fields, degrees in [
            ('none', [], 0), ('upright', [flat, single(0)], 0), ('left', [flat, single(90)], 270),
            ('right', [flat, single(-90)], 90), ('over', [flat, single(180)], 180), ('under', [flat, single(-180)], 180),
            ('double-left', [double(90)], 270), ('double-right', [double(-90), flat], 90), ('plain', [zero, single(-90)], 90),
            ('angle', [flat, single(45)], 0), ('near', [flat, double(90.5)], 0), ('empty', [flat, element(0x7675)], 0),
            ('sphere', [uint(0x7671, 1), single(90)], 0), ('yaw', [flat, element(yaw, struct.pack('>f', 10)), single(90)], 0),
            ('pitch', [single(90), element(pitch, struct.pack('>f', -5))], 0)]:
        yield name, movie(pictures, extra_entry=video(*fields)), degrees
    first = entry(1, codec=b'V_VP9', extra=video(single(90)))
    yield 'other-track', movie(pictures, number=2, entries=first+entry(2)), 0


def hevc_cases():
    """(name, file and packets, choice, codecs, None or (track, codec number))."""
    pictures = [picture(k*10, key=True) for k in range(3)]
    hevc = dict(codec=b'V_MPEGH/ISO/HEVC', private=bytes([1])+bytes(22))
    one = movie(pictures, entries=entry(1, **hevc))
    yield 'hevc', one, 0, 2, (1, 2)
    yield 'hevc-chosen', one, 1, 2, (1, 2)
    yield 'hevc-not-accepted', one, 0, 0, None
    yield 'hevc-near', movie(pictures, entries=entry(1, codec=b'V_MPEGH/ISO/HEVX')), 0, 2, None
    yield 'avc', movie(pictures), 0, 2, (1, 1)
    vp9 = movie(pictures, entries=entry(1, codec=b'V_VP9', private=None))
    yield 'vp9', vp9, 0, 4, (1, 3)
    yield 'vp9-private', movie(pictures, entries=entry(1, codec=b'V_VP9', private=b'\x01\x01\x02')), 0, 14, (1, 3)
    yield 'vp9-not-accepted', vp9, 0, 10, None
    yield 'vp8', movie(pictures, entries=entry(1, codec=b'V_VP8', private=None)), 0, 14, None
    yield 'av1', movie(pictures, entries=entry(1, codec=b'V_AV1\0', private=b'\x81\0\0\0')), 0, 8, (1, 4)
    yield 'av1-short', movie(pictures, entries=entry(1, codec=b'V_AV1', private=b'\x81\0\0')), 0, 14, None
    yield 'av1-no-private', movie(pictures, entries=entry(1, codec=b'V_AV1', private=None)), 0, 14, None
    yield 'av1-legacy', movie(pictures, number=2, entries=entry(1, codec=b'V_AV1', private=b'\x81\0\0\0')+entry(2)), 0, 0, (2, 1)
    both = entry(1, **hevc)+entry(2)
    yield 'hevc-first', movie(pictures, entries=both), 0, 2, (1, 2)
    yield 'hevc-skipped', movie(pictures, number=2, entries=both), 0, 0, (2, 1)
    yield 'avc-second', movie(pictures, number=2, entries=both), 2, 2, (2, 1)


def track_cases():
    """(name, file with tracks numbered 1..n, choice, selected number or None)."""
    pictures = [picture(k*10, key=True) for k in range(3)]

    def build(*entries, number):
        return movie(pictures, number=number, entries=b''.join(entries))
    off, plain = uint(0xB9, 0), uint(0x88, 0)
    hevc = dict(codec=b'V_MPEGH/ISO/HEVC')
    yield 'first', build(entry(1), entry(2), number=1), 0
    yield 'second-chosen', build(entry(1), entry(2), number=2), 2
    yield 'default-preferred', build(entry(1, extra=plain), entry(2), number=2), 0
    yield 'none-default', build(entry(1, extra=plain), entry(2, extra=plain), number=1), 0
    yield 'disabled-skipped', build(entry(1, extra=off), entry(2, extra=plain), number=2), 0
    yield 'disabled-chosen', build(entry(1, extra=off), entry(2), number=1), 1
    yield 'unsupported-skipped', build(entry(1, **hevc), entry(2, extra=plain), number=2), 0
    yield 'audio-not-counted', build(entry(1, 2, b'A_AAC'), entry(2), entry(3), number=3), 2
    yield 'padded-codec', build(entry(1, codec=b'V_MPEG4/ISO/AVC\0\0'), number=1), 0


def rejects():
    """(name, file, expected error)."""
    plain = [picture(k*40, key=k == 0) for k in range(6)]
    grouped = [picture(k*40, key=k == 0, group=True, span=40) for k in range(4)]
    good = movie(plain)[0]

    def one(**kw):
        return movie(plain, **kw)[0]
    for mode in (1, 2, 3):
        yield f'laced-{mode}', movie([picture(0, 9, True, lacing=mode)])[0], 2
    yield 'encodings', one(extra_entry=element(0x6D80, element(0x6240, b''))), 2
    yield 'hevc', one(entries=entry(codec=b'V_MPEGH/ISO/HEVC')), 2
    yield 'avc-vfw', one(entries=entry(codec=b'V_MS/VFW/FOURCC')), 2
    yield 'near-codec', one(entries=entry(codec=b'V_MPEG4/ISO/AVX')), 2
    yield 'track-scale', one(extra_entry=element(0x23314F, struct.pack('>f', 1.5))), 2
    yield 'track-scale-bytes', one(extra_entry=element(0x23314F, b'\x3f')), 1
    yield 'no-private', one(entries=entry(private=None)), 2
    yield 'short-private', one(entries=entry(private=CONFIG[:6])), 2
    yield 'long-private', one(entries=entry(private=CONFIG+bytes(8200))), 2
    yield 'number-zero', one(entries=entry(0)), 2
    yield 'audio-only', one(entries=entry(1, 2, b'A_OPUS')), 2
    yield 'disabled-only', one(extra_entry=uint(0xB9, 0)), 2
    yield 'long-number', one(entries=element(0xAE, element(0xD7, bytes(9))+uint(0x83, 1))), 1
    yield 'empty-tracks', one(tracks=element(0x1654AE6B)), 2
    yield 'no-tracks', one(tracks=b''), 1
    yield 'two-tracks', one(tracks=element(0x1654AE6B, entry())*2), 1
    yield 'unknown-tracks', one(tracks=element(0x1654AE6B, entry(), unknown=True)), 1
    yield 'two-infos', one(info=element(0x1549A966, uint(0x2AD7B1, 1000000))*2), 1
    yield 'two-scales', one(info=element(0x1549A966, uint(0x2AD7B1, 1000000)*2)), 1
    yield 'zero-scale', one(info=element(0x1549A966, uint(0x2AD7B1, 0))), 1
    yield 'huge-scale', one(info=element(0x1549A966, uint(0x2AD7B1, 2**63))), 3
    yield 'scale-overflow', one(info=element(0x1549A966, uint(0x2AD7B1, 2**62))), 3
    yield 'clock-overflow', one(patch=lambda part, data: uint(0xE7, 2**63-1) if part == 'clock' else data), 3
    yield 'huge-clock', one(patch=lambda part, data: uint(0xE7, 2**63) if part == 'clock' else data), 3
    yield 'no-clock', one(patch=lambda part, data: b'' if part == 'clock' else data), 1
    yield 'two-clocks', one(patch=lambda part, data: data*2 if part == 'clock' else data), 1
    yield 'long-clock', one(patch=lambda part, data: element(0xE7, bytes(9)) if part == 'clock' else data), 1
    yield 'short-block', one(patch=lambda part, data: data[:3] if part == 'block' else data), 1
    yield 'empty-block', one(patch=lambda part, data: b'' if part == 'block' else data), 1
    yield 'zero-vint', one(patch=lambda part, data: b'\0'+data if part == 'block' else data), 1
    yield 'no-block', movie(grouped, patch=lambda part, data: uint(0x9B, 1) if part == 'group' else data)[0], 1
    yield 'two-blocks', movie(grouped, patch=lambda part, data: data[3:]*2 if part == 'group' else data)[0], 1
    yield 'two-spans', movie(grouped, patch=lambda part, data: data[:3]+data if part == 'group' else data)[0], 1
    yield 'span-overflow', movie([picture(0, group=True, span=2**62)], scale=1000)[0], 3
    yield 'unknown-block', one(patch=lambda part, data: data.replace(b'\xa3', b'\xa3\xff', 1) if part == 'file' else data), 1
    yield 'doctype', one(doctype=b'other'), 2
    yield 'no-doctype', element(0x1A45DFA3, uint(0x4286, 1))+good[len(header()):], 2
    yield 'not-ebml', b'\x1a\x45\xdf\xa4'+good[4:], 1
    yield 'not-segment', header()+element(0xEC, bytes(9))+good[len(header()):], 1
    yield 'truncated', good[:-3], 1
    yield 'cluster-first', header()+element(0x18538067, element(0x1F43B675, uint(0xE7, 0))+element(0x1654AE6B, entry())), 1
    yield 'header-only', header(), 1
