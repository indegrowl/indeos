#!/usr/bin/env bash
# Host-side tests for the laptop's battery sampler, run against a fake /sys and /proc.
set -uo pipefail
cd "$(dirname "$0")/.."
source tests/lib.sh

SAMPLE="$PWD/files/laptop/usr/libexec/battery-log/sample"
HEADER='time,event,status,capacity_pct,battery_w,pkg_w,core_w,uncore_w,brightness_pct,display,wifi,tailscale,top_procs'

# fake_tree <dir>: a laptop on battery, 7.5 W draw, 83 %, screen on, Wi-Fi up, Tailscale up.
fake_tree() {
  local r="$1" s="$1/sys/class"
  mkdir -p "$r/proc/sys/kernel/random"; echo boot-a >"$r/proc/sys/kernel/random/boot_id"
  mkdir -p "$s/power_supply/BAT0" "$s/power_supply/AC" "$s/backlight/intel_backlight" \
           "$s/drm/card1-eDP-1" "$s/net/wlp0s20f3/wireless" "$s/net/tailscale0" "$r/proc/101" "$r/proc/202" "$r/log"
  echo Battery >"$s/power_supply/BAT0/type"; echo Discharging >"$s/power_supply/BAT0/status"
  echo 83 >"$s/power_supply/BAT0/capacity"; echo 7500000 >"$s/power_supply/BAT0/power_now"
  echo Mains >"$s/power_supply/AC/type"; echo 0 >"$s/power_supply/AC/online"
  local z
  for z in intel-rapl:0 intel-rapl:0:0 intel-rapl:0:1; do
    mkdir -p "$s/powercap/$z"; echo 0 >"$s/powercap/$z/energy_uj"; echo 262143328850 >"$s/powercap/$z/max_energy_range_uj"
  done
  echo 300 >"$s/backlight/intel_backlight/brightness"; echo 600 >"$s/backlight/intel_backlight/max_brightness"
  echo On >"$s/drm/card1-eDP-1/dpms"
  echo up >"$s/net/wlp0s20f3/operstate"; echo unknown >"$s/net/tailscale0/operstate"
  echo '101 (sway) S 1 101 101 0 -1 4194560 0 0 0 0 100 50 0 0 20 0 1 0 1 0 0' >"$r/proc/101/stat"
  echo '202 (foot, x) S 1 202 202 0 -1 4194560 0 0 0 0 10 10 0 0 20 0 1 0 1 0 0' >"$r/proc/202/stat"
}

# run_sample <dir> [args...]: one sample against the fake tree.
run_sample() {
  local r="$1"; shift
  SYS_ROOT="$r/sys" PROC_ROOT="$r/proc" LOG_DIR="$r/log" "$SAMPLE" --once "$@"
}

field() { awk -F, -v n="$2" 'NR==L{print $n}' L="$3" "$1"; }

t=$(mktemp -d); trap 'rm -rf "$t"' EXIT

# header: a new log starts with the exact header
r="$t/header"; fake_tree "$r"; NOW_EPOCH=1000 run_sample "$r"
[[ "$(head -1 "$r/log/battery.csv")" == "$HEADER" ]] && ok "header" || fail "header: $(head -1 "$r/log/battery.csv" 2>/dev/null)"

# values: status, capacity and battery watts from power_now
line="$(sed -n 2p "$r/log/battery.csv")"
[[ "$line" == *",sample,Discharging,83,7.50,"* ]] && ok "values" || fail "values: $line"
[[ "$(field "$r/log/battery.csv" 9 2),$(field "$r/log/battery.csv" 10 2),$(field "$r/log/battery.csv" 11 2),$(field "$r/log/battery.csv" 12 2)" == "50,on,up,up" ]] \
  && ok "brightness, display, wifi, tailscale" || fail "brightness/display/wifi/tailscale: $line"

# rapl + top_procs: 10 J over 10 s on the package = 1.00 W; sway used 1.50 s of CPU
r="$t/rapl"; fake_tree "$r"; NOW_EPOCH=1000 run_sample "$r"
echo 10000000 >"$r/sys/class/powercap/intel-rapl:0/energy_uj"
echo 5000000 >"$r/sys/class/powercap/intel-rapl:0:0/energy_uj"
echo '101 (sway) S 1 101 101 0 -1 4194560 0 0 0 0 200 100 0 0 20 0 1 0 1 0 0' >"$r/proc/101/stat"
NOW_EPOCH=1010 run_sample "$r"
[[ "$(field "$r/log/battery.csv" 6 3)" == "1.00" ]] && ok "rapl package watts" || fail "rapl pkg_w: $(sed -n 3p "$r/log/battery.csv")"
[[ "$(field "$r/log/battery.csv" 7 3)" == "0.50" ]] && ok "rapl core watts" || fail "rapl core_w: $(sed -n 3p "$r/log/battery.csv")"
[[ "$(field "$r/log/battery.csv" 13 3)" == "sway:1.50" ]] && ok "top_procs" || fail "top_procs: $(sed -n 3p "$r/log/battery.csv")"

