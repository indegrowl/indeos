# indeos-remote — laptop thin-client image design

Date: 2026-12-03
Repo: `github.com/indegrowl/indeos` (BlueBuild)

## Intent

The owner's laptop (Xiaomi Mi NoteBook Ultra: Intel i7-11370H, Iris Xe, Intel AX201 Wi-Fi, 512 GB NVMe, 15 GB RAM; LAN address 192.168.1.7 at home) becomes the machine they use to reach **bastion** when they're away from home. All real work (dev, Claude Code, agents) happens on bastion. The laptop's only job is a terminal: **Sway + foot, then `mosh` over Tailscale into bastion, where zellij keeps the sessions**.

Above everything else it must be **very power efficient**. The owner wants "the very bare minimum": Wi-Fi and enough to SSH. No audio, no Bluetooth.

It currently runs stock Fedora Sway Atomic 45 (`fedora/45/x86_64/sericea`), which carries many services the owner will never use (sddm, ModemManager, avahi, bluetooth, bolt, rtkit, udisks2…).

## Goals

- A minimal, signed BlueBuild image for the laptop, declared in this repo and built in CI alongside bastion.
- Boots with no disk passphrase and no login prompt straight into Sway, with foot as the terminal.
- Wi-Fi via NetworkManager; Tailscale for reaching bastion from anywhere.
- `mosh` + `ssh` clients to reach bastion.
- Low power: CPU capped, low-power profile, device power saving, idle screen blanking, suspend on lid close.
- Claude (running on bastion) can SSH into the laptop, **but only after the owner switches that on by hand**.
- A battery logger that records where the power goes, kept on for the tuning period and switchable off with one command.
- Bastion: reaching it from the laptop needs the bastion password; once connected, mosh stays connected through drops and suspends; after **10 minutes without contact** the mosh session ends and reconnecting needs the password again.

## Non-goals

- Audio, Bluetooth, printing, Flatpak, mDNS, modem support, a display manager / greeter, a bar, notifications, a file manager, a browser.
- Doing any development locally on the laptop.
- Disk encryption or a login password on the laptop (owner's decision).
- Tailscale ACLs restricting what the laptop can reach on the tailnet (owner accepted this gap; see Risks).
- Theming/dotfiles beyond a working default Sway config.
- **Running entirely from RAM with no disk writes.** The owner wants this *later*, as a separate project. Nothing here should make it harder: keep state the laptop needs (Wi-Fi networks, Tailscale identity, logs) in well-known places so a later RAM-only design can decide what to persist.

## Anti-goals

- Any private key on the laptop that bastion accepts. A stolen laptop must not get a shell on bastion without the password.
- The laptop's SSH server being reachable unless the owner turned it on during this boot.
- The laptop's SSH server being reachable from anything other than Tailscale.
- The laptop rebooting on its own for updates.
- Background services that wake the CPU for features the owner doesn't use.

## Constraints

- BlueBuild, GitHub Actions (`.github/workflows/build.yml` already lists `indeos-remote.yml` in its matrix), cosign-signed (keep the `signing` module).
- The image is public: no secrets or keys in it.
- The owner's user is `indegrowl` (UID 1000), created at install time.
- `files/system/` is currently copied wholesale into bastion by `modules/desktop.yml` and holds bastion-only files (hostname service, firewall zones, sshd config). The laptop image must not pick these up.

---

## Approaches considered

1. **Stock Fedora Sway Atomic + `rpm-ostree install` tweaks by hand.** Fastest, but the setup lives only on the laptop and is lost on reinstall. Rejected.
2. **New image on the Sway Atomic base, stripping services.** Reproducible, but starts from a full desktop and removes things; audio, Bluetooth etc. come back as the base changes.
3. **New image on a bare Fedora bootable base, adding only Sway, foot and networking. (Chosen.)** Leanest possible, reproducible like bastion. Once the owner ruled out audio and Bluetooth, nothing from the desktop base was worth keeping.

---

## 1. Image and base

- **Recipe:** rework the existing `recipes/indeos-remote.yml` (currently an empty shell on `ublue-os/sway-atomic-main` with `name: indeos`); keep its filename so the CI matrix is unchanged, and **rename the image to `indeos-remote`**, so it publishes `ghcr.io/indegrowl/indeos-remote`. Nothing tracks the old `ghcr.io/indegrowl/indeos` (checked 2026-12-03: bastion tracks `bastion`, the laptop runs stock Fedora), so it's safe to let it stop updating. *(Claude's call.)*
- **Base:** `quay.io/fedora/fedora-bootc`, Fedora 45 (matching what the laptop runs). *(Builder: confirm BlueBuild builds cleanly on this base. If it can't, fall back to approach 2 using `quay.io/fedora-ostree-desktops/sway-atomic` and remove packages; tell the owner.)*
- **Files:** the laptop's config files go in their own directory (e.g. `files/remote/`), not `files/system/`, so bastion-only files never reach it. *(Builder's call on name.)*
- **Modules:** do not reuse bastion's module files wholesale (they pull in Hyprland, dev tools, gaming…). Write laptop-specific modules (e.g. `recipes/modules/remote-laptop.yml`, or inline in the recipe). *(Builder's call.)*
- Declare every package the laptop depends on explicitly, as bastion does.

