#!/usr/bin/env bash
# One release for a binary and the plugin that ships it, under one number (#108).
#
#   one-release.sh check                       do all numbers agree, and does the release have its files? For CI, too
#   one-release.sh plan                        what changed since the last release, and the next number
#   one-release.sh prepare [--version x.y.z]   write the number everywhere, test, build. Nothing leaves this computer, and the
#                          [--new-identity]    files are as before at the end. The release commit is made aside, on no branch
#                          [--accept-idle-cpu]
#   one-release.sh publish --version x.y.z     notarize, release the binary, look at it, and push the branch last
#   All take --dir <repository>, by default the current folder.
#
# No branch here ever has a number that is not released, so it cannot be pushed by mistake. The plugin is pushed last, so a plugin that users can get never names a release that is not there. When a step of publish
# fails, run it again: what is done already is looked at, not repeated.
#
# .harness-release.json at the top of the repository:
#   repository     owner/repo that has the releases
#   plugin_dir     the plugin that ships the binary, when it is in this repository. Its manifest is a version file by itself
#   version_files  every other place that states the version: [{"path": "...", "text": "current = \"{version}\""}]. The text
#                  has to be in the file exactly once
#   test, build    shell commands, run at the top of the repository. build puts the files of the release into $RELEASE_OUT
#   notarize       optional. The first command that sends anything away, so it runs in publish. It may change $RELEASE_OUT
#   assets         the names of those files. prepare compares the signature of each program with the last release (#107), and
#                  refuses another identity, which costs users the permissions they gave. --new-identity says that it is meant
#   idle           optional: the programs that prepare starts, to refuse one that uses the processor while idle (#119,
#                  docs/idle-cpu.md). An MCP server: {"asset": "...", "as": "mcp"}. Another program that keeps running:
#                  {"asset": "...", "as": "run", "arguments": ["serve"]}. One that is no file of the release has "command", the
#                  words that start it at the top of the repository: {"command": ["node", "dist/index.js"], "as": "mcp"}.
#                  "seconds" measures longer than 60, for a program with a slow timer. --accept-idle-cpu goes on although the
#                  answer is not good, for a user who has seen it
#   The commands get RELEASE_VERSION, RELEASE_TAG, RELEASE_OUT and RELEASE_COMMIT. While test and build run, the new number is in
#   the files and HEAD is still the commit before: a build from a clean copy has to take $RELEASE_COMMIT, not HEAD. publish takes this file from the release commit, and the scripts that notarize calls from the checkout.
#
# Exit: 0 done; 3 refused, the line says why; 1 it could not be decided, or a command failed; 2 usage
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/plugin-binary-meta.sh" || { echo "one-release: plugin-binary-meta.sh could not be loaded" >&2; exit 1; }
. "$HERE/resolve-marketplace.sh" || { echo "one-release: resolve-marketplace.sh could not be loaded" >&2; exit 1; }
set +e
usage() { echo "one-release: $1" >&2; echo "usage: one-release.sh check | plan | prepare [--version X.Y.Z] [--new-identity] [--accept-idle-cpu] | publish --version X.Y.Z   [--dir REPOSITORY]" >&2; exit 2; }
refuse() { echo "RELEASE: refused — $1"; exit 3; }
fail() { echo "RELEASE: unknown — $1"; exit 1; }
step() { echo "== $1"; }

cmd="${1:-}"; [ $# -gt 0 ] && shift
DIR=.; VERSION=""; NEW_IDENTITY=no; ACCEPT_IDLE=no
while [ $# -gt 0 ]; do
  if [ "$1" = --new-identity ] && [ "$cmd" = prepare ]; then NEW_IDENTITY=yes; shift; continue; fi
  if [ "$1" = --accept-idle-cpu ] && [ "$cmd" = prepare ]; then ACCEPT_IDLE=yes; shift; continue; fi
  [ $# -ge 2 ] && [ -n "$2" ] || usage "$1 needs a value"
  case "$1" in --dir) DIR=$2 ;; --version) VERSION=${2#v} ;; *) usage "unknown option $1" ;; esac
  shift 2
done
case "$cmd" in check|plan|prepare|publish) ;; *) usage "unknown command '$cmd'" ;; esac
if [ -n "$VERSION" ]; then version_gt "$VERSION" 0.0.0 || usage "--version must be x.y.z"; fi
ROOT=$(git -C "$DIR" rev-parse --show-toplevel 2>/dev/null) || fail "$DIR is not in a git repository"
cd "$ROOT" || fail "$ROOT could not be entered"
CONFIG=.harness-release.json
[ -f "$CONFIG" ] || refuse "there is no $CONFIG at the top of $ROOT"
GH=$(_pbm_gh) || fail "gh was not found"

