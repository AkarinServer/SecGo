#!/usr/bin/env python3
"""Generate or update ota-manifest.json for SecGo Kiosk, Supervisor, and RK3399 System OTA."""

import argparse
import datetime
import hashlib
import json
import os
from pathlib import Path


def sha256_file(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            chunk = f.read(65536)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def build_app_entry(
    package_name: str,
    apk_path: Path,
    version_name: str,
    version_code: int,
    urls: list[str],
    release_notes: str = "",
    auto_update: bool = True,
) -> dict:
    return {
        "packageName": package_name,
        "versionName": version_name,
        "versionCode": int(version_code),
        "sha256": sha256_file(apk_path),
        "sizeBytes": apk_path.stat().st_size,
        "urls": [u for u in urls if u],
        "releaseNotes": release_notes,
        "autoUpdate": auto_update,
    }


def build_system_entry(
    zip_path: Path,
    rom_version: str,
    incremental: str,
    target_device: str,
    urls: list[str],
    release_notes: str = "",
    min_battery_percent: int = 40,
    require_charging: bool = True,
    auto_download: bool = True,
) -> dict:
    return {
        "romVersion": rom_version,
        "incremental": incremental,
        "targetDevice": target_device,
        "sha256": sha256_file(zip_path),
        "sizeBytes": zip_path.stat().st_size,
        "urls": [u for u in urls if u],
        "minBatteryPercent": int(min_battery_percent),
        "requireCharging": bool(require_charging),
        "releaseNotes": release_notes,
        "autoDownload": bool(auto_download),
        # Semi-automatic safety invariant: never auto-install system OTA
        "autoInstall": False,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description="Generate SecGo OTA manifest JSON")
    parser.add_argument("--output", required=True, help="Output path for ota-manifest.json")
    parser.add_argument("--base", help="Existing manifest JSON to merge into (optional)")
    parser.add_argument("--channel", default="stable")

    parser.add_argument("--kiosk-apk")
    parser.add_argument("--kiosk-version-name")
    parser.add_argument("--kiosk-version-code", type=int)
    parser.add_argument("--kiosk-url", action="append", default=[])
    parser.add_argument("--kiosk-notes", default="")

    parser.add_argument("--supervisor-apk")
    parser.add_argument("--supervisor-version-name")
    parser.add_argument("--supervisor-version-code", type=int)
    parser.add_argument("--supervisor-url", action="append", default=[])
    parser.add_argument("--supervisor-notes", default="")

    parser.add_argument("--system-zip")
    parser.add_argument("--system-rom-version")
    parser.add_argument("--system-incremental")
    parser.add_argument("--system-device", default="rk3399_hst_d1")
    parser.add_argument("--system-url", action="append", default=[])
    parser.add_argument("--system-notes", default="")
    parser.add_argument("--system-min-battery", type=int, default=40)

    args = parser.parse_args()

    manifest = {
        "schemaVersion": 1,
        "generatedAt": datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
        "channel": args.channel,
    }

    if args.base and os.path.exists(args.base):
        with open(args.base, "r", encoding="utf-8") as f:
            base_data = json.load(f)
            if isinstance(base_data, dict):
                manifest.update(base_data)
                manifest["generatedAt"] = datetime.datetime.now(datetime.timezone.utc).strftime(
                    "%Y-%m-%dT%H:%M:%SZ"
                )
                manifest["channel"] = args.channel

    if args.kiosk_apk:
        manifest["kiosk"] = build_app_entry(
            package_name="com.secgo.kiosk",
            apk_path=Path(args.kiosk_apk),
            version_name=args.kiosk_version_name or "0.0.0",
            version_code=args.kiosk_version_code or 1,
            urls=args.kiosk_url,
            release_notes=args.kiosk_notes,
        )

    if args.supervisor_apk:
        manifest["supervisor"] = build_app_entry(
            package_name="com.secgo.supervisor",
            apk_path=Path(args.supervisor_apk),
            version_name=args.supervisor_version_name or "0.0.0",
            version_code=args.supervisor_version_code or 1,
            urls=args.supervisor_url,
            release_notes=args.supervisor_notes,
        )

    if args.system_zip:
        manifest["system"] = build_system_entry(
            zip_path=Path(args.system_zip),
            rom_version=args.system_rom_version or args.system_incremental or "unknown",
            incremental=args.system_incremental or args.system_rom_version or "unknown",
            target_device=args.system_device,
            urls=args.system_url,
            release_notes=args.system_notes,
            min_battery_percent=args.system_min_battery,
        )

    out_path = Path(args.output)
    out_path.parent.mkdir(parents=True, exist_ok=True)
    with out_path.open("w", encoding="utf-8") as f:
        json.dump(manifest, f, ensure_ascii=False, indent=2)
        f.write("\n")


if __name__ == "__main__":
    main()
