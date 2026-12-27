#!/usr/bin/env python3
"""Run the shared component and container suites natively on Apple Silicon.

Each suite is an independent process with its own fixtures and report, so they
run at the same time against one build. Playback suites are not included: they
use the audio device and have their own drivers.
"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import platform
import subprocess
import sys
import time
from lamp_test import ROOT, mac_library

BIN = '{bin}'
# name: arguments. A suite names its build with --bin or the LAMP_OUT variable.
SUITES = {
    'video-sync': ['--bin', BIN, '--controls'],
    'audio-clock': [],
    'mp4-video': ['--large'],
    'mp4-source': [],
    'hevc': [], 'vp9': [], 'av1': [],
    'mkv-video': ['--large', '--encoded-dir', str(ROOT/'tests/generated/mp4-video')],
    'h264-file': ['--bin', BIN],
    'h264-reference': ['--bin', BIN],
    'h264-profile': ['--bin', BIN],
    'h264-b': ['--bin', BIN],
    'h264-packet': ['--bin', BIN],
    'speex-packet': ['--bin', BIN],
    'speex-filters': ['--bin', BIN],
    'speex-excitation': ['--bin', BIN],
    'speex-nb': ['--bin', BIN],
    'speex-wideband': ['--bin', BIN],
    'speex-stereo': ['--bin', BIN],
    'speex-files': ['--bin', BIN],
    'speex-player': ['--bin', BIN],
    'speex-flv': ['--bin', BIN],
    'speex-matroska': ['--bin', BIN],
    'track-cuts': ['--bin', BIN],
    'track-time': ['--bin', BIN],
    'vorbis-packet-clock': ['--bin', BIN],
    'matroska-preroll': ['--bin', BIN],
    'matroska-timing': ['--bin', BIN],
    'matroska-clock': ['--bin', BIN],
    'flv-clock': ['--bin', BIN],
    'flv-gathered': ['--bin', BIN],
    'asf-clock': ['--bin', BIN],
    'asf-gathered': ['--bin', BIN],
    'asf-mpeg-metadata': ['--bin', BIN],
    'wavpack-correction': ['--bin', BIN],
    'asf': ['--skip-playback'], 'asf-extended': [], 'asf-spread': [], 'flv': ['--skip-playback'],
    'matroska': ['--skip-playback'], 'ogg-chain': [], 'tracks': ['--skip-playback'], 'wavpack': ['--skip-playback'],
    'resample': [],
    'track-buffer-cancel': ['--bin', BIN],
    'mpeg-restart': ['--bin', BIN],
}
# These read fixtures another suite writes.
AFTER = {'track-buffer-cancel': ['asf-gathered'], 'mpeg-restart': ['flv-gathered']}


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument('--binary-directory', type=Path, default=ROOT/'build/macos')
    p.add_argument('--only', nargs='+', choices=SUITES, metavar='SUITE')
    p.add_argument('--jobs', type=int, default=max(2, (os.cpu_count() or 4) - 2))
    p.add_argument('--timeout', type=int, default=600)
    args = p.parse_args()
    if sys.platform != 'darwin':
        p.error('native macOS required')
    out = args.binary_directory.resolve()
    logs = out/'component-logs'
    logs.mkdir(parents=True, exist_ok=True)
    library = mac_library(out)
    env = dict(os.environ, LAMP_OUT=str(out), LAMP_MAC_BUILD_FIXED=str(out))
    # Speex and Vorbis fixtures need those encoders. A private build under
    # build/reference is preferred; it never enters the player or its package.
    private = ROOT/'build/reference/ffmpeg-private/prefix/bin'
    if (private/'ffmpeg').exists():
        env['PATH'] = f'{private}{os.pathsep}{env["PATH"]}'
    # FFmpeg builds without libvorbis generate those fixtures with its own encoder.
    if ' libvorbis ' not in subprocess.run(['ffmpeg', '-hide_banner', '-encoders'], capture_output=True, text=True, env=env).stdout:
        for name in ('LAMP_FIXTURE_VORBIS_ENCODER', 'LAMP_METADATA_VORBIS_ENCODER'):
            env.setdefault(name, 'vorbis')

    def suite(name):
        for other in AFTER.get(name, []):
            if other in pending:
                pending[other].result()
        command = [sys.executable, str(ROOT/'tests'/f'verify-{name}.py'),
                   *[a.replace(BIN, str(out)) for a in SUITES[name]]]
        begin = time.monotonic()
        with (logs/(name+'.log')).open('wb') as log:
            try:
                code = subprocess.run(command, stdout=log, stderr=subprocess.STDOUT, env=env, cwd=ROOT,
                                      timeout=args.timeout).returncode
            except subprocess.TimeoutExpired:
                code = 'timeout'
        record = dict(suite=name, result='passed' if code == 0 else 'failed', exit_code=code,
                      seconds=round(time.monotonic()-begin, 1))
        print(f'{name}: {record["result"]} ({record["seconds"]} s)', flush=True)
        return record

    pending = {}
    names = [n for n in SUITES if not args.only or n in args.only]
    with ThreadPoolExecutor(args.jobs) as pool:
        for name in names:   # dependents are last, so they never starve a pool
            pending[name] = pool.submit(suite, name)
        records = [pending[name].result() for name in names]
    failed = [r['suite'] for r in records if r['result'] != 'passed']
    ffmpeg = subprocess.run(['ffmpeg', '-version'], capture_output=True, text=True, env=env).stdout.splitlines()[0]
    report = dict(result='failed' if failed else 'passed', ffmpeg=ffmpeg, platform=platform.platform(), machine=platform.machine(),
                  suites=records, skipped=[n for n in SUITES if n not in names],
                  library_sha256=hashlib.sha256(library.read_bytes()).hexdigest(),
                  cli_sha256=hashlib.sha256((out/'lamp-cli').read_bytes()).hexdigest(),
                  scope='Native ARM64 execution of shared components and offline decoding. Each suite keeps its own detailed report.')
    if not args.only:
        (out/'macos-components-verification.json').write_text(json.dumps(report, indent=2)+'\n')
    print(f'{len(records)-len(failed)} of {len(records)} suites passed' + (': failed ' + ', '.join(failed) if failed else ''))
    for name in failed:
        tail = (logs/(name+'.log')).read_text(errors='replace').strip().splitlines()[-3:]
        print(f'--- {name}\n' + '\n'.join(x[-400:] for x in tail))
    return bool(failed)


if __name__ == '__main__':
    raise SystemExit(main())
