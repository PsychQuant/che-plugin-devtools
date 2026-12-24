#!/usr/bin/env bash
# Tests of plugin-release-check.sh (#108). Own git repositories and a gh stand-in; no network.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); H="$HERE/plugin-release-check.sh"; T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/      /'; }
run() { OUT=$(bash "$H" "$@" 2>&1); RC=$?; }
want() { if [ "$RC" = "$2" ] && printf '%s' "$OUT" | grep -qF -- "$3"; then ok "$1"; else bad "$1 (exit $RC, wanted $2 and: $3)" "$OUT"; fi; }

cat > "$T/gh" <<'G'
#!/usr/bin/env bash
case "$3" in *9.9.9) exit 1 ;; v2.5.0) echo OtherFile ;; *) echo ToolMCP ;; esac
G
chmod 755 "$T/gh"; export PBM_GH="$T/gh" PBM_TEST=1 PBM_TEST_ROOT="$T"; mkdir "$T/here"; cd "$T/here" || exit 1
G() { git -C "$T/mp" -c user.name=t -c user.email=t@example.invalid "$@"; }
manifest() { printf '{\n  "name": "tool",\n  "version": "%s",\n  "binary_version": "%s"\n}\n' "$1" "$2" > "$T/mp/plugins/tool/.claude-plugin/plugin.json"; }
mkdir -p "$T/mp/.claude-plugin" "$T/mp/plugins/tool/.claude-plugin" "$T/mp/plugins/tool/bin" "$T/mp/plugins/shell/.claude-plugin"
printf '{"name":"fx-mp","plugins":[{"name":"tool","source":"./plugins/tool"},{"name":"shell","source":"./plugins/shell"}]}\n' > "$T/mp/.claude-plugin/marketplace.json"
printf '{"name":"shell","version":"1.0.0"}\n' > "$T/mp/plugins/shell/.claude-plugin/plugin.json"
cat > "$T/mp/plugins/tool/bin/tool-wrapper.sh" <<'W'
#!/usr/bin/env bash
REPO="o/tool"
RELEASE_ASSET="ToolMCP"
PLUGIN_JSON="${CLAUDE_PLUGIN_ROOT}/.claude-plugin/plugin.json"
DESIRED_VERSION=$(grep -oE '"binary_version"[[:space:]]*:[[:space:]]*"[^"]+"' "$PLUGIN_JSON" | head -1 | sed -E 's/.*"([^"]+)"$/\1/')
curl -fsSL "https://github.com/$REPO/releases/download/v$DESIRED_VERSION/$RELEASE_ASSET" -o "$HOME/bin/ToolMCP"
W
manifest 1.4.0 2.0.0
git init -q -b main "$T/mp"; G add -A; G commit -qm base; G branch published
P="$T/mp/plugins/tool"

