#!/system/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
# KernelSU metamodule uninstall hook: prune uninstalled module ID from UniMount modules.txt
export PATH="/data/adb/ksu/bin:/data/adb/ap/bin:/data/adb/magisk:/system/bin:/vendor/bin:$PATH"

MOD_ID="${1:-${MODULE_ID:-}}"
[ -n "$MOD_ID" ] || exit 0
case "$MOD_ID" in
  ''|.|..|*/*|unimount) exit 0 ;;
esac

CONF_DIR="/data/adb/unimount"
LIST_FILE="$CONF_DIR/modules.txt"
LOG_FILE="$CONF_DIR/mount.log"

if [ -f "$LIST_FILE" ] && grep -Fxq -- "$MOD_ID" "$LIST_FILE" 2>/dev/null; then
  _tmp="$CONF_DIR/.modules.uninst.$$.tmp"
  grep -Fxv -- "$MOD_ID" "$LIST_FILE" > "$_tmp" 2>/dev/null
  _rc=$?
  if [ "$_rc" -le 1 ]; then
    mv -f "$_tmp" "$LIST_FILE" 2>/dev/null || rm -f "$_tmp" 2>/dev/null
    [ -f "$LOG_FILE" ] && printf '%s\n' "[METAUNINSTALL] $(date '+%Y-%m-%d %H:%M:%S') Pruned uninstalled module '$MOD_ID' from modules.txt" >> "$LOG_FILE"
  else
    rm -f "$_tmp" 2>/dev/null
  fi
fi
exit 0
