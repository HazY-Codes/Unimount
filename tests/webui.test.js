"use strict";

const assert = require("assert");
const fs = require("fs");
const path = require("path");

const app = require(path.resolve(__dirname, "../webroot/app.js"));
const knownDirs = JSON.parse(
  fs.readFileSync(path.resolve(__dirname, "../webroot/known_dirs.json"), "utf8")
);

let passed = 0;
function test(name, fn) {
  fn();
  passed += 1;
}

test("exports and version parity", () => {
  assert.strictEqual(app.APP_VERSION, "v2.7.2");
  assert.strictEqual(app.APP_VERSION_CODE, "272");
  assert.strictEqual(typeof app.CORE_ADB_DIRS, "object");
  assert.ok(Object.prototype.hasOwnProperty.call(app.CORE_ADB_DIRS, "unimount"));
  assert.ok(Object.prototype.hasOwnProperty.call(app.CORE_ADB_DIRS, "modules"));
  assert.ok(typeof app.SCAN_SCRIPT === "string" && app.SCAN_SCRIPT.includes("===SYS==="));
  assert.ok(app.SCAN_SCRIPT.includes("--preflight"));
  assert.ok(app.SCAN_SCRIPT.includes("__HAS_WEBUI=1"));
  assert.ok(app.SCAN_SCRIPT.includes("__HAS_HOSTS=1"));
});

test("safety validators and shellQuote", () => {
  assert.strictEqual(app.normalizeKey("Vector-SRX_v1"), "vectorsrxv1");
  assert.strictEqual(app.isSafeModuleId("unimount"), true);
  assert.strictEqual(app.isSafeModuleId("my.mod-1_a"), true);
  assert.strictEqual(app.isSafeModuleId("../etc"), false);
  assert.strictEqual(app.isSafeModuleId("bad id"), false);
  assert.strictEqual(app.isSafeOrphanDirName("leftover_dir"), true);
  assert.strictEqual(app.isSafeOrphanDirName("modules"), false);
  assert.strictEqual(app.isSafeOrphanDirName("unimount"), false);
  assert.strictEqual(app.isSafeOrphanDirName(".."), false);
  assert.strictEqual(app.shellQuote("a'b"), "'a'\\''b'");
});

test("parsePreflightOutput and formatSoftRebootStatus", () => {
  const ready = app.parsePreflightOutput(
    "READY: /system/bin/app_process64 executable | /system/bin non-nosuid | SELinux=Enforcing | watchdog=60s root-cgroup",
    "2026-12-20 12:00:00 [SOFT_REBOOT_OK] Zygote recovered cleanly"
  );
  assert.strictEqual(ready.ready, true);
  assert.strictEqual(ready.reason, "ok");
  assert.strictEqual(ready.watchdog, "60s root-cgroup");
  assert.ok(app.formatSoftRebootStatus(ready).includes("Ready"));
  assert.ok(app.formatSoftRebootStatus(ready).includes("last OK"));

  const blocked = app.parsePreflightOutput(
    "BLOCKED: /system/bin mounted nosuid (bind/overlay conflict) | watchdog=60s root-cgroup",
    "2026-12-20 12:00:00 [SOFT_REBOOT_ABORT] pre-flight failed"
  );
  assert.strictEqual(blocked.ready, false);
  assert.ok(blocked.reason.includes("nosuid"));
  assert.ok(app.formatSoftRebootStatus(blocked).includes("Blocked"));
  assert.ok(app.formatSoftRebootStatus(blocked).includes("last aborted"));
});

test("resolveEffectiveBackend and formatMountBreakdown", () => {
  assert.strictEqual(app.resolveEffectiveBackend({ MOUNT_BACKEND: "auto" }, true), "overlayfs");
  assert.strictEqual(app.resolveEffectiveBackend({ MOUNT_BACKEND: "auto" }, false), "mirror_bind");
  assert.strictEqual(app.resolveEffectiveBackend({ MOUNT_BACKEND: "file_bind_only" }, true), "file_bind_only");
  assert.strictEqual(app.resolveEffectiveBackend({ MOUNT_BACKEND: "mirror_bind" }, true), "mirror_bind");
  assert.strictEqual(
    app.formatMountBreakdown({ overlays: 2, dirMirrors: 0, tmpfsMirrors: 1, binds: 3 }),
    "2 overlays, 1 tmpfs mirror, 3 binds"
  );
});

