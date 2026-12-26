#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/system/bin:/vendor/bin:$PATH"
case "$0" in
  */*) MODDIR=${0%/*} ;;
  *) MODDIR=. ;;
esac
MODDIR=$(CDPATH= cd -- "$MODDIR" 2>/dev/null && pwd) || MODDIR="/data/adb/modules/unimount"
CONF_DIR="/data/adb/unimount"

# Stand down if UniMount is disabled/removed or another active metamodule owns /data/adb/metamodule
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

# Track execution per kernel boot_id and re-mount if /dev ledger is absent (e.g., ephemeral root re-entry)
BOOT_ID=$(cat /proc/sys/kernel/random/boot_id 2>/dev/null || echo "unknown")
LAST_BOOT_ID=$(cat "$CONF_DIR/.last_mount_boot_id" 2>/dev/null || echo "")
BYPASS_BOOT_ID=$(cat "$CONF_DIR/.bypass_boot_id" 2>/dev/null || echo "")

if [ "$BOOT_ID" = "$BYPASS_BOOT_ID" ]; then
  exit 0
fi

# Never race an active soft-reboot watchdog
if [ -d "$CONF_DIR/.soft_reboot.lock" ]; then
  _sr_pid=$(cat "$CONF_DIR/.soft_reboot.lock/pid" 2>/dev/null)
  case "$_sr_pid" in
    ''|0|*[!0-9]*) ;;
    *) kill -0 "$_sr_pid" 2>/dev/null && exit 0 ;;
  esac
fi

if [ "$BOOT_ID" != "$LAST_BOOT_ID" ] || [ ! -e /dev/unimount_active_mounts ]; then
  sh "$MODDIR/metamount.sh"
fi
