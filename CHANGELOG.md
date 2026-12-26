# UniMount Changelog

Full release history, commit mapping, and artifact checksums for [HazY-Codes/Unimount](https://github.com/HazY-Codes/Unimount).

> **Most recent release — [v2.7.2](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.2)**
> Hotfix for lockscreen crash after soft reboot on One UI / Galaxy S26 Ultra: removed `metamount.sh` re-entry from `boot-completed.sh`, prevented premature `resetprop sys.boot_completed 1` and redundant `--sync-ns` during Keyguard startup, and guarded `service.sh` against active soft-reboot locks.

---

## Releases

| Release | `versionCode` | Date | Commit | Package | Highlight |
| :--- | :---: | :---: | :---: | :--- | :--- |
| [v2.7.2](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.2) *(latest)* | `272` | 2026-12-26 | `main` | [UniMount-v2.7.2-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.7.2/UniMount-v2.7.2-KSU-WebUI.zip) | Hotfix: fixes lockscreen crash after soft reboot (removes `boot-completed.sh` mount trigger, waits passively for `bootanim`/`sys.boot_completed`, skips redundant `--sync-ns` when `system_server` already shares PID 1 mount ns, guards `service.sh` on `.soft_reboot.lock`) |
| [v2.7.1](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.1) | `271` | 2026-12-26 | [`3786682`](https://github.com/HazY-Codes/Unimount/commit/37866824d862f262fb50a8832954bf05986df310) | [UniMount-v2.7.1-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.7.1/UniMount-v2.7.1-KSU-WebUI.zip) | Module & capability recognition overhaul, expanded `known_dirs.json` (`sui`, `vdbackup`), watchdog self-lock & `FILE_BIND` telemetry fixes, Diagnostics Export |
| [v2.7.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.0) | `270` | 2026-12-20 | [`c8d1870`](https://github.com/HazY-Codes/Unimount/commit/c8d1870a5968a5159c62f854d113bb0be0e192f4) | [UniMount-v2.7.0-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.7.0/UniMount-v2.7.0-KSU-WebUI.zip) | Soft-reboot history & watchdog hardening, single-source `--preflight`, `ovstage` RAM guard, Pass-1 dedup, module inspector, safe update merge, `updateJson` OTA + automated Immutable Release CI & Node.js unit tests |
| [v2.6.6](https://github.com/HazY-Codes/Unimount/releases/tag/v2.6.6) | `266` | 2026-12-17 | [`9fb5012`](https://github.com/HazY-Codes/Unimount/commit/9fb50120c2c9d58f80e3053df5028408eb2d5c40) | [UniMount-v2.6.6-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.6.6/UniMount-v2.6.6-KSU-WebUI.zip) | Published release package with attached KSU WebUI ZIP (includes all `v2.6.0`–`v2.6.5` soft-reboot, mount-detection, and Hygiene improvements) |
| `v2.6.5` | `265` | 2026-12-15 | [`198df57`](https://github.com/HazY-Codes/Unimount/commit/198df57b4d05643da09373c0ef989f2cd6588fd2) | Tag only | Live-device fixes: Zygisk module classification priority (`Vector-SRX`), app-package ownership detection (`axeron`, `mmrl`, `ksuwebui`, `adaway` via `/data/system/packages.list`), and KSU `Pending Install` stub badge |
| `v2.6.4` | `264` | 2026-12-08 | [`c674d94`](https://github.com/HazY-Codes/Unimount/commit/c674d9422c7efe1e6f5d555d611328b1feb5456a) | Local build | Soft-reboot `--preflight` audit + live WebUI readiness status, KernelSU `metauninstall.sh` hook, pruned dead/redundant config switches, wrapper & scanner fallback code |
| `v2.6.3` | `263` | 2026-12-08 | [`1105174`](https://github.com/HazY-Codes/Unimount/commit/11051746393597ef5b69a98c5dcdd49bd7385837) | Local build | PID 1 global mount detection, separate External/Script mount tracking, accurate module & mount-type classification, zero-false-orphan `/data/adb` Hygiene (script-ref + live mount guards) |
| `v2.6.1` | `261` | 2026-12-02 | `main` | Local build | Soft-reboot reliability overhaul (tmpfs-staged non-`nosuid` OverlayFS, 60s root-cgroup watchdog, top-down mirror detach), raster `banner.png` + `webroot/icon.png`, Auto-mode & bootloop-guard fixes |
| `v2.6.0` | `260` | 2026-11-24 | `main` | Local build | Universal multi-backend engine (`MOUNT_BACKEND`), `.replace` & whiteout support, zero-copy large-file stub binds, unified priority & conflict ledger, WebUI soft reboot & reconcile banner |
| [v2.5.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.5.0) *(major)* | `250` | 2026-11-22 | [`630c741`](https://github.com/HazY-Codes/Unimount/commit/630c7419acad6b800eaa46c181d02e7b65b1b8cf) | [UniMount-v2.5.0-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.5.0/UniMount-v2.5.0-KSU-WebUI.zip) | Two-pass directory mirror engine, RAM mount ledger, `--unmount-all`, WebUI overhaul, GPL-3.0 |
| [v2.4.4](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.4) | `244` | 2026-11-19 | [`f5cb122`](https://github.com/HazY-Codes/Unimount/commit/f5cb1220bb910c307b5d1c478e84f0ae666f2167) | [UniMount-v2.4.4-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.4.4/UniMount-v2.4.4-KSU-WebUI.zip) | Added `assets/banner.svg`, live GitHub badges, and README restructuring |
| [v2.4.3](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.3) | `243` | 2026-11-19 | [`e13216b`](https://github.com/HazY-Codes/Unimount/commit/e13216b1920bcbda782ddb998b15b64928a75673) | [UniMount-v2.4.3-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.4.3/UniMount-v2.4.3-KSU-WebUI.zip) | Single-metamodule conflict guard, Safe Mode & bootloop circuit breaker, fail-closed SELinux verification |
| [v2.4.2](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.2) | `242` | 2026-11-19 | [`e799c6f`](https://github.com/HazY-Codes/Unimount/commit/e799c6fe384073e3d139f53651d2589cf4a6cc92) | [UniMount-v2.4.2-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.4.2/UniMount-v2.4.2-KSU-WebUI.zip) | Externalized `webroot/known_dirs.json` catalog, dynamic `/data/adb` resolver, expanded orphan cleanup |
| [v2.4.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.0) | `240` | 2026-11-16 | [`6962436`](https://github.com/HazY-Codes/Unimount/commit/6962436092b6a2f754a73bbc1cff6da301b936a9) | [UniMount-v2.4.0-KSU-WebUI.zip](https://github.com/HazY-Codes/Unimount/releases/download/v2.4.0/UniMount-v2.4.0-KSU-WebUI.zip) | Initial Knox `0x0`-safe KernelSU metamodule, SELinux context mirroring, and offline WebUI |

---

## Commit History

| Commit | Linked Release | Date | Diff | Summary |
| :--- | :--- | :---: | :---: | :--- |
| [`3786682`](https://github.com/HazY-Codes/Unimount/commit/37866824d862f262fb50a8832954bf05986df310) | [v2.7.1](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.1) | 2026-12-26 | [`c8d1870...3786682`](https://github.com/HazY-Codes/Unimount/compare/c8d1870a5968a5159c62f854d113bb0be0e192f4...37866824d862f262fb50a8832954bf05986df310) | `[v2.7.1] feat(webui,engine): overhaul module & capability recognition, fix watchdog self-lock & late-load boot fallback, add diagnostics export` |
| [`c8d1870`](https://github.com/HazY-Codes/Unimount/commit/c8d1870a5968a5159c62f854d113bb0be0e192f4) | [v2.7.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.0) | 2026-12-20 | [`9fb5012...c8d1870`](https://github.com/HazY-Codes/Unimount/compare/9fb50120c2c9d58f80e3053df5028408eb2d5c40...c8d1870a5968a5159c62f854d113bb0be0e192f4) | `[v2.7.0] feat(soft-reboot,engine,webui,ci): harden watchdog & history, add ovstage RAM guard, module inspector, updateJson & release workflow` |
| [`9fb5012`](https://github.com/HazY-Codes/Unimount/commit/9fb50120c2c9d58f80e3053df5028408eb2d5c40) | [v2.6.6](https://github.com/HazY-Codes/Unimount/releases/tag/v2.6.6) | 2026-12-17 | [`198df57...9fb5012`](https://github.com/HazY-Codes/Unimount/compare/198df57b4d05643da09373c0ef989f2cd6588fd2...9fb50120c2c9d58f80e3053df5028408eb2d5c40) | `[v2.6.6] release: bump to v2.6.6 (266) for full release package` |
| [`198df57`](https://github.com/HazY-Codes/Unimount/commit/198df57b4d05643da09373c0ef989f2cd6588fd2) | `v2.6.5` | 2026-12-15 | [`c674d94...198df57`](https://github.com/HazY-Codes/Unimount/compare/c674d9422c7efe1e6f5d555d611328b1feb5456a...198df57b4d05643da09373c0ef989f2cd6588fd2) | `[v2.6.5] fix(webui,hygiene): fix Zygisk classification, add app-package dir ownership & pending stub badge` |
| [`c674d94`](https://github.com/HazY-Codes/Unimount/commit/c674d9422c7efe1e6f5d555d611328b1feb5456a) | `v2.6.4` | 2026-12-08 | [`1105174...c674d94`](https://github.com/HazY-Codes/Unimount/compare/11051746393597ef5b69a98c5dcdd49bd7385837...c674d9422c7efe1e6f5d555d611328b1feb5456a) | `[v2.6.4] feat(soft-reboot,cleanup): add --preflight & metauninstall.sh, prune dead config/code` |
| [`1105174`](https://github.com/HazY-Codes/Unimount/commit/11051746393597ef5b69a98c5dcdd49bd7385837) | `v2.6.3` | 2026-12-08 | [`v2.5.0...1105174`](https://github.com/HazY-Codes/Unimount/compare/v2.5.0...11051746393597ef5b69a98c5dcdd49bd7385837) | `[v2.6.3] fix(webui,engine): fix mount detection, classification, and orphan hygiene` |
| [`630c741`](https://github.com/HazY-Codes/Unimount/commit/630c7419acad6b800eaa46c181d02e7b65b1b8cf) | [v2.5.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.5.0) | 2026-11-22 | [`v2.4.4...v2.5.0`](https://github.com/HazY-Codes/Unimount/compare/v2.4.4...v2.5.0) | `[v2.5.0] feat(engine,webui): add 2-pass directory mirror engine, RAM mount ledger, M3 Expressive WebUI, and GPL-3.0 license` |
| [`f5cb122`](https://github.com/HazY-Codes/Unimount/commit/f5cb1220bb910c307b5d1c478e84f0ae666f2167) | [v2.4.4](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.4) | 2026-11-19 | [`v2.4.3...v2.4.4`](https://github.com/HazY-Codes/Unimount/compare/v2.4.3...v2.4.4) | `[v2.4.4] docs(readme): add hero SVG banner, live GitHub badges, and typing tagline header` |
| [`e13216b`](https://github.com/HazY-Codes/Unimount/commit/e13216b1920bcbda782ddb998b15b64928a75673) | [v2.4.3](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.3) | 2026-11-19 | [`v2.4.2...v2.4.3`](https://github.com/HazY-Codes/Unimount/compare/v2.4.2...v2.4.3) | `[v2.4.3] feat(safety): add metamodule conflict, bootloop, and SELinux mount safeguards` |
| [`e799c6f`](https://github.com/HazY-Codes/Unimount/commit/e799c6fe384073e3d139f53651d2589cf4a6cc92) | [v2.4.2](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.2) | 2026-11-19 | [`v2.4.0...v2.4.2`](https://github.com/HazY-Codes/Unimount/compare/v2.4.0...v2.4.2) | `[v2.4.2] refactor(webui): generalize KNOWN_ADB_DIRS and fix orphan cleanup` |
| [`6962436`](https://github.com/HazY-Codes/Unimount/commit/6962436092b6a2f754a73bbc1cff6da301b936a9) | [v2.4.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.0) | 2026-11-16 | — | `Initial commit` |

---

## Detailed Release Notes

### [v2.7.2](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.2) — 2026-12-26

- **Lockscreen Crash Hotfix After Soft Reboot (`boot-completed.sh`, `metamount.sh`, `service.sh`):**
  - Removed the `v2.7.1` `metamount.sh` invocation from `boot-completed.sh` — `ksud` runs `boot-completed.sh` right as the lockscreen appears after `ctl.restart zygote`, and remounting overlays during Keyguard/SystemUI startup could crash the lockscreen.
  - Updated the soft-reboot watchdog in `metamount.sh` to wait passively for `init.svc.bootanim` to stop and `system_server` to naturally assert `sys.boot_completed=1` (instead of immediately calling `resetprop sys.boot_completed 1` mid-Keyguard startup).
  - Skipped redundant `--sync-ns` calls in the watchdog when the restarted `system_server` already shares PID 1's mount namespace.
  - Guarded `service.sh` against running while `.soft_reboot.lock` is held by an active soft-reboot watchdog.

### [v2.7.1](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.1) — 2026-12-26

- **Module & Capability Recognition Overhaul (`webroot/app.js`, `webroot/index.html`, `webroot/styles.css`, `webroot/known_dirs.json`):**
  - Expanded `SCAN_SCRIPT` to detect `webroot/`, `action.sh`, `sepolicy.rule`, `system.prop`, `bin/`, `system/etc/hosts`, and boot lifecycle scripts (`service.sh`, `post-fs-data.sh`, `post-mount.sh`, `boot-completed.sh`).
  - Upgraded `classifyModule()` to distinguish `Overlay · /partition`, `Zygisk Provider`, `Zygisk`, `APK / Script Mount`, `Daemon / Service`, `System Prop`, `SEPolicy`, `WebUI / Action`, and `Pending Install`, paired with subtle capability pills (`Hosts`, `WebUI`, `Action`, `SEPolicy`, `SysProp`, `CLI`) and new `Zygisk` & `Service` filter chips.
  - Expanded `webroot/known_dirs.json` (42 entries) with `sui` (RikkaApps Sui), `vdbackup`, `zygisk_detach`, `playcurl`, `encore`, and `integritybox`.
  - Pruned dead legacy `SR_READY`/`SR_REASON`/`SR_WATCHDOG` fallback code in `parseScanOutputData()`.
- **Watchdog & Late-Load Reliability Fixes (`metamount.sh`, `boot-completed.sh`, `customize.sh`):**
  - Fixed false `preflight: warn` in the post-soft-reboot watchdog (`_UNIMOUNT_PREFLIGHT_IGNORE_SR_PID` prevents `--preflight` from treating the watchdog's own `.soft_reboot.lock` as a blocker).
  - Fixed watchdog `ns_mounts` telemetry to count tracked `FILE_BIND` mounts (such as `/system/etc/hosts`) in `system_server`'s mount namespace alongside overlays and mirrors.
  - Added late-load auto-mount reconciliation fallback in `boot-completed.sh` when `service.sh` was skipped on UniRoot / late-load KSU re-entry.
  - Added automatic migration & pruning of deprecated `SKIP_ZYGISK_ONLY` / `DIR_MIRROR_INJECT` keys in `customize.sh`.
- **Diagnostics Export (`webroot/index.html`, `webroot/app.js`):**
  - Added one-tap **Export** button (`#btn-export-diag`) in Diagnostics to copy a structured snapshot (system info, `--preflight`, `config.conf`, active ledger, conflicts, `soft_reboot.history`, and tail of `mount.log`).

### [v2.7.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.7.0) — 2026-12-20

- **Soft-Reboot Watchdog & Telemetry Hardening (`metamount.sh`):**
  - Eliminated the parent/child `.soft_reboot.lock/pid` overwrite race so the detached watchdog child owns its PID lock exclusively.
  - Added durable 20-line rolling history (`/data/adb/unimount/soft_reboot.history`) recording elapsed recovery seconds, `init.svc.bootanim` completion, surviving `system_server` namespace mount count, post-restart `--preflight` status, and recovery `zygote` PID.
- **Mount Engine Efficiency & RAM Safety (`metamount.sh`):**
  - Added `register_mirror_candidate()` to deduplicate Pass-1 ancestors (`O(unique ancestors)`) before `has_child_submounts()`.
  - Added `ovstage_has_ram_headroom()` checking `/proc/meminfo` `MemAvailable` (`>= 64 MB` floor, delta `<= 25%` of available RAM) before `tmpfs` `ovstage` staging, falling back cleanly per ancestor to `mirror_bind` and reporting fallback counts in `[SUMMARY]`.
- **WebUI Single-Source Pre-Flight, Inspector & Safe Merge (`webroot/`):**
  - Replaced duplicated pre-flight shell logic in `SCAN_SCRIPT` with direct `metamount.sh --preflight` invocation (`parsePreflightOutput()`), added on-demand **Check** and **Re-check** buttons, and added a 5th Diagnostics tab (`Soft-reboot`) reading `soft_reboot.history`.
  - Added expandable per-module `<details class="mod-details">` inspector showing active UniMount & external mounts, full won/lost conflict lists, and lazy on-demand overlay file listing.
  - Upgraded `modules_update` merging to atomic backup-and-swap preserving `skip_unimount`/`disable` flags and rolling back automatically if `mv` fails.
- **Release Automation, OTA & Test Suite (`module.prop`, `action.sh`, `.github/workflows/`, `tests/webui.test.js`):**
  - Added KernelSU Manager `updateJson` in `module.prop` and dynamic `VERSION` reading in `action.sh`.
  - Added `.github/workflows/release.yml` (tag-triggered Immutable Release pipeline publishing ZIP + `SHA256SUMS.txt` + `update.json` via draft → upload → publish) and hardened `.github/workflows/audit.yml` with POSIX bashism, LF-only, cross-file version parity, and `node tests/webui.test.js` gates.

### [v2.6.6](https://github.com/HazY-Codes/Unimount/releases/tag/v2.6.6) — 2026-12-17

- **Immutable-Release Packaging Cut (`v2.6.6`, `versionCode=266`):**
  - Published as a full GitHub Release with `UniMount-v2.6.6-KSU-WebUI.zip` attached via draft-upload-publish so immutable release verification covers the flashable archive.
  - Bundles all `v2.6.0`–`v2.6.5` features and fixes: tmpfs-staged non-`nosuid` OverlayFS, 60s root-cgroup soft-reboot watchdog + `--preflight`, `metauninstall.sh`, PID 1 mount & external script-mount detection, Zygisk/pending-stub classification, and `/data/system/packages.list` app-owned `/data/adb` Hygiene.

### v2.6.5

- **Real-Device Module Classification Fixes (`webroot/app.js`):**
  - Prioritized `Zygisk` classification ahead of `isApkScript` / `mountedExternally` and stopped flagging companion `manager.apk`/`daemon.apk` files inside Zygisk modules (`zygisk/` present) as `__APKSCRIPT=1`, fixing `Vector-SRX` (`zygisk_vector`) so it renders as `Zygisk` + `External Mount · 1` instead of `APK / Script Mount`.
  - Detected freshly-flashed KernelSU `update` stub directories (`__PENDING_STUB=1`) so unmerged pending modules display a clear `Pending Install` badge instead of a generic `Module` label.
- **App-Package `/data/adb` Ownership Detection (`webroot/known_dirs.json`, `webroot/app.js`):**
  - Added fast `/data/system/packages.list` package scanning (`PKG|<pkg>`, fallback `pm list packages -3`) to `===ADB_HINTS===` and `expectedPackages` support in `webroot/known_dirs.json` (36 entries, including `axeron` -> `frb.axeron.manager`, `mmrl`, `ksuwebui`, and `adaway`).
  - App-owned `/data/adb` directories now display `Active` with an `App: <package>` badge in Hygiene (and are excluded from false standalone/orphan cards) while still catching genuinely uninstalled app directories as confirmed `Orphan`s.

### v2.6.4

- **Added — Soft-Reboot Pre-Flight & Live Readiness Telemetry (`metamount.sh`, `action.sh`, `webroot/`):**
  - Added read-only, lock-free `metamount.sh --preflight` (`preflight`) action verifying `/system/bin/app_process64` (or `app_process`) executability, non-`nosuid` `/system/bin` under SELinux `Enforcing`, `setprop`, active watchdog lock state, and `setsid` + writable root-cgroup detachment (`READY: ...` exit `0`, `BLOCKED: ...` exit `1`), automatically printed after mount reconciliation in `action.sh`.
  - Added live `SR_READY` / `SR_REASON` / `SR_WATCHDOG` / `SR_LAST` telemetry to WebUI `SCAN_SCRIPT`, surfaced in an always-visible **Soft-reboot readiness** row (`#sys-softreboot`) on the Status card and a color-coded pre-flight status summary (`#sr-dialog-status`) inside the Soft Reboot confirmation dialog.
- **Added — KernelSU Metamodule Uninstall Hook (`metauninstall.sh`, `customize.sh`, `.github/workflows/audit.yml`):**
  - Added `metauninstall.sh` to atomically prune uninstalled module IDs from `/data/adb/unimount/modules.txt` and log `[METAUNINSTALL]` entries to `mount.log`.
- **Removed — Dead, No-Op & Redundant Controls/Code (`metamount.sh`, `post-fs-data.sh`, `customize.sh`, `webroot/`):**
  - Removed the no-op `SKIP_ZYGISK_ONLY` config key and WebUI switch (modules without partition folders are already skipped unconditionally).
  - Removed the redundant `DIR_MIRROR_INJECT` config toggle (`MOUNT_BACKEND=file_bind_only` already controls file-bind-only mode cleanly; legacy `DIR_MIRROR_INJECT=0` in existing `config.conf` files remains transparently mapped to `file_bind_only` for seamless upgrades).
  - Removed dead `BINDCOUNT`/`MIRRORCOUNT` fallback `awk` counters from `SCAN_SCRIPT`, the redundant 1-line `propagate_to_live_namespaces()` wrapper in `metamount.sh`, and the duplicate **Check for updates** footer link + unused `.card-footer-note`/`.text-link` CSS from the Behaviour tab.

### v2.6.3

- **Mount Detection Overhaul (`webroot/app.js`, `metamount.sh`):**
  - Switched `SCAN_SCRIPT` and `/proc/mounts` diagnostics to read PID 1's global mount namespace (`/proc/1/mountinfo` / `/proc/1/mounts`) before falling back to `/proc/self/*`, preventing isolated WebUI namespaces from hiding active mounts.
  - Fixed KPI vs Active Mounts ledger mismatch and OverlayFS/`TMPFS_MIRROR` double-counting by trusting authoritative 0-byte ledgers for the current boot and excluding internal `/unimount/mirror/` staging mountpoints during fallback scans.
  - Added dedicated `===EXTERNAL_MOUNTS===` discovery to detect and display non-UniMount script/APK bind-mounts (e.g., Morphe/ReVanced APKs, Re-Malwack hosts binds) separately from UniMount-managed mounts with `EXTERNAL · Script/APK` badges.
  - Updated `metamount.sh` `[SUMMARY]` telemetry to report exact per-type mount counts (`OVERLAYFS`, `DIR_MIRROR`, `TMPFS_MIRROR`, `FILE_BIND`), skipped literally-empty placeholder partition folders, and extended `check_soft_reboot_needed()` to cover RRO `*/overlay` and ancestor `etc/{permissions,sysconfig}` mirrors.
- **Mount & Module Classification Fixes (`webroot/app.js`, `webroot/styles.css`):**
  - Replaced the generic `Zygisk / Service` catch-all with accurate module roles: `Metamodule` (hiding self-sabotage toggles on `unimount`), non-empty partition overlays, `APK / Script Mount`, `Zygisk`, `Service / Script`, and `Standalone Dir` / `Orphan Data`.
  - Separated per-module mount badges into exact UniMount mount breakdowns (`Mounted · 1 overlay`, `1 dir mirror`, `1 tmpfs mirror`, `2 binds`) vs `External Mount · N`, plus `Auto` / `Pinned` / `Whitelisted` / `Not whitelisted` indicators.
  - Fixed `modules_update` scan collisions so pending updates no longer overwrite live installed module metadata, overlays, or flags.
  - Hardened WebUI status hero (`Disabled`, `Removing`, `Stand-down`, alert icon when degraded), boot-ID-verified `ledger`/`conflicts` log views, `tail -n 500` cap on `mount.log`, `df -Ph` single-line storage parsing, and `buildUniMountExec()` so foreign metamodules are never invoked.
- **Orphan Detection & `/data/adb` Hygiene Hardening (`webroot/app.js`, `webroot/known_dirs.json`, `customize.sh`):**
  - Expanded `CORE_ADB_DIRS` (`sukisu`, `bin`, `backups`) and `webroot/known_dirs.json` (35 ecosystem directory mappings including `yukizygisk`, `vector`, `Re-Malwack`, `bindhosts`, `morphe`, `revanced`, `pif`, `shamiko`, `susfs4ksu`, `box`, `gs`, etc., with `matchSuffixes` support for `*-morphe`/`*-revanced`).
  - Added live `===ADB_HINTS===` ownership detection (active mounts under `/data/adb/<dir>` and live `/data/adb/modules/*/*.sh` script references) plus a generic noise-token filter (`com`, `app`, `android`, etc.) to prevent false orphans and false matches.
  - Distinguished **Confirmed Orphans** (red `Orphan` badge — known catalog dir whose module is absent) from **Unmatched** directories (amber `Unmatched` badge), sorted Hygiene rows (`Orphan` -> `Unmatched` -> `Active` -> `Core`) with `Owner:` / `Script:` / `Mounted` badges, and added active-mount deletion guards in both WebUI and `customize.sh`.

### v2.6.1

- **Soft-Reboot Reliability & Non-`nosuid` Tmpfs-Staged OverlayFS (`metamount.sh`):**
  - **Tmpfs-Staged OverlayFS (`$MIRROR_ROOT/ovstage`):** `MOUNT_BACKEND=auto` now prefers read-only `overlayfs` when `/proc/filesystems` supports `overlay`, staging module deltas in a non-`nosuid` `tmpfs` (`ovstage`) so Samsung `f2fs` `inlinecrypt` partitions never reject `lowerdir=` with `EINVAL` and `/system/bin` never inherits `MNT_NOSUID` (fixing SELinux `init -> zygote` `zygote_exec` transition blocks during soft reboot).
  - **Executable Bind-Mount Hardening in `mirror_bind`:** When falling back to `mirror_bind`, stock executables (`-x`, `*/bin/*`, `*/xbin/*`, and `*_exec:*` SELinux labels) are always bind-mounted read-only from stock partitions instead of copied onto `nosuid` `/data`, failing closed if an `*_exec` bind fails.
  - **Top-Down Mirror Detach (`detach_mirror_target`):** Unmounts mirror roots before inner submounts so `/system/bin/toybox` is never unmounted onto a 0-byte stub (`ENOEXEC`).
  - **Root-Cgroup-Detached Soft Reboot Watchdog (`--soft-reboot`, `--sync-ns`):** Pre-flight checks `/system/bin` for `nosuid`, detaches the 60-second watchdog into a new session (`setsid`) and root cgroup (`/sys/fs/cgroup/cgroup.procs`) so `setprop ctl.restart zygote` cannot SIGKILL it, gives WebUI 1 second grace before restarting Zygote (never calling `stop`/`start` to preserve foldable HWC displays), syncs mount namespaces via `--sync-ns` on recovery, and auto-detaches all mounts + restarts Zygote if `system_server` fails to stabilize.
- **KernelSU / SukiSU Manager Banner & Icons (`banner.png`, `webroot/icon.png`, `module.prop`):**
  - Added native raster `banner.png` (`1260x360` PNG) and `webroot/icon.png` (`256x256` PNG) and wired `banner=banner.png`, `actionIcon=webroot/icon.png`, and `webuiIcon=webroot/icon.png` in `module.prop` so Android `BitmapFactory`-based module cards render cleanly.
- **Auto Mode, Bootloop Guard & WebUI Hardening (`boot-completed.sh`, `webroot/`):**
  - Fixed `boot-completed.sh` silently clearing an active `.bypass_boot_id` on the same boot so WebUI accurately displays the `Guard Bypassed` banner with a one-tap **Reset & Mount** action.
  - Promoted **Soft reboot** as the primary Status quick action, added a live Auto/Manual mode hint bar on the Modules tab, added `Auto`, `Removing`, and `Script / APK Mount` badges, dynamically labeled the per-module toggle `Priority pin` (Auto) vs `Whitelist` (Manual), and added automatic debounced mount reconciliation after config or module toggle changes.
  - Hardened `webroot/app.js` and `webroot/styles.css`: fixed `guardBypassed` false positives when `.boot_fail_count >= 2` without `.bypass_boot_id`, serialized config/`modules.txt` writes (`enqueueWrite`, `.modules.$$.tmp`, safe newline append) with `scanSeq`-gated refreshes and queued follow-up reconciles, protected `/data/adb/{uniroot,dfroot,ghostlock}` in `CORE_ADB_DIRS`, increased `--soft-reboot` timeout to 20s with abort reason toasts, fixed `SCAN_SCRIPT`/`escapeHtml(0)`/`WHITELIST` comment edge cases, and added `select` focus styling.

### v2.6.0

- **Universal Multi-Backend Mount Engine (`MOUNT_BACKEND` in `config.conf`, `metamount.sh`, `customize.sh`, `post-fs-data.sh`):**
  - Added `MOUNT_BACKEND=auto|mirror_bind|tmpfs_bind|overlayfs|file_bind_only` with **Ephemeral-First** `auto -> mirror_bind` resolution and runtime environment telemetry (`UniRoot`, `DFRoot`, `GhostLock`, `KernelSU`, `APatch`, `Magisk`, `early-boot` vs `late-load`).
  - Added `tmpfs_bind` (`TMPFS_MIRROR`) RAM-backed composite directory mirrors with automatic per-directory fallback to disk `mirror_bind` when `tmpfs` mount or `Enforcing` SELinux `chcon` is rejected.
  - Added `overlayfs` (`OVERLAYFS`) read-only multi-`lowerdir` kernel overlay mounts (`mount -t overlay overlay -o ro,lowerdir=...`) with automatic per-directory fallback to `mirror_bind` when the kernel lacks `overlay` support or a module uses `c 0 0` whiteouts / `.replace` opaque folders.
  - Added `file_bind_only` stealth mode (skips Pass 1 directory mirroring and applies Pass 2 `FILE_BIND` mounts only).
- **Audited Mount Engine & Ephemeral-Root Lifecycle Enhancements (`metamount.sh`, `service.sh`, `boot-completed.sh`):**
  - **Recursive Mirror Bind (`rbind`) & Child Submount Verification:** Step 4 of `build_and_mount_mirror_anc` mounts composite mirrors with `mount -o rbind` and explicitly verifies/attaches every inner subdirectory and stub-file bind mount (`$INNER_BINDS`) onto the target partition (`remount,ro,bind`), rolling back cleanly if any child mount fails.
  - **Global PID 1 & Live Userspace Mount Namespace Sync (`nsenter`):** Enforces execution inside PID 1's global mount namespace (`nsenter -t 1 -m`) and propagates late-load active mounts (and `--unmount-all` / reconcile detaches) into isolated `zygote`, `zygote64`, and `system_server` mount namespaces (`[NS_SYNC]`).
  - **Late-Load `boot-completed.sh` Race Fix & Guarded `--soft-reboot` Watchdog:** Added `.lateload_guard_pending` so `boot-completed.sh` defers guard reset on ephemeral late-load sessions until the 25-second `system_server` watchdog completes, `service.sh` re-entry when active ledgers are empty, automatic framework/app reload detection (`.soft_reboot_needed`), and `metamount.sh --soft-reboot` with a 45-second `system_server` stability watchdog that auto-detaches overlays and recovers userspace on failure.
  - **`.replace` Opaque Directories & `c 0 0` Whiteouts:** Added Pass 1 discovery and composition support for `.replace` marker files (`[OPAQUE_DIR]`) and character device whiteouts (`[WHITEOUT]`), hiding stock files, symlinks, and subdirectories cleanly.
  - **Zero-Copy Large-File Stub Binds (`> 256 KB`):** Regular files `> 256 KB` inside `DIR_MIRROR` (and all regular files inside `TMPFS_MIRROR`) are bind-mounted read-only onto 0-byte SELinux-labeled stubs instead of copied, with safe unmount-before-unlink guards during multi-module composition.
  - **Unified First-Wins Priority & Conflict Ledger:** Unified Pass 1 (`DIR_MIRROR`, `TMPFS_MIRROR`, `OVERLAYFS`) and Pass 2 (`FILE_BIND`) module evaluation order (`modules.txt` order in `manual` mode; sorted module IDs in `auto` mode) under first-wins priority, logging collisions to `[CONFLICT]`, `/data/adb/unimount/conflicts.list`, and `/dev/unimount_conflicts`.
- **Shell Engine Refactor & Hardening (`metamount.sh`, `customize.sh`, `post-fs-data.sh`, `service.sh`, `boot-completed.sh`, `action.sh`, `uninstall.sh`):**
  - Added a `busybox awk` fallback shim (for KSU/APatch/Magisk) and pure POSIX `get_selinux_ctx` so scripts never fail when `/system/bin/awk` is absent.
  - Hardened `.lock` acquisition with atomic `mv` stale-lock reclamation, positive numeric PID validation, and PID-verified `EXIT`/`INT`/`TERM` trap cleanup that exits properly on signals.
  - Added active foreign-metamodule and `disable`/`remove` stand-down checks before creating runtime directories across `metamount.sh`, `post-fs-data.sh`, `service.sh`, `boot-completed.sh`, and `action.sh`.
  - Fixed a POSIX `grep -c ... || echo 0` bug that emitted a double zero (`0\n0`) when active mirror or bind counts were zero.
  - Replaced `. "$CONF_DIR/config.conf"` sourcing with an EOF-safe `KEY=VALUE` parser (`load_config`) restricted to the 8 supported config keys.
  - Consolidated duplicated `/proc/self/mountinfo` / `/proc/mounts` queries and unmount loops into shared `read_mount_table`, `umount_one`, and `umount_under_prefix` helpers, and verified `system_server` PID stability in the detached 25s late-load health check.
- **WebUI Redesign & Universal Controls (`webroot/`):**
  - Replaced blur/glass styling with a flat Cool Slate & Periwinkle utility interface featuring a status hero card, 2-column stat tiles, collapsible environment details (Android version, ABI list, Seccomp status), hairline-outlined behaviour cards with Material 3 switches, and a bottom navigation bar.
  - Added 3-mode theming (`System`, `Light`, `Dark`) with acyclic KernelSU Monet dynamic color binding (`localStorage` persisted) and top-bar theme cycling.
  - Added a Universal Root Bridge (`window.ksu`, `window.apatch`, `window.$unimount`), Mount Backend selector (`MOUNT_BACKEND`), live **Configuration changed -> Reconcile now** banner, late-load **Userspace soft reboot recommended** banner, confirmed userspace **Soft reboot** (`metamount.sh --soft-reboot` with 45s auto-recovery watchdog), per-module conflict badges & `Conflicts` filter chip, and a 4-tab Diagnostics viewer (`mount.log`, `Active ledger`, `Conflicts`, `/proc/mounts`).
  - Hardened `webroot/app.js`: added `busybox awk` fallback, `/proc/self/mountinfo` + full Safe Mode checks, newline padding after every `cat` in `SCAN_SCRIPT`, `errno` verification before success toasts, disabled root controls when offline, `grep --` option guards, and `ksuExec` timer cleanup.
- **Documentation:**
  - Added `CHANGELOG.md` with Shizuku+-style release and commit tables, cleaned up `README.md`, and added explicit Responsibility and AI Assistance disclaimers.

---

### [v2.5.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.5.0) — 2026-11-22

- **Two-Pass Hybrid Mount Engine (`metamount.sh`):**
  - Pass 1 (`DIR_MIRROR_INJECT=1`) composes minimal-ancestor directory mirrors in `/data/adb/unimount/mirror/merged`, bind-mounting untouched sibling subdirectories read-only and merging module additions with mirrored SELinux contexts and POSIX permissions.
  - Pass 2 (`FILE_BIND`) bind-mounts remaining existing-file overrides.
  - Added SAR cross-partition symlink routing (`/system/{vendor,product,system_ext,odm}` -> real partition roots) and a detached 25s post-mount `system_server` health check for late-load ephemeral root.
- **RAM-Synced Mount Ledger & Emergency Detach:**
  - Synced active `DIR_MIRROR` and `FILE_BIND` entries between `/dev/unimount_active_mounts` and `/data/adb/unimount/active_mounts.list`.
  - Added lock-guarded `metamount.sh --unmount-all`, expanded SELinux policy directory protection, and `[SUMMARY]` run telemetry.
- **WebUI & License:**
  - Added Active Mounts Ledger viewer, `<dialog>` unmount confirmation, all 7 `config.conf` toggles, segmented log viewer, and verbatim GNU GPL v3.0 (`LICENSE`).
- **SHA-256 (`UniMount-v2.5.0-KSU-WebUI.zip`):** `a3d0f8da945c7c5c5bb3e8afd5c62bf51f91242f080c5cbe52920e62d56e148a`
- **Compare:** [`v2.4.4...v2.5.0`](https://github.com/HazY-Codes/Unimount/compare/v2.4.4...v2.5.0)

---

### [v2.4.4](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.4) — 2026-11-19

- Added `assets/banner.svg`, live GitHub release/commit/download badges, and restructured `README.md`.
- Synchronized `v2.4.4` (`versionCode=244`) across scripts, WebUI, and metadata.
- **SHA-256 (`UniMount-v2.4.4-KSU-WebUI.zip`):** `8ad4349b5cb69cc39ad20f8813ec01d456d99e5847048088583901637fd6315e`
- **Compare:** [`v2.4.3...v2.4.4`](https://github.com/HazY-Codes/Unimount/compare/v2.4.3...v2.4.4)

---

### [v2.4.3](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.3) — 2026-11-19

- Added single-metamodule conflict abort guard and competing mount-engine warnings in `customize.sh`.
- Added Safe Mode bypass, per-`boot_id` bootloop circuit breaker (`BOOTLOOP_GUARD`), and `boot-completed.sh` reset.
- Added critical system path protection (`PROTECT_CRITICAL_PATHS`), strict Enforcing SELinux fail-closed `chcon` checks, POSIX permission/owner mirroring, `remount,ro,bind`, and atomic `.lock` PID guard.
- Added soft-reboot stale mount reconciliation via `active_mounts.list` and `boot_id` tracking in `service.sh`.
- **SHA-256 (`UniMount-v2.4.3-KSU-WebUI.zip`):** `df08ae625811a03c82f05c8821961468377680663302eddd0f3f5b6f2190ad64`
- **Compare:** [`v2.4.2...v2.4.3`](https://github.com/HazY-Codes/Unimount/compare/v2.4.2...v2.4.3)

---

### [v2.4.2](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.2) — 2026-11-19

- Expanded `cleanup_orphan_dir` allowlist in `customize.sh`.
- Replaced hardcoded directory lists in `webroot/app.js` with `CORE_ADB_DIRS`, `webroot/known_dirs.json`, optional `/data/adb/unimount/known_dirs.json` overrides, and dynamic `module.prop` resolution.
- **SHA-256 (`UniMount-v2.4.2-KSU-WebUI.zip`):** `67d945954ea1b70bb50d8d5fdb3dec7f23d5bb8f4389756a77c84b403d066d09`
- **Compare:** [`v2.4.0...v2.4.2`](https://github.com/HazY-Codes/Unimount/compare/v2.4.0...v2.4.2)

---

### [v2.4.0](https://github.com/HazY-Codes/Unimount/releases/tag/v2.4.0) — 2026-11-16

- Initial Knox `0x0`-safe KernelSU metamodule (`id=unimount`, `metamodule=1`) with SELinux context mirroring, auto/manual mount modes, Zygisk-only skipping, `/data/adb/metamodule` symlink wiring, and offline KSU WebUI.
- **SHA-256 (`UniMount-v2.4.0-KSU-WebUI.zip`):** `e739d59785197b36f8a8c457da11293cf0848d03c8ed004d20f97c85eb7e8866`
