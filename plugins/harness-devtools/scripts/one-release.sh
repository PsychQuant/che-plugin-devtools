#!/usr/bin/env bash
# One release for a binary and the plugin that ships it, under one number (#108).
#
#   one-release.sh check                       do all numbers agree, and does the release have its files? For CI, too
#   one-release.sh plan                        what changed since the last release, and the next number
#   one-release.sh prepare [--version x.y.z]   write the number everywhere, commit, test, build. Nothing leaves this computer
#   one-release.sh publish --version x.y.z     notarize, release the binary, look at it, and push the branch last
#   All take --dir <repository>, by default the current folder.
#
# The plugin is pushed last, so a plugin that users can get never names a release that is not there. When a step of publish
# fails, run it again: what is done already is looked at, not repeated.
#
# .harness-release.json at the top of the repository:
#   repository     owner/repo that has the releases
#   plugin_dir     the plugin that ships the binary, when it is in this repository. Its manifest is a version file by itself
#   version_files  every other place that states the version: [{"path": "...", "text": "current = \"{version}\""}]. The text
#                  has to be in the file exactly once
#   test, build    shell commands, run at the top of the repository. build puts the files of the release into $RELEASE_OUT
#   notarize       optional. The first command that sends anything away, so it runs in publish. It may change $RELEASE_OUT
#   assets         the names of those files
#   The commands get RELEASE_VERSION, RELEASE_TAG and RELEASE_OUT.
#
# Exit: 0 done; 3 refused, the line says why; 1 it could not be decided, or a command failed; 2 usage
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/plugin-binary-meta.sh" || { echo "one-release: plugin-binary-meta.sh could not be loaded" >&2; exit 1; }
. "$HERE/resolve-marketplace.sh" || { echo "one-release: resolve-marketplace.sh could not be loaded" >&2; exit 1; }
set +e
usage() { echo "one-release: $1" >&2; echo "usage: one-release.sh check | plan | prepare [--version X.Y.Z] | publish --version X.Y.Z   [--dir REPOSITORY]" >&2; exit 2; }
refuse() { echo "RELEASE: refused — $1"; exit 3; }
fail() { echo "RELEASE: unknown — $1"; exit 1; }
step() { echo "== $1"; }

