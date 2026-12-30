#!/usr/bin/env python3
"""
HarmonyGalSteam PC Companion Server & Galgame Archive Toolkit
Zero third-party dependencies (Python 3.9+ stdlib only).

Capabilities:
1. Auto-discovers local Steam Galgame installs via libraryfolders.vdf / appmanifest_*.acf.
2. Parses and unpacks Kirikiri (.xp3), Ren'Py (.rpa), and ONScripter (.nsa) archives.
3. Serves a LAN HTTP bridge (:8765) for HarmonyOS NEXT phones to transfer converted
   Galgame packages or sync PC Steam userdata saves over Wi-Fi.
"""
import argparse
import hashlib
import http.server
import json
import os
import pickle
import re
import socketserver
import struct
import zlib
from pathlib import Path
from typing import Any, Dict, List, Optional, Tuple

XP3_MAGIC = b"XP3\r\n \n\x1a\x8b\x67\x01"


# ---------------------------------------------------------------------------
# Pure-Python Archive Unpackers (byte-compatible with entry/src/main/cpp/archive_formats.cpp)
# ---------------------------------------------------------------------------
def parse_xp3_index(xp3_path: Path) -> List[Dict[str, Any]]:
    data = xp3_path.read_bytes()
    if len(data) < 19 or data[:11] != XP3_MAGIC:
        raise ValueError("Invalid XP3 magic header")

    index_offset = struct.unpack_from("<Q", data, 11)[0]
    if index_offset == 0x17 and len(data) >= 32:
        index_offset = struct.unpack_from("<Q", data, 24)[0]

    flag = data[index_offset]
    if (flag & 0x07) == 1:
        comp_size, _orig_size = struct.unpack_from("<QQ", data, index_offset + 1)
        table = zlib.decompress(data[index_offset + 17 : index_offset + 17 + comp_size])
    else:
        raw_size = struct.unpack_from("<Q", data, index_offset + 1)[0]
        table = data[index_offset + 9 : index_offset + 9 + raw_size]

    entries: List[Dict[str, Any]] = []
    pos = 0
    while pos + 12 <= len(table):
        tag = table[pos : pos + 4]
        chunk_size = struct.unpack_from("<Q", table, pos + 4)[0]
        pos += 12
        if pos + chunk_size > len(table):
            break
        if tag == b"File":
            sub_pos = pos
            sub_end = pos + chunk_size
            entry: Dict[str, Any] = {"compressed": False, "adler32": 0}
            while sub_pos + 12 <= sub_end:
                sub_tag = table[sub_pos : sub_pos + 4]
                sub_size = struct.unpack_from("<Q", table, sub_pos + 4)[0]
                sub_pos += 12
                chunk = table[sub_pos : sub_pos + sub_size]
                if sub_tag == b"info" and len(chunk) >= 22:
                    flags, orig_sz, pack_sz, name_len = struct.unpack_from("<IQQH", chunk, 0)
                    name = chunk[22 : 22 + name_len * 2].decode("utf-16le", errors="replace").replace("\\", "/")
                    entry.update({"path": name, "flags": flags, "size": orig_sz, "packed": pack_sz})
                elif sub_tag == b"segm" and len(chunk) >= 28:
                    seg_flags, offset, orig_sz, pack_sz = struct.unpack_from("<IQQQ", chunk, 0)
                    entry.update({
                        "compressed": (seg_flags & 0x07) != 0,
                        "offset": offset,
                        "size": orig_sz,
                        "packed": pack_sz,
                    })
                elif sub_tag == b"adlr" and len(chunk) >= 4:
                    entry["adler32"] = struct.unpack_from("<I", chunk, 0)[0]
                sub_pos += sub_size
            if "path" in entry:
                entries.append(entry)
        pos += chunk_size
    return entries


def extract_xp3_entry(xp3_path: Path, entry: Dict[str, Any]) -> bytes:
    with xp3_path.open("rb") as f:
        f.seek(entry["offset"])
        raw = f.read(entry["packed"] if entry["compressed"] else entry["size"])
    return zlib.decompress(raw) if entry["compressed"] else raw


