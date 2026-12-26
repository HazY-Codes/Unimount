/* SPDX-License-Identifier: GPL-3.0-or-later */
(function () {
  "use strict";

  const APP_VERSION = "v2.7.1";
  const APP_VERSION_CODE = "271";
  const THEME_STORAGE_KEY = "unimount.theme";
  const DYNAMIC_STORAGE_KEY = "unimount.dynamicColor";
  const THEME_MODES = ["system", "light", "dark"];
  const MOUNT_BACKENDS = ["auto", "mirror_bind", "tmpfs_bind", "overlayfs", "file_bind_only"];
  const CONFIG_SWITCH_IDS = [
    "cfg-mount-backend",
    "cfg-manual-mode",
    "cfg-selinux-mirror",
    "cfg-bootloop-guard",
    "cfg-protect-critical",
    "cfg-log-verbose"
  ];

  let cbSeq = 0;
  let toastTimer = null;

  const $ = (id) => (typeof document !== "undefined" ? document.getElementById(id) : null);
  const setText = (id, val) => {
    const el = $(id);
    if (el) el.textContent = val;
  };

  function getRootBridge() {
    if (typeof window === "undefined") return null;
    if (typeof window.ksu !== "undefined" && typeof window.ksu.exec === "function") return window.ksu;
    if (typeof window.apatch !== "undefined" && typeof window.apatch.exec === "function") return window.apatch;
    if (typeof window.$unimount !== "undefined" && typeof window.$unimount.exec === "function") return window.$unimount;
    return null;
  }

  // Universal root shell bridge (KernelSU / KernelSU-Next / APatch / MMRL: 3-arg callback, 2-arg callback, or sync return)
  function ksuExec(command, timeoutMs) {
    const limit = typeof timeoutMs === "number" && timeoutMs > 0 ? timeoutMs : 8000;
    return new Promise((resolve) => {
      const bridge = getRootBridge();
      if (!bridge) {
        resolve({ errno: 127, stdout: "", stderr: "root WebUI bridge not detected" });
        return;
      }

      const cbName = "__unimount_cb_" + (++cbSeq) + "_" + Date.now();
      let settled = false;
      let timerId = null;

      const finish = (errno, stdout, stderr) => {
        if (settled) return;
        settled = true;
        if (timerId !== null) clearTimeout(timerId);
        delete window[cbName];
        const code = Number(errno);
        resolve({
          errno: Number.isFinite(code) ? code : 0,
          stdout: String(stdout || ""),
          stderr: String(stderr || "")
        });
      };

      window[cbName] = finish;
      timerId = setTimeout(() => finish(124, "", "root bridge exec timed out"), limit);

      try {
        const ret = bridge.exec(command, "{}", cbName);
        if (typeof ret === "string") finish(0, ret, "");
      } catch (_err) {
        try {
          const ret2 = bridge.exec(command, cbName);
          if (typeof ret2 === "string") finish(0, ret2, "");
        } catch (err2) {
          finish(1, "", String(err2));
        }
      }
    });
  }

  function showToast(msg) {
    const bridge = getRootBridge();
    if (bridge && typeof bridge.toast === "function") {
      try {
        bridge.toast(msg);
        return;
      } catch (_e) {}
    }
    const box = $("toast-box");
    if (!box) return;
    box.textContent = msg;
    box.classList.add("show");
    if (toastTimer) clearTimeout(toastTimer);
    toastTimer = setTimeout(() => box.classList.remove("show"), 2600);
  }

  // 3-Mode Theme & Dynamic Color Controller
  function readPref(key, fallback) {
    try {
      const val = window.localStorage.getItem(key);
      return val !== null ? val : fallback;
    } catch (_e) {
      return fallback;
    }
  }

  function writePref(key, val) {
    try {
      window.localStorage.setItem(key, val);
    } catch (_e) {}
  }

  function applyTheme(mode, dynamicColor) {
    const safeMode = THEME_MODES.includes(mode) ? mode : "system";
    const safeDyn = Boolean(dynamicColor);
    const root = document.documentElement;
    root.setAttribute("data-theme", safeMode);
    root.setAttribute("data-dynamic-color", safeDyn ? "true" : "false");

    const prefersDark =
      window.matchMedia && window.matchMedia("(prefers-color-scheme: dark)").matches;
    const isDark = safeMode === "dark" || (safeMode === "system" && prefersDark);
    const metaTheme = $("meta-theme-color");
    if (metaTheme) metaTheme.setAttribute("content", isDark ? "#1B1D24" : "#F6F8FC");

    const labels = { system: "Follow System", light: "Light", dark: "Dark" };
    const cycleBtn = $("btn-theme-cycle");
    if (cycleBtn) {
      const label = "Theme: " + labels[safeMode];
      cycleBtn.title = label;
      cycleBtn.setAttribute("aria-label", label + " (tap to cycle)");
    }

    document.querySelectorAll("#theme-mode-tabs .seg-btn").forEach((btn) => {
      const active = btn.getAttribute("data-theme-set") === safeMode;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-checked", active ? "true" : "false");
    });
    const dynToggle = $("cfg-dynamic-color");
    if (dynToggle) dynToggle.checked = safeDyn;

    state.themeMode = safeMode;
    state.dynamicColor = safeDyn;
  }

  // Core /data/adb directories (never flagged as orphans or deletable)
  const CORE_ADB_DIRS = {
    ksu: { name: "KernelSU Core", role: "KernelSU binaries and allowlist database (/data/adb/ksu)", systemCore: true },
    sukisu: { name: "SukiSU Core", role: "SukiSU binaries and runtime state (/data/adb/sukisu)", systemCore: true },
    magisk: { name: "Magisk Core", role: "Magisk binaries and policy database (/data/adb/magisk)", systemCore: true },
    ap: { name: "APatch Core", role: "APatch binaries and module state (/data/adb/ap)", systemCore: true },
    uniroot: { name: "UniRoot Core", role: "UniRoot ephemeral root binaries and runtime state (/data/adb/uniroot)", systemCore: true },
    dfroot: { name: "DFRoot Core", role: "DFRoot binaries and runtime state (/data/adb/dfroot)", systemCore: true },
    ghostlock: { name: "GhostLock Core", role: "GhostLock binaries and runtime state (/data/adb/ghostlock)", systemCore: true },
    bin: { name: "Root Helper Binaries", role: "Shared root manager helper binaries (/data/adb/bin)", systemCore: true },
    backups: { name: "Root Manager Backups", role: "Boot image and manager backups (/data/adb/backups)", systemCore: true },
    metamodule: { name: "Active Metamodule", role: "Active metamodule link (/data/adb/metamodule)", systemCore: true },
    modules: { name: "Active Modules", role: "Installed root modules (/data/adb/modules)", systemCore: true },
    modules_update: { name: "Staged Updates", role: "Pending module updates (/data/adb/modules_update)", systemCore: true },
    "post-fs-data.d": { name: "Early-Boot Scripts", role: "Global post-fs-data scripts (/data/adb/post-fs-data.d)", systemCore: true },
    "post-mount.d": { name: "Post-Mount Scripts", role: "Global post-mount scripts (/data/adb/post-mount.d)", systemCore: true },
    "service.d": { name: "Late-Start Scripts", role: "Global service scripts (/data/adb/service.d)", systemCore: true },
    "boot-completed.d": { name: "Boot-Completed Scripts", role: "Global boot-completed scripts (/data/adb/boot-completed.d)", systemCore: true },
    unimount: { name: "UniMount State", role: "UniMount config, whitelist, mirror, and logs (/data/adb/unimount)", systemCore: true }
  };

  // Generic reverse-DNS / OS words that must never cause false module-to-dir matches
  const GENERIC_NOISE_TOKENS = new Set([
    "com", "org", "net", "io", "app", "apps", "android", "google", "system",
    "vendor", "product", "module", "modules", "mod", "lib", "bin", "etc",
    "tmp", "var", "log", "logs", "data", "dev", "root", "user", "test", "cache"
  ]);

  function normalizeKey(value) {
    return String(value || "").toLowerCase().replace(/[^a-z0-9]/g, "");
  }

  function isSafeModuleId(id) {
    return typeof id === "string" && id.length > 0 && id !== "." && id !== ".." && /^[A-Za-z0-9._][A-Za-z0-9._-]*$/.test(id);
  }

  function isSafeModulePath(modPath, modId) {
    if (!isSafeModuleId(modId) || typeof modPath !== "string") return false;
    return modPath === "/data/adb/modules/" + modId || modPath === "/data/adb/modules_update/" + modId;
  }

  function isSafeOrphanDirName(name) {
    return isSafeModuleId(name) && !Object.prototype.hasOwnProperty.call(CORE_ADB_DIRS, name);
  }

  function shellQuote(value) {
    return "'" + String(value).replace(/'/g, "'\\''") + "'";
  }

  function parseJsonObject(rawText) {
    const trimmed = String(rawText || "").trim();
    if (!trimmed) return {};
    try {
      const parsed = JSON.parse(trimmed);
      return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : {};
    } catch (_e) {
      return {};
    }
  }

  async function loadExternalDirCatalog(url) {
    try {
      const res = await fetch(url || "./known_dirs.json", { cache: "no-store" });
      if (!res.ok) return {};
      const parsed = await res.json();
      return parsed && typeof parsed === "object" && !Array.isArray(parsed) ? parsed : {};
    } catch (_e) {
      return {};
    }
  }

  function findCatalogEntry(externalCatalog, dirName) {
    if (!externalCatalog || typeof externalCatalog !== "object") return null;
    if (Object.prototype.hasOwnProperty.call(externalCatalog, dirName)) {
      return externalCatalog[dirName];
    }
    const lower = String(dirName || "").toLowerCase();
    for (const k of Object.keys(externalCatalog)) {
      if (k.toLowerCase() === lower) return externalCatalog[k];
    }
    return null;
  }

  function resolveAdbDirMeta(dirName, installedModules, externalCatalog, runtimeHints) {
    if (Object.prototype.hasOwnProperty.call(CORE_ADB_DIRS, dirName)) {
      return Object.assign(
        { matchedModuleId: null, matchedPackage: null, isOrphan: false, status: "core", isMounted: false, orphanConfidence: "none" },
        CORE_ADB_DIRS[dirName]
      );
    }

    const hints = runtimeHints && typeof runtimeHints === "object" ? runtimeHints : {};
    const mountedSet = hints.mountedDirs instanceof Set ? hints.mountedDirs : new Set();
    const scriptRefMap = hints.scriptRefs instanceof Map ? hints.scriptRefs : new Map();
    const installedPkgs = hints.installedPackages instanceof Set ? hints.installedPackages : new Set();

    const isMounted = mountedSet.has(dirName);
    const scriptRefIds = scriptRefMap.get(dirName) || [];
    const catalogEntry = findCatalogEntry(externalCatalog, dirName);

    const normDir = normalizeKey(dirName);
    const lowerDir = String(dirName || "").toLowerCase();
    const modList = Array.isArray(installedModules)
      ? installedModules.filter((m) => !m.sourceType || m.sourceType === "module")
      : [];

    let matchedMod = null;
    let matchedByScript = false;
    let matchedPackage = null;

    // 1. Live script reference from an installed module (empirical ownership)
    if (scriptRefIds.length > 0) {
      matchedMod = modList.find((m) => scriptRefIds.includes(m.id)) || { id: scriptRefIds[0], name: scriptRefIds[0], description: "" };
      matchedByScript = true;
    }

    // 2. Catalog expectedModIds, matchSuffixes & expectedPackages (companion root apps)
    if (!matchedMod && catalogEntry) {
      if (Array.isArray(catalogEntry.expectedModIds)) {
        const expectedNorms = new Set(catalogEntry.expectedModIds.map(normalizeKey).filter(Boolean));
        matchedMod = modList.find(
          (m) => catalogEntry.expectedModIds.includes(m.id) || expectedNorms.has(normalizeKey(m.id))
        ) || null;
      }
      if (!matchedMod && Array.isArray(catalogEntry.matchSuffixes)) {
        const suffixes = catalogEntry.matchSuffixes.map((s) => String(s || "").toLowerCase()).filter(Boolean);
        matchedMod = modList.find((m) => {
          const rid = String(m.id || "").toLowerCase();
          return suffixes.some((sfx) => rid.endsWith(sfx));
        }) || null;
      }
      if (!matchedMod && Array.isArray(catalogEntry.expectedPackages) && installedPkgs.size > 0) {
        matchedPackage = catalogEntry.expectedPackages.find((pkg) => installedPkgs.has(pkg)) || null;
      }
    }

    // 3. Exact normalized module ID or name match
    if (!matchedMod && !matchedPackage && normDir) {
      matchedMod = modList.find(
        (m) => normalizeKey(m.id) === normDir || normalizeKey(m.name) === normDir
      ) || null;
    }

    // 4. Non-noise token / delimiter prefix match (handles short dirs like "gs" -> "gs_quick_reload", "morphe" -> "com.agy-morphe")
    if (!matchedMod && !matchedPackage && lowerDir.length >= 2 && !GENERIC_NOISE_TOKENS.has(lowerDir) && !GENERIC_NOISE_TOKENS.has(normDir)) {
      matchedMod = modList.find((m) => {
        const rawId = String(m.id || "").toLowerCase();
        const rawName = String(m.name || "").toLowerCase();
        const idTokens = rawId.split(/[^a-z0-9]+/).filter((t) => t && !GENERIC_NOISE_TOKENS.has(t));
        const nameTokens = rawName.split(/[^a-z0-9]+/).filter((t) => t && !GENERIC_NOISE_TOKENS.has(t));
        return idTokens.includes(lowerDir) ||
          nameTokens.includes(lowerDir) ||
          rawId.startsWith(lowerDir + "_") ||
          rawId.startsWith(lowerDir + "-") ||
          (normDir.length >= 2 && idTokens.includes(normDir));
      }) || null;
    }

    // 5. Substring match for longer non-noise names (>= 4 chars)
    if (!matchedMod && !matchedPackage && normDir.length >= 4 && !GENERIC_NOISE_TOKENS.has(normDir)) {
      matchedMod = modList.find((m) => {
        const nid = normalizeKey(m.id);
        const nname = normalizeKey(m.name);
        return (nid.length >= 4 && (nid.includes(normDir) || normDir.includes(nid))) ||
          (nname.length >= 4 && nname.includes(normDir));
      }) || null;
    }

    const hasOwner = Boolean(matchedMod) || Boolean(matchedPackage) || isMounted;

    if (catalogEntry) {
      const isCore = Boolean(catalogEntry.systemCore);
      const isOrphan = !isCore && !hasOwner;
      return {
        name: catalogEntry.name || dirName,
        role: catalogEntry.role || ("Standalone directory (/data/adb/" + dirName + ")"),
        expectedModIds: Array.isArray(catalogEntry.expectedModIds) ? catalogEntry.expectedModIds : [dirName],
        systemCore: isCore,
        matchedModuleId: matchedMod ? matchedMod.id : null,
        matchedPackage,
        matchedByScript,
        isMounted,
        isOrphan,
        orphanConfidence: isOrphan ? "confirmed" : "none",
        status: isCore ? "core" : (hasOwner ? "active" : "orphan")
      };
    }

    if (matchedMod) {
      const refNote = matchedByScript ? `Referenced by ${matchedMod.id}` : (matchedMod.description || "Module runtime data");
      return {
        name: matchedMod.name || matchedMod.id,
        role: refNote + " (/data/adb/" + dirName + ")",
        expectedModIds: [matchedMod.id],
        systemCore: false,
        matchedModuleId: matchedMod.id,
        matchedPackage: null,
        matchedByScript,
        isMounted,
        isOrphan: false,
        orphanConfidence: "none",
        status: "active"
      };
    }

    if (isMounted) {
      return {
        name: dirName,
        role: "Actively mounted runtime directory (/data/adb/" + dirName + ")",
        expectedModIds: [dirName],
        systemCore: false,
        matchedModuleId: null,
        matchedPackage: null,
        matchedByScript: false,
        isMounted: true,
        isOrphan: false,
        orphanConfidence: "none",
        status: "active"
      };
    }

    return {
      name: dirName,
      role: "Unrecognized directory — no matching module, script ref, or active mount (/data/adb/" + dirName + ")",
      expectedModIds: [dirName],
      systemCore: false,
      matchedModuleId: null,
      matchedPackage: null,
      matchedByScript: false,
      isMounted: false,
      isOrphan: true,
      orphanConfidence: "unmatched",
      status: "unmatched"
    };
  }

  function isZygiskProviderModule(m) {
    if (!m) return false;
    const nid = normalizeKey(m.id);
    const nname = normalizeKey(m.name);
    return nid === "zygisksu" || nid.includes("zygisknext") || nid.includes("rezygisk") ||
      nid.includes("neozygisk") || nid.includes("yukizygisk") || nid.includes("brezygisk") ||
      nname.includes("zygisknext") || nname.includes("rezygisk") || nname.includes("neozygisk") ||
      nname.includes("yukizygisk") || nname.includes("brezygisk");
  }

  function isZygiskModule(m) {
    if (!m) return false;
    if (m.hasZygisk) return true;
    const nid = normalizeKey(m.id);
    const nname = normalizeKey(m.name);
    return nid.includes("zygisk") || nname.includes("zygisk") || nid === "zygisksu" || nid === "shamiko";
  }

  function getModuleCapabilities(m, primaryKind) {
    if (!m || m.sourceType === "standalone") return [];
    const caps = [];
    if (m.hasHosts) caps.push("Hosts");
    if (m.hasWebUI && primaryKind !== "webui") caps.push("WebUI");
    if (m.hasAction && primaryKind !== "webui") caps.push("Action");
    if (m.hasSepolicy && primaryKind !== "sepolicy") caps.push("SEPolicy");
    if (m.hasSysProp && primaryKind !== "sysprop") caps.push("SysProp");
    if (m.hasBin) caps.push("CLI");
    return caps;
  }

  function classifyModule(m) {
    if (!m) return { kind: "module", label: "Module", badgeClass: "", capabilities: [] };
    if (m.sourceType === "standalone") {
      return {
        kind: "standalone",
        label: m.orphanConfidence === "confirmed" ? "Orphan Data" : "Standalone Dir",
        badgeClass: "badge-warn",
        capabilities: []
      };
    }
    if (m.isMetamodule || m.id === "unimount") {
      return {
        kind: "metamodule",
        label: "Metamodule",
        badgeClass: "badge-primary",
        capabilities: getModuleCapabilities(m, "metamodule")
      };
    }
    if (Array.isArray(m.overlays) && m.overlays.length > 0) {
      return {
        kind: "overlay",
        label: "Overlay \u00b7 " + m.overlays.join(" "),
        badgeClass: "badge-primary",
        capabilities: getModuleCapabilities(m, "overlay")
      };
    }
    if (isZygiskProviderModule(m)) {
      return {
        kind: "zygisk_provider",
        label: "Zygisk Provider",
        badgeClass: "badge-primary",
        capabilities: getModuleCapabilities(m, "zygisk_provider")
      };
    }
    if (isZygiskModule(m)) {
      return {
        kind: "zygisk",
        label: "Zygisk",
        badgeClass: "badge-info",
        capabilities: getModuleCapabilities(m, "zygisk")
      };
    }
    if (m.isApkScript) {
      return {
        kind: "apk_script",
        label: "APK / Script Mount",
        badgeClass: "badge-info",
        capabilities: getModuleCapabilities(m, "apk_script")
      };
    }
    if (m.mountedExternally) {
      return {
        kind: "apk_script",
        label: "Script Mount",
        badgeClass: "badge-info",
        capabilities: getModuleCapabilities(m, "apk_script")
      };
    }
    if (m.hasBootScripts || (m.hasScripts && !m.hasAction)) {
      return {
        kind: "service",
        label: "Daemon / Service",
        badgeClass: "",
        capabilities: getModuleCapabilities(m, "service")
      };
    }
    if (m.hasSysProp) {
      return {
        kind: "sysprop",
        label: "System Prop",
        badgeClass: "",
        capabilities: getModuleCapabilities(m, "sysprop")
      };
    }
    if (m.hasSepolicy) {
      return {
        kind: "sepolicy",
        label: "SEPolicy",
        badgeClass: "",
        capabilities: getModuleCapabilities(m, "sepolicy")
      };
    }
    if (m.hasWebUI || m.hasAction) {
      return {
        kind: "webui",
        label: m.hasWebUI && m.hasAction ? "WebUI / Action" : (m.hasWebUI ? "WebUI" : "Action"),
        badgeClass: "",
        capabilities: getModuleCapabilities(m, "webui")
      };
    }
    if (m.isPendingStub) {
      return { kind: "pending", label: "Pending Install", badgeClass: "badge-warn", capabilities: [] };
    }
    return {
      kind: "module",
      label: "Module",
      badgeClass: "",
      capabilities: getModuleCapabilities(m, "module")
    };
  }

  function detectZygiskProvider(modules, adbDirs, sys) {
    const modList = Array.isArray(modules) ? modules : [];
    const dirList = Array.isArray(adbDirs) ? adbDirs : [];
    const isRealMod = (m) => !m.sourceType || m.sourceType === "module";
    const isActiveMod = (m) => isRealMod(m) && !m.disabled && !m.remove;
    const findMod = (kw) => modList.find((m) => isActiveMod(m) && (normalizeKey(m.id).includes(kw) || normalizeKey(m.name).includes(kw)));
    const hasMod = (kw) => modList.some((m) => isRealMod(m) && (normalizeKey(m.id).includes(kw) || normalizeKey(m.name).includes(kw)));
    const hasDir = (name) => dirList.some((d) => d.name === name);

    // 1. Prioritize active installed Zygisk provider modules over leftover /data/adb directories
    const znext = findMod("zygisknext") || findMod("zygisksu");
    if (znext) return znext.name;
    const rezygisk = findMod("rezygisk");
    if (rezygisk) return rezygisk.name;
    const neozygisk = findMod("neozygisk");
    if (neozygisk) return neozygisk.name;
    const yuki = findMod("yukizygisk");
    if (yuki) return yuki.name;

    // 2. Built-in KernelSU Zygisk
    if (sys && (sys.BUILTIN_ZYGISK === "1" || sys === "1" || sys === true)) {
      return "KernelSU (Built-in Zygisk)";
    }

    // 3. Fallback to standalone /data/adb provider directories only if no module (enabled or disabled) owns them
    if (!hasMod("zygisknext") && !hasMod("zygisksu") && hasDir("zygisksu")) return "Zygisk Next (zygisksu)";
    if (!hasMod("rezygisk") && hasDir("rezygisk")) return "ReZygisk";
    if (!hasMod("neozygisk") && hasDir("neo_zygisk")) return "NeoZygisk";
    if (!hasMod("yukizygisk") && hasDir("yukizygisk")) return "YukiZygisk";

    return "None detected";
  }

  const state = {
    bridgeOnline: false,
    themeMode: "system",
    dynamicColor: true,
    filter: "all",
    search: "",
    mountSearch: "",
    logView: "mountlog",
    reconcileNeeded: false,
    reconciling: false,
    rootEnv: "",
    hasOverlay: true,
    effectiveBackend: "overlayfs",
    modules: [],
    activeMounts: [],
    externalMounts: [],
    conflicts: [],
    ledgerSource: "none",
    adbDirs: [],
    adbMountedDirs: new Set(),
    adbScriptRefs: new Map(),
    adbInstalledPackages: new Set(),
    bundledCatalog: {},
    externalCatalog: {},
    pendingUpdates: false,
    guardBypassed: false,
    selfDisabled: false,
    selfRemove: false,
    foreignMetamodule: "",
    bootFailCount: 0,
    softReboot: {
      ready: true,
      reason: "ok",
      watchdog: "60s root-cgroup",
      last: ""
    },
    config: {
      MOUNT_BACKEND: "auto",
      MOUNT_MODE: "auto",
      SELINUX_MIRROR: "1",
      LOG_VERBOSE: "1",
      BOOTLOOP_GUARD: "1",
      PROTECT_CRITICAL_PATHS: "1"
    }
  };

  // Single-pass PID 1 namespace-aware root scanner with soft-reboot pre-flight telemetry, external mount discovery, and orphan script-ref hints
  const SCAN_SCRIPT = `
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/system/bin:/vendor/bin:$PATH"
_UM_BB=""
for _bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
  if [ -x "$_bb" ]; then
    _UM_BB="$_bb"
    break
  fi
done
if ! command -v awk >/dev/null 2>&1 && [ -n "$_UM_BB" ]; then
  awk() { "$_UM_BB" awk "$@"; }
fi

mkdir -p /data/adb/unimount
[ -f /data/adb/unimount/modules.txt ] || touch /data/adb/unimount/modules.txt
[ -f /data/adb/unimount/config.conf ] || printf "MOUNT_BACKEND=auto\\nMOUNT_MODE=auto\\nSELINUX_MIRROR=1\\nLOG_VERBOSE=1\\nBOOTLOOP_GUARD=1\\nPROTECT_CRITICAL_PATHS=1\\n" > /data/adb/unimount/config.conf

_boot_id=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo "")
_last_mount_boot=$(cat /data/adb/unimount/.last_mount_boot_id 2>/dev/null || echo "")
_bypass_boot=$(cat /data/adb/unimount/.bypass_boot_id 2>/dev/null || echo "")
_boot_done=$(getprop sys.boot_completed 2>/dev/null || echo "0")

# Prefer PID 1 mount namespace (global Android view) over WebUI's possibly isolated mount namespace
_mi_file=""
if [ -r /proc/1/mountinfo ]; then
  _mi_file="/proc/1/mountinfo"
elif [ -r /proc/self/mountinfo ]; then
  _mi_file="/proc/self/mountinfo"
fi
_pm_file="/proc/mounts"
[ -r /proc/1/mounts ] && _pm_file="/proc/1/mounts"

_prov="KernelSU"
if [ -d /data/adb/uniroot ] || [ -e /dev/uniroot ] || command -v uniroot >/dev/null 2>&1; then
  _prov="UniRoot"
elif [ -d /data/adb/dfroot ] || [ -e /dev/dfroot ] || command -v dfroot >/dev/null 2>&1; then
  _prov="DFRoot"
elif [ -d /data/adb/ghostlock ] || [ -e /dev/ghostlock ] || command -v ghostlock >/dev/null 2>&1; then
  _prov="GhostLock"
elif [ -f /data/adb/ksud ] || [ -d /data/adb/ksu ]; then
  _prov="KernelSU"
elif [ -f /data/adb/apd ] || [ -d /data/adb/ap ]; then
  _prov="APatch"
elif [ -d /data/adb/magisk ]; then
  _prov="Magisk"
fi
if [ "$_boot_done" = "1" ]; then
  _root_env="$_prov (late-load)"
else
  _root_env="$_prov (early-boot)"
fi

_ledger_file=""
_ledger_src="none"
if [ -r /dev/unimount_active_mounts ]; then
  _ledger_file="/dev/unimount_active_mounts"
  _ledger_src="/dev/unimount_active_mounts"
elif [ -n "$_boot_id" ] && [ "$_boot_id" = "$_last_mount_boot" ] && [ -r /data/adb/unimount/active_mounts.list ]; then
  _ledger_file="/data/adb/unimount/active_mounts.list"
  _ledger_src="active_mounts.list"
fi

_has_overlay=0
grep -Eq '(^|[[:space:]])overlay$' /proc/filesystems 2>/dev/null && _has_overlay=1

_builtin_zygisk=0
[ -e /data/adb/ksu/.builtin_zygisk ] && _builtin_zygisk=1

_self_disabled=0
[ -f /data/adb/modules/unimount/disable ] && _self_disabled=1
_self_remove=0
[ -f /data/adb/modules/unimount/remove ] && _self_remove=1
_metamod_raw=$(readlink /data/adb/metamodule 2>/dev/null || echo "None")
_metamod_real=$(readlink -f /data/adb/metamodule 2>/dev/null || echo "$_metamod_raw")

_seccomp_raw=$(awk '/^Seccomp:/ { print $2; exit }' /proc/self/status 2>/dev/null || echo "")
case "$_seccomp_raw" in
  0) _seccomp="Disabled" ;;
  1) _seccomp="Strict" ;;
  2) _seccomp="Filter" ;;
  *) _seccomp="Unknown" ;;
esac

_guard_bypassed=0
[ -n "$_boot_id" ] && [ "$_bypass_boot" = "$_boot_id" ] && _guard_bypassed=1

_safemode=0
if [ "$(getprop persist.sys.safemode 2>/dev/null)" = "1" ] || [ "$(getprop ro.sys.safemode 2>/dev/null)" = "1" ] || [ -f /data/adb/ksu/.safemode ]; then
  _safemode=1
fi

_selinux_cur=$(getenforce 2>/dev/null || echo Enforcing)
_sr_preflight=""
_sr_mm=""
if [ -f /data/adb/modules/unimount/metamount.sh ]; then
  _sr_mm="/data/adb/modules/unimount/metamount.sh"
else
  _sr_mt=$(readlink -f /data/adb/metamodule 2>/dev/null || echo "")
  case "$_sr_mt" in
    */unimount) [ -f "$_sr_mt/metamount.sh" ] && _sr_mm="$_sr_mt/metamount.sh" ;;
  esac
fi
if [ -n "$_sr_mm" ]; then
  _sr_preflight=$(sh "$_sr_mm" --preflight 2>/dev/null | tail -n 1)
fi
_sr_last=""
if [ -r /data/adb/unimount/soft_reboot.history ]; then
  _sr_last=$(grep -E '^\\[SOFT_REBOOT_(OK|RECOVERY|ABORT)\\]' /data/adb/unimount/soft_reboot.history 2>/dev/null | tail -n 1)
fi
if [ -z "$_sr_last" ] && [ -r /data/adb/unimount/mount.log ]; then
  _sr_last=$(grep -E '^\\[SOFT_REBOOT_(OK|RECOVERY|ABORT)\\]' /data/adb/unimount/mount.log 2>/dev/null | tail -n 1)
fi

_abi=$(getprop ro.product.cpu.abilist 2>/dev/null)
[ -n "$_abi" ] || _abi=$(uname -m)

echo "===SYS==="
echo "MODEL=$(getprop ro.product.model) ($(getprop ro.build.display.id))"
echo "ANDROID=$(getprop ro.build.version.release) ($(getprop ro.build.version.sdk))"
echo "ABI=$_abi"
echo "KERNEL=$(uname -r) ($(uname -m))"
echo "SELINUX=$_selinux_cur"
echo "SECCOMP=$_seccomp"
echo "KNOX=$(getprop ro.boot.warranty_bit 2>/dev/null || echo 0)"
echo "DISK=$(df -Ph /data/adb 2>/dev/null | tail -n 1 | awk '{print $3 " / " $2 " (" $5 ")"}')"
echo "METAMOD=$_metamod_raw"
echo "METAMOD_TARGET=$_metamod_real"
echo "SELF_DISABLED=$_self_disabled"
echo "SELF_REMOVE=$_self_remove"
echo "KSUD=$(/data/adb/ksud --version 2>/dev/null || /data/adb/apd --version 2>/dev/null || echo 'Present')"
echo "ROOTENV=$_root_env"
echo "HASOVERLAY=$_has_overlay"
echo "BUILTIN_ZYGISK=$_builtin_zygisk"
echo "LEDGERSRC=$_ledger_src"
echo "BOOTFAIL=$(cat /data/adb/unimount/.boot_fail_count 2>/dev/null || echo 0)"
echo "GUARDBYPASSED=$_guard_bypassed"
echo "SAFEMODE=$_safemode"
echo "SOFTREBOOTNEEDED=$(cat /data/adb/unimount/.soft_reboot_needed 2>/dev/null || echo 0)"
echo "SR_PREFLIGHT=$_sr_preflight"
echo "SR_LAST=$_sr_last"

echo "===ACTIVE_MOUNTS==="
[ -n "$_ledger_file" ] && [ -s "$_ledger_file" ] && { cat "$_ledger_file" 2>/dev/null; echo ""; }

echo "===EXTERNAL_MOUNTS==="
if [ -n "$_mi_file" ]; then
  awk '
    {
      root = $4; mp = $5; fst = ""; msrc = ""; opts = ""
      for (i = 6; i <= NF; i++) {
        if ($i == "-") { fst = $(i + 1); msrc = $(i + 2); opts = $(i + 3); break }
      }
      gsub(/\\\\040/, " ", mp); gsub(/\\\\011/, "\\t", mp); gsub(/\\\\134/, "\\\\", mp)
      gsub(/\\\\040/, " ", root); gsub(/\\\\011/, "\\t", root); gsub(/\\\\134/, "\\\\", root)
      if (mp ~ /^\\/data\\/adb(\\/|$)/ || mp ~ /\\/unimount\\/mirror\\//) next
      if (root ~ /\\/unimount\\/mirror\\// || opts ~ /\\/unimount\\/mirror\\// || msrc ~ /^unimount_/) next
      mod = ""; src = ""
      if (root ~ /\\/adb\\/modules\\/[^\\/]+\\//) {
        s = root; sub(/^.*\\/adb\\/modules\\//, "", s); sub(/\\/.*$/, "", s); mod = s; src = "/data" root
      } else if (opts ~ /\\/data\\/adb\\/modules\\/[^\\/:,]+/) {
        s = opts; sub(/^.*\\/data\\/adb\\/modules\\//, "", s); sub(/[\\/:,].*$/, "", s); mod = s; src = fst ":" opts
      } else if (root ~ /\\/adb\\/[^\\/]+\\//) {
        s = root; sub(/^.*\\/adb\\//, "", s); sub(/\\/.*$/, "", s)
        if (s != "modules" && s != "modules_update" && s != "unimount" && s != "ksu" && s != "magisk" && s != "ap") {
          mod = s; src = "/data" root
        }
      }
      if (mod != "" && mod != "unimount" && !seen[mp]++) {
        print mod "|" mp "|" src "|EXTERNAL"
      }
    }
  ' "$_mi_file" 2>/dev/null
fi

echo "===CONFLICTS==="
if [ -r /dev/unimount_conflicts ] && [ -s /dev/unimount_conflicts ]; then
  cat /dev/unimount_conflicts 2>/dev/null
  echo ""
elif [ -n "$_boot_id" ] && [ "$_boot_id" = "$_last_mount_boot" ] && [ -r /data/adb/unimount/conflicts.list ] && [ -s /data/adb/unimount/conflicts.list ]; then
  cat /data/adb/unimount/conflicts.list 2>/dev/null
  echo ""
fi

echo "===CONFIG==="
[ -r /data/adb/unimount/config.conf ] && { cat /data/adb/unimount/config.conf 2>/dev/null; echo ""; }

echo "===WHITELIST==="
[ -r /data/adb/unimount/modules.txt ] && { cat /data/adb/unimount/modules.txt 2>/dev/null; echo ""; }

echo "===USER_CATALOG==="
[ -f /data/adb/unimount/known_dirs.json ] && { cat /data/adb/unimount/known_dirs.json 2>/dev/null; echo ""; }

echo "===MODULES==="
for base in /data/adb/modules /data/adb/modules_update; do
  [ -d "$base" ] || continue
  for d in "$base"/*; do
    [ -d "$d" ] || continue
    mod_id=$(basename "$d")
    echo "---MOD:$base:$mod_id---"
    [ -f "$d/module.prop" ] && { cat "$d/module.prop" 2>/dev/null; echo ""; }
    overlays=""
    empty_overlays=""
    for p in system vendor product system_ext odm prism optics; do
      if [ -d "$d/$p" ] && [ ! -L "$d/$p" ]; then
        if [ -n "$(find "$d/$p" -mindepth 1 2>/dev/null | head -n 1)" ]; then
          overlays="$overlays/$p "
        else
          empty_overlays="$empty_overlays/$p "
        fi
      fi
    done
    echo "__OVERLAYS=$overlays"
    [ -n "$empty_overlays" ] && echo "__EMPTY_OVERLAYS=$empty_overlays"
    [ -f "$d/disable" ] && echo "__DISABLED=1"
    [ -f "$d/remove" ] && echo "__REMOVE=1"
    [ -f "$d/update" ] && echo "__PENDING_STUB=1"
    [ -f "$d/skip_mount" ] && echo "__SKIP_MOUNT=1"
    [ -f "$d/skip_unimount" ] && echo "__SKIP_UNIMOUNT=1"
    _is_zyg_dir=0
    if [ -d "$d/zygisk" ] || [ -d "$d/zygisk_lib" ]; then
      echo "__HAS_ZYGISK=1"
      _is_zyg_dir=1
    fi
    if [ -f "$d/service.sh" ] || [ -f "$d/post-fs-data.sh" ] || [ -f "$d/post-mount.sh" ] || [ -f "$d/boot-completed.sh" ]; then
      echo "__HAS_BOOT_SCRIPTS=1"
      echo "__HAS_SCRIPTS=1"
    fi
    if [ -f "$d/action.sh" ]; then
      echo "__HAS_ACTION=1"
      echo "__HAS_SCRIPTS=1"
    fi
    [ -d "$d/webroot" ] && echo "__HAS_WEBUI=1"
    [ -f "$d/sepolicy.rule" ] && echo "__HAS_SEPOLICY=1"
    [ -f "$d/system.prop" ] && echo "__HAS_SYSPROP=1"
    [ -d "$d/bin" ] && echo "__HAS_BIN=1"
    [ -f "$d/system/etc/hosts" ] && echo "__HAS_HOSTS=1"
    if [ "$_is_zyg_dir" = "0" ] && { [ -f "$d/nomount-only" ] || [ -f "$d/base.apk" ] || ls "$d"/*.apk >/dev/null 2>&1; }; then
      echo "__APKSCRIPT=1"
    fi
    if [ -n "$_ledger_file" ] && [ -s "$_ledger_file" ] && awk -F'|' -v m="$mod_id" 'index("," $1 ",", "," m ",") > 0 { found=1; exit } END { exit !found }' "$_ledger_file" 2>/dev/null; then
      echo "__MOUNTED_UNIMOUNT=1"
    fi
    if [ -n "$_mi_file" ] && grep -Fq "/adb/modules/$mod_id/" "$_mi_file" 2>/dev/null; then
      echo "__MOUNTED_KERNEL=1"
    elif grep -Fq "$d/" "$_pm_file" 2>/dev/null; then
      echo "__MOUNTED_KERNEL=1"
    fi
  done
done

echo "===ADB_DIRS==="
for item in /data/adb/*; do
  [ -e "$item" ] || [ -L "$item" ] || continue
  bname=$(basename "$item")
  if [ -L "$item" ]; then
    echo "LINK|$bname|$(readlink "$item" 2>/dev/null)"
  elif [ -d "$item" ]; then
    echo "DIR|$bname"
  else
    echo "FILE|$bname"
  fi
done

echo "===ADB_HINTS==="
if [ -n "$_mi_file" ]; then
  awk '
    {
      if ($4 ~ /\\/adb\\/[^\\/]+/) {
        s = $4; sub(/^.*\\/adb\\//, "", s); sub(/\\/.*$/, "", s)
        if (s != "" && !seen[s]++) print "MOUNTED_ADB|" s
      }
      if ($5 ~ /^\\/data\\/adb\\/[^\\/]+/) {
        s = $5; sub(/^\\/data\\/adb\\//, "", s); sub(/\\/.*$/, "", s)
        if (s != "" && !seen[s]++) print "MOUNTED_ADB|" s
      }
    }
  ' "$_mi_file" 2>/dev/null
fi
if [ -r /data/system/packages.list ]; then
  awk '$2 >= 10000 && $1 != "" { print "PKG|" $1 }' /data/system/packages.list 2>/dev/null
elif command -v pm >/dev/null 2>&1; then
  pm list packages -3 2>/dev/null | sed 's/^package:/PKG|/'
fi
for item in /data/adb/*; do
  [ -d "$item" ] && [ ! -L "$item" ] || continue
  bname=$(basename "$item")
  case "$bname" in
    ksu|sukisu|magisk|ap|uniroot|dfroot|ghostlock|bin|backups|metamodule|modules|modules_update|post-fs-data.d|post-mount.d|service.d|boot-completed.d|unimount) continue ;;
  esac
  for md in /data/adb/modules/*; do
    [ -d "$md" ] || continue
    mid=$(basename "$md")
    [ "$mid" = "unimount" ] && continue
    for sf in "$md"/*.sh; do
      [ -f "$sf" ] || continue
      if grep -Fq "/data/adb/$bname" "$sf" 2>/dev/null; then
        echo "REF|$bname|$mid"
        break
      fi
    done
  done
done
`;

  function isMirrorMountType(t) {
    return t === "DIR_MIRROR" || t === "TMPFS_MIRROR" || t === "OVERLAYFS";
  }

  function resolveEffectiveBackend(cfg, hasOverlay) {
    if (cfg.DIR_MIRROR_INJECT === "0" || cfg.MOUNT_BACKEND === "file_bind_only") return "file_bind_only";
    if (!cfg.MOUNT_BACKEND || cfg.MOUNT_BACKEND === "auto") return hasOverlay ? "overlayfs" : "mirror_bind";
    return cfg.MOUNT_BACKEND;
  }

  function formatMountBreakdown(counts) {
    const parts = [];
    if (counts.overlays > 0) parts.push(`${counts.overlays} overlay${counts.overlays > 1 ? "s" : ""}`);
    if (counts.dirMirrors > 0) parts.push(`${counts.dirMirrors} dir mirror${counts.dirMirrors > 1 ? "s" : ""}`);
    if (counts.tmpfsMirrors > 0) parts.push(`${counts.tmpfsMirrors} tmpfs mirror${counts.tmpfsMirrors > 1 ? "s" : ""}`);
    if (counts.binds > 0) parts.push(`${counts.binds} bind${counts.binds > 1 ? "s" : ""}`);
    return parts.join(", ");
  }

  function parseScanOutputData(raw, bundledCatalog) {
    const sections = {};
    let current = "";
    for (const line of String(raw || "").split(/\r?\n/)) {
      if (line.startsWith("===") && line.endsWith("===")) {
        current = line.slice(3, -3);
        sections[current] = [];
      } else if (current) {
        sections[current].push(line);
      }
    }

    const sys = {};
    for (const l of (sections.SYS || [])) {
      const idx = l.indexOf("=");
      if (idx > 0) sys[l.slice(0, idx)] = l.slice(idx + 1).trim();
    }

    const activeMounts = [];
    const unimountTargets = new Set();
    const perModMounts = new Map();
    const ensureModMountStats = (mId) => {
      let cur = perModMounts.get(mId);
      if (!cur) {
        cur = { overlays: 0, dirMirrors: 0, tmpfsMirrors: 0, binds: 0, external: 0 };
        perModMounts.set(mId, cur);
      }
      return cur;
    };

    for (const l of (sections.ACTIVE_MOUNTS || [])) {
      const trimmed = l.trim();
      if (!trimmed) continue;
      const parts = trimmed.split("|");
      if (parts.length < 2) continue;
      const modsRaw = parts[0] || "";
      const dst = parts[1] || "";
      const src = parts[2] || "";
      const type = parts[3] || (
        src.startsWith("overlay:") ? "OVERLAYFS"
          : (src.includes("unimount_tmpfs") ? "TMPFS_MIRROR"
            : (src.includes("/unimount/mirror/") ? "DIR_MIRROR" : "FILE_BIND"))
      );
      const mods = modsRaw.split(",").map((x) => x.trim()).filter(Boolean);
      activeMounts.push({ modsRaw, mods, dst, src, type, managedBy: "unimount" });
      if (dst) unimountTargets.add(dst);
      for (const mId of mods) {
        const cur = ensureModMountStats(mId);
        if (type === "OVERLAYFS") cur.overlays += 1;
        else if (type === "TMPFS_MIRROR") cur.tmpfsMirrors += 1;
        else if (type === "DIR_MIRROR") cur.dirMirrors += 1;
        else cur.binds += 1;
      }
    }

    const externalMounts = [];
    const seenExternalTargets = new Set();
    for (const l of (sections.EXTERNAL_MOUNTS || [])) {
      const trimmed = l.trim();
      if (!trimmed) continue;
      const parts = trimmed.split("|");
      if (parts.length < 2) continue;
      const modOrDir = (parts[0] || "").trim();
      const dst = (parts[1] || "").trim();
      const src = (parts[2] || "").trim();
      if (!dst || unimountTargets.has(dst) || seenExternalTargets.has(dst)) continue;
      seenExternalTargets.add(dst);
      const mods = modOrDir ? [modOrDir] : [];
      externalMounts.push({ modsRaw: modOrDir, mods, dst, src, type: "EXTERNAL", managedBy: "external" });
      if (modOrDir) {
        const cur = ensureModMountStats(modOrDir);
        cur.external += 1;
      }
    }

    const conflicts = [];
    const perModConflicts = new Map();
    for (const l of (sections.CONFLICTS || [])) {
      const trimmed = l.trim();
      if (!trimmed) continue;
      const parts = trimmed.split("|");
      if (parts.length < 3) continue;
      const path = parts[0] || "";
      const winner = parts[1] || "";
      const loser = parts[2] || "";
      const type = parts[3] || "FILE_BIND";
      if (!path || !winner || !loser) continue;
      conflicts.push({ path, winner, loser, type });

      const wEntry = perModConflicts.get(winner) || { won: [], lost: [] };
      wEntry.won.push({ path, other: loser, type });
      perModConflicts.set(winner, wEntry);

      const lEntry = perModConflicts.get(loser) || { won: [], lost: [] };
      lEntry.lost.push({ path, other: winner, type });
      perModConflicts.set(loser, lEntry);
    }

    const cfg = {
      MOUNT_BACKEND: "auto",
      MOUNT_MODE: "auto",
      SELINUX_MIRROR: "1",
      LOG_VERBOSE: "1",
      BOOTLOOP_GUARD: "1",
      PROTECT_CRITICAL_PATHS: "1"
    };
    let legacyDirMirrorOff = false;
    for (const l of (sections.CONFIG || [])) {
      const idx = l.indexOf("=");
      if (idx > 0) {
        const k = l.slice(0, idx).trim();
        const v = l.slice(idx + 1).trim();
        if (k === "DIR_MIRROR_INJECT") {
          if (v === "0") legacyDirMirrorOff = true;
        } else if (Object.prototype.hasOwnProperty.call(cfg, k)) {
          cfg[k] = v;
        }
      }
    }
    if (!MOUNT_BACKENDS.includes(cfg.MOUNT_BACKEND)) cfg.MOUNT_BACKEND = "auto";
    if (legacyDirMirrorOff) cfg.MOUNT_BACKEND = "file_bind_only";

    const hasOverlay = sys.HASOVERLAY !== "0";
    const effectiveBackend = resolveEffectiveBackend(cfg, hasOverlay);
    const bootFailCount = parseInt(sys.BOOTFAIL || "0", 10) || 0;
    const guardBypassed = cfg.BOOTLOOP_GUARD !== "0" && sys.GUARDBYPASSED === "1";
    const selfDisabled = sys.SELF_DISABLED === "1";
    const selfRemove = sys.SELF_REMOVE === "1";
    const softReboot = parsePreflightOutput(sys.SR_PREFLIGHT || "", sys.SR_LAST || "");
    if (!sys.SR_PREFLIGHT && cfg.BOOTLOOP_GUARD === "0") {
      softReboot.watchdog = "guard off";
    }

    let foreignMetamodule = "";
    const metaTarget = String(sys.METAMOD_TARGET || sys.METAMOD || "").trim();
    if (metaTarget && metaTarget !== "None") {
      const base = metaTarget.replace(/\/+$/, "").split("/").pop();
      if (base && base !== "unimount" && base !== "metamodule") {
        foreignMetamodule = base;
      }
    }

    const whitelist = new Set(
      (sections.WHITELIST || [])
        .map((x) => x.replace(/#.*$/, "").replace(/\s+/g, ""))
        .filter(Boolean)
    );
    const userCatalog = parseJsonObject((sections.USER_CATALOG || []).join("\n"));
    const externalCatalog = Object.assign({}, bundledCatalog || {}, userCatalog);

    const adbMountedDirs = new Set();
    const adbScriptRefs = new Map();
    const adbInstalledPackages = new Set();
    for (const l of (sections.ADB_HINTS || [])) {
      const parts = l.split("|");
      if (parts[0] === "MOUNTED_ADB" && parts[1]) {
        adbMountedDirs.add(parts[1].trim());
      } else if (parts[0] === "PKG" && parts[1]) {
        adbInstalledPackages.add(parts[1].trim());
      } else if (parts[0] === "REF" && parts[1] && parts[2]) {
        const dname = parts[1].trim();
        const mid = parts[2].trim();
        const list = adbScriptRefs.get(dname) || [];
        if (!list.includes(mid)) list.push(mid);
        adbScriptRefs.set(dname, list);
      }
    }

    const modMap = new Map();
    let curMod = null;
    let curIsStagedOverlay = false;
    let hasUpdatePending = false;

    for (const l of (sections.MODULES || [])) {
      if (l.startsWith("---MOD:") && l.endsWith("---")) {
        const inner = l.slice(7, -3);
        const splitIdx = inner.indexOf(":");
        if (splitIdx < 1) continue;
        const baseDir = inner.slice(0, splitIdx);
        const modId = inner.slice(splitIdx + 1);
        const isUpdate = baseDir.endsWith("modules_update");
        if (isUpdate) hasUpdatePending = true;

        const existing = modMap.get(modId);
        if (isUpdate && existing) {
          // Do not overwrite live installed module metadata/overlays/flags with unmerged modules_update data
          existing.isUpdatePending = true;
          curMod = existing;
          curIsStagedOverlay = true;
          continue;
        }

        curIsStagedOverlay = false;
        const mStats = perModMounts.get(modId) || { overlays: 0, dirMirrors: 0, tmpfsMirrors: 0, binds: 0, external: 0 };
        const cStats = perModConflicts.get(modId) || { won: [], lost: [] };
        const unimountMirrors = mStats.overlays + mStats.dirMirrors + mStats.tmpfsMirrors;
        curMod = {
          id: modId,
          name: modId,
          version: "",
          pendingVersion: "",
          author: "",
          description: "",
          path: baseDir + "/" + modId,
          isUpdatePending: isUpdate,
          isNewPending: isUpdate,
          isPendingStub: false,
          overlays: [],
          emptyOverlays: [],
          isMetamodule: modId === "unimount",
          hasZygisk: false,
          hasScripts: false,
          hasBootScripts: false,
          hasAction: false,
          hasWebUI: false,
          hasSepolicy: false,
          hasSysProp: false,
          hasBin: false,
          hasHosts: false,
          disabled: false,
          remove: false,
          skipMount: false,
          skipUnimount: false,
          isApkScript: false,
          mountedByUnimount: (unimountMirrors + mStats.binds) > 0,
          mountedExternally: mStats.external > 0,
          mounted: (unimountMirrors + mStats.binds + mStats.external) > 0,
          mountOverlays: mStats.overlays,
          mountDirMirrors: mStats.dirMirrors,
          mountTmpfsMirrors: mStats.tmpfsMirrors,
          mountMirrors: unimountMirrors,
          mountBinds: mStats.binds,
          mountExternal: mStats.external,
          conflictsWon: cStats.won,
          conflictsLost: cStats.lost,
          whitelisted: whitelist.has(modId),
          sourceType: "module"
        };
        modMap.set(modId, curMod);
      } else if (curMod) {
        if (curIsStagedOverlay) {
          const eq = l.indexOf("=");
          if (eq > 0 && l.slice(0, eq).trim() === "version") {
            curMod.pendingVersion = l.slice(eq + 1).trim();
          }
          continue;
        }
        if (l.startsWith("__OVERLAYS=")) {
          curMod.overlays = l.slice(11).trim().split(/\s+/).filter(Boolean);
        } else if (l.startsWith("__EMPTY_OVERLAYS=")) {
          curMod.emptyOverlays = l.slice(17).trim().split(/\s+/).filter(Boolean);
        } else if (l === "__DISABLED=1") curMod.disabled = true;
        else if (l === "__REMOVE=1") curMod.remove = true;
        else if (l === "__PENDING_STUB=1") curMod.isPendingStub = true;
        else if (l === "__SKIP_MOUNT=1") curMod.skipMount = true;
        else if (l === "__SKIP_UNIMOUNT=1") curMod.skipUnimount = true;
        else if (l === "__HAS_ZYGISK=1") curMod.hasZygisk = true;
        else if (l === "__HAS_SCRIPTS=1") curMod.hasScripts = true;
        else if (l === "__HAS_BOOT_SCRIPTS=1") curMod.hasBootScripts = true;
        else if (l === "__HAS_ACTION=1") curMod.hasAction = true;
        else if (l === "__HAS_WEBUI=1") curMod.hasWebUI = true;
        else if (l === "__HAS_SEPOLICY=1") curMod.hasSepolicy = true;
        else if (l === "__HAS_SYSPROP=1") curMod.hasSysProp = true;
        else if (l === "__HAS_BIN=1") curMod.hasBin = true;
        else if (l === "__HAS_HOSTS=1") curMod.hasHosts = true;
        else if (l === "__APKSCRIPT=1") curMod.isApkScript = true;
        else if (l === "__MOUNTED_UNIMOUNT=1") {
          curMod.mountedByUnimount = true;
          curMod.mounted = true;
        } else if (l === "__MOUNTED_KERNEL=1") {
          if (!curMod.mountedByUnimount) {
            curMod.mountedExternally = true;
          }
          curMod.mounted = true;
        } else if (l === "__MOUNTED=1") {
          curMod.mounted = true;
        } else {
          const eq = l.indexOf("=");
          if (eq > 0) {
            const k = l.slice(0, eq).trim();
            const v = l.slice(eq + 1).trim();
            if (k === "name") curMod.name = v;
            else if (k === "version") curMod.version = v;
            else if (k === "author") curMod.author = v;
            else if (k === "description") curMod.description = v;
            else if (k === "metamodule" && (v === "1" || v === "true")) curMod.isMetamodule = true;
          }
        }
      }
    }

    const installedList = Array.from(modMap.values());
    const runtimeHints = {
      mountedDirs: adbMountedDirs,
      scriptRefs: adbScriptRefs,
      installedPackages: adbInstalledPackages
    };
    const adbDirs = [];
    for (const l of (sections.ADB_DIRS || [])) {
      const [kind, name, target] = l.split("|");
      if (!name || name === "modules" || name === "modules_update") continue;
      const meta = kind === "DIR" ? resolveAdbDirMeta(name, installedList, externalCatalog, runtimeHints) : null;
      adbDirs.push({ kind, name, target: target || "", meta });

      if (kind === "DIR" && meta && !meta.systemCore && !meta.matchedModuleId && !meta.matchedPackage && !modMap.has(name)) {
        const extCount = (perModMounts.get(name) || { external: 0 }).external;
        modMap.set(name, {
          id: name,
          name: meta.name,
          version: meta.isMounted ? "mounted dir" : (meta.orphanConfidence === "confirmed" ? "orphan" : "standalone"),
          author: "/data/adb/" + name,
          description: meta.role,
          path: "/data/adb/" + name,
          isUpdatePending: false,
          isNewPending: false,
          isPendingStub: false,
          overlays: [],
          emptyOverlays: [],
          isMetamodule: false,
          hasZygisk: false,
          hasScripts: false,
          disabled: false,
          remove: false,
          skipMount: false,
          skipUnimount: false,
          isApkScript: false,
          mountedByUnimount: false,
          mountedExternally: meta.isMounted || extCount > 0,
          mounted: meta.isMounted || extCount > 0,
          mountOverlays: 0,
          mountDirMirrors: 0,
          mountTmpfsMirrors: 0,
          mountMirrors: 0,
          mountBinds: 0,
          mountExternal: extCount,
          conflictsWon: [],
          conflictsLost: [],
          whitelisted: whitelist.has(name),
          sourceType: "standalone",
          isOrphanCandidate: Boolean(meta.isOrphan),
          orphanConfidence: meta.orphanConfidence || "none",
          dirStatus: meta.status || "unmatched",
          isMountedDir: Boolean(meta.isMounted)
        });
      }
    }

    const modules = Array.from(modMap.values()).map((m) => {
      m.classification = classifyModule(m);
      return m;
    }).sort((a, b) => {
      const rank = (x) => {
        if (x.sourceType === "standalone") return 4;
        if (x.isMetamodule || x.id === "unimount") return 0;
        if (x.overlays.length > 0) return 1;
        if (x.mounted) return 2;
        return 3;
      };
      const ra = rank(a);
      const rb = rank(b);
      if (ra !== rb) return ra - rb;
      return a.name.localeCompare(b.name);
    });

    return {
      sys,
      ledgerSource: sys.LEDGERSRC || "none",
      rootEnv: sys.ROOTENV || "",
      hasOverlay,
      activeMounts,
      externalMounts,
      conflicts,
      config: cfg,
      effectiveBackend,
      bootFailCount,
      guardBypassed,
      selfDisabled,
      selfRemove,
      foreignMetamodule,
      softReboot,
      externalCatalog,
      adbMountedDirs,
      adbScriptRefs,
      adbInstalledPackages,
      adbDirs,
      modules,
      pendingUpdates: hasUpdatePending
    };
  }

  function parseScanOutput(raw) {
    const parsed = parseScanOutputData(raw, state.bundledCatalog);
    state.ledgerSource = parsed.ledgerSource;
    state.rootEnv = parsed.rootEnv;
    state.hasOverlay = parsed.hasOverlay;
    state.activeMounts = parsed.activeMounts;
    state.externalMounts = parsed.externalMounts;
    state.conflicts = parsed.conflicts;
    state.config = parsed.config;
    state.effectiveBackend = parsed.effectiveBackend;
    state.bootFailCount = parsed.bootFailCount;
    state.guardBypassed = parsed.guardBypassed;
    state.selfDisabled = parsed.selfDisabled;
    state.selfRemove = parsed.selfRemove;
    state.foreignMetamodule = parsed.foreignMetamodule;
    state.softReboot = parsed.softReboot;
    state.externalCatalog = parsed.externalCatalog;
    state.adbMountedDirs = parsed.adbMountedDirs;
    state.adbScriptRefs = parsed.adbScriptRefs;
    state.adbInstalledPackages = parsed.adbInstalledPackages;
    state.adbDirs = parsed.adbDirs;
    state.modules = parsed.modules;
    state.pendingUpdates = parsed.pendingUpdates;

    updateStatusUI(parsed.sys);
    updateConfigUI();
    renderModules();
    renderActiveMounts();
    renderHygiene();
  }

  function parsePreflightOutput(rawLine, lastLine) {
    const raw = String(rawLine || "").trim();
    const last = String(lastLine || "").trim();
    const wdMatch = raw.match(/watchdog=([^|]+)/);
    const watchdog = wdMatch ? wdMatch[1].trim() : "60s root-cgroup";
    if (!raw) {
      return { ready: true, reason: "ok", watchdog, last };
    }
    if (raw.startsWith("READY:")) {
      return { ready: true, reason: "ok", watchdog, last };
    }
    if (raw.startsWith("BLOCKED:")) {
      const body = raw.slice("BLOCKED:".length).split("|")[0].trim();
      return { ready: false, reason: body || "pre-flight failed", watchdog, last };
    }
    return { ready: false, reason: raw.slice(0, 96), watchdog, last };
  }

  function formatSoftRebootStatus(sr) {
    const info = sr && typeof sr === "object"
      ? sr
      : { ready: true, reason: "ok", watchdog: "60s root-cgroup", last: "" };
    let lastTag = "";
    if (info.last) {
      if (info.last.includes("[SOFT_REBOOT_OK]")) lastTag = " \u00b7 last OK";
      else if (info.last.includes("[SOFT_REBOOT_RECOVERY]")) lastTag = " \u00b7 last recovered";
      else if (info.last.includes("[SOFT_REBOOT_ABORT]")) lastTag = " \u00b7 last aborted";
    }
    if (!info.ready) {
      return `Blocked \u00b7 ${info.reason || "pre-flight failed"}${lastTag}`;
    }
    return `Ready \u00b7 ${info.watchdog || "60s root-cgroup"}${lastTag}`;
  }

  function renderSoftRebootDialogStatus() {
    const el = $("sr-dialog-status");
    if (!el) return;
    if (!state.bridgeOnline) {
      el.className = "dialog-status mono is-muted";
      el.textContent = "Pre-flight: root bridge offline";
      return;
    }
    const sr = state.softReboot || { ready: true, reason: "ok", watchdog: "60s root-cgroup", last: "" };
    const lastLine = sr.last ? "\nLast: " + sr.last : "";
    if (sr.ready) {
      el.className = "dialog-status mono";
      el.textContent = `Pre-flight READY \u00b7 /system/bin non-nosuid \u00b7 watchdog: ${sr.watchdog}${lastLine}`;
    } else {
      el.className = "dialog-status mono is-blocked";
      el.textContent = `Pre-flight BLOCKED \u00b7 ${sr.reason} (reconcile/detach runs before restart, or aborts safely)${lastLine}`;
    }
  }

  function updateReconcileBanner() {
    const banner = $("reconcile-banner");
    if (banner) {
      banner.style.display = state.bridgeOnline && state.reconcileNeeded ? "flex" : "none";
    }
  }

  const HERO_ICON_OK = `<svg width="26" height="26" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><circle cx="12" cy="12" r="10"/><path d="M8 14s1.5 2 4 2 4-2 4-2"/><line x1="9" y1="9" x2="9.01" y2="9"/><line x1="15" y1="9" x2="15.01" y2="9"/></svg>`;
  const HERO_ICON_ALERT = `<svg width="26" height="26" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round"><path d="M10.29 3.86L1.82 18a2 2 0 0 0 1.71 3h16.94a2 2 0 0 0 1.71-3L13.71 3.86a2 2 0 0 0-3.42 0z"/><line x1="12" y1="9" x2="12" y2="13"/><line x1="12" y1="17" x2="12.01" y2="17"/></svg>`;

  function updateStatusUI(sys) {
    const heroCard = $("hero-card");
    const heroIcon = $("hero-icon");
    const alertPill = $("hero-pill-alert");
    const knoxBit = !sys.KNOX || sys.KNOX === "0" ? "0x0" : sys.KNOX;
    const isDegraded =
      !state.bridgeOnline ||
      state.guardBypassed ||
      sys.SAFEMODE === "1" ||
      state.selfDisabled ||
      state.selfRemove ||
      Boolean(state.foreignMetamodule);

    if (heroCard) heroCard.classList.toggle("is-degraded", isDegraded);
    if (heroIcon) heroIcon.innerHTML = isDegraded ? HERO_ICON_ALERT : HERO_ICON_OK;

    if (!state.bridgeOnline) {
      setText("hero-title", "Bridge Offline");
      if (alertPill) {
        alertPill.style.display = "inline-block";
        alertPill.textContent = "No root bridge";
      }
    } else if (state.selfRemove) {
      setText("hero-title", "Removing");
      if (alertPill) {
        alertPill.style.display = "inline-block";
        alertPill.textContent = "Pending uninstall";
      }
    } else if (state.selfDisabled) {
      setText("hero-title", "Disabled");
      if (alertPill) {
        alertPill.style.display = "inline-block";
        alertPill.textContent = "Module disabled";
      }
    } else if (state.foreignMetamodule) {
      setText("hero-title", "Stand-down");
      if (alertPill) {
        alertPill.style.display = "inline-block";
        alertPill.textContent = "Owner: " + state.foreignMetamodule;
      }
    } else if (sys.SAFEMODE === "1") {
      setText("hero-title", "Safe Mode");
      if (alertPill) {
        alertPill.style.display = "inline-block";
        alertPill.textContent = "Mounts paused";
      }
    } else if (state.guardBypassed) {
      setText("hero-title", "Guard Bypassed");
      if (alertPill) {
        alertPill.style.display = "inline-block";
        alertPill.textContent = "Reset needed";
      }
    } else {
      setText("hero-title", "Working");
      if (alertPill) alertPill.style.display = "none";
    }

    setText("hero-version", "Version: " + APP_VERSION + " (" + APP_VERSION_CODE + ")");
    setText("hero-pill-knox", "Knox " + knoxBit);
    setText("hero-pill-mode", state.config.MOUNT_MODE === "manual" ? "Manual" : "Auto");
    const backendLabel = state.config.MOUNT_BACKEND === "auto"
      ? "auto \u2192 " + state.effectiveBackend
      : state.effectiveBackend;
    setText("hero-pill-backend", backendLabel);

    const unimountCount = state.activeMounts.length;
    const extCount = state.externalMounts.length;
    const modCount = state.modules.filter((m) => m.sourceType === "module").length;
    setText("kpi-mounts", state.bridgeOnline ? String(unimountCount) : "0");
    setText("kpi-modules", state.bridgeOnline ? String(modCount) : "0");

    const metamod = sys.METAMOD || "None";
    setText(
      "sys-symlink",
      state.bridgeOnline
        ? (state.foreignMetamodule
            ? `Stand-down (owned by ${state.foreignMetamodule})`
            : (metamod.includes("unimount") ? "Installed | UniMount | " + APP_VERSION : metamod))
        : "--"
    );
    const envPart = state.rootEnv ? " | " + state.rootEnv : "";
    setText("sys-bridge", state.bridgeOnline ? "Connected (UID 0)" + envPart + " | " + (sys.KSUD || "ksud") : "Offline");
    setText("sys-kernel", sys.KERNEL || "--");
    setText("sys-android", sys.ANDROID || "--");
    setText("sys-abi", sys.ABI || "--");
    setText("sys-selinux", sys.SELINUX || "--");
    setText("sys-softreboot", state.bridgeOnline ? formatSoftRebootStatus(state.softReboot) : "--");
    renderSoftRebootDialogStatus();
    setText("sys-seccomp", sys.SECCOMP || "--");
    setText("sys-device", sys.MODEL || "--");
    setText("sys-zygisk", state.bridgeOnline ? detectZygiskProvider(state.modules, state.adbDirs, sys) : "--");

    const ledgerCounts = { overlays: 0, dirMirrors: 0, tmpfsMirrors: 0, binds: 0 };
    for (const m of state.activeMounts) {
      if (m.type === "OVERLAYFS") ledgerCounts.overlays += 1;
      else if (m.type === "TMPFS_MIRROR") ledgerCounts.tmpfsMirrors += 1;
      else if (m.type === "DIR_MIRROR") ledgerCounts.dirMirrors += 1;
      else ledgerCounts.binds += 1;
    }
    const breakdown = formatMountBreakdown(ledgerCounts) || "0 UniMount";
    const extSuffix = extCount > 0 ? ` \u00b7 ${extCount} external` : "";
    const conflictSuffix = state.conflicts.length > 0 ? ` \u00b7 ${state.conflicts.length} conflict(s)` : "";
    setText(
      "sys-ledger",
      state.bridgeOnline
        ? `${breakdown}${extSuffix}${conflictSuffix} \u00b7 ${state.ledgerSource}`
        : "--"
    );

    let guardLabel = "Armed (0/2 fails)";
    if (state.config.BOOTLOOP_GUARD === "0") {
      guardLabel = "Disabled";
    } else if (sys.SAFEMODE === "1") {
      guardLabel = "Safe Mode bypass active";
    } else if (state.guardBypassed) {
      guardLabel = `Bypassed (${state.bootFailCount} fails) \u2014 reset required`;
    } else if (state.bootFailCount >= 2) {
      guardLabel = `Armed (${state.bootFailCount}/2 \u2014 bypasses next boot)`;
    } else if (state.bootFailCount > 0) {
      guardLabel = `Armed (${state.bootFailCount}/2 fails)`;
    }
    if (sys.SAFEMODE === "1") guardLabel = "Safe Mode bypass active";
    setText("sys-guard", state.bridgeOnline ? guardLabel : "--");
    setText("sys-disk", sys.DISK || "--");

    const guardBanner = $("bootloop-banner");
    if (guardBanner) guardBanner.style.display = state.bridgeOnline && state.guardBypassed ? "flex" : "none";

    const syncBtn = $("btn-sync-updates");
    const pendingBanner = $("pending-banner");
    const showPending = state.bridgeOnline && state.pendingUpdates;
    if (syncBtn) syncBtn.style.display = showPending ? "inline-flex" : "none";
    if (pendingBanner) pendingBanner.style.display = showPending ? "flex" : "none";

    const softRebootBanner = $("softreboot-banner");
    if (softRebootBanner) {
      softRebootBanner.style.display = state.bridgeOnline && sys.SOFTREBOOTNEEDED === "1" ? "flex" : "none";
    }

    updateReconcileBanner();

    ["btn-run-metamount", "btn-reconcile-now", "btn-soft-reboot", "btn-banner-soft-reboot", "btn-check-preflight", "btn-emergency-unmount", "btn-export-diag", "btn-clear-log"].forEach((id) => {
      const el = $(id);
      if (el) el.disabled = !state.bridgeOnline;
    });
    CONFIG_SWITCH_IDS.forEach((id) => {
      const el = $(id);
      if (el) el.disabled = !state.bridgeOnline;
    });
  }

  function renderActiveMounts() {
    const listEl = $("active-mounts-list");
    const searchWrap = $("mount-search-wrap");
    if (!listEl) return;

    const allMounts = state.activeMounts.concat(state.externalMounts);
    const umTotal = state.activeMounts.length;
    const extTotal = state.externalMounts.length;
    const total = allMounts.length;

    const metaText = extTotal > 0
      ? `${umTotal} UniMount \u00b7 ${extTotal} external`
      : `${umTotal} active`;
    setText("active-mounts-meta", metaText);

    if (!state.bridgeOnline) {
      if (searchWrap) searchWrap.style.display = "none";
      listEl.innerHTML = `<div class="empty-state">Open inside KernelSU Manager WebUI to read <code>/dev/unimount_active_mounts</code>.</div>`;
      return;
    }

    if (searchWrap) searchWrap.style.display = total > 4 ? "block" : "none";

    if (total === 0) {
      listEl.innerHTML = `<div class="empty-state">No active mounts recorded for this boot.</div>`;
      return;
    }

    const q = state.mountSearch.toLowerCase();
    const filtered = q
      ? allMounts.filter((item) =>
          (item.modsRaw + " " + item.dst + " " + item.type + " " + item.src + " " + (item.managedBy || "")).toLowerCase().includes(q)
        )
      : allMounts;

    if (filtered.length === 0) {
      listEl.innerHTML = `<div class="empty-state">No mounts match "${escapeHtml(state.mountSearch)}".</div>`;
      return;
    }

    listEl.innerHTML = filtered.map((item) => {
      const isExt = item.type === "EXTERNAL" || item.managedBy === "external";
      const typeClass = isExt ? "badge-info" : (isMirrorMountType(item.type) ? "badge-primary" : "badge");
      const typeLabel = isExt ? "EXTERNAL · Script/APK" : item.type;
      const modBadgeClass = isExt ? "badge" : "badge-ok";
      const modBadges = item.mods.map((m) => `<span class="badge ${modBadgeClass}">${escapeHtml(m)}</span>`).join("");
      return `
        <div class="mount-row">
          <div class="badge-row">
            <span class="badge ${typeClass}">${escapeHtml(typeLabel)}</span>
            ${modBadges}
          </div>
          <div class="mount-target">${escapeHtml(item.dst)}</div>
          ${item.src ? `<div class="mount-source">&larr; ${escapeHtml(item.src)}</div>` : ""}
        </div>
      `;
    }).join("");
  }

  function updateConfigUI() {
    const backendEl = $("cfg-mount-backend");
    if (backendEl) {
      backendEl.value = MOUNT_BACKENDS.includes(state.config.MOUNT_BACKEND) ? state.config.MOUNT_BACKEND : "auto";
    }
    const setChecked = (id, val) => {
      const el = $(id);
      if (el) el.checked = val;
    };
    setChecked("cfg-manual-mode", state.config.MOUNT_MODE === "manual");
    setChecked("cfg-selinux-mirror", state.config.SELINUX_MIRROR !== "0");
    setChecked("cfg-bootloop-guard", state.config.BOOTLOOP_GUARD !== "0");
    setChecked("cfg-protect-critical", state.config.PROTECT_CRITICAL_PATHS !== "0");
    setChecked("cfg-log-verbose", state.config.LOG_VERBOSE !== "0");
  }

  function renderModules() {
    const listEl = $("module-list");
    if (!listEl) return;

    const realMods = state.modules.filter((m) => m.sourceType === "module").length;
    const standaloneCount = state.modules.length - realMods;
    setText(
      "modules-meta",
      standaloneCount > 0
        ? `${realMods} module${realMods === 1 ? "" : "s"} \u00b7 ${standaloneCount} standalone`
        : `${realMods} module${realMods === 1 ? "" : "s"}`
    );

    const isManualMode = state.config.MOUNT_MODE === "manual";
    const modeHintEl = $("mode-hint-bar");
    if (modeHintEl) {
      if (!state.bridgeOnline) {
        modeHintEl.style.display = "none";
      } else {
        modeHintEl.style.display = "block";
        modeHintEl.textContent = isManualMode
          ? "Manual mode active: only modules with Whitelist enabled are mounted. Toggling a switch reconciles mounts automatically."
          : "Auto mode active: all eligible overlay modules mount automatically without whitelisting. Use Priority pin only to give a module first-wins conflict priority.";
      }
    }

    if (!state.bridgeOnline) {
      listEl.innerHTML = `<div class="empty-state">
        <strong>Root WebUI bridge not detected</strong><br/>
        Open this page from KernelSU Manager / APatch &rarr; Modules &rarr; UniMount &rarr; WebUI.
      </div>`;
      return;
    }

    const filtered = state.modules.filter((m) => {
      const cls = m.classification || classifyModule(m);
      if (state.filter === "overlay" && m.overlays.length === 0) return false;
      if (state.filter === "zygisk" && cls.kind !== "zygisk" && cls.kind !== "zygisk_provider") return false;
      if (state.filter === "service" && !["service", "sysprop", "sepolicy", "webui"].includes(cls.kind)) return false;
      if (state.filter === "mounted" && !m.mounted) return false;
      if (state.filter === "conflicts" && (m.conflictsLost.length + m.conflictsWon.length) === 0) return false;
      if (state.filter === "skipped" && !m.skipUnimount && !m.skipMount && !m.remove && !m.disabled) return false;
      if (state.filter === "standalone" && m.sourceType !== "standalone") return false;
      if (state.search) {
        const q = state.search.toLowerCase();
        const clsLabel = cls.label || "";
        const capsText = Array.isArray(cls.capabilities) ? cls.capabilities.join(" ") : "";
        const hay = (
          m.name + " " + m.id + " " + m.description + " " + m.overlays.join(" ") + " " +
          clsLabel + " " + capsText + " " + (m.mountedExternally ? "external" : "") + " " + (m.orphanConfidence || "")
        ).toLowerCase();
        if (!hay.includes(q)) return false;
      }
      return true;
    });

    if (filtered.length === 0) {
      listEl.innerHTML = `<div class="empty-state">No modules match the current filter.</div>`;
      return;
    }

    listEl.innerHTML = filtered.map((m) => {
      const hasOverlay = m.overlays.length > 0;
      const cls = m.classification || classifyModule(m);
      const badges = [];

      badges.push(`<span class="badge ${cls.badgeClass}">${escapeHtml(cls.label)}</span>`);
      if (Array.isArray(cls.capabilities)) {
        for (const cap of cls.capabilities) {
          badges.push(`<span class="badge badge-cap">${escapeHtml(cap)}</span>`);
        }
      }

      if (m.sourceType === "module" && hasOverlay && !m.disabled && !m.remove && !m.skipUnimount && !m.skipMount) {
        if (!isManualMode) {
          badges.push(`<span class="badge badge-primary">Auto</span>`);
          if (m.whitelisted) badges.push(`<span class="badge badge-info">Pinned</span>`);
        } else if (m.whitelisted) {
          badges.push(`<span class="badge badge-primary">Whitelisted</span>`);
        } else {
          badges.push(`<span class="badge badge-warn">Not whitelisted</span>`);
        }
      }

      if (m.mountedByUnimount) {
        const breakdown = formatMountBreakdown({
          overlays: m.mountOverlays || 0,
          dirMirrors: m.mountDirMirrors || 0,
          tmpfsMirrors: m.mountTmpfsMirrors || 0,
          binds: m.mountBinds || 0
        });
        badges.push(`<span class="badge badge-ok">Mounted${breakdown ? " \u00b7 " + escapeHtml(breakdown) : ""}</span>`);
      }
      if (m.mountedExternally) {
        const extLabel = m.mountExternal > 0 ? `External Mount \u00b7 ${m.mountExternal}` : "External Mount";
        badges.push(`<span class="badge badge-info">${escapeHtml(extLabel)}</span>`);
      }
      if (m.conflictsLost && m.conflictsLost.length > 0) {
        badges.push(`<span class="badge badge-warn">${m.conflictsLost.length} shadowed</span>`);
      }
      if (m.conflictsWon && m.conflictsWon.length > 0) {
        badges.push(`<span class="badge badge-primary">${m.conflictsWon.length} override${m.conflictsWon.length > 1 ? "s" : ""}</span>`);
      }
      if (m.isUpdatePending && cls.kind !== "pending") {
        const pVer = m.pendingVersion ? ` (${m.pendingVersion})` : "";
        badges.push(`<span class="badge badge-warn">Pending update${escapeHtml(pVer)}</span>`);
      }
      if (m.disabled) badges.push(`<span class="badge badge-danger">Disabled</span>`);
      if (m.remove) badges.push(`<span class="badge badge-danger">Removing</span>`);
      if (m.skipUnimount || m.skipMount) badges.push(`<span class="badge badge-warn">Skipped</span>`);
      if (m.isOrphanCandidate) {
        if (m.orphanConfidence === "confirmed") {
          badges.push(`<span class="badge badge-danger">Orphan</span>`);
        } else {
          badges.push(`<span class="badge badge-warn">Unmatched</span>`);
        }
      }

      let conflictHtml = "";
      if (m.conflictsLost && m.conflictsLost.length > 0) {
        const preview = m.conflictsLost.slice(0, 3).map((c) => `${c.path} (by ${c.other})`).join(", ");
        const more = m.conflictsLost.length > 3 ? ` +${m.conflictsLost.length - 3} more` : "";
        conflictHtml = `<div class="mod-conflicts">Shadowed: ${escapeHtml(preview + more)}</div>`;
      }

      const canDelete = m.sourceType === "standalone" && m.isOrphanCandidate && !m.isMountedDir && isSafeOrphanDirName(m.id);
      const pinLabel = isManualMode ? "Whitelist" : "Priority pin";
      const isSelfMeta = m.sourceType === "module" && (m.id === "unimount" || m.isMetamodule);
      const controlsHtml = m.sourceType === "module"
        ? (isSelfMeta
            ? `<div class="mod-controls"><span class="mod-path">Active mount orchestrator (managed via Behaviour tab)</span></div>`
            : `<div class="mod-controls">
                <label class="toggle-item">
                  <span>${pinLabel}</span>
                  <span class="switch switch-sm">
                    <input type="checkbox" data-action="whitelist" data-id="${escapeAttr(m.id)}" ${m.whitelisted ? "checked" : ""} />
                    <span class="slider"></span>
                  </span>
                </label>
                <label class="toggle-item">
                  <span>skip_unimount</span>
                  <span class="switch switch-sm">
                    <input type="checkbox" data-action="skip_unimount" data-id="${escapeAttr(m.id)}" data-path="${escapeAttr(m.path)}" ${m.skipUnimount ? "checked" : ""} />
                    <span class="slider"></span>
                  </span>
                </label>
                <label class="toggle-item">
                  <span>skip_mount</span>
                  <span class="switch switch-sm">
                    <input type="checkbox" data-action="skip_mount" data-id="${escapeAttr(m.id)}" data-path="${escapeAttr(m.path)}" ${m.skipMount ? "checked" : ""} />
                    <span class="slider"></span>
                  </span>
                </label>
              </div>`)
        : `<div class="mod-controls">
            <span class="mod-path">${escapeHtml(m.path)}</span>
            ${canDelete ? `<button type="button" class="btn btn-danger-outline btn-sm" data-delete-dir="${escapeAttr(m.id)}">Remove</button>` : ""}
          </div>`;

      const modUmMounts = state.activeMounts.filter((entry) => Array.isArray(entry.mods) && entry.mods.includes(m.id));
      const modExtMounts = state.externalMounts.filter((entry) => Array.isArray(entry.mods) && entry.mods.includes(m.id));
      const modWon = Array.isArray(m.conflictsWon) ? m.conflictsWon : [];
      const modLost = Array.isArray(m.conflictsLost) ? m.conflictsLost : [];
      const canListFiles = m.sourceType === "module" && ((m.overlays && m.overlays.length > 0) || m.mounted) && isSafeModulePath(m.path, m.id);
      const detailCount = modUmMounts.length + modExtMounts.length + modWon.length + modLost.length;
      let detailsHtml = "";
      if (detailCount > 0 || canListFiles) {
        const sections = [];
        if (modUmMounts.length > 0 || modExtMounts.length > 0) {
          const rows = modUmMounts.map((entry) => `<li>[${escapeHtml(entry.type)}] ${escapeHtml(entry.dst)}</li>`)
            .concat(modExtMounts.map((entry) => `<li>[EXT:${escapeHtml(entry.type)}] ${escapeHtml(entry.dst)}</li>`));
          sections.push(`<div class="mod-detail-heading">Active mounts (${rows.length})</div><ul class="mod-detail-list">${rows.join("")}</ul>`);
        }
        if (modWon.length > 0) {
          const rows = modWon.map((c) => `<li>${escapeHtml(c.path)} (shadowed ${escapeHtml(c.other)})</li>`);
          sections.push(`<div class="mod-detail-heading">Conflicts won (${rows.length})</div><ul class="mod-detail-list">${rows.join("")}</ul>`);
        }
        if (modLost.length > 0) {
          const rows = modLost.map((c) => `<li>${escapeHtml(c.path)} (shadowed by ${escapeHtml(c.other)})</li>`);
          sections.push(`<div class="mod-detail-heading">Conflicts lost (${rows.length})</div><ul class="mod-detail-list">${rows.join("")}</ul>`);
        }
        if (canListFiles) {
          sections.push(
            `<button type="button" class="btn btn-tonal btn-sm" data-list-files="1" data-id="${escapeAttr(m.id)}" data-path="${escapeAttr(m.path)}">List overlay files</button>` +
            `<pre class="mod-file-list" style="display:none;"></pre>`
          );
        }
        const summaryParts = [];
        if (modUmMounts.length + modExtMounts.length > 0) summaryParts.push(`${modUmMounts.length + modExtMounts.length} mount(s)`);
        if (modWon.length + modLost.length > 0) summaryParts.push(`${modWon.length + modLost.length} conflict(s)`);
        if (canListFiles && summaryParts.length === 0) summaryParts.push("overlay files");
        detailsHtml = `
          <details class="mod-details">
            <summary>Inspect ${escapeHtml(summaryParts.join(" \u00b7 "))}</summary>
            <div class="mod-detail-body">${sections.join("")}</div>
          </details>
        `;
      }

      return `
        <article class="mod-card ${m.isOrphanCandidate && m.orphanConfidence === "confirmed" ? "is-orphan" : ""}">
          <div class="mod-head">
            <span class="mod-name">${escapeHtml(m.name)}</span>
            <span class="mod-id">${escapeHtml(m.id)}</span>
            ${m.version ? `<span class="mod-ver">${escapeHtml(m.version)}</span>` : ""}
          </div>
          <div class="badge-row">${badges.join("")}</div>
          <div class="mod-desc">${escapeHtml(m.description || "Installed module")}</div>
          ${conflictHtml}
          ${detailsHtml}
          <div class="mod-path">${escapeHtml(m.path)}</div>
          ${controlsHtml}
        </article>
      `;
    }).join("");
  }

  function renderHygiene() {
    const el = $("hygiene-list");
    if (!el) return;

    if (!state.bridgeOnline) {
      el.innerHTML = `<div class="empty-state">Connect root bridge to inspect <code>/data/adb</code>.</div>`;
      return;
    }

    const runtimeHints = {
      mountedDirs: state.adbMountedDirs,
      scriptRefs: state.adbScriptRefs,
      installedPackages: state.adbInstalledPackages
    };
    const statusRank = { orphan: 0, unmatched: 1, active: 2, core: 3 };
    const items = state.adbDirs
      .filter((d) => d.kind === "DIR")
      .map((d) => {
        const meta = d.meta || resolveAdbDirMeta(d.name, state.modules, state.externalCatalog, runtimeHints);
        return { dir: d, meta };
      })
      .sort((a, b) => {
        const ra = Object.prototype.hasOwnProperty.call(statusRank, a.meta.status) ? statusRank[a.meta.status] : 2;
        const rb = Object.prototype.hasOwnProperty.call(statusRank, b.meta.status) ? statusRank[b.meta.status] : 2;
        if (ra !== rb) return ra - rb;
        return a.dir.name.localeCompare(b.dir.name);
      });

    if (items.length === 0) {
      el.innerHTML = `<div class="empty-state">No extra directories found in <code>/data/adb</code>.</div>`;
      return;
    }

    el.innerHTML = items.map(({ dir: d, meta }) => {
      const isCore = Boolean(meta.systemCore);
      const isMounted = Boolean(meta.isMounted);
      const isOrphan = !isCore && !isMounted && Boolean(meta.isOrphan);
      const isConfirmedOrphan = isOrphan && meta.orphanConfidence === "confirmed";
      const canDelete = isOrphan && isSafeOrphanDirName(d.name);

      const inlineBadges = [];
      if (isMounted) inlineBadges.push(`<span class="badge badge-info">Mounted</span>`);
      if (meta.matchedModuleId) {
        const refPrefix = meta.matchedByScript ? "Script: " : "Owner: ";
        inlineBadges.push(`<span class="badge badge-info">${escapeHtml(refPrefix + meta.matchedModuleId)}</span>`);
      } else if (meta.matchedPackage) {
        inlineBadges.push(`<span class="badge badge-info">${escapeHtml("App: " + meta.matchedPackage)}</span>`);
      }
      if (isConfirmedOrphan) {
        inlineBadges.push(`<span class="badge badge-danger">Orphan</span>`);
      } else if (isOrphan) {
        inlineBadges.push(`<span class="badge badge-warn">Unmatched</span>`);
      }

      let actionHtml = `<span class="badge badge-ok">Active</span>`;
      if (isCore) actionHtml = `<span class="badge badge-primary">Core</span>`;
      else if (canDelete) actionHtml = `<button type="button" class="btn btn-danger-outline btn-sm" data-delete-dir="${escapeAttr(d.name)}">Remove</button>`;

      return `
        <div class="hygiene-row">
          <div class="hygiene-meta">
            <div class="setting-title"><code>/data/adb/${escapeHtml(d.name)}</code> ${inlineBadges.join(" ")}</div>
            <div class="setting-desc">${escapeHtml(meta.role)}</div>
          </div>
          ${actionHtml}
        </div>
      `;
    }).join("");
  }

  let scanSeq = 0;
  let writeQueue = Promise.resolve();
  let pendingWrites = 0;

  function enqueueWrite(fn) {
    pendingWrites += 1;
    const run = writeQueue.then(async () => {
      scanSeq += 1;
      try {
        return await fn();
      } finally {
        pendingWrites = Math.max(0, pendingWrites - 1);
      }
    });
    writeQueue = run.catch(() => {});
    return run;
  }

  async function refreshAll() {
    const mySeq = ++scanSeq;
    const res = await ksuExec(SCAN_SCRIPT);
    if (mySeq !== scanSeq) return;
    if (res.errno === 0 && res.stdout.includes("===SYS===")) {
      state.bridgeOnline = true;
      parseScanOutput(res.stdout);
    } else {
      state.bridgeOnline = false;
      state.activeMounts = [];
      state.externalMounts = [];
      state.conflicts = [];
      state.ledgerSource = "none";
      updateStatusUI({});
      renderModules();
      renderActiveMounts();
      renderHygiene();
    }
  }

  function buildUniMountExec(args) {
    const suffix = args ? " " + args : "";
    return `if [ -f /data/adb/modules/unimount/metamount.sh ]; then sh /data/adb/modules/unimount/metamount.sh${suffix} 2>&1; else _mt=$(readlink -f /data/adb/metamodule 2>/dev/null || echo ""); case "$_mt" in */unimount) sh "$_mt/metamount.sh"${suffix} 2>&1 ;; *) echo "UniMount metamount.sh not found" >&2; exit 1 ;; esac; fi`;
  }

  async function loadLogs(viewMode) {
    const mode = viewMode || state.logView || "mountlog";
    state.logView = mode;
    const logEl = $("log-output");
    if (!logEl) return;

    if (!state.bridgeOnline) {
      logEl.textContent = "Root bridge offline. Open UniMount WebUI inside KernelSU Manager to view logs.";
      return;
    }

    if (mode === "procmounts") {
      const res = await ksuExec("pm=/proc/mounts; [ -r /proc/1/mounts ] && pm=/proc/1/mounts; grep -E 'adb|overlay|ksu|unimount|mirror' \"$pm\" 2>/dev/null || cat \"$pm\"");
      logEl.textContent = res.stdout || "No matching mount entries.";
    } else if (mode === "ledger") {
      const res = await ksuExec("_bid=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null); _lbid=$(cat /data/adb/unimount/.last_mount_boot_id 2>/dev/null); if [ -s /dev/unimount_active_mounts ]; then echo '# /dev/unimount_active_mounts'; cat /dev/unimount_active_mounts; elif [ -n \"$_bid\" ] && [ \"$_bid\" = \"$_lbid\" ] && [ -s /data/adb/unimount/active_mounts.list ]; then echo '# /data/adb/unimount/active_mounts.list'; cat /data/adb/unimount/active_mounts.list; else echo 'Active mount ledger is empty for this boot.'; fi");
      logEl.textContent = res.stdout || "Active mount ledger is empty for this boot.";
    } else if (mode === "conflicts") {
      const res = await ksuExec("_bid=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null); _lbid=$(cat /data/adb/unimount/.last_mount_boot_id 2>/dev/null); if [ -s /dev/unimount_conflicts ]; then echo '# /dev/unimount_conflicts (path|winner|shadowed|backend)'; cat /dev/unimount_conflicts; elif [ -n \"$_bid\" ] && [ \"$_bid\" = \"$_lbid\" ] && [ -s /data/adb/unimount/conflicts.list ]; then echo '# /data/adb/unimount/conflicts.list (path|winner|shadowed|backend)'; cat /data/adb/unimount/conflicts.list; else echo 'No multi-module file conflicts recorded for this boot.'; fi");
      logEl.textContent = res.stdout || "No multi-module file conflicts recorded for this boot.";
    } else if (mode === "srhistory") {
      const res = await ksuExec("if [ -s /data/adb/unimount/soft_reboot.history ]; then echo '# /data/adb/unimount/soft_reboot.history (latest 20 runs)'; cat /data/adb/unimount/soft_reboot.history; elif [ -r /data/adb/unimount/mount.log ]; then _h=$(grep -E '\\[SOFT_REBOOT_(OK|RECOVERY|ABORT)\\]' /data/adb/unimount/mount.log 2>/dev/null | tail -n 20); if [ -n \"$_h\" ]; then echo '# soft-reboot entries from mount.log'; printf '%s\\n' \"$_h\"; else echo 'No soft-reboot history recorded yet.'; fi; else echo 'No soft-reboot history recorded yet.'; fi");
      logEl.textContent = res.stdout || "No soft-reboot history recorded yet.";
    } else {
      const res = await ksuExec("if [ -r /data/adb/unimount/mount.log ]; then tail -n 500 /data/adb/unimount/mount.log; else echo 'mount.log is empty. Run metamount.sh from the Status tab to populate.'; fi");
      logEl.textContent = res.stdout || "mount.log is empty.";
    }
  }

  function getLastOutputLine(res) {
    for (const field of [res && res.stdout, res && res.stderr]) {
      const lines = String(field || "")
        .trim()
        .split(/\r?\n/)
        .map((l) => l.trim())
        .filter(Boolean);
      if (lines.length > 0) return lines[lines.length - 1];
    }
    return "";
  }

  async function runRootAction(cmd, successMsg, timeoutMs, suppressErrorToast) {
    if (!state.bridgeOnline) {
      showToast("Root bridge offline");
      return { errno: 127, stdout: "", stderr: "offline" };
    }
    const res = await ksuExec(cmd, timeoutMs);
    if (res.errno === 0) {
      if (successMsg) showToast(successMsg);
    } else if (!suppressErrorToast) {
      showToast(`Action failed (errno ${res.errno})`);
    }
    return res;
  }

  let reconcileTimer = null;
  let reconcileQueued = false;
  let configGeneration = 0;

  async function runMetamount(silent) {
    if (reconcileTimer) {
      clearTimeout(reconcileTimer);
      reconcileTimer = null;
    }
    if (!state.bridgeOnline) return;
    if (state.reconciling) {
      reconcileQueued = true;
      return;
    }
    state.reconciling = true;
    if (!silent) showToast("Running metamount.sh...");
    try {
      await writeQueue.catch(() => {});
      const startGen = configGeneration;
      const res = await runRootAction(
        buildUniMountExec(""),
        silent ? "Mounts reconciled" : "metamount.sh completed",
        20000
      );
      if (res.errno === 0 && configGeneration === startGen && !reconcileQueued) {
        state.reconcileNeeded = false;
      }
      await refreshAll();
      if (state.logView) loadLogs(state.logView);
    } finally {
      state.reconciling = false;
      if (reconcileQueued) {
        reconcileQueued = false;
        runMetamount(true);
      }
    }
  }

  function scheduleAutoReconcile() {
    if (!state.bridgeOnline) return;
    state.reconcileNeeded = true;
    updateReconcileBanner();
    if (reconcileTimer) clearTimeout(reconcileTimer);
    reconcileTimer = setTimeout(() => {
      reconcileTimer = null;
      runMetamount(true);
    }, 450);
  }

  async function saveConfig() {
    if (!state.bridgeOnline) {
      showToast("Root bridge offline");
      updateConfigUI();
      return;
    }
    configGeneration += 1;
    const flag = (id, defVal) => {
      const el = $(id);
      if (!el) return defVal;
      return el.checked ? "1" : "0";
    };
    const backendEl = $("cfg-mount-backend");
    const backend = backendEl && MOUNT_BACKENDS.includes(backendEl.value) ? backendEl.value : "auto";
    const mode = $("cfg-manual-mode") && $("cfg-manual-mode").checked ? "manual" : "auto";
    const payload = [
      `MOUNT_BACKEND=${backend}`,
      `MOUNT_MODE=${mode}`,
      `SELINUX_MIRROR=${flag("cfg-selinux-mirror", "1")}`,
      `LOG_VERBOSE=${flag("cfg-log-verbose", "1")}`,
      `BOOTLOOP_GUARD=${flag("cfg-bootloop-guard", "1")}`,
      `PROTECT_CRITICAL_PATHS=${flag("cfg-protect-critical", "1")}`
    ].join("\\n");

    const res = await enqueueWrite(() =>
      runRootAction(
        `mkdir -p /data/adb/unimount && printf '${payload}\\n' > /data/adb/unimount/config.conf`,
        "Saved config.conf — reconciling mounts..."
      )
    );
    if (pendingWrites === 0) {
      await refreshAll();
    }
    if (res && res.errno === 0) {
      scheduleAutoReconcile();
    }
  }

  function switchTab(target) {
    document.querySelectorAll(".nav-tab").forEach((btn) => {
      const active = btn.getAttribute("data-tab") === target;
      btn.classList.toggle("active", active);
      btn.setAttribute("aria-selected", active ? "true" : "false");
    });
    document.querySelectorAll(".tab-panel").forEach((panel) => {
      panel.classList.toggle("active", panel.id === "panel-" + target);
    });
    if (target === "diagnostics") loadLogs(state.logView);
  }

  async function copyText(text) {
    if (!text) return false;
    try {
      if (navigator.clipboard && typeof navigator.clipboard.writeText === "function") {
        await navigator.clipboard.writeText(text);
        return true;
      }
    } catch (_e) {}
    try {
      const ta = document.createElement("textarea");
      ta.value = text;
      ta.style.position = "fixed";
      ta.style.opacity = "0";
      document.body.appendChild(ta);
      ta.select();
      const ok = document.execCommand("copy");
      document.body.removeChild(ta);
      return ok;
    } catch (_e) {
      return false;
    }
  }

  function escapeHtml(str) {
    const raw = str === null || str === undefined ? "" : String(str);
    return raw
      .replace(/&/g, "&amp;")
      .replace(/</g, "&lt;")
      .replace(/>/g, "&gt;")
      .replace(/"/g, "&quot;");
  }

  function escapeAttr(str) {
    return escapeHtml(str).replace(/'/g, "&#39;");
  }

  if (typeof document !== "undefined") document.addEventListener("DOMContentLoaded", async () => {
    const savedTheme = readPref(THEME_STORAGE_KEY, "system");
    const savedDyn = readPref(DYNAMIC_STORAGE_KEY, "true") !== "false";
    applyTheme(savedTheme, savedDyn);

    if (window.matchMedia) {
      const mq = window.matchMedia("(prefers-color-scheme: dark)");
      if (typeof mq.addEventListener === "function") {
        mq.addEventListener("change", () => {
          if (state.themeMode === "system") applyTheme("system", state.dynamicColor);
        });
      }
    }

    state.bundledCatalog = await loadExternalDirCatalog("./known_dirs.json");

    document.querySelectorAll(".nav-tab").forEach((btn) => {
      btn.addEventListener("click", () => switchTab(btn.getAttribute("data-tab")));
    });

    const tileMounts = $("tile-mounts");
    if (tileMounts) {
      tileMounts.addEventListener("click", () => {
        const sec = $("active-mounts-section");
        if (sec) sec.scrollIntoView({ behavior: "smooth", block: "start" });
      });
    }
    const tileModules = $("tile-modules");
    if (tileModules) {
      tileModules.addEventListener("click", () => switchTab("modules"));
    }

    const envToggle = $("btn-env-toggle");
    const envExtra = $("env-extra");
    if (envToggle && envExtra) {
      envToggle.addEventListener("click", () => {
        const collapsed = envExtra.classList.toggle("collapsed");
        envToggle.setAttribute("aria-expanded", collapsed ? "false" : "true");
      });
    }

    const themeCycleBtn = $("btn-theme-cycle");
    if (themeCycleBtn) {
      themeCycleBtn.addEventListener("click", () => {
        const next = THEME_MODES[(THEME_MODES.indexOf(state.themeMode) + 1) % THEME_MODES.length];
        writePref(THEME_STORAGE_KEY, next);
        applyTheme(next, state.dynamicColor);
      });
    }

    document.querySelectorAll("#theme-mode-tabs .seg-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        const next = btn.getAttribute("data-theme-set");
        writePref(THEME_STORAGE_KEY, next);
        applyTheme(next, state.dynamicColor);
      });
    });

    const dynToggle = $("cfg-dynamic-color");
    if (dynToggle) {
      dynToggle.addEventListener("change", () => {
        writePref(DYNAMIC_STORAGE_KEY, dynToggle.checked ? "true" : "false");
        applyTheme(state.themeMode, dynToggle.checked);
      });
    }

    document.querySelectorAll("#filter-chips .chip").forEach((chip) => {
      chip.addEventListener("click", () => {
        document.querySelectorAll("#filter-chips .chip").forEach((c) => c.classList.remove("active"));
        chip.classList.add("active");
        state.filter = chip.getAttribute("data-filter");
        renderModules();
      });
    });

    const searchInput = $("module-search");
    const clearSearchBtn = $("btn-clear-search");
    if (searchInput) {
      searchInput.addEventListener("input", (e) => {
        state.search = e.target.value.trim();
        if (clearSearchBtn) clearSearchBtn.classList.toggle("visible", state.search.length > 0);
        renderModules();
      });
    }
    if (clearSearchBtn && searchInput) {
      clearSearchBtn.addEventListener("click", () => {
        searchInput.value = "";
        state.search = "";
        clearSearchBtn.classList.remove("visible");
        renderModules();
        searchInput.focus();
      });
    }

    const mountSearchInput = $("mount-search");
    if (mountSearchInput) {
      mountSearchInput.addEventListener("input", (e) => {
        state.mountSearch = e.target.value.trim();
        renderActiveMounts();
      });
    }

    const refreshBtn = $("btn-refresh");
    if (refreshBtn) {
      refreshBtn.addEventListener("click", async () => {
        showToast("Rescanning /data/adb...");
        await refreshAll();
      });
    }

    const resetGuardBtn = $("btn-reset-guard");
    if (resetGuardBtn) {
      resetGuardBtn.addEventListener("click", async () => {
        configGeneration += 1;
        const res = await enqueueWrite(() =>
          runRootAction(
            "echo 0 > /data/adb/unimount/.boot_fail_count && rm -f /data/adb/unimount/.bypass_boot_id /data/adb/unimount/.lateload_guard_pending /data/adb/unimount/.last_attempt_boot_id",
            "Bootloop guard reset — mounting..."
          )
        );
        if (res && res.errno === 0) {
          await runMetamount(true);
        } else if (pendingWrites === 0) {
          await refreshAll();
        }
      });
    }

    const mergeUpdates = async () => {
      configGeneration += 1;
      const cmd = `
        ${buildUniMountExec("--unmount-all")} || exit 1
        mkdir -p /data/adb/modules
        for d in /data/adb/modules_update/*; do
          if [ ! -d "$d" ] || [ -L "$d" ]; then continue; fi
          id=$(basename "$d")
          case "$id" in ''|.|..|unimount|*.bak.*) continue ;; esac
          _dst="/data/adb/modules/$id"
          _bak="/data/adb/modules/.$id.bak.$$"
          rm -rf "$_bak" 2>/dev/null || true
          if [ -d "$_dst" ]; then
            mv "$_dst" "$_bak" || exit 1
          fi
          if mv "$d" "$_dst"; then
            for _flag in skip_unimount disable; do
              if [ -e "$_bak/$_flag" ] && [ ! -e "$_dst/$_flag" ]; then
                touch "$_dst/$_flag" 2>/dev/null || true
              fi
            done
            rm -rf "$_bak" 2>/dev/null || true
          else
            if [ -d "$_bak" ]; then
              mv "$_bak" "$_dst" 2>/dev/null || true
            fi
            exit 1
          fi
        done
      `;
      const res = await enqueueWrite(() => runRootAction(cmd, "Merged modules_update", 20000));
      if (pendingWrites === 0) {
        await refreshAll();
      }
      if (res && res.errno === 0) scheduleAutoReconcile();
    };
    const mergeBtn = $("btn-merge-now");
    const syncBtn = $("btn-sync-updates");
    if (mergeBtn) mergeBtn.addEventListener("click", mergeUpdates);
    if (syncBtn) syncBtn.addEventListener("click", mergeUpdates);

    const runBtn = $("btn-run-metamount");
    const reconcileNowBtn = $("btn-reconcile-now");
    const dismissReconcileBtn = $("btn-dismiss-reconcile");
    if (runBtn) runBtn.addEventListener("click", () => runMetamount(false));
    if (reconcileNowBtn) reconcileNowBtn.addEventListener("click", () => runMetamount(false));
    if (dismissReconcileBtn) {
      dismissReconcileBtn.addEventListener("click", () => {
        state.reconcileNeeded = false;
        updateReconcileBanner();
      });
    }

    const softRebootDialog = $("soft-reboot-dialog");
    const openSoftRebootBtn = $("btn-soft-reboot");
    const bannerSoftRebootBtn = $("btn-banner-soft-reboot");
    const checkPreflightBtn = $("btn-check-preflight");
    const dialogRecheckBtn = $("btn-dialog-recheck");
    const cancelSoftRebootBtn = $("btn-cancel-soft-reboot");
    const confirmSoftRebootBtn = $("btn-confirm-soft-reboot");

    const runPreflightCheck = async (silentToast) => {
      if (!state.bridgeOnline) {
        if (!silentToast) showToast("Root bridge offline");
        return;
      }
      if (!silentToast) showToast("Checking soft-reboot pre-flight...");
      const res = await ksuExec(buildUniMountExec("--preflight"), 8000);
      const rawLine = getLastOutputLine(res);
      const prevLast = (state.softReboot && state.softReboot.last) || "";
      state.softReboot = parsePreflightOutput(rawLine || (res.errno === 0 ? "READY: ok" : "BLOCKED: pre-flight failed"), prevLast);
      setText("sys-softreboot", formatSoftRebootStatus(state.softReboot));
      renderSoftRebootDialogStatus();
      if (!silentToast) {
        showToast(state.softReboot.ready ? "Pre-flight READY" : `Pre-flight BLOCKED: ${state.softReboot.reason}`);
      }
    };

    const runSoftReboot = async () => {
      showToast("Triggering guarded userspace soft reboot...");
      const res = await runRootAction(
        buildUniMountExec("--soft-reboot"),
        "Soft reboot triggered (60s watchdog armed)",
        20000,
        true
      );
      if (res.errno !== 0 && state.bridgeOnline) {
        const detail = getLastOutputLine(res);
        showToast(detail ? `Soft reboot failed: ${detail}` : `Soft reboot failed (errno ${res.errno})`);
      }
    };

    const promptSoftReboot = () => {
      renderSoftRebootDialogStatus();
      if (softRebootDialog && typeof softRebootDialog.showModal === "function") {
        softRebootDialog.showModal();
        runPreflightCheck(true);
      } else if (window.confirm("Restart Android userspace (metamount.sh --soft-reboot with 60s auto-recovery watchdog) so newly mounted overlays take effect without resetting kernel boot_id?")) {
        runSoftReboot();
      }
    };

    if (openSoftRebootBtn) openSoftRebootBtn.addEventListener("click", promptSoftReboot);
    if (bannerSoftRebootBtn) bannerSoftRebootBtn.addEventListener("click", promptSoftReboot);
    if (checkPreflightBtn) checkPreflightBtn.addEventListener("click", () => runPreflightCheck(false));
    if (dialogRecheckBtn) dialogRecheckBtn.addEventListener("click", () => runPreflightCheck(false));
    if (cancelSoftRebootBtn && softRebootDialog) {
      cancelSoftRebootBtn.addEventListener("click", () => softRebootDialog.close());
    }
    if (confirmSoftRebootBtn) {
      confirmSoftRebootBtn.addEventListener("click", async () => {
        if (softRebootDialog && softRebootDialog.open) softRebootDialog.close();
        await runSoftReboot();
      });
    }
    if (softRebootDialog) {
      softRebootDialog.addEventListener("click", (e) => {
        if (e.target === softRebootDialog) softRebootDialog.close();
      });
    }

    const unmountDialog = $("unmount-dialog");
    const unmountDesc = $("unmount-dialog-desc");
    const openUnmountBtn = $("btn-emergency-unmount");
    const cancelUnmountBtn = $("btn-cancel-unmount");
    const confirmUnmountBtn = $("btn-confirm-unmount");

    const runEmergencyUnmount = async () => {
      showToast("Detaching active mounts...");
      const res = await runRootAction(
        buildUniMountExec("--unmount-all"),
        null,
        15000
      );
      if (res.errno === 0) {
        state.reconcileNeeded = false;
        const summary = (res.stdout || "").trim().split(/\r?\n/).pop();
        showToast(summary || "Unmount completed");
      }
      await refreshAll();
      if (state.logView === "ledger" || state.logView === "mountlog" || state.logView === "conflicts") loadLogs(state.logView);
    };

    if (openUnmountBtn) {
      openUnmountBtn.addEventListener("click", () => {
        const overlays = state.activeMounts.filter((m) => m.type === "OVERLAYFS").length;
        const mirrors = state.activeMounts.filter((m) => m.type === "DIR_MIRROR" || m.type === "TMPFS_MIRROR").length;
        const binds = state.activeMounts.length - overlays - mirrors;
        const parts = [];
        if (overlays > 0) parts.push(`${overlays} overlay(s)`);
        if (mirrors > 0) parts.push(`${mirrors} mirror(s)`);
        if (binds > 0 || parts.length === 0) parts.push(`${binds} file bind(s)`);
        const msg =
          `Detach ${parts.join(", ")} currently tracked in /dev/unimount_active_mounts without rebooting.`;
        if (unmountDesc) unmountDesc.textContent = msg;
        if (unmountDialog && typeof unmountDialog.showModal === "function") {
          unmountDialog.showModal();
        } else if (window.confirm(msg)) {
          runEmergencyUnmount();
        }
      });
    }
    if (cancelUnmountBtn && unmountDialog) {
      cancelUnmountBtn.addEventListener("click", () => unmountDialog.close());
    }
    if (confirmUnmountBtn) {
      confirmUnmountBtn.addEventListener("click", async () => {
        if (unmountDialog && unmountDialog.open) unmountDialog.close();
        await runEmergencyUnmount();
      });
    }
    if (unmountDialog) {
      unmountDialog.addEventListener("click", (e) => {
        if (e.target === unmountDialog) unmountDialog.close();
      });
    }

    CONFIG_SWITCH_IDS.forEach((id) => {
      const el = $(id);
      if (el) el.addEventListener("change", saveConfig);
    });

    document.body.addEventListener("change", async (e) => {
      const t = e.target;
      if (!t || !t.dataset || !t.dataset.action) return;

      const action = t.dataset.action;
      const modId = t.dataset.id;
      const modPath = t.dataset.path;
      const checked = Boolean(t.checked);

      if (!isSafeModuleId(modId)) {
        showToast("Blocked invalid module ID");
        return;
      }

      if (action !== "whitelist" && action !== "skip_unimount" && action !== "skip_mount") {
        return;
      }

      if ((action === "skip_unimount" || action === "skip_mount") && !isSafeModulePath(modPath, modId)) {
        showToast("Blocked invalid module path");
        return;
      }

      const isManualMode = state.config.MOUNT_MODE === "manual";
      const pinWord = isManualMode ? "whitelist" : "priority list";
      configGeneration += 1;

      const res = await enqueueWrite(() => {
        if (action === "whitelist") {
          if (checked) {
            return runRootAction(
              `mkdir -p /data/adb/unimount && { if [ -s /data/adb/unimount/modules.txt ] && [ -n "$(tail -c 1 /data/adb/unimount/modules.txt 2>/dev/null)" ]; then printf '\\n' >> /data/adb/unimount/modules.txt; fi; grep -Fxq -- ${shellQuote(modId)} /data/adb/unimount/modules.txt 2>/dev/null || printf '%s\\n' ${shellQuote(modId)} >> /data/adb/unimount/modules.txt; }`,
              `Added ${modId} to ${pinWord}`
            );
          }
          return runRootAction(
            `mkdir -p /data/adb/unimount && if [ -f /data/adb/unimount/modules.txt ]; then _tmp="/data/adb/unimount/.modules.$$.tmp"; grep -Fxv -- ${shellQuote(modId)} /data/adb/unimount/modules.txt > "$_tmp" 2>/dev/null; _rc=$?; if [ "$_rc" -le 1 ]; then mv -f "$_tmp" /data/adb/unimount/modules.txt || { rm -f "$_tmp" 2>/dev/null; exit 1; }; else rm -f "$_tmp" 2>/dev/null; exit 1; fi; fi`,
            `Removed ${modId} from ${pinWord}`
          );
        }
        if (checked) {
          return runRootAction(`touch -- ${shellQuote(modPath + "/" + action)}`, `Set ${action} on ${modId}`);
        }
        return runRootAction(`rm -f -- ${shellQuote(modPath + "/" + action)}`, `Cleared ${action} on ${modId}`);
      });

      if (pendingWrites === 0) {
        await refreshAll();
      }
      if (res && res.errno === 0) {
        scheduleAutoReconcile();
      }
    });

    document.body.addEventListener("click", async (e) => {
      const btn = e.target.closest("[data-delete-dir]");
      if (!btn) return;
      const dirName = btn.getAttribute("data-delete-dir");
      if (!isSafeOrphanDirName(dirName) || state.adbMountedDirs.has(dirName)) {
        showToast("Blocked deletion of protected or mounted directory");
        return;
      }

      if (btn.dataset.armed !== "1") {
        btn.dataset.armed = "1";
        const origText = btn.textContent;
        btn.textContent = "Confirm";
        setTimeout(() => {
          if (btn.isConnected && btn.dataset.armed === "1") {
            btn.dataset.armed = "0";
            btn.textContent = origText;
          }
        }, 4000);
        return;
      }

      const safeDelCmd = `for _mi in /proc/1/mountinfo /proc/self/mountinfo /proc/mounts; do if [ -r "$_mi" ] && grep -Fq ${shellQuote("/adb/" + dirName)} "$_mi" 2>/dev/null; then echo "Refused: active mount detected" >&2; exit 1; fi; done; rm -rf -- ${shellQuote("/data/adb/" + dirName)}`;
      await enqueueWrite(() =>
        runRootAction(safeDelCmd, `Removed /data/adb/${dirName}`)
      );
      if (pendingWrites === 0) {
        await refreshAll();
      }
    });

    document.body.addEventListener("click", async (e) => {
      const btn = e.target.closest("[data-list-files]");
      if (!btn) return;
      const modId = btn.getAttribute("data-id") || "";
      const modPath = btn.getAttribute("data-path") || "";
      if (!isSafeModulePath(modPath, modId)) {
        showToast("Blocked invalid module path");
        return;
      }
      const outEl = btn.nextElementSibling;
      if (!outEl || !outEl.classList.contains("mod-file-list")) return;
      if (btn.dataset.loaded === "1") {
        const hidden = outEl.style.display === "none";
        outEl.style.display = hidden ? "block" : "none";
        btn.textContent = hidden ? "Hide overlay files" : "List overlay files";
        return;
      }
      if (!state.bridgeOnline) {
        showToast("Root bridge offline");
        return;
      }
      btn.disabled = true;
      btn.textContent = "Listing...";
      const p = shellQuote(modPath);
      const cmd = `for _sub in system vendor product system_ext odm prism optics; do [ -d ${p}/"$_sub" ] && find ${p}/"$_sub" \\( -type f -o -type l \\) 2>/dev/null; done | sed "s|^${modPath.replace(/[|&\\]/g, "\\$&")}||" | head -n 200`;
      const res = await ksuExec(cmd, 8000);
      btn.disabled = false;
      const lines = (res.stdout || "").trim();
      outEl.textContent = lines || "(no overlay files found)";
      outEl.style.display = "block";
      btn.dataset.loaded = "1";
      btn.textContent = "Hide overlay files";
    });

    document.querySelectorAll("#log-view-tabs .seg-btn").forEach((btn) => {
      btn.addEventListener("click", () => {
        document.querySelectorAll("#log-view-tabs .seg-btn").forEach((b) => {
          b.classList.remove("active");
          b.setAttribute("aria-selected", "false");
        });
        btn.classList.add("active");
        btn.setAttribute("aria-selected", "true");
        loadLogs(btn.getAttribute("data-log-view"));
      });
    });

    const exportDiagBtn = $("btn-export-diag");
    if (exportDiagBtn) {
      exportDiagBtn.addEventListener("click", async () => {
        if (!state.bridgeOnline) {
          showToast("Root bridge offline");
          return;
        }
        showToast("Building diagnostics bundle...");
        const diagCmd = [
          `echo "=== UniMount ${APP_VERSION} (${APP_VERSION_CODE}) Diagnostics ==="`,
          `echo "Date: $(date '+%Y-%m-%d %H:%M:%S %z' 2>/dev/null || echo unknown)"`,
          `echo "Kernel: $(uname -r 2>/dev/null) ($(uname -m 2>/dev/null))"`,
          `echo "Android: $(getprop ro.build.version.release 2>/dev/null) (SDK $(getprop ro.build.version.sdk 2>/dev/null)) | SELinux: $(getenforce 2>/dev/null)"`,
          `echo "--- PREFLIGHT ---"`,
          `${buildUniMountExec("--preflight")} || true`,
          `echo "--- CONFIG ---"`,
          `[ -r /data/adb/unimount/config.conf ] && cat /data/adb/unimount/config.conf || echo "(missing)"`,
          `echo "--- ACTIVE LEDGER ---"`,
          `[ -s /dev/unimount_active_mounts ] && cat /dev/unimount_active_mounts || echo "(empty)"`,
          `echo "--- CONFLICTS ---"`,
          `[ -s /dev/unimount_conflicts ] && cat /dev/unimount_conflicts || echo "(none)"`,
          `echo "--- SOFT REBOOT HISTORY ---"`,
          `[ -s /data/adb/unimount/soft_reboot.history ] && cat /data/adb/unimount/soft_reboot.history || echo "(none)"`,
          `echo "--- MOUNT LOG (tail 80) ---"`,
          `[ -r /data/adb/unimount/mount.log ] && tail -n 80 /data/adb/unimount/mount.log || echo "(empty)"`
        ].join("\n");
        const res = await ksuExec(diagCmd, 12000);
        const bundle = (res.stdout || "").trim();
        if (!bundle) {
          showToast("Failed to collect diagnostics");
          return;
        }
        const ok = await copyText(bundle);
        showToast(ok ? "Diagnostics bundle copied to clipboard" : "Copy unavailable");
      });
    }

    const copyLogBtn = $("btn-copy-log");
    if (copyLogBtn) {
      copyLogBtn.addEventListener("click", async () => {
        const logEl = $("log-output");
        const ok = await copyText(logEl ? logEl.textContent : "");
        showToast(ok ? "Copied to clipboard" : "Copy unavailable");
      });
    }

    const clearLogBtn = $("btn-clear-log");
    if (clearLogBtn) {
      clearLogBtn.addEventListener("click", async () => {
        const res = await runRootAction("echo '=== Log Cleared ===' > /data/adb/unimount/mount.log", "Log cleared");
        if (res.errno === 0) {
          document.querySelectorAll("#log-view-tabs .seg-btn").forEach((b) => {
            const active = b.getAttribute("data-log-view") === "mountlog";
            b.classList.toggle("active", active);
            b.setAttribute("aria-selected", active ? "true" : "false");
          });
          loadLogs("mountlog");
        }
      });
    }

    await refreshAll();
  });

  if (typeof module !== "undefined" && module.exports) {
    module.exports = {
      APP_VERSION,
      APP_VERSION_CODE,
      CORE_ADB_DIRS,
      SCAN_SCRIPT,
      normalizeKey,
      isSafeModuleId,
      isSafeOrphanDirName,
      shellQuote,
      resolveAdbDirMeta,
      classifyModule,
      detectZygiskProvider,
      resolveEffectiveBackend,
      formatMountBreakdown,
      parsePreflightOutput,
      formatSoftRebootStatus,
      parseScanOutputData
    };
  }
})();