# py conf <key>: a text of the configuration, or the lines of a list. py numbers: `<path> <TAB> <version>` for each place.
# py write <version>: the new number in every place, all of them or none.
py() { python3 -I - "$CONFIG" "$@" <<'PY'
import json, os, re, sys
def stop(text): print("one-release: " + text, file=sys.stderr); sys.exit(1)
try: c = json.load(open(sys.argv[1], encoding="utf-8"))
except Exception as e: stop("%s cannot be read: %s" % (sys.argv[1], e))
if not isinstance(c, dict): stop("%s is not a JSON object" % sys.argv[1])
known = {"repository", "plugin_dir", "version_files", "test", "build", "notarize", "assets", "idle"}
if set(c) - known: stop("%s has unknown keys: %s" % (sys.argv[1], ", ".join(sorted(set(c) - known))))
for k in ("repository", "test", "build"):
    if not isinstance(c.get(k), str) or not c[k].strip(): stop("%s needs \"%s\"" % (sys.argv[1], k))
if not isinstance(c.get("notarize", ""), str): stop("\"notarize\" must be a command")
if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*", c["repository"]): stop("\"repository\" must be owner/repo")
a = c.get("assets")
if not isinstance(a, list) or not a or not all(isinstance(x, str) and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.+-]*", x) for x in a) or len(set(a)) != len(a):
    stop("\"assets\" must be a list of different file names")
idle = c.get("idle", [])
if not isinstance(idle, list): stop("\"idle\" must be a list")
for e in idle:
    def words(k): return isinstance(e.get(k, []), list) and all(isinstance(x, str) and not re.search(r"[\x1f\n]", x) for x in e.get(k, []))
    if not isinstance(e, dict) or set(e) - {"asset", "command", "as", "arguments", "seconds"} or ("asset" in e) == ("command" in e) \
       or ("asset" in e and e["asset"] not in a) or ("command" in e and ("arguments" in e or not e["command"])) \
       or e.get("as") not in ("mcp", "run") or not words("arguments") or not words("command"):
        stop("an entry of \"idle\" needs \"as\", which is mcp or run, and either \"asset\", one of \"assets\", with \"arguments\" if it takes any, or \"command\". Both are lists of texts")
    if type(e.get("seconds", 60)) is not int or not 1 <= e.get("seconds", 60) <= 3600: stop("\"seconds\" in \"idle\" is a number from 1 to 3600")
top = os.path.realpath(".")
def inside(p):
    if os.path.isabs(p) or os.path.realpath(p) != os.path.join(top, os.path.normpath(p)): stop("%s is not a plain path in the repository" % p)
    return os.path.normpath(p)
NUM = r"[0-9]+\.[0-9]+\.[0-9]+"
places = []
d = c.get("plugin_dir")
if d is not None:
    if not isinstance(d, str) or not d: stop("\"plugin_dir\" must be a path")
    m = next((q for q in (os.path.join(d, ".claude-plugin/plugin.json"), os.path.join(d, "plugin.json")) if os.path.isfile(q)), None)
    if m is None: stop("%s has no plugin manifest" % d)
    places.append((inside(m), re.compile(r'("version"\s*:\s*")(' + NUM + r')(")'), '"version": "x.y.z"'))
if not isinstance(c.get("version_files", []), list): stop("\"version_files\" must be a list")
for f in c.get("version_files", []):
    if not isinstance(f, dict) or set(f) != {"path", "text"} or not all(isinstance(v, str) for v in f.values()) or f["text"].count("{version}") != 1:
        stop("an entry of \"version_files\" needs \"path\", and \"text\" with {version} once")
    x, y = f["text"].split("{version}")
    if not x or x[-1].isdigit(): stop("the text for %s needs something before {version} that is not a digit" % f["path"])
    places.append((inside(f["path"]), re.compile("(" + re.escape(x) + ")(" + NUM + r")(?![0-9])(" + re.escape(y) + ")"), f["text"]))
if not places: stop("%s names no plugin and no version file" % sys.argv[1])
what = sys.argv[2]
if what == "conf":
    if sys.argv[3] == "idle":
        # The dot keeps an empty last word: bash drops one.
        for e in idle: print(e["as"], e.get("seconds", 60), e.get("asset", ""), *e.get("command", e.get("arguments", [])), ".", sep="\x1f")
        sys.exit()
    v = c.get(sys.argv[3], "")
    print("\n".join(v) if isinstance(v, list) else v); sys.exit()
bufs = {}
for p, r, text in places:
    if p not in bufs:
        try: bufs[p] = open(p, encoding="utf-8", newline="").read()
        except Exception as e: stop("%s cannot be read: %s" % (p, e))
    n = r.findall(bufs[p])
    if len(n) != 1: stop("%s has %d places like %s, and it has to be one" % (p, len(n), text))
    if what == "numbers": print(p, n[0][1], sep="\t")
    else: bufs[p] = r.sub(lambda m: m.group(1) + sys.argv[3] + m.group(3), bufs[p])
if what == "write":
    for p, s in bufs.items():
        with open(p, "w", encoding="utf-8", newline="") as fh: fh.write(s)
