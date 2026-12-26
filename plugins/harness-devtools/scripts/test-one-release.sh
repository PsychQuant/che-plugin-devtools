#!/usr/bin/env bash
# Tests of one-release.sh (#108). Own git repositories and a gh stand-in that keeps releases in a folder; no network.
# Without an argument the five parts run at the same time: read, prepare, plugin, publish, recover.
set -uo pipefail
PART="${1:-}"; PARTS="read prepare plugin publish recover"
if [ -z "$PART" ]; then
  L=$(mktemp -d); trap 'rm -rf "$L"' EXIT; RC=0
  for p in $PARTS; do bash "$0" "$p" > "$L/$p" 2>&1 & echo $! > "$L/$p.pid"; done
  for p in $PARTS; do wait "$(cat "$L/$p.pid")" || RC=1; grep -v '^one-release: ' "$L/$p"; done
  (cd "$L" && cat $PARTS) | awk '/^one-release: [0-9]+ passed/ { p += $2; f += $4; n++ } END { print "one-release: " p + 0 " passed, " f + 0 " failed"; exit !(n == 5) }' || { echo "a part did not end"; RC=1; }
  exit "$RC"
fi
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
  case "$*" in *"/contents/"*) cat "$PBM_TEST_ROOT/published" 2>/dev/null || { echo "HTTP 404" >&2; exit 1; }; exit 0 ;; esac
  t=$(printf '%s' "$*" | sed -E 's/.*tag_name == "([^"]*)".*/\1/'); [ -d "$R/$t" ] || exit 0
  [ -f "$R/$t/.draft" ] && echo draft || echo public; ls "$R/$t" ;;
"release list") for t in $(ls "$R" | sort -Vr); do [ -f "$R/$t/.draft" ] || { echo "$t"; break; }; done ;;
"release view") ls "$R/$3" 2>/dev/null || exit 1 ;;
"release create") mkdir -p "$R/$3"; t=$3; shift 3; : > "$R/$t/.draft"; while [ -f "${1:-}" ]; do cp "$1" "$R/$t/"; shift; done ;;
"release upload") t=$3; shift 3; while [ -f "${1:-}" ]; do cp "$1" "$R/$t/"; shift; done ;;
"release download") while [ "$1" != --dir ]; do [ "$1" != download ] || t=$2; shift; done; mkdir -p "$2"; cp "$R/$t/"* "$2/" ;;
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
  printf 'struct V { static let current = "1.2.0" }\n\n\n\n\n// more\n' > "$T/w/src.swift"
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

if [ "$PART" = read ]; then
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

bad_conf "idle names a file that is not an asset" 'c["idle"] = [{"asset": "x", "as": "mcp"}]' 'an entry of "idle"'
bad_conf "idle has both a file and a command" 'c["idle"] = [{"asset": "ToolMCP", "command": ["x"], "as": "mcp"}]' 'an entry of "idle"'
bad_conf "idle measures for no time" 'c["idle"] = [{"asset": "ToolMCP", "as": "mcp", "seconds": 0}]' '"seconds" in "idle"'
bad_conf "idle does not say how to start it" 'c["idle"] = [{"asset": "ToolMCP"}]' 'an entry of "idle"'

echo "== plan"
fresh; run plan;                           want "a fix is a patch step" 0 "next: 1.2.1"
want "…and the change is listed" 0 "fix: a skill"
fresh "feat(skill): more"; run plan;       want "a feature is a minor step" 0 "next: 1.3.0"
fresh "feat!: other"; run plan;            want "a breaking change is a major step" 0 "next: 2.0.0"
fresh "$(printf 'Tools (#7)\n\n* feat!: other\n\n* fix: x')"; run plan; want "a squashed pull request: its list counts" 0 "next: 2.0.0"
fresh "$(printf 'feat: first line\n\n'; awk 'BEGIN { for (i = 0; i < 6000; i++) print "a line of a long message " i }')"; run plan; want "a long log: the feature is found" 0 "next: 1.3.0"
fresh; manifest 1.4.0; W commit -qam "docs: x"; W push -q origin main; run plan
# spec-example: one-release-for-binary-and-plugin / numbers that differ today
want "the numbers differ: the next one is above both" 0 "next: 1.4.1"
fresh; W reset -q --hard v1.2.0; W push -qf origin main; run plan; want "nothing changed" 3 "nothing changed here since v1.2.0"
fi

