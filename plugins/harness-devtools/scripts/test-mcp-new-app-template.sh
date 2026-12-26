#!/usr/bin/env bash
# The Swift project that mcp-new-app writes builds, passes its test, answers a call, and is quiet while idle (#119).
# It takes the blocks from SKILL.md and the versions from where the skill says, so it also tells when a new release of
# the packages no longer fits the example. Needs the network and one to three minutes.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); SKILL="$HERE/../skills/mcp-new-app/SKILL.md"; T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
F=0
# No template may state the version of a dependency: it would be old the day after.
locked=$(grep -nE '(from|exact): "[0-9]|"[\^~]?[0-9]+\.[0-9]+(\.[0-9]+)?"$|[A-Za-z]>=[0-9]|uses: [^ ]+@v?[0-9]|swift-tools-version: [0-9]' "$HERE"/../skills/*-new-app/SKILL.md "$HERE"/../rules/*.md | grep -vE '"?version"? ?[=:] ?"0\.1\.0"|let current = "0\.1\.0"')   # 0.1.0 is the new project itself
if [ -z "$locked" ]; then echo "  ✓ no template states the version of a dependency"; else echo "  ✗ a template states a version:"; printf '%s\n' "$locked"; F=1; fi
KIT=$(gh api repos/PsychQuant/che-mcp-kit-swift/releases/latest --jq .tag_name) && MANIFEST=$(gh api "repos/PsychQuant/che-mcp-kit-swift/contents/Package.swift?ref=$KIT" -H 'Accept: application/vnd.github.raw') || { echo "mcp-new-app template: the versions could not be looked up"; exit 1; }
TOOLS=$(sed -nE 's/^.*swift-tools-version: *([0-9.]+).*/\1/p' <<<"$MANIFEST"); MACOS=$(sed -nE 's/.*\.macOS\(\.v([0-9_]+)\).*/\1/p' <<<"$MANIFEST")
echo "  che-mcp-kit-swift ${KIT#v}, tools $TOOLS, macOS $MACOS"
python3 -I - "$SKILL" "$T" "${KIT#v}" "$TOOLS" "$MACOS" <<'P' || { echo "mcp-new-app template: the blocks could not be read"; exit 1; }
import os, re, sys
text = open(sys.argv[1], encoding="utf-8").read(); text = text[text.index("### 語言 A"):text.index("### 語言 B")]
blocks = [(n, m.group(1)) for n, body in re.findall(r"#### A\d: (\S+)\n(.*?)(?=#### A\d|\Z)", text, re.S) if (m := re.search(r"```swift\n(.*?)```", body, re.S))]
values = {"{ProjectName}": "TryItMCP", "{project-name}": "try-it-mcp", "{kit-version}": sys.argv[3], "{tools-version}": sys.argv[4], "{macos}": sys.argv[5]}
paths = {"Package.swift": "Package.swift", "main.swift": "Sources/TryItMCP/main.swift", "Server.swift": "Sources/TryItMCPCore/Server.swift", "測試": "Tests/TryItMCPTests/ServerTests.swift"}
assert sorted(n for n, _ in blocks) == sorted(paths), [n for n, _ in blocks]
for name, code in blocks:
    p = os.path.join(sys.argv[2], paths[name]); os.makedirs(os.path.dirname(p), exist_ok=True)
    for k, v in values.items(): code = code.replace(k, v)
    open(p, "w", encoding="utf-8").write(code)
P
cd "$T" || exit 1
ok() { if [ "$2" = 0 ]; then echo "  ✓ $1"; else echo "  ✗ $1"; [ -z "${3:-}" ] || printf '%s\n' "$3" | tail -25 | sed 's/^/      /'; F=$((F+1)); fi; }
out=$(swift build -c release 2>&1); rc=$?; ok "it builds" $rc "$out"
[ $rc = 0 ] || exit 1
[ "$(printf '%s' "$out" | grep -c 'Sources/TryIt.*warning:')" = 0 ]; ok "without a warning of its own" $? "$(printf '%s' "$out" | grep warning:)"
B="$(swift build -c release --show-bin-path)/TryItMCP"
swift test > "$T/test.log" 2>&1 & P=$!
out=$(xcrun swift "$HERE/check-cpu.swift" --mcp --seconds 20 -- "$B" 2>&1); ok "it is quiet while idle: $out" $? "$out"
out=$(printf '%s\n' '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18","capabilities":{},"clientInfo":{"name":"t","version":"1"}}}' '{"jsonrpc":"2.0","method":"notifications/initialized"}' '{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"hello_world","arguments":{"name":"Ada"}}}' | "$B" 2>&1); rc=$?
[ $rc = 0 ] && grep -qF 'Hello, Ada!' <<<"$out"; ok "it answers a call and ends with 0" $? "$out"
wait $P; ok "its test passes" $? "$(cat "$T/test.log")"
[ $F = 0 ] && echo "mcp-new-app template: passed"; [ $F = 0 ]