PY
}
conf() { py conf "$1"; }
REPO=$(conf repository) || fail "$CONFIG is not usable (the reason is above)"
ASSETS=$(conf assets) && PLUGIN=$(conf plugin_dir) || fail "$CONFIG could not be read"
NUMBERS=$(py numbers) || fail "a version could not be read (the reason is above)"
highest() { cut -f2 | sort -t. -k1,1n -k2,2n -k3,3n | tail -1; }
HIGH=$(printf '%s\n' "$NUMBERS" | highest)
same() { [ "$(printf '%s\n' "$NUMBERS" | cut -f2 | sort -u | grep -c .)" = 1 ]; }
has() { grep -qxF -- "$2" <<<"$1"; }   # a here-string: with pipefail, `printf | grep -q` can say "no" about a long text
lower() { tr '[:upper:]' '[:lower:]'; }
# What the wrapper downloads, when the plugin is here: the number of the plugin, from this repository, and a file of the release.
pin_is() {
  local p rc m src asset repo pin
  [ -n "$PLUGIN" ] || return 0
  m=$(plugin_manifest_path "$PLUGIN") || fail "$PLUGIN has no plugin manifest"
  p=$(plugin_binary_pin "$PLUGIN" "$m"); rc=$?; p=${p%%|*}
  [ "$rc" = 0 ] || fail "the version that the wrapper of $PLUGIN downloads could not be read"
  [ "$p" = "$1" ] || refuse "the wrapper of $PLUGIN downloads $p and the plugin is $1: name the place that has $p in \"version_files\""
  while IFS='|' read -r _ src asset _ repo pin _; do
    [ -n "$pin" ] || continue
    [ -z "$repo" ] || [ "$(lower <<<"$repo")" = "$(lower <<<"$REPO")" ] || refuse "$src of $PLUGIN downloads from $repo, and the releases are made on $REPO"
    [ -z "$asset" ] || has "$ASSETS" "$asset" || refuse "$src of $PLUGIN downloads $asset, which is not in \"assets\""
  done <<<"$(plugin_binary_wrappers "$PLUGIN" "$m")"
  # plugin-update writes the version of the plugin into its marketplace entry, so that place has to be known here.
  p=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"])' "$m" 2>/dev/null) || fail "the plugin in $PLUGIN has no name"
  [ -f .claude-plugin/marketplace.json ] || return 0
  m=$(marketplace_entry_version . "$p"); rc=$?
  case "$rc" in
    0) [ "$m" = "$1" ] || refuse "the entry of $p in .claude-plugin/marketplace.json has ${m:-no version}, and the plugin is $1: write \"version\" there and name the place in \"version_files\"" ;;
    1) ;;
    *) fail ".claude-plugin/marketplace.json could not be read" ;;
  esac
}
# release <tag>: sets R to none, draft or public, and R_FILES to its files. "Not found" is an answer; an error is not.
release() {
  local out
  out=$("$GH" api "repos/$REPO/releases?per_page=100" --paginate --jq ".[] | select(.tag_name == \"$1\") | (if .draft then \"draft\" else \"public\" end), .assets[].name" 2>&1) \
    || fail "the releases of $REPO could not be read: $(printf '%s\n' "$out" | tail -1)"
  R=$(printf '%s\n' "$out" | sed -n 1p); [ -n "$R" ] || R=none
  R_FILES=$(printf '%s\n' "$out" | sed 1d)
}
lacks() { printf '%s\n' "$ASSETS" | while IFS= read -r a; do has "$R_FILES" "$a" || printf '%s ' "$a"; done; }
words() { printf '%s\n' "$ASSETS" | paste -sd ' ' -; }

if [ "$cmd" = check ]; then
  same || refuse "the numbers differ, and a binary and its plugin always have the same version: $(printf '%s\n' "$NUMBERS" | awk -F'\t' '{ printf "%s%s has %s", (NR > 1 ? ", " : ""), $1, $2 }')"
  pin_is "$HIGH"
  release "v$HIGH"
  [ "$R" = public ] || refuse "v$HIGH of $REPO is not published, so the plugin names a binary that nobody can get"
  L=$(lacks); [ -z "$L" ] || refuse "release v$HIGH of $REPO lacks: $L"
  echo "RELEASE: ok — every number is $HIGH, and the release has its files"; exit 0
fi

