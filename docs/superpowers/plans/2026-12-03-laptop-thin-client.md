# indeos-remote Laptop Image Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Turn `recipes/indeos-remote.yml` into a minimal, power-efficient `fedora-bootc` image for the laptop (Sway + foot + Wi-Fi + Tailscale + mosh), with a manual `remote-access` switch and a battery logger, and add mosh with a 10-minute timeout to bastion.

**Architecture:** One recipe, `recipes/indeos-remote.yml`, pulling in four laptop module files from `recipes/modules/laptop-*.yml`. Laptop config files live under `files/laptop/` and are copied to `/` by a `files` module, so bastion's `files/system/` never reaches the laptop. Tests follow the repo's pattern: `tests/recipe.sh` (static), and a new `tests/laptop-image.sh` that runs assertions inside the built image with `podman run`, reusing `tests/lib.sh`. The battery sampler is a bash script that takes its sysfs/procfs roots from env vars, so `tests/battery-log.sh` can run it against a fake tree on the host.

**Tech Stack:** BlueBuild (recipe v1; modules `dnf`, `files`, `systemd`, `script`, `signing`), `quay.io/fedora/fedora-bootc:45`, Sway, swayidle, foot, NetworkManager, Tailscale, mosh, TLP, firewalld offline tools, OpenSSH `sshd -T`, bash.

**Spec:** `docs/superpowers/specs/2026-12-03-laptop-thin-client-design.md`

## Global Constraints

