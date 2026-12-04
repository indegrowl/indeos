#!/usr/bin/env bash
# Runtime checks inside a built laptop (indeos) image. Usage: IMAGE=<ref> tests/laptop-image.sh
set -uo pipefail
cd "$(dirname "$0")/.."
IMAGE="${IMAGE:-localhost/indeos:latest}"
source tests/lib.sh

podman image exists "$IMAGE" || { echo "image $IMAGE not found; run tests/build.sh recipes/indeos-remote.yml"; exit 1; }

check_base() {
  assert_grep '^ID=fedora$' /usr/lib/os-release
  check "bootc base" "command -v bootc"
  check "no bastion files leaked" "! test -e /usr/lib/systemd/system/bastion-hostname.service && ! test -e /etc/ssh/sshd_config.d/10-bastion.conf"
}

check_desktop() {
  assert_pkg sway swayidle foot mesa-dri-drivers jetbrains-mono-fonts adwaita-mono-fonts brightnessctl NetworkManager NetworkManager-wifi \
             NetworkManager-tui iwlwifi-mvm-firmware intel-gpu-firmware tailscale mosh openssh-clients openssh-server sudo procps-ng
  assert_no_pkg pipewire pulseaudio bluez cups avahi ModemManager flatpak udisks2 sddm greetd power-profiles-daemon tuned
  # No password on this laptop, so no screen locker (swayidle only blanks the screen)
  assert_no_pkg swaylock
  check "no sway config starts swaylock" "! grep -rqsE '^[^#]*swaylock' /etc/sway /usr/share/sway"
  assert_enabled NetworkManager.service
  assert_enabled tailscaled.service
  assert_grep '--autologin indegrowl' '/usr/lib/systemd/system/getty@tty1.service.d/autologin.conf'
  check "tty1 login execs sway" "grep -q 'exec sway' /etc/profile.d/zz-indeos-remote.sh && grep -q '/dev/tty1' /etc/profile.d/zz-indeos-remote.sh"
  check "bastion alias" "grep -qF \"alias bastion='mosh bastion -- zellij attach --create main'\" /etc/profile.d/zz-indeos-remote.sh"
  check "profile snippet sorts after lang.sh, so sway gets LANG" "[ \"\$(ls /etc/profile.d/*.sh | tail -1)\" = /etc/profile.d/zz-indeos-remote.sh ] && ! test -e /etc/profile.d/indeos-remote.sh"
  # tty1 belongs to agetty's autologin, not kmscon (review #1)
  assert_no_pkg kmscon
  assert_enabled getty@tty1.service
  check "autovt is not kmscon" "! readlink -f /etc/systemd/system/autovt@.service 2>/dev/null | grep -q kmscon"
  check "no kmsconvt wants links" "! ls /etc/systemd/system/*.wants 2>/dev/null | grep -q kmsconvt"
  # mosh needs a real UTF-8 locale; the laptop's locale.conf says en_US.UTF-8 (review #2)
  assert_pkg glibc-langpack-en
  assert_grep '^LANG=en_US.UTF-8$' /etc/locale.conf
  check "mosh-client accepts en_US.UTF-8" "! LANG=en_US.UTF-8 MOSH_KEY=AAAAAAAAAAAAAAAAAAAAAA timeout 2 mosh-client 127.0.0.1 60001 </dev/null 2>&1 | grep -qi 'UTF-8'"
  assert_grep '^set \$term foot$' /etc/sway/config
  # Sway opens a terminal, draws no window decorations, and the bar shows only Wi-Fi, battery and time
  local sw=/etc/sway/config.d/10-indeos-remote.conf
  assert_grep '^exec \$term$' $sw
  assert_grep '^default_border none$' $sw
  assert_grep '^default_floating_border none$' $sw
  assert_grep '^bar bar-0 status_command /usr/libexec/indeos-remote/status$' $sw
  assert_grep '^output \* scale 2$' $sw
  assert_grep '^font=Adwaita Mono:size=14.5$' /etc/xdg/foot/foot.ini
  check "status script runs" "test -x /usr/libexec/indeos-remote/status && /usr/libexec/indeos-remote/status --once | grep -q 'Battery'"
  check "sudoers valid and passwordless for wheel" "visudo -cf /etc/sudoers.d/indeos-remote && grep -qx '%wheel ALL=(ALL) NOPASSWD: ALL' /etc/sudoers.d/indeos-remote"
}

