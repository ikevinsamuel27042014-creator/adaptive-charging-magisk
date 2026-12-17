#!/system/bin/sh
MODDIR=${0%/*}
LOGFILE="$MODDIR/automation.log"

log_msg() {
  echo "[$(date '+%Y-%m-%d %H:%M:%S')] $1" >> "$LOGFILE"
}

while [ "$(getprop sys.boot_completed)" != "1" ]; do
  sleep 2
done
sleep 5

log_msg "--- Boot automation started ---"

[ -f "$MODDIR/config.prop" ] && . "$MODDIR/config.prop"

for script in "$MODDIR/scripts/"*.sh; do
  [ -f "$script" ] || continue
  log_msg "Running: $(basename "$script")"
  sh "$script" "$MODDIR" >> "$LOGFILE" 2>&1 &
done