- Recipe file stays `recipes/indeos-remote.yml` (CI matrix unchanged); `name: indeos` (unchanged: the `ghcr.io/indegrowl/indeos` package is already public; a new name would start private and the owner can't flip it while away); `base-image: quay.io/fedora/fedora-bootc`, `image-version: "45"`. Keep the `signing` module last.
- Laptop files go in `files/laptop/`, **never** `files/system/`. Laptop modules never `from-file:` a bastion module.
- Every package the laptop depends on is declared explicitly and checked with `assert_pkg`.
- Must be absent from the laptop image: `pipewire pulseaudio bluez cups avahi ModemManager flatpak udisks2 sddm greetd power-profiles-daemon tuned`.
- No secrets or keys in the image (it's public). No user files written at build time; anything in `/var` comes from tmpfiles.d.
- Owner user `indegrowl`, UID 1000. No disk encryption, no login password, passwordless sudo for `wheel`.
- `sshd.service` installed but **not enabled**; only `remote-access on` starts it. Laptop sshd: `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, `PermitRootLogin no`.
- Laptop firewall: default zone `drop`; `tailscale0` in zone `laptop-tailscale` whose services are exactly `ssh`.
- swayidle: screen off after **300 s**, idle suspend after **900 s**, idle suspend skipped while `sshd` is active. Lid close always suspends.
- Updates: stage only, never reboot. `bootc-fetch-apply-updates.timer` masked.
- Battery log: one CSV line every **60 s** to `/var/log/battery/battery.csv`, rotated to `battery.csv.1` at **5 MiB** (one old file kept).
- Bastion: `mosh` installed; `SetEnv MOSH_SERVER_NETWORK_TMOUT=600` in `files/system/etc/ssh/sshd_config.d/10-bastion.conf`, **above** the `Match` block.
- **The working tree has the owner's unrelated uncommitted changes** in `recipes/modules/dev-languages.yml`, `recipes/modules/remote.yml`, `tests/image.sh` and an untracked `files/system/usr/lib/systemd/system/var-mnt-games.mount`. Never stage, commit, revert or reformat them. When a task edits one of these files, stage only its own hunk (Task 6 says how).
- Work on branch `indeos-remote` off `main`. Commit messages end with `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. **Away on café Wi-Fi with `remote-access on`:** sshd is listening, but nothing outside Tailscale can reach it. Pinned in Task 4: default zone is `drop`, Wi-Fi isn't bound to any other zone, `laptop-tailscale` allows only `ssh`.
2. **Reboot after leaving `remote-access on`:** SSH must come back off. Pinned in Task 4: `sshd.service` not enabled, and no unit pulls it in (`systemctl list-dependencies --reverse` empty of enabled units).
3. **Connecting to bastion with a client that sets its own mosh timeout (or none):** bastion still ends the session after 10 minutes. Pinned in Task 6: `sshd -T` on bastion shows `setenv MOSH_SERVER_NETWORK_TMOUT=600` for a Tailscale address.
4. **Running on AC, or battery files missing (`power_now` absent, RAPL unreadable):** the sampler still writes a line with empty fields, and never exits. Pinned in Task 5: `tests/battery-log.sh` runs the sampler against a fake tree with those files missing.
5. **Idle laptop while Claude is connected:** it must not suspend under the session. Pinned in Task 3: the idle-suspend helper returns without suspending when `sshd` is active (tested with a stub `systemctl` on `PATH`).

---

### Task 1: Base image builds, test harness

Proves BlueBuild works on `fedora-bootc:45` before anything else depends on it.

**Files:**
- Modify: `recipes/indeos-remote.yml` (replace contents)
- Modify: `tests/build.sh` (take the recipe as `$1`, default `recipes/bastion.yml`)
- Modify: `tests/recipe.sh` (also expand `recipes/indeos-remote.yml`)
- Create: `tests/laptop-image.sh`

**Interfaces:**
- Produces: `tests/build.sh recipes/indeos-remote.yml` builds `localhost/indeos:latest`. `tests/laptop-image.sh` sets `IMAGE="${IMAGE:-localhost/indeos:latest}"` *before* `source tests/lib.sh`, and has one `check_<area>` function per task (`check_base`, `check_desktop`, `check_power`, `check_access`, `check_battery_log`) called in that order before `finish`. Later tasks add their function and its call.

- [ ] **Step 1: Branch.** `git switch -c indeos-remote` (the owner's uncommitted changes come along untouched).
- [ ] **Step 2: Write the failing checks.** In `tests/recipe.sh`, add: `bluebuild generate -d recipes/indeos-remote.yml` succeeds, and `grep -qx 'name: indeos' recipes/indeos-remote.yml`. In `tests/laptop-image.sh` `check_base`:
  ```bash
  assert_grep '^ID=fedora$' /usr/lib/os-release
  check "bootc base" "command -v bootc"
  check "no bastion files leaked" "! test -e /usr/lib/systemd/system/bastion-hostname.service && ! test -e /etc/ssh/sshd_config.d/10-bastion.conf"
  ```
- [ ] **Step 3: Run `bash tests/recipe.sh`.** Expected: PASS for generate (the shell recipe already expands); the laptop image checks fail until the base changes.
- [ ] **Step 4: Write the recipe.** `name: indeos`, description "Minimal, power-efficient thin client for reaching bastion.", base/version per Global Constraints, `modules:` with only `- type: signing` for now.
- [ ] **Step 5: Build and run.** `bash tests/recipe.sh` → ALL OK. `bash tests/build.sh recipes/indeos-remote.yml` → builds. `bash tests/laptop-image.sh` → ALL OK.
  **If BlueBuild can't build on `fedora-bootc`:** stop and report to the owner with the error. Don't switch to the Sway Atomic fallback without their go-ahead.
- [ ] **Step 6: Commit** `recipes/indeos-remote.yml tests/build.sh tests/recipe.sh tests/laptop-image.sh` as `feat: indeos-remote on fedora-bootc 45, with image tests`.

### Task 2: Desktop, network, autologin

**Files:**
- Create: `recipes/modules/laptop-base.yml` (and add `- from-file: modules/laptop-base.yml` before `signing`)
- Create: `files/laptop/usr/lib/systemd/system/getty@tty1.service.d/autologin.conf`
- Create: `files/laptop/etc/profile.d/indeos-remote.sh`
- Create: `files/laptop/etc/sway/config`
- Create: `files/laptop/etc/sudoers.d/indeos-remote`
- Modify: `tests/laptop-image.sh` (add `check_desktop`)

**Interfaces:**
- Produces: `laptop-base.yml` owns the `files` module (`source: laptop`, `destination: /`); later tasks only add files under `files/laptop/`. `/etc/sway/config` has an `exec swayidle` line Task 3 fills in, and is the only Sway config shipped.

- [ ] **Step 1: Write `check_desktop`:**
  ```bash
  assert_pkg sway swayidle foot mesa-dri-drivers jetbrains-mono-fonts NetworkManager NetworkManager-wifi \
             NetworkManager-tui iwlwifi-mvm-firmware intel-gpu-firmware tailscale mosh openssh-clients openssh-server sudo
  assert_no_pkg pipewire pulseaudio bluez cups avahi ModemManager flatpak udisks2 sddm greetd power-profiles-daemon tuned
  assert_enabled NetworkManager.service
  assert_enabled tailscaled.service
  assert_grep '--autologin indegrowl' '/usr/lib/systemd/system/getty@tty1.service.d/autologin.conf'
  check "tty1 login execs sway" "grep -q 'exec sway' /etc/profile.d/indeos-remote.sh && grep -q '/dev/tty1' /etc/profile.d/indeos-remote.sh"
  check "bastion alias" "grep -qE \"alias bastion='mosh bastion -- zellij attach --create main'\" /etc/profile.d/indeos-remote.sh"
  assert_grep '^set \$term foot$' /etc/sway/config
  check "sudoers valid and passwordless for wheel" "visudo -cf /etc/sudoers.d/indeos-remote && grep -qx '%wheel ALL=(ALL) NOPASSWD: ALL' /etc/sudoers.d/indeos-remote"
  ```
  If a firmware package name differs on F45, use the real name in both the module and the test; if only `linux-firmware` exists, declare that instead (spec allows it).
- [ ] **Step 2: Build + run `tests/laptop-image.sh`.** Expected: FAIL on packages/files.
- [ ] **Step 3: Implement.** `dnf` module installs the list above; Tailscale from its official Fedora repo (`https://pkgs.tailscale.com/stable/fedora/tailscale.repo`). Remove any of the absent-list packages the base pulls in. `systemd` module enables `NetworkManager.service tailscaled.service`. Autologin drop-in: `ExecStart=` cleared then `ExecStart=-/sbin/agetty --autologin indegrowl --noclear %I $TERM`. Profile snippet: on `/dev/tty1` with no `WAYLAND_DISPLAY`, `exec sway`; plus the `bastion` alias. Sway config = Sway's stock `/etc/sway/config` with `set $term foot`, and the `exec swayidle` placeholder.
- [ ] **Step 4: Build + run.** Expected: ALL OK. Also `podman run` the image and confirm `bash -lc 'type bastion'` shows the alias.
- [ ] **Step 5: Commit** as `feat(indeos-remote): sway, foot, wi-fi, tailscale, mosh, autologin`.

### Task 3: Power

**Files:**
- Create: `recipes/modules/laptop-power.yml` (add `from-file`)
- Create: `files/laptop/etc/tlp.d/10-indeos-remote.conf`
- Create: `files/laptop/usr/libexec/indeos-remote/idle-suspend`
- Modify: `files/laptop/etc/sway/config` (swayidle line)
- Create: `files/laptop/usr/lib/systemd/system/indeos-remote-update.service`, `…/indeos-remote-update.timer`
- Modify: `tests/laptop-image.sh` (add `check_power`)

**Interfaces:**
- Produces: `/usr/libexec/indeos-remote/idle-suspend` (no args): runs `systemctl suspend` unless `systemctl is-active --quiet sshd.service` succeeds, then exits 0 without suspending.

- [ ] **Step 1: Write `check_power`:**
  ```bash
  assert_pkg tlp
  assert_enabled tlp.service
  assert_masked systemd-rfkill.service
  assert_masked systemd-rfkill.socket
  local t=/etc/tlp.d/10-indeos-remote.conf
  for kv in CPU_ENERGY_PERF_POLICY_ON_BAT=power CPU_BOOST_ON_BAT=0 PLATFORM_PROFILE_ON_BAT=low-power \
            WIFI_PWR_ON_BAT=on USB_AUTOSUSPEND=1 RUNTIME_PM_ON_BAT=auto PCIE_ASPM_ON_BAT=powersupersave; do
    assert_grep "^$kv\$" $t; done
  check "swayidle: dpms off at 300s, idle-suspend at 900s" \
    "grep -E '^exec swayidle' /etc/sway/config | grep -q 'timeout 300' && grep -E '^exec swayidle' /etc/sway/config | grep -q 'timeout 900 /usr/libexec/indeos-remote/idle-suspend'"
  check "idle-suspend skips while sshd is active" \
    "d=\$(mktemp -d); printf '#!/bin/sh\necho \"\$*\" >>%s/log\n[ \"\$1\" = is-active ]\n' \$d >\$d/systemctl; chmod +x \$d/systemctl;
     PATH=\$d:\$PATH /usr/libexec/indeos-remote/idle-suspend && ! grep -q suspend \$d/log"
  check "idle-suspend suspends when sshd is inactive" \
    "d=\$(mktemp -d); printf '#!/bin/sh\necho \"\$*\" >>%s/log\n[ \"\$1\" != is-active ]\n' \$d >\$d/systemctl; chmod +x \$d/systemctl;
     PATH=\$d:\$PATH /usr/libexec/indeos-remote/idle-suspend; grep -qx suspend \$d/log"
  check "no logind override of lid switch" "! grep -rqsE '^HandleLidSwitch=(ignore|lock)' /etc/systemd/logind.conf /etc/systemd/logind.conf.d /usr/lib/systemd/logind.conf.d"
  assert_masked bootc-fetch-apply-updates.timer
  assert_enabled indeos-remote-update.timer
  assert_grep '^ExecStart=/usr/bin/bootc upgrade$' /usr/lib/systemd/system/indeos-remote-update.service
  ```
- [ ] **Step 2: Build + run.** Expected: FAIL.
- [ ] **Step 3: Implement.** TLP config with the values above (TLP needs `systemd-rfkill` masked). `idle-suspend` per Interfaces, calling `systemctl` via `PATH`. swayidle line: `exec swayidle -w timeout 300 'swaymsg "output * power off"' resume 'swaymsg "output * power on"' timeout 900 /usr/libexec/indeos-remote/idle-suspend`. Update timer: daily, `RandomizedDelaySec=1h`, `Persistent=true`; service `Type=oneshot`, `bootc upgrade` (stages only).
- [ ] **Step 4: Build + run.** Expected: ALL OK.
- [ ] **Step 5: Commit** as `feat(indeos-remote): TLP power profile, idle blanking/suspend, staged updates`.

### Task 4: `remote-access`

**Files:**
- Create: `recipes/modules/laptop-access.yml` (add `from-file`)
- Create: `files/laptop/etc/ssh/sshd_config.d/10-indeos-remote.conf`
- Create: `files/laptop/etc/firewalld/zones/laptop-tailscale.xml`
- Create: `files/laptop/usr/bin/remote-access`
- Modify: `tests/laptop-image.sh` (add `check_access`)

**Interfaces:**
- Produces: `remote-access on|off|status`. `on`: `sudo systemctl start sshd.service`, prints `remote access: on`. `off`: `sudo systemctl stop sshd.service`, prints `remote access: off`. `status`: prints one of those two lines from `systemctl is-active`. Anything else: usage to stderr, exit 2. Never `enable`.

- [ ] **Step 1: Write `check_access`:**
  ```bash
  local sshT='ssh-keygen -A >/dev/null 2>&1; sshd -T -C user=indegrowl,host=x,addr=100.101.1.2'
  assert_pkg firewalld
  assert_enabled firewalld.service
  check "sshd not enabled" "! systemctl is-enabled sshd.service 2>/dev/null | grep -qx enabled"
  check "nothing enabled wants sshd" "! ls /etc/systemd/system/*.wants /usr/lib/systemd/system/*.wants 2>/dev/null | grep -q '^sshd\\.'"
  check "sshd: no password auth"          "$sshT | grep -qx 'passwordauthentication no'"
  check "sshd: no keyboard-interactive"   "$sshT | grep -qx 'kbdinteractiveauthentication no'"
  check "sshd: no root login"             "$sshT | grep -qx 'permitrootlogin no'"
  check "default zone is drop" "[ \"\$(firewall-offline-cmd --get-default-zone)\" = drop ]"
  check "tailscale0 in laptop-tailscale" "firewall-offline-cmd --zone=laptop-tailscale --list-interfaces | grep -qw tailscale0"
  check "laptop-tailscale allows exactly ssh" "[ \"\$(firewall-offline-cmd --zone=laptop-tailscale --list-services)\" = ssh ]"
  check "drop zone opens nothing" "[ -z \"\$(firewall-offline-cmd --zone=drop --list-services)\" ] && [ -z \"\$(firewall-offline-cmd --zone=drop --list-ports)\" ]"
  check "remote-access rejects bad args" "/usr/bin/remote-access bogus; [ \$? -eq 2 ]"
  check "remote-access never enables" "! grep -q 'enable' /usr/bin/remote-access"
  ```
- [ ] **Step 2: Build + run.** Expected: FAIL.
- [ ] **Step 3: Implement.** sshd drop-in with the three settings (named `10-` so it beats Fedora's `50-redhat.conf`). Zone XML with `<interface name="tailscale0"/>` and `<service name="ssh"/>`. `script` module: `firewall-offline-cmd --set-default-zone=drop`. `systemd` module: enable `firewalld.service`, and explicitly *disable* `sshd.service` (the base may enable it). `remote-access` per Interfaces.
- [ ] **Step 4: Build + run.** Expected: ALL OK.
- [ ] **Step 5: Commit** as `feat(indeos-remote): manual remote-access switch, Tailscale-only SSH`.

### Task 5: Battery logger

**Files:**
- Create: `recipes/modules/laptop-battery-log.yml` (add `from-file`)
- Create: `files/laptop/usr/libexec/battery-log/sample`
- Create: `files/laptop/usr/lib/systemd/system/battery-log.service`
- Create: `files/laptop/usr/lib/systemd/system-sleep/battery-log`
- Create: `files/laptop/usr/lib/tmpfiles.d/battery-log.conf`
- Create: `files/laptop/usr/bin/battery-log`
- Create: `tests/battery-log.sh`
- Modify: `tests/laptop-image.sh` (add `check_battery_log`)

**Interfaces:**
- Produces:
  - `sample [--once] [--event NAME]`: env `SYS_ROOT` (default `/sys`), `PROC_ROOT` (default `/proc`), `LOG_DIR` (default `/var/log/battery`), `INTERVAL` (default `60`), `MAX_BYTES` (default `5242880`), `NOW_EPOCH` (tests only: overrides the current time in epoch seconds). Without `--once`, loops forever: append a line, sleep `INTERVAL`. With `--once`, appends one line and exits 0. `--event` sets the `event` column (default `sample`). Writes the header if the file is new. Before appending, if `battery.csv` ≥ `MAX_BYTES`, moves it to `battery.csv.1` (overwriting) and starts a new file with the header.
  - CSV header, exactly: `time,event,status,capacity_pct,battery_w,pkg_w,core_w,uncore_w,brightness_pct,display,wifi,tailscale,top_procs`
    - `time`: ISO 8601 local with offset. `battery_w`: from `power_now` (µW), else `current_now`×`voltage_now`, 2 decimals. `pkg_w/core_w/uncore_w`: average W since the previous sample from `intel-rapl:0`, `intel-rapl:0:0`, `intel-rapl:0:1` `energy_uj` (handle wraparound with `max_energy_range_uj`; previous values kept in `$LOG_DIR/.rapl_prev`). `display`: `on`/`off` from the eDP connector's `dpms`. `wifi`: `up`/`down` from the wireless netdev `operstate`. `tailscale`: `up` if `tailscale0` netdev exists and is not `down`. `top_procs`: up to 5 `name:cpu_seconds` since last sample, `;`-separated, from `/proc/*/stat` utime+stime (previous kept in `$LOG_DIR/.procs_prev`). Any unreadable source → empty field; never exit on a missing file.
  - `system-sleep/battery-log`: on `pre` runs `sample --once --event suspend`, on `post` runs `sample --once --event resume`.
  - `battery-log on|off|status|report`: `on`/`off` = `sudo systemctl enable --now`/`disable --now battery-log.service`; `status` prints `battery log: on|off`; `report` runs `sudo powertop --time=60 --html=/var/log/battery/powertop-$(date +%F-%H%M).html`. Bad args → exit 2.

- [ ] **Step 1: Write `tests/battery-log.sh`** (host-side, uses `tests/lib.sh` `ok/fail/finish`). Builds a fake tree in a temp dir with `power_supply/BAT0/{status,capacity,power_now}`, `powercap/intel-rapl:0{,:0,:1}/{energy_uj,max_energy_range_uj}`, `backlight/x/{brightness,max_brightness}`, a drm eDP `dpms`, a `net/wlan0/{operstate,wireless/}` and `PROC_ROOT` with two fake `<pid>/stat`. Tests:
  - `header`: first line equals the exact header above.
  - `values`: with `power_now=7500000`, `capacity=83`, `status=Discharging`: line has `Discharging,83,7.50`.
  - `rapl`: two `--once` runs with `INTERVAL` irrelevant, pkg `energy_uj` advancing 10 000 000 between runs and the `time` delta stubbed via env `NOW_EPOCH` (sample reads it if set): `pkg_w` on line 2 equals `10.00 / delta`.
  - `missing`: delete `power_now`, `current_now` and all of `powercap`: `--once` exits 0 and line has 13 fields with `battery_w`, `pkg_w` empty.
  - `rotate`: `MAX_BYTES=200`, run `--once` until rotation: `battery.csv.1` exists, `battery.csv` starts with the header.
  - `event`: `--event suspend` writes `suspend` in column 2.
- [ ] **Step 2: Run `bash tests/battery-log.sh`.** Expected: FAIL (no sampler).
- [ ] **Step 3: Implement `sample`** in bash per Interfaces. Keep it to builtins and `/proc`/`/sys` reads; no subprocess per process when scanning `/proc` beyond one `read`.
- [ ] **Step 4: Run `bash tests/battery-log.sh`.** Expected: ALL OK.
- [ ] **Step 5: Write `check_battery_log`:**
  ```bash
  assert_pkg powertop
  assert_enabled battery-log.service
  assert_grep '^ExecStart=/usr/libexec/battery-log/sample$' /usr/lib/systemd/system/battery-log.service
  assert_grep '^d /var/log/battery 0755 root root' /usr/lib/tmpfiles.d/battery-log.conf
  check "sleep hook executable" "test -x /usr/lib/systemd/system-sleep/battery-log"
  check "battery-log rejects bad args" "/usr/bin/battery-log bogus; [ \$? -eq 2 ]"
  ```
- [ ] **Step 6: Implement** the unit (`Nice=19`, `IOSchedulingClass=idle`, `Restart=on-failure`), tmpfiles, hook, `battery-log` command; `dnf` installs `powertop`; `systemd` enables `battery-log.service`.
- [ ] **Step 7: Build + run `tests/laptop-image.sh`.** Expected: ALL OK.
- [ ] **Step 8: Commit** as `feat(indeos-remote): battery logger and powertop reports`.

### Task 6: Bastion — mosh and the 10-minute timeout

**Files:**
- Modify: `recipes/modules/remote.yml` (add `mosh` to `install.packages`)
- Modify: `files/system/etc/ssh/sshd_config.d/10-bastion.conf` (add `SetEnv` above `Match`)
- Modify: `tests/image.sh` (`check_remote`)
- Modify: `README.md` (bastion first-boot step 2)

- [ ] **Step 1: Add to `check_remote`** (after `assert_pkg openssh-server …`):
  ```bash
  assert_pkg mosh
  check "sshd: mosh timeout from Tailscale" "$sshT,addr=100.101.1.2 | grep -qx 'setenv MOSH_SERVER_NETWORK_TMOUT=600'"
  ```
- [ ] **Step 2: Build bastion + run `tests/image.sh`.** Expected: FAIL on those two checks only.
- [ ] **Step 3: Implement.** Package + `SetEnv MOSH_SERVER_NETWORK_TMOUT=600` with a one-line comment. README step 2 becomes: "Don't add a laptop key: the laptop logs in with your password over Tailscale, so a stolen laptop can't get in."
- [ ] **Step 4: Build + run.** Expected: ALL OK (including the owner's own pending checks, which must still pass or fail exactly as before; if one of theirs fails, report it, don't fix it).
- [ ] **Step 5: Commit only this task's hunks.** `remote.yml` and `tests/image.sh` contain the owner's uncommitted work. For each, build the index version directly in a scratch dir: `git show HEAD:<file> > <scratch>/<name>`, apply only this task's change to that copy, then `git update-index --cacheinfo 100644,$(git hash-object -w <scratch>/<name>),<file>` (`tests/image.sh` is mode `100755`). `10-bastion.conf` and `README.md` have no owner changes; `git add` them. Check with `git diff --cached` that only mosh/SetEnv/README lines are staged and `git diff` still shows the owner's lines. Commit as `feat(bastion): mosh with a 10-minute server-side timeout`.

### Task 7: README for the laptop

**Files:**
- Modify: `README.md` (new "Laptop (indeos-remote)" section; drop the "older image, not covered" line)

- [ ] **Step 1: Write the section:** what it is (one paragraph), install by rebase (unverified `ghcr.io/indegrowl/indeos:latest`, reboot, then signed), first boot (`nmtui`; `sudo tailscale up`; add bastion's public key to `~/.ssh/authorized_keys` for remote access), daily use (`bastion`; `remote-access on|off|status`; `battery-log on|off|status|report`, log at `/var/log/battery/battery.csv`), and the accepted risks (two bullets from the spec).
- [ ] **Step 2: Run `bash tests/recipe.sh`.** Expected: ALL OK.
- [ ] **Step 3: Commit** as `docs: README for the indeos-remote laptop`.

### Task 8: On the real laptop

Outward-facing: **ask the owner before rebasing the laptop.** Needs the branch merged and CI to have published `ghcr.io/indegrowl/indeos:latest`, and bastion's image rebuilt and rebooted into.

- [ ] **Step 1:** Over SSH to `192.168.1.7`: `rpm-ostree rebase ostree-unverified-registry:ghcr.io/indegrowl/indeos:latest` (or `bootc switch` if rpm-ostree isn't usable on the deployment), owner reboots, then the signed rebase, owner reboots. Note: the laptop's sshd will be off after this; the owner runs `remote-access on` (and `nmtui`/`tailscale up`) at the keyboard, and adds bastion's key.
- [ ] **Step 2: Check** (over `remote-access on`, from bastion via Tailscale): `systemctl --failed` empty; no stale enabled units from Sericea (`sddm`, `ModemManager`, `bluetooth`) — if any, `systemctl disable` and record it in the README; `tail /var/log/battery/battery.csv` shows a line per minute with `battery_w` and `pkg_w` filled; LAN SSH to `192.168.1.7:22` is refused.
- [ ] **Step 3: Owner checks at the laptop:** boots to Sway with no prompt; `bastion` asks for the password and survives a Wi-Fi toggle; after >10 minutes with the lid closed, reconnecting asks for the password again; a key login to bastion isn't offered; after a reboot `remote-access status` says off.
- [ ] **Step 4:** Record results (and any baseline idle wattage) in the PR / a short note to the owner.
