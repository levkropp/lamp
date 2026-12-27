#!/usr/bin/env python3
"""Build LAMP's native Apple Silicon CLI and app using Xcode command line tools."""
import argparse
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tools'))
from arm64_lamp import Source, Translator


def stack(name):
    """Shared functions that run beside the audio decoder use another stack."""
    if name == 'audio_clock_read':
        return ', _lamp_clock_stack_top'
    if name.startswith('video_sync_'):   # the window's, beside the decoder thread
        return ', _lamp_sync_stack_top'
    return ', _lamp_video_stack_top' if name.startswith(('video_', 'h264_', 'hevc_', 'vp9_', 'av1_')) else ''


FRAMEWORKS = [x for name in ('AudioToolbox', 'CoreFoundation', 'CoreMedia', 'CoreVideo', 'VideoToolbox')
              for x in ('-framework', name)] + ['-lobjc']


def run(*args):
    subprocess.run([str(a) for a in args], cwd=ROOT, check=True)


def translate(path, target, text=None):
    """Write native assembly for one shared source; returns its exported functions.

    text replaces the file's contents, for test-only variants of a source.
    """
    source = Source([str(ROOT/'src'), str(Path(path).parent)], {})
    if text is None:
        source.run(str(path))
    else:
        variant = target.with_suffix('.variant.s')
        variant.write_text(text)
        source.run(str(variant))
    # Darwin C callers need underscored data aliases and native ABI function
    # bridges. Inspect the expanded source so included modules count too.
    labels = {s.name for s in source.stmts if s.kind == 'label'}
    public = {n.strip() for s in source.stmts
              if s.kind == 'dir' and s.name in ('.globl', '.global')
              for n in s.args.split(',')} & labels
    proc = {s.args.split(',')[0].strip() for s in source.stmts
            if s.kind == 'dir' and s.name == '.type' and '@function' in s.args}
    for name in sorted(public - proc):
        source.statement('.globl _' + name, (str(path), 1))
        source.statement('.set _%s, %s' % (name, name), (str(path), 1))
    target.write_text(Translator(source, str(path)).run())
    return public & proc


def layouts(target):
    """Shared context layouts for native code: the .equ lines, without x86 macros."""
    text = []
    for name in ('h264', 'hevc', 'packet_check', 'vp9', 'av1', 'video_mp4', 'video_sync', 'audio_clock'):
        for line in (ROOT/'src'/(name+'.inc')).read_text().splitlines():
            if line.startswith('.equ '):
                text.append(line.split('#')[0].rstrip())
    target.write_text('\n'.join(text)+'\n')


