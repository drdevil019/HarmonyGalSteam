"""Build the exact multi-file, offline edition served from the repository."""
import hashlib
from pathlib import Path
from zipfile import ZipFile, ZipInfo, ZIP_STORED

root = Path(__file__).resolve().parents[1] / 'games'
out = root / 'tide-1.zip'
with ZipFile(out, 'w', compression=ZIP_STORED) as archive:
    for path in sorted((root / 'tide').rglob('*')):
        if path.is_file():
            archive.writestr(ZipInfo(path.relative_to(root).as_posix()), path.read_bytes())
print(hashlib.sha256(out.read_bytes()).hexdigest())
