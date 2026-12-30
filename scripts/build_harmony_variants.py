#!/usr/bin/env python3
"""
HarmonyGalSteam Multi-Version Builder & Profile Switcher
Supports HarmonyOS 5.0 (Mainstream API 12-15), HarmonyOS 6.0 (API 20), and HarmonyOS 7.0 (API 26.0.0).
"""
import argparse
import os
import shutil
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROFILES = {
    "harmonyos5": {
        "zip_name": "HarmonyGalSteam-HarmonyOS5-API12-15.zip",
        "label": "HarmonyOS 5.0 Mainstream (API 12-15)",
        "version_suffix": "5.0"
    },
    "harmonyos6": {
        "zip_name": "HarmonyGalSteam-HarmonyOS6-API20.zip",
        "label": "HarmonyOS 6.0 (API 20)",
        "version_suffix": "6.0"
    },
    "harmonyos7": {
        "zip_name": "HarmonyGalSteam-HarmonyOS7-API26.zip",
        "label": "HarmonyOS 7.0 (API 26.0.0)",
        "version_suffix": "7.0"
    }
}

EXCLUDE_DIRS = {".git", "dist", "node_modules", "__pycache__", ".hvigor", "build", "oh_modules",
                ".idea", ".cxx", ".venv", ".ssh"}
EXCLUDE_SUFFIXES = {".p12", ".p7b", ".cer", ".csr", ".jks", ".keystore", ".key", ".pem",
                    ".pfx", ".hap", ".app", ".hsp", ".har", ".pyc"}
EXCLUDE_FILES = {"local.properties", ".ds_store", "thumbs.db", ".npmrc", ".ohpmrc", ".git"}


def apply_profile_to_dir(profile_name: str, target_root: Path) -> None:
    prof_dir = ROOT / "profiles" / profile_name
    if not prof_dir.exists():
        raise FileNotFoundError(f"Unknown profile: {profile_name}")
    shutil.copyfile(prof_dir / "build-profile.json5", target_root / "build-profile.json5")
    shutil.copyfile(prof_dir / "hvigor-config.json5", target_root / "hvigor" / "hvigor-config.json5")
    shutil.copyfile(prof_dir / "oh-package.json5", target_root / "oh-package.json5")


def build_variant_zips(output_dir: Path) -> list[Path]:
    output_dir.mkdir(parents=True, exist_ok=True)
    created: list[Path] = []
    for prof_name, meta in PROFILES.items():
        zip_path = output_dir / meta["zip_name"]
        prof_dir = ROOT / "profiles" / prof_name
        overrides = {
            "build-profile.json5": (prof_dir / "build-profile.json5").read_bytes(),
            "hvigor/hvigor-config.json5": (prof_dir / "hvigor-config.json5").read_bytes(),
            "oh-package.json5": (prof_dir / "oh-package.json5").read_bytes(),
        }

        with zipfile.ZipFile(zip_path, "w", compression=zipfile.ZIP_DEFLATED, compresslevel=9) as zf:
            for dirpath, dirnames, filenames in os.walk(ROOT):
                dirnames[:] = sorted(d for d in dirnames if d not in EXCLUDE_DIRS
                                     and not (Path(dirpath) / d).is_symlink()
                                     and Path(dirpath) / d != output_dir)
                for fname in sorted(filenames):
                    abs_path = Path(dirpath) / fname
                    if (abs_path.is_symlink() or fname.lower() in EXCLUDE_FILES
                            or fname.lower().startswith(".env") or abs_path.suffix.lower() in EXCLUDE_SUFFIXES):
                        continue
                    rel_posix = abs_path.relative_to(ROOT).as_posix()
                    arc_name = f"HarmonyGalSteam-{prof_name}/{rel_posix}"
                    if rel_posix in overrides:
                        zf.writestr(arc_name, overrides[rel_posix])
                    else:
                        zf.write(abs_path, arc_name)
        created.append(zip_path)
        print(f"[OK] Built {meta['label']} -> {zip_path} ({zip_path.stat().st_size:,} bytes)")
    return created


def main() -> None:
    parser = argparse.ArgumentParser(description="HarmonyGalSteam Multi-Version Profile Manager")
    parser.add_argument("--switch", choices=list(PROFILES.keys()), help="Switch active project root to a HarmonyOS version profile")
    parser.add_argument("--pack-all", action="store_true", help="Generate standalone HarmonyOS 5, 6, and 7 release ZIPs in dist/")
    args = parser.parse_args()

    if args.switch:
        apply_profile_to_dir(args.switch, ROOT)
        print(f"[OK] Switched active project root to {PROFILES[args.switch]['label']}")
    if args.pack_all:
        build_variant_zips(ROOT / "dist")
    if not args.switch and not args.pack_all:
        parser.print_help()


if __name__ == "__main__":
    main()
