#!/usr/bin/env python3
"""
HarmonyOS NEXT Project Integrity & Multi-Version (5 / 6 / 7) Static Auditor
Validates:
1. All JSON/JSON5 configs across root + profiles/harmonyos{5,6,7}
2. main_pages.json <-> actual .ets page files parity
3. Media/string/color resource references in app.json5 & module.json5
4. NAPI symbol parity between entry/src/main/cpp/types/libgalengine/index.d.ts and napi_init.cpp
5. Strict ArkTS hygiene (no forbidden `: any` / `as any` in .ets files)
6. HarmonyOS 5 / 6 / 7 SDK version ordering rule (compatible <= target <= compile)
"""
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent


def load_json5(path: Path) -> dict:
    text = path.read_text(encoding="utf-8")
    # Strip // comments and trailing commas for strict json.loads validation
    text = re.sub(r"//[^\n]*", "", text)
    text = re.sub(r",\s*([}\]])", r"\1", text)
    return json.loads(text)


def extract_api_num(sdk_str: str) -> int:
    m = re.search(r"\((\d+)\)", sdk_str)
    if m:
        return int(m.group(1))
    # HarmonyOS 7.0 API notation e.g. "26.0.0"
    m2 = re.match(r"^(\d+)", sdk_str.strip())
    return int(m2.group(1)) if m2 else 0


def main() -> None:
    print("=== HarmonyGalSteam HarmonyOS NEXT 5/6/7 Integrity Audit ===")
    errors: list[str] = []

    # 1. Validate configs & SDK version ordering across root + all 3 profiles
    config_files = [
        ROOT / "build-profile.json5",
        ROOT / "hvigor/hvigor-config.json5",
        ROOT / "oh-package.json5",
        ROOT / "AppScope/app.json5",
        ROOT / "entry/build-profile.json5",
        ROOT / "entry/oh-package.json5",
        ROOT / "entry/src/main/module.json5",
        ROOT / "entry/src/main/resources/base/profile/main_pages.json",
        ROOT / "profiles/harmonyos5/build-profile.json5",
        ROOT / "profiles/harmonyos6/build-profile.json5",
        ROOT / "profiles/harmonyos7/build-profile.json5",
    ]
    for profile in ("harmonyos5", "harmonyos6", "harmonyos7"):
        for name in ("hvigor-config.json5", "oh-package.json5"):
            config_files.append(ROOT / "profiles" / profile / name)
    for cfg in config_files:
        try:
            data = load_json5(cfg)
            if cfg.name == "build-profile.json5" and "app" in data:
                for prod in data["app"].get("products", []):
                    compat = extract_api_num(prod.get("compatibleSdkVersion", "12"))
                    target = extract_api_num(prod.get("targetSdkVersion", prod.get("compatibleSdkVersion", "12")))
                    comp_sdk = extract_api_num(prod.get("compileSdkVersion", prod.get("targetSdkVersion", "26")))
                    if not (compat <= target <= comp_sdk):
                        errors.append(f"Invalid SDK order in {cfg}: compat={compat}, target={target}, compile={comp_sdk}")
        except Exception as exc:
            errors.append(f"Invalid JSON5 in {cfg}: {exc}")
    print("  [CHECK] Root + HarmonyOS 5/6/7 JSON5 configs & SDK ordering verified")

    # 2. Verify main_pages.json <-> .ets files
    pages_cfg = load_json5(ROOT / "entry/src/main/resources/base/profile/main_pages.json")
    for page in pages_cfg.get("src", []):
        ets_file = ROOT / "entry/src/main/ets" / f"{page}.ets"
        if not ets_file.exists():
            errors.append(f"Missing ArkTS page declared in main_pages.json: {ets_file}")
    print(f"  [CHECK] Verified {len(pages_cfg.get('src', []))} declared ArkTS pages exist")

    # 3. Verify media icons exist
    for media_file in [
        ROOT / "AppScope/resources/base/media/app_icon.png",
        ROOT / "entry/src/main/resources/base/media/icon.png",
        ROOT / "entry/src/main/resources/base/media/startIcon.png",
    ]:
        if not media_file.exists() or media_file.stat().st_size < 100:
            errors.append(f"Missing or empty PNG resource: {media_file}")
    print("  [CHECK] Verified HarmonyOS PNG icon resources")

    # 4. Verify NAPI symbol parity (index.d.ts <-> napi_init.cpp)
    dts_text = (ROOT / "entry/src/main/cpp/types/libgalengine/index.d.ts").read_text(encoding="utf-8")
    cpp_text = (ROOT / "entry/src/main/cpp/napi_init.cpp").read_text(encoding="utf-8")
    dts_syms = set(re.findall(r"export\s+const\s+(\w+)\s*:", dts_text))
    cpp_syms = set(re.findall(r'\{\s*"(\w+)"\s*,\s*nullptr\s*,', cpp_text))
    if not dts_syms or dts_syms != cpp_syms:
        errors.append(f"NAPI symbol mismatch! Only in d.ts: {dts_syms - cpp_syms}; Only in cpp: {cpp_syms - dts_syms}")
    print(f"  [CHECK] Verified 100% NAPI symbol parity ({len(dts_syms)} native functions)")

    # 5. Strict ArkTS hygiene check across all .ets files
    ets_files = list((ROOT / "entry/src/main/ets").rglob("*.ets"))
    for ef in ets_files:
        txt = ef.read_text(encoding="utf-8")
        if re.search(r":\s*any\b|\bas\s+any\b", txt):
            errors.append(f"Forbidden 'any' type in strict ArkTS file: {ef.relative_to(ROOT)}")
    print(f"  [CHECK] Audited {len(ets_files)} ArkTS files for strict typing hygiene")

    if errors:
        print("\n[AUDIT FAILED]")
        for e in errors:
            print(f"  - {e}")
        sys.exit(1)

    print("\nStatic checks passed. Device build and signing are separate checks.")


if __name__ == "__main__":
    main()