test("classifyModule: Zygisk, Zygisk Provider, Overlay+Hosts, Daemon/Service, SysProp, SEPolicy, WebUI/Action", () => {
  const vectorMod = {
    id: "vector-srx",
    name: "Vector-SRX",
    overlays: [],
    hasScripts: true,
    hasBootScripts: true,
    hasZygisk: true,
    hasSepolicy: true,
    isApkScript: true,
    mountedExternally: true,
    isMetamodule: false,
    isPendingStub: false
  };
  const cls = app.classifyModule(vectorMod);
  assert.strictEqual(cls.kind, "zygisk");
  assert.strictEqual(cls.label, "Zygisk");
  assert.ok(cls.capabilities.includes("SEPolicy"));

  const zProv = app.classifyModule({ id: "rezygisk", name: "ReZygisk", overlays: [], hasBootScripts: true });
  assert.strictEqual(zProv.kind, "zygisk_provider");
  assert.strictEqual(zProv.label, "Zygisk Provider");

  const hostsMod = app.classifyModule({ id: "Re-Malwack", name: "Re-Malwack", overlays: ["/system"], hasHosts: true, hasWebUI: true, hasAction: true });
  assert.strictEqual(hostsMod.kind, "overlay");
  assert.ok(hostsMod.label.includes("/system"));
  assert.deepStrictEqual(hostsMod.capabilities, ["Hosts", "WebUI", "Action"]);

  const daemonMod = app.classifyModule({ id: "shellscaled", name: "Shellscaled", overlays: [], hasBootScripts: true, hasWebUI: true, hasBin: true });
  assert.strictEqual(daemonMod.kind, "service");
  assert.strictEqual(daemonMod.label, "Daemon / Service");
  assert.deepStrictEqual(daemonMod.capabilities, ["WebUI", "CLI"]);

  assert.strictEqual(app.classifyModule({ id: "propmod", name: "PropMod", overlays: [], hasSysProp: true }).kind, "sysprop");
  assert.strictEqual(app.classifyModule({ id: "semod", name: "SEMod", overlays: [], hasSepolicy: true }).kind, "sepolicy");
  assert.strictEqual(app.classifyModule({ id: "uimod", name: "UIMod", overlays: [], hasWebUI: true, hasAction: true }).kind, "webui");
});

test("classifyModule: Pending Install stub and Metamodule", () => {
  const stub = {
    id: "revanced_yt",
    name: "YouTube ReVanced",
    overlays: [],
    hasScripts: false,
    hasZygisk: false,
    isMetamodule: false,
    isPendingStub: true
  };
  assert.strictEqual(app.classifyModule(stub).kind, "pending");

  const meta = Object.assign({}, stub, { id: "unimount", isMetamodule: true, isPendingStub: false });
  assert.strictEqual(app.classifyModule(meta).kind, "metamodule");
});

test("resolveAdbDirMeta: app-owned, script-referenced, mounted, sui & vdbackup catalog, and orphan", () => {
  const mods = [
    { id: "zygisk_lsposed", name: "LSPosed", path: "/data/adb/modules/zygisk_lsposed" },
    { id: "vdbackup", name: "VDBackup", path: "/data/adb/modules/vdbackup" }
  ];
  const appOwned = app.resolveAdbDirMeta("mmrl", mods, knownDirs, {
    installedPackages: new Set(["com.dergoogler.mmrl"])
  });
  assert.strictEqual(appOwned.status, "active");
  assert.strictEqual(appOwned.isOrphan, false);
  assert.strictEqual(appOwned.matchedPackage, "com.dergoogler.mmrl");

  const vdMeta = app.resolveAdbDirMeta("vdbackup", mods, knownDirs, {});
  assert.strictEqual(vdMeta.status, "active");
  assert.strictEqual(vdMeta.matchedModuleId, "vdbackup");

  const suiOrphan = app.resolveAdbDirMeta("sui", mods, knownDirs, {});
  assert.strictEqual(suiOrphan.status, "orphan");
  assert.strictEqual(suiOrphan.orphanConfidence, "confirmed");
  assert.ok(suiOrphan.name.includes("Sui"));

  const scriptRef = app.resolveAdbDirMeta("custom_data", mods, knownDirs, {
    scriptRefs: new Map([["custom_data", ["zygisk_lsposed"]]])
  });
  assert.strictEqual(scriptRef.status, "active");
  assert.strictEqual(scriptRef.matchedByScript, true);

  const mountedDir = app.resolveAdbDirMeta("tmp_mount", mods, knownDirs, {
    mountedDirs: new Set(["tmp_mount"])
  });
  assert.strictEqual(mountedDir.status, "active");
  assert.strictEqual(mountedDir.isMounted, true);

  const orphan = app.resolveAdbDirMeta("rezygisk", mods, knownDirs, {});
  assert.strictEqual(orphan.status, "orphan");
  assert.strictEqual(orphan.isOrphan, true);
  assert.strictEqual(orphan.orphanConfidence, "confirmed");
});

