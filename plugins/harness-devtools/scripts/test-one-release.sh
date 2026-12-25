#!/usr/bin/env bash
# Tests of one-release.sh (#108). Own git repositories and a gh stand-in that keeps releases in a folder; no network.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); H="$HERE/one-release.sh"; T=$(cd "$(mktemp -d)" && pwd -P); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0
ok() { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/      /'; }
run() { OUT=$(bash "$H" "$@" --dir "$T/w" 2>&1); RC=$?; }
want() { if [ "$RC" = "$2" ] && printf '%s' "$OUT" | grep -qF -- "$3"; then ok "$1"; else bad "$1 (exit $RC, wanted $2 and: $3)" "$OUT"; fi; }
is() { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got '$2', wanted '$3')"; fi; }

# gh: a release is a folder $T/rel/<tag> with its files, and a file .draft while it is one. $T/break names the command that fails.
cat > "$T/gh" <<'G'
#!/usr/bin/env bash
R="$PBM_TEST_ROOT/rel"; echo "$*" >> "$PBM_TEST_ROOT/calls"
[ "$(cat "$PBM_TEST_ROOT/break" 2>/dev/null)" != "$1 $2" ] || { echo "HTTP 502" >&2; exit 1; }
case "$1 $2" in
"api "*) [ "$(cat "$PBM_TEST_ROOT/break" 2>/dev/null)" != api ] || { echo "HTTP 502" >&2; exit 1; }
  t=$(printf '%s' "$*" | sed -E 's/.*tag_name == "([^"]*)".*/\1/'); [ -d "$R/$t" ] || exit 0
  [ -f "$R/$t/.draft" ] && echo draft || echo public; ls "$R/$t" ;;
"release view") ls "$R/$3" 2>/dev/null || exit 1 ;;
"release create") mkdir -p "$R/$3"; t=$3; shift 3; : > "$R/$t/.draft"; while [ -f "${1:-}" ]; do cp "$1" "$R/$t/"; shift; done ;;
"release upload") t=$3; shift 3; while [ -f "${1:-}" ]; do cp "$1" "$R/$t/"; shift; done ;;
"release download") while [ "$1" != --dir ]; do [ "$1" != download ] || t=$2; shift; done; cp "$R/$t/"* "$2/" ;;
"release edit") rm -f "$R/$3/.draft" ;;
esac
G
chmod 755 "$T/gh"; export PBM_GH="$T/gh" PBM_TEST=1 PBM_TEST_ROOT="$T" HOME="$T/home" ONE_RELEASE_ORIGIN="$T/o"; mkdir "$T/home" "$T/rel"
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.invalid GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.invalid
W() { git -C "$T/w" "$@"; }
O() { git --git-dir "$T/o.git" "$@"; }
config() { cat > "$T/w/.harness-release.json"; }
standard() { config <<'C'
{ "repository": "o/tool", "plugin_dir": "plugins/tool",
  "version_files": [{"path": "src.swift", "text": "let current = \"{version}\""}],
  "test": "test ! -f ../fail-test && echo tested >> ../order",
  "build": "echo \"binary $RELEASE_VERSION\" > \"$RELEASE_OUT/ToolMCP\"; echo sum > \"$RELEASE_OUT/ToolMCP.sha256\"; echo built >> ../order",
  "notarize": "test ! -f ../fail-notarize && echo notarized >> ../order",
  "assets": ["ToolMCP", "ToolMCP.sha256"] }
C
}
manifest() { printf '{\n  "name": "tool",\n  "version": "%s"\n}\n' "$1" > "$T/w/plugins/tool/.claude-plugin/plugin.json"; }
fresh() { # a repository at 1.2.0 with its release, and one change since
  rm -rf "$T/w" "$T/o.git" "$T/rel" "$T/calls" "$T/order" "$T/break" "$T/fail-test" "$T/fail-notarize"; mkdir "$T/rel"
  git init -q --bare -b main "$T/o.git"; git init -q -b main "$T/w"; W remote add origin "$T/o.git"
  mkdir -p "$T/w/plugins/tool/.claude-plugin" "$T/w/plugins/tool/bin"; standard; manifest 1.2.0
  printf 'struct V { static let current = "1.2.0" }\n' > "$T/w/src.swift"
  cat > "$T/w/plugins/tool/bin/tool-wrapper.sh" <<'X'
#!/usr/bin/env bash
REPO="o/tool"
RELEASE_ASSET="ToolMCP"
PLUGIN_JSON="${CLAUDE_PLUGIN_ROOT}/.claude-plugin/plugin.json"
DESIRED_VERSION=$(grep -oE '"version"[[:space:]]*:[[:space:]]*"[^"]+"' "$PLUGIN_JSON" | head -1 | sed -E 's/.*"([^"]+)"$/\1/')
curl -fsSL "https://github.com/$REPO/releases/download/v$DESIRED_VERSION/$RELEASE_ASSET" -o "$HOME/bin/ToolMCP"
X
  W add -A; W commit -qm "feat: first"; W tag v1.2.0; W push -q origin main v1.2.0
  mkdir "$T/rel/v1.2.0"; echo old > "$T/rel/v1.2.0/ToolMCP"; echo sum > "$T/rel/v1.2.0/ToolMCP.sha256"
  echo text > "$T/w/plugins/tool/SKILL.md"; W add -A; W commit -qm "${1:-fix: a skill}"; W push -q origin main
}
# git strips .git from the url it is compared with
main_of() { O rev-parse main; }

