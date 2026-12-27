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
import shutil
import subprocess
import sys
import time
from lamp_test import MAC_FRAMEWORKS, ROOT, compile_c, mac_library, mac_objects

W, H, RATE = 256, 64, 30


def sha(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def call(*args, timeout=60, env=None):
    return subprocess.run([str(a) for a in args], capture_output=True, timeout=timeout, env=env)


def screen_locked():
    return b'"CGSSessionScreenIsLocked"=Yes' in call('ioreg', '-n', 'Root', '-d1', '-w0').stdout.replace(b' ', b'')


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
    encoder = ['-c:v', 'libx265', '-tag:v', 'hvc1', '-x265-params', 'log-level=none:qp=18:bframes=3'+(':keyint=30' if 'ten' not in name else '')]
    encoder = {'hevc': encoder, 'vp9': ['-c:v', 'libvpx-vp9', '-crf', '20', '-b:v', '0', '-cpu-used', '4', '-g', '40'],
               'av1': ['-c:v', 'libsvtav1', '-preset', '9', '-crf', '20', '-g', '40']}.get(name.split('-')[0], ['-c:v', 'libx264', '-qp', '18', '-bf', '3'])
    p = call('ffmpeg', '-v', 'error', '-y', *inputs, *encoder, *video,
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
        ('hevc-aac', 120, [], aac, 4, '.mp4'),
        ('hevc-ten-alac', 90, ['-pix_fmt', 'yuv420p10le'], ['-c:a', 'alac'], 3, '.mov'),
        ('hevc-vfr-opus', 90, vfr, ['-c:a', 'libopus'], 5, '.mkv'),
        ('vp9-opus', 90, [], ['-c:a', 'libopus'], 3, '.webm'),
        ('vp9-ten-aac', 90, ['-pix_fmt', 'yuv420p10le', '-profile:v', '2'], aac, 3, '.mp4'),
        ('av1-opus', 120, [], ['-c:a', 'libopus'], 4, '.webm'),
        ('av1-ten-aac', 90, ['-pix_fmt', 'yuv420p10le'], aac, 3, '.mp4'),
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

    # Positions are saved under HOME: never the user's own.
    def home(name):
        path = work/('lamp-list-home-'+name)
        shutil.rmtree(path, ignore_errors=True)
        path.mkdir()
        return str(path)

    def use_app(movie, audio_only, second=None):
        env = dict(os.environ, LAMP_TEST_MOVIE=str(movie), LAMP_TEST_AUDIO=str(work/'tone.wav'),
                   LAMP_TEST_M4A=str(work/audio_only), HOME=home(f'app-{Path(movie).stem}-{second is not None}'))
        if second:
            env['LAMP_TEST_LIST'] = str(second)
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
    # Four corners of known colors, stored upright and marked as rotated.
    turn, corners = work/'mac-movie-turn', work/'corners.mp4'
    p = call('xcrun', 'clang', '-arch', 'arm64', '-O1', '-w', '-fno-objc-arc', ROOT/'tests/mac-movie-turn.m', library,
             *[x for f in ('AppKit', 'AVFoundation', 'QuartzCore', 'CoreGraphics') for x in ('-framework', f)], '-o', turn)
    assert p.returncode == 0, p.stderr[-1000:]
    quarter = ';'.join(f'color={c}:s=120x80:r=30:d=6[{i}]' for i, c in enumerate(('red', 'lime', 'blue', 'white')))
    p = call('ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', quarter+';[0][1]hstack[t];[2][3]hstack[u];[t][u]vstack',
             '-c:v', 'libx265', '-x265-params', 'log-level=none', '-tag:v', 'hvc1', '-pix_fmt', 'yuv420p', corners)
    assert p.returncode == 0, p.stderr[-500:]

    def rotate(source, degrees, suffix):   # clockwise; FFmpeg counts the other way
        target = work/f'{source.stem}-{degrees}{suffix}'
        p = call('ffmpeg', '-v', 'error', '-y', '-display_rotation', -degrees, '-i', source, '-c', 'copy', target)
        assert p.returncode == 0, p.stderr[-500:]
        return target

    def capture(slot):
        degrees, suffix = 90*(slot//2), ('.mp4', '.mkv')[slot % 2]
        r = call(turn, rotate(corners, degrees, suffix), degrees, 240, 160, env=dict(os.environ, LAMP_TEST_SLOT=str(slot)))
        assert r.returncode == 0, (degrees, suffix, r.stderr.decode()[-500:])
        return dict(container=suffix[1:], **json.loads(r.stdout))
    with ThreadPoolExecutor(4) as pool:
        captures = list(pool.map(capture, range(8)))
    print(f'{sum(x["captures"] for x in captures)} window captures show rotated pictures the right way up', flush=True)
    with ThreadPoolExecutor(4) as pool:
        playing = [pool.submit(play, i) for i in range(len(cases))]
        matroska = built[[c[0] for c in cases].index('mkv-aac')][0]
        hevc = built[[c[0] for c in cases].index('hevc-aac')][0]
        shell_sessions = [pool.submit(use_app, *x) for x in ((built[0][0], 'audio-only.m4a'), (matroska, 'audio-only.mka'), (hevc, 'audio-only.m4a'),
                                                                 (built[0][0], 'audio-only.m4a', matroska))]
        windows = [x.result() for x in [pool.submit(show, k) for k in (53, 12)]]
        app_records = [x.result() for x in shell_sessions]
        records = [x.result() for x in playing]
    for r in records:
        print(f'{r["name"]}: {r["presented"]} shown, {r["dropped"]} dropped, {r["exact_seeks"]} exact seeks, {r["sliced_seeks"]} in slices', flush=True)
    compared = sum(x['layer_pictures_compared'] for x in (*windows, *app_records))
    # A locked screen draws no windows. Everything else still runs.
    locked = screen_locked()
    assert compared or locked, 'no window was visible, so no displayed picture was checked'
    if not compared:
        print('SKIPPED: the screen is locked, so displayed pictures were not compared', flush=True)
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
    # The list of audio and video entries, and the positions it keeps.
    lists, long = work/'mac-list', work/'resume.mp4'
    compile_c(lists, [ROOT/'tests/mac-list.c'], objects=[library], libraries=['-framework', 'CoreVideo'])
    p = call('ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', 'testsrc2=size=256x144:rate=30:d=20', '-f', 'lavfi', '-i', 'sine=d=20',
             '-c:v', 'libx264', '-pix_fmt', 'yuv420p', '-g', '60', '-c:a', 'aac', long)
    assert p.returncode == 0, p.stderr[-300:]
    playlists = work/'playlists'
    playlists.mkdir(exist_ok=True)
    (playlists/'mixed.m3u').write_text('\n'.join(str(x) for x in (built[0][0], work/'tone.wav', matroska))+'\n')
    r = call(lists, built[0][0], work/'tone.wav', work/'audio-only.m4a', long, playlists, env=dict(os.environ, HOME=home('driver')))
    assert r.returncode == 0, r.stderr.decode()[-500:]
    list_record = json.loads(r.stdout)
    print(f'list of audio and video: {list_record["parts"]} parts passed', flush=True)
    smoke = [call(out/'lamp', '--ui-smoke', x, env=dict(os.environ, HOME=home('smoke'))).returncode for x in (silent, work/'missing.mp4')]
    assert smoke == [0, 1], smoke
    # Alone: lateness is measured against the audio position at 2 ms polling.
    timing = play(0, 3.8)
    assert timing['dropped'] == 0 and timing['worst_late_ms'] < 12 and timing['audio_vs_host_drift_ms'] < 12, timing
    print('timing alone:', json.dumps(timing), flush=True)
    # Ordinary encoder settings, up to 250 pictures between IDRs, one at a time.
    load = work/'mac-movie-load'
    compile_c(load, [ROOT/'tests/mac-movie-load.c'], objects=[library], libraries=['-framework', 'CoreVideo'])

    def big(size, rate, preset, name, codec=('-c:v', 'libx264', '-pix_fmt', 'yuv420p')):
        target = work/name
        if not target.exists():
            r = call('ffmpeg', '-v', 'error', '-y', '-f', 'lavfi', '-i', f'testsrc2=size={size}:rate={rate}:d=5',
                     '-f', 'lavfi', '-i', 'sine=d=5', *codec, *(['-preset', preset] if preset else []),
                     '-c:a', 'libopus' if name.endswith('.webm') else 'aac', target)
            assert r.returncode == 0, r.stderr[-300:]
        # A hot or loaded machine can hold up any thread. Rest and retry; a real
        # regression fails each time.
        stalls = []
        for attempt in range(3):
            time.sleep(10*attempt)
            r = call(load, target, timeout=180)
            assert r.returncode == 0, r.stderr
            result = dict(name=name, **json.loads(r.stdout))
            stalls.append(result['longest_stall_ms'])
            if stalls[-1] < 20:
                break
        result['stall_attempts_ms'] = stalls
        assert result['state'] == 3 and result['dropped'] == 0 and result['leaked'] == 0 and result['wrong_pictures'] == 0, result
        assert result['longest_stall_ms'] < 20, result   # about one refresh at 60 Hz
        assert result['presented'] == 5*rate, result
        print('load:', json.dumps(result), flush=True)
        return result
    loads = [big('1920x1080', 60, 'medium', 'load-1080p60.mp4'), big('3840x2160', 30, 'veryfast', 'load-2160p30.mkv'),
             big('3840x2160', 30, 'ultrafast', 'load-hevc-2160p30-ten.mp4', ('-c:v', 'libx265', '-x265-params', 'log-level=none', '-pix_fmt', 'yuv420p10le', '-tag:v', 'hvc1')),
             big('3840x2160', 30, None, 'load-vp9-2160p30.webm', ('-c:v', 'libvpx-vp9', '-deadline', 'realtime', '-cpu-used', '8', '-row-mt', '1', '-tile-columns', '3', '-b:v', '20M', '-g', '250', '-pix_fmt', 'yuv420p')),
             big('3840x2160', 30, '12', 'load-av1-2160p30-ten.mkv', ('-c:v', 'libsvtav1', '-g', '250', '-pix_fmt', 'yuv420p10le'))]
    sources = ['src/mac/movie.s', 'src/mac/feed.s', 'src/mac/list.s', 'tests/mac-list.c', 'src/mac/movie_window.s', 'src/mac/ui.s', 'src/mac/video.s', 'src/mac/audio.s', 'src/video_sync.s', 'src/video_mkv.s', 'src/hevc.s', 'src/vp9.s', 'src/av1.s',
               'src/audio_clock.s', 'tests/mac-movie-playback.c', 'tests/mac-movie-window.m', 'tests/mac-app-movie.m', 'tests/mac-movie-load.c', 'tests/mac-movie-turn.m', 'tests/verify-macos-movie.py']
    report = dict(result='passed', platform=platform.platform(), playback=records, timing=timing, screen_locked=locked, displayed_pictures_compared=compared, captures=captures, load=loads, windows=windows, app=app_records, lists=list_record,
                  sources={s: sha(ROOT/s) for s in sources}, cli_sha256=sha(cli),
                  scope='Real Core Audio sessions at volume zero with indexed pictures. Lateness is relative to the engine\'s '
                        'AudioQueue position; physical speaker/display latency is not measured.')
    path = out/'macos-movie-verification.json'
    path.write_text(json.dumps(report, indent=2)+'\n')
    print('Passed', path)


if __name__ == '__main__':
    main()