BRANCH=$(git ls-remote --symref origin HEAD 2>/dev/null | awk '/^ref:/ { sub("refs/heads/", "", $2); print $2 }')
[ -n "$BRANCH" ] || fail "the default branch of origin could not be read"
# What is pushed goes to the repository that has the releases, and nowhere else.
while IFS= read -r u; do
  URL=$(sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##' <<<"$u")
  [ "$(lower <<<"$URL")" = "$(lower <<<"$REPO")" ] || { _pbm_test_on && [ "${ONE_RELEASE_ORIGIN:-}" = "$URL" ]; } \
    || refuse "origin is $URL and $CONFIG names $REPO"
done <<<"$(git remote get-url --push --all origin)"
[ "$(git branch --show-current)" = "$BRANCH" ] || refuse "releases are made on $BRANCH, and this is $(git branch --show-current)"
git fetch -q origin "$BRANCH" || fail "origin could not be fetched"
REMOTE=$(git rev-parse FETCH_HEAD); HEAD=$(git rev-parse HEAD)
parent() { git rev-parse -q --verify "$1~1^{commit}" 2>/dev/null; }
clean() { [ -z "$(git status --porcelain)" ]; }
TAGS=$(git ls-remote --tags origin 'v*') || fail "the tags of origin could not be read"
tagged() { awk -v t="refs/tags/v$1" '$2 == t || $2 == t "^{}" { c = $1 } END { if (c) print c }' <<<"$TAGS"; }
VERSIONS=$(sed -nE 's#^[0-9a-f]+[[:space:]]+refs/tags/v([0-9]+\.[0-9]+\.[0-9]+)$#\1#p' <<<"$TAGS" | sort -t. -k1,1nr -k2,2nr -k3,3nr)
LAST=$(sed -n 1p <<<"$VERSIONS")
SINCE=""; NOTE=""; TOP=$HIGH
# SINCE: the last release that origin has in its branch. A tag that is not there belongs to a release that was not finished.
# TOP: the highest number in use. A plugin in another repository counts too, when it is on this computer.
survey() {
  local v rows rc p mp d m undecided
  for v in $VERSIONS; do
    git fetch -q origin "refs/tags/v$v" || fail "tag v$v could not be fetched"
    if git merge-base --is-ancestor "$(tagged "$v")" "$REMOTE" 2>/dev/null; then SINCE=$v; break; fi
  done
  [ -z "$LAST" ] || ! version_gt "$LAST" "$TOP" || TOP=$LAST
  [ -z "$PLUGIN" ] || return 0
  step "look for the plugins that ship the binary (every marketplace on this computer: this can take minutes)"
  rows=$(bash "$HERE/plugin-release-check.sh" ships --repo "$REPO" 2>&1); rc=$?
  undecided=$(grep '^plugin-release-check: ' <<<"$rows"); rows=$(grep -v '^plugin-release-check: ' <<<"$rows")
  [ -n "$rows" ] || rc=1
  while IFS=$'\t' read -r p mp d; do
    [ -n "$d" ] || continue
    m=$(plugin_manifest_path "$d") && v=$(python3 -I -c "$VERSION_OF" < "$m" 2>/dev/null) || v=""
    for v in "$v" "$(published "$d" "${m#"$d"/}")"; do   # this folder may be an old checkout, so what is published counts as well
      version_gt "$v" 0.0.0; [ $? != 2 ] || { rc=1; undecided="$undecided"$'\n'"the version of $p ($mp) that is published, or the one in $d"; continue; }
      has "$NOTE" "now: plugin $p of $mp has $v" || NOTE="${NOTE}now: plugin $p of $mp has $v"$'\n'
      ! version_gt "$v" "$TOP" || TOP=$v
    done
  done <<<"$rows"
  [ "$rc" = 0 ] || NOTE="${NOTE}note: $CONFIG names no plugin, and not every plugin that ships the binary could be read. The number has to be above the version of each: look, and give another one with --version when it is not$([ -z "$undecided" ] || printf '. Not read:\n%s' "$(grep . <<<"$undecided" | sed 's/^plugin-release-check: //; s/^/  /')")"$'\n'
}
VERSION_OF='import json,sys; print(json.load(sys.stdin)["version"])'
# published <dir> <manifest in it>: the version in the default branch on GitHub
published() {
  local o at
  o=$(git -C "$1" remote get-url origin 2>/dev/null | sed -nE 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+([^/]+/[^/]+)$#\4#p')
  at=$(git -C "$1" rev-parse --show-prefix 2>/dev/null) && [ -n "$o" ] || return 0
  "$GH" api -H "Accept: application/vnd.github.raw+json" "repos/$o/contents/$at$2" 2>/dev/null | python3 -I -c "$VERSION_OF" 2>/dev/null
}
after() { awk -F. -v k="$2" '{ if (k == "major") print $1 + 1 ".0.0"; else if (k == "minor") print $1 "." $2 + 1 ".0"; else print $1 "." $2 "." $3 + 1 }' <<<"$1"; }

# The number after the highest one in use: a breaking change is a major step (minor before 1.0.0), feat: a minor one, else a patch.
# The message of a squashed pull request has the original ones as a list.
next() {
  local kind=patch log range=$REMOTE
  if [ -n "$SINCE" ]; then
    range="$(tagged "$SINCE")..$REMOTE"
    [ "$(git rev-list --count "$range")" != 0 ] || refuse "nothing changed here since v$SINCE$([ -n "$PLUGIN" ] || printf '. When only a plugin in another repository changed, its binary is released again: prepare --version %s' "$(after "$TOP" patch)")"
  fi
  log=$(git log --format='%s%n%b' "$range")
  if grep -qE '^([*-] )?[a-z]+(\([^)]*\))?!: |^([*-] )?BREAKING[ -]CHANGE: ' <<<"$log"; then case "$TOP" in 0.*) kind=minor ;; *) kind=major ;; esac
  elif grep -qE '^([*-] )?feat(\([^)]*\))?: ' <<<"$log"; then kind=minor; fi
  after "$TOP" "$kind"
}
# numbers_at <commit>: the numbers in a commit, one line for each place that its own configuration names. Nothing, and an error,
# when one cannot be read.
numbers_at() {
  local d rc f out
  d=$(mktemp -d "${TMPDIR:-/tmp}/one-release.XXXXXX") || return 1
  git show "$1:.harness-release.json" > "$d/.harness-release.json" 2>/dev/null
  while IFS= read -r f; do [ -z "$f" ] || { mkdir -p "$d/$(dirname "$f")" && git show "$1:$f" > "$d/$f" 2>/dev/null || rm -f "$d/$f"; }; done <<<"$(python3 -I -c '
import json, os, sys
c = json.load(open(sys.argv[1])); d = c.get("plugin_dir")
for p in [f["path"] for f in c.get("version_files", [])] + ([d + "/.claude-plugin/plugin.json", d + "/plugin.json"] if d else []):
    if not os.path.isabs(p) and ".." not in p.split("/"): print(os.path.normpath(p))' "$d/.harness-release.json" 2>/dev/null)"
  out=$(cd "$d" && CONFIG=.harness-release.json && py numbers 2>/dev/null); rc=$?
  rm -rf "$d"; [ "$rc" = 0 ] && printf '%s\n' "$out"
}
KEPT="$(git rev-parse --absolute-git-dir)/harness-release"
# alone: one prepare or publish at a time, because they share the built files
alone() {
  local pid; pid=$(cat "$KEPT/running" 2>/dev/null)
  if [ -n "$pid" ] && [ "$pid" != $$ ] && ps -o command= -p "$pid" 2>/dev/null | grep -c one-release >/dev/null; then refuse "prepare or publish is running here (process $pid)"; fi
  [ "$cmd" = plan ] || { mkdir -p "$KEPT" && echo $$ > "$KEPT/running" || fail "$KEPT could not be written"; }
}
# differ <numbers> <numbers of a commit>: the places in both that differ. A place that is new in the configuration does not.
differ() { awk -F'\t' 'NR == FNR { n[$1] = $2; next } ($1 in n) && n[$1] != $2 { printf "%s%s to %s", (c++ ? ", " : ""), $1, $2 }' <(printf '%s\n' "$1") <(printf '%s\n' "$2"); }
# level: a release starts from what origin has.
level() {
  local f c before back=""
  # A prepare that was killed leaves its number in the files. A file that has nothing else in it is put back.
  c="refs/harness-release/v$HIGH"
  if git rev-parse -q --verify "$c" >/dev/null; then
    while IFS= read -r f; do
      git diff --quiet HEAD -- "$f" || ! git diff --quiet "$c" -- "$f" || { git checkout -q HEAD -- "$f" || fail "$f could not be put back"; back="$back$f "; }
    done <<<"$(cut -f1 <<<"$NUMBERS" | sort -u)"
  fi
  if [ -n "$back" ]; then
    step "put back the files of a prepare that was stopped: $back"
    NUMBERS=$(py numbers) || fail "a version could not be read"
  fi
  before=$(differ "$NUMBERS" "$(numbers_at HEAD)")
  [ -z "$before" ] || refuse "the version in the files is not the one that is committed, and it has no release. prepare writes the new one, so set it back before you commit: $before"
  HIGH=$(printf '%s\n' "$NUMBERS" | highest); TOP=$HIGH
  [ "$HEAD" != "$REMOTE" ] || return 0
  ! git merge-base --is-ancestor "$HEAD" "$REMOTE" || refuse "origin/$BRANCH has newer commits: pull first"
  c=$(tagged "$HIGH")
  if [ -n "$c" ] && ! git merge-base --is-ancestor "$c" "$REMOTE" 2>/dev/null; then refuse "the tag v$HIGH is out, and origin/$BRANCH does not have its commit yet: run publish --version $HIGH, then push $BRANCH"; fi
  before=$(differ "$NUMBERS" "$(numbers_at "$(git merge-base "$HEAD" "$REMOTE")")")
  [ -z "$before" ] || [ -z "$c" ] || refuse "$BRANCH and origin/$BRANCH both have other commits: pull first"
  [ -z "$before" ] || refuse "commits here that are not on origin change the version. Do not push that number, it has no release. prepare writes the new one, so set it back first: $before"
  refuse "$BRANCH and origin/$BRANCH are not the same commit: push or pull first"
}
if [ "$cmd" = plan ]; then
  alone; level; survey
  echo "last release: ${LAST:-none}"; awk -F'\t' '{ print "now: " $1 " has " $2 }' <<<"$NUMBERS"
  printf '%s' "$NOTE"
  [ -z "$LAST" ] || [ "$LAST" = "$SINCE" ] || ! version_gt "$LAST" "$HIGH" || echo "note: the tag v$LAST is out, and origin/$BRANCH does not name it. publish --version $LAST finishes that release where it was prepared"
  N=$(next); rc=$?; [ "$rc" = 0 ] || { printf '%s\n' "$N"; exit "$rc"; }
  [ -z "$SINCE" ] || git log --format='change: %h %s' "$(tagged "$SINCE")..$REMOTE"
  echo "next: $N"; exit 0
fi

state() { S="$KEPT/v$VERSION"; OUT="$S/out"; }
command_of() { # <key>: run a command of the configuration
  local c; c=$(conf "$1") || fail "$1 could not be read from $CONFIG, and nothing after it was done"
  [ -n "$c" ] || return 0
  step "$1: $c"
  RELEASE_VERSION=$VERSION RELEASE_TAG="v$VERSION" RELEASE_OUT="$OUT" RELEASE_COMMIT="$C" bash -c "$c" || fail "$1 failed, and nothing after it was done"
}
sums() { ( cd "$1" && printf '%s\n' "$ASSETS" | { while IFS= read -r a; do [ -f "$a" ] && shasum -a 256 -- "$a" || exit 1; done; } ) 2>/dev/null; }

# The last release and the new file need the same signature: macOS keeps the permissions of a user with it (#107).
identity() {
  local a out rc
  while IFS= read -r a; do
    case "$(file -b "$OUT/$a" 2>/dev/null)" in Mach-O*) ;; *) continue ;; esac
    out=$(SI_GH="$GH" bash "$HERE/signing-identity.sh" released --repo "$REPO" --asset "$a" --new "$OUT/$a" 2>&1); rc=$?
    step "$a: $out"
    case "$rc" in
      0|4) ;;
      3) [ "$NEW_IDENTITY" = yes ] || refuse "users would lose the permissions they gave $a (the reason is above). Put the signing right, or run prepare --new-identity when it is meant" ;;
      *) case "$NEW_IDENTITY$out" in yes*"has no file named $a"*) ;; *) fail "the signature of $a could not be compared with the last release (the reason is above). When the file is new in this release, run prepare --new-identity" ;; esac ;;
    esac
  done <<<"$ASSETS"
}
# A program that is started once for each session must not use the processor while nobody asks it for anything (#119).
idle() {
  local list line rc name here; local -a f w
  list=$(conf idle) || fail "idle could not be read from $CONFIG"
  [ -n "$list" ] || { step "idle: not measured. When this release has an MCP server or another program that keeps running, name it in \"idle\" of $CONFIG"; return 0; }
  # Copies, in a folder of their own: the files of the release stay as build wrote them, and what a program writes beside
  # itself does not get into the repository.
  rm -rf "$S/idle"; mkdir -p "$S/idle/bin" "$S/idle/work" && here=$(cd "$S/idle" && pwd -P) || fail "$S/idle could not be made"
  while IFS= read -r line; do
    IFS=$'\x1f' read -r -a f <<<"$line"
    w=("${f[@]:3:${#f[@]}-4}"); name=${f[2]:-${w[*]}}
    step "idle: $name, ${f[1]} seconds"
    if [ -n "${f[2]}" ]; then
      install -m 755 "$OUT/${f[2]}" "$here/bin/${f[2]}" || fail "build did not put ${f[2]} into \$RELEASE_OUT"
      ( cd "$here/work" && exec xcrun swift "$HERE/check-cpu.swift" "--${f[0]}" --seconds "${f[1]}" -- "$here/bin/${f[2]}" ${w[@]+"${w[@]}"} ) </dev/null; rc=$?
    else
      xcrun swift "$HERE/check-cpu.swift" "--${f[0]}" --seconds "${f[1]}" -- "${w[@]}" </dev/null; rc=$?
    fi
    [ "$rc" = 0 ] && continue
    if [ "$ACCEPT_IDLE" = yes ]; then step "idle: $name is accepted as it is. Put the answer above into the CHANGELOG"; continue; fi
    [ "$rc" = 1 ] && refuse "$name uses the processor while idle (the numbers are above). docs/idle-cpu.md says how to find the cause. A user who has seen them can decide for --accept-idle-cpu"
    fail "the idle use of $name could not be measured (the reason is above). A user who has seen it can decide for --accept-idle-cpu"
  done <<<"$list"
}
WROTE=no; C=""
# put_back: the files as they were before prepare. It runs at every end of prepare, also after Ctrl-C. The branch never moved.
put_back() {
  local f left=""
  trap '' INT TERM HUP
  rm -f "$KEPT/running"
  [ "$WROTE" = yes ] || return 0
  WROTE=no
  while IFS= read -r f; do
    # Something else was written into the file meanwhile: that is not dropped.
    if [ -n "$C" ] && ! git diff --quiet "$C" -- "$f"; then git diff --quiet HEAD -- "$f" || left="$left$f "; continue; fi
    git checkout -q HEAD -- "$f" 2>/dev/null; git diff --quiet HEAD -- "$f" || left="$left$f "
  done <<<"$PLACES"
  [ -z "$left" ] || echo "Could not be put back, and may still have the number $VERSION, which has no release (before: $WAS): $left"
  if numbers_at HEAD | cut -f2 | grep -cxF -- "$VERSION" >/dev/null; then echo "A commit that was made while prepare ran has the number $VERSION, which has no release. Do not push it before you set it back to $WAS"; return 1; fi
  [ -z "$left" ]
}