## 2. What's installed

- **Display:** `sway`, `swayidle`, `foot`, Intel graphics userspace (Mesa), one monospace font. Font choice is the builder's; prefer a Nerd Font variant if one is easily packaged, since zellij on bastion renders through foot.
- **Firmware:** the Intel Wi-Fi (AX201 / iwlwifi) and Intel GPU (i915) firmware only. Check `fedora-bootc` doesn't already pull all of `linux-firmware`; if only the full package is available, accept it.
- **Network:** `NetworkManager` + `NetworkManager-wifi` + `NetworkManager-tui` (owner picks networks with `nmtui`), `tailscale`.
- **Remote access:** `mosh`, `openssh-clients`, `openssh-server` (disabled, see §5).
- **Power:** `tlp` (or the builder's equivalent; see §4).
- **Firewall:** `firewalld` (or plain nftables if lighter; builder's call), see §5.
- **Nothing else.** No PipeWire/PulseAudio, BlueZ, CUPS, avahi, ModemManager, Flatpak, udisks2, a display manager, a polkit GUI agent.

## 3. Boot and login

- No disk encryption, no login password (owner's decision).
- **Autologin:** a `getty@tty1` drop-in autologs `indegrowl` in; a shell profile snippet in `/etc/profile.d/` starts Sway when logging in on tty1 with no Wayland session running. This lives in the image, so it works with no dotfiles. *(Claude's call: lighter than greetd; no greeter needed since there's no password.)*
- **Sudo:** the account has no password, so `wheel` gets passwordless sudo. *(Claude's call; required for `remote-access` and `nmtui`-adjacent admin.)*
- **Default Sway config** shipped in `/etc/sway/config` (Sway's own default plus: `foot` as terminal, swayidle settings from §4). The owner's dotfiles may override it later.
- **Hostname:** builder's call (the laptop's Tailscale node name follows it). Not hard-coding one is fine.

## 4. Power

The priority. Targets: CPU mostly idle, nothing polling.

- **CPU:** cap turbo and bias towards efficiency (`intel_pstate` energy-performance preference `power`, turbo off on battery at least). TLP covers this; builder may choose TLP vs `tuned` + `low-power` profile (the firmware offers `low-power`). Don't run both, or `power-profiles-daemon`, together.
- **Devices:** Wi-Fi power saving, USB autosuspend, PCIe runtime PM / ASPM powersave, audio device powered down (no audio stack anyway).
- **Screen:** swayidle blanks the screen (DPMS off) after 5 minutes idle, and suspends after 15 minutes idle. *(Claude's call on timings.)*
- **Lid:** closing the lid suspends (logind default; make sure nothing overrides it).
- **While remote access is on (§5):** idle suspend is inhibited so Claude's SSH session isn't cut off; lid close still suspends. *(Claude's call.)*
- **Updates:** download and stage only, applied at the next manual reboot. Do not enable `bootc-fetch-apply-updates.timer` as shipped, since it reboots. *(Builder: use a staging-only update timer or `bootc upgrade` without `--apply`.)*
- Builder should measure: after first boot, check idle wakeups with `powertop` (§5a) and remove/disable anything that shows up and isn't needed.

## 5. Claude's access to the laptop (`remote-access`)

- `sshd.service` is **installed but disabled**. A reboot always leaves it off.
- A small script `remote-access on|off|status` (in `/usr/bin`; name may change):
  - `on`: starts `sshd` (not enables), and starts an idle-suspend inhibitor.
  - `off`: stops `sshd` and the inhibitor.
  - `status`: says which.
- No timer or automatic way to turn it on. No automatic switch-off either (owner didn't ask for one).
- **Firewall:** default zone drops inbound traffic; the `tailscale0` interface is in a zone that allows SSH (22/tcp) only. Even with `sshd` running, nothing outside Tailscale can reach it.
- **sshd config:** key-only (`PasswordAuthentication no`, `KbdInteractiveAuthentication no`), `PermitRootLogin no`.
- **Authorized key:** bastion's public key for `indegrowl` is added to `~/.ssh/authorized_keys` on the laptop at first boot (not baked into the image, matching bastion's first-boot pattern).

## 5a. Battery logger

Purpose: show exactly where the battery goes, so the power settings can be tuned. The owner wants it on "for a while", not forever, so it ships enabled with a one-command off switch.

- **Background sampler** (a systemd service or timer; builder's call), **every 60 seconds**, appending one line per sample to a plain-text or CSV log (e.g. `/var/log/battery/battery.log`). Each sample records:
  - battery: power draw (`power_now`, or `current_now`×`voltage_now`), charge %, status (charging/discharging);
  - Intel RAPL energy counters (package, cores, uncore/GPU, if exposed under `/sys/class/powercap/intel-rapl*`) converted to average watts since the last sample;
  - screen brightness and whether the display is on;
  - Wi-Fi link state and whether Tailscale is up;
  - the top processes by CPU time used since the last sample (a few names plus seconds);
  - CPU package C-state residency, if it's cheap to read.
- **Suspend/resume** events are logged as their own lines, with the battery % before and after, so drain while suspended is visible.
- **Low overhead is a requirement:** the sampler must not noticeably change the numbers it measures. Read sysfs/procfs directly; no Python start-up per sample if avoidable (a small shell or compiled helper is fine; builder's call). Don't fsync each line.
- **Size cap:** rotate/trim so the log stays bounded (e.g. a few MB, roughly a few weeks).
- **On-demand deep report:** install `powertop` (and allow `powertop --html`/`--csv` one-shot runs) for per-process and per-device wakeup and power estimates. It doesn't run in the background.
- **Command:** `battery-log on|off|status|report` (name may change). `off` stops and disables the sampler (persists across reboots); `report` runs a one-shot `powertop` capture into the log directory.
- **Reading it:** the owner or Claude (over `remote-access`) reads the files directly; no dashboard.
- **powertop's auto-tune is not applied automatically**: tuning stays declared in §4.

## 6. Reaching bastion from the laptop

- **No private key on the laptop that bastion accepts.** The laptop connects with bastion's account password, which bastion's sshd already allows from Tailscale addresses only (`files/system/etc/ssh/sshd_config.d/10-bastion.conf`).
- A convenience command or alias on the laptop (e.g. `bastion` → `mosh bastion -- zellij attach --create main`) is the builder's call; it can live in the image's profile snippet.

## 7. Changes to bastion

- **Install `mosh`** in bastion's image (add to `recipes/modules/remote.yml` with the other remote-access packages). Bastion's firewall already trusts all Tailscale traffic, so mosh's UDP ports (60000–61000) need no firewall change.
- **10-minute disconnect timeout:** set `MOSH_SERVER_NETWORK_TMOUT=600` on bastion's side so it applies however the laptop connects. Preferred: `SetEnv MOSH_SERVER_NETWORK_TMOUT=600` in `10-bastion.conf` (sshd's `SetEnv`, OpenSSH ≥ 8.7). *(Builder: verify mosh-server launched over SSH actually sees it; fallback `/etc/environment` via `pam_env`.)* Effect: if bastion hears nothing from the laptop for 10 minutes (network gone, lid closed), that mosh-server exits; zellij sessions keep running; reconnecting runs ssh again and asks for the password.
- **README:** bastion's first-boot step 2 ("Add the laptop's public key to `~/.ssh/authorized_keys`") contradicts §6. Rewrite it: the laptop logs in with the password; **don't** add a laptop key to bastion. (Checked 2026-12-03: the laptop has no private key and bastion has no `authorized_keys`, so there's nothing to remove today.) Add a test on the real laptop that a key login to bastion is refused / falls back to the password prompt.
- **Uncommitted work in the tree:** `recipes/modules/remote.yml` and `tests/image.sh` have unrelated, uncommitted owner changes (`var-mnt-games.mount`, `mesa-libgbm-devel` checks). Leave them as they are: stage and commit only the laptop/mosh hunks, never the owner's in-progress lines. *(Claude's call.)*

## 8. Installation (laptop)

The laptop already runs Fedora Sway Atomic, so the owner can rebase rather than reinstall: unverified rebase to `ghcr.io/indegrowl/indeos-remote:latest`, reboot, then rebase to the signed image (same two-step as bastion's README). *(Builder: confirm a rebase from the sericea ostree deployment onto a `fedora-bootc`-based image works, and that `/etc` merge doesn't leave sddm or other stale enabled units pointing at missing files. If it's messy, document a fresh install via the Fedora bootc / Anaconda path instead.)*

First boot:
1. `nmtui` to join Wi-Fi.
2. `sudo tailscale up`, log in.
3. Add bastion's public key to `~/.ssh/authorized_keys` (for `remote-access`).

Document this in the README alongside bastion's.

## 9. Testing

- Extend `tests/recipe.sh` so `indeos-remote.yml` also expands with `bluebuild generate`.
- An image check (like `tests/image.sh`) for the laptop image: required packages present; excluded ones absent (pipewire, bluez, avahi, ModemManager, cups, flatpak); `sshd` not enabled; autologin drop-in present; no files from `files/system/` leaked in.
- Bastion's `tests/image.sh` gains a check that `mosh-server` is installed and the timeout setting is present.
- Image check: battery sampler enabled, `powertop` present.
- On the real laptop after install: the battery log gains a line each minute, and suspend/resume lines appear; boots to Sway with no prompt; Wi-Fi + Tailscale up; `mosh bastion` asks for a password, survives a Wi-Fi toggle; after >10 min with the lid closed, reconnect asks for the password again; `remote-access on` lets bastion SSH in over Tailscale, and LAN SSH is refused; after reboot SSH is off.

## Risks the owner has accepted

- **Stolen laptop:** no encryption, no login, so anyone can use it locally. They can't get a shell on bastion without the password. But the laptop stays logged into Tailscale, and bastion trusts all Tailscale traffic, so other bastion services (e.g. Sunshine's web UI) are reachable. Mitigation: remove the laptop from Tailscale promptly after a loss.
- **Open mosh session on a stolen laptop:** for up to 10 minutes after last contact (or while it stays on and connected), a live session is usable without the password.

## Left to the builder

Base-image viability on BlueBuild, battery-logger implementation and exact log format, file/module layout and names, font, TLP vs tuned, firewalld vs nftables, hostname, the `bastion` convenience alias, update timer mechanics, and install path (rebase vs fresh install), all within the constraints above.
