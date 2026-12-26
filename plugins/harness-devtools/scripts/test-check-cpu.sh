#!/usr/bin/env bash
# Tests of check-cpu.swift (#119): programs whose use is known. No network. The cases run at the same time.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
xcrun swiftc -swift-version 6 -warnings-as-errors -O -o "$T/check" "$HERE/check-cpu.swift" || { echo "check-cpu.swift does not build"; exit 1; }

# An MCP server in a few lines. $1 is what it does after tools/list: quiet, poll, work, children or end.
cat > "$T/server.py" <<'P'
import json, os, select, subprocess, sys, threading, time
kind = sys.argv[1]
def busy(seconds):
    end = time.process_time() + seconds
    while time.process_time() < end: pass
if kind == "refuse": print("no key was given", file=sys.stderr); sys.exit(3)
if kind == "mute": time.sleep(30)
def note(*pids): open(sys.argv[2], "a").write("".join("%d\n" % p for p in pids))
LOOP = "import os, sys, signal, time\nsignal.signal(signal.SIGTERM, signal.SIG_IGN)\nopen(sys.argv[1], 'a').write('%d\\n' % os.getpid())\n"
if kind == "tree":   # a child, a grandchild, and a child that ignores SIGTERM
    note(subprocess.Popen(["sleep", "300"]).pid, subprocess.Popen(["sh", "-c", "sleep 301 & echo $! >> \"$0\"; wait", sys.argv[2]]).pid)
    subprocess.Popen([sys.executable, "-c", LOOP + "time.sleep(300)", sys.argv[2]])
if kind == "detached":   # out of the tree before anybody looks
    subprocess.run([sys.executable, "-c", "import subprocess, sys; subprocess.Popen([sys.executable, '-c', sys.argv[1], sys.argv[2]], start_new_session=True)", LOOP + "while True: pass", sys.argv[2]])
if kind == "moves":   # a grandchild with a past goes to launchd while it is measured
    subprocess.Popen([sys.executable, "-c", "import subprocess, sys, time; subprocess.Popen([sys.executable, '-c', sys.argv[1], sys.argv[2]]); time.sleep(3)",
                      LOOP + "e = time.process_time() + 1.5\nwhile time.process_time() < e: pass\ntime.sleep(300)", sys.argv[2]])
def after():
    if kind in ("work", "moves"):
        while True: busy(0.02); time.sleep(1)
    if kind == "children":
        while True: subprocess.run([sys.executable, "-c", "x = 0\nfor i in range(400000): x += i"]); time.sleep(0.5)
    if kind == "end": time.sleep(0.5); os._exit(0)
lines = open(0, "rb", buffering=0)   # no buffer: select does not see what is in one
while True:
    if kind == "poll":
        while not select.select([lines], [], [], 0)[0]: time.sleep(0.002)
    line = lines.readline()
    if not line: break
    m = json.loads(line)
    if "id" not in m: continue
    # A message of the server itself, and a line that is no message, come before the answer.
    print("starting"); print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "method": "ping"}))
    answer = {"error": {"code": -32603, "message": "the key is wrong"}} if kind == "error" else {"error": {"code": -32601, "message": "Method not found"}} if kind == "toolless" and m["method"] == "tools/list" else {"result": {"tools": []}}
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], **answer}), flush=True)
    if m["method"] == "tools/list": threading.Thread(target=after, daemon=True).start()