if [ "$cmd" = prepare ]; then
  trap put_back EXIT
  alone; level; clean || refuse "there are changes that are not committed"
  survey
  printf '%s' "$NOTE"
  if [ -z "$VERSION" ]; then VERSION=$(next); rc=$?; [ "$rc" = 0 ] || { printf '%s\n' "$VERSION"; exit "$rc"; }; fi
  if [ -n "$(tagged "$VERSION")" ]; then
    release "v$VERSION"
    [ "$R" = public ] || refuse "origin has a tag v$VERSION already, and its release is not public: run publish --version $VERSION where it was prepared, or prepare a higher number"
    refuse "origin has a tag v$VERSION already"
  fi
  version_gt "$VERSION" "$TOP" || refuse "$VERSION is not above every number in use (the highest is $TOP)"
  PLACES=$(cut -f1 <<<"$NUMBERS" | sort -u); WAS=$(cut -f2 <<<"$NUMBERS" | sort -u | paste -sd ' ' -);
  state; rm -rf "$S"; mkdir -p "$OUT" || fail "$OUT could not be made"
  INDEX="$S/index"; aside() { GIT_INDEX_FILE="$INDEX" git "$@"; }
  step "write $VERSION"
  WROTE=yes
  py write "$VERSION" || fail "the number was not written (the reason is above)"
  SIGN=(); [ "$(git config --bool commit.gpgSign)" != true ] || SIGN=(-S)
  aside read-tree "$REMOTE" && { while IFS= read -r f; do aside add -- "$f" || exit 1; done <<<"$PLACES"; } && TREE=$(aside write-tree) \
    && C=$(git commit-tree ${SIGN[@]+"${SIGN[@]}"} "$TREE" -p "$REMOTE" -m "chore: release v$VERSION") && git update-ref "refs/harness-release/v$VERSION" "$C" \
    || fail "the release commit could not be made"
  NUMBERS=$(py numbers) || fail "a version could not be read after it was written"
  pin_is "$VERSION"
  command_of test; command_of build; idle
  # What was tested is, byte for byte, what the release commit has.
  aside add -A && [ "$(aside write-tree)" = "$TREE" ] || refuse "the repository changed while test and build ran, or a program of \"idle\", so what was tested is not what would be published: $(aside diff --cached --name-only "$TREE" | head -3 | tr '\n' ' ')"
  identity
  sums "$OUT" > "$S/sums" || fail "build did not put every file into \$RELEASE_OUT: $(words)"
  put_back || fail "nothing is prepared (the reason is above)"
  printf '%s\n' "$C" > "$S/commit" || fail "$S/commit could not be written"
  echo "RELEASE: ready — v$VERSION is built, nothing has left this computer, and the files are as before"
  echo "publish --version $VERSION: $([ -z "$(conf notarize)" ] || printf 'runs notarize, ')pushes the tag v$VERSION, publishes $(words) on $REPO, and pushes $BRANCH"
  exit 0
