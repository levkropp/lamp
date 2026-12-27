#!/usr/bin/env python3
"""Synchronized Mac playback of real mixed files, at volume zero.

Every picture carries its own index, so the tests know which one is shown. The
expected times come from FFprobe. Functional cases run together; the timing
case runs by itself afterwards.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
from fractions import Fraction
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import time
from lamp_test import MAC_FRAMEWORKS, ROOT, compile_c, mac_library, mac_objects

W, H, RATE = 256, 64, 30


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def call(*args, timeout=60, env=None):
    return subprocess.run([str(a) for a in args], capture_output=True, timeout=timeout, env=env)


def pictures(path, count):
    data = bytearray()
    for index in range(count):
        luma = bytearray(b'\x30'*(W*H))
        for bit in range(16):
            if index >> bit & 1:
                for row in range(16):
                    luma[row*W+bit*16:row*W+bit*16+16] = b'\xe0'*16
        data += luma+b'\x80'*(W*H//2)
    path.write_bytes(data)


def build(work, name, count, video, audio, seconds, suffix='.mp4'):
    """Encode a case; returns its path and writes the expected times."""
    raw = work/f'{count}.yuv'
    target = work/(name+suffix)
    inputs = ['-f', 'rawvideo', '-pix_fmt', 'yuv420p', '-s', f'{W}x{H}', '-r', str(RATE), '-i', raw]
    if audio:
        rate = 44100 if '44100' in name else 48000
        inputs += ['-f', 'lavfi', '-i', f'sine=f=440:r={rate}:d={seconds}']
    p = call('ffmpeg', '-v', 'error', '-y', *inputs, '-c:v', 'libx264', '-qp', '18', '-bf', '3', *video,
             *(audio or []), target)
    assert p.returncode == 0, (name, p.stderr[-500:])
    times = target.with_suffix('.pts')
    if suffix == '.h264':
        values = [i*10**9//RATE for i in range(count)]
    else:
        probe = json.loads(call('ffprobe', '-v', 'error', '-select_streams', 'v:0', '-show_entries',
                                'stream=time_base:frame=pts', '-show_frames', '-of', 'json', target).stdout)
        scale = Fraction(probe['streams'][0]['time_base'])
        values = [int(f['pts'])*scale*10**9//1 for f in probe['frames']]
    assert len(values) == count, (name, len(values))
    times.write_text('\n'.join(str(int(v)) for v in values)+'\n')
    return target, times


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--binary-directory', type=Path, default=ROOT/'build/macos')
    args = p.parse_args()
    if sys.platform != 'darwin':
        p.error('native macOS required')
    out = args.binary_directory.resolve()
    library = mac_library(out)
    work = out/'movie'
    work.mkdir(exist_ok=True)
    for count in (90, 120, 150):
        pictures(work/f'{count}.yuv', count)
    aac, vfr = ['-c:a', 'aac'], ['-vf', "setpts='(N+15*floor(N/20))/(30*TB)'", '-fps_mode', 'vfr']
    cases = [
        ('aac-48000', 120, ['-g', '30'], aac, 4, '.mp4'),
        ('aac-44100', 120, ['-g', '30'], aac, 4, '.mp4'),
        ('alac-44100', 90, ['-g', '12'], ['-c:a', 'alac'], 3, '.mov'),
        ('mp3-48000', 90, ['-g', '300'], ['-c:a', 'libmp3lame'], 3, '.mp4'),
        ('opus-48000', 90, ['-g', '30'], ['-c:a', 'libopus', '-strict', '-2'], 3, '.mp4'),
        ('vfr-aac', 90, ['-g', '30', *vfr], aac, 5, '.mp4'),
        ('short-audio', 120, ['-g', '30'], aac, 1.5, '.mp4'),
        ('long-audio', 90, ['-g', '30'], aac, 4.5, '.mp4'),
        ('fragmented', 90, ['-g', '30', '-movflags', '+frag_keyframe+empty_moov'], aac, 3, '.mp4'),
        ('open-gop', 120, ['-g', '30', '-x264-params', 'open-gop=1'], aac, 4, '.mp4'),
        ('mkv-aac', 120, ['-g', '30'], aac, 4, '.mkv'),
        ('mkv-opus', 90, ['-g', '30'], ['-c:a', 'libopus'], 3, '.mkv'),
        ('mkv-flac-44100', 90, ['-g', '45', *vfr], ['-c:a', 'flac'], 5, '.mkv'),
        ('mkv-ac3-long', 90, ['-g', '30'], ['-c:a', 'ac3'], 4.5, '.mkv'),
        ('mkv-video-only', 90, ['-g', '30'], None, 0, '.mkv'),
        ('video-only', 90, ['-g', '30'], None, 0, '.mp4'),
        ('annex-b', 90, ['-g', '30'], None, 0, '.h264'),
    ]
    with ThreadPoolExecutor(6) as pool:
        built = list(pool.map(lambda c: build(work, *c), cases))
    driver, window = work/'mac-movie-playback', work/'mac-movie-window'
    compile_c(driver, [ROOT/'tests/mac-movie-playback.c'], objects=[library],
              libraries=['-framework', 'CoreVideo', '-framework', 'CoreFoundation'])
    p = call('xcrun', 'clang', '-arch', 'arm64', '-O1', '-w', '-fno-objc-arc', ROOT/'tests/mac-movie-window.m', library,
             *[x for f in ('AppKit', 'AVFoundation', 'CoreVideo', 'QuartzCore', 'CoreMedia') for x in ('-framework', f)],
             '-o', window)
    assert p.returncode == 0, p.stderr[-1000:]
    # The app's shell, linked as in the app; only its entry point is renamed.
    shell, app = work/'ui-test.s', work/'mac-app-movie'
    text = (ROOT/'src/mac/ui.s').read_text()
    assert text.count('FN _main\n') == 1
    shell.write_text(text.replace('FN _main\n', 'FN _lamp_ui_main\n'))
    p = call('xcrun', 'clang', '-arch', 'arm64', '-mmacosx-version-min=12.0', '-O1', '-w', '-fno-objc-arc',
             '-I', ROOT/'src/mac', '-I', out/'a64', ROOT/'tests/mac-app-movie.m', shell, *mac_objects(out),
             *MAC_FRAMEWORKS, *[x for f in ('AppKit', 'AVFoundation', 'QuartzCore') for x in ('-framework', f)], '-o', app)
    assert p.returncode == 0, p.stderr[-1000:]
    for name, options in [('tone.wav', []), ('audio-only.m4a', ['-c:a', 'aac']), ('audio-only.mka', ['-c:a', 'flac'])]:
        p = call('ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', 'sine=d=3', *options, work/name)
        assert p.returncode == 0, p.stderr

    def use_app(movie, audio_only):
        env = dict(os.environ, LAMP_TEST_MOVIE=str(movie), LAMP_TEST_AUDIO=str(work/'tone.wav'),
                   LAMP_TEST_M4A=str(work/audio_only))
        r = call(app, env=env)
        assert r.returncode == 0, r.stderr.decode()[-500:]
        return dict(movie=Path(movie).name, **json.loads(r.stdout))

    def play(index, seconds=2.5):
        (name, count, _, audio, _, _), (path, times) = cases[index], built[index]
        r = call(driver, path, times, 1 if audio else 0, seconds)
        assert r.returncode == 0, (name, r.stderr.decode()[-500:])
        return dict(name=name, pictures=count, input_sha256=sha(path), **json.loads(r.stdout))

    def show(key):
        r = call(window, built[0][0], key)
        assert r.returncode == 0, (key, r.stderr.decode()[-500:])
        return dict(close_key=key, **json.loads(r.stdout))
    with ThreadPoolExecutor(4) as pool:
        playing = [pool.submit(play, i) for i in range(len(cases))]
        matroska = built[[c[0] for c in cases].index('mkv-aac')][0]
        shell_sessions = [pool.submit(use_app, *x) for x in ((built[0][0], 'audio-only.m4a'), (matroska, 'audio-only.mka'))]
        windows = [x.result() for x in [pool.submit(show, k) for k in (53, 12)]]
        app_records = [x.result() for x in shell_sessions]
        records = [x.result() for x in playing]
    for r in records:
        print(f'{r["name"]}: {r["presented"]} shown, {r["dropped"]} dropped, {r["exact_seeks"]} exact seeks', flush=True)
    compared = sum(x['layer_pictures_compared'] for x in (*windows, *app_records))
    assert compared, 'no window was visible, so no displayed picture was checked'
    print(f'{compared} displayed pictures match; {len(windows)} window sessions; {len(app_records)} app sessions of {app_records[0]["stages"]} stages', flush=True)
    cli = out/'lamp-cli'
    assert call(cli, '--video-play', work/'missing.mp4').returncode == 1
    assert call(cli, '--video-play').returncode == 2
    # The public command, with a silent file: it opens and keeps playing.
    silent = built[[c[0] for c in cases].index('video-only')][0]
    process = subprocess.Popen([cli, '--video-play', silent], stdout=subprocess.DEVNULL)
    try:
        time.sleep(1.2)
        assert process.poll() is None, 'the playback command ended by itself'
    finally:
        process.kill()
        process.wait()
    smoke = [call(out/'lamp', '--ui-smoke', x).returncode for x in (silent, work/'missing.mp4')]
    assert smoke == [0, 1], smoke
    # Alone: lateness is measured against the audio position at 2 ms polling.
    timing = play(0, 3.8)
    assert timing['dropped'] == 0 and timing['worst_late_ms'] < 12 and timing['audio_vs_host_drift_ms'] < 12, timing
    print('timing alone:', json.dumps(timing), flush=True)
    # Ordinary encoder settings, up to 250 pictures between IDRs, one at a time.
    load = work/'mac-movie-load'
    compile_c(load, [ROOT/'tests/mac-movie-load.c'], objects=[library], libraries=['-framework', 'CoreVideo'])

    def big(size, rate, preset, name):
        target = work/name
        if not target.exists():
            r = call('ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', f'testsrc2=size={size}:rate={rate}:d=5',
                     '-f', 'lavfi', '-i', 'sine=d=5', '-c:v', 'libx264', '-preset', preset, '-pix_fmt', 'yuv420p',
                     '-c:a', 'aac', target)
            assert r.returncode == 0, r.stderr[-300:]
        r = call(load, target)
        assert r.returncode == 0, r.stderr
        result = dict(name=name, **json.loads(r.stdout))
        assert result['state'] == 3 and result['dropped'] == 0 and result['leaked'] == 0, result
        assert result['presented'] == 5*rate, result
        print('load:', json.dumps(result), flush=True)
        return result
    loads = [big('1920x1080', 60, 'medium', 'load-1080p60.mp4'), big('3840x2160', 30, 'veryfast', 'load-2160p30.mkv')]
    sources = ['src/mac/movie.s', 'src/mac/movie_window.s', 'src/mac/ui.s', 'src/mac/video.s', 'src/mac/audio.s', 'src/video_sync.s', 'src/video_mkv.s',
               'src/audio_clock.s', 'tests/mac-movie-playback.c', 'tests/mac-movie-window.m', 'tests/mac-app-movie.m', 'tests/mac-movie-load.c', 'tests/verify-macos-movie.py']
    report = dict(result='passed', platform=platform.platform(), playback=records, timing=timing, load=loads, windows=windows, app=app_records,
                  sources={s: sha(ROOT/s) for s in sources}, cli_sha256=sha(cli),
                  scope='Real Core Audio sessions at volume zero with indexed pictures. Lateness is relative to the engine\'s '
                        'AudioQueue position; physical speaker/display latency is not measured.')
    path = out/'macos-movie-verification.json'
    path.write_text(json.dumps(report, indent=2)+'\n')
    print('Passed', path)


if __name__ == '__main__':
    main()
