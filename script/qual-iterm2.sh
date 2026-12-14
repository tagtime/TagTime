#!/bin/bash
# Quals for iterm2-tagtime, covering the two failure modes found 2026-07-27:
# 1. Ghost-window stall: the wrapper must outlive its command by seconds,
#    never minutes, even when iTerm2's close-on-end fails to close an ended
#    session's window (invisible ghost, `exists` true indefinitely, held
#    launch.pl's lock 18-84 min in the field).
# 2. Command-not-run: the wrapper must actually execute the command it was
#    given (a $@-inside-a-function trap once had iTerm2 silently spawning
#    default login shells instead -- and the timing-based quals stayed
#    green, hence the marker files below).
# Replicata = 3 runs with an instant marker-touching command, then 3 runs
#   with a 3-second command.
# Expectata = every marker file appears; every wrapper run exits within
#   15s; the count of VISIBLE TagTime windows does not grow. (Invisible
#   ghosts are macOS deferral debris the wrapper can't reap -- AE close is
#   deferred too -- logged as xt-ghost-survived-close and flushed at the
#   next user activation of iTerm2.)
# NB: each run flashes (or invisibly defers) a red iTerm2 window; needs
#   iTerm2 plus an automation grant for the invoking context.
#
# Also covers TOCTOU -1728 (2026-12-13): checking `exists` before `select`/
# `id`/`close` races against iTerm2's close-on-end and leaks
# "Can't get window id ... (-1728)" to stderr. Every run must exit 0 with
# empty output; neither make_window nor the close step may emit core,doex
# (exists); and the close step must emit core,clos and close a live window.

cd "$(dirname "$0")/.." || exit 1
fails=0
qualdir=$(mktemp -d) || exit 1
trap 'rm -rf "$qualdir" tmp/qual-iterm2-ran.*' EXIT

count_tagtime_windows() {
  osascript -e 'tell application "iTerm2" to count (windows whose name contains "TagTime" and visible is true)' 2>/dev/null || echo 0
}

run_within() {  # <seconds> <description> <cmd...>
  budget=$1; desc=$2; shift 2
  outf="$qualdir/out"
  : > "$outf"
  ./iterm2-tagtime "$@" >"$outf" 2>&1 &
  wpid=$!
  alive=1
  for t in $(seq 1 $((budget * 2))); do
    kill -0 "$wpid" 2>/dev/null || { alive=0; break; }
    sleep 0.5
  done
  if [ "$alive" = 1 ]; then
    echo "FAIL: $desc: wrapper still alive after ${budget}s"
    kill "$wpid" 2>/dev/null
    wait "$wpid" 2>/dev/null
    fails=$((fails+1))
  else
    wait "$wpid"
    rc=$?
    if [ "$rc" -ne 0 ]; then
      echo "FAIL: $desc: expected exit 0, got $rc ($(cat "$outf"))"
      fails=$((fails+1))
    elif [ -s "$outf" ]; then
      echo "FAIL: $desc: expected empty output, got: $(cat "$outf")"
      fails=$((fails+1))
    fi
  fi
}

baseline=$(count_tagtime_windows)
rm -f tmp/qual-iterm2-ran.*

for i in 1 2 3; do
  run_within 15 "marker run $i" /usr/bin/touch "$PWD/tmp/qual-iterm2-ran.$i"
  if [ ! -e "tmp/qual-iterm2-ran.$i" ]; then
    echo "FAIL: marker run $i: command never executed (no marker file)"
    fails=$((fails+1))
  fi
done

for i in 4 5 6; do
  run_within 15 "sleep run $i" /bin/sleep 3
done