if [ "$PART" = prepare ]; then
echo "== prepare"
fresh; BEFORE=$(main_of); run prepare;     want "ready" 0 "RELEASE: ready — v1.2.1"
want "…and what publish will do is said" 0 "pushes the tag v1.2.1, publishes ToolMCP ToolMCP.sha256 on o/tool, and pushes main"
want "nothing is named in idle: that is said" 0 "idle: not measured"
K=refs/harness-release/v1.2.1
is "the number is in the program" "$(W show $K:src.swift | grep -c '"1.2.1"')" 1
is "the number is in the plugin" "$(W show $K:plugins/tool/.claude-plugin/plugin.json | grep -c '"version": "1.2.1"')" 1
same_as_before() { is "$1" "$(W rev-parse main) $(W status --porcelain) $(grep -c '1\.2\.0' "$T/w/src.swift")" "$(main_of)  1"; }
same_as_before "…and the branch and the files here are as before"
is "nothing is pushed" "$(main_of) $(O tag | tr '\n' ' ')" "$BEFORE v1.2.0 "
grep -qE '^release (create|upload|edit)' "$T/calls" 2>/dev/null && bad "a release was touched" || ok "no release is touched"
is "notarize did not run, because it sends the files away" "$(tr '\n' ' ' < "$T/order")" "tested built "
# spec-example: one-release-for-binary-and-plugin / a test finds a mistake
fresh; : > "$T/fail-test"; run prepare;    want "the test fails: it stops" 1 "test failed"
is "…before the build" "$(cat "$T/order" 2>/dev/null)" ""
same_as_before "…and the branch and the files are as before"
rm "$T/fail-test"; echo right >> "$T/w/plugins/tool/SKILL.md"; W commit -qam "fix: what the test found"; W push -q origin main
run prepare;                               want "the mistake is put right and pushed: the same number" 0 "RELEASE: ready — v1.2.1"
run prepare;                               want "run again: the same number" 0 "RELEASE: ready — v1.2.1"
run prepare --version 1.3.0;               want "another number after prepare" 0 "RELEASE: ready — v1.3.0"
run plan;                                  want "plan still starts from what is released" 0 "next: 1.2.1"
building() { sed -i '' "s#echo built#$1; echo built#" "$T/w/.harness-release.json"; W commit -qam "fix: conf"; W push -q origin main; }
fresh; building 'git push -q origin main; git rev-parse main > ../seen'; B=$(main_of); run prepare; want "a push while the build runs" 0 "RELEASE: ready"
is "…sends nothing, because the branch never has the number" "$(main_of) $(cat "$T/seen")" "$B $B"
fresh; building 'kill -INT $PPID; sleep 1'; run prepare; same_as_before "stopped while the build runs: as before"
fresh; building 'kill -9 $PPID; sleep 1'; run prepare; is "killed: the number is still in the files" "$(grep -c '1\.2\.1' "$T/w/src.swift")" 1
run plan; want "…and the next command puts them back" 0 "put back the files of a prepare that was stopped"; same_as_before "…as before"
fresh; building 'test $(git show $RELEASE_COMMIT:src.swift | grep -c 1.2.1)$(git show HEAD:src.swift | grep -c 1.2.1) = 10'; run prepare; want "a build from a clean copy gets the commit that has the number" 0 "RELEASE: ready"
fresh; building 'echo x >> plugins/tool/SKILL.md; kill -9 $PPID; sleep 1'; run prepare; run prepare; want "killed, and another file was changed: the number goes, that file stays" 3 "put back the files"
is "…so the usual commit does not take the number along" "$(grep -c '1\.2\.1' "$T/w/src.swift") $(W status --porcelain)" "0  M plugins/tool/SKILL.md"
fresh; building 'kill -9 $PPID; sleep 1'; run prepare; echo '// mine' >> "$T/w/src.swift"; run prepare; want "…but not when somebody worked in them: it says what to set back" 3 "set it back before you commit: src.swift to 1.2.0"
is "…that work stays" "$(tail -1 "$T/w/src.swift")" "// mine"
fresh; building 'bash \\"$RUN_AGAIN\\" plan > ../second'; export RUN_AGAIN="$H"; run prepare; want "a second command while prepare runs does not disturb it" 0 "RELEASE: ready"
grep -q "is running here" "$T/second" && ok "…and is refused" || bad "…and is refused" "$(cat "$T/second")"
fresh; building 'git checkout -q -b topic'; run prepare; same_as_before "another branch is checked out while the build runs: main never had the number"
fresh; sed -i '' 's/1\.2\.0/1.2.1/' "$T/w/src.swift"; W commit -qam "fix: mine"; run prepare; want "a number that somebody wrote by hand: it does not say to push" 3 "set it back first: src.swift to 1.2.0"
fresh; rm -rf "$T/x"; git clone -q "$T/o.git" "$T/x"; git -C "$T/x" commit -q --allow-empty -m "fix: other"; git -C "$T/x" push -q origin main; run prepare; want "origin is ahead" 3 "pull first"; rm -rf "$T/x"
fresh; building "git commit -qam 'fix: meanwhile'"; run prepare; want "a commit while the build runs takes the number along: that is said, and nothing is prepared" 1 "Do not push it before you set it back to 1.2.0"
is "…and it is not dropped" "$(W log -1 --format=%s)" "fix: meanwhile"
fresh; building "echo more >> src.swift; git commit -qam 'fix: meanwhile'"; run prepare; want "…also when that commit has more in the same file" 3 "Do not push it before you set it back to 1.2.0"
fresh; sed -i '' 's/"test": "[^"]*"/"test": "mv .harness-release.json ..\/away"/' "$T/w/.harness-release.json"; W commit -qam "fix: conf"; W push -q origin main; run prepare
want "the configuration cannot be read when build is due: stopped, not skipped" 1 "build could not be read"
# A server in Python: quiet, busy after tools/list, or one that does not start.
serves() { # <what it does after tools/list, or before it starts> <the entry of idle>
  fresh; cat > "$T/server" <<P
#!/usr/bin/env python3
import json, sys
$3
for line in open(0, "rb", buffering=0):
    m = json.loads(line)
    if "id" in m: print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": {}}), flush=True)
    if m["method"] == "tools/list":
        $1
P
  python3 - "$T/w/.harness-release.json" "$2" <<'P'
import json, sys
c = json.load(open(sys.argv[1])); c["idle"] = [{"seconds": 2, **e} for e in json.loads(sys.argv[2])]; c["build"] = 'cp ../server "$RELEASE_OUT/ToolMCP"; echo sum > "$RELEASE_OUT/ToolMCP.sha256"'
json.dump(c, open(sys.argv[1], "w"))
P
  W commit -qam "fix: conf"; W push -q origin main; run prepare "${@:4}"; }