test("detectZygiskProvider detects module and built-in KernelSU Zygisk", () => {
  const fromMod = app.detectZygiskProvider(
    [{ id: "rezygisk", name: "ReZygisk", sourceType: "module", disabled: false, remove: false }],
    [],
    {}
  );
  assert.ok(fromMod.includes("ReZygisk"));

  const fromBuiltin = app.detectZygiskProvider([], [], { BUILTIN_ZYGISK: "1" });
  assert.ok(fromBuiltin.toLowerCase().includes("zygisk"));
});

test("parseScanOutputData end-to-end synthetic scan", () => {
  const sample = [
    "===SYS===",
    "KERNEL=6.1.75-android14",
    "ANDROID=15 (SDK 35)",
    "ABI=arm64-v8a",
    "SELINUX=Enforcing",
    "KNOX=0",
    "SAFEMODE=0",
    "METAMOD=/data/adb/modules/unimount",
    "KSUD=3.0.0",
    "ROOTENV=KernelSU (late-load)",
    "HASOVERLAY=1",
    "SECCOMP=Filter",
    "MODEL=SM-S928B",
    "DISK=12G/256G (5%)",
    "LEDGER_SOURCE=/dev/unimount_active_mounts",
    "BOOTFAIL=0",
    "GUARDBYPASSED=0",
    "SR_PREFLIGHT=READY: /system/bin/app_process64 executable | /system/bin non-nosuid | SELinux=Enforcing | watchdog=60s root-cgroup",
    "SR_LAST=2026-12-20 12:00:00 [SOFT_REBOOT_OK] Zygote recovered cleanly (elapsed=14s, ns_mounts=3)",
    "===CONFIG===",
    "MOUNT_BACKEND=auto",
    "MOUNT_MODE=auto",
    "SELINUX_MIRROR=1",
    "LOG_VERBOSE=1",
    "BOOTLOOP_GUARD=1",
    "PROTECT_CRITICAL_PATHS=1",
    "===ACTIVE_MOUNTS===",
    "testmod|/system/app/TestMod|overlay:/data/adb/modules/testmod/system/app/TestMod|OVERLAYFS",
    "===EXTERNAL_MOUNTS===",
    "extmod|/system/bin/ext|/data/adb/modules/extmod/ext",
    "===CONFLICTS===",
    "/system/etc/hosts|testmod|other_mod|OVERLAYFS",
    "===WHITELIST===",
    "testmod",
    "===MODULES===",
    "---MOD:/data/adb/modules:unimount---",
    "id=unimount",
    "name=UniMount",
    "version=v2.7.0",
    "metamodule=1",
    "---MOD:/data/adb/modules:testmod---",
    "id=testmod",
    "name=Test Mod",
    "version=1.0",
    "__OVERLAY=system",
    "===ADB_HINTS===",
    "MOUNTED_ADB|unimount",
    "PKG|com.dergoogler.mmrl",
    "===ADB_DIRS===",
    "DIR|unimount",
    "DIR|mmrl"
  ].join("\n");

  const parsed = app.parseScanOutputData(sample, knownDirs);
  assert.strictEqual(parsed.effectiveBackend, "overlayfs");
  assert.strictEqual(parsed.softReboot.ready, true);
  assert.strictEqual(parsed.softReboot.watchdog, "60s root-cgroup");
  assert.strictEqual(parsed.activeMounts.length, 1);
  assert.strictEqual(parsed.activeMounts[0].dst, "/system/app/TestMod");
  assert.deepStrictEqual(parsed.activeMounts[0].mods, ["testmod"]);
  assert.strictEqual(parsed.externalMounts.length, 1);
  assert.strictEqual(parsed.conflicts.length, 1);
  const testMod = parsed.modules.find((m) => m.id === "testmod");
  assert.ok(testMod, "testmod should be parsed");
  assert.strictEqual(testMod.mounted, true);
  assert.strictEqual(testMod.whitelisted, true);
  assert.strictEqual(testMod.conflictsWon.length, 1);
  assert.ok(parsed.adbInstalledPackages.has("com.dergoogler.mmrl"));
});

console.log(`PASS: ${passed} UniMount WebUI unit tests passed.`);
