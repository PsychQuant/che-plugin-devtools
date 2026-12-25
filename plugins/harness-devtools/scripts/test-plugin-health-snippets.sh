#!/bin/bash
# Smoke test for plugin-health Phase 3 (#26 item 2): the version-sync block is pulled out of
# SKILL.md as written and run against a throwaway marketplace under a temp search root.
# Nothing under the real ~/Developer is read.
#
# Run: bash plugins/harness-devtools/scripts/test-plugin-health-snippets.sh [shell]   (default bash; zsh also works)
set -u
SH="${1:-bash}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLUGIN_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
PASS=0; FAIL=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/      | /' | head -10; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (missing [$3])" "$2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found [$3])" "$2" ;; *) ok "$1" ;; esac; }
same()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$3], got [$2])"; fi; }
command -v "$SH" >/dev/null 2>&1 || { echo "skipped: no $SH on this machine"; exit 0; }

# the one ```bash block of SKILL.md that builds mp_versions
python3 -I - "$PLUGIN_ROOT/skills/plugin-health/SKILL.md" 'mp_versions' > "$T/phase3.sh" <<'PY'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
blocks = [b for b in re.findall(r"```bash\n(.*?)```", s, re.S) if sys.argv[2] in b]
if len(blocks) != 1:
    sys.exit(f"{len(blocks)} bash blocks contain {sys.argv[2]!r}")
sys.stdout.write(blocks[0])
PY
[ -s "$T/phase3.sh" ] && ok "found the Phase 3 block" || bad "Phase 3 block not found"

# fixture marketplace: the block looks for the one named psychquant-claude-plugins
M="$T/Developer/psychquant-claude-plugins"
plugin() { mkdir -p "$M/plugins/$1/.claude-plugin"; printf '{"name":"%s","version":"%s"}\n' "$1" "$2" > "$M/plugins/$1/.claude-plugin/plugin.json"; }
manifest() { mkdir -p "$M/.claude-plugin"; printf '{"name":"psychquant-claude-plugins","owner":{"name":"fx"},"plugins":[%s]}\n' "$1" > "$M/.claude-plugin/marketplace.json"; }
run() {
  OUT=$(HOME="$T" MARKETPLACE_SEARCH_ROOT="$T/Developer" XDG_STATE_HOME="$T/state" CLAUDE_PLUGIN_ROOT="$PLUGIN_ROOT" \
        "$SH" "$T/phase3.sh" 2>&1); RC=$?
}
plugin alpha 1.0.0; plugin beta 1.1.0; plugin gamma 0.3.0; plugin delta 2.0.0
mkdir -p "$M/plugins/not-a-plugin"

echo "every entry has a version ($SH)"
manifest '{"name":"alpha","source":"./plugins/alpha","version":"1.0.0"},{"name":"beta","source":"./plugins/beta","version":"1.0.0"},{"name":"gamma","source":"./plugins/gamma","version":"0.3.0"}'
run
same  "exit 0" "$RC" "0"
has   "in sync" "$OUT" "✓  alpha: v1.0.0"
has   "version drift names both sides" "$OUT" "⚠️  beta: plugin.json=1.1.0 marketplace.json=1.0.0"
has   "not listed in marketplace.json" "$OUT" "⚠️  delta: v2.0.0 — not in marketplace.json"
hasnt "a directory without plugin.json is skipped" "$OUT" "not-a-plugin"

echo "one entry has no version (#26 item 2)"
manifest '{"name":"alpha","source":"./plugins/alpha","version":"1.0.0"},{"name":"beta","source":"./plugins/beta","version":"1.0.0"},{"name":"gamma","source":"./plugins/gamma"}'
run
same  "exit 0" "$RC" "0"
hasnt "no traceback" "$OUT" "Traceback"
hasnt "no KeyError" "$OUT" "KeyError"
has   "the entry without version gets its own line" "$OUT" "⚠️  gamma: v0.3.0 — marketplace.json entry has no version"
hasnt "…which is not the not-in-marketplace line" "$OUT" "gamma: v0.3.0 — not in marketplace.json"
hasnt "…and not a drift line against None" "$OUT" "marketplace.json=None"
has   "the other plugins are still reported: in sync" "$OUT" "✓  alpha: v1.0.0"
has   "the other plugins are still reported: drift" "$OUT" "⚠️  beta: plugin.json=1.1.0 marketplace.json=1.0.0"
has   "the other plugins are still reported: not listed" "$OUT" "⚠️  delta: v2.0.0 — not in marketplace.json"
same  "one line per plugin, nothing else" "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "4"

echo
echo "PASS: $PASS   FAIL: $FAIL  ($SH)"
[ "$FAIL" -eq 0 ]