I='[{"asset": "ToolMCP", "as": "mcp"}]'
serves pass "$I" "";                       want "a server that is quiet while idle" 0 "RELEASE: ready"
want "…and its number is shown" 0 "of a core while idle"
serves "while True: pass" "$I" "";         want "a server that uses the processor while idle: refused" 3 "ToolMCP uses the processor while idle"
same_as_before "…and the branch and the files are as before"
serves pass "$I" "sys.exit('no key')";     want "a server that does not start: not measured is no pass" 1 "could not be measured"
want "…and its own words are shown" 1 "no key"
serves pass '[{"asset": "ToolMCP", "as": "run", "arguments": ["serve", "a b"]}]' "assert sys.argv[1:] == ['serve', 'a b'], sys.argv"; want "another program, with its arguments" 0 "RELEASE: ready"
serves pass '[{"asset": "ToolMCP", "as": "run", "arguments": ["", "x", ""]}]' "assert sys.argv[1:] == ['', 'x', ''], sys.argv"; want "…also when one is empty" 0 "RELEASE: ready"
serves pass "$I" "open('cache.db', 'w').write('x')"; want "a server that writes into its folder" 0 "RELEASE: ready"
is "…leaves nothing in the repository" "$(W status --porcelain)" ""
serves pass '[{"command": ["python3", "tool.py", "a b"], "as": "mcp"}]' ""; want "a command that is not there" 1 "could not be measured"
fresh; cp "$T/server" "$T/w/tool.py"; W add -A; python3 - "$T/w/.harness-release.json" <<'P'
import json, sys
c = json.load(open(sys.argv[1])); c["idle"] = [{"command": ["python3", "tool.py"], "as": "mcp", "seconds": 2}, {"command": ["cat"], "as": "run", "seconds": 2}]; json.dump(c, open(sys.argv[1], "w"))
P
W commit -qam "fix: conf"; W push -q origin main; run prepare; want "a server that is no file of the release, and a second entry" 0 "RELEASE: ready"
is "…both were measured" "$(printf '%s\n' "$OUT" | grep -c 'of a core while idle')" 2
serves "while True: pass" "$I" "" --accept-idle-cpu; want "a user who has seen the number goes on" 0 "RELEASE: ready"
want "…and it is said" 0 "ToolMCP is accepted as it is"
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
want "the build changes the repository: refused" 3 "the repository changed while test and build ran"
want "…a version file: the number is still here, and that is said" 3 "(before: 1.2.0): src.swift"
fresh; sed -i '' 's/echo built/echo y >> plugins\/tool\/SKILL.md; echo built/' "$T/w/.harness-release.json"; W commit -qam "fix: conf"; W push -q origin main; run prepare
case "$OUT" in *"Could not be put back"*) bad "another file: it says that the number is still here" "$OUT" ;; *) ok "another file: nothing is said about the number, which is gone" ;; esac
is "…and that file stays" "$(W status --porcelain) $(grep -c '1\.2\.0' "$T/w/src.swift")" " M plugins/tool/SKILL.md 1"