# Mid-burst (1s) and post-burst (4s) runs under an osascript shim:
# - mid-burst: exercises make_window when the window closes during the 3s
#   raise burst, and traces make_window's AppleEvents via AEDebugSends=1.
# - post-burst: exercises the final close step with a real winid, traces its
#   AppleEvents via AEDebugSends=1, and replays it against a live window.
shimdir="$qualdir/shim"
mkdir -p "$shimdir"
cat > "$shimdir/osascript" <<'SHIM'
#!/bin/bash
dir=$(dirname "$0")
if [ ! -f "$dir/winid" ]; then
  if [ $# -eq 0 ]; then
    cat > "$dir/make-script"
    /usr/bin/osascript "$dir/make-script" | tee "$dir/winid"
  else
    /usr/bin/osascript "$@" | tee "$dir/winid"
  fi
  exit "${PIPESTATUS[0]}"
fi

old=$(cat "$dir/winid")
if [ $# -gt 0 ]; then
  AEDebugSends=1 /usr/bin/osascript "$@" >"$dir/close-ae.log"
  rc=$?
else
  cat > "$dir/close-script"
  AEDebugSends=1 /usr/bin/osascript "$dir/close-script" >"$dir/close-ae.log"
  rc=$?
fi

live=$(/usr/bin/osascript \
  -e 'tell application "iTerm2" to id of (create window with profile "TagTime" command "/bin/sleep 30")')
before=$(/usr/bin/osascript -e "tell application \"iTerm2\" to exists window id $live")
if [ $# -gt 0 ]; then
  args=()
  for a in "$@"; do args+=("${a//$old/$live}"); done
  /usr/bin/osascript "${args[@]}" >/dev/null
  lrc=$?
else
  sed "s/$old/$live/g" "$dir/close-script" | /usr/bin/osascript >/dev/null
  lrc=$?
fi
sleep 0.5
after=$(/usr/bin/osascript -e "tell application \"iTerm2\" to exists window id $live")
if [ "$after" = "true" ]; then
  /usr/bin/osascript -e "tell application \"iTerm2\" to close window id $live" >/dev/null 2>&1
fi
printf '%s %s %s\n' "$lrc" "$before" "$after" > "$dir/live-close.log"
exit "$rc"
SHIM
chmod +x "$shimdir/osascript"

oldpath=$PATH
PATH="$shimdir:$oldpath"
run_within 15 "mid-burst exit run" /bin/sleep 1.2
PATH="$oldpath"
if [ ! -s "$shimdir/make-script" ]; then
  echo "FAIL: mid-burst exit run: make_window script not captured"
  fails=$((fails+1))
else
  AEDebugSends=1 /usr/bin/osascript "$shimdir/make-script" >"$shimdir/make-ae.log" 2>"$shimdir/make-err.log"
  mrc=$?
  if [ "$mrc" -ne 0 ] || [ -s "$shimdir/make-err.log" ]; then
    echo "FAIL: make_window trace: rc=$mrc err='$(cat "$shimdir/make-err.log")'"
    fails=$((fails+1))
  fi
  if grep -q 'core,doex' "$shimdir/make-ae.log"; then
    echo "FAIL: make_window: sent core,doex (exists) TOCTOU probe"
    fails=$((fails+1))
  fi
fi

rm -f "$shimdir/winid" "$shimdir/make-script" "$shimdir/close-ae.log" "$shimdir/live-close.log"
PATH="$shimdir:$oldpath"
run_within 20 "post-burst close run" /bin/sleep 4.1
PATH="$oldpath"
if [ ! -s "$shimdir/close-ae.log" ]; then
  echo "FAIL: post-burst close run: close step did not run (winid='$(cat "$shimdir/winid" 2>/dev/null)')"
  fails=$((fails+1))
else
  if grep -q 'core,doex' "$shimdir/close-ae.log"; then
    echo "FAIL: post-burst close run: close step sent core,doex (exists) TOCTOU probe"
    fails=$((fails+1))
  fi
  if ! grep -q 'core,clos' "$shimdir/close-ae.log"; then
    echo "FAIL: post-burst close run: close step did not send core,clos"
    fails=$((fails+1))
  fi
fi
got_live=$(cat "$shimdir/live-close.log" 2>/dev/null)
if [ "$got_live" != "0 true false" ]; then
  echo "FAIL: live-window close: expected '0 true false', got '$got_live'"
  fails=$((fails+1))
fi

after=$(count_tagtime_windows)
if [ "${after:-0}" -gt "${baseline:-0}" ]; then
  echo "FAIL: visible TagTime windows grew from $baseline to $after"
  fails=$((fails+1))
fi

if [ "$fails" = 0 ]; then echo "PASS: all quals green"; else exit 1; fi
