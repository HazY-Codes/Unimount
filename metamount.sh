#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/system/bin:/vendor/bin:$PATH"

# Discover KSU/APatch/Magisk busybox for resilient unmount/setsid/awk/nsenter fallbacks independent of /system/bin
_UNIMOUNT_BB=""
for _cand_bb in /data/adb/ksu/bin/busybox /data/adb/ap/bin/busybox /data/adb/magisk/busybox; do
  if [ -x "$_cand_bb" ]; then
    _UNIMOUNT_BB="$_cand_bb"
    break
  fi
done

have_nsenter() {
  command -v nsenter >/dev/null 2>&1 && return 0
  [ -n "$_UNIMOUNT_BB" ] && "$_UNIMOUNT_BB" nsenter --help >/dev/null 2>&1 && return 0
  return 1
}

nsenter_exec() {
  if command -v nsenter >/dev/null 2>&1; then
    nsenter "$@"
  elif [ -n "$_UNIMOUNT_BB" ]; then
    "$_UNIMOUNT_BB" nsenter "$@"
  else
    return 1
  fi
}

# Enforce execution inside PID 1 (init) global mount namespace for ephemeral/late-load and terminal invocations
if [ "${_UNIMOUNT_NSENTERED:-0}" != "1" ] && [ -r /proc/1/ns/mnt ] && [ -r /proc/self/ns/mnt ]; then
  _self_ns=$(readlink /proc/self/ns/mnt 2>/dev/null || echo "")
  _init_ns=$(readlink /proc/1/ns/mnt 2>/dev/null || echo "")
  if [ -n "$_self_ns" ] && [ -n "$_init_ns" ] && [ "$_self_ns" != "$_init_ns" ] && have_nsenter; then
    _UNIMOUNT_NSENTERED=1 exec nsenter_exec -t 1 -m -- /system/bin/sh "$0" "$@"
  fi
fi