fi
if [ "$PART" = plugin ]; then
echo "== what the wrapper downloads, and the marketplace"
wrapper() { sed -i '' "$1" "$T/w/plugins/tool/bin/tool-wrapper.sh"; }
fresh; wrapper 's#REPO="o/tool"#REPO="old/tool"#'; run check; want "from another repository: refused" 3 "downloads from old/tool"
fresh; wrapper 's#="ToolMCP"#="OtherMCP"#'; run check; want "a file that the release does not have: refused" 3 "OtherMCP, which is not in"
market() { mkdir -p "$T/w/.claude-plugin"; printf '{ "name": "m", "plugins": [ { "name": "tool", "source": "./plugins/tool"%s } ] }\n' "$1" > "$T/w/.claude-plugin/marketplace.json"; }
fresh; market '';                      run check; want "the marketplace entry has no version, which plugin-update would add: refused" 3 "has no version"
market ', "version": "1.1.0"';         run check; want "…or another one: refused" 3 "has 1.1.0"
market ', "version": "1.2.0"';         run check; want "…or the same: ok" 0 "every number is 1.2.0"

fresh; echo 'v = "1.2.0"' > "$T/w/new.txt"; python3 -I - "$T/w/.harness-release.json" <<'P'
import json, sys
c = json.load(open(sys.argv[1])); c["version_files"].append({"path": "new.txt", "text": "v = \"{version}\""}); json.dump(c, open(sys.argv[1], "w"))
P
W add -A; W commit -qm "fix: a new place"; run prepare; want "a new place in the configuration is not a changed number" 3 "push or pull first"

echo "== the signature of a program (#107)"
program() { # <old> <new>: the last release has <old>, and build makes <new>
  fresh; cp "$1" "$T/rel/v1.2.0/ToolMCP"; cp "$2" "$T/new-program"
  sed -i '' 's#echo \\"binary $RELEASE_VERSION\\" > #cp ../new-program #' "$T/w/.harness-release.json"; W commit -qam "fix: conf"; W push -q origin main; }
