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

check_base
check_desktop
finish
