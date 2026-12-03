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

check_base
finish
