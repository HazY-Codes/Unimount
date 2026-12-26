# UniMount — KernelSU Metamodule

<div align="center">

<img src="./assets/banner.svg" alt="UniMount - KernelSU Metamodule" width="600" />

<br/>

![Compatible with](https://img.shields.io/badge/Compatible%20with-KernelSU%20%7C%20KernelSU--Next%20%7C%20UniRoot%20%7C%20APatch-253D6E?style=flat&labelColor=1B1D24)
[![License: GPL v3](https://img.shields.io/badge/License-GPLv3-2B5AC2?style=flat&labelColor=1B1D24)](./LICENSE)

[![Latest Release](https://img.shields.io/github/v/release/HazY-Codes/Unimount?label=Latest%20Release&logo=git&logoColor=white&color=176E44&labelColor=1B1D24&style=flat)](https://github.com/HazY-Codes/Unimount/releases/latest)
[![Total Commits](https://img.shields.io/github/commit-activity/t/HazY-Codes/Unimount?label=Total%20Commits&logo=git&logoColor=white&color=176E44&labelColor=1B1D24&style=flat)](https://github.com/HazY-Codes/Unimount/commits)
[![Last Commit](https://img.shields.io/github/last-commit/HazY-Codes/Unimount?label=Last%20Commit&logo=git&logoColor=white&color=176E44&labelColor=1B1D24&style=flat)](https://github.com/HazY-Codes/Unimount/commits)
[![Total Downloads](https://img.shields.io/github/downloads/HazY-Codes/Unimount/total?label=Total%20Downloads&logo=github&logoColor=white&color=176E44&labelColor=1B1D24&style=flat)](https://github.com/HazY-Codes/Unimount/releases)

</div>

---

## About

**UniMount** (`v2.7.2`) is a KernelSU metamodule based on **NanoMount**, written for **UniRoot** and compatible temporary/late-load or systemless root environments (KernelSU, KernelSU-Next, SukiSU, APatch, DFRoot, GhostLock).

It is engineered around **soft-reboot reliability** and a **Universal Multi-Backend Mount Engine** (`MOUNT_BACKEND=auto|overlayfs|mirror_bind|tmpfs_bind|file_bind_only`): in `auto` mode, it prefers **tmpfs-staged read-only OverlayFS** (`ovstage`, non-`nosuid`, with RAM headroom guard) when supported by the kernel and falls back automatically to SELinux-mirrored minimal-ancestor directory composition (`mirror_bind`) and read-only file binds (`FILE_BIND`). Physical partitions are never remounted read-write, keeping Knox `0x0` intact across userspace soft reboots.

---

## How It Works

- **Universal Multi-Backend Mount Engine (`metamount.sh`):**
  - **`MOUNT_BACKEND=auto` (Default — Soft-Reboot Safe):** Automatically selects tmpfs-staged read-only `overlayfs` when `/proc/filesystems` supports `overlay`, falling back per-ancestor to `mirror_bind` when whiteouts/`.replace` are present, RAM headroom is low, or `overlay` is unavailable.
  - **`overlayfs` (`OVERLAYFS` + `mirror_bind` Fallback + `FILE_BIND`):** Stages module delta files into a non-`nosuid` `tmpfs` (`/data/adb/unimount/mirror/ovstage`) after checking `/proc/meminfo` `MemAvailable` (`>= 64 MB` floor, delta `<= 25%` of available RAM) and mounts read-only multi-`lowerdir` kernel `overlay` mounts (`mount -t overlay overlay -o ro,lowerdir=...`) so `f2fs` `inlinecrypt` partitions never fail with `EINVAL` and `/system/bin` never inherits `MNT_NOSUID` (preserving `init -> zygote` SELinux transitions during soft reboots).
  - **`mirror_bind` (Pass 1 `DIR_MIRROR` + Pass 2 `FILE_BIND`):** Deduplicates Pass-1 ancestors (`O(unique ancestors)`), resolves the deepest existing real directory ancestor for new files, new directories, symlinks, `.replace` opaque directories, and `c 0 0` character whiteouts, and builds a merged mirror under `/data/adb/unimount/mirror/merged`. Untouched sibling subdirectories and stock executables (`-x`, `*/bin/*`, `*/xbin/*`, `*_exec:*`) are bind-mounted read-only from stock partitions (never copied onto `nosuid` `/data`), and detached top-down so `/system/bin/toybox` is never exposed as a 0-byte stub.
  - **`tmpfs_bind` (`TMPFS_MIRROR` + `FILE_BIND`):** Stages Pass-1 composite directory mirrors on a RAM `tmpfs` mount at `/data/adb/unimount/mirror/merged/<anc>` using zero-copy read-only stub binds for all files and untouched subdirectories. Automatically falls back to disk `mirror_bind` per ancestor if the kernel or `Enforcing` SELinux policy rejects `chcon` on `tmpfs`.
  - **`file_bind_only` (Stealth `FILE_BIND` Only):** Skips Pass 1 directory mirroring completely and only bind-mounts existing regular files in Pass 2.
- **Audited Engine Capabilities:**
  - **Recursive Mirror Bind (`rbind`) & Child Submount Verification:** Mounts composite mirrors with `mount -o rbind` and explicitly verifies/attaches every inner subdirectory and stub-file bind mount (`$INNER_BINDS`) onto the target partition (`remount,ro,bind`), rolling back cleanly if any child mount fails.
  - **Global PID 1 & Live Userspace Mount Namespace Sync (`nsenter`):** Re-executes inside PID 1's global mount namespace (`nsenter -t 1 -m`) when invoked from an isolated root shell, and automatically propagates late-load mounts (or `--unmount-all` detaches) into live `zygote`, `zygote64`, and `system_server` mount namespaces (`--sync-ns`).
  - **`.replace` Opaque Directories & `c 0 0` Whiteouts:** Supports KernelSU/Magisk `.replace` marker files (omitting stock children in the replaced directory, logged as `[OPAQUE_DIR]`) and OverlayFS `c 0 0` character device whiteouts (hiding stock files, symlinks, or subdirectories, logged as `[WHITEOUT]`).
  - **Zero-Copy Large-File Stub Binds (`> 256 KB`):** In `DIR_MIRROR` (files `> 256 KB` and all stock executables) and `TMPFS_MIRROR` (all regular files), regular files inside mirrored directories are bind-mounted read-only onto 0-byte SELinux-labeled stub files rather than copied, eliminating `/data` storage bloat and flash wear for large APKs, shared libraries, and fonts.
  - **Unified First-Wins Priority & `[CONFLICT]` Telemetry:** Evaluates `modules.txt` priority order first in both `MOUNT_MODE=auto` and `MOUNT_MODE=manual` (`manual` restricts mounts strictly to listed IDs). Lower-priority collisions never overwrite higher-priority mounts and are recorded to `/dev/unimount_conflicts` and `/data/adb/unimount/conflicts.list`.
  - **Automatic Uninstall Pruning (`metauninstall.sh`):** Implements KernelSU's metamodule uninstall hook to atomically remove uninstalled module IDs from `/data/adb/unimount/modules.txt`.
  - **SAR Symlink Routing:** Routes `$MOD/system/{vendor,product,system_ext,odm}` to real partition roots (`/{vendor,product,system_ext,odm}`) when `/system/<subpart>` is a symlink.
- **Active Mount Ledger & Detach (`metamount.sh --unmount-all`):**
  - Mirrors active `DIR_MIRROR`, `TMPFS_MIRROR`, `OVERLAYFS`, and `FILE_BIND` entries between `/dev/unimount_active_mounts` (RAM, cleared on cold boot) and `/data/adb/unimount/active_mounts.list`.
  - Detaches all UniMount-tracked mirrors, overlays, and file binds immediately (across both PID 1 and live `zygote`/`system_server` namespaces) via `--unmount-all` or the WebUI confirmation dialog without rebooting.
- **Safety Guards & Root-Cgroup Soft-Reboot Watchdog:**
  - **Single-Metamodule Check:** `customize.sh` aborts if another active `metamodule=1` package is installed or owns `/data/adb/metamodule`, and warns on standalone mount engines.
  - **Safe Mode & Bootloop Guard (`BOOTLOOP_GUARD=1`):** Skips mounts in Android/KSU Safe Mode or after 2 consecutive incomplete boots. Preserves active `.bypass_boot_id` on the same boot so WebUI surfaces the `Guard Bypassed` banner with one-tap **Reset & Mount**.
  - **Single-Source Soft-Reboot Pre-Flight (`metamount.sh --preflight`):** Lock-free, read-only audit verifying `/system/bin/app_process64` executability, non-`nosuid` `/system/bin` under SELinux `Enforcing`, `setprop`, active watchdog lock state, and root-cgroup/`setsid` availability (called directly by `action.sh`, WebUI `SCAN_SCRIPT`, Status **Check**, and the Soft Reboot confirmation dialog's **Re-check**).
  - **Guarded Userspace Soft Reboot (`metamount.sh --soft-reboot`):** Pre-flight checks `/system/bin` for `nosuid`, detaches a race-free 60-second watchdog into `setsid` + root cgroup (`/sys/fs/cgroup/cgroup.procs`) so `setprop ctl.restart zygote` cannot kill it, never uses `stop`/`start` (safe for foldable HWC displays), syncs namespaces via `--sync-ns` after recovery, logs durable telemetry (elapsed seconds, surviving `system_server` namespace mounts, post-restart preflight, bootanim state) to `/data/adb/unimount/soft_reboot.history` (20-line rolling cap), and auto-detaches all mounts + restarts Zygote if `system_server` fails to stabilize.
  - **Critical Path & Sub-Mount Protection (`PROTECT_CRITICAL_PATHS=1`):** Blocks mounts over `/system/bin/init`, `/system/bin/linker*`, `/system/bin/app_process*`, `/system/bin/toybox`, `/system/bin/vold`, `*servicemanager`, SELinux policy directories (`*/etc/selinux/*`), partition roots, `/system/apex/*`, and directories with active non-UniMount child mounts.
  - **Fail-Closed SELinux Mirroring (`SELINUX_MIRROR=1`):** Mirrors target labels (`chcon` / `chcon -h`) and POSIX mode/UID/GID before mounting; skips targets whose labels cannot be applied while SELinux is `Enforcing`.
- **Offline WebUI (`webroot/`) & Automated Quality Gates:**
  - Flat slate/periwinkle utility UI with a universal root bridge (`window.ksu`, `window.apatch`, `window.$unimount`), Follow System / Light / Dark themes + optional KernelSU Monet dynamic color, primary **Soft reboot** action with on-demand **Check** / **Re-check** readiness telemetry, safe backup-and-swap `modules_update` merging, expandable per-module inspector (`<details>` showing active mount targets, full conflict lists, and lazy overlay file listing), PID 1 global mount & External/Script mount detection, mount- and app-package-guarded `/data/adb` Hygiene, and 5-tab Diagnostics viewer (`mount.log`, active ledger, `Conflicts`, `Soft-reboot`, `/proc/mounts`).
  - KernelSU Manager OTA updates via `updateJson` in `module.prop`, automated Immutable Release workflow (`.github/workflows/release.yml` publishing ZIP + `SHA256SUMS.txt` + `update.json`), and zero-dependency Node.js unit tests (`tests/webui.test.js`, excluded from release ZIPs).

---

## Releases & Commits

See [CHANGELOG.md](./CHANGELOG.md) for full release notes, commit history, and artifact SHA-256 checksums.

| Release | `versionCode` | Commit | Package | Highlight |
| :--- | :---: | :---: | :--- | :--- |
| [v2.7.2](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.2) *(latest release)* | `272` | `main` | [UniMount-v2.7.2-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.7.2/UniMount-v2.7.2-KSU-WebUI.zip) | Hotfix for lockscreen crash after soft reboot on One UI / Galaxy S26 Ultra (removes `boot-completed.sh` mount trigger, passive `bootanim`/`sys.boot_completed` wait, skips redundant `--sync-ns`, guards `service.sh` on `.soft_reboot.lock`) |
| [v2.7.1](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.1) | `271` | [`3786682`](https://github.com/HazY-Codes/Unimount/commit/37866824d862f262fb50a8832954bf05986df310) | [UniMount-v2.7.1-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.7.1/UniMount-v2.7.1-KSU-WebUI.zip) | Rich module & capability recognition (`Zygisk Provider`, `Daemon / Service`, `System Prop`, `SEPolicy`, `WebUI / Action` + capability pills & filter chips), expanded `known_dirs.json` (`sui`, `vdbackup`, etc.), watchdog self-lock & `FILE_BIND` `ns_mounts` fixes, and one-tap Diagnostics Export |
| [v2.7.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.0) | `270` | [`c8d1870`](https://github.com/HazY-Codes/Unimount/commit/c8d1870a5968a5159c62f854d113bb0be0e192f4) | [UniMount-v2.7.0-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.7.0/UniMount-v2.7.0-KSU-WebUI.zip) | Soft-reboot history & watchdog hardening, single-source `--preflight`, `ovstage` RAM guard, Pass-1 dedup, expandable module inspector, safe backup-and-swap update merge, `updateJson` OTA + automated Immutable Release workflow & Node.js test suite |
| [v2.6.6](https://github.com/HazY-Codes/Unimount/releases/tag/v2.6.6) | `266` | [`9fb5012`](https://github.com/HazY-Codes/Unimount/commit/9fb50120c2c9d58f80e3053df5028408eb2d5c40) | [UniMount-v2.6.6-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.6.6/UniMount-v2.6.6-KSU-WebUI.zip) | Full `v2.6.x` release package with attached KSU WebUI ZIP (soft-reboot OverlayFS + `--preflight`, `metauninstall.sh`, PID 1 mount detection, Zygisk/app-package Hygiene fixes) |
| `v2.6.5` | `265` | [`198df57`](https://github.com/HazY-Codes/Unimount/commit/198df57b4d05643da09373c0ef989f2cd6588fd2) | Tag only | Real-device fixes: Zygisk module classification priority (`Vector-SRX`), app-owned `/data/adb` detection (`axeron`, `mmrl`, `ksuwebui`, `adaway` via `packages.list`), and KSU `Pending Install` stub recognition |
| `v2.6.4` | `264` | [`c674d94`](https://github.com/HazY-Codes/Unimount/commit/c674d9422c7efe1e6f5d555d611328b1feb5456a) | Local build | Soft-reboot `--preflight` audit + live WebUI readiness status, KernelSU `metauninstall.sh` hook, pruned dead/redundant config switches & scanner fallback code |
| `v2.6.3` | `263` | [`1105174`](https://github.com/HazY-Codes/Unimount/commit/11051746393597ef5b69a98c5dcdd49bd7385837) | Local build | PID 1 global mount detection, separate External/Script mount tracking, accurate module/mount classification, and zero-false-orphan `/data/adb` Hygiene |
| `v2.6.1` | `261` | `main` | Local build | Soft-reboot reliability overhaul (tmpfs-staged non-`nosuid` OverlayFS, 60s root-cgroup watchdog, top-down detach), raster `banner.png` + `webroot/icon.png`, Auto-mode & guard fixes |
| `v2.6.0` | `260` | `main` | Local build | Universal multi-backend engine (`MOUNT_BACKEND`), `.replace` & whiteouts, zero-copy stub binds, conflict ledger, WebUI soft reboot & reconcile banner |
| [v2.5.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.5.0) | `250` | [`630c741`](https://github.com/HazY-Codes/Unimount/commit/630c7419acad6b800eaa46c181d02e7b65b1b8cf) | [UniMount-v2.5.0-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.5.0/UniMount-v2.5.0-KSU-WebUI.zip) | Two-pass mirror engine, RAM mount ledger, `--unmount-all`, GPL-3.0 |
| [v2.4.4](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.4) | `244` | [`f5cb122`](https://github.com/HazY-Codes/Unimount/commit/f5cb1220bb910c307b5d1c478e84f0ae666f2167) | [UniMount-v2.4.4-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.4.4/UniMount-v2.4.4-KSU-WebUI.zip) | Hero SVG banner, live GitHub badges, README updates |
| [v2.4.3](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.3) | `243` | [`e13216b`](https://github.com/HazY-Codes/Unimount/commit/e13216b1920bcbda782ddb998b15b64928a75673) | [UniMount-v2.4.3-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.4.3/UniMount-v2.4.3-KSU-WebUI.zip) | Metamodule conflict guard, bootloop breaker, fail-closed SELinux checks |
| [v2.4.2](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.2) | `242` | [`e799c6f`](https://github.com/HazY-Codes/Unimount/commit/e799c6fe384073e3d139f53651d2589cf4a6cc92) | [UniMount-v2.4.2-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.4.2/UniMount-v2.4.2-KSU-WebUI.zip) | External `known_dirs.json` catalog and expanded orphan cleanup |
| [v2.4.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.0) | `240` | [`6962436`](https://github.com/HazY-Codes/Unimount/commit/6962436092b6a2f754a73bbc1cff6da301b936a9) | [UniMount-v2.4.0-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.4.0/UniMount-v2.4.0-KSU-WebUI.zip) | Initial Knox `0x0`-safe KernelSU metamodule & WebUI |

<details>
<summary>Commit log &amp; SHA-256 checksums</summary>

| Commit | Tag | Date | Compare | SHA-256 |
| :--- | :---: | :---: | :---: | :--- |
| [`630c741`](https://github.com/HazY-Codes/Unimount/commit/630c7419acad6b800eaa46c181d02e7b65b1b8cf) | `v2.5.0` | 2026-11-22 | [`v2.4.4...v2.5.0`](https://github.com/HazY-Codes/Unimount/compare/v2.4.4...v2.5.0) | `a3d0f8da945c7c5c5bb3e8afd5c62bf51f91242f080c5cbe52920e62d56e148a` |
| [`f5cb122`](https://github.com/HazY-Codes/Unimount/commit/f5cb1220bb910c307b5d1c478e84f0ae666f2167) | `v2.4.4` | 2026-11-19 | [`v2.4.3...v2.4.4`](https://github.com/HazY-Codes/Unimount/compare/v2.4.3...v2.4.4) | `8ad4349b5cb69cc39ad20f8813ec01d456d99e5847048088583901637fd6315e` |
| [`e13216b`](https://github.com/HazY-Codes/Unimount/commit/e13216b1920bcbda782ddb998b15b64928a75673) | `v2.4.3` | 2026-11-19 | [`v2.4.2...v2.4.3`](https://github.com/HazY-Codes/Unimount/compare/v2.4.2...v2.4.3) | `df08ae625811a03c82f05c8821961468377680663302eddd0f3f5b6f2190ad64` |
| [`e799c6f`](https://github.com/HazY-Codes/Unimount/commit/e799c6fe384073e3d139f53651d2589cf4a6cc92) | `v2.4.2` | 2026-11-19 | [`v2.4.0...v2.4.2`](https://github.com/HazY-Codes/Unimount/compare/v2.4.0...v2.4.2) | `67d945954ea1b70bb50d8d5fdb3dec7f23d5bb8f4389756a77c84b403d066d09` |
| [`6962436`](https://github.com/HazY-Codes/Unimount/commit/6962436092b6a2f754a73bbc1cff6da301b936a9) | `v2.4.0` | 2026-11-16 | — | `e739d59785197b36f8a8c457da11293cf0848d03c8ed004d20f97c85eb7e8866` |

</details>

---

## Directory Structure

```text
/dev/
├── unimount_active_mounts                    # RAM-backed active mount ledger
└── unimount_conflicts                        # RAM-backed multi-module conflict ledger

/data/adb/
├── metamodule -> /data/adb/modules/unimount  # Active metamodule symlink
├── modules/unimount/
│   ├── module.prop                           # Module metadata, banner & WebUI icon paths
│   ├── banner.png                            # KernelSU Manager card banner (1260x360 PNG)
│   ├── CHANGELOG.md                          # Release and commit history
│   ├── LICENSE                               # GNU General Public License v3.0
│   ├── assets/banner.svg                     # README banner
│   ├── customize.sh                          # Conflict-guarded installer & orphan cleanup
│   ├── metamount.sh                          # Universal mount, --preflight, --soft-reboot & --unmount-all engine
│   ├── metauninstall.sh                      # KernelSU uninstall hook pruning modules.txt
│   ├── post-fs-data.sh                       # Stale lock cleanup & config initialization
│   ├── service.sh                            # Boot-ID tracked late-boot fallback
│   ├── boot-completed.sh                     # Resets bootloop guard on clean boot
│   ├── action.sh                             # KernelSU Manager action entry point
│   ├── uninstall.sh                          # Symlink & lock cleanup on removal
│   └── webroot/
│       ├── icon.png                          # KernelSU Manager action/WebUI icon (256x256 PNG)
│       ├── index.html                        # WebUI layout
│       ├── styles.css                        # Cool Slate & Periwinkle theme (3-mode + Monet)
│       ├── app.js                            # Universal root bridge, live reconcile & hygiene logic
│       └── known_dirs.json                   # Ecosystem /data/adb directory catalog
└── unimount/
    ├── config.conf                           # Runtime settings (6-key clean config)
    ├── modules.txt                           # Module ID priority order (auto) & whitelist (manual)
    ├── known_dirs.json                       # Optional user catalog overrides
    ├── active_mounts.list                    # Current-boot mount ledger
    ├── conflicts.list                        # Current-boot file collision ledger
    ├── mount.log                             # Execution and mount log
    └── mirror/
        ├── merged/                           # Composite directory mirror workspace
        └── ovstage/                          # Non-nosuid tmpfs staging workspace for OverlayFS
```

---

## Installation

1. Uninstall any other active KernelSU metamodule first (`customize.sh` aborts if another active `metamodule=1` package is detected).
2. Download the latest module ZIP from [Releases](https://github.com/HazY-Codes/Unimount/releases/latest).
3. Open **KernelSU Manager** (or **KernelSU-Next** / **APatch**).
4. Go to **Modules -> Install from storage** and flash the ZIP.
5. Soft-reboot (or full reboot). During install, UniMount creates `/data/adb/metamodule -> /data/adb/modules/unimount` if no active metamodule is linked.

---

## Configuration

Settings live in `/data/adb/unimount/config.conf` and can be changed from the **Behaviour** tab in the WebUI or a root shell:

| Variable | Default | Description |
| :--- | :---: | :--- |
| `MOUNT_BACKEND` | `auto` | `auto` (tmpfs-staged non-`nosuid` `overlayfs` when available -> `mirror_bind` fallback), `mirror_bind` (disk mirror + file bind), `tmpfs_bind` (RAM `tmpfs` mirror + stub binds, auto-fallback), `overlayfs` (read-only multi-`lowerdir` kernel overlay, auto-fallback), or `file_bind_only` (Pass-2 file binds only). |
| `MOUNT_MODE` | `auto` | `auto` mounts all eligible overlay modules (`modules.txt` pins first-wins conflict priority); `manual` mounts only IDs listed in `modules.txt` in exact order. |
| `SELINUX_MIRROR` | `1` | Clones target SELinux labels (`chcon`, fail-closed under Enforcing) and POSIX permissions before binding. |
| `LOG_VERBOSE` | `1` | Logs each bind, mirror stage, skip, and unmount to `/data/adb/unimount/mount.log`. |
| `BOOTLOOP_GUARD` | `1` | Bypasses mounts after 2 consecutive incomplete boots and arms the 60s root-cgroup soft-reboot auto-recovery watchdog; resets on boot completion, 25s post-mount health check, or via WebUI. |
| `PROTECT_CRITICAL_PATHS` | `1` | Blocks mounts over `init`, `app_process*`, `toybox`, `toolbox`, `sh`, `surfaceflinger`, `audioserver`, `cameraserver`, `netd`, `wificond`, `vdc`, `linker*`, `vold`, `*servicemanager`, and SELinux policy directories. |

*(Legacy pre-`v2.6.4` `DIR_MIRROR_INJECT=0` entries in existing `config.conf` files are still transparently mapped to `MOUNT_BACKEND=file_bind_only`.)*

---

## Skipping Modules, Soft Reboot & Emergency Detach

Skip a specific module in `auto` mode without disabling it:

```shell
touch /data/adb/modules/<module_id>/skip_unimount
```

Reconcile mounts, run a non-destructive soft-reboot readiness audit, and optionally trigger a guarded userspace soft reboot (60s root-cgroup auto-recovery watchdog, preserving ephemeral root & kernel `boot_id`):

```shell
sh /data/adb/modules/unimount/metamount.sh
sh /data/adb/modules/unimount/metamount.sh --preflight
sh /data/adb/modules/unimount/metamount.sh --soft-reboot
```

Detach all active UniMount mirrors, overlays, and file binds immediately without rebooting:

```shell
sh /data/adb/modules/unimount/metamount.sh --unmount-all
```

---

## WebUI

Open **KernelSU Manager -> Modules -> UniMount -> WebUI** to inspect system status, live **Soft-reboot readiness**, active mounts (`/dev/unimount_active_mounts` + external script/APK mounts), file collisions (`/dev/unimount_conflicts`), select `MOUNT_BACKEND`, toggle `config.conf` options, trigger live mount reconciliation or a confirmed userspace soft reboot, manage per-module `modules.txt` / `skip_unimount` / `skip_mount` flags, remove orphaned `/data/adb` folders, and read or copy logs.

To extend or override `/data/adb/<dir>` metadata without editing `webroot/known_dirs.json`, create `/data/adb/unimount/known_dirs.json`.

---

## Credits

- **NanoMount:** Core lightweight systemless bind-mount architecture.
- **Kuuky:** Creator of UniRoot and inspiration behind the UniMount name.
- **UniRoot:** Primary target environment for temporary, Knox `0x0`-safe, soft-reboot root workflows.

---

## Uninstallation

Remove UniMount from KernelSU Manager and reboot. `uninstall.sh` removes `/data/adb/metamodule` (only if it points to UniMount) along with `/dev/unimount_active_mounts`, `/dev/unimount_conflicts`, and `/data/adb/unimount/.lock`.

---

## Disclaimer & User Responsibility

UniMount executes shell scripts with root privileges (`UID 0`) and modifies runtime mount namespaces on Android devices.

- **Use at your own risk.** This software is provided **"AS IS"** without warranty of any kind, express or implied, as set forth in the [GNU General Public License v3.0](./LICENSE).
- The author and contributors are **not responsible** for bootloops, data loss, bricked devices, broken system updates, tripped Knox/warranty flags, Play Integrity / attestation failures, or any other damage resulting from installing or misconfiguring this module or third-party modules mounted by it.
- Before flashing or enabling new modules, maintain current backups and ensure you know how to enter Android Safe Mode or disable modules through your root manager.

## AI Assistance Disclosure

Portions of UniMount's shell scripts, WebUI implementation, refactoring, and documentation were drafted or refined with the assistance of AI coding tools, then reviewed, audited, and tested by the maintainer. Because this module runs as `root` (`UID 0`), users are encouraged to inspect `metamount.sh`, `customize.sh`, and `webroot/app.js` directly before flashing.

---

## License

Free software licensed under the **GNU General Public License v3.0** (`GPL-3.0-or-later`). See [LICENSE](./LICENSE).
