#!/usr/bin/env python3
"""
Binary Format Verification Tests for HarmonyGalSteam
Generates real binary Kirikiri .xp3, Ren'Py RPA-3.0, and ONScripter .nsa archives,
then verifies header layouts, compression, XOR obfuscation, and byte-exact extraction.
"""
import os
import pickle
import struct
import sys
import tempfile
import zlib
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "companion"))
import harmony_gal_companion as comp


def build_real_xp3(path: Path, files: dict[str, bytes]) -> None:
    payload = bytearray()
    index_table = bytearray()
    data_start = 19  # 11-byte magic + 8-byte index offset

    for name, content in files.items():
        comp_bytes = zlib.compress(content)
        offset = data_start + len(payload)
        payload.extend(comp_bytes)

        name_u16 = name.encode("utf-16le")
        info_chunk = struct.pack("<IQQH", 0, len(content), len(comp_bytes), len(name)) + name_u16
        segm_chunk = struct.pack("<IQQQ", 1, offset, len(content), len(comp_bytes))
        adlr_chunk = struct.pack("<I", zlib.adler32(content) & 0xFFFFFFFF)

        file_body = (
            b"info" + struct.pack("<Q", len(info_chunk)) + info_chunk
            + b"segm" + struct.pack("<Q", len(segm_chunk)) + segm_chunk
            + b"adlr" + struct.pack("<Q", len(adlr_chunk)) + adlr_chunk
        )
        index_table.extend(b"File" + struct.pack("<Q", len(file_body)) + file_body)

    comp_index = zlib.compress(bytes(index_table))
    index_offset = data_start + len(payload)
    header = comp.XP3_MAGIC + struct.pack("<Q", index_offset)
    index_section = bytes([1]) + struct.pack("<QQ", len(comp_index), len(index_table)) + comp_index
    path.write_bytes(header + bytes(payload) + index_section)


def build_real_rpa3(path: Path, files: dict[str, bytes], xor_key: int = 0x42424242) -> None:
    placeholder_hdr = f"RPA-3.0 {'0'*16} {xor_key:08x}\n".encode("ascii")
    body = bytearray()
    index: dict[str, list[tuple[int, int, bytes]]] = {}
    for name, content in files.items():
        prefix = b"Made with Ren'Py."
        off = len(placeholder_hdr) + len(body)
        body.extend(content)
        full_len = len(prefix) + len(content)
        index[name] = [(off ^ xor_key, full_len ^ xor_key, prefix)]
    index_offset = len(placeholder_hdr) + len(body)
    comp_index = zlib.compress(pickle.dumps(index, protocol=2))
    real_hdr = f"RPA-3.0 {index_offset:016x} {xor_key:08x}\n".encode("ascii")
    assert len(real_hdr) == len(placeholder_hdr)
    path.write_bytes(real_hdr + bytes(body) + comp_index)


def build_real_nsa(path: Path, files: dict[str, bytes]) -> None:
    toc = bytearray()
    blob = bytearray()
    for name, content in files.items():
        rel_off = len(blob)
        blob.extend(content)
        toc.extend(name.encode("utf-8") + b"\x00")
        toc.extend(struct.pack(">BIII", 0, rel_off, len(content), len(content)))
    base_offset = 6 + len(toc)
    header = struct.pack(">HI", len(files), base_offset)
    path.write_bytes(header + bytes(toc) + bytes(blob))


def run_tests() -> None:
    print("=== HarmonyGalSteam Binary Archive & Companion Tests ===")
    with tempfile.TemporaryDirectory() as td:
        td_path = Path(td)

        # 1. Kirikiri XP3
        xp3_path = td_path / "data.xp3"
        xp3_files = {
            "scenario/first.ks": "【千恋】「鸿蒙XP3原生解包成功！」[p]\n".encode("utf-8"),
            "config/meta.json": b'{"engine":"kirikiri","cloud":true}',
        }
        build_real_xp3(xp3_path, xp3_files)
        xp3_idx = comp.parse_xp3_index(xp3_path)
        assert len(xp3_idx) == 2
        for e in xp3_idx:
            extracted = comp.extract_xp3_entry(xp3_path, e)
            assert extracted == xp3_files[e["path"]]
            assert e["adler32"] == (zlib.adler32(extracted) & 0xFFFFFFFF)
        print("  [PASS] Kirikiri2/Z (.xp3) binary archive parse + zlib extract + Adler-32 checksum")

        # 2. Ren'Py RPA-3.0
        rpa_path = td_path / "scripts.rpa"
        rpa_files = {"game/script.rpy": b'label start:\n    "HarmonyOS RenPy Ready"\n'}
        build_real_rpa3(rpa_path, rpa_files)
        rpa_idx = comp.parse_rpa_index(rpa_path)
        assert len(rpa_idx) == 1
        extracted_rpa = comp.extract_rpa_entry(rpa_path, rpa_idx[0])
        assert extracted_rpa == b"Made with Ren'Py." + rpa_files["game/script.rpy"]
        print("  [PASS] Ren'Py (RPA-3.0) binary archive XOR + zlib + safe pickle extract")

        # 3. ONScripter NSA
        nsa_path = td_path / "arc.nsa"
        nsa_files = {"0.txt": b'*define\nbg "sky.jpg"\nHello ONScripter\\'}
        build_real_nsa(nsa_path, nsa_files)
        nsa_idx = comp.parse_nsa_index(nsa_path)
        assert len(nsa_idx) == 1
        assert comp.extract_nsa_entry(nsa_path, nsa_idx[0]) == nsa_files["0.txt"]
        print("  [PASS] ONScripter (.nsa) binary archive TOC + extract")

        # 4. Steam ACF discovery & engine detection
        mock_steam = td_path / "Steam"
        game_dir = mock_steam / "steamapps" / "common" / "SenrenBanka"
        game_dir.mkdir(parents=True)
        (game_dir / "data.xp3").write_bytes(xp3_path.read_bytes())
        (mock_steam / "steamapps" / "appmanifest_1144400.acf").write_text(
            '"AppState"\n{\n  "appid" "1144400"\n  "name" "Senren*Banka"\n  "installdir" "SenrenBanka"\n  "SizeOnDisk" "3145728000"\n}\n',
            encoding="utf-8",
        )
        discovered = comp.scan_steam_library(mock_steam)
        assert len(discovered) == 1
        assert discovered[0]["appId"] == 1144400
        assert discovered[0]["engine"] == "kirikiri"
        print("  [PASS] PC Companion Steam appmanifest_*.acf discovery + engine classification")

    print("\nAll 4 binary archive & companion test suites passed!")


if __name__ == "__main__":
    run_tests()