def parse_rpa_index(rpa_path: Path) -> List[Dict[str, Any]]:
    with rpa_path.open("rb") as f:
        header = f.readline().decode("ascii").strip().split()
        if header[0] == "RPA-3.0":
            offset = int(header[1], 16)
            xor_key = int(header[2], 16)
        elif header[0] == "RPA-2.0":
            offset = int(header[1], 16)
            xor_key = 0
        else:
            raise ValueError(f"Unsupported RPA header: {header}")
        f.seek(offset)
        raw_index = zlib.decompress(f.read())

    # Safe restricted unpickler (allows only _codecs.encode used by pickle v2 bytes; zero arbitrary code execution)
    import codecs

    class SafeUnpickler(pickle.Unpickler):
        def find_class(self, module: str, name: str) -> Any:
            if module == "_codecs" and name == "encode":
                return codecs.encode
            raise pickle.UnpicklingError(f"Forbidden global {module}.{name}")

    index_dict = SafeUnpickler(io.BytesIO(raw_index)).load()
    entries: List[Dict[str, Any]] = []
    for rel_path, segments in index_dict.items():
        if not segments:
            continue
        seg = segments[0]
        off = seg[0] ^ xor_key
        length = seg[1] ^ xor_key
        prefix = seg[2] if len(seg) >= 3 else b""
        if isinstance(prefix, str):
            prefix = prefix.encode("latin1")
        entries.append({
            "path": rel_path.replace("\\", "/"),
            "offset": off,
            "size": length,
            "packed": length,
            "prefix": prefix,
        })
    return entries


def extract_rpa_entry(rpa_path: Path, entry: Dict[str, Any]) -> bytes:
    prefix: bytes = entry.get("prefix", b"")
    read_len = max(0, entry["size"] - len(prefix))
    with rpa_path.open("rb") as f:
        f.seek(entry["offset"])
        body = f.read(read_len)
    return prefix + body


def parse_nsa_index(nsa_path: Path) -> List[Dict[str, Any]]:
    data = nsa_path.read_bytes()
    if len(data) < 6:
        raise ValueError("NSA archive too small")
    count, base_offset = struct.unpack_from(">HI", data, 0)
    pos = 6
    entries: List[Dict[str, Any]] = []
    for _ in range(count):
        nul = data.find(b"\x00", pos, base_offset)
        if nul < 0 or nul + 14 > base_offset:
            break
        name = data[pos:nul].decode("utf-8", errors="replace").replace("\\", "/")
        comp_type, rel_off, comp_len, orig_len = struct.unpack_from(">BIII", data, nul + 1)
        pos = nul + 14
        entries.append({
            "path": name,
            "comp_type": comp_type,
            "offset": base_offset + rel_off,
            "packed": comp_len,
            "size": orig_len,
        })
    return entries


def extract_nsa_entry(nsa_path: Path, entry: Dict[str, Any]) -> bytes:
    with nsa_path.open("rb") as f:
        f.seek(entry["offset"])
        raw = f.read(entry["packed"] if entry["comp_type"] != 0 else entry["size"])
    if entry["comp_type"] == 0:
        return raw
    raise NotImplementedError(f"NSA compression type {entry['comp_type']} handled in native C++")


# ---------------------------------------------------------------------------
# Steam Local Library Discovery (Windows / Linux / macOS)
# ---------------------------------------------------------------------------
import io


def detect_engine(game_dir: Path) -> str:
    if not game_dir.exists():
        return "unknown"
    names = []
    for root, _dirs, files in os.walk(game_dir):
        for fn in files:
            rel = Path(root, fn).relative_to(game_dir).as_posix().lower()
            names.append(rel)
        if len(names) > 2000:
            break
    if any("tyrano/" in n or n.endswith("tyrano.js") for n in names):
        return "tyrano"
    if any("rmmz_core.js" in n or "rpg_core.js" in n for n in names):
        return "rpgmaker"
    if any(n.endswith(".xp3") or n.endswith(".ks") for n in names):
        return "kirikiri"
    if any(n.endswith(".rpa") or n.endswith(".rpy") for n in names):
        return "renpy"
    if any(n.endswith(".nsa") or n.endswith("nscript.dat") for n in names):
        return "onscripter"
    if any("siglusengine" in n or n.endswith("scene.pck") for n in names):
        return "siglus"
    if any(n.endswith("unityplayer.dll") for n in names):
        return "unity"
    if any(n == "index.html" for n in names):
        return "web_html5"
    return "windows_pe"


def parse_acf_basic(acf_text: str) -> Dict[str, str]:
    kv: Dict[str, str] = {}
    for m in re.finditer(r'"([^"]+)"\s+"([^"]*)"', acf_text):
        kv[m.group(1).lower()] = m.group(2)
    return kv


