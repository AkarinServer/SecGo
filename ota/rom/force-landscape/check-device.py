"""Read-only HST-D1 smoke check. Run once for each position of the actual tile."""
import argparse
import re
import subprocess


def check(serial, enabled):
    def shell(*args):
        return subprocess.check_output(
            ["adb", "-s", serial, "shell", *args], text=True, timeout=15
        ).strip()

    def require(ok, message):
        if not ok:
            raise SystemExit("FAIL " + message)

    require(shell("getprop", "ro.product.device") == "rk3399_hst_d1", "unexpected product")
    require(shell("getprop", "sys.boot_completed") == "1", "Android is still starting")

    def setting(key, namespace="secure"):
        return shell("settings", "get", namespace, key)

    tiles = setting("sysui_qs_tiles")
    if tiles in ("null", "default"):
        # A fresh profile may not have persisted the resource-defined default list.
        tiles = shell("dumpsys", "activity", "service", "com.android.systemui/.SystemUIService")
        require("ForceLandscapeTile" in tiles, "default panel missing landscape tile")
    else:
        require(tiles.split(",").count("force_landscape") == 1, "tile missing or duplicated")
    require(setting("secgo_landscape_tile_added") == "1", "panel migration incomplete")
    saved = setting("secgo_force_landscape")
    require(saved in (("null", "1") if enabled else ("0",)), "unexpected stored value " + saved)

    windows = shell("dumpsys", "window", "displays")
    displays = re.split(r"(?m)^\s*Display: mDisplayId=", windows)
    primary = next((part for part in displays if re.match(r"0\b", part)), windows)
    flag = "mForceLandscape=" + str(enabled).lower()
    require(flag in primary, "WindowManager does not report " + flag)
    if enabled:
        require("mFixedToUserRotation=true" in primary, "app requests not overridden")
        require("mLandscapeRotation=ROTATION_0" in primary, "unexpected natural rotation")
        require(re.search(r"mDisplayInfo=.*displayId 0\b.*real 1920 x 1080,.*rotation 0,", primary),
                "expected internal display at 1920 x 1080, rotation 0")
    print("PASS", flag, "user_rotation", setting("user_rotation", "system"),
          "accelerometer_rotation", setting("accelerometer_rotation", "system"))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("serial")
    parser.add_argument("state", choices=("on", "off"))
    args = parser.parse_args()
    check(args.serial, args.state == "on")