# rapl wraparound: counter wrapped past max_energy_range_uj
r="$t/wrap"; fake_tree "$r"
echo 262143328000 >"$r/sys/class/powercap/intel-rapl:0/energy_uj"; NOW_EPOCH=1000 run_sample "$r"
echo 9999150 >"$r/sys/class/powercap/intel-rapl:0/energy_uj"; NOW_EPOCH=1010 run_sample "$r"
[[ "$(field "$r/log/battery.csv" 6 3)" == "1.00" ]] && ok "rapl wraparound" || fail "rapl wraparound: $(sed -n 3p "$r/log/battery.csv")"

# reboot: RAPL counters restart at boot; a sample across a reboot must not look like a wraparound
r="$t/reboot"; fake_tree "$r"
echo 50000000000 >"$r/sys/class/powercap/intel-rapl:0/energy_uj"; NOW_EPOCH=1000 run_sample "$r"
echo boot-b >"$r/proc/sys/kernel/random/boot_id"
echo 1000000 >"$r/sys/class/powercap/intel-rapl:0/energy_uj"; NOW_EPOCH=1010 run_sample "$r"
[[ "$(field "$r/log/battery.csv" 6 3)" == "" ]] && ok "rapl across a reboot is blank" || fail "rapl across reboot: $(sed -n 3p "$r/log/battery.csv")"

# reset without reboot (some firmware resets RAPL across suspend): an impossible wattage is blanked
r="$t/reset"; fake_tree "$r"
echo 50000000000 >"$r/sys/class/powercap/intel-rapl:0/energy_uj"; NOW_EPOCH=1000 run_sample "$r"
echo 1000000 >"$r/sys/class/powercap/intel-rapl:0/energy_uj"; NOW_EPOCH=1060 run_sample "$r"
[[ "$(field "$r/log/battery.csv" 6 3)" == "" ]] && ok "impossible rapl wattage is blank" || fail "rapl reset: $(sed -n 3p "$r/log/battery.csv")"

# missing: no power_now/current_now and no powercap (Review Focus 4): still a full line, exit 0
r="$t/missing"; fake_tree "$r"
rm -f "$r/sys/class/power_supply/BAT0/power_now"; rm -rf "$r/sys/class/powercap"
if NOW_EPOCH=1000 run_sample "$r"; then ok "missing files: exit 0"; else fail "missing files: non-zero exit"; fi
line="$(sed -n 2p "$r/log/battery.csv")"
[[ "$(awk -F, '{print NF}' <<<"$line")" == 13 && "$(field "$r/log/battery.csv" 5 2)" == "" && "$(field "$r/log/battery.csv" 6 2)" == "" ]] \
  && ok "missing files: empty fields" || fail "missing files: $line"

# current_now x voltage_now when power_now is absent: 0.5 A x 12 V = 6.00 W
echo 500000 >"$r/sys/class/power_supply/BAT0/current_now"; echo 12000000 >"$r/sys/class/power_supply/BAT0/voltage_now"
NOW_EPOCH=1060 run_sample "$r"
[[ "$(field "$r/log/battery.csv" 5 3)" == "6.00" ]] && ok "current x voltage" || fail "current x voltage: $(sed -n 3p "$r/log/battery.csv")"

# event: --event suspend lands in column 2
r="$t/event"; fake_tree "$r"; NOW_EPOCH=1000 run_sample "$r" --event suspend
[[ "$(field "$r/log/battery.csv" 2 2)" == "suspend" ]] && ok "event column" || fail "event: $(sed -n 2p "$r/log/battery.csv")"

# rotate: past MAX_BYTES the log moves to battery.csv.1 and a new one starts with the header
r="$t/rotate"; fake_tree "$r"; i=0
until [[ -e "$r/log/battery.csv.1" || $i -ge 20 ]]; do MAX_BYTES=300 NOW_EPOCH=$((1000 + i)) run_sample "$r"; i=$((i + 1)); done
[[ -e "$r/log/battery.csv.1" && "$(head -1 "$r/log/battery.csv")" == "$HEADER" ]] && ok "rotate" || fail "rotate"
[[ ! -e "$r/log/battery.csv.2" ]] && ok "rotate keeps one old file" || fail "rotate kept more than one"

# loop mode: keeps sampling every INTERVAL
r="$t/loop"; fake_tree "$r"
SYS_ROOT="$r/sys" PROC_ROOT="$r/proc" LOG_DIR="$r/log" INTERVAL=1 "$SAMPLE" & pid=$!
sleep 2.5; kill "$pid" 2>/dev/null; wait "$pid" 2>/dev/null
n=$(($(wc -l <"$r/log/battery.csv") - 1))
[[ $n -ge 2 ]] && ok "loop mode samples repeatedly ($n)" || fail "loop mode wrote $n samples"

finish
