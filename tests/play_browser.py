"""Exercise the packed release in a local, offline Chrome profile on the CI host."""
from pathlib import Path
from tempfile import TemporaryDirectory
from zipfile import ZipFile
from subprocess import run
import shutil
import sys

def check():
    chrome=shutil.which('google-chrome') or shutil.which('chromium')
    if not chrome:
        sys.exit('Chrome not installed')
    with TemporaryDirectory() as tmp:
        root=Path(tmp)
        with ZipFile('games/tide-1.zip') as z:
            z.extractall(root)
        page=root/'tide/index.html'
        harness=Path('tests/play_tide.js').read_text()
        with page.open('a') as f:
            f.write('<script>'+harness+"""
            window.addEventListener('load',()=>{
              if (!Array.from(document.images).every(i=>i.naturalWidth>0)) throw Error('missing scene');
              exercise(window);
              document.body.dataset.result='passed';
            });</script>""")
        out=run([chrome,'--headless','--disable-gpu','--disable-background-networking',
                 '--host-resolver-rules=MAP * ~NOTFOUND','--window-size=844,390',
                 '--user-data-dir='+str(root/'profile'),'--dump-dom',page.as_uri()],
                capture_output=True,timeout=45,text=True)
        if 'data-result="passed"' not in out.stdout:
            sys.exit(out.stderr[-900:]+'\nOffline browser harness did not finish')
        print('PASS Chrome offline: both SVG assets, four endings, undo and save/load')
if __name__=='__main__':check()
