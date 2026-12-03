#!/usr/bin/env bash
# Build a recipe locally (default recipes/bastion.yml) and tag it localhost/<name>:latest.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p "$HOME/.cache/bluebuild"
bluebuild build -B podman --tempdir "$HOME/.cache/bluebuild" "${1:-recipes/bastion.yml}"