echo "== check"
fresh; run check;                          want "every number is the same and released" 0 "every number is 1.2.0"
# spec-example: one-release-for-binary-and-plugin / the numbers in the repository
manifest 1.3.0; run check;                 want "the plugin is ahead of the program: refused" 3 "src.swift has 1.2.0"
sed -i '' 's/1\.2\.0/1.3.0/' "$T/w/src.swift"; run check; want "both are ahead of the release: refused" 3 "v1.3.0 of o/tool is not published"
mkdir "$T/rel/v1.3.0"; echo x > "$T/rel/v1.3.0/ToolMCP"; run check; want "the release lacks a file: refused" 3 "lacks: ToolMCP.sha256"
echo x > "$T/rel/v1.3.0/ToolMCP.sha256"; : > "$T/rel/v1.3.0/.draft"; run check; want "the release is a draft: refused" 3 "is not published"
echo api > "$T/break"; run check;          want "GitHub does not answer: unknown, not refused and not a pass" 1 "RELEASE: unknown"
fresh; sed -i '' 's/^DESIRED_VERSION=.*/DESIRED_VERSION="1.1.0"/' "$T/w/plugins/tool/bin/tool-wrapper.sh"; run check
want "the wrapper downloads another number: refused" 3 "downloads 1.1.0 and the plugin is 1.2.0"

echo "== the configuration"
fresh; rm "$T/w/.harness-release.json"; run check; want "none" 3 "there is no .harness-release.json"
bad_conf() { standard; python3 - "$T/w/.harness-release.json" "$2" <<'P'
import json, sys
c = json.load(open(sys.argv[1])); exec(sys.argv[2]); json.dump(c, open(sys.argv[1], "w"))
P
run check; want "$1" 1 "$3"; }
bad_conf "an unknown key" 'c["asset"] = 1' "unknown keys: asset"
bad_conf "no build" 'del c["build"]' 'needs "build"'
bad_conf "a file outside the repository" 'c["version_files"][0]["path"] = "../x"' "is not a plain path"
bad_conf "a text that is there twice" 'open("'"$T"'/w/src.swift", "a").write("let current = \"1.2.0\"\n")' "has 2 places"
bad_conf "an asset that is a path" 'c["assets"] = ["../x"]' "list of different file names"

echo "== plan"
fresh; run plan;                           want "a fix is a patch step" 0 "next: 1.2.1"
want "…and the change is listed" 0 "fix: a skill"
fresh "feat(skill): more"; run plan;       want "a feature is a minor step" 0 "next: 1.3.0"
fresh "feat!: other"; run plan;            want "a breaking change is a major step" 0 "next: 2.0.0"
fresh; manifest 1.4.0; W commit -qam "docs: x"; W push -q origin main; run plan
# spec-example: one-release-for-binary-and-plugin / numbers that differ today
want "the numbers differ: the next one is above both" 0 "next: 1.4.1"
fresh; W reset -q --hard v1.2.0; W push -qf origin main; run plan; want "nothing changed" 3 "nothing changed since v1.2.0"