cp /usr/bin/true "$T/p1"; cp /usr/bin/true "$T/p2"; codesign -f -s - "$T/p2" 2>/dev/null
program "$T/p1" "$T/p1"; run prepare;      want "the same signature" 0 "IDENTITY: same"
program "$T/p1" "$T/p2"; run prepare;      want "another one: refused" 3 "would lose the permissions"
is "…nothing to push" "$(W rev-parse main) $(W status --porcelain)" "$(main_of) "
run prepare --new-identity;                want "…unless it is meant" 0 "RELEASE: ready"
program "$T/p1" "$T/p1"; rm "$T/rel/v1.2.0/ToolMCP"; run prepare; want "the last release has no such file: not a pass" 1 "has no file named ToolMCP"
run prepare --new-identity;                want "…unless the file is new" 0 "RELEASE: ready"

echo "== a plugin in another repository"
away() { fresh; sed -i '' 's# "plugin_dir": "plugins/tool",##' "$T/w/.harness-release.json"; W commit -qam "fix: conf"; W push -q origin main; mkdir -p "$T/home/Developer/m/.claude-plugin"
  rm -rf "$T/home/Developer/m/plugins"; cp -R "$T/w/plugins" "$T/home/Developer/m/plugins"
  printf '{ "name": "m", "plugins": [ { "name": "tool", "source": "./plugins/tool" } ] }\n' > "$T/home/Developer/m/.claude-plugin/marketplace.json"
  sed -i '' 's/1\.2\.0/1.14.0/' "$T/home/Developer/m/plugins/tool/.claude-plugin/plugin.json"; git init -q "$T/home/Developer/m"; }
away; run plan;                            want "its version counts: the next number is above it" 0 "next: 1.14.1"
want "…and it is named" 0 "plugin tool of m has 1.14.0"
run prepare --version 1.2.1;               want "a number that is not above it: refused" 3 "the highest is 1.14.0"
away; W tag v1.2.1; W push -q origin v1.2.1; run plan; want "only that plugin changed: it says how the binary is released again" 3 "prepare --version 1.14.1"
run prepare --version 1.14.1;              want "…and that works" 0 "RELEASE: ready — v1.14.1"
away; git -C "$T/home/Developer/m" remote add origin https://github.com/o/m.git; echo '{"name":"tool","version":"1.20.0"}' > "$T/published"; run plan
want "this checkout of the plugin is old: the published version counts" 0 "next: 1.20.1"; rm "$T/published"
away; run plan;                            want "the published version cannot be read: said, with the name" 0 "the version of tool (m)"
away; rm -rf "$T/home/Developer"; run plan; want "it is not on this computer: said, not guessed" 0 "note: .harness-release.json names no plugin"
W tag v1.2.1; W push -q origin v1.2.1; run plan; want "…also when nothing changed here" 3 "note: .harness-release.json names no plugin"

fi
if [ "$PART" = publish ]; then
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
somebody() { rm -rf "$T/x"; git clone -q "$T/o.git" "$T/x"; git -C "$T/x" commit -q --allow-empty -m "fix: other"; git -C "$T/x" push -q origin main; }
somebody; B=$(main_of); run publish --version 1.2.1; want "…also when somebody pushed since" 0 "RELEASE: ok"
is "…and their commit stays" "$(main_of)" "$B"

# spec-example: one-release-for-binary-and-plugin / a step of publish fails
for b in "release create" "release download" "release edit"; do
  fresh; run prepare; B=$(main_of); echo "$b" > "$T/break"; run publish --version 1.2.1
  want "$b fails: stopped" 1 "run publish again"
  is "…and users still have the last version" "$(main_of)" "$B"
  rm "$T/break"; run publish --version 1.2.1; want "…run again: released" 0 "RELEASE: ok"
  is "…notarized once" "$(grep -c notarized "$T/order")" 1
