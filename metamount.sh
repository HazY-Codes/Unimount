#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/system/bin:/vendor/bin:$PATH"

# Enforce execution inside PID 1 (init) global mount namespace for ephemeral/late-load and terminal invocations
if [ "${_UNIMOUNT_NSENTERED:-0}" != "1" ] && [ -r /proc/1/ns/mnt ] && [ -r /proc/self/ns/mnt ]; then
  _self_ns=$(readlink /proc/self/ns/mnt 2>/dev/null || echo "")
  _init_ns=$(readlink /proc/1/ns/mnt 2>/dev/null || echo "")
  if [ -n "$_self_ns" ] && [ -n "$_init_ns" ] && [ "$_self_ns" != "$_init_ns" ] && command -v nsenter >/dev/null 2>&1; then
    _UNIMOUNT_NSENTERED=1 exec nsenter -t 1 -m -- /system/bin/sh "$0" "$@"
  fi
fi

VERSION="v2.6.0"
MODDIR=${0%/*}
CONF_DIR="/data/adb/unimount"
LOG_FILE="$CONF_DIR/mount.log"
MIRROR_ROOT="$CONF_DIR/mirror"
MODULES_DIR="/data/adb/modules"
ACTIVE_MOUNTS="$CONF_DIR/active_mounts.list"
DEV_LEDGER="/dev/unimount_active_mounts"
CONFLICTS_FILE="$CONF_DIR/conflicts.list"
DEV_CONFLICTS="/dev/unimount_conflicts"
LOCK_DIR="$CONF_DIR/.lock"
ACTION_MODE="${1:-mount}"
LARGE_FILE_BYTES=262144

ELIGIBLE_TREES="$CONF_DIR/.mirror_trees.tmp"
ORDERED_MODS="$CONF_DIR/.mirror_ordered_mods.tmp"
CAND_ANCS="$CONF_DIR/.mirror_cand_ancs.tmp"
FINAL_ANCS="$CONF_DIR/.mirror_final_ancs.tmp"
TOUCHED_DIRS="$CONF_DIR/.mirror_touched_dirs.tmp"
OPAQUE_DIRS="$CONF_DIR/.mirror_opaque_dirs.tmp"
WHITEOUT_PATHS="$CONF_DIR/.mirror_whiteouts.tmp"
CLAIMED_PATHS="$CONF_DIR/.mirror_claimed.tmp"
INNER_BINDS="$CONF_DIR/.mirror_inner_binds.tmp"
MIRRORED_ANCS="$CONF_DIR/.mirrored_ancs.tmp"

# Fallback to KSU/APatch/Magisk busybox awk when /system/bin lacks standalone awk
if ! command -v awk >/dev/null 2>&1; then
  for _cand_bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
    if [ -x "$_cand_bb" ]; then
      _UNIMOUNT_BB="$_cand_bb"
      awk() { "$_UNIMOUNT_BB" awk "$@"; }
      break
    fi
  done
fi

another_metamodule_active() {
  [ -L /data/adb/metamodule ] || [ -e /data/adb/metamodule ] || return 1
  _meta_target=$(readlink -f /data/adb/metamodule 2>/dev/null || readlink /data/adb/metamodule 2>/dev/null)
  _meta_id=$(basename "${_meta_target:-unimount}")
  if [ -n "$_meta_id" ] && [ "$_meta_id" != "unimount" ] && [ "$_meta_id" != "metamodule" ]; then
    if { [ -d "/data/adb/modules/$_meta_id" ] && [ ! -f "/data/adb/modules/$_meta_id/remove" ]; } || \
       { [ -d "$_meta_target" ] && [ ! -f "$_meta_target/remove" ]; }; then
      ACTIVE_FOREIGN_METAMOD="$_meta_id"
      return 0
    fi
  fi
  return 1
}

# Normal mount runs stand down before touching /data/adb/unimount if disabled or superseded
case "$ACTION_MODE" in
  --unmount-all|unmount|unmount-all|--soft-reboot|soft-reboot) ;;
  *)
    if [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; then
      exit 0
    fi
    if another_metamodule_active; then
      mkdir -p "$CONF_DIR" 2>/dev/null
      printf '%s\n' "[ABORT] /data/adb/metamodule belongs to '$ACTIVE_FOREIGN_METAMOD'; UniMount standing down." >> "$LOG_FILE"
      exit 0
    fi
    ;;
esac

mkdir -p "$CONF_DIR" "$MIRROR_ROOT"

log_msg() {
  printf '%s\n' "$1" >> "$LOG_FILE"
}

log_verbose() {
  [ "$LOG_VERBOSE" = "1" ] && printf '%s\n' "$1" >> "$LOG_FILE"
}

# Atomic PID lock directory with race-free stale-lock reclamation
acquire_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    echo "$$" > "$LOCK_DIR/pid"
    return 0
  fi

  _old_pid=$(cat "$LOCK_DIR/pid" 2>/dev/null)
  case "$_old_pid" in
    ''|0|*[!0-9]*)
      # Distinguish freshly created lock (pid file not written yet) from stale dir
      if [ ! -f "$LOCK_DIR/pid" ]; then
        sleep 1
        _old_pid=$(cat "$LOCK_DIR/pid" 2>/dev/null)
      fi
      ;;
  esac

  case "$_old_pid" in
    ''|0|*[!0-9]*) ;;
    *)
      if kill -0 "$_old_pid" 2>/dev/null; then
        _lock_cmd=$(tr '\0' ' ' < "/proc/$_old_pid/cmdline" 2>/dev/null || echo "")
        case "$_lock_cmd" in
          *metamount.sh*|*unimount*) return 1 ;;
          *) ;;
        esac
      fi
      ;;
  esac

  # Atomically rename stale lock dir so only one contender can reclaim it
  _stale_dir="$CONF_DIR/.lock.stale.$$"
  if mv "$LOCK_DIR" "$_stale_dir" 2>/dev/null; then
    rm -rf "$_stale_dir" 2>/dev/null
    if mkdir "$LOCK_DIR" 2>/dev/null; then
      echo "$$" > "$LOCK_DIR/pid"
      return 0
    fi
  fi
  return 1
}

if ! acquire_lock; then
  log_msg "[SKIP] Concurrent metamount.sh execution already in progress."
  exit 0
fi

cleanup_runtime() {
  if [ "$(cat "$LOCK_DIR/pid" 2>/dev/null)" = "$$" ]; then
    rm -rf "$LOCK_DIR" 2>/dev/null
  fi
  rm -f "$CONF_DIR"/.mirror_*.tmp "$CONF_DIR"/.mirrored_ancs.tmp \
    "$CONF_DIR"/.active_mounts.tmp "$CONF_DIR"/.unmount_*.tmp \
    "$CONF_DIR"/.ov_*.tmp 2>/dev/null
}

trap 'cleanup_runtime' EXIT
trap 'cleanup_runtime; exit 130' INT
trap 'cleanup_runtime; exit 143' TERM

sync_ledgers() {
  [ -f "$ACTIVE_MOUNTS" ] || : > "$ACTIVE_MOUNTS"
  [ -f "$CONFLICTS_FILE" ] || : > "$CONFLICTS_FILE"
  if [ -w /dev ] || [ -w "$DEV_LEDGER" ]; then
    cp -f "$ACTIVE_MOUNTS" "$DEV_LEDGER" 2>/dev/null && chmod 0600 "$DEV_LEDGER" 2>/dev/null || true
  fi
  if [ -w /dev ] || [ -w "$DEV_CONFLICTS" ]; then
    cp -f "$CONFLICTS_FILE" "$DEV_CONFLICTS" 2>/dev/null && chmod 0600 "$DEV_CONFLICTS" 2>/dev/null || true
  fi
}

reset_bootloop_guard() {
  echo "0" > "$CONF_DIR/.boot_fail_count"
  echo "$BOOT_ID" > "$CONF_DIR/.last_good_boot_id"
  rm -f "$CONF_DIR/.bypass_boot_id" "$CONF_DIR/.lateload_guard_pending"
}

# Safe KEY=VALUE config parser (handles missing trailing newline; never executes shell code)
load_config() {
  MOUNT_BACKEND="auto"
  MOUNT_MODE="auto"
  SELINUX_MIRROR="1"
  DIR_MIRROR_INJECT="1"
  SKIP_ZYGISK_ONLY="1"
  LOG_VERBOSE="1"
  BOOTLOOP_GUARD="1"
  PROTECT_CRITICAL_PATHS="1"

  [ -r "$CONF_DIR/config.conf" ] || return 0
  while IFS='=' read -r _k _v || [ -n "$_k" ]; do
    _k=$(printf '%s' "$_k" | tr -d ' \t\r')
    _v=$(printf '%s' "$_v" | tr -d ' \t\r"')
    case "$_k" in
      MOUNT_BACKEND)
        case "$_v" in
          auto|mirror_bind|tmpfs_bind|overlayfs|file_bind_only) MOUNT_BACKEND="$_v" ;;
          *) MOUNT_BACKEND="auto" ;;
        esac
        ;;
      MOUNT_MODE)
        [ "$_v" = "manual" ] && MOUNT_MODE="manual" || MOUNT_MODE="auto" ;;
      SELINUX_MIRROR)
        [ "$_v" = "0" ] && SELINUX_MIRROR="0" || SELINUX_MIRROR="1" ;;
      DIR_MIRROR_INJECT)
        [ "$_v" = "0" ] && DIR_MIRROR_INJECT="0" || DIR_MIRROR_INJECT="1" ;;
      SKIP_ZYGISK_ONLY)
        [ "$_v" = "0" ] && SKIP_ZYGISK_ONLY="0" || SKIP_ZYGISK_ONLY="1" ;;
      LOG_VERBOSE)
        [ "$_v" = "0" ] && LOG_VERBOSE="0" || LOG_VERBOSE="1" ;;
      BOOTLOOP_GUARD)
        [ "$_v" = "0" ] && BOOTLOOP_GUARD="0" || BOOTLOOP_GUARD="1" ;;
      PROTECT_CRITICAL_PATHS)
        [ "$_v" = "0" ] && PROTECT_CRITICAL_PATHS="0" || PROTECT_CRITICAL_PATHS="1" ;;
    esac
  done < "$CONF_DIR/config.conf"
}

detect_root_env() {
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

  if [ "$BOOT_COMPLETED" = "1" ]; then
    ROOT_ENV="$_prov (late-load)"
  else
    ROOT_ENV="$_prov (early-boot)"
  fi
}

resolve_effective_backend() {
  if [ "$DIR_MIRROR_INJECT" != "1" ] || [ "$MOUNT_BACKEND" = "file_bind_only" ]; then
    EFFECTIVE_BACKEND="file_bind_only"
  elif [ "$MOUNT_BACKEND" = "auto" ]; then
    # Ephemeral-First default: mirror_bind works across UniRoot, DFRoot, GhostLock, KSU, APatch, and Knox 0x0 stock kernels
    EFFECTIVE_BACKEND="mirror_bind"
  else
    EFFECTIVE_BACKEND="$MOUNT_BACKEND"
  fi
}

# Unified /proc/self/mountinfo (preferred) and /proc/mounts reader
# Emits "<source_or_root>\t<mountpoint>" with kernel octal escapes decoded
read_mount_table() {
  if [ -r /proc/self/mountinfo ]; then
    awk '
      {
        src = $4; mp = $5
        gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\134/, "\\", mp)
        print src "\t" mp
      }
    ' /proc/self/mountinfo 2>/dev/null
  else
    awk '
      {
        src = $1; mp = $2
        gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\134/, "\\", mp)
        print src "\t" mp
      }
    ' /proc/mounts 2>/dev/null
  fi
}

is_target_mounted() {
  _tgt="$1"
  read_mount_table | awk -F'\t' -v tgt="$_tgt" '$2 == tgt { found=1; exit } END { exit !found }'
}

is_target_mounted_in_pid() {
  _chk_pid="$1"
  _chk_tgt="$2"
  [ -r "/proc/$_chk_pid/mountinfo" ] || return 1
  awk -v tgt="$_chk_tgt" '
    {
      mp = $5
      gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\134/, "\\", mp)
      if (mp == tgt) { found=1; exit }
    }
    END { exit !found }
  ' "/proc/$_chk_pid/mountinfo" 2>/dev/null
}

list_mounts_under_prefix_in_pid() {
  _l_pid="$1"
  _l_pfx="${2%/}"
  [ -r "/proc/$_l_pid/mountinfo" ] || return 0
  awk -v pfx="$_l_pfx" '
    {
      mp = $5
      gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\134/, "\\", mp)
      if (mp == pfx || substr(mp, 1, length(pfx) + 1) == pfx "/") {
        print length(mp) "\t" mp
      }
    }
  ' "/proc/$_l_pid/mountinfo" 2>/dev/null | sort -rn | cut -f2-
}

detach_target_from_live_namespaces() {
  _dt_tgt="$1"
  [ -n "$_dt_tgt" ] || return 0
  command -v nsenter >/dev/null 2>&1 || return 0
  _init_ns=$(readlink /proc/1/ns/mnt 2>/dev/null || echo "")
  _seen_ns="|${_init_ns}|"

  for _pname in zygote64 zygote system_server; do
    for _pid in $(pidof "$_pname" 2>/dev/null); do
      [ -r "/proc/$_pid/ns/mnt" ] || continue
      _p_ns=$(readlink "/proc/$_pid/ns/mnt" 2>/dev/null || echo "")
      [ -n "$_p_ns" ] || continue
      case "$_seen_ns" in *"|$_p_ns|"*) continue ;; esac
      _seen_ns="${_seen_ns}${_p_ns}|"

      list_mounts_under_prefix_in_pid "$_pid" "$_dt_tgt" | while IFS= read -r _sub_mp; do
        [ -n "$_sub_mp" ] || continue
        nsenter -t "$_pid" -m -- umount "$_sub_mp" 2>/dev/null || nsenter -t "$_pid" -m -- umount -l "$_sub_mp" 2>/dev/null || true
      done
    done
  done
}

list_mounts_under_prefix() {
  _pfx="${1%/}"
  read_mount_table | awk -F'\t' -v pfx="$_pfx" '
    $2 == pfx || substr($2, 1, length(pfx) + 1) == pfx "/" {
      print length($2) "\t" $2
    }
  ' | sort -rn | cut -f2-
}

list_active_mirror_targets() {
  _m_pfx="${MIRROR_ROOT%/}"
  read_mount_table | awk -F'\t' -v mpfx="$_m_pfx" '
    $1 ~ /\/unimount\/mirror\/merged/ {
      if ($2 != mpfx && substr($2, 1, length(mpfx) + 1) != mpfx "/") {
        print length($2) "\t" $2
      }
    }
  ' | sort -rn | cut -f2-
}

umount_one() {
  umount "$1" 2>/dev/null || umount -l "$1" 2>>"$LOG_FILE"
}

umount_under_prefix() {
  list_mounts_under_prefix "$1" | while IFS= read -r _mp; do
    [ -n "$_mp" ] || continue
    umount_one "$_mp"
  done
}

count_ledger_type() {
  _type="$1"
  [ -s "$ACTIVE_MOUNTS" ] || { echo 0; return; }
  awk -F'|' -v t="$_type" '$4 == t { c++ } END { print c + 0 }' "$ACTIVE_MOUNTS" 2>/dev/null
}

is_mirror_mount_type() {
  case "$1" in
    DIR_MIRROR|TMPFS_MIRROR|OVERLAYFS) return 0 ;;
    *) return 1 ;;
  esac
}

unmount_all_mounts() {
  _combined="$CONF_DIR/.unmount_all.tmp"
  _ordered="$CONF_DIR/.unmount_rev.tmp"
  : > "$_combined"

  [ -s "$DEV_LEDGER" ] && cat "$DEV_LEDGER" >> "$_combined" 2>/dev/null
  [ -s "$ACTIVE_MOUNTS" ] && cat "$ACTIVE_MOUNTS" >> "$_combined" 2>/dev/null

  if command -v awk >/dev/null 2>&1; then
    awk -F'|' 'NF >= 2 && !seen[$2]++ { lines[++n] = $0 } END { for (i = n; i >= 1; i--) print lines[i] }' "$_combined" > "$_ordered" 2>/dev/null
  else
    cp -f "$_combined" "$_ordered" 2>/dev/null
  fi

  _detached_binds=0
  _detached_mirrors=0
  _failed=0

  if [ -s "$_ordered" ]; then
    while IFS='|' read -r _u_mod _u_dst _u_src _u_type; do
      [ -n "$_u_dst" ] || continue
      if [ -z "$_u_type" ]; then
        case "$_u_src" in
          "$MIRROR_ROOT"/*) _u_type="DIR_MIRROR" ;;
          overlay:*) _u_type="OVERLAYFS" ;;
          *) _u_type="FILE_BIND" ;;
        esac
      fi

      if is_mirror_mount_type "$_u_type"; then
        _was_mounted=0
        is_target_mounted "$_u_dst" && _was_mounted=1
        umount_under_prefix "$_u_dst"
        if is_target_mounted "$_u_dst"; then
          if umount_one "$_u_dst"; then
            _detached_mirrors=$((_detached_mirrors + 1))
            log_msg "[EMERGENCY_UNMOUNT] ${_u_mod:-unknown} -> $_u_dst ($_u_type)"
          else
            _failed=$((_failed + 1))
            log_msg "[WARN_UNMOUNT] Failed to detach mirror $_u_dst"
          fi
        elif [ "$_was_mounted" = "1" ]; then
          _detached_mirrors=$((_detached_mirrors + 1))
          log_msg "[EMERGENCY_UNMOUNT] ${_u_mod:-unknown} -> $_u_dst ($_u_type)"
        fi
        detach_target_from_live_namespaces "$_u_dst"
      elif is_target_mounted "$_u_dst"; then
        if umount_one "$_u_dst"; then
          _detached_binds=$((_detached_binds + 1))
          log_msg "[EMERGENCY_UNMOUNT] ${_u_mod:-unknown} -> $_u_dst (FILE_BIND)"
        else
          _failed=$((_failed + 1))
          log_msg "[WARN_UNMOUNT] Failed to detach bind $_u_dst"
        fi
        detach_target_from_live_namespaces "$_u_dst"
      else
        detach_target_from_live_namespaces "$_u_dst"
      fi
    done < "$_ordered"
  fi

  list_active_mirror_targets | while IFS= read -r _m_tgt; do
    [ -n "$_m_tgt" ] || continue
    umount_under_prefix "$_m_tgt"
    umount_one "$_m_tgt"
    detach_target_from_live_namespaces "$_m_tgt"
  done

  umount_under_prefix "$MIRROR_ROOT"

  if [ -z "$(list_mounts_under_prefix "$MIRROR_ROOT")" ]; then
    rm -rf "$MIRROR_ROOT/merged" 2>/dev/null
    mkdir -p "$MIRROR_ROOT/merged"
  else
    log_msg "[WARN_MIRROR] Active mounts remain under $MIRROR_ROOT after unmount; skipped rm -rf."
  fi

  : > "$ACTIVE_MOUNTS"
  : > "$CONFLICTS_FILE"
  rm -f "$CONF_DIR/.soft_reboot_needed" 2>/dev/null
  sync_ledgers

  log_msg "[EMERGENCY_UNMOUNT] $(date '+%Y-%m-%d %H:%M:%S') Detached $_detached_binds FILE_BIND and $_detached_mirrors DIR_MIRROR mount(s) (failed: $_failed)"
  echo "UniMount $VERSION: Detached $_detached_binds file bind(s) and $_detached_mirrors directory mirror(s) (failed: $_failed)."
  exit 0
}

soft_reboot_userspace() {
  load_config
  BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo "unknown")
  _pre_ss_pid=$(pidof system_server 2>/dev/null || echo "")
  echo "0" > "$CONF_DIR/.soft_reboot_needed"
  log_msg "[SOFT_REBOOT] $(date '+%Y-%m-%d %H:%M:%S') Restarting Android userspace (zygote) with 45s auto-recovery watchdog (prev system_server: ${_pre_ss_pid:-none})..."

  # Release runtime lock before spawning watchdog so emergency auto-unmount is never blocked
  cleanup_runtime
  (
    trap - EXIT INT TERM
    _elapsed=0
    _new_ss_pid=""
    _stable_ticks=0
    _crash_count=0
    _last_seen_pid=""

    while [ "$_elapsed" -lt 45 ]; do
      sleep 3
      _elapsed=$((_elapsed + 3))
      _cur_pid=$(pidof system_server 2>/dev/null || echo "")
      if [ -n "$_cur_pid" ] && [ "$_cur_pid" != "$_pre_ss_pid" ]; then
        if [ "$_cur_pid" = "$_last_seen_pid" ]; then
          _stable_ticks=$((_stable_ticks + 1))
          if [ "$_stable_ticks" -ge 5 ]; then
            _new_ss_pid="$_cur_pid"
            break
          fi
        else
          [ -n "$_last_seen_pid" ] && _crash_count=$((_crash_count + 1))
          _last_seen_pid="$_cur_pid"
          _stable_ticks=1
        fi
      else
        [ -n "$_last_seen_pid" ] && _crash_count=$((_crash_count + 1))
        _stable_ticks=0
      fi
    done

    if [ -n "$_new_ss_pid" ] && [ "$_crash_count" -lt 2 ]; then
      reset_bootloop_guard
      log_msg "[SOFT_REBOOT_OK] $(date '+%Y-%m-%d %H:%M:%S') Userspace soft reboot stabilized (system_server pid: $_new_ss_pid)"
    elif [ "$BOOTLOOP_GUARD" = "1" ]; then
      log_msg "[SOFT_REBOOT_RECOVERY] $(date '+%Y-%m-%d %H:%M:%S') Userspace failed to stabilize after soft reboot (crashes: $_crash_count); auto-detaching all UniMount mounts and restarting zygote!"
      echo "$BOOT_ID" > "$CONF_DIR/.bypass_boot_id"
      echo "2" > "$CONF_DIR/.boot_fail_count"
      rm -f "$CONF_DIR/.lateload_guard_pending" 2>/dev/null
      sh "$MODDIR/metamount.sh" --unmount-all >/dev/null 2>&1
      setprop ctl.restart zygote 2>/dev/null || killall zygote zygote64 2>/dev/null || true
    fi
  ) </dev/null >/dev/null 2>&1 &

  setprop ctl.restart zygote 2>/dev/null || killall zygote zygote64 2>/dev/null || true
  echo "UniMount $VERSION: Soft reboot triggered with 45s auto-recovery watchdog."
  exit 0
}

case "$ACTION_MODE" in
  --unmount-all|unmount|unmount-all)
    unmount_all_mounts
    ;;
  --soft-reboot|soft-reboot)
    soft_reboot_userspace
    ;;
esac

load_config

BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo "unknown")
PREV_MOUNT_BOOT_ID=$(cat "$CONF_DIR/.last_mount_boot_id" 2>/dev/null || echo "")
BOOT_COMPLETED=$(getprop sys.boot_completed 2>/dev/null || echo "0")
SELINUX_STATE=$(getenforce 2>/dev/null || echo "Enforcing")

detect_root_env
resolve_effective_backend

printf '=== UniMount %s Run: %s ===\n' "$VERSION" "$(date '+%Y-%m-%d %H:%M:%S')" > "$LOG_FILE"
log_msg "[INFO] Backend: $MOUNT_BACKEND->$EFFECTIVE_BACKEND | Env: $ROOT_ENV | Mode: $MOUNT_MODE | SELinux: $SELINUX_STATE (Mirror: $SELINUX_MIRROR) | DirMirror: $DIR_MIRROR_INJECT | Guard: $BOOTLOOP_GUARD | CriticalProtect: $PROTECT_CRITICAL_PATHS"

# Safe Mode bypass (Android Safe Mode or KernelSU safe-mode marker)
SAFE_PERSIST=$(getprop persist.sys.safemode 2>/dev/null || echo "0")
SAFE_RO=$(getprop ro.sys.safemode 2>/dev/null || echo "0")
if [ "$SAFE_PERSIST" = "1" ] || [ "$SAFE_RO" = "1" ] || [ -f /data/adb/ksu/.safemode ]; then
  echo "$BOOT_ID" > "$CONF_DIR/.last_mount_boot_id"
  log_msg "[SAFE_MODE] Safe Mode detected; skipping all overlays."
  exit 0
fi

# Clear ledgers only on a fresh cold boot (retained across soft reboots)
if [ "$BOOT_ID" != "$PREV_MOUNT_BOOT_ID" ]; then
  : > "$ACTIVE_MOUNTS"
  : > "$CONFLICTS_FILE"
  sync_ledgers
else
  if [ ! -s "$ACTIVE_MOUNTS" ] && [ -s "$DEV_LEDGER" ]; then
    cp -f "$DEV_LEDGER" "$ACTIVE_MOUNTS" 2>/dev/null || true
  fi
  [ -f "$ACTIVE_MOUNTS" ] || : > "$ACTIVE_MOUNTS"
  : > "$CONFLICTS_FILE"
  sync_ledgers
fi

# Bootloop circuit breaker (supports early-boot KSU and late-load ephemeral root)
if [ "$BOOTLOOP_GUARD" = "1" ]; then
  BYPASS_BOOT=$(cat "$CONF_DIR/.bypass_boot_id" 2>/dev/null || echo "")
  if [ "$BYPASS_BOOT" = "$BOOT_ID" ]; then
    echo "$BOOT_ID" > "$CONF_DIR/.last_mount_boot_id"
    log_msg "[SAFE_BYPASS] Bootloop guard active for this boot; skipping all overlays."
    exit 0
  fi

  FAIL_COUNT=$(cat "$CONF_DIR/.boot_fail_count" 2>/dev/null || echo "0")
  case "$FAIL_COUNT" in
    ''|*[!0-9]*) FAIL_COUNT=0 ;;
  esac
  LAST_ATTEMPT_BOOT=$(cat "$CONF_DIR/.last_attempt_boot_id" 2>/dev/null || echo "")

  if [ "$BOOT_ID" != "$LAST_ATTEMPT_BOOT" ]; then
    if [ "$FAIL_COUNT" -ge 2 ]; then
      echo "$BOOT_ID" > "$CONF_DIR/.bypass_boot_id"
      echo "$BOOT_ID" > "$CONF_DIR/.last_mount_boot_id"
      log_msg "[SAFE_BYPASS] Bootloop guard triggered ($FAIL_COUNT consecutive incomplete boots); skipping all mounts. Reset via WebUI or normal boot completion."
      exit 0
    fi
    FAIL_COUNT=$((FAIL_COUNT + 1))
    echo "$FAIL_COUNT" > "$CONF_DIR/.boot_fail_count"
    echo "$BOOT_ID" > "$CONF_DIR/.last_attempt_boot_id"
  fi
elif [ "$BOOT_COMPLETED" = "1" ]; then
  reset_bootloop_guard
fi

is_critical_path() {
  case "$1" in
    /system/bin/init|/system/bin/linker|/system/bin/linker64|/system/bin/linker_asan|/system/bin/linker_asan64|/system/bin/vold|/system/bin/servicemanager|/system/bin/hwservicemanager|/system/bin/vndservicemanager|/system/etc/selinux|/system/etc/selinux/*|/vendor/etc/selinux|/vendor/etc/selinux/*|/system/vendor/etc/selinux|/system/vendor/etc/selinux/*|/system_ext/etc/selinux|/system_ext/etc/selinux/*|/product/etc/selinux|/product/etc/selinux/*|/odm/etc/selinux|/odm/etc/selinux/*)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

is_protected_container() {
  case "$1" in
    ""|/|/system|/vendor|/product|/system_ext|/odm|/prism|/optics|/apex|/apex/*|/system/apex|/system/apex/*|/system/vendor|/system/product|/system/system_ext|/system/odm|/system/bin/abb)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

is_routed_sar_subpath() {
  [ "$1" = "/system" ] || return 1
  case "$2" in
    vendor|vendor/*)
      [ -L "/system/vendor" ] && [ -d "/vendor" ] && return 0 ;;
    product|product/*)
      [ -L "/system/product" ] && [ -d "/product" ] && return 0 ;;
    system_ext|system_ext/*)
      [ -L "/system/system_ext" ] && [ -d "/system_ext" ] && return 0 ;;
    odm|odm/*)
      [ -L "/system/odm" ] && [ -d "/odm" ] && return 0 ;;
  esac
  return 1
}

is_unimount_active_target() {
  _chk_tgt="$1"
  [ -s "$ACTIVE_MOUNTS" ] || return 1
  awk -F'|' -v tgt="$_chk_tgt" '$2 == tgt { found=1; exit } END { exit !found }' "$ACTIVE_MOUNTS" 2>/dev/null
}

has_child_submounts() {
  _anc_dir="${1%/}"
  _sub_mps=$(read_mount_table | awk -F'\t' -v pfx="$_anc_dir" '
    substr($2, 1, length(pfx) + 1) == pfx "/" {
      if ($1 !~ /\/adb\/modules\// && $1 !~ /\/unimount\/mirror\//) {
        print $2
      }
    }
  ')
  [ -z "$_sub_mps" ] && return 1

  _found_non_uni=0
  while IFS= read -r _smp; do
    [ -n "$_smp" ] || continue
    if ! is_unimount_active_target "$_smp"; then
      _found_non_uni=1
      break
    fi
  done <<EOF
$_sub_mps
EOF
  [ "$_found_non_uni" = "1" ]
}

find_deepest_ancestor() {
  _cur=$(dirname "$1")
  while [ -n "$_cur" ] && [ "$_cur" != "/" ] && [ "$_cur" != "." ]; do
    if [ -d "$_cur" ] && [ ! -L "$_cur" ]; then
      echo "$_cur"
      return 0
    fi
    _cur=$(dirname "$_cur")
  done
  echo "/"
}

# Pure POSIX SELinux context extraction (does not depend on awk)
get_selinux_ctx() {
  _ls_line=$(ls -Zd "$1" 2>/dev/null)
  [ -n "$_ls_line" ] || return 0
  IFS=' ' read -r _ctx _rest <<EOF
$_ls_line
EOF
  printf '%s\n' "$_ctx"
}

clone_posix_attrs() {
  _src_p="$1"
  _dst_p="$2"
  [ -L "$_dst_p" ] && return 0
  _stat_info=$(stat -c '%a %u %g' "$_src_p" 2>/dev/null)
  [ -n "$_stat_info" ] || return 0
  IFS=' ' read -r _mode _uid _gid <<EOF
$_stat_info
EOF
  [ -n "$_mode" ] && chmod "$_mode" "$_dst_p" 2>/dev/null
  [ -n "$_uid" ] && [ -n "$_gid" ] && chown "$_uid:$_gid" "$_dst_p" 2>/dev/null
}

apply_selinux_ctx() {
  _target="$1"
  _want_ctx="$2"
  [ "$SELINUX_MIRROR" = "1" ] || return 0

  case "$_want_ctx" in
    u:object_r:*)
      _chcon_ok=0
      if [ -L "$_target" ]; then
        if chcon -h "$_want_ctx" "$_target" 2>/dev/null && [ "$(get_selinux_ctx "$_target")" = "$_want_ctx" ]; then
          _chcon_ok=1
        fi
      elif chcon "$_want_ctx" "$_target" 2>/dev/null && [ "$(get_selinux_ctx "$_target")" = "$_want_ctx" ]; then
        _chcon_ok=1
      fi
      if [ "$_chcon_ok" != "1" ]; then
        if [ "$SELINUX_STATE" = "Enforcing" ]; then
          log_msg "[SKIP_SELINUX] $_target (chcon failed under Enforcing: want $_want_ctx)"
          return 1
        fi
        log_msg "[WARN_SELINUX] $_target (chcon failed under $SELINUX_STATE: want $_want_ctx)"
      fi
      return 0
      ;;
    *)
      if [ "$SELINUX_STATE" = "Enforcing" ]; then
        log_msg "[SKIP_SELINUX] $_target (unreadable SELinux context '$_want_ctx' under Enforcing)"
        return 1
      fi
      return 0
      ;;
  esac
}

resolve_target_selinux_ctx() {
  _dst_item="$1"
  _src_item="$2"
  _fallback_ctx="$3"

  if [ -e "$_dst_item" ] || [ -L "$_dst_item" ]; then
    _ctx=$(get_selinux_ctx "$_dst_item")
    case "$_ctx" in
      u:object_r:*) echo "$_ctx"; return 0 ;;
    esac
  fi

  if [ -n "$_src_item" ] && { [ -e "$_src_item" ] || [ -L "$_src_item" ]; }; then
    _sctx=$(get_selinux_ctx "$_src_item")
    case "$_sctx" in
      u:object_r:*adb_data_file*|u:object_r:*system_data_file*|u:object_r:*magisk_file*|u:object_r:*ksu_file*|u:object_r:*unlabeled*) ;;
      u:object_r:*) echo "$_sctx"; return 0 ;;
    esac
  fi

  _near_anc=$(find_deepest_ancestor "$_dst_item")
  if [ -n "$_near_anc" ] && [ -d "$_near_anc" ]; then
    _actx=$(get_selinux_ctx "$_near_anc")
    case "$_actx" in
      u:object_r:*) echo "$_actx"; return 0 ;;
    esac
  fi

  echo "$_fallback_ctx"
}

get_file_size() {
  _sz=$(stat -c '%s' "$1" 2>/dev/null || wc -c < "$1" 2>/dev/null | tr -d ' \t\r')
  case "$_sz" in
    ''|*[!0-9]*) echo 0 ;;
    *) echo "$_sz" ;;
  esac
}

apply_module_file_posix_attrs() {
  _af_src="$1"
  _af_dst="$2"
  _af_target="$3"
  if [ -f "$_af_dst" ] && [ ! -L "$_af_dst" ]; then
    clone_posix_attrs "$_af_dst" "$_af_target"
  else
    case "$_af_dst" in
      */bin/*|*/xbin/*)
        chmod 0755 "$_af_target" 2>/dev/null
        chown 0:2000 "$_af_target" 2>/dev/null
        ;;
      *)
        if [ -x "$_af_src" ]; then
          chmod 0755 "$_af_target" 2>/dev/null
        else
          chmod 0644 "$_af_target" 2>/dev/null
        fi
        chown 0:0 "$_af_target" 2>/dev/null
        ;;
    esac
  fi
}

module_is_eligible() {
  _mid="$1"
  _mdir="$MODULES_DIR/$_mid"
  [ -d "$_mdir" ] || return 1
  [ "$_mid" = "unimount" ] && return 1
  if [ -f "$_mdir/disable" ] || [ -f "$_mdir/remove" ] || [ -f "$_mdir/skip_mount" ] || [ -f "$_mdir/skip_unimount" ]; then
    return 1
  fi
  if [ "$MOUNT_MODE" = "manual" ]; then
    grep -Fxq -- "$_mid" "$CONF_DIR/modules.txt" 2>/dev/null || return 1
  fi
  return 0
}

# Tear down previous mirrors, overlays, and binds before rebuilding in priority order
MIRROR_TEARDOWN_OK=1
teardown_and_reconcile_mounts() {
  _tmp_list="$CONF_DIR/.active_mounts.tmp"
  _rev_list="$CONF_DIR/.unmount_rev.tmp"
  : > "$_tmp_list"

  if [ -s "$ACTIVE_MOUNTS" ]; then
    if command -v awk >/dev/null 2>&1; then
      awk -F'|' 'NF >= 2 && !seen[$2]++ { lines[++n] = $0 } END { for (i = n; i >= 1; i--) print lines[i] }' "$ACTIVE_MOUNTS" > "$_rev_list" 2>/dev/null
    else
      cp -f "$ACTIVE_MOUNTS" "$_rev_list" 2>/dev/null
    fi

    while IFS='|' read -r _rec_mod _rec_dst _rec_src _rec_type; do
      [ -n "$_rec_mod" ] && [ -n "$_rec_dst" ] || continue
      if [ -z "$_rec_type" ]; then
        case "$_rec_src" in
          "$MIRROR_ROOT"/*) _rec_type="DIR_MIRROR" ;;
          overlay:*) _rec_type="OVERLAYFS" ;;
          *) _rec_type="FILE_BIND" ;;
        esac
      fi

      if is_mirror_mount_type "$_rec_type"; then
        umount_under_prefix "$_rec_dst"
        if is_target_mounted "$_rec_dst"; then
          if umount_one "$_rec_dst"; then
            log_verbose "[UNMOUNT_MIRROR] $_rec_mod -> $_rec_dst (tearing down previous $_rec_type)"
          else
            echo "$_rec_mod|$_rec_dst|$_rec_src|$_rec_type" >> "$_tmp_list"
            MIRROR_TEARDOWN_OK=0
            log_msg "[WARN_MIRROR] Failed to tear down $_rec_dst; preserving ledger entry"
          fi
        else
          log_verbose "[UNMOUNT_MIRROR] $_rec_mod -> $_rec_dst (tearing down previous $_rec_type)"
        fi
        detach_target_from_live_namespaces "$_rec_dst"
      else
        if is_target_mounted "$_rec_dst"; then
          umount_one "$_rec_dst"
          detach_target_from_live_namespaces "$_rec_dst"
          if is_target_mounted "$_rec_dst"; then
            echo "$_rec_mod|$_rec_dst|$_rec_src|FILE_BIND" >> "$_tmp_list"
          else
            log_verbose "[UNMOUNT] $_rec_mod -> $_rec_dst (reconciling FILE_BIND)"
          fi
        else
          detach_target_from_live_namespaces "$_rec_dst"
        fi
      fi
    done < "$_rev_list"
    rm -f "$_rev_list" 2>/dev/null
    if mv "$_tmp_list" "$ACTIVE_MOUNTS" 2>/dev/null; then
      sync_ledgers
    else
      MIRROR_TEARDOWN_OK=0
      log_msg "[WARN_MIRROR] Failed to persist reconciled mount ledger"
    fi
  fi

  list_active_mirror_targets | while IFS= read -r _m_tgt; do
    [ -n "$_m_tgt" ] || continue
    umount_under_prefix "$_m_tgt"
    umount_one "$_m_tgt"
    detach_target_from_live_namespaces "$_m_tgt"
  done

  umount_under_prefix "$MIRROR_ROOT"

  if [ -n "$(list_mounts_under_prefix "$MIRROR_ROOT")" ]; then
    log_msg "[WARN_MIRROR] Active mounts still remain under $MIRROR_ROOT; skipping rm -rf."
    MIRROR_TEARDOWN_OK=0
  else
    rm -rf "$MIRROR_ROOT/merged" 2>/dev/null
    mkdir -p "$MIRROR_ROOT/merged"
  fi
}

unmount_file_binds_under_anc() {
  _anc_pfx="${1%/}"
  [ -s "$ACTIVE_MOUNTS" ] || return 0
  _tmp_list="$CONF_DIR/.active_mounts.tmp"
  : > "$_tmp_list"

  while IFS='|' read -r _rec_mod _rec_dst _rec_src _rec_type; do
    [ -n "$_rec_mod" ] && [ -n "$_rec_dst" ] || continue
    case "$_rec_dst" in
      "$_anc_pfx"|"$_anc_pfx"/*)
        if is_target_mounted "$_rec_dst"; then
          umount_one "$_rec_dst"
          log_verbose "[UNMOUNT] $_rec_mod -> $_rec_dst (absorbed into $_anc_pfx mirror)"
        fi
        ;;
      *)
        echo "$_rec_mod|$_rec_dst|$_rec_src|${_rec_type:-FILE_BIND}" >> "$_tmp_list"
        ;;
    esac
  done < "$ACTIVE_MOUNTS"

  mv "$_tmp_list" "$ACTIVE_MOUNTS"
  sync_ledgers
}

rollback_mirror_anc() {
  _rb_mirror="$MIRROR_ROOT/merged$1"
  umount_under_prefix "$_rb_mirror"
  if [ -z "$(list_mounts_under_prefix "$_rb_mirror")" ]; then
    rm -rf "$_rb_mirror" 2>/dev/null
  fi
}

module_replaces_dir_with_nondir() {
  _chk_dir="$1"
  [ -s "$ELIGIBLE_TREES" ] || return 1
  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -n "$_t_src" ] && [ -n "$_t_dst" ] || continue
    case "$_chk_dir" in
      "$_t_dst"/*)
        _m_p="$_t_src/${_chk_dir#$_t_dst/}"
        if [ -L "$_m_p" ] || [ -f "$_m_p" ] || [ -c "$_m_p" ]; then
          return 0
        fi
        ;;
    esac
  done < "$ELIGIBLE_TREES"
  return 1
}

is_opaque_dir() {
  _chk_op="$1"
  [ -s "$OPAQUE_DIRS" ] || return 1
  while IFS= read -r _op_d; do
    [ -n "$_op_d" ] || continue
    case "$_chk_op" in
      "$_op_d"|"$_op_d"/*) return 0 ;;
    esac
  done < "$OPAQUE_DIRS"
  return 1
}

is_strictly_under_opaque_dir() {
  _chk_op="$1"
  [ -s "$OPAQUE_DIRS" ] || return 1
  while IFS= read -r _op_d; do
    [ -n "$_op_d" ] || continue
    case "$_chk_op" in
      "$_op_d"/*) return 0 ;;
    esac
  done < "$OPAQUE_DIRS"
  return 1
}

get_claimed_owner() {
  [ -s "$CLAIMED_PATHS" ] || return 1
  awk -F'|' -v p="$1" '$1 == p { print $2; exit }' "$CLAIMED_PATHS" 2>/dev/null
}

is_under_mirrored_dir() {
  _chk_path="$1"
  [ -s "$MIRRORED_ANCS" ] || return 1
  while IFS= read -r _m_anc; do
    [ -n "$_m_anc" ] || continue
    case "$_chk_path" in
      "$_m_anc"|"$_m_anc"/*) return 0 ;;
    esac
  done < "$MIRRORED_ANCS"
  return 1
}

teardown_and_reconcile_mounts

: > "$ELIGIBLE_TREES"
: > "$ORDERED_MODS"
: > "$CAND_ANCS"
: > "$FINAL_ANCS"
: > "$MIRRORED_ANCS"
: > "$CONFLICTS_FILE"

# Build deterministic module evaluation order (manual: modules.txt priority first; auto: sorted IDs)
if [ "$MOUNT_MODE" = "manual" ] && [ -r "$CONF_DIR/modules.txt" ]; then
  while IFS= read -r _w_id || [ -n "$_w_id" ]; do
    _w_id=$(printf '%s' "$_w_id" | tr -d ' \t\r')
    case "$_w_id" in ''|\#*) continue ;; esac
    if [ -d "$MODULES_DIR/$_w_id" ] && ! grep -Fxq -- "$_w_id" "$ORDERED_MODS" 2>/dev/null; then
      printf '%s\n' "$_w_id" >> "$ORDERED_MODS"
    fi
  done < "$CONF_DIR/modules.txt"
fi

for _m_dir in "$MODULES_DIR"/*; do
  [ -d "$_m_dir" ] || continue
  _m_id=$(basename "$_m_dir")
  if ! grep -Fxq -- "$_m_id" "$ORDERED_MODS" 2>/dev/null; then
    printf '%s\n' "$_m_id" >> "$ORDERED_MODS"
  fi
done

# Sort auto-mode IDs explicitly instead of relying on shell glob locale/order.
if [ "$MOUNT_MODE" = "auto" ]; then
  sort -u "$ORDERED_MODS" > "$CONF_DIR/.mirror_ordered_mods.sorted.tmp" 2>/dev/null
  mv -f "$CONF_DIR/.mirror_ordered_mods.sorted.tmp" "$ORDERED_MODS" 2>/dev/null
fi

# Collect eligible modules and partition trees (with SAR cross-partition symlink routing)
while IFS= read -r mod_id; do
  [ -n "$mod_id" ] || continue
  [ "$mod_id" = "unimount" ] && continue
  mod="$MODULES_DIR/$mod_id"
  [ -d "$mod" ] || continue

  if [ -f "$mod/disable" ] || [ -f "$mod/remove" ] || [ -f "$mod/skip_mount" ] || [ -f "$mod/skip_unimount" ]; then
    log_verbose "[SKIP] $mod_id (disabled or skip flag present)"
    continue
  fi

  if [ "$MOUNT_MODE" = "manual" ] && ! grep -Fxq -- "$mod_id" "$CONF_DIR/modules.txt" 2>/dev/null; then
    log_verbose "[SKIP] $mod_id (not in manual modules.txt whitelist)"
    continue
  fi

  has_overlay=0
  for part in system vendor product system_ext odm prism optics; do
    if [ -d "$mod/$part" ] && [ ! -L "$mod/$part" ]; then
      has_overlay=1
      echo "$mod_id|$mod/$part|/$part" >> "$ELIGIBLE_TREES"
      if [ "$part" = "system" ]; then
        for subpart in vendor product system_ext odm; do
          if [ -d "$mod/system/$subpart" ] && [ ! -L "$mod/system/$subpart" ] && [ -L "/system/$subpart" ] && [ -d "/$subpart" ]; then
            echo "$mod_id|$mod/system/$subpart|/$subpart" >> "$ELIGIBLE_TREES"
          fi
        done
      fi
    fi
  done

  if [ "$has_overlay" = "0" ] && [ "$SKIP_ZYGISK_ONLY" = "1" ]; then
    log_verbose "[INFO] $mod_id: Zygisk / service-only module (no partition overlay)"
  fi
done < "$ORDERED_MODS"

# Pass 1: Minimal-ancestor directory mirror discovery and multi-module composition
discover_mirror_candidates() {
  [ -s "$ELIGIBLE_TREES" ] || return 0
  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -d "$_t_src" ] || continue
    find "$_t_src" \( -type f -o -type l -o -type d -o -type c \) 2>/dev/null | while IFS= read -r _entry; do
      [ "$_entry" = "$_t_src" ] && continue
      _rel="${_entry#$_t_src/}"
      is_routed_sar_subpath "$_t_dst" "$_rel" && continue
      _dst_path="$_t_dst/$_rel"
      _bname=$(basename "$_entry")

      if [ "$_bname" = ".replace" ]; then
        _rep_dir=$(dirname "$_dst_path")
        if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_rep_dir"; then
          log_msg "[BLOCKED] $_t_mod -> $_rep_dir (critical system path protected)"
          continue
        fi
        if [ "$EFFECTIVE_BACKEND" = "file_bind_only" ]; then
          log_msg "[SKIP_NEW] $_t_mod -> $_rep_dir/.replace (backend=$EFFECTIVE_BACKEND)"
          continue
        fi
        if [ -d "$_rep_dir" ] && [ ! -L "$_rep_dir" ]; then
          _anc="$_rep_dir"
        else
          _anc=$(find_deepest_ancestor "$_rep_dir")
        fi
        if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_anc"; then
          log_msg "[BLOCKED] $_t_mod -> $_anc (critical system path protected)"
          continue
        fi
        if is_protected_container "$_anc" || has_child_submounts "$_anc"; then
          log_msg "[BLOCKED_MIRROR] $_t_mod -> $_anc (active child sub-mount or protected container)"
          continue
        fi
        echo "$_anc" >> "$CAND_ANCS"
        continue
      fi

      if [ -c "$_entry" ]; then
        if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_dst_path"; then
          log_msg "[BLOCKED] $_t_mod -> $_dst_path (critical system path protected)"
          continue
        fi
        if [ "$EFFECTIVE_BACKEND" = "file_bind_only" ]; then
          log_msg "[SKIP_NEW] $_t_mod -> $_dst_path (whiteout skipped under backend=$EFFECTIVE_BACKEND)"
          continue
        fi
        _anc=$(find_deepest_ancestor "$_dst_path")
        if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_anc"; then
          log_msg "[BLOCKED] $_t_mod -> $_anc (critical system path protected)"
          continue
        fi
        if is_protected_container "$_anc" || has_child_submounts "$_anc"; then
          log_msg "[BLOCKED_MIRROR] $_t_mod -> $_anc (active child sub-mount or protected container)"
          continue
        fi
        echo "$_anc" >> "$CAND_ANCS"
        continue
      fi

      if [ -d "$_entry" ] && [ ! -L "$_entry" ]; then
        [ -d "$_dst_path" ] && [ ! -L "$_dst_path" ] && continue
        _has_child=$(find "$_entry" -mindepth 1 -maxdepth 1 2>/dev/null | head -n 1)
        [ -n "$_has_child" ] && continue
      elif [ -f "$_entry" ] && [ ! -L "$_entry" ]; then
        # Existing regular file targets are handled by Pass 2 unless an ancestor is mirrored
        [ -f "$_dst_path" ] && [ ! -L "$_dst_path" ] && continue
      fi

      if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_dst_path"; then
        log_msg "[BLOCKED] $_t_mod -> $_dst_path (critical system path protected)"
        continue
      fi

      if [ "$EFFECTIVE_BACKEND" = "file_bind_only" ]; then
        log_msg "[SKIP_NEW] $_t_mod -> $_dst_path (backend=$EFFECTIVE_BACKEND)"
        continue
      fi

      _anc=$(find_deepest_ancestor "$_dst_path")
      if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_anc"; then
        log_msg "[BLOCKED] $_t_mod -> $_anc (critical system path protected)"
        continue
      fi

      if is_protected_container "$_anc" || has_child_submounts "$_anc"; then
        log_msg "[BLOCKED_MIRROR] $_t_mod -> $_anc (active child sub-mount or protected container)"
        continue
      fi

      echo "$_anc" >> "$CAND_ANCS"
    done
  done < "$ELIGIBLE_TREES"
}

prune_nested_ancestors() {
  : > "$FINAL_ANCS"
  [ -s "$CAND_ANCS" ] || return 0
  awk '{ print length($0) "\t" $0 }' "$CAND_ANCS" | sort -n | cut -f2- | awk '!seen[$0]++' | while IFS= read -r _cand; do
    [ -n "$_cand" ] || continue
    _nested=0
    if [ -s "$FINAL_ANCS" ]; then
      while IFS= read -r _accepted; do
        [ -n "$_accepted" ] || continue
        case "$_cand" in
          "$_accepted"|"$_accepted"/*)
            _nested=1
            break
            ;;
        esac
      done < "$FINAL_ANCS"
    fi
    [ "$_nested" = "0" ] && echo "$_cand" >> "$FINAL_ANCS"
  done
}

try_mount_overlayfs_anc() {
  _ov_anc="$1"
  _ov_anc_ctx="$2"
  grep -Eq '(^|[[:space:]])overlay$' /proc/filesystems 2>/dev/null || return 1
  case "$_ov_anc" in *:*) return 1 ;; esac

  _ov_lowers=""
  _ov_mods=""
  _ov_claimed="$CONF_DIR/.ov_claimed.tmp"
  _ov_conflicts="$CONF_DIR/.ov_conflicts.tmp"
  _ov_dirs="$CONF_DIR/.ov_dirs.tmp"
  _ov_files="$CONF_DIR/.ov_files.tmp"
  : > "$_ov_claimed"
  : > "$_ov_conflicts"

  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -n "$_t_src" ] && [ -n "$_t_dst" ] || continue
    case "$_ov_anc" in
      "$_t_dst"/*)
        _mod_anc_src="$_t_src/${_ov_anc#$_t_dst/}"
        [ -d "$_mod_anc_src" ] && [ ! -L "$_mod_anc_src" ] || continue
        case "$_mod_anc_src" in *:*) rm -f "$_ov_claimed" "$_ov_conflicts" "$_ov_dirs" "$_ov_files" 2>/dev/null; return 1 ;; esac

        find "$_mod_anc_src" -type d 2>/dev/null > "$_ov_dirs"
        while IFS= read -r _sd; do
          [ -n "$_sd" ] || continue
          if [ "$_sd" = "$_mod_anc_src" ]; then
            _dd="$_ov_anc"
          else
            _dd="$_ov_anc/${_sd#$_mod_anc_src/}"
          fi
          if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_dd"; then
            rm -f "$_ov_claimed" "$_ov_conflicts" "$_ov_dirs" "$_ov_files" 2>/dev/null
            return 1
          fi
          if [ -d "$_dd" ] && [ ! -L "$_dd" ]; then
            clone_posix_attrs "$_dd" "$_sd"
          else
            chmod 0755 "$_sd" 2>/dev/null
            chown 0:0 "$_sd" 2>/dev/null
          fi
          _wctx=$(resolve_target_selinux_ctx "$_dd" "$_sd" "$_ov_anc_ctx")
          if ! apply_selinux_ctx "$_sd" "$_wctx"; then
            rm -f "$_ov_claimed" "$_ov_conflicts" "$_ov_dirs" "$_ov_files" 2>/dev/null
            return 1
          fi
        done < "$_ov_dirs"

        find "$_mod_anc_src" \( -type f -o -type l \) 2>/dev/null > "$_ov_files"
        while IFS= read -r _sf; do
          [ -n "$_sf" ] || continue
          _df="$_ov_anc/${_sf#$_mod_anc_src/}"
          if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_df"; then
            rm -f "$_ov_claimed" "$_ov_conflicts" "$_ov_dirs" "$_ov_files" 2>/dev/null
            return 1
          fi
          if [ -L "$_sf" ]; then
            chown -h 0:0 "$_sf" 2>/dev/null || true
          else
            apply_module_file_posix_attrs "$_sf" "$_df" "$_sf"
          fi
          _wctx=$(resolve_target_selinux_ctx "$_df" "$_sf" "$_ov_anc_ctx")
          if ! apply_selinux_ctx "$_sf" "$_wctx"; then
            rm -f "$_ov_claimed" "$_ov_conflicts" "$_ov_dirs" "$_ov_files" 2>/dev/null
            return 1
          fi
          _win=$(awk -F'|' -v p="$_df" '$1 == p { print $2; exit }' "$_ov_claimed" 2>/dev/null)
          if [ -n "$_win" ]; then
            if [ "$_win" != "$_t_mod" ]; then
              printf '%s|%s|%s|OVERLAYFS\n' "$_df" "$_win" "$_t_mod" >> "$_ov_conflicts"
            fi
          else
            printf '%s|%s\n' "$_df" "$_t_mod" >> "$_ov_claimed"
          fi
        done < "$_ov_files"

        _ov_lowers="${_ov_lowers:+$_ov_lowers:}$_mod_anc_src"
        case ",$_ov_mods," in
          *,"$_t_mod",*) ;;
          *) _ov_mods="${_ov_mods:+$_ov_mods,}$_t_mod" ;;
        esac
        ;;
    esac
  done < "$ELIGIBLE_TREES"

  rm -f "$_ov_claimed" "$_ov_dirs" "$_ov_files" 2>/dev/null
  [ -n "$_ov_lowers" ] || { rm -f "$_ov_conflicts" 2>/dev/null; return 1; }

  _full_lowers="${_ov_lowers}:${_ov_anc}"
  if mount -t overlay overlay -o "ro,lowerdir=$_full_lowers" "$_ov_anc" 2>>"$LOG_FILE"; then
    if [ -s "$_ov_conflicts" ]; then
      while IFS='|' read -r _c_path _c_win _c_lose _c_type; do
        [ -n "$_c_path" ] || continue
        log_msg "[CONFLICT] $_c_lose -> $_c_path (shadowed by $_c_win in $_c_type)"
        printf '%s|%s|%s|%s\n' "$_c_path" "$_c_win" "$_c_lose" "$_c_type" >> "$CONFLICTS_FILE"
      done < "$_ov_conflicts"
    fi
    rm -f "$_ov_conflicts" 2>/dev/null
    echo "$_ov_mods|$_ov_anc|overlay:$_full_lowers|OVERLAYFS" >> "$ACTIVE_MOUNTS"
    echo "$_ov_anc" >> "$MIRRORED_ANCS"
    log_msg "[OVERLAY_MOUNT] $_ov_mods -> $_ov_anc (OVERLAYFS ro)"
    return 0
  fi

  rm -f "$_ov_conflicts" 2>/dev/null
  return 1
}

build_and_mount_mirror_anc() {
  _anc="$1"
  _mirror_anc="$MIRROR_ROOT/merged$_anc"

  unmount_file_binds_under_anc "$_anc"

  # 1. Identify existing subdirectories, .replace opaque dirs, and character whiteouts under $_anc
  : > "$TOUCHED_DIRS.raw"
  : > "$OPAQUE_DIRS.raw"
  : > "$OPAQUE_DIRS"
  : > "$WHITEOUT_PATHS"
  : > "$CLAIMED_PATHS"
  echo "$_anc" >> "$TOUCHED_DIRS.raw"
  _has_whiteout_or_opaque=0

  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -n "$_t_src" ] && [ -n "$_t_dst" ] || continue
    case "$_anc" in
      "$_t_dst"/*)
        _mod_anc_src="$_t_src/${_anc#$_t_dst/}"
        if [ -d "$_mod_anc_src" ] && [ ! -L "$_mod_anc_src" ]; then
          if [ -f "$_mod_anc_src/.replace" ]; then
            echo "$_anc" >> "$OPAQUE_DIRS.raw"
            _has_whiteout_or_opaque=1
          fi
          _c_found=$(find "$_mod_anc_src" -type c 2>/dev/null | head -n 1)
          [ -n "$_c_found" ] && _has_whiteout_or_opaque=1

          find "$_mod_anc_src" -type d 2>/dev/null | while IFS= read -r _md; do
            [ "$_md" = "$_mod_anc_src" ] && continue
            _cand_orig_dir="$_anc/${_md#$_mod_anc_src/}"
            if [ -d "$_cand_orig_dir" ] && [ ! -L "$_cand_orig_dir" ]; then
              echo "$_cand_orig_dir" >> "$TOUCHED_DIRS.raw"
            fi
            if [ -f "$_md/.replace" ]; then
              echo "$_cand_orig_dir" >> "$OPAQUE_DIRS.raw"
            fi
          done
        fi
        ;;
    esac
  done < "$ELIGIBLE_TREES"

  if [ -s "$OPAQUE_DIRS.raw" ]; then
    _has_whiteout_or_opaque=1
    awk '{ print length($0) "\t" $0 }' "$OPAQUE_DIRS.raw" | sort -n | cut -f2- | awk '!seen[$0]++' > "$OPAQUE_DIRS"
  fi
  rm -f "$OPAQUE_DIRS.raw" 2>/dev/null

  awk '{ print length($0) "\t" $0 }' "$TOUCHED_DIRS.raw" | sort -n | cut -f2- | awk '!seen[$0]++' > "$TOUCHED_DIRS"
  rm -f "$TOUCHED_DIRS.raw" 2>/dev/null

  _anc_ctx=$(get_selinux_ctx "$_anc")

  # Optional Kernel OverlayFS backend (read-only multi-lowerdir; auto-falls back to mirror_bind on whiteout/.replace or kernel rejection)
  if [ "$EFFECTIVE_BACKEND" = "overlayfs" ]; then
    if [ "$_has_whiteout_or_opaque" = "0" ] && try_mount_overlayfs_anc "$_anc" "$_anc_ctx"; then
      return 0
    fi
    log_msg "[FALLBACK_MIRROR] $_anc (overlayfs unavailable/rejected or whiteout present; falling back to mirror_bind)"
  fi

  # Optional Tmpfs RAM mirror backend (auto-falls back to disk mirror_bind if mount or SELinux chcon is rejected)
  _use_tmpfs_mirror=0
  _mount_record_type="DIR_MIRROR"
  if [ "$EFFECTIVE_BACKEND" = "tmpfs_bind" ]; then
    mkdir -p "$_mirror_anc"
    if mount -t tmpfs -o mode=0755 tmpfs "$_mirror_anc" 2>>"$LOG_FILE"; then
      clone_posix_attrs "$_anc" "$_mirror_anc"
      if apply_selinux_ctx "$_mirror_anc" "$_anc_ctx"; then
        _use_tmpfs_mirror=1
        _mount_record_type="TMPFS_MIRROR"
      else
        umount_one "$_mirror_anc"
        log_msg "[FALLBACK_MIRROR] $_anc (tmpfs SELinux label rejected; falling back to disk mirror_bind)"
      fi
    else
      log_msg "[FALLBACK_MIRROR] $_anc (tmpfs mount rejected; falling back to disk mirror_bind)"
    fi
  fi

  # 2. Populate composite mirror from stock $_anc (bind-mounting untouched sibling dirs and large/tmpfs files read-only)
  : > "$INNER_BINDS"
  _stage_ok=1

  while IFS= read -r _orig_dir; do
    [ -n "$_orig_dir" ] || continue
    if is_strictly_under_opaque_dir "$_orig_dir"; then
      continue
    fi

    _m_dir="$MIRROR_ROOT/merged$_orig_dir"
    mkdir -p "$_m_dir"
    clone_posix_attrs "$_orig_dir" "$_m_dir"
    if ! apply_selinux_ctx "$_m_dir" "$(get_selinux_ctx "$_orig_dir")"; then
      _stage_ok=0
      break
    fi

    if is_opaque_dir "$_orig_dir"; then
      log_msg "[OPAQUE_DIR] $_orig_dir (.replace active; stock entries omitted)"
      continue
    fi

    for _item in "$_orig_dir"/* "$_orig_dir"/.[!.]* "$_orig_dir"/..?*; do
      [ -e "$_item" ] || [ -L "$_item" ] || continue
      _m_item="$_m_dir/$(basename "$_item")"

      if [ -L "$_item" ]; then
        rm -rf "$_m_item" 2>/dev/null
        cp -P "$_item" "$_m_item" 2>/dev/null || ln -s "$(readlink "$_item")" "$_m_item" 2>/dev/null
        if ! apply_selinux_ctx "$_m_item" "$(get_selinux_ctx "$_item")"; then
          _stage_ok=0
          break
        fi
      elif [ -d "$_item" ]; then
        if grep -Fxq -- "$_item" "$TOUCHED_DIRS" 2>/dev/null; then
          mkdir -p "$_m_item"
        elif module_replaces_dir_with_nondir "$_item"; then
          :
        else
          mkdir -p "$_m_item"
          clone_posix_attrs "$_item" "$_m_item"
          if ! apply_selinux_ctx "$_m_item" "$(get_selinux_ctx "$_item")"; then
            _stage_ok=0
            break
          fi
          if mount -o bind "$_item" "$_m_item" 2>>"$LOG_FILE"; then
            mount -o remount,ro,bind "$_m_item" 2>/dev/null || true
            echo "$_m_item" >> "$INNER_BINDS"
          else
            _stage_ok=0
            break
          fi
        fi
      elif [ -f "$_item" ]; then
        _fsize=$(get_file_size "$_item")
        _item_ctx=$(get_selinux_ctx "$_item")
        if [ "$_use_tmpfs_mirror" = "1" ] || [ "${_fsize:-0}" -gt "$LARGE_FILE_BYTES" ]; then
          : > "$_m_item" 2>/dev/null
          clone_posix_attrs "$_item" "$_m_item"
          if ! apply_selinux_ctx "$_m_item" "$_item_ctx"; then
            _stage_ok=0
            break
          fi
          if mount -o bind "$_item" "$_m_item" 2>>"$LOG_FILE"; then
            mount -o remount,ro,bind "$_m_item" 2>/dev/null || true
            echo "$_m_item" >> "$INNER_BINDS"
          else
            if ! cp -pf "$_item" "$_m_item" 2>/dev/null && ! cp -f "$_item" "$_m_item" 2>/dev/null; then
              _stage_ok=0
              break
            fi
            clone_posix_attrs "$_item" "$_m_item"
            if ! apply_selinux_ctx "$_m_item" "$_item_ctx"; then
              _stage_ok=0
              break
            fi
          fi
        else
          if ! cp -pf "$_item" "$_m_item" 2>/dev/null && ! cp -f "$_item" "$_m_item" 2>/dev/null; then
            _stage_ok=0
            break
          fi
          clone_posix_attrs "$_item" "$_m_item"
          if ! apply_selinux_ctx "$_m_item" "$_item_ctx"; then
            _stage_ok=0
            break
          fi
        fi
      fi
    done

    [ "$_stage_ok" = "1" ] || break
  done < "$TOUCHED_DIRS"

  if [ "$_stage_ok" != "1" ]; then
    rollback_mirror_anc "$_anc"
    return 1
  fi

  # 3. Overlay all eligible modules targeting $_anc/* in priority order (first-wins with conflict & whiteout support)
  _mods_for_anc=""
  _mod_dirs_tmp="$CONF_DIR/.mirror_mod_dirs.tmp"
  _mod_files_tmp="$CONF_DIR/.mirror_mod_files.tmp"

  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -n "$_t_src" ] && [ -n "$_t_dst" ] || continue
    case "$_anc" in
      "$_t_dst"/*)
        _mod_anc_src="$_t_src/${_anc#$_t_dst/}"
        [ -d "$_mod_anc_src" ] && [ ! -L "$_mod_anc_src" ] || continue
        _mod_contributed=0
        [ -f "$_mod_anc_src/.replace" ] && _mod_contributed=1

        find "$_mod_anc_src" -type d 2>/dev/null | awk '{ print length($0) "\t" $0 }' | sort -n | cut -f2- > "$_mod_dirs_tmp"
        while IFS= read -r _src_d; do
          [ -n "$_src_d" ] && [ "$_src_d" != "$_mod_anc_src" ] || continue
          _dst_d="$_anc/${_src_d#$_mod_anc_src/}"
          _m_d="$MIRROR_ROOT/merged$_dst_d"

          if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_dst_d"; then
            log_msg "[BLOCKED] $_t_mod -> $_dst_d (critical system path protected)"
            continue
          fi

          if [ -L "$_m_d" ] || [ -f "$_m_d" ]; then
            is_target_mounted "$_m_d" && umount_one "$_m_d"
            rm -f "$_m_d" 2>/dev/null
          fi
          mkdir -p "$_m_d"

          if [ -d "$_dst_d" ] && [ ! -L "$_dst_d" ]; then
            clone_posix_attrs "$_dst_d" "$_m_d"
          else
            chmod 0755 "$_m_d" 2>/dev/null
            chown 0:0 "$_m_d" 2>/dev/null
          fi

          _want_ctx=$(resolve_target_selinux_ctx "$_dst_d" "$_src_d" "$_anc_ctx")
          if ! apply_selinux_ctx "$_m_d" "$_want_ctx"; then
            _stage_ok=0
            break
          fi
          _mod_contributed=1
        done < "$_mod_dirs_tmp"

        [ "$_stage_ok" = "1" ] || break

        find "$_mod_anc_src" \( -type f -o -type l -o -type c \) 2>/dev/null > "$_mod_files_tmp"
        while IFS= read -r _src_f; do
          [ -n "$_src_f" ] || continue
          if [ "$(basename "$_src_f")" = ".replace" ]; then
            _mod_contributed=1
            continue
          fi

          _rel_f="${_src_f#$_t_src/}"
          is_routed_sar_subpath "$_t_dst" "$_rel_f" && continue

          _dst_f="$_anc/${_src_f#$_mod_anc_src/}"
          _m_f="$MIRROR_ROOT/merged$_dst_f"

          if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_dst_f"; then
            log_msg "[BLOCKED] $_t_mod -> $_dst_f (critical system path protected)"
            continue
          fi

          _winner_mod=$(get_claimed_owner "$_dst_f")
          if [ -n "$_winner_mod" ]; then
            if [ "$_winner_mod" != "$_t_mod" ]; then
              log_msg "[CONFLICT] $_t_mod -> $_dst_f (shadowed by $_winner_mod in $_mount_record_type)"
              printf '%s|%s|%s|%s\n' "$_dst_f" "$_winner_mod" "$_t_mod" "$_mount_record_type" >> "$CONFLICTS_FILE"
            fi
            continue
          fi
          printf '%s|%s\n' "$_dst_f" "$_t_mod" >> "$CLAIMED_PATHS"

          if [ -c "$_src_f" ]; then
            printf '%s|%s\n' "$_dst_f" "$_t_mod" >> "$WHITEOUT_PATHS"
            if is_target_mounted "$_m_f"; then
              umount_one "$_m_f"
            fi
            umount_under_prefix "$_m_f"
            rm -rf "$_m_f" 2>/dev/null
            _mod_contributed=1
            log_msg "[WHITEOUT] $_t_mod -> $_dst_f (stock entry hidden)"
            continue
          fi

          mkdir -p "$(dirname "$_m_f")"
          if is_target_mounted "$_m_f"; then
            umount_one "$_m_f"
          fi
          umount_under_prefix "$_m_f"
          rm -rf "$_m_f" 2>/dev/null

          _want_ctx=$(resolve_target_selinux_ctx "$_dst_f" "$_src_f" "$_anc_ctx")

          if [ -L "$_src_f" ]; then
            if ! cp -P "$_src_f" "$_m_f" 2>/dev/null && ! ln -s "$(readlink "$_src_f")" "$_m_f" 2>/dev/null; then
              _stage_ok=0
              break
            fi
            chown -h 0:0 "$_m_f" 2>/dev/null || true
            if ! apply_selinux_ctx "$_m_f" "$_want_ctx"; then
              _stage_ok=0
              break
            fi
            _mod_contributed=1
            log_verbose "[MIRROR_STAGE] $_t_mod -> $_dst_f (symlink, ctx: ${_want_ctx:-default})"
          else
            _msize=$(get_file_size "$_src_f")
            _bound_stub=0
            if [ "$_use_tmpfs_mirror" = "1" ] || [ "${_msize:-0}" -gt "$LARGE_FILE_BYTES" ]; then
              apply_module_file_posix_attrs "$_src_f" "$_dst_f" "$_src_f"
              if apply_selinux_ctx "$_src_f" "$_want_ctx"; then
                : > "$_m_f" 2>/dev/null
                apply_module_file_posix_attrs "$_src_f" "$_dst_f" "$_m_f"
                if apply_selinux_ctx "$_m_f" "$_want_ctx"; then
                  if mount -o bind "$_src_f" "$_m_f" 2>>"$LOG_FILE"; then
                    mount -o remount,ro,bind "$_m_f" 2>/dev/null || true
                    echo "$_m_f" >> "$INNER_BINDS"
                    _bound_stub=1
                  fi
                fi
              fi
            fi

            if [ "$_bound_stub" != "1" ]; then
              if ! cp -f "$_src_f" "$_m_f" 2>/dev/null; then
                _stage_ok=0
                break
              fi
              apply_module_file_posix_attrs "$_src_f" "$_dst_f" "$_m_f"
              if ! apply_selinux_ctx "$_m_f" "$_want_ctx"; then
                _stage_ok=0
                break
              fi
            fi

            _mod_contributed=1
            if [ "$_bound_stub" = "1" ]; then
              log_verbose "[MIRROR_STAGE] $_t_mod -> $_dst_f (stub-bind, ctx: ${_want_ctx:-default})"
            else
              log_verbose "[MIRROR_STAGE] $_t_mod -> $_dst_f (copy, ctx: ${_want_ctx:-default})"
            fi
          fi
        done < "$_mod_files_tmp"

        [ "$_stage_ok" = "1" ] || break

        if [ "$_mod_contributed" = "1" ]; then
          case ",$_mods_for_anc," in
            *,"$_t_mod",*) ;;
            *) _mods_for_anc="${_mods_for_anc:+$_mods_for_anc,}$_t_mod" ;;
          esac
        fi
        ;;
    esac
  done < "$ELIGIBLE_TREES"

  rm -f "$_mod_dirs_tmp" "$_mod_files_tmp" 2>/dev/null

  if [ "$_stage_ok" != "1" ] || [ -z "$_mods_for_anc" ]; then
    rollback_mirror_anc "$_anc"
    return 1
  fi

  # 4. Recursively bind-mount the completed composite mirror onto $_anc and verify all inner child binds
  if mount -o rbind "$_mirror_anc" "$_anc" 2>/dev/null || mount --rbind "$_mirror_anc" "$_anc" 2>/dev/null || mount -o bind "$_mirror_anc" "$_anc" 2>>"$LOG_FILE"; then
    _inner_ok=1
    if [ -s "$INNER_BINDS" ]; then
      while IFS= read -r _m_inner; do
        [ -n "$_m_inner" ] || continue
        is_target_mounted "$_m_inner" || continue
        _dst_inner="${_m_inner#$MIRROR_ROOT/merged}"
        [ -n "$_dst_inner" ] && [ "$_dst_inner" != "$_m_inner" ] || continue
        if ! is_target_mounted "$_dst_inner"; then
          mount -o bind "$_m_inner" "$_dst_inner" 2>>"$LOG_FILE" || true
        fi
        if is_target_mounted "$_dst_inner"; then
          mount -o remount,ro,bind "$_dst_inner" 2>/dev/null || true
        else
          log_msg "[WARN_MIRROR] Failed to attach child mount $_dst_inner; rolling back $_anc"
          _inner_ok=0
          break
        fi
      done < "$INNER_BINDS"
    fi

    if [ "$_inner_ok" != "1" ]; then
      umount_under_prefix "$_anc"
      is_target_mounted "$_anc" && umount_one "$_anc"
      rollback_mirror_anc "$_anc"
      return 1
    fi

    mount -o remount,ro,bind "$_anc" 2>/dev/null || true
    echo "$_mods_for_anc|$_anc|$_mirror_anc|$_mount_record_type" >> "$ACTIVE_MOUNTS"
    echo "$_anc" >> "$MIRRORED_ANCS"
    log_msg "[MIRROR_MOUNT] $_mods_for_anc -> $_anc ($_mount_record_type, ctx: ${_anc_ctx:-default})"
    return 0
  fi

  rollback_mirror_anc "$_anc"
  return 1
}

if [ "$MIRROR_TEARDOWN_OK" = "1" ]; then
  discover_mirror_candidates
  if [ "$EFFECTIVE_BACKEND" != "file_bind_only" ] && [ -s "$CAND_ANCS" ]; then
    prune_nested_ancestors
    while IFS= read -r _plan_anc; do
      [ -n "$_plan_anc" ] || continue
      build_and_mount_mirror_anc "$_plan_anc"
    done < "$FINAL_ANCS"
  fi
fi

# Pass 2: Direct existing-file bind mounts
mount_tree() {
  _src_base="$1"
  _dst_base="$2"
  _mod_id="$3"

  [ -d "$_src_base" ] || return 0

  find "$_src_base" -type f 2>/dev/null | while IFS= read -r src_file; do
    [ -L "$src_file" ] && continue
    [ "$(basename "$src_file")" = ".replace" ] && continue
    rel_path="${src_file#$_src_base/}"
    is_routed_sar_subpath "$_dst_base" "$rel_path" && continue
    dst_file="$_dst_base/$rel_path"

    is_under_mirrored_dir "$dst_file" && continue
    [ -f "$dst_file" ] && [ ! -L "$dst_file" ] || continue

    if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$dst_file"; then
      log_msg "[BLOCKED] $_mod_id -> $dst_file (critical system path protected)"
      continue
    fi

    if is_target_mounted "$dst_file"; then
      _winner_mod=""
      if [ -s "$ACTIVE_MOUNTS" ]; then
        _winner_mod=$(awk -F'|' -v tgt="$dst_file" '$2 == tgt { print $1; exit }' "$ACTIVE_MOUNTS" 2>/dev/null)
      fi
      if [ -n "$_winner_mod" ] && [ "$_winner_mod" != "$_mod_id" ]; then
        log_msg "[CONFLICT] $_mod_id -> $dst_file (shadowed by $_winner_mod in FILE_BIND)"
        printf '%s|%s|%s|FILE_BIND\n' "$dst_file" "$_winner_mod" "$_mod_id" >> "$CONFLICTS_FILE"
      else
        log_verbose "[SKIP_DUP] $_mod_id -> $dst_file (already mounted)"
      fi
      continue
    fi

    orig_ctx=$(get_selinux_ctx "$dst_file")
    if [ "$SELINUX_MIRROR" = "1" ]; then
      apply_selinux_ctx "$src_file" "$orig_ctx" || continue
    fi
    clone_posix_attrs "$dst_file" "$src_file"

    if mount -o bind "$src_file" "$dst_file" 2>>"$LOG_FILE"; then
      mount -o remount,ro,bind "$dst_file" 2>/dev/null || true
      echo "$_mod_id|$dst_file|$src_file|FILE_BIND" >> "$ACTIVE_MOUNTS"
      log_verbose "[MOUNT] $_mod_id -> $dst_file (ctx: ${orig_ctx:-default})"
    fi
  done
}

if [ -s "$ELIGIBLE_TREES" ]; then
  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -n "$_t_mod" ] && [ -d "$_t_src" ] || continue
    mount_tree "$_t_src" "$_t_dst" "$_t_mod"
  done < "$ELIGIBLE_TREES"
fi

# Propagate active mounts into live zygote / system_server namespaces if isolated from PID 1 on late-load root
propagate_to_live_namespaces() {
  [ "$BOOT_COMPLETED" = "1" ] && [ -s "$ACTIVE_MOUNTS" ] || return 0
  command -v nsenter >/dev/null 2>&1 || return 0
  _init_ns=$(readlink /proc/1/ns/mnt 2>/dev/null || echo "")
  _seen_ns="|${_init_ns}|"

  for _pname in zygote64 zygote system_server; do
    for _pid in $(pidof "$_pname" 2>/dev/null); do
      [ -r "/proc/$_pid/ns/mnt" ] || continue
      _p_ns=$(readlink "/proc/$_pid/ns/mnt" 2>/dev/null || echo "")
      [ -n "$_p_ns" ] || continue
      case "$_seen_ns" in *"|$_p_ns|"*) continue ;; esac
      _seen_ns="${_seen_ns}${_p_ns}|"

      _synced_count=0
      while IFS='|' read -r _a_mod _a_dst _a_src _a_type; do
        [ -n "$_a_dst" ] && [ -n "$_a_src" ] || continue
        if ! is_target_mounted_in_pid "$_pid" "$_a_dst"; then
          case "$_a_type" in
            OVERLAYFS)
              _ov_l="${_a_src#overlay:}"
              nsenter -t "$_pid" -m -- mount -t overlay overlay -o "ro,lowerdir=$_ov_l" "$_a_dst" 2>/dev/null || true
              ;;
            DIR_MIRROR|TMPFS_MIRROR)
              nsenter -t "$_pid" -m -- mount -o rbind "$_a_src" "$_a_dst" 2>/dev/null || \
                nsenter -t "$_pid" -m -- mount -o bind "$_a_src" "$_a_dst" 2>/dev/null || true
              nsenter -t "$_pid" -m -- mount -o remount,ro,bind "$_a_dst" 2>/dev/null || true
              list_mounts_under_prefix "$_a_src" | awk '{ print length($0) "\t" $0 }' | sort -n | cut -f2- | while IFS= read -r _sub_m; do
                [ -n "$_sub_m" ] && [ "$_sub_m" != "$_a_src" ] || continue
                _sub_dst="${_sub_m#$MIRROR_ROOT/merged}"
                if [ -n "$_sub_dst" ] && [ "$_sub_dst" != "$_sub_m" ] && ! is_target_mounted_in_pid "$_pid" "$_sub_dst"; then
                  nsenter -t "$_pid" -m -- mount -o bind "$_sub_m" "$_sub_dst" 2>/dev/null || true
                  nsenter -t "$_pid" -m -- mount -o remount,ro,bind "$_sub_dst" 2>/dev/null || true
                fi
              done
              ;;
            *)
              nsenter -t "$_pid" -m -- mount -o bind "$_a_src" "$_a_dst" 2>/dev/null || true
              nsenter -t "$_pid" -m -- mount -o remount,ro,bind "$_a_dst" 2>/dev/null || true
              ;;
          esac
          if is_target_mounted_in_pid "$_pid" "$_a_dst"; then
            _synced_count=$((_synced_count + 1))
          fi
        fi
      done < "$ACTIVE_MOUNTS"

      if [ "$_synced_count" -gt 0 ]; then
        log_msg "[NS_SYNC] Propagated $_synced_count mount(s) into live $_pname (pid $_pid) mount namespace"
      fi
    done
  done
}

check_soft_reboot_needed() {
  [ "$BOOT_COMPLETED" = "1" ] && [ -s "$ACTIVE_MOUNTS" ] || return 1
  while IFS='|' read -r _a_mod _a_dst _a_src _a_type; do
    [ -n "$_a_dst" ] || continue
    case "$_a_dst" in
      /system/framework|/system/framework/*|/system/priv-app|/system/priv-app/*|/system/app|/system/app/*|/system/etc/permissions|/system/etc/permissions/*|/system/etc/sysconfig|/system/etc/sysconfig/*|/system/lib/libandroid*|/system/lib64/libandroid*|/system/fonts|/system/fonts/*|/system_ext/priv-app|/system_ext/priv-app/*|/system_ext/app|/system_ext/app/*|/system_ext/framework|/system_ext/framework/*|/product/priv-app|/product/priv-app/*|/product/app|/product/app/*|/product/framework|/product/framework/*|/vendor/framework|/vendor/framework/*)
        return 0
        ;;
    esac
  done < "$ACTIVE_MOUNTS"
  return 1
}

propagate_to_live_namespaces

if check_soft_reboot_needed; then
  echo "1" > "$CONF_DIR/.soft_reboot_needed"
  log_msg "[LATELOAD] Framework/PackageManager overlay active on live system; userspace soft reboot recommended"
else
  echo "0" > "$CONF_DIR/.soft_reboot_needed"
fi

sync_ledgers
_tot_active=$(wc -l < "$ACTIVE_MOUNTS" 2>/dev/null | tr -d ' ')
_tot_dir_mirrors=$(count_ledger_type DIR_MIRROR)
_tot_tmpfs_mirrors=$(count_ledger_type TMPFS_MIRROR)
_tot_overlays=$(count_ledger_type OVERLAYFS)
_tot_mirrors=$((_tot_dir_mirrors + _tot_tmpfs_mirrors + _tot_overlays))
_tot_binds=$(count_ledger_type FILE_BIND)
_tot_conflicts=$(wc -l < "$CONFLICTS_FILE" 2>/dev/null | tr -d ' ')
echo "$BOOT_ID" > "$CONF_DIR/.last_mount_boot_id"
log_msg "[SUMMARY] Backend: $EFFECTIVE_BACKEND | Active: ${_tot_active:-0} (DIR_MIRROR: ${_tot_mirrors:-0}, FILE_BIND: ${_tot_binds:-0}) | Conflicts: ${_tot_conflicts:-0} | Ledger: $DEV_LEDGER"
log_msg "=== UniMount Complete ==="

# Detached post-mount health check for late-load ephemeral root environments
if [ "$BOOT_COMPLETED" = "1" ] && [ "$BOOTLOOP_GUARD" = "1" ]; then
  echo "$BOOT_ID" > "$CONF_DIR/.lateload_guard_pending"
  _orig_ss_pid=$(pidof system_server 2>/dev/null || echo "")
  (
    trap - EXIT INT TERM
    sleep 25
    _now_ss_pid=$(pidof system_server 2>/dev/null || echo "")
    if [ "$(getprop sys.boot_completed 2>/dev/null)" = "1" ] && [ -n "$_orig_ss_pid" ] && [ "$_now_ss_pid" = "$_orig_ss_pid" ]; then
      reset_bootloop_guard
      log_msg "[BOOT_OK] $(date '+%Y-%m-%d %H:%M:%S') Late-load 25s health check passed (system_server pid: $_now_ss_pid); bootloop guard reset"
    else
      rm -f "$CONF_DIR/.lateload_guard_pending" 2>/dev/null
      _late_fail_count=$(cat "$CONF_DIR/.boot_fail_count" 2>/dev/null || echo "0")
      case "$_late_fail_count" in ''|*[!0-9]*) _late_fail_count=0 ;; esac
      _late_fail_count=$((_late_fail_count + 1))
      echo "$_late_fail_count" > "$CONF_DIR/.boot_fail_count"
      log_msg "[BOOT_LATELOAD_FAIL] $(date '+%Y-%m-%d %H:%M:%S') Late-load 25s health check failed (previous pid: ${_orig_ss_pid:-none}, current: ${_now_ss_pid:-none})"
      if [ "$_late_fail_count" -ge 2 ]; then
        echo "$BOOT_ID" > "$CONF_DIR/.bypass_boot_id"
      fi
    fi
  ) </dev/null >/dev/null 2>&1 &
fi
