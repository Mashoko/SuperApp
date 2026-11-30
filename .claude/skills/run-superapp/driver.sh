#!/usr/bin/env bash
# Drives the Flutter Linux desktop build of the SuperApp on a private Xvfb display.
#
#   driver.sh build                 flutter build linux --debug
#   driver.sh start                 Xvfb :99 + app, window resized to phone size (412x880)
#   driver.sh ss NAME               screenshot of the app window -> $OUT/NAME.png
#   driver.sh click X Y             left click at window coordinates
#   driver.sh type 'TEXT'           type into the focused field
#   driver.sh key KEY               xdotool key name (Return, BackSpace, Escape, ctrl+a ...)
#   driver.sh log [N]               last N lines of the app's stdout (default 30)
#   driver.sh wait PATTERN [SECS]   wait until PATTERN appears in the app log (default 60 s)
#   driver.sh stop                  stop the app and Xvfb (by pid file, never pkill -f)
#
# Run from the repo root. OUT defaults to /tmp/superapp-run.
set -euo pipefail

OUT=${OUT:-/tmp/superapp-run}
DISP=${DISP:-:99}
BIN=build/linux/x64/debug/bundle/superapp
WIN_W=412
WIN_H=880
mkdir -p "$OUT"

die() { echo "driver: $*" >&2; exit 1; }
app_pid() { [ -f "$OUT/app.pid" ] && kill -0 "$(cat "$OUT/app.pid")" 2>/dev/null && cat "$OUT/app.pid"; }
# The app owns several X windows (10x10 GTK helpers appear later, e.g. after
# typing), so the main window id is saved once by `start` and reused.
win_id() {
  app_pid >/dev/null || die "app is not running (driver.sh start)"
  cat "$OUT/win.id"
}

case "${1:-}" in
  build)
    flutter build linux --debug
    ;;

  start)
    [ -x "$BIN" ] || die "no build at $BIN (driver.sh build)"
    app_pid >/dev/null && die "already running (pid $(cat "$OUT/app.pid"))"
    if ! { [ -f "$OUT/xvfb.pid" ] && kill -0 "$(cat "$OUT/xvfb.pid")" 2>/dev/null; }; then
      Xvfb "$DISP" -screen 0 1280x900x24 >"$OUT/xvfb.log" 2>&1 &
      echo $! >"$OUT/xvfb.pid"
      sleep 2
    fi
    # GDK_BACKEND=x11: the GTK Wayland path aborts on newer GNOME (see SKILL.md Gotchas).
    DISPLAY=$DISP GDK_BACKEND=x11 WAYLAND_DISPLAY= LIBGL_ALWAYS_SOFTWARE=1 \
      "$BIN" >"$OUT/app.log" 2>&1 &
    echo $! >"$OUT/app.pid"
    for _ in $(seq 1 30); do
      w=$(DISPLAY=$DISP xdotool search --onlyvisible --pid "$(cat "$OUT/app.pid")" 2>/dev/null | head -1 || true)
      [ -n "$w" ] && break
      sleep 1
    done
    [ -n "${w:-}" ] || { tail -20 "$OUT/app.log"; die "no window appeared"; }
    # The default window is wider than a phone; resize so layouts match a phone.
    DISPLAY=$DISP xdotool windowsize "$w" $WIN_W $WIN_H windowmove "$w" 0 0
    echo "$w" >"$OUT/win.id"
    DISPLAY=$DISP xdotool windowfocus "$w" 2>/dev/null || true
    sleep 3
    echo "started: pid $(cat "$OUT/app.pid"), window $w, display $DISP, out $OUT"
    ;;

  ss)
    name=${2:?usage: driver.sh ss NAME}
    w=$(win_id)
    eval "$(DISPLAY=$DISP xdotool getwindowgeometry --shell "$w")"
    python3 - "$DISP" "$X" "$Y" "$WIDTH" "$HEIGHT" "$OUT/$name.png" <<'PY'
import sys
from PIL import ImageGrab
d, x, y, w, h, path = sys.argv[1], *map(int, sys.argv[2:6]), sys.argv[6]
ImageGrab.grab(xdisplay=d).crop((x, y, x + w, y + h)).save(path)
print(path)
PY
    ;;

  click)
    x=${2:?usage: driver.sh click X Y}; y=${3:?usage: driver.sh click X Y}
    w=$(win_id)
    # Move first and pause: a press arriving in the same instant the pointer
    # enters the window was sometimes ignored.
    DISPLAY=$DISP xdotool mousemove --window "$w" "$x" "$y"
    sleep 0.3
    DISPLAY=$DISP xdotool click 1
    sleep "${WAIT:-2}"
    ;;

  type)
    DISPLAY=$DISP xdotool type --delay 40 -- "${2:?usage: driver.sh type TEXT}"
    ;;

  key)
    DISPLAY=$DISP xdotool key "${2:?usage: driver.sh key KEY}"
    sleep "${WAIT:-2}"
    ;;

  log)
    tail -n "${2:-30}" "$OUT/app.log"
    ;;

  wait)
    pat=${2:?usage: driver.sh wait PATTERN [SECONDS]}
    for _ in $(seq 1 "${3:-60}"); do
      # Settle: the home screen keeps rebuilding for a few seconds after sign-in,
      # and a click in that window was ignored about half the time.
      grep -q -- "$pat" "$OUT/app.log" 2>/dev/null && { sleep "${SETTLE:-6}"; echo "seen: $pat"; exit 0; }
      sleep 1
    done
    die "timed out waiting for: $pat"
    ;;

  stop)
    for f in app xvfb; do
      if [ -f "$OUT/$f.pid" ]; then
        kill "$(cat "$OUT/$f.pid")" 2>/dev/null || true
        rm -f "$OUT/$f.pid"
      fi
    done
    rm -f "$OUT/win.id"
    echo "stopped"
    ;;

  *)
    sed -n '2,14p' "$0"
    exit 1
    ;;
esac
