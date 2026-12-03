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
  assert_pkg sway swayidle foot mesa-dri-drivers jetbrains-mono-fonts NetworkManager NetworkManager-wifi \
             NetworkManager-tui iwlwifi-mvm-firmware intel-gpu-firmware tailscale mosh openssh-clients openssh-server sudo
  assert_no_pkg pipewire pulseaudio bluez cups avahi ModemManager flatpak udisks2 sddm greetd power-profiles-daemon tuned
  # No password on this laptop, so no screen locker (swayidle only blanks the screen)
  assert_no_pkg swaylock
  check "no sway config starts swaylock" "! grep -rqsE '^[^#]*swaylock' /etc/sway /usr/share/sway"
  assert_enabled NetworkManager.service
  assert_enabled tailscaled.service
  assert_grep '--autologin indegrowl' '/usr/lib/systemd/system/getty@tty1.service.d/autologin.conf'
  check "tty1 login execs sway" "grep -q 'exec sway' /etc/profile.d/indeos-remote.sh && grep -q '/dev/tty1' /etc/profile.d/indeos-remote.sh"
  check "bastion alias" "grep -qF \"alias bastion='mosh bastion -- zellij attach --create main'\" /etc/profile.d/indeos-remote.sh"
  assert_grep '^set \$term foot$' /etc/sway/config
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
            WIFI_PWR_ON_BAT=on USB_AUTOSUSPEND=1 RUNTIME_PM_ON_BAT=auto PCIE_ASPM_ON_BAT=powersupersave; do
    assert_grep "^$kv\$" $t
  done
  # Join backslash-continued lines so the swayidle command reads as one line
  local join="sed -e ':a' -e '/\\\\\$/N; s/\\\\\\n//; ta' $sw | grep -E '^exec swayidle'"
  check "swayidle: screen off at 300s" "$join | grep -q 'timeout 300 '"
  check "swayidle: idle-suspend at 900s" "$join | grep -q 'timeout 900 /usr/libexec/indeos-remote/idle-suspend'"
  # Stub systemctl: logs its args; "is-active" answers as told by $ACTIVE
  local stub='d=$(mktemp -d); printf "#!/bin/sh\necho \"\$*\" >>%s/log\n[ \"\$1\" != is-active ] || [ \"\$ACTIVE\" = 1 ]\n" "$d" >"$d/systemctl"; chmod +x "$d/systemctl"; touch "$d/log"'
  check "idle-suspend skips while sshd is active (Review Focus 5)" \
    "$stub; ACTIVE=1 PATH=\$d:\$PATH /usr/libexec/indeos-remote/idle-suspend && grep -q is-active \$d/log && ! grep -qx suspend \$d/log"
  check "idle-suspend suspends when sshd is inactive" \
    "$stub; ACTIVE=0 PATH=\$d:\$PATH /usr/libexec/indeos-remote/idle-suspend; grep -qx suspend \$d/log"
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
  check "remote-access rejects bad args" "/usr/bin/remote-access bogus; [ \$? -eq 2 ]"
  check "remote-access never enables sshd" "! grep -qw enable /usr/bin/remote-access"
  # Stub sudo+systemctl: on/off/status drive sshd start/stop/is-active
  local stub='d=$(mktemp -d); printf "#!/bin/sh\nexec \"\$@\"\n" >"$d/sudo"; printf "#!/bin/sh\necho \"\$*\" >>%s/log\n[ \"\$1\" != is-active ] || [ -e %s/active ]\n" "$d" "$d" >"$d/systemctl"; chmod +x "$d/sudo" "$d/systemctl"; touch "$d/log"'
  check "remote-access on starts sshd" \
    "$stub; PATH=\$d:\$PATH /usr/bin/remote-access on | grep -qx 'remote access: on' && grep -qx 'start sshd.service' \$d/log"
  check "remote-access off stops sshd" \
    "$stub; PATH=\$d:\$PATH /usr/bin/remote-access off | grep -qx 'remote access: off' && grep -qx 'stop sshd.service' \$d/log"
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
