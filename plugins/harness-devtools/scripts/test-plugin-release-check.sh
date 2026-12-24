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
export HOME="$T/home"; mkdir "$T/home"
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

# publish answers for the commit that a push sends, so every state here is committed. `state` starts from the published one.
state() { G reset -q --hard published; [ $# = 0 ] || manifest "$@"; G add -A; G commit -q --allow-empty -m state; }
commit() { G add -A; G commit -q --allow-empty -m "$1"; }

# spec-example: plugin-version-with-binary-pin / pin and version
echo "== publish"
state;             run publish --plugin-dir "$P" --base published; want "nothing changed" 0 "the pin is v2.0.0, as published"
state 1.4.0 2.1.0; run publish --plugin-dir "$P" --base published; want "the pin rose and the version did not: refused" 3 "PUBLISH: refused"
want "…and the number to raise is named" 3 'Set "version" in .claude-plugin/plugin.json to 1.4.1 or higher'
# spec-example: plugin-version-with-binary-pin / the raised version is not committed
manifest 1.4.1 2.1.0
run publish --plugin-dir "$P" --base published;  want "the raised version is only in the working tree: refused" 3 "did not rise"
want "…and the uncommitted change is named" 3 "not committed"
state 1.4.1 2.1.0; run publish --plugin-dir "$P" --base published; want "both rose" 0 "pin 2.0.0 → v2.1.0, plugin version 1.4.0 → 1.4.1"
manifest 1.4.1 9.9.9
run publish --plugin-dir "$P" --base published;  want "a later change that is not committed does not count" 0 "→ v2.1.0"
state 1.3.0 2.1.0; run publish --plugin-dir "$P" --base published; want "the version went down: refused" 3 "did not rise"
state 1.4.1 9.9.9; run publish --plugin-dir "$P" --base published; want "the pin names a release that does not exist: refused" 3 "publish the binary first"
state 1.4.1 2.5.0; run publish --plugin-dir "$P" --base published; want "the release lacks the file: refused" 3 "has no file named ToolMCP"
state 1.4.1 1.9.0; run publish --plugin-dir "$P" --base published; want "going back to an older binary is a changed pin and passes with a raised version" 0 "→ v1.9.0"
state 1.5.0 2.0.0; run publish --plugin-dir "$P" --base published; want "a version of the plugin's own, same pin" 0 "as published"
run publish --plugin-dir "$T/mp/plugins/shell" --base published; want "a plugin without a binary" 0 "pins no binary"
run publish --plugin-dir "$P";                   want "no upstream and no --base: unknown, not a pass" 1 "has no upstream"
run publish --plugin-dir "$P" --base nowhere;    want "an unknown base: unknown" 1 "is not a commit here"
UP=$(printf '%s' "$P" | tr '[:lower:]' '[:upper:]')
if [ -d "$UP" ]; then state 1.4.0 2.1.0; run publish --plugin-dir "$UP" --base published; want "the folder is written in other letters: the published plugin is still found" 3 "did not rise"; fi

echo "== a pin that cannot be read, or that is gone"
state; printf '{ "name": "tool", "version": "1.5.0" }\n' > "$P/.claude-plugin/plugin.json"; commit unreadable
run publish --plugin-dir "$P" --base published;  want "the pin cannot be read, its files changed, the version rose: ok, and what was not checked is said" 0 "NOT CHECKED"
printf '{ "name": "tool", "version": "1.4.0" }\n' > "$P/.claude-plugin/plugin.json"; commit unreadable
run publish --plugin-dir "$P" --base published;  want "…and with the same version: refused" 3 "the pin cannot be read, and the plugin version did not rise"
echo note > "$P/README.md"; commit note
run publish --plugin-dir "$P" --base HEAD~1;     want "an unreadable pin does not hold back a change to the text" 0 "as published"
state; sed -i '' 's#releases/download/v$DESIRED_VERSION/#releases/latest/download/#; /DESIRED_VERSION=/d' "$P/bin/tool-wrapper.sh"
printf '{ "name": "tool", "version": "1.4.0" }\n' > "$P/.claude-plugin/plugin.json"; commit latest
run publish --plugin-dir "$P" --base published;  want "the pin was taken out and the version did not rise: refused" 3 "did not rise"
state; rm "$P/bin/tool-wrapper.sh"; printf '{ "name": "tool", "version": "1.4.0" }\n' > "$P/.claude-plugin/plugin.json"; commit gone
run publish --plugin-dir "$P" --base published;  want "the wrapper is gone and the version did not rise: refused" 3 "did not rise"
state; mkdir "$P/lib"; G mv -k plugins/tool/bin/tool-wrapper.sh plugins/tool/lib/ensure.sh; commit lib; G branch -f lib
manifest 1.4.0 2.1.0; commit pin
run publish --plugin-dir "$P" --base lib;        want "the download stands in lib/, where the pin is not read: a changed file still needs a raised version" 3 "did not rise"
state; printf '{ "name": "tool", "version": "1.4.0", }\n' > "$P/.claude-plugin/plugin.json"; commit broken; G branch -f broken
manifest 1.4.0 2.1.0; commit pin
run publish --plugin-dir "$P" --base broken;     want "the published manifest cannot be read: unknown, not a new plugin" 1 "PUBLISH: unknown"
state; G mv plugins/tool/.claude-plugin/plugin.json plugins/tool/plugin.json
sed -i '' 's/"binary_version": "2.0.0"/"binary_version": "2.1.0"/' "$P/plugin.json"; commit moved
run publish --plugin-dir "$P" --base published;  want "the manifest moved: the published one is still found" 3 "(published 1.4.0"

echo "== two wrappers with pins of their own"
state; sed 's/"binary_version"/"binaryVersion"/; s/ToolMCP/Second/' "$P/bin/tool-wrapper.sh" > "$P/bin/second-wrapper.sh"
two() { printf '{ "name": "tool", "version": "%s", "binary_version": "%s", "binaryVersion": "%s" }\n' "$1" "$2" "$3" > "$P/.claude-plugin/plugin.json"; }
sed -i '' 's/) echo OtherFile/) echo OtherFile/; s/echo ToolMCP/printf "ToolMCP\\nSecond\\n"/' "$T/gh"
two 1.4.0 2.0.0 1.0.0; commit two; G branch -f two
run publish --plugin-dir "$P" --base two;        want "nothing changed" 0 "as published"
two 1.4.1 2.1.0 1.0.0; commit one-rose
run publish --plugin-dir "$P" --base two;        want "one pin rose with the version: both releases are checked" 0 "2 wrapper(s) checked"
two 1.4.0 2.0.0 1.1.0; commit other-rose
run publish --plugin-dir "$P" --base two;        want "the second pin rose and the version did not: refused" 3 "did not rise"
two 1.4.1 2.0.0 9.9.9; commit missing
run publish --plugin-dir "$P" --base two;        want "the second pin names a release that does not exist: refused" 3 "publish the binary first"

echo "== the release of a wrapper"
state; sed -i '' 's#^REPO=.*#REPO="${TOOL_REPO:-o/tool}"#' "$P/bin/tool-wrapper.sh"; manifest 1.4.1 2.1.0; commit override
# spec-example: plugin-version-with-binary-pin / the repository of the wrapper cannot be read
run publish --plugin-dir "$P" --base published;  want "the repository cannot be read: unknown, not a pass" 1 "give it with --repo"
run publish --plugin-dir "$P" --base published --repo o/tool; want "…and given by hand it is checked" 0 "1 wrapper(s) checked"
manifest 1.4.2 9.9.9; commit missing
run publish --plugin-dir "$P" --base published --repo o/tool; want "…for real" 3 "publish the binary first"
state; sed -i '' 's/"binary_version"/"version"/' "$P/bin/tool-wrapper.sh"; printf '{ "name": "tool", "version": "2.0.0" }\n' > "$P/.claude-plugin/plugin.json"; commit own; G branch -f own
printf '{ "name": "tool", "version": "9.9.9" }\n' > "$P/.claude-plugin/plugin.json"; commit text
run publish --plugin-dir "$P" --base own;        want "the plugin version is the pin and has no release: refused, with the way out" 3 "binary_version"
G reset -q --hard own; echo '# falls back to https://github.com/o/tool/releases/latest' > /dev/null
printf 'curl -fsSL "https://github.com/$REPO/releases/latest/download/$RELEASE_ASSET" -o "$HOME/bin/ToolMCP"\n' >> "$P/bin/tool-wrapper.sh"; commit fallback; G branch -f own
printf '{ "name": "tool", "version": "9.9.9" }\n' > "$P/.claude-plugin/plugin.json"; commit text
run publish --plugin-dir "$P" --base own;        want "…a wrapper that falls back to the last release may go out, and that is said" 0 "falls back to the last release"

G checkout -q --orphan empty; G rm -rqf . ; G commit -q --allow-empty -m empty; G checkout -q -B fresh; G checkout -q published -- .; commit new
run publish --plugin-dir "$P" --base empty;      want "a new plugin" 0 "(new plugin) → v2.0.0"
run publish --plugin-dir "$P" --base none;       want "nothing is published yet" 0 "(new plugin) → v2.0.0"
G checkout -qf main; G reset -q --hard published

echo "== a plugin at the top of its repository"
mkdir -p "$T/one/.claude-plugin" "$T/one/bin"; cp "$P/bin/tool-wrapper.sh" "$T/one/bin/"; cp "$P/.claude-plugin/plugin.json" "$T/one/.claude-plugin/"
O() { git -C "$T/one" -c user.name=t -c user.email=t@example.invalid "$@"; }
git init -q -b main "$T/one"; O add -A; O commit -qm base
sed -i '' 's/"binary_version": "2.0.0"/"binary_version": "2.1.0"/' "$T/one/.claude-plugin/plugin.json"; O commit -qam pin
run publish --plugin-dir "$T/one" --base HEAD~1; want "the pin rose and the version did not: refused" 3 "to 1.4.1 or higher"

# spec-example: plugin-version-with-binary-pin / the next version
echo "== next"
run next --version 6.1.0 --old-pin 6.1.0 --new-pin 6.2.0;  want "a plugin that shares the number of its binary" 0 "6.2.0"
run next --version 0.13.25 --old-pin 0.13.0 --new-pin 0.14.0; want "a plugin with versions of its own: one patch step" 0 "0.13.26"
run next --version 1.0 --old-pin 1.0.0 --new-pin 2.0.0;    want "not x.y.z" 2 "usage"

run next --version 2.0.0 --old-pin 2.0.0 --new-pin 1.9.0;  want "the pin goes back: the version still rises" 0 "2.0.1"

echo "== ships"
export MARKETPLACE_SEARCH_ROOT="$T"
# spec-example: plugin-version-with-binary-pin / one plugin ships the binary
run ships --repo o/tool;   want "the plugin that downloads from the repository" 0 "$(printf 'tool\tfx-mp\t%s' "$P")"
[ "$(printf '%s\n' "$OUT" | grep -c .)" = 1 ] && ok "…once, and no other plugin" || bad "more than one line" "$OUT"
run ships --repo O/Tool;   want "GitHub does not tell names apart by case" 0 "fx-mp"
run ships --repo o/other;  if [ "$RC" = 0 ] && [ -z "$OUT" ]; then ok "no plugin ships it: exit 0 and no line"; else bad "no plugin ships it (exit $RC)" "$OUT"; fi
git clone -q "$T/mp" "$T/mp2"
run ships --repo o/tool;   [ "$RC" = 0 ] && [ "$(printf '%s\n' "$OUT" | grep -c 'tool')" = 1 ] && ok "two checkouts of one marketplace: the plugin is named once" || bad "two checkouts (exit $RC)" "$OUT"
rm -rf "$T/mp2"
# spec-example: plugin-version-with-binary-pin / the download site cannot be read
sed -i '' 's#^REPO=.*#REPO="${TOOL_REPO:-o/tool}"#' "$P/bin/tool-wrapper.sh"
run ships --repo o/tool;   want "the download site cannot be read and the file names the repository: listed" 0 "$(printf 'tool\tfx-mp\t')"
run ships --repo o/tools;  if [ "$RC" = 0 ] && [ -z "$OUT" ]; then ok "…another repository whose name starts the same: not listed"; else bad "o/tools (exit $RC)" "$OUT"; fi
run ships --repo x/tool;   want "…the same name of another owner: not listed, but the plugin is named" 3 "cannot be read: tool (fx-mp)"
printf '%s\n' "$OUT" | grep -q "$(printf '^tool\t')" && bad "listed for another repository" "$OUT" || ok "…and no line on stdout"
mkdir "$P/lib"; mv "$P/bin/tool-wrapper.sh" "$P/lib/ensure.sh"
run ships --repo o/tool;   want "the download stands in lib/: listed" 0 "$(printf 'tool\tfx-mp\t')"
MARKETPLACE_SEARCH_ROOT="$T/none" run ships --repo o/tool; want "no marketplace could be read: unknown, not none" 1 "no marketplace"
# spec-example: plugin-version-with-binary-pin / only an installed copy is here
mkdir -p "$HOME/.claude/plugins/marketplaces"; G reset -q --hard published; G clean -qfd; cp -R "$T/mp" "$HOME/.claude/plugins/marketplaces/fx-mp"
MARKETPLACE_SEARCH_ROOT="$T/none" run ships --repo o/tool; want "only an installed copy is here: listed" 0 "$(printf 'tool\tfx-mp\t')"
want "…and that its source was not found is said" 0 "only the installed copy"
run ships --repo o/tool;   [ "$(printf '%s\n' "$OUT" | grep -c .)" = 1 ] && ok "a source checkout is here too: one line, and no note" || bad "installed and source" "$OUT"
G reset -q --hard published; G clean -qfd

echo; echo "plugin-release-check: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