# spec-example: plugin-version-with-binary-pin / pin and version
echo "== publish"
run publish --plugin-dir "$P" --base published;  want "nothing changed" 0 "the pin is v2.0.0, as published"
manifest 1.4.0 2.1.0
run publish --plugin-dir "$P" --base published;  want "the pin rose and the version did not: refused" 3 "PUBLISH: refused"
want "…and the number to raise is named" 3 'Set "version" in .claude-plugin/plugin.json to 1.4.1 or higher'
G add -A; G commit -qm pin
run publish --plugin-dir "$P" --base published;  want "a committed pin is refused too" 3 "did not rise"
manifest 1.4.1 2.1.0
run publish --plugin-dir "$P" --base published;  want "both rose" 0 "pin 2.0.0 → v2.1.0, plugin version 1.4.0 → 1.4.1"
manifest 1.3.0 2.1.0
run publish --plugin-dir "$P" --base published;  want "the version went down: refused" 3 "did not rise"
manifest 1.4.1 9.9.9
run publish --plugin-dir "$P" --base published;  want "the pin names a release that does not exist: refused" 3 "publish the binary first"
manifest 1.4.1 2.5.0
run publish --plugin-dir "$P" --base published;  want "the release lacks the file: refused" 3 "has no file named ToolMCP"
manifest 1.4.1 1.9.0
run publish --plugin-dir "$P" --base published;  want "going back to an older binary is a changed pin and passes with a raised version" 0 "→ v1.9.0"
manifest 1.5.0 2.0.0
run publish --plugin-dir "$P" --base published;  want "a version of the plugin's own, same pin" 0 "as published"
run publish --plugin-dir "$T/mp/plugins/shell" --base published; want "a plugin without a binary" 0 "pins no binary"
run publish --plugin-dir "$P";                   want "no upstream and no --base: unknown, not a pass" 1 "has no upstream"
run publish --plugin-dir "$P" --base nowhere;    want "an unknown base: unknown" 1 "is not a commit here"
printf '{ "name": "tool", "version": "1.5.0" }\n' > "$P/.claude-plugin/plugin.json"
run publish --plugin-dir "$P" --base published;  want "the pin cannot be read, its files changed, the version rose: ok, and said" 0 "the plugin version rose (1.4.0 → 1.5.0)"
printf '{ "name": "tool", "version": "1.4.0" }\n' > "$P/.claude-plugin/plugin.json"
run publish --plugin-dir "$P" --base published;  want "…and with the same version: refused" 3 "the pin cannot be read, and the plugin version did not rise"
G add -A; G commit -qm unreadable; echo note > "$P/README.md"
run publish --plugin-dir "$P" --base HEAD;       want "an unreadable pin does not hold back a change elsewhere" 0 "the files that hold it are as published"
rm "$P/README.md"
G checkout -q --orphan empty; G rm -rqf --cached . ; G commit -q --allow-empty -m empty; manifest 1.0.0 2.0.0
run publish --plugin-dir "$P" --base empty;      want "a new plugin" 0 "(new plugin) → v2.0.0"

echo "== a plugin at the top of its repository"
mkdir -p "$T/one/.claude-plugin" "$T/one/bin"; cp "$P/bin/tool-wrapper.sh" "$T/one/bin/"; cp "$P/.claude-plugin/plugin.json" "$T/one/.claude-plugin/"
git init -q -b main "$T/one"; git -C "$T/one" add -A; git -C "$T/one" -c user.name=t -c user.email=t@example.invalid commit -qm base
sed -i '' 's/"binary_version": "2.0.0"/"binary_version": "2.1.0"/' "$T/one/.claude-plugin/plugin.json"
run publish --plugin-dir "$T/one" --base HEAD;   want "the pin rose and the version did not: refused" 3 "to 1.0.1 or higher"

# spec-example: plugin-version-with-binary-pin / the next version
echo "== next"
run next --version 6.1.0 --old-pin 6.1.0 --new-pin 6.2.0;  want "a plugin that shares the number of its binary" 0 "6.2.0"
run next --version 0.13.25 --old-pin 0.13.0 --new-pin 0.14.0; want "a plugin with versions of its own: one patch step" 0 "0.13.26"
run next --version 1.0 --old-pin 1.0.0 --new-pin 2.0.0;    want "not x.y.z" 2 "usage"

echo "== ships"
G checkout -qf main 2>/dev/null
export MARKETPLACE_SEARCH_ROOT="$T"
# spec-example: plugin-version-with-binary-pin / one plugin ships the binary
run ships --repo o/tool;   want "the plugin that downloads from the repository" 0 "$(printf 'tool\tfx-mp\t%s' "$P")"
[ "$(printf '%s\n' "$OUT" | grep -c .)" = 1 ] && ok "…once, and no other plugin" || bad "more than one line" "$OUT"
run ships --repo O/Tool;   want "GitHub does not tell names apart by case" 0 "fx-mp"
run ships --repo o/other;  if [ "$RC" = 0 ] && [ -z "$OUT" ]; then ok "no plugin ships it: exit 0 and no line"; else bad "no plugin ships it (exit $RC)" "$OUT"; fi

echo; echo "plugin-release-check: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