done
fresh; sed -i '' 's#"notarize": "[^"]*"#"notarize": "bash \\"$RUN_AGAIN\\" prepare > ../second; true"#' "$T/w/.harness-release.json"; W commit -qam "fix: conf"; W push -q origin main; export RUN_AGAIN="$H"; run prepare; run publish --version 1.2.1
want "prepare while publish runs" 0 "RELEASE: ok"; grep -q "is running here" "$T/second" && ok "…is refused, so the files are the notarized ones" || bad "…is refused" "$(cat "$T/second")"
fresh; run prepare; : > "$T/fail-notarize"; run publish --version 1.2.1; want "notarize fails: stopped" 1 "notarize failed"
is "…without a tag" "$(O tag | tr '\n' ' ')" "v1.2.0 "
fresh; run prepare; echo z > "$(W rev-parse --absolute-git-dir)/harness-release/v1.2.1/out/ToolMCP"; run publish --version 1.2.1
want "a built file was changed: refused" 3 "not the ones that were built"
fresh; run prepare; W commit -q --allow-empty -m "fix: late"; echo x >> "$T/w/src.swift"; run publish --version 1.2.1; want "work here after prepare does not matter" 0 "RELEASE: ok"
want "…and it says to pull" 0 "pull origin/main"
is "…the work stays here and is not pushed" "$(W log -1 --format=%s) $(tail -1 "$T/w/src.swift") $(O log -1 --format=%s main)" "fix: late x chore: release v1.2.1"
fi
if [ "$PART" = recover ]; then
echo "== the tag is out and the release is not there"
somebody() { rm -rf "$T/x"; git clone -q "$T/o.git" "$T/x"; git -C "$T/x" commit -q --allow-empty -m "fix: other"; git -C "$T/x" push -q origin main; }
half() { fresh; run prepare; echo "release create" > "$T/break"; run publish --version 1.2.1; rm "$T/break"; }
half; somebody; B=$(main_of); run publish --version 1.2.1; want "origin moved after the tag: the release is finished first, then it says how to bring both together" 3 "v1.2.1 is public, but origin/main moved"
is "…the release is public, and the branch of the other is untouched" "$(ls -A "$T/rel/v1.2.1" | tr '\n' ' ')$(main_of)" "ToolMCP ToolMCP.sha256 $B"
C=$(printf '%s' "$OUT" | sed -nE 's/.*(git merge [0-9a-f]+).*/\1/p'); W pull -q --no-rebase origin main; (cd "$T/w" && eval "$C -m Merge -q"); somebody; W pull -q --rebase origin main; run plan; want "…a rebase does not make it a number without a release" 3 "run publish --version 1.2.1, then push main"
C=$(W ls-remote origin refs/tags/v1.2.1 | cut -f1); W merge -q -m "Merge" "$C"
run prepare; want "…before the push, prepare does not say to undo it" 3 "run publish --version 1.2.1, then push main"
W push -q origin main; run publish --version 1.2.1
want "…and after that it is done" 0 "RELEASE: ok"; is "…origin has the number" "$(O show main:src.swift | grep -c '"1.2.1"')" 1
half; run prepare --version 1.2.1;         want "prepare after the tag: it sends to publish" 3 "run publish --version 1.2.1"
run plan;                                  want "plan names the release that is not finished" 0 "publish --version 1.2.1 finishes that release"
want "…and the next number is above it" 0 "next: 1.2.2"
half; O tag -d v1.2.1 >/dev/null; O tag v1.2.1 main; run publish --version 1.2.1; want "somebody else took the tag" 3 "prepare a higher number"
half; rm -rf "$(W rev-parse --absolute-git-dir)/harness-release"; run publish --version 1.2.1; want "the built files are lost after the tag: another number" 3 "prepare a higher number"
half; mkdir "$T/rel/v1.3.0"; O tag v1.3.0 main; run publish --version 1.2.1; want "a higher release is there" 0 "RELEASE: ok"
is "…and stays the latest" "$(grep 'release edit v1.2.1' "$T/calls" | grep -c -- '--latest=false')" 1
half; rm -rf "$T/x"; git clone -q "$T/o.git" "$T/x"; sed -i '' 's/1\.2\.0/1.2.2/' "$T/x/src.swift" "$T/x/plugins/tool/.claude-plugin/plugin.json"; git -C "$T/x" commit -qam "chore: release v1.2.2"; git -C "$T/x" push -q origin main; rm -rf "$T/x"; run publish --version 1.2.1
want "somebody released a higher number: finished, and nothing to merge" 0 "v1.2.1 is public, and origin/main names 1.2.2"
fresh; run prepare; run publish --version 1.2.1; is "a normal release is the latest" "$(grep 'release edit v1.2.1' "$T/calls" | grep -c -- '--latest=true')" 1
run plan; want "after the release plan leaves the branch alone" 3 "nothing changed here since v1.2.1"
rm -rf "$(W rev-parse --absolute-git-dir)/harness-release"; run publish --version 1.2.1; want "the built files are gone after the release: nothing is left to do" 0 "RELEASE: ok"
sed -i '' 's/1\.2\.1/1.2.0/' "$T/w/src.swift" "$T/w/plugins/tool/.claude-plugin/plugin.json"; W commit -qam "fix: back"; W push -q origin main; run publish --version 1.2.1; want "a later commit set the number back: not ok" 3 "set the number back to 1.2.0"
fresh; run prepare; sed -i '' 's/, "ToolMCP.sha256"\]/]/' "$T/w/.harness-release.json"; run publish --version 1.2.1; want "the configuration changed here after prepare: the one of the release counts" 0 "RELEASE: ok"
fresh; W checkout -qb side; W commit -q --allow-empty -m x; W tag v1.5.0; W push -q origin v1.5.0; W checkout -q main; mkdir "$T/rel/v1.5.0"; : > "$T/rel/v1.5.0/ToolMCP"; : > "$T/rel/v1.5.0/ToolMCP.sha256"; run publish --version 1.5.0
want "a tag on a commit without that number is not pushed to main" 3 "does not have the number 1.5.0"
W checkout -q side; sed -i '' 's/1\.2\.0/1.6.0/' "$T/w/plugins/tool/.claude-plugin/plugin.json"; sed -i '' 's/1\.2\.0/none/' "$T/w/src.swift"; W commit -qam y; W tag v1.6.0; W push -q origin v1.6.0; W checkout -q main; cp -R "$T/rel/v1.5.0" "$T/rel/v1.6.0"; run publish --version 1.6.0
want "…also when one place cannot be read" 3 "does not have the number 1.6.0"
half; mkdir "$T/rel/v1.2.1"; : > "$T/rel/v1.2.1/.draft"; echo x > "$T/rel/v1.2.1/Stray"; run publish --version 1.2.1; want "a draft with a file that was not built: refused" 3 "were not built here: Stray"
fresh; W remote set-url --add --push origin "$T/o.git"; W remote set-url --add --push origin "$T/mirror.git"; run prepare; want "origin pushes to a second place: refused" 3 "names o/tool"
fresh; W config push.followTags true; W tag -a -m private secret main; run prepare; W tag -a -m private secret2 refs/harness-release/v1.2.1; run publish --version 1.2.1; is "a tag of the maintainer is not pushed along" "$(O tag | tr '\n' ' ')" "v1.2.0 v1.2.1 "
fresh; run prepare; somebody
run publish --version 1.2.1;               want "origin moved after prepare: refused before anything is public" 3 "moved after prepare"
is "…without a tag" "$(O tag | tr '\n' ' ')" "v1.2.0 "
fresh; run prepare; O tag v1.2.1 main; run publish --version 1.2.1; want "the tag is another commit: refused" 3 "is another commit than"
fresh; run prepare; mkdir "$T/rel/v1.2.1"; echo other > "$T/rel/v1.2.1/ToolMCP"; echo sum > "$T/rel/v1.2.1/ToolMCP.sha256"; run publish --version 1.2.1
want "a public release with other files is there: refused, and it is not changed" 3 "not the ones that were built"
is "…the file is as it was" "$(cat "$T/rel/v1.2.1/ToolMCP")" "other"
fi
echo; echo "one-release: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