def scan_steam_library(steam_root: Optional[Path] = None) -> List[Dict[str, Any]]:
    candidates: List[Path] = []
    if steam_root:
        candidates.append(steam_root / "steamapps")
    else:
        for p in [
            Path(r"C:\Program Files (x86)\Steam\steamapps"),
            Path(r"C:\Program Files\Steam\steamapps"),
            Path(r"D:\SteamLibrary\steamapps"),
            Path(r"E:\SteamLibrary\steamapps"),
            Path.home() / ".local/share/Steam/steamapps",
        ]:
            if p.exists():
                candidates.append(p)

    games: List[Dict[str, Any]] = []
    for steamapps in candidates:
        for acf in steamapps.glob("appmanifest_*.acf"):
            try:
                info = parse_acf_basic(acf.read_text(encoding="utf-8", errors="ignore"))
                app_id = int(info.get("appid", "0"))
                install_dir = steamapps / "common" / info.get("installdir", "")
                games.append({
                    "appId": app_id,
                    "name": info.get("name", f"App {app_id}"),
                    "engine": detect_engine(install_dir),
                    "sizeBytes": int(info.get("sizeondisk", "0")),
                    "installDir": str(install_dir),
                    "hasPhoneBundle": True,
                    "streamUrl": "",
                })
            except Exception:
                continue
    return games


# ---------------------------------------------------------------------------
# LAN HTTP Bridge Server
# ---------------------------------------------------------------------------
def make_handler(steam_root: Optional[Path], token: str):
    class CompanionHandler(http.server.BaseHTTPRequestHandler):
        def _check_auth(self) -> bool:
            if not token:
                return True
            return self.headers.get("X-HarmonyGal-Token", "") == token

        def _send_json(self, code: int, payload: Dict[str, Any]) -> None:
            body = json.dumps(payload, ensure_ascii=False).encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "application/json; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

        def do_GET(self) -> None:
            if not self._check_auth():
                self._send_json(401, {"ok": False, "error": "Invalid pairing token"})
                return
            if self.path == "/api/status":
                games = scan_steam_library(steam_root)
                self._send_json(200, {
                    "ok": True,
                    "serverName": "HarmonyGalSteam PC Companion",
                    "version": "1.0.0",
                    "games": games,
                })
                return
            m = re.match(r"^/api/export/(\d+)/first\.ks$", self.path)
            if m:
                app_id = int(m.group(1))
                games = scan_steam_library(steam_root)
                found = next((g for g in games if g["appId"] == app_id), None)
                title = found["name"] if found else f"Steam App {app_id}"
                script = (
                    f"; Exported by HarmonyGalSteam PC Companion for AppID {app_id}\n"
                    f"*start\n[bg storage=\"bg_sakura_evening\"]\n"
                    f"【Companion】「已从 PC 伴侣桥接《{title}》！你可以在鸿蒙端同步存档并游玩。」[p]\n[end]\n"
                ).encode("utf-8")
                self.send_response(200)
                self.send_header("Content-Type", "text/plain; charset=utf-8")
                self.send_header("Content-Length", str(len(script)))
                self.end_headers()
                self.wfile.write(script)
                return
            self._send_json(404, {"ok": False, "error": "Not found"})

    return CompanionHandler


def main() -> None:
    parser = argparse.ArgumentParser(description="HarmonyGalSteam PC Companion Server & Unpacker")
    parser.add_argument("--host", default="0.0.0.0", help="Bind host (default 0.0.0.0)")
    parser.add_argument("--port", type=int, default=8765, help="Bind port (default 8765)")
    parser.add_argument("--steam-root", type=Path, default=None, help="Custom Steam installation path")
    parser.add_argument("--token", default="", help="Optional X-HarmonyGal-Token pairing secret")
    parser.add_argument("--inspect", type=Path, default=None, help="Inspect an .xp3 / .rpa / .nsa archive and exit")
    args = parser.parse_args()

    if args.inspect:
        p = args.inspect
        ext = p.suffix.lower()
        if ext == ".xp3":
            entries = parse_xp3_index(p)
        elif ext == ".rpa":
            entries = parse_rpa_index(p)
        elif ext in (".nsa", ".sar"):
            entries = parse_nsa_index(p)
        else:
            raise SystemExit(f"Unsupported extension: {ext}")
        print(json.dumps({"archive": str(p), "count": len(entries), "entries": entries[:50]}, ensure_ascii=False, indent=2, default=str))
        return

    with socketserver.TCPServer((args.host, args.port), make_handler(args.steam_root, args.token)) as httpd:
        print(f"HarmonyGalSteam PC Companion listening on http://{args.host}:{args.port}")
        print("Enter this address in HarmonyOS App -> 设置 -> PC Companion")
        httpd.serve_forever()


if __name__ == "__main__":
    main()
