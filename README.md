# bastion &nbsp; [![bluebuild build badge](https://github.com/indegrowl/indeos/actions/workflows/build.yml/badge.svg)](https://github.com/indegrowl/indeos/actions/workflows/build.yml)

`bastion` is the image for my always-on desktop: [Bazzite](https://bazzite.gg) (AMD) with Hyprland instead of KDE. It games (mostly streamed to my phone with Steam Remote Play or Sunshine/Moonlight), works as a dev box I reach over SSH via Tailscale, and will host the arr stack in Podman. It boots straight into Hyprland through greetd, never sleeps, and only lets passwords into SSH from Tailscale.

Design: [`docs/superpowers/specs/2026-10-24-bastion-image-design.md`](docs/superpowers/specs/2026-10-24-bastion-image-design.md). The recipe is [`recipes/bastion.yml`](recipes/bastion.yml), with one module file per area in [`recipes/modules/`](recipes/modules/).

The laptop runs a second image, `indeos` (see [Laptop](#laptop-indeos) below).

## Installation

1. Boot the stock Bazzite installer ISO (KDE, AMD) and install to the system NVMe (`nvme1n1`). That wipes the old system. Leave the 2TB data drive (`nvme0n1`) alone.
2. Create the user `indegrowl` (UID 1000, so files on the data drive keep their owner).
3. Rebase to the unsigned image first, so the signing keys and policies get installed:
   ```
   rpm-ostree rebase ostree-unverified-registry:ghcr.io/indegrowl/bastion:latest
   systemctl reboot
   ```
4. Then rebase to the signed image:
   ```
   rpm-ostree rebase ostree-image-signed:docker://ghcr.io/indegrowl/bastion:latest
   systemctl reboot
   ```

`latest` always points at the newest build. Bazzite's update service downloads and stages new builds automatically, and **never reboots on its own**. Updates apply on your next reboot.

## First boot

Do these in order, at the local keyboard:

1. `sudo tailscale up` (and log in). SSH only works over Tailscale, so remote access starts here.
2. Don't add a laptop key to `~/.ssh/authorized_keys`: the laptop logs in with your password over Tailscale, so a stolen laptop can't get in. (Bastion's own public key goes on the laptop instead; see below.)
3. Install Claude Code for your user. It isn't in the image, which is public.
4. Dotfiles: chezmoi already cloned `github.com/indegrowl/dotfiles` into `~/.local/share/chezmoi` (`chezmoi cd` takes you there). To be able to push, switch the remote to SSH: `chezmoi git -- remote set-url origin git@github.com:indegrowl/dotfiles.git`. Run `chezmoi update` yourself whenever you want; nothing updates automatically.
5. Streaming: set up the headless gamescope session for Steam Remote Play and Sunshine, and pair Moonlight. Sunshine's web UI is reachable over Tailscale only. The resulting user services belong in the dotfiles.

`/home` is a symlink to `/var/home`. New shells that start in your home folder switch to `~`, so the prompt doesn't show `/var/home/indegrowl`.

The data drive mounts at `/mnt/data`. If it's missing, boot carries on without it.

## Laptop (`indeos`)

`indeos` is the image for my laptop: a minimal, power-efficient thin client for reaching bastion when I'm away from home. It's built from [`recipes/indeos-remote.yml`](recipes/indeos-remote.yml) on Fedora's bare `fedora-bootc` base, with only Sway, foot, Wi-Fi, Tailscale and mosh. There's no audio, Bluetooth, login screen or disk encryption. It boots straight into Sway, logged in as `indegrowl`. Design: [`docs/superpowers/specs/2026-12-03-laptop-thin-client-design.md`](docs/superpowers/specs/2026-12-03-laptop-thin-client-design.md).

### Installation

From any Fedora Atomic install, rebase (unsigned first, then signed):

```
sudo rpm-ostree rebase ostree-unverified-registry:ghcr.io/indegrowl/indeos:latest
systemctl reboot
sudo rpm-ostree rebase ostree-image-signed:docker://ghcr.io/indegrowl/indeos:latest
systemctl reboot
```

Updates are downloaded and staged daily while it's plugged in, and apply at the next reboot. It never reboots on its own.

### First boot

1. `nmtui` to join Wi-Fi.
2. `sudo tailscale up`, and log in.
3. Put bastion's public key in `~/.ssh/authorized_keys`, so bastion can get in when you turn on remote access.

### Daily use

- `bastion`: `mosh bastion -- zellij attach --create main`. It asks for bastion's password. The session survives Wi-Fi drops and suspend, but bastion ends it after 10 minutes without contact. Reconnecting then asks for the password again, and zellij still has your sessions.
- `remote-access on|off|status`: lets bastion SSH into the laptop, over Tailscale only, with keys only. It's off at every boot.
- `battery-log on|off|status|report`: a CSV line every minute in `/var/log/battery/battery.csv` (battery draw, CPU/GPU watts, screen, Wi-Fi, Tailscale, top processes, suspend and resume). `report` saves a one-shot `powertop` HTML report in the same folder.
- Power: TLP's low-power settings on battery, the screen turns off after 5 minutes idle, the laptop suspends after 15 (not while remote access is on), and closing the lid always suspends.

### If it's lost or stolen

Anyone holding it can use it: there's no password and no encryption. It holds no key bastion accepts, so they can't get a shell on bastion without the password. But it is still logged into Tailscale, and bastion trusts all Tailscale traffic. **Remove it from Tailscale straight away.** A mosh session that's already open stays usable for up to 10 minutes after the laptop last had contact.

## Development

```bash
cargo install --locked blue-build   # bluebuild CLI
bash tests/recipe.sh                # recipe expands, repo layout is right
bash tests/dotfiles-repo.sh         # dotfiles repo applies cleanly
bash tests/build.sh                 # build localhost/bastion:latest with podman
bash tests/build.sh recipes/indeos-remote.yml && bash tests/laptop-image.sh  # the laptop image
bash tests/battery-log.sh           # battery sampler against a fake /sys
bash tests/laptop-status.sh         # laptop status bar line against a fake /sys
SLOW=1 bash tests/image.sh          # checks inside the built image (SLOW=1 adds the build123d check)
```

## Verification

These images are signed with [Sigstore](https://www.sigstore.dev/)'s [cosign](https://github.com/sigstore/cosign). You can verify the signature by downloading the `cosign.pub` file from this repo and running the following command:

```bash
cosign verify --key cosign.pub ghcr.io/indegrowl/bastion
```
