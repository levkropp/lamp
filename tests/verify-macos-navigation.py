#!/usr/bin/env python3
"""Native queue navigation, resume and real CLI keys, with exact submitted PCM checks."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import platform
import pty
import select
import shutil
import signal
import subprocess
import sys
import termios
import time
from lamp_test import MAC_FRAMEWORKS, ROOT, run


def terminal(binary, observer, work, name, paths, options, actions, reference, repeat=False,
             home=None, cwd=None, transcript=None):
    capture=work/(name+'.f32');capture.unlink(missing_ok=True)
    master,slave=pty.openpty();original=termios.tcgetattr(slave)
    env=dict(os.environ,DYLD_INSERT_LIBRARIES=str(observer),LAMP_TEST_PCM_OUTPUT=str(capture))
    if home is not None:env['HOME']=str(home)
    process=subprocess.Popen([binary,*options,*paths],stdin=slave,stdout=slave,stderr=slave,env=env,cwd=cwd)
    output=bytearray()
    def pump(seconds):
        end=time.monotonic()+seconds
        while time.monotonic()<end:
            if select.select([master],[],[],.01)[0]:
                output.extend(os.read(master,4096))
    try:
        deadline=time.monotonic()+10
        while b'Core Audio playback.' not in output:
            pump(.01)
            assert process.poll() is None and time.monotonic()<deadline,output
        for delay,keys in actions:
            pump(delay)
            assert process.poll() is None,(name,output)
            if isinstance(keys,int):process.send_signal(keys)
            else:os.write(master,keys)
        assert process.wait(timeout=5)==0,(name,output)
        pump(.02)
        restored=termios.tcgetattr(slave)
        restored[3]&=~termios.PENDIN;original[3]&=~termios.PENDIN
        assert restored==original,(name,'terminal settings')
        data=capture.read_bytes()
        if transcript is not None:transcript.append(output.decode('utf-8','replace').replace('\r\n','\n'))
        if repeat:
            assert b'Repeat: on' in output and b'Repeat: off' in output,output
            expected=(reference*(len(data)//len(reference)+1))[:len(data)]
            assert len(data)>len(reference) and data==expected,(name,len(data))
        elif reference:
            assert data and data==reference[:len(data)],(name,len(data),len(reference))
        else:
            assert not data,(name,'navigation past the end submitted extra PCM')
        return dict(test=name,result='exact submitted PCM',frames=len(data)//8,terminal_restored=True)
    finally:
        if process.poll() is None:process.kill();process.wait()
        os.close(master);os.close(slave)


def clock(ms):
    return f'{ms//3600000}:{ms//60000%60:02}:{ms//1000%60:02}.{ms%1000:03}'


class Resume:
    """--resume through the shipping CLI, in a private HOME.

    Saved positions must reopen exactly: the resumed run's submitted PCM starts
    at floor(ms * rate / 1000) of the heard file's own offline decode. Groups
    share no state, so they run at the same time.
    """
    brief=[(.01,b' '),(.2,b'q')]
    longer=[(1.2,b' '),(.2,b'q')]

    def __init__(self, group, binary, observer, work, paths, references):
        self.group,self.binary,self.observer,self.work=group,binary,observer,work
        self.paths,self.references=paths,references
        self.home=work/('home-'+group);shutil.rmtree(self.home,ignore_errors=True);self.home.mkdir()
        self.state=self.home/'Library/Application Support/LAMP/resume'
        self.keys=[str(x.resolve()) for x in paths];self.records=[]

    def play(self, name, indices, actions, start=None, options=(), heard=None, given=None, cwd=None):
        lines=[];heard=indices[0] if heard is None else heard
        reference=self.references[heard][(start or 0)*48000//1000*8:]
        for i in indices[indices.index(heard)+1:]:reference+=self.references[i]
        self.records.append(terminal(self.binary,self.observer,self.work,'resume-'+name,
            given or [self.paths[i] for i in indices],['--rate','48000','--resume',*options],
            actions,reference,home=self.home,cwd=cwd,transcript=lines))
        shown=[x for x in lines[0].splitlines() if x.startswith('Resuming at')]
        wanted=['Resuming at '+clock(start)] if start is not None and '--start' not in options else []
        assert shown==wanted,(name,shown,wanted)
        print('resume-'+name+': passed',flush=True)

    def saved(self):
        rows=[x.split('\t') for x in self.state.read_text('utf-8').splitlines()] if self.state.exists() else []
        assert all(len(x)==3 for x in rows),rows
        return [(int(a),b,c) for a,b,c in rows]

    def write(self, *rows):
        self.state.parent.mkdir(parents=True,exist_ok=True)
        self.state.write_text(''.join(f'{x}\n' for x in rows),'utf-8')

    def row(self, ms, key, heard):
        return f'{ms}\t{self.keys[key]}\t{self.keys[heard]}'

    def positions(self):
        k=self.keys
        self.play('first',[1],self.longer);first=self.saved()
        assert len(first)==1 and first[0][1:]==(k[1],k[1]) and 300<=first[0][0]<=1600,first
        assert self.state.stat().st_mode&0o777==0o600,'state file mode'
        assert [x.name for x in self.state.parent.iterdir()]==['resume'],'temporary file left behind'
        self.play('again',[1],self.longer,start=first[0][0]);again=self.saved()
        assert len(again)==1 and again[0][0]>first[0][0],(first,again)
        # The same list named relatively from another directory has the same
        # key, and Ctrl+C keeps the position as Q does.
        self.play('relative-sigint',[1],[(.6,b' '),(.2,signal.SIGINT)],start=again[0][0],
                  given=[self.paths[1].name],cwd=self.work);last=self.saved()
        assert len(last)==1 and last[0][0]>again[0][0],(again,last)

    def lists(self):
        k=self.keys;self.write(self.row(700,1,1))
        # A later heard file of a list, reopened through an equivalent playlist.
        self.play('list',[0,1],[(.01,b' '),(.2,b'n'),(.1,b' '),(1,b' '),(.2,b'q')],heard=1);rows=self.saved()
        assert [x[1:] for x in rows]==[(k[0],k[1]),(k[1],k[1])] and rows[1][0]==700,rows
        playlist=self.work/'resume.m3u8'
        playlist.write_text(self.paths[0].name+'\n'+self.paths[1].name+'\n','utf-8')
        self.play('playlist',[0,1],self.longer,start=rows[0][0],heard=1,given=[playlist]);rows=self.saved()
        assert [x[1:] for x in rows]==[(k[0],k[1]),(k[1],k[1])],rows
        # --start wins, and Q still keeps the new position.
        self.play('start-wins',[1],self.brief,start=2000,options=['--start','2']);rows=self.saved()
        assert [x[1:] for x in rows]==[(k[1],k[1]),(k[0],k[1])] and 2000<=rows[0][0]<=2200,rows
        # A heard file missing from the new list starts from the first file.
        self.play('missing',[0],self.brief);rows=self.saved()
        assert rows[0][1:]==(k[0],k[0]) and len(rows)==2,rows

    def endings(self):
        k=self.keys;other=self.row(1234,0,1)
        # Playing to the end forgets only that list.
        self.write(other);self.play('finished',[2],[])
        assert self.saved()==[(1234,k[0],k[1])],self.saved()
        self.write(self.row(10,2,2),other);self.play('forgets',[2],[],start=10)
        assert self.saved()==[(1234,k[0],k[1])],self.saved()
        # Malformed lines are dropped and 256 are kept, newest first.
        crafted=[f'{i}\t/lists/{i}\t/files/{i}.wav' for i in range(300)]
        self.write('junk','12\tkey only','\t\t',*crafted)
        self.play('bounded',[1],self.brief);rows=self.saved()
        assert rows[0][1]==k[1] and [f'{a}\t{b}\t{c}' for a,b,c in rows[1:]]==crafted[:255],len(rows)

    def unusable(self):
        # Unusable state files neither block startup nor stop playback.
        self.state.parent.mkdir(parents=True);os.mkfifo(self.state);self.play('fifo',[1],self.brief)
        assert self.state.is_file() and len(self.saved())==1,'the FIFO was not replaced'
        with self.state.open('wb') as f:f.truncate(16*1024*1024+1)
        self.play('oversized',[1],self.brief);assert len(self.saved())==1
        before=self.state.read_bytes()
        for options in (['--check'],['--tags'],['--chapters']):
            result=subprocess.run([self.binary,*options,'--resume',self.paths[0]],stdout=subprocess.PIPE,
                                  env=dict(os.environ,HOME=str(self.home)))
            assert result.returncode==2 and b'Usage:' in result.stdout,(options,result)
        # Without --resume nothing is read or written.
        self.records.append(terminal(self.binary,self.observer,self.work,'resume-off',[self.paths[1]],
            ['--rate','48000'],self.brief,self.references[1],home=self.home))
        assert self.state.read_bytes()==before,'playback without --resume changed the state'

    def run(self):
        getattr(self,self.group)();return self.records


def main():
    p=argparse.ArgumentParser(description=__doc__)
    p.add_argument('--binary-directory',type=Path,default=ROOT/'build/macos')
    p.add_argument('--skip-build',action='store_true')
    args=p.parse_args();out=args.binary_directory.resolve()
    if sys.platform!='darwin':p.error('native macOS required')
    if not args.skip_build:run([sys.executable,ROOT/'tools/build-mac.py','--output',out])
    library=out/'liblamp-test.dylib'
    objects=[x for x in sorted((out/'obj').glob('*.o')) if x.name not in ('mac_cli.o','mac_ui.o')]
    run(['xcrun','clang','-arch','arm64','-dynamiclib',*objects,*MAC_FRAMEWORKS,'-o',library])
    work=out/'navigation-playback';work.mkdir(exist_ok=True)
    metadata=work/'chapters.txt'
    metadata.write_text(';FFMETADATA1\n'+''.join(f'[CHAPTER]\nTIMEBASE=1/1000\nSTART={start}\nEND={end}\ntitle=Chapter {i}\n'
                        for i,(start,end) in enumerate([(0,5000),(5000,10000),(10000,14000)])))
    paths=[];references=[];outputs=[]
    for i,(name,rate,duration,codec) in enumerate([('first.wav',48000,5.5,'pcm_s16le'),
                                                ('second.mka',22050,14,'flac'),('last.wav',48000,.05,'pcm_s24le')]):
        path=work/name
        metadata_args=['-i',metadata,'-map_metadata','1'] if i==1 else []
        run(['ffmpeg','-v','error','-y','-f','lavfi','-i',f'anoisesrc=r={rate}:d={duration}:seed={i+18}:a=0.02',
             *metadata_args,'-ac','2','-c:a',codec,path]);paths.append(path)
        target=path.with_suffix('.f32');target.unlink(missing_ok=True)
        run([out/'lamp-cli','--decode','--rate','48000',path,target]);outputs.append(target);references.append(target.read_bytes())
    observer=work/'observer.dylib'
    run(['xcrun','clang','-arch','arm64','-O2','-dynamiclib',ROOT/'tests/mac-queue-observer.c','-framework','AudioToolbox','-o',observer])
    driver=work/'navigation-playback'
    run(['xcrun','clang','-arch','arm64','-O2',ROOT/'tests/mac-navigation-playback.c',library,observer,'-o',driver])
    backend=json.loads(run([driver,*paths,*outputs],env=dict(os.environ,DYLD_INSERT_LIBRARIES=str(observer)),timeout=30))
    print('Core Audio navigation passed',flush=True)
    pause=(.01,b' ');quit=(.1,b'q')
    cases=[('next-previous',[],[pause,(.15,b'n'),(.1,b'p'),(.1,b'>'),quit],references[1]),
           ('previous-restart',['--start','4'],[pause,(.15,b'P'),quit],references[0]),
           ('seek-right',[],[pause,(.15,b'n'),(.1,b'\x1b'),(.02,b'['),(.02,b'C'),quit],references[1][240000*8:]),
           ('seek-left',[],[pause,(.15,b'n'),(.1,b'\x1b[C'),(.1,b'\x1b[D'),quit],references[1]),
           ('seek-up',[],[pause,(.15,b'n'),(.1,b'\x1b[A'),quit],references[2]),
           ('seek-down',[],[pause,(.15,b'n'),(.1,b'\x1b[C'),(.1,b'\x1bOB'),quit],references[1]),
           ('home',[],[pause,(.15,b'n'),(.1,b'\x1b[C'),(.1,b'\x1bOH'),quit],references[1]),
           ('chapters',[],[pause,(.15,b'n'),(.1,b']'),(.1,b']'),(.1,b'['),quit],references[1][240000*8:]),
           ('next-at-end',[],[pause,(.15,b'n'),(.1,b'n'),(.1,b'n')],b'')]
    cli=out/'lamp-cli'
    def key_case(case):
        name,options,actions,reference=case
        record=terminal(cli,observer,work,name,paths,['--rate','48000',*options],actions,reference)
        print(name+': passed',flush=True);return record
    # Cases compare content, not timing, and Core Audio mixes several clients.
    with ThreadPoolExecutor(4) as pool:
        groups=[pool.submit(Resume(g,cli,observer,work,paths,references).run)
                for g in ('positions','lists','endings','unusable')]
        records=list(pool.map(key_case,cases))
        resumed=[x for g in groups for x in g.result()]
    records.append(terminal(cli,observer,work,'late-repeat',paths[2:],[],[(.01,b'r'),(.5,b'R')],references[2],repeat=True))
    report=dict(result='passed',platform=platform.platform(),backend=backend,terminal=records,resume=resumed,
                binary_sha256=hashlib.sha256((out/'lamp-cli').read_bytes()).hexdigest(),
                library_sha256=hashlib.sha256(library.read_bytes()).hexdigest(),
                scope='Real default Core Audio and pseudo-terminal keys. Observer compares submitted float PCM; it does not measure physical output or transition latency.')
    (out/'macos-navigation-verification.json').write_text(json.dumps(report,indent=2)+'\n')
    print(json.dumps(report))


if __name__=='__main__':main()
