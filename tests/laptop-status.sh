#!/usr/bin/env bash
# Host-side tests for the laptop's status bar line, against a fake /sys and a fake `iw`.
set -uo pipefail
cd "$(dirname "$0")/.."
source tests/lib.sh

STATUS="$PWD/files/laptop/usr/libexec/indeos-remote/status"
t=$(mktemp -d); trap 'rm -rf "$t"' EXIT

# fake <dir> <battery status> <capacity> <iw link output>
fake() {
  local r="$1" s="$1/sys/class"
  mkdir -p "$s/power_supply/BAT0" "$s/net/wlp0s20f3/wireless" "$r/bin"
  echo Battery >"$s/power_supply/BAT0/type"; echo "$2" >"$s/power_supply/BAT0/status"; echo "$3" >"$s/power_supply/BAT0/capacity"
  printf '#!/bin/sh\n[ "$*" = "dev wlp0s20f3 link" ] || exit 1\ncat <<"X"\n%s\nX\n' "$4" >"$r/bin/iw"; chmod +x "$r/bin/iw"
}
line() { SYS_ROOT="$1/sys" PATH="$1/bin:$PATH" NOW_EPOCH=1796317320 TZ=UTC "$STATUS" --once; }

fake "$t/a" Discharging 83 $'Connected to 00:11:22:33:44:55 (on wlp0s20f3)\n\tSSID: Excitel_Byte\n\tsignal: -55 dBm'
[[ "$(line "$t/a")" == "Wi-Fi Excitel_Byte 90%  ·  Battery 83%  ·  Thu 03 Dec 17:02" ]] && ok "connected, on battery" || fail "connected: $(line "$t/a")"

fake "$t/b" Charging 41 'Not connected.'
[[ "$(line "$t/b")" == "Wi-Fi off  ·  Battery 41% charging  ·  Thu 03 Dec 17:02" ]] && ok "disconnected, charging" || fail "disconnected: $(line "$t/b")"

fake "$t/c" Full 100 $'Connected to x (on wlp0s20f3)\n\tSSID: Cafe Wi-Fi\n\tsignal: -95 dBm'
[[ "$(line "$t/c")" == "Wi-Fi Cafe Wi-Fi 10%  ·  Battery 100% full  ·  Thu 03 Dec 17:02" ]] && ok "SSID with spaces, weak signal, full" || fail "full: $(line "$t/c")"

r="$t/d"; mkdir -p "$r/sys/class" "$r/bin"
[[ "$(SYS_ROOT="$r/sys" PATH="$r/bin:$PATH" NOW_EPOCH=1796317320 TZ=UTC "$STATUS" --once)" == "Wi-Fi off  ·  Battery ?  ·  Thu 03 Dec 17:02" ]] \
  && ok "no battery, no wifi card" || fail "nothing: $(SYS_ROOT="$r/sys" NOW_EPOCH=1796317320 TZ=UTC "$STATUS" --once)"

finish