VERSION="v2.7.2"
case "$0" in
  */*) MODDIR=${0%/*} ;;
  *) MODDIR=. ;;
esac
MODDIR=$(CDPATH= cd -- "$MODDIR" 2>/dev/null && pwd) || MODDIR="/data/adb/modules/unimount"
CONF_DIR="/data/adb/unimount"
LOG_FILE="$CONF_DIR/mount.log"
SR_HISTORY="$CONF_DIR/soft_reboot.history"
MIRROR_ROOT="$CONF_DIR/mirror"
OVSTAGE_ROOT="$MIRROR_ROOT/ovstage"
MODULES_DIR="/data/adb/modules"
ACTIVE_MOUNTS="$CONF_DIR/active_mounts.list"
DEV_LEDGER="/dev/unimount_active_mounts"
CONFLICTS_FILE="$CONF_DIR/conflicts.list"
DEV_CONFLICTS="/dev/unimount_conflicts"
LOCK_DIR="$CONF_DIR/.lock"
SR_LOCK_DIR="$CONF_DIR/.soft_reboot.lock"
ACTION_MODE="${1:-mount}"
LARGE_FILE_BYTES=262144

ELIGIBLE_TREES="$CONF_DIR/.mirror_trees.tmp"
ORDERED_MODS="$CONF_DIR/.mirror_ordered_mods.tmp"
CAND_ANCS="$CONF_DIR/.mirror_cand_ancs.tmp"
SEEN_ANCS="$CONF_DIR/.mirror_seen_ancs.tmp"
FINAL_ANCS="$CONF_DIR/.mirror_final_ancs.tmp"
TOUCHED_DIRS="$CONF_DIR/.mirror_touched_dirs.tmp"
OPAQUE_DIRS="$CONF_DIR/.mirror_opaque_dirs.tmp"
WHITEOUT_PATHS="$CONF_DIR/.mirror_whiteouts.tmp"
CLAIMED_PATHS="$CONF_DIR/.mirror_claimed.tmp"
INNER_BINDS="$CONF_DIR/.mirror_inner_binds.tmp"
MIRRORED_ANCS="$CONF_DIR/.mirrored_ancs.tmp"
FALLBACKS_FILE="$CONF_DIR/.mirror_fallbacks.tmp"

if ! command -v awk >/dev/null 2>&1 && [ -n "$_UNIMOUNT_BB" ]; then
  awk() { "$_UNIMOUNT_BB" awk "$@"; }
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
  --unmount-all|unmount|unmount-all|--soft-reboot|soft-reboot|--sync-ns|sync-ns|--preflight|preflight) ;;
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

if [ "$ACTION_MODE" != "--preflight" ] && [ "$ACTION_MODE" != "preflight" ]; then
  mkdir -p "$CONF_DIR" "$MIRROR_ROOT/merged" "$OVSTAGE_ROOT"
fi

log_msg() {
  printf '%s\n' "$1" >> "$LOG_FILE"
}

log_verbose() {
  [ "$LOG_VERBOSE" = "1" ] && printf '%s\n' "$1" >> "$LOG_FILE"
}

append_sr_history() {
  _sr_line="$1"
  [ -n "$_sr_line" ] || return 0
  printf '%s\n' "$_sr_line" >> "$SR_HISTORY" 2>/dev/null || return 0
  _srh_tmp="$CONF_DIR/.sr_hist.$$.tmp"
  if tail -n 20 "$SR_HISTORY" > "$_srh_tmp" 2>/dev/null; then
    mv -f "$_srh_tmp" "$SR_HISTORY" 2>/dev/null || rm -f "$_srh_tmp" 2>/dev/null
  else
    rm -f "$_srh_tmp" 2>/dev/null
  fi
}

if ! command -v awk >/dev/null 2>&1; then
  log_msg "[ERROR] awk is unavailable (no system awk or busybox); aborting to prevent silent mount/nosuid failures."
  echo "UniMount $VERSION: ERROR - awk is unavailable (no system awk or busybox)." >&2
  exit 1
fi

write_lock_pid() {
  echo "$$" > "$LOCK_DIR/.pid.$$" 2>/dev/null && mv -f "$LOCK_DIR/.pid.$$" "$LOCK_DIR/pid" 2>/dev/null
}

# Atomic PID lock directory with atomic PID write and race-free stale-lock reclamation
acquire_lock() {
  if mkdir "$LOCK_DIR" 2>/dev/null; then
    if write_lock_pid; then
      return 0
    fi
    rm -rf "$LOCK_DIR" 2>/dev/null
    return 1
  fi

  _old_pid=$(cat "$LOCK_DIR/pid" 2>/dev/null)
  case "$_old_pid" in
    ''|0|*[!0-9]*)
      # Unconditional bounded wait so a contender writing its atomic PID file is never raced
      sleep 1
      _old_pid=$(cat "$LOCK_DIR/pid" 2>/dev/null)
      ;;
  esac

  case "$_old_pid" in
    ''|0|*[!0-9]*) ;;
    *)
      if kill -0 "$_old_pid" 2>/dev/null; then
        return 1
      fi
      ;;
  esac

  # Atomically rename stale lock dir so only one contender can reclaim it
  _stale_dir="$CONF_DIR/.lock.stale.$$"
  if mv "$LOCK_DIR" "$_stale_dir" 2>/dev/null; then
    rm -rf "$_stale_dir" 2>/dev/null
    if mkdir "$LOCK_DIR" 2>/dev/null; then
      if write_lock_pid; then
        return 0
      fi
      rm -rf "$LOCK_DIR" 2>/dev/null
    fi
  fi
  return 1
}

acquire_lock_wait() {
  _max_wait_s="${1:-10}"
  _waited=0
  while ! acquire_lock; do
    if [ "$_waited" -ge "$_max_wait_s" ]; then
      return 1
    fi
    sleep 1
    _waited=$((_waited + 1))
  done
  return 0
}

write_sr_lock_pid() {
  echo "$$" > "$SR_LOCK_DIR/.pid.$$" 2>/dev/null && mv -f "$SR_LOCK_DIR/.pid.$$" "$SR_LOCK_DIR/pid" 2>/dev/null
}

acquire_sr_lock() {
  if mkdir "$SR_LOCK_DIR" 2>/dev/null; then
    if write_sr_lock_pid; then
      return 0
    fi
    rm -rf "$SR_LOCK_DIR" 2>/dev/null
    return 1
  fi

  _sr_old_pid=$(cat "$SR_LOCK_DIR/pid" 2>/dev/null)
  case "$_sr_old_pid" in
    ''|0|*[!0-9]*)
      sleep 1
      _sr_old_pid=$(cat "$SR_LOCK_DIR/pid" 2>/dev/null)
      ;;
  esac

  case "$_sr_old_pid" in
    ''|0|*[!0-9]*) ;;
    *)
      if kill -0 "$_sr_old_pid" 2>/dev/null; then
        return 1
      fi
      ;;
  esac

  _sr_stale_dir="$CONF_DIR/.soft_reboot.lock.stale.$$"
  if mv "$SR_LOCK_DIR" "$_sr_stale_dir" 2>/dev/null; then
    rm -rf "$_sr_stale_dir" 2>/dev/null
    if mkdir "$SR_LOCK_DIR" 2>/dev/null; then
      if write_sr_lock_pid; then
        return 0
      fi
      rm -rf "$SR_LOCK_DIR" 2>/dev/null
    fi
  fi
  return 1
}

_UNIMOUNT_LOCK_EXTERNAL=0
if [ -n "${_UNIMOUNT_PREFLIGHT_LOCK:-}" ]; then
  _held_pid=$(cat "$LOCK_DIR/pid" 2>/dev/null || echo "")
  if [ "$_held_pid" = "$_UNIMOUNT_PREFLIGHT_LOCK" ] && kill -0 "$_held_pid" 2>/dev/null; then
    _UNIMOUNT_LOCK_EXTERNAL=1
  fi
fi

if [ "$_UNIMOUNT_LOCK_EXTERNAL" != "1" ]; then
  case "$ACTION_MODE" in
    --preflight|preflight) ;;
    --unmount-all|unmount|unmount-all)
      if ! acquire_lock_wait 15; then
        log_msg "[WARN_LOCK] Timed out waiting 15s for lock during --unmount-all; proceeding with emergency teardown."
      fi
      ;;
    --soft-reboot|soft-reboot)
      if ! acquire_lock_wait 15; then
        log_msg "[SKIP] Concurrent metamount.sh execution still holds lock after 15s; aborting --soft-reboot."
        echo "UniMount $VERSION: Concurrent operation holds lock; retry soft reboot." >&2
        exit 1
      fi
      ;;
    --sync-ns|sync-ns)
      if ! acquire_lock_wait 10; then
        log_msg "[SKIP] Concurrent metamount.sh execution still holds lock after 10s (--sync-ns)."
        exit 1
      fi
      ;;
    *)
      if ! acquire_lock_wait 12; then
        log_msg "[SKIP] Concurrent metamount.sh execution already in progress after 12s wait."
        exit 0
      fi
      ;;
  esac
fi

cleanup_runtime() {
  if [ "$ACTION_MODE" = "--preflight" ] || [ "$ACTION_MODE" = "preflight" ]; then
    return 0
  fi
  if [ "$(cat "$LOCK_DIR/pid" 2>/dev/null)" = "$$" ]; then
    rm -rf "$LOCK_DIR" 2>/dev/null
  fi
  if [ "${_UNIMOUNT_SR_LOCK_HANDED_OFF:-0}" != "1" ] && [ "$(cat "$SR_LOCK_DIR/pid" 2>/dev/null)" = "$$" ]; then
    rm -rf "$SR_LOCK_DIR" 2>/dev/null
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
    _dl_tmp="${DEV_LEDGER}.$$.tmp"
    if cp -f "$ACTIVE_MOUNTS" "$_dl_tmp" 2>/dev/null && chmod 0600 "$_dl_tmp" 2>/dev/null; then
      mv -f "$_dl_tmp" "$DEV_LEDGER" 2>/dev/null || rm -f "$_dl_tmp" 2>/dev/null
    else
      rm -f "$_dl_tmp" 2>/dev/null
    fi
  fi
  if [ -w /dev ] || [ -w "$DEV_CONFLICTS" ]; then
    _dc_tmp="${DEV_CONFLICTS}.$$.tmp"
    if cp -f "$CONFLICTS_FILE" "$_dc_tmp" 2>/dev/null && chmod 0600 "$_dc_tmp" 2>/dev/null; then
      mv -f "$_dc_tmp" "$DEV_CONFLICTS" 2>/dev/null || rm -f "$_dc_tmp" 2>/dev/null
    else
      rm -f "$_dc_tmp" 2>/dev/null
    fi
  fi
}

reset_bootloop_guard() {
  echo "0" > "$CONF_DIR/.boot_fail_count"
  echo "$BOOT_ID" > "$CONF_DIR/.last_good_boot_id"
  rm -f "$CONF_DIR/.bypass_boot_id" "$CONF_DIR/.lateload_guard_pending"
}

# Safe KEY=VALUE config parser (handles missing trailing newline, quotes, and inline comments; never executes shell code)
load_config() {
  MOUNT_BACKEND="auto"
  MOUNT_MODE="auto"
  SELINUX_MIRROR="1"
  LOG_VERBOSE="1"
  BOOTLOOP_GUARD="1"
  PROTECT_CRITICAL_PATHS="1"
  _LEGACY_DIR_MIRROR="1"

  [ -r "$CONF_DIR/config.conf" ] || return 0
  while IFS='=' read -r _k _v || [ -n "$_k" ]; do
    _k=${_k%%#*}
    _k=$(printf '%s' "$_k" | tr -d ' \t\r')
    [ -n "$_k" ] || continue
    _v=${_v%%#*}
    _v=$(printf '%s' "$_v" | tr -d " \t\r\"'")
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
        # Legacy compatibility for pre-v2.6.4 configs: DIR_MIRROR_INJECT=0 maps to file_bind_only
        [ "$_v" = "0" ] && _LEGACY_DIR_MIRROR="0" || _LEGACY_DIR_MIRROR="1" ;;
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

  if [ "$BOOT_COMPLETED" = "1" ] || [ "${KSU_LATE_LOAD:-0}" = "1" ]; then
    ROOT_ENV="$_prov (late-load)"
  else
    ROOT_ENV="$_prov (early-boot)"
  fi
}

resolve_effective_backend() {
  if [ "${_LEGACY_DIR_MIRROR:-1}" != "1" ] || [ "$MOUNT_BACKEND" = "file_bind_only" ]; then
    EFFECTIVE_BACKEND="file_bind_only"
  elif [ "$MOUNT_BACKEND" = "auto" ]; then
    if grep -Eq '(^|[[:space:]])overlay$' /proc/filesystems 2>/dev/null; then
      # Tmpfs-staged read-only OverlayFS preserves stock erofs non-nosuid inodes, xattrs, and *_exec SELinux transitions across soft reboots
      EFFECTIVE_BACKEND="overlayfs"
    else
      EFFECTIVE_BACKEND="mirror_bind"
    fi
  else
    EFFECTIVE_BACKEND="$MOUNT_BACKEND"
  fi
}

# Unified /proc/self/mountinfo (preferred) and /proc/mounts reader
# Emits "<source_or_root>\034<mountpoint>" with kernel octal escapes decoded
read_mount_table() {
  if [ -r /proc/self/mountinfo ]; then
    awk '
      {
        src = $4; mp = $5; fst = ""; msrc = ""; opts = ""
        for (i = 6; i <= NF; i++) {
          if ($i == "-") { fst = $(i + 1); msrc = $(i + 2); opts = $(i + 3); break }
        }
        gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\134/, "\\", mp)
        if (fst == "overlay" && opts ~ /\/unimount\/mirror\/ovstage/) {
          src = "overlay:" opts
        } else if (fst == "tmpfs" && (msrc == "unimount_tmpfs" || msrc == "unimount_ovstage")) {
          src = msrc
        }
        print src "\034" mp
      }
    ' /proc/self/mountinfo 2>/dev/null
  else
    awk '
      {
        src = $1; mp = $2
        gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\134/, "\\", mp)
        print src "\034" mp
      }
    ' /proc/mounts 2>/dev/null
  fi
}

is_target_mounted() {
  _tgt="$1"
  read_mount_table | _U_ARG="$_tgt" awk -F'\034' '$2 == ENVIRON["_U_ARG"] { found=1; exit } END { exit !found }'
}

target_has_nosuid() {
  _ns_tgt="$1"
  [ -r /proc/self/mountinfo ] || return 1
  _U_ARG="$_ns_tgt" awk '
    BEGIN { tgt = ENVIRON["_U_ARG"] }
    {
      mp = $5
      gsub(/\\040/, " ", mp); gsub(/\\011/, "\t", mp); gsub(/\\134/, "\\", mp)
      if (mp == tgt || mp == "/" || substr(tgt, 1, length(mp) + 1) == mp "/") {
        if (length(mp) >= best_len) {
          best_len = length(mp)
          best_opts = $6
        }
      }
    }
    END {
      if (best_len > 0 && ("," best_opts ",") ~ /,nosuid,/) exit 0
      exit 1
    }
  ' /proc/self/mountinfo 2>/dev/null
}

is_target_mounted_in_pid() {
  _chk_pid="$1"
  _chk_tgt="$2"
  [ -r "/proc/$_chk_pid/mountinfo" ] || return 1
  _U_ARG="$_chk_tgt" awk '
    BEGIN { tgt = ENVIRON["_U_ARG"] }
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
  _U_ARG="$_l_pfx" awk '
    BEGIN { pfx = ENVIRON["_U_ARG"] }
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
  have_nsenter || return 0
  _init_ns=$(readlink /proc/1/ns/mnt 2>/dev/null || echo "")
  _seen_ns="|${_init_ns}|"

  for _pname in zygote64 zygote system_server; do
    for _pid in $(pidof "$_pname" 2>/dev/null); do
      [ -r "/proc/$_pid/ns/mnt" ] || continue
      _p_ns=$(readlink "/proc/$_pid/ns/mnt" 2>/dev/null || echo "")
      [ -n "$_p_ns" ] || continue
      case "$_seen_ns" in *"|$_p_ns|"*) continue ;; esac
      _seen_ns="${_seen_ns}${_p_ns}|"

      # Lazy-detach top-level target first so live processes never observe exposed 0-byte mirror stubs
      if is_target_mounted_in_pid "$_pid" "$_dt_tgt"; then
        nsenter_exec -t "$_pid" -m -- umount -l "$_dt_tgt" 2>/dev/null || nsenter_exec -t "$_pid" -m -- umount "$_dt_tgt" 2>/dev/null || true
      fi
      list_mounts_under_prefix_in_pid "$_pid" "$_dt_tgt" | while IFS= read -r _sub_mp; do
        [ -n "$_sub_mp" ] || continue
        nsenter_exec -t "$_pid" -m -- umount -l "$_sub_mp" 2>/dev/null || nsenter_exec -t "$_pid" -m -- umount "$_sub_mp" 2>/dev/null || true
      done
    done
  done
}

sync_mounts_to_live_namespaces() {
  [ "$BOOT_COMPLETED" = "1" ] || [ "${KSU_LATE_LOAD:-0}" = "1" ] || return 0
  have_nsenter || return 0
  _sync_ledger=""
  if [ -s "$ACTIVE_MOUNTS" ]; then
    _sync_ledger="$ACTIVE_MOUNTS"
  elif [ -s "$DEV_LEDGER" ]; then
    _sync_ledger="$DEV_LEDGER"
  else
    return 0
  fi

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
        if [ -z "$_a_type" ]; then
          case "$_a_src" in
            "$MIRROR_ROOT"/*) _a_type="DIR_MIRROR" ;;
            overlay:*) _a_type="OVERLAYFS" ;;
            *) _a_type="FILE_BIND" ;;
          esac
        fi

        if ! is_target_mounted_in_pid "$_pid" "$_a_dst"; then
          case "$_a_type" in
            OVERLAYFS)
              _ov_l="${_a_src#"overlay:"}"
              _ov_stage_dir="${_ov_l%%:*}"
              if [ -n "$_ov_stage_dir" ] && nsenter_exec -t "$_pid" -m -- test ! -d "$_ov_stage_dir" 2>/dev/null; then
                log_msg "[WARN_NS_SYNC] ovstage $_ov_stage_dir not visible in $_pname (pid $_pid) namespace"
              fi
              nsenter_exec -t "$_pid" -m -- mount -t overlay overlay -o "ro,lowerdir=$_ov_l" "$_a_dst" 2>/dev/null || true
              ;;
            DIR_MIRROR|TMPFS_MIRROR)
              _need_inner_sync=0
              if nsenter_exec -t "$_pid" -m -- mount -o rbind "$_a_src" "$_a_dst" 2>/dev/null || \
                 nsenter_exec -t "$_pid" -m -- mount --rbind "$_a_src" "$_a_dst" 2>/dev/null; then
                nsenter_exec -t "$_pid" -m -- mount -o remount,ro,bind "$_a_dst" 2>/dev/null || true
                _first_sub=$(list_mounts_under_prefix "$_a_src" | _U_ARG="${_a_src%/}" awk '$0 != ENVIRON["_U_ARG"] { print; exit }')
                if [ -n "$_first_sub" ]; then
                  _first_sub_dst="${_first_sub#"$MIRROR_ROOT/merged"}"
                  if [ -n "$_first_sub_dst" ] && [ "$_first_sub_dst" != "$_first_sub" ] && ! is_target_mounted_in_pid "$_pid" "$_first_sub_dst"; then
                    _need_inner_sync=1
                  fi
                fi
              else
                nsenter_exec -t "$_pid" -m -- mount -o bind "$_a_src" "$_a_dst" 2>/dev/null || true
                nsenter_exec -t "$_pid" -m -- mount -o remount,ro,bind "$_a_dst" 2>/dev/null || true
                _need_inner_sync=1
              fi
              if [ "$_need_inner_sync" = "1" ]; then
                list_mounts_under_prefix "$_a_src" | awk '{ print length($0) "\t" $0 }' | sort -n | cut -f2- | while IFS= read -r _sub_m; do
                  [ -n "$_sub_m" ] && [ "$_sub_m" != "$_a_src" ] || continue
                  _sub_dst="${_sub_m#"$MIRROR_ROOT/merged"}"
                  if [ -n "$_sub_dst" ] && [ "$_sub_dst" != "$_sub_m" ] && ! is_target_mounted_in_pid "$_pid" "$_sub_dst"; then
                    nsenter_exec -t "$_pid" -m -- mount -o bind "$_sub_m" "$_sub_dst" 2>/dev/null || true
                    nsenter_exec -t "$_pid" -m -- mount -o remount,ro,bind "$_sub_dst" 2>/dev/null || true
                  fi
                done
              fi
              ;;
            *)
              nsenter_exec -t "$_pid" -m -- mount -o bind "$_a_src" "$_a_dst" 2>/dev/null || true
              nsenter_exec -t "$_pid" -m -- mount -o remount,ro,bind "$_a_dst" 2>/dev/null || true
              ;;
          esac
          if is_target_mounted_in_pid "$_pid" "$_a_dst"; then
            _synced_count=$((_synced_count + 1))
          fi
        fi
      done < "$_sync_ledger"

      if [ "$_synced_count" -gt 0 ]; then
        log_msg "[NS_SYNC] Propagated $_synced_count mount(s) into live $_pname (pid $_pid) mount namespace"
      fi
    done
  done
}

list_mounts_under_prefix() {
  _pfx="${1%/}"
  read_mount_table | _U_ARG="$_pfx" awk -F'\034' '
    BEGIN { pfx = ENVIRON["_U_ARG"] }
    $2 == pfx || substr($2, 1, length(pfx) + 1) == pfx "/" {
      print length($2) "\t" $2
    }
  ' | sort -rn | cut -f2-
}

list_active_mirror_targets() {
  _m_pfx="${MIRROR_ROOT%/}"
  read_mount_table | _U_ARG="$_m_pfx" awk -F'\034' '
    BEGIN { mpfx = ENVIRON["_U_ARG"] }
    $1 ~ /\/unimount\/mirror\/(merged|ovstage)/ || $1 ~ /^unimount_(tmpfs|ovstage)$/ {
      if ($2 != mpfx && substr($2, 1, length(mpfx) + 1) != mpfx "/") {
        print length($2) "\t" $2
      }
    }
  ' | sort -rn | cut -f2-
}

umount_one() {
  umount "$1" 2>/dev/null && return 0
  if [ -n "$_UNIMOUNT_BB" ]; then
    "$_UNIMOUNT_BB" umount "$1" 2>/dev/null && return 0
  fi
  umount -l "$1" 2>>"$LOG_FILE" && return 0
  if [ -n "$_UNIMOUNT_BB" ]; then
    "$_UNIMOUNT_BB" umount -l "$1" 2>>"$LOG_FILE" && return 0
  fi
  return 1
}

umount_under_prefix() {
  list_mounts_under_prefix "$1" | while IFS= read -r _mp; do
    [ -n "$_mp" ] || continue
    umount_one "$_mp"
  done
}

# Atomically detach a mirror/overlay target top-down so 0-byte stubs are NEVER exposed on live /system/bin
detach_mirror_target() {
  _dm_tgt="$1"
  [ -n "$_dm_tgt" ] || return 1
  if is_target_mounted "$_dm_tgt"; then
    if ! umount "$_dm_tgt" 2>/dev/null; then
      if [ -n "$_UNIMOUNT_BB" ]; then
        "$_UNIMOUNT_BB" umount "$_dm_tgt" 2>/dev/null || "$_UNIMOUNT_BB" umount -l "$_dm_tgt" 2>>"$LOG_FILE" || umount -l "$_dm_tgt" 2>>"$LOG_FILE"
      else
        umount -l "$_dm_tgt" 2>>"$LOG_FILE"
      fi
    fi
  fi
  if ! is_target_mounted "$_dm_tgt"; then
    umount_under_prefix "$_dm_tgt"
    return 0
  fi
  return 1
}

count_ledger_type() {
  _type="$1"
  [ -s "$ACTIVE_MOUNTS" ] || { echo 0; return; }
  _U_ARG="$_type" awk -F'|' '$4 == ENVIRON["_U_ARG"] { c++ } END { print c + 0 }' "$ACTIVE_MOUNTS" 2>/dev/null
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
        if [ "$_was_mounted" = "1" ]; then
          if detach_mirror_target "$_u_dst"; then
            _detached_mirrors=$((_detached_mirrors + 1))
            log_msg "[EMERGENCY_UNMOUNT] ${_u_mod:-unknown} -> $_u_dst ($_u_type)"
          else
            _failed=$((_failed + 1))
            log_msg "[WARN_UNMOUNT] Failed to detach mirror $_u_dst"
          fi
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
    detach_mirror_target "$_m_tgt" || true
    detach_target_from_live_namespaces "$_m_tgt"
  done

  umount_under_prefix "$MIRROR_ROOT"

  if [ -z "$(list_mounts_under_prefix "$MIRROR_ROOT")" ]; then
    rm -rf "$MIRROR_ROOT/merged" "$OVSTAGE_ROOT" 2>/dev/null
    mkdir -p "$MIRROR_ROOT/merged" "$OVSTAGE_ROOT"
  else
    log_msg "[WARN_MIRROR] Active mounts remain under $MIRROR_ROOT after unmount; skipped rm -rf."
  fi

  : > "$ACTIVE_MOUNTS"
  : > "$CONFLICTS_FILE"
  rm -f "$CONF_DIR/.soft_reboot_needed" 2>/dev/null
  sync_ledgers

  log_msg "[EMERGENCY_UNMOUNT] $(date '+%Y-%m-%d %H:%M:%S') Detached $_detached_binds FILE_BIND and $_detached_mirrors mirror/overlay mount(s) (failed: $_failed)"
  echo "UniMount $VERSION: Detached $_detached_binds file bind(s) and $_detached_mirrors mirror/overlay mount(s) (failed: $_failed)."
  exit 0
}

soft_reboot_userspace() {
  if ! acquire_sr_lock; then
    log_msg "[SKIP] Soft reboot or recovery watchdog already in progress; aborting duplicate --soft-reboot."
    echo "UniMount $VERSION: Soft reboot already in progress." >&2
    exit 1
  fi

  load_config
  BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo "unknown")
  SELINUX_STATE=$(getenforce 2>/dev/null || echo "Enforcing")

  # Pre-flight safety guard: keep .lock and .soft_reboot.lock held while reconciling /system/bin off nosuid and building watchdog
  if target_has_nosuid "/system/bin/app_process64" || target_has_nosuid "/system/bin"; then
    log_msg "[SOFT_REBOOT_PREFLIGHT] Detected nosuid mount on /system/bin; reconciling mounts to non-nosuid backend before restarting zygote..."
    _UNIMOUNT_KEEP_LOG=1 _UNIMOUNT_PREFLIGHT_LOCK="$$" sh "$MODDIR/metamount.sh" >/dev/null 2>&1 || true
    if target_has_nosuid "/system/bin/app_process64" || target_has_nosuid "/system/bin"; then
      log_msg "[SOFT_REBOOT_ABORT] /system/bin still carries nosuid under $SELINUX_STATE; detaching /system/bin mirror to prevent userspace hang!"
      detach_mirror_target "/system/bin" || true
      detach_target_from_live_namespaces "/system/bin"
      if [ -s "$ACTIVE_MOUNTS" ]; then
        _sr_tmp="$CONF_DIR/.active_mounts.tmp"
        awk -F'|' '$2 != "/system/bin" && substr($2, 1, 12) != "/system/bin/"' "$ACTIVE_MOUNTS" > "$_sr_tmp" 2>/dev/null && mv -f "$_sr_tmp" "$ACTIVE_MOUNTS"
        sync_ledgers
      fi
    fi
  fi

  _zyg_bin="/system/bin/app_process64"
  [ -e "$_zyg_bin" ] || _zyg_bin="/system/bin/app_process"
  if [ ! -s "$_zyg_bin" ] || [ ! -x "$_zyg_bin" ]; then
    _abort_msg="[SOFT_REBOOT_ABORT] $(date '+%Y-%m-%d %H:%M:%S') $_zyg_bin is missing or non-executable; refusing soft reboot to prevent freeze."
    log_msg "$_abort_msg"
    append_sr_history "$_abort_msg"
    echo "UniMount $VERSION: Aborted soft reboot ($_zyg_bin is not executable)."
    exit 1
  fi
  if [ "$SELINUX_STATE" = "Enforcing" ] && target_has_nosuid "$_zyg_bin"; then
    _abort_msg="[SOFT_REBOOT_ABORT] $(date '+%Y-%m-%d %H:%M:%S') $_zyg_bin is backed by a nosuid mount under SELinux Enforcing; refusing soft reboot."
    log_msg "$_abort_msg"
    append_sr_history "$_abort_msg"
    echo "UniMount $VERSION: Aborted soft reboot ($_zyg_bin is on a nosuid mount)."
    exit 1
  fi

  set -- $(pidof system_server 2>/dev/null)
  _pre_ss_pid="$1"
  echo "0" > "$CONF_DIR/.soft_reboot_needed"
  log_msg "[SOFT_REBOOT] $(date '+%Y-%m-%d %H:%M:%S') Scheduling root-cgroup-detached userspace soft reboot with 60s auto-recovery watchdog (prev system_server: ${_pre_ss_pid:-none})..."

  # Write PID-scoped detached watchdog script to /dev (RAM) while locks are held, then hand off .soft_reboot.lock to watchdog
  _wd_script="/dev/.unimount_soft_reboot_wd_$$.sh"
  cat <<EOF > "$_wd_script"
#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/system/bin:/vendor/bin:\$PATH"
_sr_wd_cleanup() {
  rm -f "$_wd_script" 2>/dev/null
  if [ "\$(cat "$SR_LOCK_DIR/pid" 2>/dev/null)" = "\$\$" ]; then
    rm -rf "$SR_LOCK_DIR" 2>/dev/null
  fi
}
_sr_hist_append() {
  printf '%s\n' "\$1" >> "$SR_HISTORY" 2>/dev/null || return 0
  _sht="$CONF_DIR/.sr_hist.\$\$.tmp"
  if tail -n 20 "$SR_HISTORY" > "\$_sht" 2>/dev/null; then
    mv -f "\$_sht" "$SR_HISTORY" 2>/dev/null || rm -f "\$_sht" 2>/dev/null
  else
    rm -f "\$_sht" 2>/dev/null
  fi
}
trap '' HUP INT TERM
trap '_sr_wd_cleanup' EXIT

# Escape Zygote app cgroup immediately so ActivityManager/libprocessgroup never SIGKILLs this supervisor
for _cg in /sys/fs/cgroup/cgroup.procs /dev/cgroup/cgroup.procs /acct/cgroup.procs; do
  [ -w "\$_cg" ] && echo "\$\$" > "\$_cg" 2>/dev/null || true
done

# Watchdog child owns .soft_reboot.lock/pid exclusively (no parent async overwrite race)
if [ -d "$SR_LOCK_DIR" ] || mkdir -p "$SR_LOCK_DIR" 2>/dev/null; then
  echo "\$\$" > "$SR_LOCK_DIR/.pid.\$\$" 2>/dev/null && mv -f "$SR_LOCK_DIR/.pid.\$\$" "$SR_LOCK_DIR/pid" 2>/dev/null || true
fi

_sr_t0=\$(date +%s 2>/dev/null || echo 0)

# Give WebUI bridge 1s to receive clean completion before Zygote restarts apps (ctl.restart preserves foldable displays)
sleep 1
setprop ctl.restart zygote 2>/dev/null || killall zygote zygote64 2>/dev/null || true

_pre_pid="${_pre_ss_pid}"
_elapsed=0
_max_wait=60
_hard_cap=72
_new_ss_pid=""
_stable_ticks=0
_crash_count=0
_last_seen_pid=""

while [ "\$_elapsed" -lt "\$_max_wait" ]; do
  sleep 3
  _elapsed=\$((_elapsed + 3))
  set -- \$(pidof system_server 2>/dev/null)
  _cur_pid="\$1"
  if [ -n "\$_cur_pid" ] && [ "\$_cur_pid" != "\$_pre_pid" ]; then
    if [ "\$_cur_pid" = "\$_last_seen_pid" ]; then
      _stable_ticks=\$((_stable_ticks + 1))
      if [ "\$_stable_ticks" -ge 4 ]; then
        _new_ss_pid="\$_cur_pid"
        break
      fi
    else
      [ -n "\$_last_seen_pid" ] && _crash_count=\$((_crash_count + 1))
      _last_seen_pid="\$_cur_pid"
      _stable_ticks=1
    fi
    if [ "\$_elapsed" -ge "\$_max_wait" ] && [ "\$_max_wait" -lt "\$_hard_cap" ] && pidof zygote64 zygote >/dev/null 2>&1; then
      _max_wait="\$_hard_cap"
    fi
  else
    if [ -n "\$_last_seen_pid" ]; then
      _crash_count=\$((_crash_count + 1))
      _last_seen_pid=""
    fi
    _stable_ticks=0
  fi
  if [ "\$_crash_count" -ge 2 ]; then
    break
  fi
done

if [ -n "\$_new_ss_pid" ] && [ "\$_crash_count" -lt 2 ]; then
  # Wait passively for bootanim to finish and system_server to naturally assert sys.boot_completed=1
  _ba_wait=0
  _ba_state=\$(getprop init.svc.bootanim 2>/dev/null || echo "")
  while [ "\$_ba_state" = "running" ] && [ "\$_ba_wait" -lt 12 ]; do
    sleep 1
    _ba_wait=\$((_ba_wait + 1))
    _ba_state=\$(getprop init.svc.bootanim 2>/dev/null || echo "")
  done
  _bc_wait=0
  while [ "\$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "\$_bc_wait" -lt 15 ]; do
    sleep 1
    _bc_wait=\$((_bc_wait + 1))
  done
  if [ "\$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; then
    setprop sys.boot_completed 1 2>/dev/null || true
  fi
  _init_mnt_ns=\$(readlink /proc/1/ns/mnt 2>/dev/null || echo "")
  _ss_mnt_ns=\$(readlink "/proc/\$_new_ss_pid/ns/mnt" 2>/dev/null || echo "")
  if [ -n "\$_init_mnt_ns" ] && [ -n "\$_ss_mnt_ns" ] && [ "\$_init_mnt_ns" != "\$_ss_mnt_ns" ]; then
    sh "$MODDIR/metamount.sh" --sync-ns >/dev/null 2>&1 || true
  fi
  _ns_mounts=0
  if [ -r "/proc/\$_new_ss_pid/mountinfo" ]; then
    _ns_mounts=\$(awk -v ledger="$ACTIVE_MOUNTS" '
      BEGIN {
        if (ledger != "") {
          while ((getline l < ledger) > 0) {
            split(l, a, "|")
            if (a[2] != "") tracked[a[2]] = 1
          }
          close(ledger)
        }
      }
      {
        root = \$4; mp = \$5; fst = ""; msrc = ""; opts = ""
        for (i = 6; i <= NF; i++) {
          if (\$i == "-") { fst = \$(i + 1); msrc = \$(i + 2); opts = \$(i + 3); break }
        }
        if (mp ~ /\\/unimount\\/mirror\\// || mp ~ /^\\/data\\/adb\\//) next
        if ((mp in tracked) || root ~ /\\/unimount\\/mirror\\/(merged|ovstage)/ || (fst == "overlay" && opts ~ /\\/unimount\\/mirror\\/ovstage/) || (fst == "tmpfs" && msrc == "unimount_tmpfs")) {
          if (!seen[mp]++) c++
        }
      }
      END { print c + 0 }
    ' "/proc/\$_new_ss_pid/mountinfo" 2>/dev/null || echo 0)
  fi
  _post_pf="ok"
  _UNIMOUNT_PREFLIGHT_IGNORE_SR_PID="\$\$" sh "$MODDIR/metamount.sh" --preflight >/dev/null 2>&1 || _post_pf="warn"
  _sr_t1=\$(date +%s 2>/dev/null || echo 0)
  _sr_dur="\$_elapsed"
  if [ "\$_sr_t0" -gt 0 ] && [ "\$_sr_t1" -ge "\$_sr_t0" ]; then
    _sr_dur=\$((_sr_t1 - _sr_t0))
  fi
  echo "0" > "$CONF_DIR/.boot_fail_count"
  echo "$BOOT_ID" > "$CONF_DIR/.last_good_boot_id"
  rm -f "$CONF_DIR/.bypass_boot_id" "$CONF_DIR/.lateload_guard_pending" 2>/dev/null
  _ok_line="[SOFT_REBOOT_OK] \$(date '+%Y-%m-%d %H:%M:%S') Userspace soft reboot stabilized in \${_sr_dur}s (system_server: \$_new_ss_pid, bootanim: \${_ba_state:-n/a}, preflight: \$_post_pf, ns_mounts: \${_ns_mounts:-0})"
  printf '%s\n' "\$_ok_line" >> "$LOG_FILE"
  _sr_hist_append "\$_ok_line"
elif [ "$BOOTLOOP_GUARD" = "1" ]; then
  _rec_line="[SOFT_REBOOT_RECOVERY] \$(date '+%Y-%m-%d %H:%M:%S') Userspace failed to stabilize after soft reboot (crashes: \$_crash_count, elapsed: \${_elapsed}s); auto-detaching all UniMount mounts and restarting zygote!"
  printf '%s\n' "\$_rec_line" >> "$LOG_FILE"
  _sr_hist_append "\$_rec_line"
  echo "$BOOT_ID" > "$CONF_DIR/.bypass_boot_id"
  echo "2" > "$CONF_DIR/.boot_fail_count"
  rm -f "$CONF_DIR/.lateload_guard_pending" 2>/dev/null
  sh "$MODDIR/metamount.sh" --unmount-all >/dev/null 2>&1 || true
  setprop ctl.restart zygote 2>/dev/null || killall zygote zygote64 2>/dev/null || true
  sleep 3
  set -- \$(pidof zygote64 zygote 2>/dev/null)
  _rec_zpid="\$1"
  _rec_post="[SOFT_REBOOT_RECOVERY] \$(date '+%Y-%m-%d %H:%M:%S') Post-recovery zygote status: pid=\${_rec_zpid:-none}"
  printf '%s\n' "\$_rec_post" >> "$LOG_FILE"
  _sr_hist_append "\$_rec_post"
fi
_sr_wd_cleanup
EOF
  chmod 0700 "$_wd_script" 2>/dev/null

  _UNIMOUNT_SR_LOCK_HANDED_OFF=1
  cleanup_runtime

  if command -v setsid >/dev/null 2>&1; then
    setsid /system/bin/sh "$_wd_script" </dev/null >/dev/null 2>&1 &
  elif [ -n "$_UNIMOUNT_BB" ]; then
    "$_UNIMOUNT_BB" setsid /system/bin/sh "$_wd_script" </dev/null >/dev/null 2>&1 &
  else
    /system/bin/sh "$_wd_script" </dev/null >/dev/null 2>&1 &
  fi

  echo "UniMount $VERSION: Soft reboot scheduled (1s grace + 60s root-cgroup recovery watchdog)."
  exit 0
}

preflight_soft_reboot() {
  load_config
  _pf_se=$(getenforce 2>/dev/null || echo "Enforcing")
  _pf_bin="/system/bin/app_process64"
  [ -e "$_pf_bin" ] || _pf_bin="/system/bin/app_process"

  _pf_cg=0
  for _cg in /sys/fs/cgroup/cgroup.procs /dev/cgroup/cgroup.procs /acct/cgroup.procs; do
    if [ -w "$_cg" ]; then
      _pf_cg=1
      break
    fi
  done

  _pf_setsid=0
  if command -v setsid >/dev/null 2>&1 || \
     { [ -n "$_UNIMOUNT_BB" ] && { "$_UNIMOUNT_BB" --list 2>/dev/null | grep -Fxq setsid || "$_UNIMOUNT_BB" setsid --help >/dev/null 2>&1; }; }; then
    _pf_setsid=1
  fi

  if [ "$BOOTLOOP_GUARD" != "1" ]; then
    _pf_wd="guard off"
  elif [ "$_pf_cg" = "1" ] && [ "$_pf_setsid" = "1" ]; then
    _pf_wd="60s root-cgroup"
  elif [ "$_pf_cg" = "1" ]; then
    _pf_wd="60s root-cgroup (no setsid)"
  elif [ "$_pf_setsid" = "1" ]; then
    _pf_wd="60s detached"
  else
    _pf_wd="60s basic"
  fi

  _pf_nosuid=0
  if target_has_nosuid "$_pf_bin" || target_has_nosuid "/system/bin"; then
    _pf_nosuid=1
  fi

  _pf_blocker=""
  if [ ! -s "$_pf_bin" ] || [ ! -x "$_pf_bin" ]; then
    _pf_blocker="$_pf_bin is missing or non-executable"
  elif ! command -v setprop >/dev/null 2>&1; then
    _pf_blocker="setprop command unavailable"
  elif [ "$_pf_se" = "Enforcing" ] && [ "$_pf_nosuid" = "1" ]; then
    _pf_blocker="/system/bin carries nosuid under SELinux Enforcing"
  elif [ -d "$SR_LOCK_DIR" ]; then
    _pf_sr_pid=$(cat "$SR_LOCK_DIR/pid" 2>/dev/null)
    case "$_pf_sr_pid" in
      ''|0|*[!0-9]*) ;;
      *)
        if [ "$_pf_sr_pid" != "${_UNIMOUNT_PREFLIGHT_IGNORE_SR_PID:-}" ] && kill -0 "$_pf_sr_pid" 2>/dev/null; then
          _pf_blocker="soft reboot watchdog already active (pid $_pf_sr_pid)"
        fi
        ;;
    esac
  fi

  if [ -n "$_pf_blocker" ]; then
    echo "BLOCKED: $_pf_blocker | SELinux=$_pf_se | watchdog=$_pf_wd"
    exit 1
  fi

  if [ "$_pf_nosuid" = "1" ]; then
    echo "READY: $_pf_bin executable (nosuid tolerated under $_pf_se) | watchdog=$_pf_wd"
  else
    echo "READY: $_pf_bin executable | /system/bin non-nosuid | SELinux=$_pf_se | watchdog=$_pf_wd"
  fi
  exit 0
}

case "$ACTION_MODE" in
  --preflight|preflight)
    preflight_soft_reboot
    ;;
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
KSU_LATE_LOAD="${KSU_LATE_LOAD:-0}"
SELINUX_STATE=$(getenforce 2>/dev/null || echo "Enforcing")

if [ "$ACTION_MODE" = "--sync-ns" ] || [ "$ACTION_MODE" = "sync-ns" ]; then
  sync_mounts_to_live_namespaces
  exit 0
fi

detect_root_env
resolve_effective_backend

if [ "${_UNIMOUNT_KEEP_LOG:-0}" = "1" ] && [ -f "$LOG_FILE" ]; then
  printf '=== UniMount %s Run: %s ===\n' "$VERSION" "$(date '+%Y-%m-%d %H:%M:%S')" >> "$LOG_FILE"
else
  printf '=== UniMount %s Run: %s ===\n' "$VERSION" "$(date '+%Y-%m-%d %H:%M:%S')" > "$LOG_FILE"
fi
log_msg "[INFO] Backend: $MOUNT_BACKEND->$EFFECTIVE_BACKEND | Env: $ROOT_ENV | Mode: $MOUNT_MODE | SELinux: $SELINUX_STATE (Mirror: $SELINUX_MIRROR) | Guard: $BOOTLOOP_GUARD | CriticalProtect: $PROTECT_CRITICAL_PATHS"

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
elif [ "$BOOT_COMPLETED" = "1" ] || [ "$KSU_LATE_LOAD" = "1" ]; then
  reset_bootloop_guard
fi

is_critical_path() {
  case "$1" in
    /system/bin/init|/system/bin/linker|/system/bin/linker64|/system/bin/linker_asan|/system/bin/linker_asan64|/system/bin/linker_hwasan|/system/bin/linker_hwasan64|/system/bin/app_process|/system/bin/app_process32|/system/bin/app_process64|/system/bin/toybox|/system/bin/toolbox|/system/bin/sh|/system/bin/surfaceflinger|/system/bin/audioserver|/system/bin/cameraserver|/system/bin/netd|/system/bin/wificond|/system/bin/vdc|/system/bin/vold|/system/bin/servicemanager|/system/bin/hwservicemanager|/system/bin/vndservicemanager|/system/etc/selinux|/system/etc/selinux/*|/vendor/etc/selinux|/vendor/etc/selinux/*|/system/vendor/etc/selinux|/system/vendor/etc/selinux/*|/system_ext/etc/selinux|/system_ext/etc/selinux/*|/product/etc/selinux|/product/etc/selinux/*|/odm/etc/selinux|/odm/etc/selinux/*)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

dir_contains_critical_path() {
  _dcp_dir="${1%/}"
  is_critical_path "$_dcp_dir" && return 0
  case "$_dcp_dir" in
    /system|/system/bin|/system/etc|/vendor|/vendor/etc|/system/vendor|/system/vendor/etc|/system_ext|/system_ext/etc|/product|/product/etc|/odm|/odm/etc)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

is_whiteout_char() {
  [ -c "$1" ] || return 1
  if command -v stat >/dev/null 2>&1; then
    _rdev=$(stat -c '%t:%T' "$1" 2>/dev/null || echo "")
    case "$_rdev" in
      0:0|00:00|'') return 0 ;;
      *) return 1 ;;
    esac
  fi
  return 0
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
    prism|prism/*)
      [ -L "/system/prism" ] && [ -d "/prism" ] && return 0 ;;
    optics|optics/*)
      [ -L "/system/optics" ] && [ -d "/optics" ] && return 0 ;;
  esac
  return 1
}

is_unimount_active_target() {
  _chk_tgt="$1"
  [ -s "$ACTIVE_MOUNTS" ] || return 1
  _U_ARG="$_chk_tgt" awk -F'|' '$2 == ENVIRON["_U_ARG"] { found=1; exit } END { exit !found }' "$ACTIVE_MOUNTS" 2>/dev/null
}

has_child_submounts() {
  _anc_dir="${1%/}"
  _sub_mps=$(read_mount_table | _U_ARG="$_anc_dir" awk -F'\034' '
    BEGIN { pfx = ENVIRON["_U_ARG"] }
    substr($2, 1, length(pfx) + 1) == pfx "/" {
      if ($1 !~ /\/unimount\/mirror\// && $1 !~ /^unimount_(tmpfs|ovstage)$/) {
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

# Pure POSIX SELinux context extraction (prefers /system/bin/stat or /system/bin/ls over PATH busybox)
get_selinux_ctx() {
  if [ -x /system/bin/stat ]; then
    _sc=$(/system/bin/stat -c '%C' "$1" 2>/dev/null)
    case "$_sc" in
      u:object_r:*) printf '%s\n' "$_sc"; return 0 ;;
    esac
  fi
  if [ -x /system/bin/ls ]; then
    _ls_line=$(/system/bin/ls -Zd "$1" 2>/dev/null)
  else
    _ls_line=$(ls -Zd "$1" 2>/dev/null)
  fi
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
  [ -n "$_uid" ] && [ -n "$_gid" ] && chown "$_uid:$_gid" "$_dst_p" 2>/dev/null
  [ -n "$_mode" ] && chmod "$_mode" "$_dst_p" 2>/dev/null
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

is_trusted_selinux_ctx() {
  case "$1" in
    u:object_r:*adb_data_file*|u:object_r:*system_data_file*|u:object_r:*magisk_file*|u:object_r:*ksu_file*|u:object_r:*unlabeled*|u:object_r:*shell_data_file*|u:object_r:*app_data_file*|u:object_r:*media_rw_data_file*|u:object_r:*fuse*|u:object_r:*tmpfs*|u:object_r:*sdcardfs*|u:object_r:*data_file*)
      return 1 ;;
    u:object_r:*)
      return 0 ;;
    *)
      return 1 ;;
  esac
}

resolve_target_selinux_ctx() {
  _dst_item="$1"
  _src_item="$2"
  _fallback_ctx="$3"

  if [ -e "$_dst_item" ] || [ -L "$_dst_item" ]; then
    _ctx=$(get_selinux_ctx "$_dst_item")
    if is_trusted_selinux_ctx "$_ctx"; then
      echo "$_ctx"
      return 0
    fi
  fi

  _near_anc=$(find_deepest_ancestor "$_dst_item")
  if [ -n "$_near_anc" ] && [ -d "$_near_anc" ]; then
    _actx=$(get_selinux_ctx "$_near_anc")
    if is_trusted_selinux_ctx "$_actx"; then
      echo "$_actx"
      return 0
    fi
  fi

  if [ -n "$_src_item" ] && { [ -e "$_src_item" ] || [ -L "$_src_item" ]; }; then
    _sctx=$(get_selinux_ctx "$_src_item")
    if is_trusted_selinux_ctx "$_sctx"; then
      echo "$_sctx"
      return 0
    fi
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
        chown 0:2000 "$_af_target" 2>/dev/null
        chmod 0755 "$_af_target" 2>/dev/null
        ;;
      *)
        _af_mode=0644
        [ -x "$_af_src" ] && _af_mode=0755
        chown 0:0 "$_af_target" 2>/dev/null
        chmod "$_af_mode" "$_af_target" 2>/dev/null
        ;;
    esac
  fi
}

# Tear down previous mirrors, overlays, and binds before rebuilding in priority order
MIRROR_TEARDOWN_OK=1
teardown_and_reconcile_mounts() {
  MIRROR_TEARDOWN_OK=1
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
        if detach_mirror_target "$_rec_dst"; then
          detach_target_from_live_namespaces "$_rec_dst"
          log_verbose "[UNMOUNT_MIRROR] $_rec_mod -> $_rec_dst (tearing down previous $_rec_type)"
        else
          detach_target_from_live_namespaces "$_rec_dst"
          echo "$_rec_mod|$_rec_dst|$_rec_src|$_rec_type" >> "$_tmp_list"
          log_msg "[WARN_MIRROR] Failed to detach previous $_rec_type $_rec_dst; keeping in ledger"
        fi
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
      rm -f "$_tmp_list" 2>/dev/null
      MIRROR_TEARDOWN_OK=0
      log_msg "[WARN_MIRROR] Failed to persist reconciled mount ledger"
    fi
  fi

  list_active_mirror_targets | while IFS= read -r _m_tgt; do
    [ -n "$_m_tgt" ] || continue
    detach_mirror_target "$_m_tgt"
    detach_target_from_live_namespaces "$_m_tgt"
  done

  umount_under_prefix "$OVSTAGE_ROOT"
  umount_under_prefix "$MIRROR_ROOT"

  if [ -n "$(list_mounts_under_prefix "$MIRROR_ROOT")" ]; then
    log_msg "[WARN_MIRROR] Active mounts still remain under $MIRROR_ROOT; skipping rm -rf."
    MIRROR_TEARDOWN_OK=0
  else
    rm -rf "$MIRROR_ROOT/merged" "$OVSTAGE_ROOT" 2>/dev/null
    mkdir -p "$MIRROR_ROOT/merged" "$OVSTAGE_ROOT"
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

rollback_ovstage_anc() {
  _rb_stage="$OVSTAGE_ROOT$1"
  umount_under_prefix "$_rb_stage"
  is_target_mounted "$_rb_stage" && umount_one "$_rb_stage"
  if [ -z "$(list_mounts_under_prefix "$_rb_stage")" ] && ! is_target_mounted "$_rb_stage"; then
    rm -rf "$_rb_stage" 2>/dev/null
  fi
}

module_replaces_dir_with_nondir() {
  _chk_dir="$1"
  [ -s "$ELIGIBLE_TREES" ] || return 1
  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -n "$_t_src" ] && [ -n "$_t_dst" ] || continue
    case "$_chk_dir" in
      "$_t_dst"/*)
        _m_p="$_t_src/${_chk_dir#"$_t_dst/"}"
        if [ -L "$_m_p" ] || [ -f "$_m_p" ] || is_whiteout_char "$_m_p"; then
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
  _U_ARG="$1" awk -F'|' '$1 == ENVIRON["_U_ARG"] { print $2; exit }' "$CLAIMED_PATHS" 2>/dev/null
}

get_whiteout_owner() {
  _wo_p="$1"
  [ -s "$WHITEOUT_PATHS" ] || return 1
  while IFS='|' read -r _w_p _w_mod; do
    [ -n "$_w_p" ] || continue
    case "$_wo_p" in
      "$_w_p"|"$_w_p"/*)
        printf '%s\n' "$_w_mod"
        return 0
        ;;
    esac
  done < "$WHITEOUT_PATHS"
  return 1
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

# Build deterministic module evaluation order (modules.txt priority first in both auto and manual modes; manual restricts to listed IDs)
if [ -r "$CONF_DIR/modules.txt" ]; then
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
      if [ -n "$(find "$mod/$part" -mindepth 1 2>/dev/null | head -n 1)" ]; then
        has_overlay=1
        echo "$mod_id|$mod/$part|/$part" >> "$ELIGIBLE_TREES"
        if [ "$part" = "system" ]; then
          for subpart in vendor product system_ext odm prism optics; do
            if [ -d "$mod/system/$subpart" ] && [ ! -L "$mod/system/$subpart" ] && [ -L "/system/$subpart" ] && [ -d "/$subpart" ]; then
              if [ -n "$(find "$mod/system/$subpart" -mindepth 1 2>/dev/null | head -n 1)" ]; then
                echo "$mod_id|$mod/system/$subpart|/$subpart" >> "$ELIGIBLE_TREES"
              fi
            fi
          done
        fi
      fi
    fi
  done

  if [ "$has_overlay" = "0" ]; then
    log_verbose "[INFO] $mod_id: no partition overlay"
  fi
done < "$ORDERED_MODS"

# Pass 1: Minimal-ancestor directory mirror discovery and multi-module composition
register_mirror_candidate() {
  _rc_mod="$1"
  _rc_anc="$2"
  [ -n "$_rc_anc" ] || return 0
  # Skip already-evaluated ancestors so read_mount_table / has_child_submounts runs O(unique ancestors) instead of O(files)
  if grep -Fxq -- "$_rc_anc" "$SEEN_ANCS" 2>/dev/null; then
    return 0
  fi
  printf '%s\n' "$_rc_anc" >> "$SEEN_ANCS"
  if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_rc_anc"; then
    log_msg "[BLOCKED] $_rc_mod -> $_rc_anc (critical system path protected)"
    return 0
  fi
  if is_protected_container "$_rc_anc" || has_child_submounts "$_rc_anc"; then
    log_msg "[BLOCKED_MIRROR] $_rc_mod -> $_rc_anc (active child sub-mount or protected container)"
    return 0
  fi
  printf '%s\n' "$_rc_anc" >> "$CAND_ANCS"
}

discover_mirror_candidates() {
  [ -s "$ELIGIBLE_TREES" ] || return 0
  : > "$SEEN_ANCS"
  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -d "$_t_src" ] || continue
    find "$_t_src" \( -type f -o -type l -o -type d -o -type c \) 2>/dev/null | while IFS= read -r _entry; do
      [ "$_entry" = "$_t_src" ] && continue
      _rel="${_entry#"$_t_src/"}"
      is_routed_sar_subpath "$_t_dst" "$_rel" && continue
      _dst_path="$_t_dst/$_rel"
      _bname=$(basename "$_entry")

      if [ "$_bname" = ".replace" ]; then
        _rep_dir=$(dirname "$_dst_path")
        if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && dir_contains_critical_path "$_rep_dir"; then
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
        register_mirror_candidate "$_t_mod" "$_anc"
        continue
      fi

      if is_whiteout_char "$_entry"; then
        if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_dst_path"; then
          log_msg "[BLOCKED] $_t_mod -> $_dst_path (critical system path protected)"
          continue
        fi
        if [ "$EFFECTIVE_BACKEND" = "file_bind_only" ]; then
          log_msg "[SKIP_NEW] $_t_mod -> $_dst_path (whiteout skipped under backend=$EFFECTIVE_BACKEND)"
          continue
        fi
        _anc=$(find_deepest_ancestor "$_dst_path")
        register_mirror_candidate "$_t_mod" "$_anc"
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
      register_mirror_candidate "$_t_mod" "$_anc"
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

ovstage_has_ram_headroom() {
  _hr_anc="$1"
  [ -r /proc/meminfo ] || return 0
  _mem_avail_kb=$(awk '/^MemAvailable:/ { print $2; exit }' /proc/meminfo 2>/dev/null || echo "")
  case "$_mem_avail_kb" in
    ''|*[!0-9]*) return 0 ;;
  esac
  # Require at least 64 MB available RAM and keep staged delta under 25% of MemAvailable
  if [ "$_mem_avail_kb" -lt 65536 ]; then
    log_msg "[WARN_OVERLAY] $_hr_anc: MemAvailable=${_mem_avail_kb}kB < 65536kB; skipping tmpfs ovstage"
    return 1
  fi
  _delta_kb=0
  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -n "$_t_src" ] && [ -n "$_t_dst" ] || continue
    case "$_hr_anc" in
      "$_t_dst"/*)
        _mas="$_t_src/${_hr_anc#"$_t_dst/"}"
        if [ -d "$_mas" ] && [ ! -L "$_mas" ]; then
          _dk=$(du -sk "$_mas" 2>/dev/null | awk '{ print $1; exit }')
          case "$_dk" in ''|*[!0-9]*) _dk=0 ;; esac
          _delta_kb=$((_delta_kb + _dk))
        fi
        ;;
    esac
  done < "$ELIGIBLE_TREES"
  _max_budget_kb=$((_mem_avail_kb / 4))
  if [ "$_delta_kb" -gt "$_max_budget_kb" ] || [ $((_mem_avail_kb - _delta_kb)) -lt 65536 ]; then
    log_msg "[WARN_OVERLAY] $_hr_anc: delta=${_delta_kb}kB exceeds safe tmpfs budget (${_max_budget_kb}kB of ${_mem_avail_kb}kB MemAvailable); falling back to mirror_bind"
    return 1
  fi
  return 0
}

try_mount_overlayfs_anc() {
  _ov_anc="$1"
  _ov_anc_ctx="$2"
  grep -Eq '(^|[[:space:]])overlay$' /proc/filesystems 2>/dev/null || return 1
  case "$_ov_anc" in *:*) return 1 ;; esac
  ovstage_has_ram_headroom "$_ov_anc" || return 1

  _ov_stage="$OVSTAGE_ROOT$_ov_anc"
  rollback_ovstage_anc "$_ov_anc"
  mkdir -p "$_ov_stage" 2>/dev/null || return 1

  # Stage module delta files into a non-nosuid tmpfs so f2fs inlinecrypt never rejects overlay lowerdir= with EINVAL
  if ! mount -t tmpfs -o mode=0755 unimount_ovstage "$_ov_stage" 2>>"$LOG_FILE"; then
    rollback_ovstage_anc "$_ov_anc"
    return 1
  fi
  clone_posix_attrs "$_ov_anc" "$_ov_stage"
  if ! apply_selinux_ctx "$_ov_stage" "$_ov_anc_ctx"; then
    rollback_ovstage_anc "$_ov_anc"
    return 1
  fi

  _ov_mods=""
  _ov_staged_count=0
  _ov_stage_ok=1
  _ov_claimed="$CONF_DIR/.ov_claimed.tmp"
  _ov_claimed_dirs="$CONF_DIR/.ov_claimed_dirs.tmp"
  _ov_conflicts="$CONF_DIR/.ov_conflicts.tmp"
  _ov_dirs="$CONF_DIR/.ov_dirs.tmp"
  _ov_files="$CONF_DIR/.ov_files.tmp"
  : > "$_ov_claimed"
  : > "$_ov_claimed_dirs"
  : > "$_ov_conflicts"

  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -n "$_t_src" ] && [ -n "$_t_dst" ] || continue
    case "$_ov_anc" in
      "$_t_dst"/*)
        _mod_anc_src="$_t_src/${_ov_anc#"$_t_dst/"}"
        [ -d "$_mod_anc_src" ] && [ ! -L "$_mod_anc_src" ] || continue
        _mod_ov_added=0

        find "$_mod_anc_src" -type d 2>/dev/null | awk '{ print length($0) "\t" $0 }' | sort -n | cut -f2- > "$_ov_dirs"
        while IFS= read -r _sd; do
          [ -n "$_sd" ] && [ "$_sd" != "$_mod_anc_src" ] || continue
          _rel_top="${_sd#"$_t_src/"}"
          is_routed_sar_subpath "$_t_dst" "$_rel_top" && continue
          _rel_d="${_sd#"$_mod_anc_src/"}"
          _dd="$_ov_anc/$_rel_d"
          _st_d="$_ov_stage/$_rel_d"
          if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_dd"; then
            log_msg "[BLOCKED] $_t_mod -> $_dd (critical system path protected)"
            continue
          fi

          _dir_conflict=0
          _probe="$_st_d"
          while [ "$_probe" != "$_ov_stage" ] && [ "$_probe" != "/" ] && [ "$_probe" != "." ]; do
            if [ -L "$_probe" ] || { [ -e "$_probe" ] && [ ! -d "$_probe" ]; }; then
              _probe_df="$_ov_anc/${_probe#"$_ov_stage/"}"
              _win_c=$(_U_ARG="$_probe_df" awk -F'|' '$1 == ENVIRON["_U_ARG"] { print $2; exit }' "$_ov_claimed" 2>/dev/null)
              [ -n "$_win_c" ] || _win_c="higher-priority"
              if [ "$_win_c" != "$_t_mod" ]; then
                printf '%s|%s|%s|OVERLAYFS\n' "$_dd" "$_win_c" "$_t_mod" >> "$_ov_conflicts"
              fi
              _dir_conflict=1
              break
            fi
            _probe=$(dirname "$_probe")
          done
          [ "$_dir_conflict" = "1" ] && continue

          if [ ! -d "$_st_d" ]; then
            mkdir -p "$_st_d" 2>/dev/null || { _ov_stage_ok=0; break; }
            if [ -d "$_dd" ] && [ ! -L "$_dd" ]; then
              clone_posix_attrs "$_dd" "$_st_d"
            else
              chown 0:0 "$_st_d" 2>/dev/null
              chmod 0755 "$_st_d" 2>/dev/null
            fi
            _wctx=$(resolve_target_selinux_ctx "$_dd" "$_sd" "$_ov_anc_ctx")
            if ! apply_selinux_ctx "$_st_d" "$_wctx"; then
              _ov_stage_ok=0
              break
            fi
            printf '%s|%s\n' "$_dd" "$_t_mod" >> "$_ov_claimed_dirs"
            _mod_ov_added=1
            _ov_staged_count=$((_ov_staged_count + 1))
          fi
        done < "$_ov_dirs"

        [ "$_ov_stage_ok" = "1" ] || break

        find "$_mod_anc_src" \( -type f -o -type l \) 2>/dev/null > "$_ov_files"
        while IFS= read -r _sf; do
          [ -n "$_sf" ] || continue
          [ "$(basename "$_sf")" = ".replace" ] && continue
          _rel_f="${_sf#"$_t_src/"}"
          is_routed_sar_subpath "$_t_dst" "$_rel_f" && continue

          _sub_f="${_sf#"$_mod_anc_src/"}"
          _df="$_ov_anc/$_sub_f"
          _st_f="$_ov_stage/$_sub_f"
          if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_df"; then
            log_msg "[BLOCKED] $_t_mod -> $_df (critical system path protected)"
            continue
          fi

          _win=$(_U_ARG="$_df" awk -F'|' '$1 == ENVIRON["_U_ARG"] { print $2; exit }' "$_ov_claimed" 2>/dev/null)
          if [ -n "$_win" ]; then
            if [ "$_win" != "$_t_mod" ]; then
              printf '%s|%s|%s|OVERLAYFS\n' "$_df" "$_win" "$_t_mod" >> "$_ov_conflicts"
            fi
            continue
          fi

          if [ -d "$_st_f" ] && [ ! -L "$_st_f" ]; then
            _win_d=$(_U_ARG="$_df" awk -F'|' '$1 == ENVIRON["_U_ARG"] { print $2; exit }' "$_ov_claimed_dirs" 2>/dev/null)
            [ -n "$_win_d" ] || _win_d="higher-priority"
            if [ "$_win_d" != "$_t_mod" ]; then
              printf '%s|%s|%s|OVERLAYFS\n' "$_df" "$_win_d" "$_t_mod" >> "$_ov_conflicts"
            fi
            continue
          fi

          _parent_conflict=0
          _probe=$(dirname "$_st_f")
          while [ "$_probe" != "$_ov_stage" ] && [ "$_probe" != "/" ] && [ "$_probe" != "." ]; do
            if [ -L "$_probe" ] || { [ -e "$_probe" ] && [ ! -d "$_probe" ]; }; then
              _probe_df="$_ov_anc/${_probe#"$_ov_stage/"}"
              _win_c=$(_U_ARG="$_probe_df" awk -F'|' '$1 == ENVIRON["_U_ARG"] { print $2; exit }' "$_ov_claimed" 2>/dev/null)
              [ -n "$_win_c" ] || _win_c="higher-priority"
              if [ "$_win_c" != "$_t_mod" ]; then
                printf '%s|%s|%s|OVERLAYFS\n' "$_df" "$_win_c" "$_t_mod" >> "$_ov_conflicts"
              fi
              _parent_conflict=1
              break
            fi
            _probe=$(dirname "$_probe")
          done
          [ "$_parent_conflict" = "1" ] && continue

          printf '%s|%s\n' "$_df" "$_t_mod" >> "$_ov_claimed"

          mkdir -p "$(dirname "$_st_f")" 2>/dev/null || { _ov_stage_ok=0; break; }
          _wctx=$(resolve_target_selinux_ctx "$_df" "$_sf" "$_ov_anc_ctx")
          if [ -L "$_sf" ]; then
            if ! cp -P "$_sf" "$_st_f" 2>/dev/null && ! ln -s "$(readlink "$_sf")" "$_st_f" 2>/dev/null; then
              _ov_stage_ok=0
              break
            fi
            chown -h 0:0 "$_st_f" 2>/dev/null || true
          else
            if ! cp -f "$_sf" "$_st_f" 2>/dev/null; then
              _ov_stage_ok=0
              break
            fi
            apply_module_file_posix_attrs "$_sf" "$_df" "$_st_f"
          fi
          if ! apply_selinux_ctx "$_st_f" "$_wctx"; then
            _ov_stage_ok=0
            break
          fi
          _mod_ov_added=1
          _ov_staged_count=$((_ov_staged_count + 1))
        done < "$_ov_files"

        [ "$_ov_stage_ok" = "1" ] || break

        if [ "$_mod_ov_added" = "1" ]; then
          case ",$_ov_mods," in
            *,"$_t_mod",*) ;;
            *) _ov_mods="${_ov_mods:+$_ov_mods,}$_t_mod" ;;
          esac
        fi
        ;;
    esac
  done < "$ELIGIBLE_TREES"

  rm -f "$_ov_claimed" "$_ov_claimed_dirs" "$_ov_dirs" "$_ov_files" 2>/dev/null
  if [ "$_ov_stage_ok" != "1" ] || [ -z "$_ov_mods" ] || [ "$_ov_staged_count" -eq 0 ]; then
    rm -f "$_ov_conflicts" 2>/dev/null
    rollback_ovstage_anc "$_ov_anc"
    return 1
  fi

  mount -o remount,ro "$_ov_stage" 2>/dev/null || true
  _full_lowers="${_ov_stage}:${_ov_anc}"
  if mount -t overlay overlay -o "ro,lowerdir=$_full_lowers" "$_ov_anc" 2>>"$LOG_FILE"; then
    if target_has_nosuid "$_ov_anc"; then
      log_msg "[WARN_OVERLAY] $_ov_anc mounted with nosuid; rolling back to protect zygote/exec transitions"
      detach_mirror_target "$_ov_anc"
      rm -f "$_ov_conflicts" 2>/dev/null
      rollback_ovstage_anc "$_ov_anc"
      return 1
    fi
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
    log_msg "[OVERLAY_MOUNT] $_ov_mods -> $_ov_anc (OVERLAYFS ro, tmpfs-staged, $_ov_staged_count file(s))"
    return 0
  fi

  rm -f "$_ov_conflicts" 2>/dev/null
  rollback_ovstage_anc "$_ov_anc"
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
        _mod_anc_src="$_t_src/${_anc#"$_t_dst/"}"
        if [ -d "$_mod_anc_src" ] && [ ! -L "$_mod_anc_src" ]; then
          if [ -f "$_mod_anc_src/.replace" ]; then
            if [ "$PROTECT_CRITICAL_PATHS" != "1" ] || ! dir_contains_critical_path "$_anc"; then
              echo "$_anc" >> "$OPAQUE_DIRS.raw"
              _has_whiteout_or_opaque=1
            fi
          fi
          _wo_scan_tmp="$CONF_DIR/.mirror_wo_scan.tmp"
          find "$_mod_anc_src" -type c 2>/dev/null > "$_wo_scan_tmp"
          while IFS= read -r _c_cand; do
            [ -n "$_c_cand" ] || continue
            if is_whiteout_char "$_c_cand"; then
              _has_whiteout_or_opaque=1
              break
            fi
          done < "$_wo_scan_tmp"
          rm -f "$_wo_scan_tmp" 2>/dev/null

          find "$_mod_anc_src" -type d 2>/dev/null | while IFS= read -r _md; do
            [ "$_md" = "$_mod_anc_src" ] && continue
            _cand_orig_dir="$_anc/${_md#"$_mod_anc_src/"}"
            if [ -d "$_cand_orig_dir" ] && [ ! -L "$_cand_orig_dir" ]; then
              echo "$_cand_orig_dir" >> "$TOUCHED_DIRS.raw"
            fi
            if [ -f "$_md/.replace" ]; then
              if [ "$PROTECT_CRITICAL_PATHS" != "1" ] || ! dir_contains_critical_path "$_cand_orig_dir"; then
                echo "$_cand_orig_dir" >> "$OPAQUE_DIRS.raw"
              fi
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
    printf '%s|overlayfs\n' "$_anc" >> "$FALLBACKS_FILE"
  fi

  # Optional Tmpfs RAM mirror backend (auto-falls back to disk mirror_bind if mount or SELinux chcon is rejected)
  _use_tmpfs_mirror=0
  _mount_record_type="DIR_MIRROR"
  if [ "$EFFECTIVE_BACKEND" = "tmpfs_bind" ]; then
    mkdir -p "$_mirror_anc"
    if mount -t tmpfs -o mode=0755 unimount_tmpfs "$_mirror_anc" 2>>"$LOG_FILE"; then
      clone_posix_attrs "$_anc" "$_mirror_anc"
      if apply_selinux_ctx "$_mirror_anc" "$_anc_ctx"; then
        _use_tmpfs_mirror=1
        _mount_record_type="TMPFS_MIRROR"
      else
        umount_one "$_mirror_anc"
        log_msg "[FALLBACK_MIRROR] $_anc (tmpfs SELinux label rejected; falling back to disk mirror_bind)"
        printf '%s|tmpfs_bind\n' "$_anc" >> "$FALLBACKS_FILE"
      fi
    else
      log_msg "[FALLBACK_MIRROR] $_anc (tmpfs mount rejected; falling back to disk mirror_bind)"
      printf '%s|tmpfs_bind\n' "$_anc" >> "$FALLBACKS_FILE"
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
        if ! cp -P "$_item" "$_m_item" 2>/dev/null && ! ln -s "$(readlink "$_item")" "$_m_item" 2>/dev/null; then
          _stage_ok=0
          break
        fi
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
        _must_bind=0
        _is_exec_ctx=0
        case "$_item_ctx" in
          *_exec:*) _must_bind=1; _is_exec_ctx=1 ;;
        esac
        case "$_item" in
          */bin/*|*/xbin/*) _must_bind=1 ;;
        esac
        [ -x "$_item" ] && _must_bind=1

        if [ "$_use_tmpfs_mirror" = "1" ] || [ "$_must_bind" = "1" ] || [ "${_fsize:-0}" -gt "$LARGE_FILE_BYTES" ]; then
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
            if [ "$_is_exec_ctx" = "1" ] && [ "$_use_tmpfs_mirror" != "1" ]; then
              log_msg "[WARN_MIRROR] Refusing to copy $_item ($_item_ctx) onto nosuid /data mirror"
              _stage_ok=0
              break
            fi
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
  _mir_claimed_dirs="$CONF_DIR/.mirror_claimed_dirs.tmp"
  : > "$_mir_claimed_dirs"

  while IFS='|' read -r _t_mod _t_src _t_dst; do
    [ -n "$_t_src" ] && [ -n "$_t_dst" ] || continue
    case "$_anc" in
      "$_t_dst"/*)
        _mod_anc_src="$_t_src/${_anc#"$_t_dst/"}"
        [ -d "$_mod_anc_src" ] && [ ! -L "$_mod_anc_src" ] || continue
        _mod_contributed=0
        [ -f "$_mod_anc_src/.replace" ] && _mod_contributed=1

        find "$_mod_anc_src" -type d 2>/dev/null | awk '{ print length($0) "\t" $0 }' | sort -n | cut -f2- > "$_mod_dirs_tmp"
        while IFS= read -r _src_d; do
          [ -n "$_src_d" ] && [ "$_src_d" != "$_mod_anc_src" ] || continue
          _rel_d_top="${_src_d#"$_t_src/"}"
          is_routed_sar_subpath "$_t_dst" "$_rel_d_top" && continue
          _dst_d="$_anc/${_src_d#"$_mod_anc_src/"}"
          _m_d="$MIRROR_ROOT/merged$_dst_d"

          if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_dst_d"; then
            log_msg "[BLOCKED] $_t_mod -> $_dst_d (critical system path protected)"
            continue
          fi

          _wo_win=$(get_whiteout_owner "$_dst_d")
          if [ -n "$_wo_win" ]; then
            if [ "$_wo_win" != "$_t_mod" ]; then
              log_msg "[CONFLICT] $_t_mod -> $_dst_d (shadowed by $_wo_win whiteout in $_mount_record_type)"
              printf '%s|%s|%s|%s\n' "$_dst_d" "$_wo_win" "$_t_mod" "$_mount_record_type" >> "$CONFLICTS_FILE"
            fi
            continue
          fi

          _dir_claim_win=$(get_claimed_owner "$_dst_d")
          if [ -n "$_dir_claim_win" ]; then
            if [ "$_dir_claim_win" != "$_t_mod" ]; then
              log_msg "[CONFLICT] $_t_mod -> $_dst_d (shadowed by $_dir_claim_win in $_mount_record_type)"
              printf '%s|%s|%s|%s\n' "$_dst_d" "$_dir_claim_win" "$_t_mod" "$_mount_record_type" >> "$CONFLICTS_FILE"
            fi
            continue
          fi

          _dir_parent_conflict=0
          _probe=$(dirname "$_m_d")
          while [ "$_probe" != "$_mirror_anc" ] && [ "$_probe" != "/" ] && [ "$_probe" != "." ]; do
            if [ -L "$_probe" ] || { [ -e "$_probe" ] && [ ! -d "$_probe" ]; }; then
              _probe_df="$_anc/${_probe#"$_mirror_anc/"}"
              _win_c=$(get_claimed_owner "$_probe_df")
              [ -n "$_win_c" ] || _win_c="higher-priority"
              if [ "$_win_c" != "$_t_mod" ]; then
                log_msg "[CONFLICT] $_t_mod -> $_dst_d (shadowed by $_win_c in $_mount_record_type)"
                printf '%s|%s|%s|%s\n' "$_dst_d" "$_win_c" "$_t_mod" "$_mount_record_type" >> "$CONFLICTS_FILE"
              fi
              _dir_parent_conflict=1
              break
            fi
            _probe=$(dirname "$_probe")
          done
          [ "$_dir_parent_conflict" = "1" ] && continue

          if [ -L "$_m_d" ] || [ -f "$_m_d" ]; then
            is_target_mounted "$_m_d" && umount_one "$_m_d"
            rm -f "$_m_d" 2>/dev/null
          fi
          mkdir -p "$_m_d" 2>/dev/null || { _stage_ok=0; break; }

          _dir_owner=$(_U_ARG="$_dst_d" awk -F'|' '$1 == ENVIRON["_U_ARG"] { print $2; exit }' "$_mir_claimed_dirs" 2>/dev/null)
          if [ -z "$_dir_owner" ]; then
            if [ -d "$_dst_d" ] && [ ! -L "$_dst_d" ]; then
              clone_posix_attrs "$_dst_d" "$_m_d"
            else
              chown 0:0 "$_m_d" 2>/dev/null
              chmod 0755 "$_m_d" 2>/dev/null
            fi

            _want_ctx=$(resolve_target_selinux_ctx "$_dst_d" "$_src_d" "$_anc_ctx")
            if ! apply_selinux_ctx "$_m_d" "$_want_ctx"; then
              _stage_ok=0
              break
            fi
            printf '%s|%s\n' "$_dst_d" "$_t_mod" >> "$_mir_claimed_dirs"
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

          _rel_f="${_src_f#"$_t_src/"}"
          is_routed_sar_subpath "$_t_dst" "$_rel_f" && continue

          _dst_f="$_anc/${_src_f#"$_mod_anc_src/"}"
          _m_f="$MIRROR_ROOT/merged$_dst_f"

          if [ "$PROTECT_CRITICAL_PATHS" = "1" ] && is_critical_path "$_dst_f"; then
            log_msg "[BLOCKED] $_t_mod -> $_dst_f (critical system path protected)"
            continue
          fi

          _wo_win=$(get_whiteout_owner "$_dst_f")
          if [ -n "$_wo_win" ]; then
            if [ "$_wo_win" != "$_t_mod" ]; then
              log_msg "[CONFLICT] $_t_mod -> $_dst_f (shadowed by $_wo_win whiteout in $_mount_record_type)"
              printf '%s|%s|%s|%s\n' "$_dst_f" "$_wo_win" "$_t_mod" "$_mount_record_type" >> "$CONFLICTS_FILE"
            fi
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

          if [ -d "$_m_f" ] && [ ! -L "$_m_f" ]; then
            _win_d=$(_U_ARG="$_dst_f" awk -F'|' '$1 == ENVIRON["_U_ARG"] { print $2; exit }' "$_mir_claimed_dirs" 2>/dev/null)
            if [ -n "$_win_d" ]; then
              if [ "$_win_d" != "$_t_mod" ]; then
                log_msg "[CONFLICT] $_t_mod -> $_dst_f (shadowed by $_win_d in $_mount_record_type)"
                printf '%s|%s|%s|%s\n' "$_dst_f" "$_win_d" "$_t_mod" "$_mount_record_type" >> "$CONFLICTS_FILE"
              fi
              continue
            fi
          fi

          _parent_conflict=0
          _probe=$(dirname "$_m_f")
          while [ "$_probe" != "$_mirror_anc" ] && [ "$_probe" != "/" ] && [ "$_probe" != "." ]; do
            if [ -L "$_probe" ] || { [ -e "$_probe" ] && [ ! -d "$_probe" ]; }; then
              _probe_df="$_anc/${_probe#"$_mirror_anc/"}"
              _win_c=$(get_claimed_owner "$_probe_df")
              [ -n "$_win_c" ] || _win_c="higher-priority"
              if [ "$_win_c" != "$_t_mod" ]; then
                log_msg "[CONFLICT] $_t_mod -> $_dst_f (shadowed by $_win_c in $_mount_record_type)"
                printf '%s|%s|%s|%s\n' "$_dst_f" "$_win_c" "$_t_mod" "$_mount_record_type" >> "$CONFLICTS_FILE"
              fi
              _parent_conflict=1
              break
            fi
            _probe=$(dirname "$_probe")
          done
          [ "$_parent_conflict" = "1" ] && continue

          printf '%s|%s\n' "$_dst_f" "$_t_mod" >> "$CLAIMED_PATHS"

          if is_whiteout_char "$_src_f"; then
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
            _should_stub_bind=0
            if [ "$_use_tmpfs_mirror" = "1" ]; then
              _is_mod_exec=0
              case "$_want_ctx" in *_exec:*) _is_mod_exec=1 ;; esac
              case "$_dst_f" in */bin/*|*/xbin/*) _is_mod_exec=1 ;; esac
              [ -x "$_src_f" ] && _is_mod_exec=1
              if [ "${_msize:-0}" -gt "$LARGE_FILE_BYTES" ] && [ "$_is_mod_exec" = "0" ]; then
                _should_stub_bind=1
              fi
            elif [ "${_msize:-0}" -gt "$LARGE_FILE_BYTES" ]; then
              _should_stub_bind=1
            fi

            if [ "$_should_stub_bind" = "1" ]; then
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

  rm -f "$_mod_dirs_tmp" "$_mod_files_tmp" "$_mir_claimed_dirs" 2>/dev/null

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
        _dst_inner="${_m_inner#"$MIRROR_ROOT/merged"}"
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
      detach_mirror_target "$_anc"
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

# Pass 2: Direct existing-file bind mounts
mount_tree() {
  _src_base="$1"
  _dst_base="$2"
  _mod_id="$3"

  [ -d "$_src_base" ] || return 0

  find "$_src_base" -type f 2>/dev/null | while IFS= read -r src_file; do
    [ -L "$src_file" ] && continue
    [ "$(basename "$src_file")" = ".replace" ] && continue
    rel_path="${src_file#"$_src_base/"}"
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
        _winner_mod=$(_U_ARG="$dst_file" awk -F'|' '$2 == ENVIRON["_U_ARG"] { print $1; exit }' "$ACTIVE_MOUNTS" 2>/dev/null)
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

if [ "$MIRROR_TEARDOWN_OK" = "1" ]; then
  discover_mirror_candidates
  if [ "$EFFECTIVE_BACKEND" != "file_bind_only" ] && [ -s "$CAND_ANCS" ]; then
    prune_nested_ancestors
    while IFS= read -r _plan_anc; do
      [ -n "$_plan_anc" ] || continue
      build_and_mount_mirror_anc "$_plan_anc"
    done < "$FINAL_ANCS"
  fi

  if [ -s "$ELIGIBLE_TREES" ]; then
    while IFS='|' read -r _t_mod _t_src _t_dst; do
      [ -n "$_t_mod" ] && [ -d "$_t_src" ] || continue
      mount_tree "$_t_src" "$_t_dst" "$_t_mod"
    done < "$ELIGIBLE_TREES"
  fi
else
  log_msg "[WARN_MIRROR] Skipping Pass 1 and Pass 2 because stale mounts remain under $MIRROR_ROOT."
fi

check_soft_reboot_needed() {
  { [ "$BOOT_COMPLETED" = "1" ] || [ "${KSU_LATE_LOAD:-0}" = "1" ]; } && [ -s "$ACTIVE_MOUNTS" ] || return 1
  while IFS='|' read -r _a_mod _a_dst _a_src _a_type; do
    [ -n "$_a_dst" ] || continue
    case "$_a_dst" in
      /system/framework|/system/framework/*|/system/priv-app|/system/priv-app/*|/system/app|/system/app/*|/system/etc/permissions|/system/etc/permissions/*|/system/etc/sysconfig|/system/etc/sysconfig/*|/system/lib/libandroid*|/system/lib64/libandroid*|/system/fonts|/system/fonts/*|/system/overlay|/system/overlay/*|/system_ext/priv-app|/system_ext/priv-app/*|/system_ext/app|/system_ext/app/*|/system_ext/framework|/system_ext/framework/*|/system_ext/overlay|/system_ext/overlay/*|/product/priv-app|/product/priv-app/*|/product/app|/product/app/*|/product/framework|/product/framework/*|/product/overlay|/product/overlay/*|/vendor/framework|/vendor/framework/*|/vendor/overlay|/vendor/overlay/*)
        return 0
        ;;
      /system/etc|/product/etc|/system_ext/etc|/vendor/etc)
        if [ -s "$ELIGIBLE_TREES" ]; then
          while IFS='|' read -r _et_m _et_src _et_dst; do
            [ -d "$_et_src/etc/permissions" ] || [ -d "$_et_src/etc/sysconfig" ] && return 0
          done < "$ELIGIBLE_TREES"
        fi
        ;;
    esac
  done < "$ACTIVE_MOUNTS"
  return 1
}

# Propagate active mounts into live zygote / system_server namespaces if isolated from PID 1 on late-load root
sync_mounts_to_live_namespaces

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
_tot_binds=$(count_ledger_type FILE_BIND)
_tot_conflicts=$(wc -l < "$CONFLICTS_FILE" 2>/dev/null | tr -d ' ')
_tot_fallbacks=0
[ -s "$FALLBACKS_FILE" ] && _tot_fallbacks=$(wc -l < "$FALLBACKS_FILE" 2>/dev/null | tr -d ' ')
echo "$BOOT_ID" > "$CONF_DIR/.last_mount_boot_id"

if [ "${_tot_active:-0}" -eq 0 ]; then
  if [ "$BOOTLOOP_GUARD" = "1" ] && [ "$(cat "$CONF_DIR/.bypass_boot_id" 2>/dev/null || echo "")" != "$BOOT_ID" ]; then
    echo "0" > "$CONF_DIR/.boot_fail_count"
    echo "$BOOT_ID" > "$CONF_DIR/.last_good_boot_id"
    rm -f "$CONF_DIR/.last_attempt_boot_id" "$CONF_DIR/.lateload_guard_pending" 2>/dev/null
  fi
fi

log_msg "[SUMMARY] Backend: $EFFECTIVE_BACKEND | Active: ${_tot_active:-0} (OVERLAYFS: ${_tot_overlays:-0}, DIR_MIRROR: ${_tot_dir_mirrors:-0}, TMPFS_MIRROR: ${_tot_tmpfs_mirrors:-0}, FILE_BIND: ${_tot_binds:-0}) | Conflicts: ${_tot_conflicts:-0} | Fallbacks: ${_tot_fallbacks:-0} | Ledger: $DEV_LEDGER"
log_msg "=== UniMount Complete ==="

# Detached post-mount health check for late-load ephemeral root environments (cgroup-escaped + generation-tokenized)
if { [ "$BOOT_COMPLETED" = "1" ] || [ "${KSU_LATE_LOAD:-0}" = "1" ]; } && [ "$BOOTLOOP_GUARD" = "1" ] && [ "${_tot_active:-0}" -gt 0 ]; then
  _ll_token="${BOOT_ID}|$$"
  printf '%s\n' "$_ll_token" > "$CONF_DIR/.lateload_guard_pending"
  set -- $(pidof system_server 2>/dev/null)
  _orig_ss_pid="$1"
  _ll_script="/dev/.unimount_lateload_guard_$$.sh"
  cat <<EOF > "$_ll_script"
#!/system/bin/sh
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/system/bin:/vendor/bin:\$PATH"
trap '' HUP INT TERM

for _cg in /sys/fs/cgroup/cgroup.procs /dev/cgroup/cgroup.procs /acct/cgroup.procs; do
  [ -w "\$_cg" ] && echo "\$\$" > "\$_cg" 2>/dev/null || true
done

sleep 25
if [ "\$(cat "$CONF_DIR/.lateload_guard_pending" 2>/dev/null)" = "$_ll_token" ]; then
  _ss_healthy=0
  _bc=\$(getprop sys.boot_completed 2>/dev/null)
  set -- \$(pidof system_server 2>/dev/null)
  _now_ss_pid="\$1"
  if [ "\$_bc" = "1" ] && [ -n "$_orig_ss_pid" ] && [ "\$_now_ss_pid" = "$_orig_ss_pid" ]; then
    _ss_healthy=1
  else
    _poll_i=0
    _ref_pid="\$_now_ss_pid"
    _stable_s=0
    while [ "\$_poll_i" -lt 10 ]; do
      sleep 1
      _poll_i=\$((_poll_i + 1))
      [ "\$(cat "$CONF_DIR/.lateload_guard_pending" 2>/dev/null)" = "$_ll_token" ] || break
      _bc=\$(getprop sys.boot_completed 2>/dev/null)
      set -- \$(pidof system_server 2>/dev/null)
      _cur_ss_pid="\$1"
      if [ "\$_bc" = "1" ] && [ -n "\$_cur_ss_pid" ]; then
        if [ "\$_cur_ss_pid" = "\$_ref_pid" ]; then
          _stable_s=\$((_stable_s + 1))
          if [ "\$_stable_s" -ge 5 ]; then
            _now_ss_pid="\$_cur_ss_pid"
            _ss_healthy=1
            break
          fi
        else
          _ref_pid="\$_cur_ss_pid"
          _stable_s=1
        fi
      else
        _ref_pid=""
        _stable_s=0
      fi
    done
  fi
  if [ "\$(cat "$CONF_DIR/.lateload_guard_pending" 2>/dev/null)" = "$_ll_token" ]; then
    if [ "\$_ss_healthy" = "1" ]; then
      echo "0" > "$CONF_DIR/.boot_fail_count"
      echo "$BOOT_ID" > "$CONF_DIR/.last_good_boot_id"
      rm -f "$CONF_DIR/.bypass_boot_id" "$CONF_DIR/.lateload_guard_pending"
      printf '%s\n' "[BOOT_OK] \$(date '+%Y-%m-%d %H:%M:%S') Late-load 25s health check passed (system_server pid: \$_now_ss_pid); bootloop guard reset" >> "$LOG_FILE"
    else
      rm -f "$CONF_DIR/.lateload_guard_pending"
      printf '%s\n' "[BOOT_WARN] \$(date '+%Y-%m-%d %H:%M:%S') Late-load 25s health check did not stabilize (system_server pid: \${_now_ss_pid:-none}, boot_completed: \${_bc:-0}); retaining boot_fail_count" >> "$LOG_FILE"
    fi
  fi
fi
rm -f "$_ll_script" 2>/dev/null
EOF
  chmod 0700 "$_ll_script" 2>/dev/null
  if command -v setsid >/dev/null 2>&1; then
    setsid /system/bin/sh "$_ll_script" </dev/null >/dev/null 2>&1 &
  elif [ -n "$_UNIMOUNT_BB" ]; then
    "$_UNIMOUNT_BB" setsid /system/bin/sh "$_ll_script" </dev/null >/dev/null 2>&1 &
  else
    /system/bin/sh "$_ll_script" </dev/null >/dev/null 2>&1 &
  fi
fi