fi

[ -n "$VERSION" ] || usage "publish needs --version, as prepare printed it"
trap 'rm -f "$KEPT/running"' EXIT
alone; state
T=$(tagged "$VERSION"); DONE=no
[ -z "$T" ] || git fetch -q origin "refs/tags/v$VERSION" || fail "tag v$VERSION could not be fetched"
# C is the commit of the release. It does not matter what this checkout has now.
if [ -f "$S/commit" ] && [ -f "$S/sums" ]; then
  C=$(cat "$S/commit")
  [ -z "$T" ] || [ "$T" = "$C" ] || refuse "the tag v$VERSION on origin is another commit than the one that was prepared here: prepare a higher number"
elif [ -z "$T" ]; then refuse "v$VERSION is not prepared here: run prepare --version $VERSION first"
else
  # The files are not here, and that does not matter when the release has them.
  release "v$VERSION"
  [ "$R" = public ] && [ -z "$(lacks)" ] || refuse "the tag v$VERSION is out, its release is not complete, and the files are not here: run publish where it was prepared, or prepare a higher number"
  C=$T; DONE=yes
fi
CONFIG="$KEPT/publish.json"; mkdir -p "$KEPT" && git show "$C:.harness-release.json" > "$CONFIG" 2>/dev/null && ASSETS=$(conf assets) && PLUGIN=$(conf plugin_dir) || fail "the configuration in commit $(git rev-parse --short "$C") could not be read"
[ "$(numbers_at "$C" | cut -f2 | sort -u)" = "$VERSION" ] || refuse "commit $(git rev-parse --short "$C") does not have the number $VERSION in every place, so it is not that release"
# WHERE: is the release commit in origin's branch (there), can it be pushed (next), does that branch name this number or a
# higher one already (passed), or did it only move (moved)?
LOWEST=$(numbers_at "$REMOTE" | cut -f2 | sort -t. -k1,1n -k2,2n -k3,3n | sed -n 1p)
if git merge-base --is-ancestor "$C" "$REMOTE"; then WHERE=there
elif [ "$(parent "$C")" = "$REMOTE" ]; then WHERE=next
elif [ -n "$LOWEST" ] && ! version_gt "$VERSION" "$LOWEST"; then WHERE=passed
else WHERE=moved; fi
# Before the tag is out nothing is lost by starting again. After that the release is finished, so that the number names something.
[ -n "$T" ] || [ "$WHERE" = next ] || [ "$WHERE" = there ] || refuse "origin/$BRANCH moved after prepare: pull, and run prepare again"
if [ "$DONE" = no ]; then
[ "$(sums "$OUT")" = "$(cat "$S/sums")" ] || refuse "the files in $OUT are not the ones that were built: $([ -z "$T" ] && printf 'run prepare --version %s again' "$VERSION" || printf 'the tag v%s is out, so prepare a higher number' "$VERSION")"
if [ ! -f "$S/notarized" ]; then
  command_of notarize
  sums "$OUT" > "$S/sums" || fail "a file is missing after notarize"
  : > "$S/notarized"
