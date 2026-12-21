#!/usr/bin/env bash
# Safe, idempotent, ZERO-WIPE Android 10 runtime optimization script for HST-D1 (RK3399).
# Usage: bash ota/rom/hst-d1-apply-runtime.sh <ADB_SERIAL>
#   or:  ADB_SERIAL=<SERIAL> bash ota/rom/hst-d1-apply-runtime.sh
set -euo pipefail

SERIAL="${1:-${ADB_SERIAL:-}}"
if [ -z "$SERIAL" ]; then
  echo "Error: ADB serial is required. Usage: bash $0 <ADB_SERIAL>" >&2
  exit 1
fi
ADB=(adb -s "$SERIAL")

echo "==> Checking device $SERIAL"
"${ADB[@]}" get-state >/dev/null

echo "==> 1. Adding SecGo + WeChat + Alipay to Android 10 Doze power-save whitelist"
for pkg in com.secgo.kiosk com.secgo.supervisor com.tencent.mm com.eg.android.AlipayGphone; do
  if "${ADB[@]}" shell pm path "$pkg" >/dev/null 2>&1; then
    "${ADB[@]}" shell dumpsys deviceidle whitelist +"$pkg" || true
    "${ADB[@]}" shell am set-standby-bucket "$pkg" active || true
    echo "    Whitelisted & set active bucket: $pkg"
  else
    echo "    Skipped (not installed): $pkg"
  fi
done

echo "==> 2. Applying HST-D1 kiosk display, USB-scanner IME, HOME launcher, and Wi-Fi stability settings"
"${ADB[@]}" shell settings put global stay_on_while_plugged_in 3
"${ADB[@]}" shell settings put global wifi_sleep_policy 2
"${ADB[@]}" shell settings put secure show_ime_with_hard_keyboard 1
"${ADB[@]}" shell logcat -G 256K || true
"${ADB[@]}" shell locksettings set-disabled true || true
"${ADB[@]}" shell wm dismiss-keyguard || true
"${ADB[@]}" shell cmd package set-home-activity com.secgo.kiosk/.MainActivity || true

echo "==> 3. Running safe eMMC TRIM (fstrim)"
"${ADB[@]}" shell sm fstrim || true

echo "==> 4. Verification snapshot"
"${ADB[@]}" shell "echo '--- Doze Whitelist ---'; dumpsys deviceidle whitelist | grep -E 'secgo|tencent|Alipay' || true"
"${ADB[@]}" shell "echo '--- Settings ---'; echo lockscreen_disabled=\$(locksettings get-disabled 2>/dev/null); echo wifi_sleep_policy=\$(settings get global wifi_sleep_policy); echo stay_on_while_plugged_in=\$(settings get global stay_on_while_plugged_in); echo show_ime_with_hard_keyboard=\$(settings get secure show_ime_with_hard_keyboard)"
"${ADB[@]}" shell "echo '--- Storage (/data) ---'; df -h /data"
"${ADB[@]}" shell "echo '--- Memory & ZRAM ---'; free -m"
echo "==> Done (zero data wiped)."
