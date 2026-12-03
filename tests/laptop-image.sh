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

check_base
check_desktop
check_power
finish