P
S=(python3 "$T/server.py")
case_() { # <name> <exit> <text> <arguments…>
  local n=$1 want=$2 text=$3 out rc; shift 3
  out=$("$T/check" "$@" 2>&1); rc=$?
  if [ "$rc" = "$want" ] && printf '%s' "$out" | grep -qF -- "$text"; then echo "  ✓ $n"; else echo "  ✗ $n (exit $rc, wanted $want and: $text)"; printf '%s\n' "$out" | sed 's/^/      /'; fi
}
{
case_ "a quiet server passes" 0 "limit 0.01%" --mcp --settle 1 --seconds 5 -- "${S[@]}" quiet &
case_ "a server that asks its input again and again does not" 1 "OVER" --mcp --settle 1 --seconds 5 -- "${S[@]}" poll &
case_ "work now and then counts, not only the moment of looking" 1 "OVER" --mcp --settle 1 --seconds 5 -- "${S[@]}" work &
case_ "programs that it starts and that end count" 1 "OVER" --mcp --settle 1 --seconds 5 -- "${S[@]}" children &
case_ "the limit can be given" 0 "limit 50%" --mcp --settle 1 --seconds 3 --limit 50 -- "${S[@]}" work &
case_ "another program has another limit" 0 "limit 0.1%" --run --settle 1 --seconds 5 -- cat &
case_ "a loop uses a core" 1 "OVER" --run --settle 0 --seconds 2 -- sh -c 'while :; do :; done' &
case_ "a program that ends is not measured, and that is no pass" 2 "true ended" --run --settle 1 --seconds 2 -- true &
case_ "a server that ends while it is measured is no pass" 2 "ended, so there is nothing to measure" --mcp --settle 0 --seconds 2 -- "${S[@]}" end &
case_ "a server that does not start: its own words are shown" 2 "no key was given" --mcp --seconds 2 -- "${S[@]}" refuse &
case_ "a program that is not there" 2 "No such file" --mcp --seconds 2 -- "$T/none" &
case_ "a process that is not there" 2 "cannot be read" --pid 999999 --settle 0 --seconds 1 &
sleep 60 & P=$!; case_ "a running process" 0 "process $P" --pid $P --settle 0 --seconds 2 & 
case_ "nothing to measure" 2 "nothing to measure" &
case_ "two targets" 2 "give one of" --mcp --pid 1 &
case_ "a program without a mode" 2 "goes with --mcp or --run" -- cat &
case_ "a limit that is no number" 2 "--limit needs a number" --run --limit x -- cat &
case_ "output without end does not make it look idle" 1 "OVER" --run --settle 0 --seconds 5 -- python3 -c 'import os
while True: os.write(1, b"x" * 65536)' &
case_ "…nor does error output without end" 1 "OVER" --run --settle 0 --seconds 5 -- python3 -c 'import os
while True: os.write(2, b"x" * 65536)' &
case_ "a server that answers with errors is no pass, and its words are shown" 2 "the key is wrong" --mcp --seconds 2 -- "${S[@]}" error &
case_ "a server without tools can be measured" 0 "ok" --mcp --settle 1 --seconds 3 -- "${S[@]}" toolless &
gone() { # <name> <file with the numbers of processes> <how many>
  local p left=""; sleep 0.3; for p in $(cat "$2"); do kill -0 "$p" 2>/dev/null && { left="$left $p"; kill -9 "$p"; }; done
  if [ -z "$left" ] && [ "$(grep -c . "$2")" = "$3" ]; then echo "  ✓ $1"; else echo "  ✗ $1 (still there:$left; noted: $(tr '\n' ' ' < "$2"))"; fi
}
(case_ "a server with children" 0 "ok" --mcp --settle 2 --seconds 3 -- "${S[@]}" tree "$T/tree"; gone "…and none of them still runs, not a grandchild and not one that ignores SIGTERM" "$T/tree" 4) &
(case_ "a child that left the tree counts" 1 "OVER" --mcp --settle 1 --seconds 3 -- "${S[@]}" detached "$T/detached"; gone "…and does not run on" "$T/detached" 1) &
(case_ "a child that leaves the tree meanwhile does not hide the use" 1 "OVER" --mcp --settle 2 --seconds 5 -- "${S[@]}" moves "$T/moves"; gone "…and does not run on" "$T/moves" 1) &
(for s in INT TERM; do "$T/check" --run --settle 0 --seconds 60 -- sh -c 'echo $$ >> "$0"; exec sleep 302' "$T/$s" 2>/dev/null & c=$!; sleep 1.5; kill -$s $c; wait $c; r=$?; [ $r = 2 ] || echo "  ✗ stopped with $s: exit $r"; gone "stopped with $s: the program does not run on" "$T/$s" 1; done) &
if [ -n "$(jobs -r)" ]; then sleep 14; kill $P 2>/dev/null; fi; wait
} > "$T/out" 2>/dev/null
cat "$T/out"; p=$(grep -c '✓' "$T/out"); f=$(grep -c '✗' "$T/out")
echo "check-cpu: $p passed, $f failed"; [ "$f" = 0 ] && [ "$p" = 29 ]