echo "== prepare"
fresh; BEFORE=$(main_of); run prepare;     want "ready" 0 "RELEASE: ready — v1.2.1"
want "…and what publish will do is said" 0 "pushes the tag v1.2.1, publishes ToolMCP ToolMCP.sha256 on o/tool, and pushes main"
is "the number is in the program" "$(grep -c '"1.2.1"' "$T/w/src.swift")" 1
is "the number is in the plugin" "$(grep -c '"version": "1.2.1"' "$T/w/plugins/tool/.claude-plugin/plugin.json")" 1
is "nothing is pushed" "$(main_of) $(O tag | tr '\n' ' ')" "$BEFORE v1.2.0 "
grep -qE '^release (create|upload|edit)' "$T/calls" 2>/dev/null && bad "a release was touched" || ok "no release is touched"
is "notarize did not run, because it sends the files away" "$(tr '\n' ' ' < "$T/order")" "tested built "
fresh; : > "$T/fail-test"; run prepare;    want "the test fails: it stops" 1 "test failed"
is "…before the build" "$(cat "$T/order" 2>/dev/null)" ""
rm "$T/fail-test"; run prepare;            want "run again: the same number and one commit" 0 "RELEASE: ready — v1.2.1"
is "…one release commit" "$(W rev-list --count origin/main..main)" 1
fresh; run prepare --version 1.2.0;        want "a number that is released: refused" 3 "tag v1.2.0 already"
fresh; run prepare --version 1.1.9;        want "a lower number: refused" 3 "not above every number in use"
fresh; run prepare --version 3.0.0;        want "a number that was chosen" 0 "v3.0.0"
fresh; echo x >> "$T/w/src.swift"; run prepare; want "changes that are not committed: refused" 3 "not committed"
fresh; W checkout -qb side; run prepare;   want "another branch: refused" 3 "releases are made on main"
fresh; W commit -q --allow-empty -m "fix: more"; run prepare; want "a commit that is not pushed: refused" 3 "not the same commit"
fresh; W remote set-url origin "$T/elsewhere"; cp -R "$T/o.git" "$T/elsewhere"; run prepare; want "origin is another repository: refused" 3 "names o/tool"; rm -rf "$T/elsewhere"
fresh; standard; sed -i '' 's/echo sum > [^;]*;/true;/' "$T/w/.harness-release.json"; W commit -qam "fix: conf"; W push -q origin main; run prepare
want "the build does not leave every file: stopped" 1 "did not put every file"
fresh; sed -i '' 's/echo built/echo y >> src.swift; echo built/' "$T/w/.harness-release.json"; W commit -qam "fix: conf"; W push -q origin main; run prepare
want "the build changes the repository: refused" 3 "changed the repository"

echo "== publish"
fresh; run publish --version 1.2.1;        want "not prepared: refused" 3 "is not prepared here"
run publish;                               want "without a number" 2 "needs --version"
# spec-example: one-release-for-binary-and-plugin / only a skill changed
run prepare; run publish --version 1.2.1;  want "only a skill changed: the binary is released again under the new number" 0 "RELEASE: ok — v1.2.1 is public"
is "the branch is pushed" "$(main_of)" "$(W rev-parse main)"
is "the tag is the release commit" "$(O rev-parse v1.2.1)" "$(W rev-parse main)"
is "the file is the one that was built" "$(cat "$T/rel/v1.2.1/ToolMCP")" "binary 1.2.1"
is "the release is public" "$(ls -A "$T/rel/v1.2.1" | tr '\n' ' ')" "ToolMCP ToolMCP.sha256 "
is "the order" "$(tr '\n' ' ' < "$T/order")" "tested built notarized "
run check;                                 want "check agrees" 0 "every number is 1.2.1"
run publish --version 1.2.1;               want "run again when all is done: nothing changes" 0 "RELEASE: ok"

# spec-example: one-release-for-binary-and-plugin / a step of publish fails
for b in "release create" "release download" "release edit"; do
  fresh; run prepare; B=$(main_of); echo "$b" > "$T/break"; run publish --version 1.2.1
  want "$b fails: stopped" 1 "run publish again"
  is "…and users still have the last version" "$(main_of)" "$B"
  rm "$T/break"; run publish --version 1.2.1; want "…run again: released" 0 "RELEASE: ok"
  is "…notarized once" "$(grep -c notarized "$T/order")" 1
done
fresh; run prepare; : > "$T/fail-notarize"; run publish --version 1.2.1; want "notarize fails: stopped" 1 "notarize failed"
is "…without a tag" "$(O tag | tr '\n' ' ')" "v1.2.0 "
fresh; run prepare; echo z > "$(W rev-parse --absolute-git-dir)/harness-release/v1.2.1/out/ToolMCP"; run publish --version 1.2.1
want "a built file was changed: refused" 3 "not the ones that were built"
fresh; run prepare; W commit -q --allow-empty -m "fix: late"; run publish --version 1.2.1; want "a commit after prepare: refused" 3 "changed after prepare"
fresh; run prepare; git clone -q "$T/o.git" "$T/x"; git -C "$T/x" commit -q --allow-empty -m "fix: other"; git -C "$T/x" push -q origin main; rm -rf "$T/x"
run publish --version 1.2.1;               want "origin moved after prepare: refused before anything is public" 3 "moved after prepare"
is "…without a tag" "$(O tag | tr '\n' ' ')" "v1.2.0 "
fresh; run prepare; O tag v1.2.1 main; run publish --version 1.2.1; want "the tag is another commit: refused" 3 "is another commit"
fresh; run prepare; mkdir "$T/rel/v1.2.1"; echo other > "$T/rel/v1.2.1/ToolMCP"; echo sum > "$T/rel/v1.2.1/ToolMCP.sha256"; run publish --version 1.2.1
want "a public release with other files is there: refused, and it is not changed" 3 "not the ones that were built"
is "…the file is as it was" "$(cat "$T/rel/v1.2.1/ToolMCP")" "other"

echo; echo "one-release: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
