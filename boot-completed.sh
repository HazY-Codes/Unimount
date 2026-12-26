#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/system/bin:/vendor/bin:$PATH"
case "$0" in
  */*) MODDIR=${0%/*} ;;
  *) MODDIR=. ;;
esac
MODDIR=$(CDPATH= cd -- "$MODDIR" 2>/dev/null && pwd) || MODDIR="/data/adb/modules/unimount"
CONF_DIR="/data/adb/unimount"
LOG_FILE="$CONF_DIR/mount.log"

if [ -f "$MODDIR/disable" ] || [ -f "$MODDIR/remove" ]; then
  exit 0
fi

if [ -L /data/adb/metamodule ] || [ -e /data/adb/metamodule ]; then
  _meta_target=$(readlink -f /data/adb/metamodule 2>/dev/null || readlink /data/adb/metamodule 2>/dev/null)
  _meta_id=$(basename "${_meta_target:-unimount}")
  if [ -n "$_meta_id" ] && [ "$_meta_id" != "unimount" ] && [ "$_meta_id" != "metamodule" ]; then
    if { [ -d "/data/adb/modules/$_meta_id" ] && [ ! -f "/data/adb/modules/$_meta_id/remove" ]; } || \
       { [ -d "$_meta_target" ] && [ ! -f "$_meta_target/remove" ]; }; then
      exit 0
    fi
  fi
fi

mkdir -p "$CONF_DIR"

BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo "unknown")
BYPASS_BOOT=$(cat "$CONF_DIR/.bypass_boot_id" 2>/dev/null || echo "")

# Keep .bypass_boot_id on the current boot_id for the WebUI banner, while resetting .boot_fail_count so the next reboot is not permanently locked
if [ -n "$BOOT_ID" ] && [ "$BYPASS_BOOT" = "$BOOT_ID" ]; then
  echo "0" > "$CONF_DIR/.boot_fail_count"
  rm -f "$CONF_DIR/.last_attempt_boot_id" 2>/dev/null
  if [ -f "$LOG_FILE" ]; then
    echo "[BOOT_BYPASS_ACTIVE] $(date '+%Y-%m-%d %H:%M:%S') Bootloop guard bypassed mounts on boot_id $BOOT_ID; keeping bypass banner active for this boot while resetting fail counter for next reboot" >> "$LOG_FILE"
  fi
  exit 0
fi

# Defer guard reset if a late-load ephemeral 25s system_server health check is currently pending
_pending_guard=$(cat "$CONF_DIR/.lateload_guard_pending" 2>/dev/null || echo "")
case "$_pending_guard" in
  "$BOOT_ID"|"${BOOT_ID}|"*)
    if [ -f "$LOG_FILE" ]; then
      echo "[BOOT_DEFER] $(date '+%Y-%m-%d %H:%M:%S') Late-load health check pending for boot_id $BOOT_ID; deferring guard reset to 25s system_server watchdog" >> "$LOG_FILE"
    fi
    exit 0
    ;;
esac

echo "0" > "$CONF_DIR/.boot_fail_count"
echo "$BOOT_ID" > "$CONF_DIR/.last_good_boot_id"
rm -f "$CONF_DIR/.bypass_boot_id" "$CONF_DIR/.lateload_guard_pending"

if [ -f "$LOG_FILE" ]; then
  echo "[BOOT_OK] $(date '+%Y-%m-%d %H:%M:%S') Boot completed cleanly; bootloop guard reset (boot_id: $BOOT_ID)" >> "$LOG_FILE"
fi

# Late-load UniRoot/KSU fallback: if service.sh did not run on this boot_id and Safe Mode is off, reconcile mounts now
_safemode=0
if [ "$(getprop persist.sys.safemode 2>/dev/null)" = "1" ] || [ "$(getprop ro.sys.safemode 2>/dev/null)" = "1" ] || [ -f /data/adb/ksu/.safemode ]; then
  _safemode=1
fi
LAST_MOUNT_BOOT_ID=$(cat "$CONF_DIR/.last_mount_boot_id" 2>/dev/null || echo "")
if [ "$_safemode" = "0" ] && { [ "$BOOT_ID" != "$LAST_MOUNT_BOOT_ID" ] || [ ! -e /dev/unimount_active_mounts ]; }; then
  sh "$MODDIR/metamount.sh"
fi
