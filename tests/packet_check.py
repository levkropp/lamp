"""What the VP9 and AV1 checker suites share: a bit writer and the oracle."""
import json
import struct
import subprocess
from lamp_test import MACOS, ROOT, WINDOWS, compile_c, mac_library, native_object, out_dir

IRAP, IDR, DISPOSABLE = 1, 2, 16


class Bits:
    def __init__(self):
        self.text = ''

    def u(self, value, width):
        assert 0 <= value < 1 << width, (value, width)
        self.text += format(value, f'0{width}b') if width else ''
        return self

    def data(self, tail=b'', stop=False):
        text = self.text+('1' if stop else '')
        text += '0'*(-len(text) % 8)
        return bytes(int(text[i:i+8], 2) for i in range(0, len(text), 8))+tail


class Oracle:
    def __init__(self, name, defines=()):
        self.out = out_dir()
        if MACOS:
            mac_library(self.out)
        self.work = self.out/name
        self.work.mkdir(parents=True, exist_ok=True)
        self.binary = self.work/(name+'-oracle'+('.exe' if WINDOWS else ''))
        self.object = native_object(self.out, name)
        compile_c(self.binary, [ROOT/'tests/packet-check-oracle.c'], objects=[self.object], defines=defines)

    def run(self, name, config, packets, mode='--check'):
        path = self.work/(name+'.bin')
        path.write_bytes(struct.pack('<I', len(config))+config+b''.join(struct.pack('<I', len(p))+p for p in packets))
        r = subprocess.run([str(self.binary), str(path), mode], capture_output=True, timeout=120,
                           **({'creationflags': subprocess.CREATE_NO_WINDOW} if WINDOWS else {}))
        assert r.returncode == 0, (name, r.returncode, r.stderr[-300:])
        return json.loads(r.stdout)