check_power() {
  local sw=/etc/sway/config.d/10-indeos-remote.conf
  assert_pkg tlp
  assert_enabled tlp.service
  assert_masked systemd-rfkill.service
  assert_masked systemd-rfkill.socket
  local t=/etc/tlp.d/10-indeos-remote.conf kv
  for kv in CPU_ENERGY_PERF_POLICY_ON_BAT=power CPU_BOOST_ON_BAT=0 PLATFORM_PROFILE_ON_BAT=low-power \
            WIFI_PWR_ON_BAT=on USB_AUTOSUSPEND=1 'DEVICES_TO_DISABLE_ON_STARTUP="bluetooth wwan"' RUNTIME_PM_ON_BAT=auto PCIE_ASPM_ON_BAT=powersupersave; do
    assert_grep "^$kv\$" $t
  done
  # Join backslash-continued lines so the swayidle command reads as one line
  local join="sed -e ':a' -e '/\\\\\$/N; s/\\\\\\n//; ta' $sw | grep -E '^exec swayidle'"
  check "swayidle: screen off at 300s" "$join | grep -q 'timeout 300 '"
  check "swayidle: idle-suspend at 900s" "$join | grep -q 'timeout 900 /usr/libexec/indeos-remote/idle-suspend'"
  check "swayidle: activity cancels a waiting idle-suspend" "$join | grep -q \"resume 'pkill -f /usr/libexec/indeos-remote/idle-suspend'\""
  # Stub systemctl/pgrep: systemctl logs its args; sshd counts as active while $d/active exists
  local stub='d=$(mktemp -d); printf "#!/bin/sh\necho \"\$*\" >>%s/log\n[ \"\$1\" != is-active ] || [ -e %s/active ]\n" "$d" "$d" >"$d/systemctl"; printf "#!/bin/sh\nexit 1\n" >"$d/pgrep"; chmod +x "$d/systemctl" "$d/pgrep"; touch "$d/log"'
  check "idle-suspend waits while sshd is active (Review Focus 5)" \
    "$stub; touch \$d/active; IDLE_POLL=1 PATH=\$d:\$PATH timeout 3 /usr/libexec/indeos-remote/idle-suspend; ! grep -qx suspend \$d/log"
  check "idle-suspend suspends once remote access ends (review #6)" \
    "$stub; touch \$d/active; (sleep 1; rm \$d/active) & IDLE_POLL=1 PATH=\$d:\$PATH timeout 5 /usr/libexec/indeos-remote/idle-suspend; grep -qx suspend \$d/log"
  check "idle-suspend waits while an SSH session outlives sshd (review #6)" \
    "$stub; printf '#!/bin/sh\n[ \"\$*\" = \"-x sshd-session\" ]\n' >\$d/pgrep; IDLE_POLL=1 PATH=\$d:\$PATH timeout 3 /usr/libexec/indeos-remote/idle-suspend; ! grep -qx suspend \$d/log"
  check "idle-suspend suspends when sshd is inactive" \
    "$stub; IDLE_POLL=1 PATH=\$d:\$PATH timeout 3 /usr/libexec/indeos-remote/idle-suspend; grep -qx suspend \$d/log"
  check "no logind override of lid switch" \
    "! grep -rqsE '^HandleLidSwitch=(ignore|lock)' /etc/systemd/logind.conf /etc/systemd/logind.conf.d /usr/lib/systemd/logind.conf.d"
  assert_masked bootc-fetch-apply-updates.timer
  assert_enabled indeos-remote-update.timer
  assert_grep '^ExecStart=/usr/bin/bootc upgrade$' /usr/lib/systemd/system/indeos-remote-update.service
}