def build(out, release=False):
    if sys.platform != 'darwin':
        raise SystemExit('The macOS build requires Xcode command line tools on macOS.')
    a64, obj = (out / x for x in ('a64', 'obj'))
    for p in (a64, obj): p.mkdir(parents=True, exist_ok=True)
    compiler = ['xcrun', 'clang', '-arch', 'arm64', '-mmacosx-version-min=12.0']
    if not release: compiler.append('-g')
    version = (ROOT/'VERSION').read_text().strip()
    if not re.fullmatch(r'\d+\.\d+\.\d+(?:-[A-Za-z0-9.]+)?', version):
        raise SystemExit('VERSION is not a supported bundle version.')
    layouts(a64/'layouts.inc')
    objects = []
    functions = []
    for p in sorted((ROOT/'src').glob('*.s')):
        target = a64 / (p.stem + '.s')
        functions.extend(translate(p, target))
        o = obj / (p.stem + '.o')
        run(*compiler, '-c', target, '-o', o)
        objects.append(o)
    # Export the same callable decoder API to native test oracles.
    bridge = a64 / 'bridge.s'
    bridge.write_text((ROOT/'src/mac/bridge.s').read_text() + '\n' +
                      '\n'.join('BRIDGE '+n+stack(n)
                                for n in sorted(set(functions))
                                if n not in ('decoder_open','decoder_read','decoder_seek','decoder_close'))+'\n')
    o = obj/'mac_bridge.o'
    run(*compiler, '-I', ROOT/'src/mac', '-c', bridge, '-o', o)
    objects.append(o)
    native = {}
    for p in sorted((ROOT/'src/mac').glob('*.s')):
        if p.stem == 'bridge': continue
        o = obj / ('mac_' + p.stem + '.o')
        run(*compiler, '-I', ROOT/'src/mac', '-I', a64, '-c', p, '-o', o)
        if p.stem in ('cli','ui'): native[p.stem] = o
        else: objects.append(o)
    version_source = a64/'version.s'
    version_source.write_text('.section __TEXT,__cstring,cstring_literals\n.globl _lamp_version\n_lamp_version: .asciz "'+version+'"\n')
    version_object = obj/'mac_version.o'
    run(*compiler, '-c', version_source, '-o', version_object)
    objects.append(version_object)
    for kind, name in [('cli','lamp-cli'), ('ui','lamp')]:
        if kind not in native: continue
        tmp = out / (name+'.new')
        libraries = list(FRAMEWORKS)
        if kind == 'ui': libraries += ['-framework', 'AppKit']
        run(*compiler, '-o', tmp, *objects, native[kind], *libraries)
        if release: run('xcrun','strip','-x',tmp)
        tmp.replace(out/name)
    if 'ui' in native:
        contents = out / 'LAMP.app/Contents'
        for folder in ('MacOS','Resources'): (contents/folder).mkdir(parents=True,exist_ok=True)
        shutil.copy2(out/'lamp',contents/'MacOS/lamp.new')
        (contents/'MacOS/lamp.new').replace(contents/'MacOS/lamp')
        for name in ('LICENSE','THIRD_PARTY_NOTICES'):
            shutil.copy2(ROOT/name, contents/'Resources'/name)
        # Use the existing LAMP artwork at standard and Retina icon sizes.
        iconset = out/'lamp.iconset'
        iconset.mkdir(exist_ok=True)
        for points in (16,32,128,256,512):
            for scale in (1,2):
                pixels = points*scale
                name = f'icon_{points}x{points}'+('@2x' if scale==2 else '')+'.png'
                subprocess.run(['sips','-z',str(pixels),str(pixels),str(ROOT/'assets/lamp.png'),
                                '--out',str(iconset/name)],check=True,stdout=subprocess.DEVNULL)
        run('iconutil','-c','icns',iconset,'-o',contents/'Resources/lamp.icns')
        plist = {'CFBundleName':'LAMP','CFBundleDisplayName':'LAMP',
                 'CFBundleIdentifier':'io.github.levkropp.lamp', 'CFBundleExecutable':'lamp',
                 'CFBundlePackageType':'APPL','CFBundleShortVersionString':version.split('-')[0],
                 'CFBundleIconFile':'lamp.icns',
                 'CFBundleVersion':version.split('-')[0], 'LSMinimumSystemVersion':'12.0',
                 'NSHighResolutionCapable':True,
                 'CFBundleDocumentTypes':[{'CFBundleTypeName':'Audio or video','CFBundleTypeRole':'Viewer',
                    'LSHandlerRank':'Alternate','CFBundleTypeExtensions':['wav','w64','aiff','aif','aifc','caf','au','snd','flac','wv','ape',
                        'mp1','mp2','mp3','aac','loas','latm','ac3','eac3','gsm','ogg','oga','opus','spx',
                        'm4a','mp4','m4v','mov','h264','264','mka','mkv','webm','ts','m2ts','mpg','mpeg','vob','avi','flv','asf',
                        'm3u','m3u8','pls']} ]}
        (contents/'Info.plist').write_bytes(plistlib.dumps(plist))
        run('codesign','--force','--sign','-',out/'LAMP.app')
    print(out/'lamp-cli')
    if 'ui' in native: print(out/'LAMP.app')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--release', action='store_true')
    parser.add_argument('--output', type=Path, default=ROOT/'build/macos')
    args = parser.parse_args()
    build(args.output.resolve(), args.release)
