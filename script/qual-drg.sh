#!/bin/bash
# Emit the reported AppKit warning and neighboring diagnostics in a mock panel.
# Only the panel's exact warning should disappear from stderr.
set -eu
cd "$(dirname "$0")/.."
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT

ln -s "$PWD/util.pl" "$dir/util.pl"
cat > "$dir/.tagtimerc" <<'PERL'
$path = "$ENV{HOME}/";
$logf = "${path}qual.log";
$POP = "${path}TagTime ${path}ping.pl %t";
$URPING = $launchTime;
$gap = 86400;
$seed = 1;
$retrothresh = 60;
1;
PERL
printf '#!/bin/sh\nexec /bin/cat\n' > "$dir/ping.pl"
chmod +x "$dir/ping.pl"

cat > "$dir/main.swift" <<'SWIFT'
let warning = "Warning: Window move completed without beginning"
let short = "[\(getpid()):123] " + warning
// Emit this before the panel initializes so only its launcher can filter it.
FileHandle.standardError.write(Data((short + "\n").utf8))
DispatchQueue.main.async {
  let full = "2026-12-11 01:02:03.456 TagTime" + short
  let keep = ["qual before", "[0:123] " + warning, full + " again", "qual after"]
  let lines = [keep[0], keep[1], full, keep[2], keep[3]]
  let fixture = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
  let expected = fixture.appendingPathComponent("expected")
  try! Data(keep.joined(separator: "\n").utf8).write(to: expected)
  try! Data("\(args.last!) qual\n".utf8).write(to: fixture.appendingPathComponent("qual.log"))
  // AppKit subtype 21 ends a window move. Delivering it without a begin
  // reproduces the native diagnostic without dragging a real ping window.
  let moveEnd = NSEvent.otherEvent(with: .appKitDefined, location: .zero, modifierFlags: [],
    timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: panel.windowNumber,
    context: nil, subtype: 21, data1: 0, data2: 0)!
  app.sendEvent(moveEnd)
  FileHandle.standardOutput.write(Data("qual stdout\n".utf8))
  FileHandle.standardError.write(Data(lines.joined(separator: "\n").utf8))
  exit(23)
}
SWIFT
cat tagtime-panel.swift >> "$dir/main.swift"
swiftc -o "$dir/TagTime" "$dir/main.swift"

HOME="$dir" perl launch.pl quiet > "$dir/stdout" 2> "$dir/stderr"
read -r ping tags < "$dir/qual.log"
printf 'qual stdout\nSYSERR: %s/TagTime %s/ping.pl %s\n' "$dir" "$dir" "$ping" > "$dir/expected-out"
diff -u "$dir/expected-out" "$dir/stdout"
diff -u "$dir/expected" "$dir/stderr"

# Wait for EOF on stderr as well as the panel's own exit status.
"$dir/TagTime" "$dir/ping.pl" "$ping" 2>&1 >"$dir/stdout" | cat > "$dir/stderr"
status=${PIPESTATUS[0]}
[[ "$status" == 23 ]] || { echo "FAIL: panel status $status"; exit 1; }
grep -Eq '^2026-12-11 01:02:03\.456 TagTime\[[0-9]+:123\] Warning: Window move completed without beginning$' "$dir/stderr"
echo "PASS: only the panel's window-move warning was suppressed"