check_access() {
  local sshT='ssh-keygen -A >/dev/null 2>&1; sshd -T -C user=indegrowl,host=x,addr=100.101.1.2'
  assert_pkg firewalld
  assert_enabled firewalld.service
  # Off at boot, and nothing pulls it in (Review Focus 2)
  check "sshd not enabled" "! systemctl is-enabled sshd.service 2>/dev/null | grep -qx enabled"
  check "nothing enabled wants sshd" "! ls /etc/systemd/system/*.wants /usr/lib/systemd/system/*.wants 2>/dev/null | grep -q '^sshd\\.'"
  check "sshd: no password auth"        "$sshT | grep -qix 'passwordauthentication no'"
  check "sshd: no keyboard-interactive" "$sshT | grep -qix 'kbdinteractiveauthentication no'"
  check "sshd: no root login"           "$sshT | grep -qix 'permitrootlogin no'"
  # Only Tailscale reaches SSH (Review Focus 1)
  check "default zone is drop" "[ \"\$(firewall-offline-cmd --get-default-zone)\" = drop ]"
  check "tailscale0 in laptop-tailscale" "firewall-offline-cmd --zone=laptop-tailscale --list-interfaces | grep -qw tailscale0"
  check "laptop-tailscale allows exactly ssh" "[ \"\$(firewall-offline-cmd --zone=laptop-tailscale --list-services)\" = ssh ]"
  check "laptop-tailscale opens no ports" "[ -z \"\$(firewall-offline-cmd --zone=laptop-tailscale --list-ports)\" ]"
  check "drop zone opens nothing" "[ -z \"\$(firewall-offline-cmd --zone=drop --list-services)\" ] && [ -z \"\$(firewall-offline-cmd --zone=drop --list-ports)\" ]"
  # A leftover enable link (e.g. from the rebase) can't start sshd at boot: /run is empty then (review #3)
  assert_grep '^ConditionPathExists=/run/indeos-remote-access$' /usr/lib/systemd/system/sshd.service.d/10-manual-only.conf
  check "sshd unit carries the /run condition" "systemctl cat sshd.service | grep -qx 'ConditionPathExists=/run/indeos-remote-access'"
  # Default zone back to drop at boot, even if a rebase kept an old firewalld.conf (review #4)
  assert_enabled laptop-firewall-zone.service
  check "boot unit resets a drifted default zone to drop before firewalld" \
    "firewall-offline-cmd --set-default-zone=FedoraWorkstation >/dev/null 2>&1 || firewall-offline-cmd --set-default-zone=public >/dev/null;
     /usr/libexec/laptop-firewall-zone && [ \"\$(firewall-offline-cmd --get-default-zone)\" = drop ] &&
     grep -qx 'Before=firewalld.service' /usr/lib/systemd/system/laptop-firewall-zone.service"
  check "remote-access rejects bad args" "/usr/bin/remote-access bogus; [ \$? -eq 2 ]"
  check "remote-access never enables sshd" "! grep -qw enable /usr/bin/remote-access"
  # Stub sudo+systemctl: on/off/status drive sshd start/stop/is-active
  local stub='d=$(mktemp -d); printf "#!/bin/sh\nexec \"\$@\"\n" >"$d/sudo"; printf "#!/bin/sh\necho \"\$*\" >>%s/log\n[ \"\$1\" != is-active ] || [ -e %s/active ]\n" "$d" "$d" >"$d/systemctl"; chmod +x "$d/sudo" "$d/systemctl"; touch "$d/log"'
  check "remote-access on starts sshd" \
    "$stub; rm -f /run/indeos-remote-access; PATH=\$d:\$PATH /usr/bin/remote-access on | grep -qx 'remote access: on' && grep -qx 'start sshd.service' \$d/log && test -e /run/indeos-remote-access"
  check "remote-access off stops sshd" \
    "$stub; touch /run/indeos-remote-access; PATH=\$d:\$PATH /usr/bin/remote-access off | grep -qx 'remote access: off' && grep -qx 'stop sshd.service' \$d/log && ! test -e /run/indeos-remote-access"
  check "remote-access status reports on" \
    "$stub; touch \$d/active; PATH=\$d:\$PATH /usr/bin/remote-access status | grep -qx 'remote access: on'"
  check "remote-access status reports off" \
    "$stub; PATH=\$d:\$PATH /usr/bin/remote-access status | grep -qx 'remote access: off'"
}

check_battery_log() {
  assert_pkg powertop
  assert_enabled battery-log.service
  assert_grep '^ExecStart=/usr/libexec/battery-log/sample$' /usr/lib/systemd/system/battery-log.service
  assert_grep '^d /var/log/battery 0755 root root' /usr/lib/tmpfiles.d/battery-log.conf
  check "sampler executable" "test -x /usr/libexec/battery-log/sample"
  check "sleep hook executable" "test -x /usr/lib/systemd/system-sleep/battery-log"
  check "sleep hook logs suspend and resume" \
    "grep -q -- '--event suspend' /usr/lib/systemd/system-sleep/battery-log && grep -q -- '--event resume' /usr/lib/systemd/system-sleep/battery-log"
  check "battery-log rejects bad args" "/usr/bin/battery-log bogus; [ \$? -eq 2 ]"
  local stub='d=$(mktemp -d); printf "#!/bin/sh\nexec \"\$@\"\n" >"$d/sudo"; printf "#!/bin/sh\necho \"\$*\" >>%s/log\n[ \"\$1\" != is-active ] || [ -e %s/active ]\n" "$d" "$d" >"$d/systemctl"; chmod +x "$d/sudo" "$d/systemctl"; touch "$d/log"'
  check "battery-log off disables the sampler" \
    "$stub; PATH=\$d:\$PATH /usr/bin/battery-log off | grep -qx 'battery log: off' && grep -qx 'disable --now battery-log.service' \$d/log"
  check "battery-log on enables the sampler" \
    "$stub; PATH=\$d:\$PATH /usr/bin/battery-log on | grep -qx 'battery log: on' && grep -qx 'enable --now battery-log.service' \$d/log"
  check "battery-log status" "$stub; PATH=\$d:\$PATH /usr/bin/battery-log status | grep -qx 'battery log: off'"
}

check_base
check_desktop
check_power
check_access
check_battery_log
finish