fi
step "tag v$VERSION"
[ -n "$T" ] || git push -q --no-follow-tags origin "$C:refs/tags/v$VERSION" || fail "the tag could not be pushed, and nothing is published"
step "release v$VERSION"
release "v$VERSION"
FILES=(); while IFS= read -r a; do FILES+=("$OUT/$a"); done <<<"$ASSETS"
if [ "$R" = none ]; then
  "$GH" release create "v$VERSION" "${FILES[@]}" --repo "$REPO" --verify-tag --draft --title "v$VERSION" --generate-notes >/dev/null || fail "the draft could not be made: run publish again"
elif [ "$R" = draft ]; then
  MORE=$(while IFS= read -r a; do [ -z "$a" ] || has "$ASSETS" "$a" || printf '%s ' "$a"; done <<<"$R_FILES")
  [ -z "$MORE" ] || refuse "the draft v$VERSION on $REPO has files that were not built here: ${MORE}— remove them from the draft, and run publish again"
  "$GH" release upload "v$VERSION" "${FILES[@]}" --repo "$REPO" --clobber >/dev/null || fail "the files could not be uploaded to the draft: run publish again"
fi
# Download what users would get, before it is public, and compare it with what was built.
rm -rf "$S/back"; mkdir "$S/back" && "$GH" release download "v$VERSION" --repo "$REPO" --dir "$S/back" >/dev/null || fail "the release could not be downloaded: run publish again"
[ "$(sums "$S/back")" = "$(cat "$S/sums")" ] || refuse "the files of release v$VERSION are not the ones that were built"
if [ "$R" != public ]; then "$GH" release edit "v$VERSION" --repo "$REPO" --draft=false "--latest=$(version_gt "$LAST" "$VERSION" && echo false || echo true)" >/dev/null || fail "the draft could not be published: run publish again"; fi
release "v$VERSION"
[ "$R" = public ] && [ -z "$(lacks)" ] || fail "release v$VERSION is not public with all its files, so $BRANCH was not pushed: run publish again"
fi
case "$WHERE" in
  next)
    step "push $BRANCH"
    git push -q --no-follow-tags origin "$C:refs/heads/$BRANCH" || fail "v$VERSION is released, but $BRANCH could not be pushed, so users keep the last version: run publish again"
    # This checkout follows, when nothing else is in it.
    if [ "$HEAD" = "$REMOTE" ] && clean && git merge -q --ff-only "$C" 2>/dev/null; then :; else echo "note: this checkout has other changes: pull origin/$BRANCH to get v$VERSION"; fi ;;
  there) ! version_gt "$VERSION" "${LOWEST:-$VERSION}" || refuse "v$VERSION is public, but a later commit on origin/$BRANCH set the number back to $LOWEST, so users do not get it: prepare a higher number" ;;
  passed) echo "RELEASE: ok — v$VERSION is public, and origin/$BRANCH names $LOWEST"; exit 0 ;;
  moved) refuse "v$VERSION is public, but origin/$BRANCH moved in the meantime, so users keep the last version. Bring both together: pull, git merge $(git rev-parse --short "$C"), look at the result, and push it" ;;
esac
echo "RELEASE: ok — v$VERSION is public, and origin/$BRANCH has it"
if [ -n "$PLUGIN" ]; then echo "next: /harness-devtools:plugin-update for the plugin in $PLUGIN"
else echo "next: /harness-devtools:plugin-update for every plugin that 'plugin-release-check.sh ships --repo $REPO' names"; fi
