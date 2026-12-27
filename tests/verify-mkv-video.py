#!/usr/bin/env python3
"""Matroska/WebM video index against independent layouts and FFprobe packets."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import platform
import subprocess
from lamp_test import MACOS, ROOT, WINDOWS, compile_c, mac_library, native_object, out_dir
from mkv_video_fixtures import cases, color_cases, hevc_cases, movie, picture, rejects, rotation_cases, track_cases



def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--large', action='store_true', help='also index the 1,048,576-picture limit')
    p.add_argument('--encoded-dir', type=Path, help='also compare FFmpeg remuxes of these MP4 files')
    args = p.parse_args()
    out = out_dir()
    if MACOS:
        mac_library(out)
    work = out/'mkv-video'
    work.mkdir(parents=True, exist_ok=True)
    suffix = '.exe' if WINDOWS else ''
    libraries = list((out/'obj').glob('*.lib')) if WINDOWS else []
    objects = [native_object(out, n) for n in ('video_mkv', 'video_mp4')]
    # The same oracle as MP4: only the opening function differs.
    oracle, memory = work/('mkv-video-oracle'+suffix), work/('mkv-video-memory'+suffix)
    source, rename = [ROOT/'tests/mp4-video-oracle.c'], ['video_mp4_open=video_mkv_open']
    compile_c(oracle, source, objects=[*objects, native_object(out, 'platform')], defines=rename, libraries=libraries)
    compile_c(memory, source, objects=objects, defines=[*rename, 'LAMP_MEMORY_ORACLE'])

    def invoke(binary, path, *rest, timeout=120):
        r = subprocess.run([str(binary), str(path), *map(str, rest)], capture_output=True, timeout=timeout,
                           **({'creationflags': subprocess.CREATE_NO_WINDOW} if WINDOWS else {}))
        assert r.returncode in (0, 1), (path.name, r.returncode, r.stderr[-300:])
        return r.returncode, [json.loads(x) for x in r.stdout.decode().splitlines()]

    def save(name, data):
        path = work/(name+'.mkv')
        path.write_bytes(data)
        return path

    def model(case):
        name, (data, packets) = case
        code, actual = invoke(oracle, save(name, data), work/(name+'.hpa'))
        assert code == 0 and actual[1:-1] == packets, (name, code, [(a, b) for a, b in zip(actual[1:-1], packets) if a != b][:2] or actual[:1])
        assert actual[0]['count'] == len(packets) and actual[-1]['result'] == 'passed', name
        return dict(name=name, packets=len(packets), checks=actual[-1]['checks'])

    def reject(case):
        name, data, error = case
        code, actual = invoke(oracle, save('reject-'+name, data), work/('reject-'+name+'.hpa'))
        assert (code, actual) == (1, [dict(result='rejected', error=error)]), (name, code, actual[:1], error)
        return dict(name=name, error=error)

    def track(case):
        name, (data, packets), choice = case
        code, actual = invoke(oracle, save('track-'+name, data), work/('track-'+name+'.hpa'), choice)
        assert code == 0 and actual[1:-1] == packets, (name, actual[:1])
        return name
    with ThreadPoolExecutor(4) as pool:
        models, refused, tracks = (list(pool.map(f, x)) for f, x in ((model, cases()), (reject, rejects()), (track, track_cases())))
    turns, codecs = [], []
    for name, (data, packets), degrees in rotation_cases():
        code, actual = invoke(oracle, save('turn-'+name, data), work/'turn.hpa')
        assert code == 0 and actual[1:-1] == packets and actual[0]['rotation'] == degrees, (name, degrees, actual[:1])
        turns.append(dict(name=name, degrees=degrees))
    for name, (data, packets), choice, accept, wanted in hevc_cases():
        code, actual = invoke(oracle, save('codec-'+name, data), work/'codec.hpa', choice, accept)
        if wanted is None:
            assert (code, actual) == (1, [dict(result='rejected', error=2)]), (name, actual)
        else:
            assert code == 0 and actual[1:-1] == packets and (actual[0]['track_id'], actual[0]['codec']) == wanted, (name, actual[:1])
        codecs.append(dict(name=name, accepted=wanted is not None))
    for name, (data, packets), wanted in color_cases():
        code, actual = invoke(oracle, save('color-'+name, data), work/'color.hpa')
        assert code == 0 and actual[1:-1] == packets and actual[0]['color'] == wanted, (name, actual[:1], wanted)
    path = save('track-missing', movie([picture(0, key=True)])[0])
    assert invoke(oracle, path, work/'x.hpa', 2) == (1, [dict(result='rejected', error=2)])
    print(f'{len(models)} layouts / {sum(m["packets"] for m in models)} packets, {len(tracks)} selections, {len(refused)+1} refusals, {len(turns)} rotations, {len(codecs)} codec choices', flush=True)

    growth = save('growth', movie([picture(k, 1, True) for k in range(2000)], per_cluster=500)[0])
    named = {n: work/(n+'.mkv') for n in ('simple', 'none', 'one', 'b-pictures', 'foreign', 'unknown-both', 'random-007')}
    jobs = [('alloc', growth), ('alloc', named['one'])]
    jobs += [('api', named[n]) for n in ('simple', 'none', 'b-pictures')]
    jobs += [('guard', named[n]) for n in ('b-pictures', 'foreign', 'unknown-both', 'random-007')]

    def memory_job(job):
        code, actual = invoke(memory, job[1], '--'+job[0])
        assert code == 0 and actual[-1]['result'] == 'passed', (job, actual)
        return dict(test=job[0], name=job[1].stem, **actual[-1])
    with ThreadPoolExecutor(4) as pool:
        memory_tests = list(pool.map(memory_job, jobs))
    print(f'{len(memory_tests)} allocation, ownership and protected-memory tests', flush=True)

    limits = []
    if args.large:
        for count in (1048576, 1048577):
            block = b'\xa3\x85\x81\0\0\x80x'
            clusters = b''.join(b'\x1f\x43\xb6\x75'+(0x10000000 | len(body)).to_bytes(4, 'big')+body
                                for body in (b'\xe7\x81\0'+block*min(65536, count-at) for at in range(0, count, 65536)))
            opening = movie([])[0]
            head = opening.index(b'\x18\x53\x80\x67')
            tracks_part = opening[opening.index(b'\x15\x49\xa9\x66'):]
            data = opening[:head]+b'\x18\x53\x80\x67\x01'+b'\xff'*7+tracks_part+clusters
            code, actual = invoke(memory, save('limit', data), '--scan')
            assert code == 0 and actual[-1]['packets'] == (count if count == 1048576 else 0), (count, actual)
            limits.append(dict(pictures=count, accepted=count == 1048576))
        (work/'limit.mkv').unlink()
        print('picture limit exact', flush=True)

    encoded = []
    if args.encoded_dir:
        def remux(path):
            target = work/('encoded-'+path.stem+'.mkv')
            run = lambda *a: subprocess.run([str(x) for x in a], capture_output=True, check=True, timeout=120).stdout
            run('ffmpeg', '-v', 'error', '-y', '-i', path, '-map', '0', '-c', 'copy', target)
            probe = json.loads(run('ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_streams', '-show_packets',
                                   '-show_data_hash', 'sha256', '-of', 'json', target))
            code, actual = invoke(oracle, target, work/(target.stem+'.hpa'))
            assert code == 0, (path.name, actual)
            data = target.read_bytes()
            assert probe['streams'][0]['time_base'] == '1/1000'
            mine = [(a['pts_ns'], a['size'], a['flags'] & 1, hashlib.sha256(data[a['offset']:a['offset']+a['size']]).hexdigest())
                    for a in actual[1:-1]]
            theirs = [(int(b['pts'])*1000000, int(b['size']), int('K' in b['flags']), b['data_hash'].split(':')[1].lower())
                      for b in probe['packets']]
            assert mine == theirs, (path.name, next((x, y) for x, y in zip(mine, theirs) if x != y) if len(mine) == len(theirs) else (len(mine), len(theirs)))
            return dict(name=path.stem, packets=len(mine))
        with ThreadPoolExecutor(4) as pool:
            encoded = list(pool.map(remux, sorted(args.encoded_dir.glob('*.mp4'))))
        assert encoded
        print(f'{len(encoded)} FFmpeg files / {sum(e["packets"] for e in encoded)} packets', flush=True)
    sources = ['src/video_mkv.s', 'src/video_mp4.s', 'src/video_mp4.inc', 'src/video_mp4_time.inc', 'tests/mp4-video-oracle.c',
               'tests/mkv_video_fixtures.py', 'tests/verify-mkv-video.py']
    report = dict(result='passed', platform=platform.platform(), cpu_only=True, models=models, tracks=tracks, rotations=turns, codecs=codecs, rejects=refused,
                  memory=memory_tests, limits=limits, encoded=encoded, sources={s: sha(ROOT/s) for s in sources},
                  object_sha256=sha(objects[0]))
    (out/'mkv-video-verification.json').write_text(json.dumps(report, indent=2)+'\n')
    print('Passed')


if __name__ == '__main__':
    main()
