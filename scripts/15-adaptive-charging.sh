#!/system/bin/sh
MODDIR="$1"
[ -f "$MODDIR/config.prop" ] && . "$MODDIR/config.prop"

[ "$ENABLE_ADAPTIVE_CHARGING" = "true" ] || exit 0

HISTORY_FILE="$MODDIR/charging_history.csv"
BAT_DIR="/sys/class/power_supply/battery"
CAPACITY="$BAT_DIR/capacity"
STATUS_FILE="$BAT_DIR/status"
TEMP_FILE="$BAT_DIR/temp"

HOLD_LEVEL="${ADAPTIVE_HOLD_LEVEL:-80}"
TARGET_LEVEL="${ADAPTIVE_TARGET_LEVEL:-100}"
LEAD_MIN="${ADAPTIVE_LEAD_MINUTES:-45}"
MAX_TEMP_DECIC=$(( ${ADAPTIVE_MAX_TEMP_C:-40} * 10 ))
POLL="${ADAPTIVE_POLL_SECONDS:-60}"

CHARGE_CTRL=""
for node in \
  "$BAT_DIR/charging_enabled" \
  "$BAT_DIR/battery_charging_enabled" \
  "$BAT_DIR/input_suspend" \
  "$BAT_DIR/store_mode" \
  "/sys/class/power_supply/usb/input_current_limit"; do
  if [ -w "$node" ]; then
    CHARGE_CTRL="$node"
    break
  fi
done

if [ -z "$CHARGE_CTRL" ]; then
  echo "Adaptive Charging: no writable charging node found on this device."
  exit 1
fi

case "$CHARGE_CTRL" in
  *input_suspend*|*store_mode*)
    OFF_VAL=1; ON_VAL=0 ;;
  *input_current_limit*)
    OFF_VAL=0; ON_VAL=$(cat "$CHARGE_CTRL" 2>/dev/null || echo 2000000) ;;
  *)
    OFF_VAL=0; ON_VAL=1 ;;
esac

echo "Adaptive Charging: using node $CHARGE_CTRL (ON=$ON_VAL, OFF=$OFF_VAL)"

[ -f "$HISTORY_FILE" ] || : > "$HISTORY_FILE"

set_charging() {
  desired="$1"
  current=$(cat "$CHARGE_CTRL" 2>/dev/null)
  if [ "$current" != "$desired" ]; then
    echo "$desired" > "$CHARGE_CTRL" 2>/dev/null
  fi
}

get_day_type() {
  dow=$(date +%u)
  if [ "$dow" -ge 6 ]; then
    echo "weekend"
  else
    echo "weekday"
  fi
}

get_minutes_now() {
  h=$(date +%H | sed 's/^0//')
  m=$(date +%M | sed 's/^0//')
  [ -z "$h" ] && h=0
  [ -z "$m" ] && m=0
  echo $(( h * 60 + m ))
}

predict_unplug_min() {
  dtype="$1"
  tail -n 14 "$HISTORY_FILE" | awk -F',' -v dt="$dtype" '
    $1 == dt && $2 ~ /^[0-9]+$/ {
      if ($2 >= 240 && $2 <= 720) {
        w += 1
        sum += $2 * w
        wsum += w
      }
    }
    END {
      if (wsum > 0) printf "%d", sum / wsum
      else print "-1"
    }
  '
}

prev_status=""
paused_reason="none"

while true; do
  level=$(cat "$CAPACITY" 2>/dev/null)
  status=$(cat "$STATUS_FILE" 2>/dev/null)
  temp=$(cat "$TEMP_FILE" 2>/dev/null)
  [ -z "$level" ] && sleep "$POLL" && continue
  [ -z "$temp" ] && temp=0

  day_type=$(get_day_type)
  now_min=$(get_minutes_now)

  if [ "$prev_status" = "Charging" ] || [ "$prev_status" = "Full" ]; then
    if [ "$status" = "Discharging" ] && [ "$level" -ge 60 ]; then
      echo "$day_type,$now_min" >> "$HISTORY_FILE"
      if [ "$(wc -l < "$HISTORY_FILE")" -gt 60 ]; then
        tail -n 60 "$HISTORY_FILE" > "${HISTORY_FILE}.tmp" && mv "${HISTORY_FILE}.tmp" "$HISTORY_FILE"
      fi
      echo "Learned unplug: $day_type at ${now_min}m (level=${level}%)"
    fi
  fi
  prev_status="$status"

  if [ "$temp" -ge "$MAX_TEMP_DECIC" ]; then
    set_charging "$OFF_VAL"
    if [ "$paused_reason" != "temp" ]; then
      echo "Paused charging: battery temp ${temp} (decideg C) >= ${MAX_TEMP_DECIC}"
      paused_reason="temp"
    fi
    sleep "$POLL"
    continue
  elif [ "$paused_reason" = "temp" ] && [ "$temp" -le $(( MAX_TEMP_DECIC - 30 )) ]; then
    echo "Resumed charging after cooling to ${temp} (decideg C)"
    paused_reason="none"
  fi

  if [ "$status" = "Charging" ] || [ "$status" = "Not charging" ] || [ "$status" = "Full" ]; then
    pred_unplug=$(predict_unplug_min "$day_type")

    in_topup_window="false"
    if [ "$pred_unplug" -gt 0 ]; then
      start_topup=$(( pred_unplug - LEAD_MIN ))
      if [ "$now_min" -ge "$start_topup" ] && [ "$now_min" -le $(( pred_unplug + 30 )) ]; then
        in_topup_window="true"
      fi
    fi

    if [ "$in_topup_window" = "true" ]; then
      if [ "$level" -lt "$TARGET_LEVEL" ]; then
        set_charging "$ON_VAL"
        paused_reason="none"
      else
        set_charging "$OFF_VAL"
        paused_reason="target"
      fi
    else
      if [ "$level" -ge "$HOLD_LEVEL" ]; then
        set_charging "$OFF_VAL"
        paused_reason="hold"
      elif [ "$level" -le $(( HOLD_LEVEL - 3 )) ]; then
        set_charging "$ON_VAL"
        paused_reason="none"
      fi
    fi
  fi

  sleep "$POLL"
done
