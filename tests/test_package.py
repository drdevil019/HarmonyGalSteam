"""Exercise the same native streaming installer used by the HAP."""
from hashlib import sha256
from pathlib import Path
from tempfile import TemporaryDirectory
import os, shutil, subprocess, zipfile

ROOT = Path(__file__).resolve().parents[1]
CPP = ROOT/'entry/src/main/cpp'
game = ROOT/'games/tide-1.zip'

def verify():
    assert sha256(game.read_bytes()).hexdigest() in (ROOT/'entry/src/main/ets/runtime/WebPackages.ets').read_text()
    with TemporaryDirectory() as tmp:
        tmp=Path(tmp)
        cli=tmp/'install'
        (tmp/'run.cpp').write_text('#include "web_package.h"\n#include <iostream>\nint main(int argc,char** argv){std::cout << harmonygal::ExpandWebPackage(argv[1],argv[2]);}\n')
        subprocess.run(['g++','-std=c++17','-O2','-Wall','-Werror','-I',CPP,CPP/'web_package.cpp',tmp/'run.cpp','-lz','-o',cli],check=True)
        dest=tmp/'web'
        def run(src):
            if dest.exists(): shutil.rmtree(dest)
            return subprocess.check_output([cli,src,dest],text=True,timeout=8)
        assert run(game)=='tide/index.html'
        for name in (ROOT/'games/tide').rglob('*'):
            if name.is_file(): assert (dest/name.relative_to(ROOT/'games')).read_bytes()==name.read_bytes()
        z=tmp/'test.zip'
        for bad in ['../outside','dir/../../outside','/outside',r'..\outside','C:/outside','a//b','./file']:
            with zipfile.ZipFile(z,'w') as f:
                f.writestr('index.html','ok')
                f.writestr(bad,'blocked')
            assert run(z)=='!path'
            assert not (tmp/'outside').exists()
        with zipfile.ZipFile(z,'w') as f:
            sym=zipfile.ZipInfo('a/link')
            sym.external_attr=0o120777<<16
            f.writestr(sym,'/tmp')
        assert run(z)=='!format'
        with zipfile.ZipFile(z,'w') as f:
            for name in ['a/index.html','b/index.html']:f.writestr(name,'one')
        assert run(z)=='!entry'
        with zipfile.ZipFile(z,'w',compression=zipfile.ZIP_DEFLATED) as f:
            f.writestr('网页/www/index.html','打开')
            f.writestr('网页/www/art/雪.txt',b'x'*(2**20))
            f.writestr('网页/www/empty','')
        assert run(z)=='网页/www/index.html'
        assert (dest/'网页/www/art/雪.txt').read_bytes()==b'x'*(2**20)
        z.write_bytes(game.read_bytes().replace(b'<!doctype',b'<!doctypX'))
        assert run(z)=='!crc'
        z.write_bytes(game.read_bytes()[:-1])
        assert run(z)=='!zip'
        z.write_bytes(game.read_bytes().replace(b'tide/index.html',b'tide/index.htmX',1))
        assert run(z)=='!headers'
        print('Native ZIP / contents / traversal / symlink / ambiguous entry / CRC / truncation / deflate PASS')
        subprocess.run(['node','tests/run_all_tests.mjs'],cwd=ROOT,env=dict(os.environ,HGS_UNZIP=str(cli)),check=True)

if __name__=='__main__':verify()