cmd="${1:-}"; [ $# -gt 0 ] && shift
DIR=.; VERSION=""
while [ $# -gt 0 ]; do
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
known = {"repository", "plugin_dir", "version_files", "test", "build", "notarize", "assets"}
if set(c) - known: stop("%s has unknown keys: %s" % (sys.argv[1], ", ".join(sorted(set(c) - known))))
for k in ("repository", "test", "build"):
    if not isinstance(c.get(k), str) or not c[k].strip(): stop("%s needs \"%s\"" % (sys.argv[1], k))
if not isinstance(c.get("notarize", ""), str): stop("\"notarize\" must be a command")
if not re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*", c["repository"]): stop("\"repository\" must be owner/repo")
a = c.get("assets")
if not isinstance(a, list) or not a or not all(isinstance(x, str) and re.fullmatch(r"[A-Za-z0-9_][A-Za-z0-9_.+-]*", x) for x in a) or len(set(a)) != len(a):
    stop("\"assets\" must be a list of different file names")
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
ASSETS=$(conf assets); PLUGIN=$(conf plugin_dir)
NUMBERS=$(py numbers) || fail "a version could not be read (the reason is above)"
highest() { cut -f2 | sort -t. -k1,1n -k2,2n -k3,3n | tail -1; }
HIGH=$(printf '%s\n' "$NUMBERS" | highest)
same() { [ "$(printf '%s\n' "$NUMBERS" | cut -f2 | sort -u | grep -c .)" = 1 ]; }
# The number that the wrapper asks for, when the plugin is here: it has to be the number of the plugin.
pin_is() {
  local p rc m
  [ -n "$PLUGIN" ] || return 0
  m=$(plugin_manifest_path "$PLUGIN") || fail "$PLUGIN has no plugin manifest"
  p=$(plugin_binary_pin "$PLUGIN" "$m"); rc=$?; p=${p%%|*}
  [ "$rc" = 0 ] || fail "the version that the wrapper of $PLUGIN downloads could not be read"
  [ "$p" = "$1" ] || refuse "the wrapper of $PLUGIN downloads $p and the plugin is $1: name the place that has $p in \"version_files\""
}
# release <tag>: sets R to none, draft or public, and R_FILES to its files. "Not found" is an answer; an error is not.
release() {
  local out
  out=$("$GH" api "repos/$REPO/releases?per_page=100" --paginate --jq ".[] | select(.tag_name == \"$1\") | (if .draft then \"draft\" else \"public\" end), .assets[].name" 2>&1) \
    || fail "the releases of $REPO could not be read: $(printf '%s\n' "$out" | tail -1)"
  R=$(printf '%s\n' "$out" | sed -n 1p); [ -n "$R" ] || R=none
  R_FILES=$(printf '%s\n' "$out" | sed 1d)
}
lacks() { printf '%s\n' "$ASSETS" | while IFS= read -r a; do printf '%s\n' "$R_FILES" | grep -qxF -- "$a" || printf '%s ' "$a"; done; }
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
lower() { tr '[:upper:]' '[:lower:]'; }
URL=$(git remote get-url --push origin | sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##')
[ "$(printf '%s' "$URL" | lower)" = "$(printf '%s' "$REPO" | lower)" ] || { _pbm_test_on && [ "${ONE_RELEASE_ORIGIN:-}" = "$URL" ]; } \
  || refuse "origin is $URL and $CONFIG names $REPO"
[ "$(git branch --show-current)" = "$BRANCH" ] || refuse "releases are made on $BRANCH, and this is $(git branch --show-current)"
git fetch -q origin "$BRANCH" || fail "origin could not be fetched"
REMOTE=$(git rev-parse FETCH_HEAD); HEAD=$(git rev-parse HEAD)
parent() { git rev-parse -q --verify 'HEAD~1^{commit}' 2>/dev/null; }
clean() { [ -z "$(git status --porcelain)" ]; }
TAGS=$(git ls-remote --tags origin 'v*') || fail "the tags of origin could not be read"
LAST=$(printf '%s\n' "$TAGS" | sed -nE 's#^[0-9a-f]+[[:space:]]+refs/tags/v([0-9]+\.[0-9]+\.[0-9]+)$#v	\1#p' | highest)
tagged() { printf '%s\n' "$TAGS" | awk -v t="refs/tags/v$1" '$2 == t || $2 == t "^{}" { c = $1 } END { if (c) print c }'; }

# The number after the highest one in use: a breaking change is a major step (minor before 1.0.0), feat: a minor one, else a patch.
next() {
  local top=$HIGH kind=patch log range=$REMOTE
  if [ -n "$LAST" ]; then
    version_gt "$LAST" "$top" && top=$LAST
    git fetch -q origin "refs/tags/v$LAST" || fail "tag v$LAST could not be fetched"
    range="FETCH_HEAD..$REMOTE"
    [ "$(git rev-list --count "$range")" != 0 ] || refuse "nothing changed since v$LAST"
  fi
  log=$(git log --format='%s%n%b' "$range")
  if printf '%s\n' "$log" | grep -qE '^[a-z]+(\([^)]*\))?!: |^BREAKING CHANGE: '; then case "$top" in 0.*) kind=minor ;; *) kind=major ;; esac
  elif printf '%s\n' "$log" | grep -qE '^feat(\([^)]*\))?: '; then kind=minor; fi
  printf '%s\n' "$top" | awk -F. -v k="$kind" '{ if (k == "major") print $1 + 1 ".0.0"; else if (k == "minor") print $1 "." $2 + 1 ".0"; else print $1 "." $2 "." $3 + 1 }'
}
if [ "$cmd" = plan ]; then
  N=$(next); rc=$?; [ "$rc" = 0 ] || { printf '%s\n' "$N"; exit "$rc"; }
  echo "last release: ${LAST:-none}"; printf '%s\n' "$NUMBERS" | awk -F'\t' '{ print "now: " $1 " has " $2 }'
  if [ -n "$LAST" ]; then git fetch -q origin "refs/tags/v$LAST" && git log --format='change: %h %s' "FETCH_HEAD..$REMOTE"; fi
  echo "next: $N"; exit 0
fi

state() { S="$(git rev-parse --absolute-git-dir)/harness-release/v$VERSION"; OUT="$S/out"; }
command_of() { # <key>: run a command of the configuration
  local c; c=$(conf "$1"); [ -n "$c" ] || return 0
  step "$1: $c"
  RELEASE_VERSION=$VERSION RELEASE_TAG="v$VERSION" RELEASE_OUT="$OUT" bash -c "$c" || fail "$1 failed, and nothing after it was done"
}
sums() { ( cd "$1" && printf '%s\n' "$ASSETS" | { while IFS= read -r a; do [ -f "$a" ] && shasum -a 256 -- "$a" || exit 1; done; } ) 2>/dev/null; }

if [ "$cmd" = prepare ]; then
  clean || refuse "there are changes that are not committed"
  mine() { [ "$(parent)" = "$REMOTE" ] && [ "$(git log -1 --format=%s)" = "chore: release v$1" ] && same && [ "$HIGH" = "$1" ]; }
  # Run again after a failed test or build: the commit is there already.
  if [ -z "$VERSION" ]; then
    if mine "$HIGH"; then VERSION=$HIGH
    else VERSION=$(next); rc=$?; [ "$rc" = 0 ] || { printf '%s\n' "$VERSION"; exit "$rc"; }; fi
  fi
  [ -z "$(tagged "$VERSION")" ] || refuse "origin has a tag v$VERSION already"
  if [ "$HEAD" = "$REMOTE" ]; then
    version_gt "$VERSION" "$HIGH" || refuse "$VERSION is not above every number in use (the highest is $HIGH)"
    [ -z "$LAST" ] || version_gt "$VERSION" "$LAST" || refuse "$VERSION is not above the last release, v$LAST"
    step "write $VERSION"
    py write "$VERSION" || fail "nothing was written (the reason is above)"
    printf '%s\n' "$NUMBERS" | cut -f1 | sort -u | while IFS= read -r f; do git add -- "$f" || exit 1; done && git commit -q -m "chore: release v$VERSION" || fail "the commit failed; the new number is in the files"
  elif mine "$VERSION"; then step "the commit for v$VERSION is there already"
  else refuse "$BRANCH and origin/$BRANCH are not the same commit: push or pull first"; fi
  NUMBERS=$(py numbers) || fail "a version could not be read after it was written"
  pin_is "$VERSION"
  state; rm -rf "$S"; mkdir -p "$OUT" || fail "$OUT could not be made"
  command_of test; command_of build
  clean && [ "$(git log -1 --format=%s)" = "chore: release v$VERSION" ] || refuse "test or build changed the repository: $(git status --porcelain | head -3 | tr '\n' ' ')"
  sums "$OUT" > "$S/sums" || fail "build did not put every file into \$RELEASE_OUT: $(words)"
  git rev-parse HEAD > "$S/commit"
  echo "RELEASE: ready — v$VERSION is built from $(git rev-parse --short HEAD), and nothing has left this computer"
  echo "publish --version $VERSION: $([ -z "$(conf notarize)" ] || printf 'runs notarize, ')pushes the tag v$VERSION, publishes $(words) on $REPO, and pushes $BRANCH"
  exit 0
fi

[ -n "$VERSION" ] || usage "publish needs --version, as prepare printed it"
state
[ -f "$S/commit" ] && [ -f "$S/sums" ] || refuse "v$VERSION is not prepared here: run prepare --version $VERSION first"
[ "$HEAD" = "$(cat "$S/commit")" ] && clean || refuse "the repository changed after prepare: run prepare --version $VERSION again"
T=$(tagged "$VERSION")
if [ "$REMOTE" != "$HEAD" ] && [ "$(parent)" != "$REMOTE" ]; then
  [ -z "$T" ] || refuse "origin/$BRANCH moved, and the tag v$VERSION is out already: merge origin/$BRANCH, look at the result, and push it by hand"
  refuse "origin/$BRANCH moved after prepare, so $BRANCH could not be pushed at the end. Take the release commit back (git reset --keep origin/$BRANCH) and run prepare again"
fi
[ -z "$T" ] || [ "$T" = "$HEAD" ] || refuse "the tag v$VERSION on origin is another commit"
[ "$(sums "$OUT")" = "$(cat "$S/sums")" ] || refuse "the files in $OUT are not the ones that were built: run prepare --version $VERSION again"
if [ ! -f "$S/notarized" ]; then
  command_of notarize
  sums "$OUT" > "$S/sums" || fail "a file is missing after notarize"
  : > "$S/notarized"
fi
step "tag v$VERSION"
[ -n "$T" ] || git push -q origin "$HEAD:refs/tags/v$VERSION" || fail "the tag could not be pushed, and nothing is published"
step "release v$VERSION"
release "v$VERSION"
FILES=(); while IFS= read -r a; do FILES+=("$OUT/$a"); done <<A
$ASSETS
A
if [ "$R" = none ]; then
  "$GH" release create "v$VERSION" "${FILES[@]}" --repo "$REPO" --verify-tag --draft --title "v$VERSION" --generate-notes >/dev/null || fail "the draft could not be made: run publish again"
elif [ "$R" = draft ]; then "$GH" release upload "v$VERSION" "${FILES[@]}" --repo "$REPO" --clobber >/dev/null || fail "the files could not be uploaded to the draft: run publish again"; fi
# Download what users would get, before it is public, and compare it with what was built.
rm -rf "$S/back"; mkdir "$S/back" && "$GH" release download "v$VERSION" --repo "$REPO" --dir "$S/back" >/dev/null || fail "the release could not be downloaded: run publish again"
[ "$(sums "$S/back")" = "$(cat "$S/sums")" ] || refuse "the files of release v$VERSION are not the ones that were built"
if [ "$R" != public ]; then "$GH" release edit "v$VERSION" --repo "$REPO" --draft=false --latest >/dev/null || fail "the draft could not be published: run publish again"; fi
release "v$VERSION"
[ "$R" = public ] && [ -z "$(lacks)" ] || fail "release v$VERSION is not public with all its files, so $BRANCH was not pushed: run publish again"
step "push $BRANCH"
[ "$REMOTE" = "$HEAD" ] || git push -q origin "$HEAD:refs/heads/$BRANCH" || fail "v$VERSION is released, but $BRANCH could not be pushed, so users keep the last version: run publish again"
echo "RELEASE: ok — v$VERSION is public, and $BRANCH names it"
if [ -n "$PLUGIN" ]; then echo "next: /harness-devtools:plugin-update for the plugin in $PLUGIN"
else echo "next: /harness-devtools:plugin-update for every plugin that 'plugin-release-check.sh ships --repo $REPO' names"; fi
