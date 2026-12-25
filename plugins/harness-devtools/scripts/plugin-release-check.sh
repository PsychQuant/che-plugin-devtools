#!/usr/bin/env bash
# A plugin that ships a binary: may this state be published? And which plugins ship this repository's binary? (#108)
#
# A plugin and the binary it ships always have the same version. Claude Code keeps an installed plugin by the plugin's own
# version: when only the binary pin changes, no installed plugin is replaced, and the new binary reaches nobody. When only
# the plugin changes, the binary is released again under the new number, so there is never a number that names nothing.
#
#   plugin-release-check.sh publish --plugin-dir <dir> [--base <ref>] [--repo <owner/repo>] [--release-checked]
#   plugin-release-check.sh next    --version <x.y.z> --new-pin <x.y.z> [--plugin-dir <dir> [--base <ref>]]
#   plugin-release-check.sh ships   --repo <owner/repo>
#
# publish compares HEAD, the commit that a push sends, with what is published (<base>, by default the branch's upstream),
#   and prints one line `PUBLISH: <word> — <text>`. What is not committed does not count. `--base none`: nothing is published yet.
#   0  ok       neither number changed, or both rose to one number and its release has the files
#   4  unchecked  the version rose, but the pin cannot be read (the files of the plugin were compared instead), so nobody knows
#               whether its release exists. Not a pass: look at the release, then run it again with --release-checked
#   3  refused  a number changed and the two are not the same, or the version did not rise, or the release or one of its
#               files is missing. A wrapper that would fall back to the last release does not make up for a missing one
#   1  unknown  it could not be decided. Not a pass. When only the repository of a wrapper is missing, --repo gives it
#   2  usage
# next prints the plugin version that goes with a new pin, which is the pin itself. --version is the one in the manifest now.
#   The manifest may have the new number already, when only its pin is behind. With --plugin-dir that is accepted as long as
#   the published plugin (<base>, by default the branch's upstream) is below it.
#   3  the plugin already has that number or a higher one: the line on stderr names the number the binary has to be released as
# ships prints `<plugin><TAB><marketplace><TAB><dir>` for every plugin on this computer whose wrapper downloads from the
#   repository, once for each marketplace, however many checkouts of it there are. A plugin whose download site cannot be
#   read is listed too when its files name the repository. One whose files never have the repository's name is not looked at.
#   0  every plugin was decided: no line means that none was found here
#   3  the lines are right, and the plugins named on stderr could not be decided: one of them may ship the binary too
#   1  no marketplace could be read. Not "none"
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/plugin-binary-meta.sh" && . "$HERE/resolve-marketplace.sh" || { echo "plugin-release-check: the helper scripts next to this file could not be loaded" >&2; exit 1; }
set +e
export GIT_OPTIONAL_LOCKS=0   # git status must not write the index of the user
TMP=""; trap '[ -z "$TMP" ] || rm -rf "$TMP"' EXIT

usage() { printf 'plugin-release-check: %s\nusage: plugin-release-check.sh publish --plugin-dir D [--base REF] [--repo O/R] [--release-checked] | next --version V --new-pin N [--plugin-dir D] | ships --repo O/R\n' "$1" >&2; exit 2; }
say() { printf 'PUBLISH: %s — %s\n' "$1" "$2"; }
unknown() { say unknown "$1"; exit 1; }
refused() { say refused "$1"; exit 3; }
version_of() { python3 -I -c 'import json,sys
v = json.load(open(sys.argv[1])).get("version")
print(v if isinstance(v, str) else "")' "$1" 2>/dev/null; }
xyz() { version_gt "$1" 0.0.0; [ $? != 2 ]; }
patch_after() { printf '%s\n' "$1" | awk -F. '{ print $1 "." $2 "." $3 + 1 }'; }
SAME="A plugin and its binary always have the same version, also when only the plugin changed: publish the binary under the new number, then set both to it"

# downloads_elsewhere <dir>: a file outside bin/ and hooks/ downloads a release. The helper does not read pins there.
downloads_elsewhere() {
  local here f
  here=$(printf '%s' "$1" | sed 's/[][\.*^$+?(){}|]/\\&/g')
  f=$(grep -rIlE --exclude='*.md' --exclude-dir=.git --exclude-dir=tests "$_PBM_RELEASE_RE" "$1" 2>/dev/null | grep -vE "^$here/(bin|hooks)/[^/]*\$")
  [ -n "$f" ]
}
# state <dir>: the pin a plugin folder holds. Sets PIN_KIND (none, read, unread), PIN, MANIFEST and VER.
state() {
  local rc
  PIN_KIND=none; PIN=""; VER=""
  MANIFEST=$(plugin_manifest_path "$1") || { MANIFEST=""; return 1; }
  VER=$(version_of "$MANIFEST")
  PIN=$(plugin_binary_pin "$1" "$MANIFEST"); rc=$?; PIN=${PIN%%|*}
  case "$rc" in
    0) PIN_KIND=read; return 0 ;;
    1) ;;
    2) # several wrappers, each with a readable pin of its own: all of them together are the pin
       PIN_KIND=read; PIN=$(plugin_binary_wrappers "$1" "$MANIFEST" | cut -d'|' -f2,6 | grep -v '|$' | sort | tr '|\n' '= ' | sed 's/ $//'); return 0 ;;
    *) PIN_KIND=unread; PIN=""; return 0 ;;
  esac
  # No wrapper in bin/ or hooks/ has a pin. That is "none" only when nothing else points to one.
  PIN=""
  if [ -e "$1/.gitlinks" ] || [ -n "$(plugin_binary_version_key "$MANIFEST" 2>/dev/null)" ] || downloads_elsewhere "$1"; then PIN_KIND=unread; return 0; fi
  plugin_is_binary_backed "$1" "$MANIFEST" >/dev/null; [ $? != 4 ] || PIN_KIND=unread
  return 0
}
# export_tree <root> <tree> <to>: the files of a tree as they are checked out
# A submodule is an empty folder there; its commit is written down in .gitlinks, so that a changed one is seen.
export_tree() { mkdir -p "$3" && git -C "$1" ls-tree -r "$2" | grep '^160000 ' > "$3/.gitlinks"; [ -s "$3/.gitlinks" ] || rm -f "$3/.gitlinks"
  [ -d "$3" ] && GIT_INDEX_FILE="$TMP/index" git -C "$1" read-tree "$2" && GIT_INDEX_FILE="$TMP/index" git -C "$1" checkout-index -a -q --prefix="$3/"; }

cmd="${1:-}"; [ $# -gt 0 ] && shift
CHECKED=no; DIR=""; BASE=""; VERSION=""; NEW=""; REPO=""
while [ $# -gt 0 ]; do
  if [ "$1" = --release-checked ]; then CHECKED=yes; shift; continue; fi
  [ $# -ge 2 ] && [ -n "$2" ] || usage "$1 needs a value"
  case "$1" in
    --plugin-dir) DIR=$2 ;; --base) BASE=$2 ;; --version) VERSION=$2 ;; --new-pin) NEW=$2 ;; --repo) REPO=$2 ;;
    *) usage "unknown option $1" ;;
  esac
  shift 2
done

publish() {
  local dir rel root base head was wasv waskind now nowv nowkind rows asset repo pin src from names checked=0 mrel MANIFEST_NOW changed open="" dirty="" tree treenow="" kept=""
  dir=$(cd "$DIR" 2>/dev/null && pwd -P) || unknown "no such folder: $DIR"
  root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || unknown "$DIR is not in a git repository"
  # git's own spelling of the path: a file system that ignores case accepts others
  rel=$(git -C "$dir" rev-parse --show-prefix) || unknown "$DIR is not in a git repository"
  rel=${rel%/}
  [ -z "$rel" ] || rel=$(git -C "$root" -c core.quotePath=false ls-files --full-name -- ":(icase,literal)$rel" 2>/dev/null | head -1 | cut -c1-"${#rel}") || rel=""
  [ -n "$rel" ] || rel=$(git -C "$dir" rev-parse --show-prefix | sed 's#/$##')
  if [ -z "$BASE" ]; then
    BASE=$(git -C "$root" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || unknown "this branch has no upstream to compare with; give --base"
  fi
  base=none
  if [ "$BASE" != none ]; then base=$(git -C "$root" rev-parse -q --verify "$BASE^{commit}" 2>/dev/null) || unknown "$BASE is not a commit here"; fi
  head=$(git -C "$root" rev-parse -q --verify "HEAD^{commit}" 2>/dev/null) || unknown "there is no commit yet"
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/plugin-release-check.XXXXXX") || unknown "mktemp failed"
  tree=$(git -C "$root" rev-parse -q --verify "$head:$rel" 2>/dev/null) || unknown "HEAD has no folder ${rel:-.}: commit the plugin first"
  treenow=$tree
  export_tree "$root" "$tree" "$TMP/now" || unknown "the plugin could not be read from HEAD"
  [ -z "$(git -C "$root" status --porcelain --untracked-files=all -- ":(literal)${rel:-.}")" ] || dirty=" (this folder has changes that are not committed; they are not part of the push)"
  state "$TMP/now" || unknown "$DIR has no plugin manifest in HEAD"
  now=$PIN; nowkind=$PIN_KIND; nowv=$VER; MANIFEST_NOW=$MANIFEST; mrel=${MANIFEST#"$TMP/now/"}
  waskind=none; was=""; wasv=""
  # Another folder name does not make a new plugin: the published one is looked up by the name in its manifest.
  if [ "$base" != none ] && ! git -C "$root" cat-file -e "$base:$rel" 2>/dev/null; then
    from=$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1]))["name"])' "$MANIFEST_NOW" 2>/dev/null)
    case "$from" in ''|*[!A-Za-z0-9._-]*) ;; *)
      from=$(git -C "$root" grep -lE "\"name\"[[:space:]]*:[[:space:]]*\"$(printf '%s' "$from" | sed 's/\./\\./g')\"" "$base" -- ':(glob)**/plugin.json' 2>/dev/null | sed "s/^$base://; s#/*plugin\.json\$##; s#/*\.claude-plugin\$##; s#^\$#.#" | sort -u)
      case "$(printf '%s\n' "$from" | grep -c .)" in
        0) ;;
        1) rel=$from; [ "$rel" != . ] || rel="" ;;
        *) unknown "the published state has no folder ${rel:-.}, and several others with a plugin of that name ($(printf '%s' "$from" | tr '\n' ' ')): keep the old folder name for this push, or, when the plugin is new, use --base none" ;;
      esac ;;
    esac
  fi
  if [ "$base" != none ] && tree=$(git -C "$root" rev-parse -q --verify "$base:$rel" 2>/dev/null); then
    export_tree "$root" "$tree" "$TMP/was" || unknown "the published plugin could not be read from $BASE"
    # A folder without a manifest was not a plugin yet. One with a manifest whose version cannot be read is not "new".
    if state "$TMP/was"; then
      was=$PIN; waskind=$PIN_KIND; wasv=$VER
      xyz "$wasv" || { [ "$nowkind$waskind" = nonenone ] || unknown "the version of the published plugin cannot be read, or '$wasv' is not x.y.z"; }
    fi
  fi
  if [ "$nowkind$waskind" = nonenone ]; then say ok "this plugin pins no binary"; return 0; fi
  xyz "$nowv" || unknown "the plugin version '$nowv' is not x.y.z"
  case "$nowkind/$waskind" in
    read/read) [ "$was" = "$now" ] && [ "$wasv" = "$nowv" ] && changed=no || changed=yes ;;
    unread/unread) # wrappers with different pins, or a pin the helper cannot read: the files are compared instead, without the texts
      if diff -rq -x '*.md' "$TMP/was" "$TMP/now" >/dev/null 2>&1; then changed=no; else changed=yes; fi ;;
    *) changed=yes ;;
  esac
  if [ "$changed" = no ]; then
    if [ "$nowkind" = read ]; then
      [ "$treenow" = "$tree" ] || kept="; the version is still $nowv, so installed plugins do not get this change until the next release"
      [ "$now" = "$nowv" ] || kept="$kept; the plugin is $nowv and its binary is not: the next release gives both one number"
      say ok "the pin is v$now, as published$kept$dirty"
    else say ok "the pin cannot be read, and every file that can hold it is as published$dirty"; fi
    return 0
  fi
  if [ -n "$wasv" ]; then
    version_gt "$nowv" "$wasv"
    case $? in
      0) ;;
      1) case "$nowkind" in
           unread) refused "a file that can hold the pin changed, the pin cannot be read, and the plugin version did not rise (published $wasv, here $nowv). Raise \"version\" in $mrel$dirty" ;;
           none) refused "the plugin had a binary pin and has none now, and the plugin version did not rise (published $wasv, here $nowv). Raise \"version\" in $mrel: installed plugins keep the old pin until that number changes$dirty" ;;
         esac
         if version_gt "$now" "$wasv"; then refused "the pin went from ${was:-(not readable)} to v$now and the plugin version did not rise (published $wasv, here $nowv). Set \"version\" in $mrel to $now: installed plugins are replaced only when that number changes$dirty"; fi
         refused "the plugin version did not rise (published $wasv, here $nowv), and the binary v$now is not above it either. Publish the binary as $(patch_after "$wasv") or higher, then set both to that number$dirty" ;;
      *) unknown "the plugin versions '$wasv' and '$nowv' cannot be compared" ;;
    esac
  fi
  if [ "$nowkind" = read ] && version_gt "$now" "$nowv"; then refused "the plugin is $nowv and its binary is $now. Both always have the same version. Set \"version\" in $mrel to $now$dirty"; fi
  if [ "$nowkind" = read ] && [ "$now" != "$nowv" ]; then refused "the plugin is $nowv and its binary is $now. $SAME$dirty"; fi
  if [ "$nowkind" = none ]; then say ok "the plugin has no binary pin any more, and its version rose ($wasv → $nowv)$dirty"; return 0; fi
  # The release comes first: a plugin never names one that does not exist or lacks its file.
  rows=$(plugin_binary_wrappers "$TMP/now" "$MANIFEST_NOW")
  while IFS='|' read -r from src asset _ repo pin _; do
    [ -n "$pin" ] || continue
    [ -n "$repo" ] || repo=$REPO
    if [ -z "$repo" ]; then open="${open:+$open, }$src"; continue; fi
    if ! names=$(release_assets "$repo" "$pin"); then
      refused "the pin names v$pin, and that release of $repo could not be read, or it is still a draft: publish the binary first (or sign in to gh and try again). $SAME"
    fi
    checked=$((checked + 1))
    if [ -z "$asset" ]; then echo "note: $src does not declare the name of its file; only the release v$pin of $repo was checked"; continue; fi
    grep -qxF -- "$asset" <<<"$names" || refused "release v$pin of $repo has no file named $asset: upload it first"
  done <<EOF
$rows
EOF
  [ -z "$open" ] || unknown "the repository that $open downloads from cannot be read, so its release was not checked: give it with --repo owner/repo"
  if [ "$nowkind" = unread ]; then
    if [ "$CHECKED" = yes ]; then say ok "the plugin version rose (${wasv:-new} → $nowv); the pin cannot be read, and its release was looked at by hand$dirty"; return 0; fi
    say unchecked "the plugin version rose (${wasv:-new} → $nowv), but the pin cannot be read. Look at the release that it names: does it exist, does it have the file, and does it have the number of the plugin? Then run this again with --release-checked$dirty"; exit 4
  fi
  say ok "pin ${was:-(new plugin)} → v$now, plugin version ${wasv:-(new)} → $nowv; $checked wrapper(s) checked against their release$dirty"
}

# names <pattern> <dir>: a file of the plugin, other than its texts and tests, has the pattern. git leaves build output out.
names() {
  if git -C "$2" rev-parse --git-dir >/dev/null 2>&1 && ! git -C "$2" check-ignore -q . 2>/dev/null; then git -C "$2" grep --untracked -qIiE "$1" -- . ':(exclude)*.md' ':(exclude,glob)**/tests/**' ':(exclude,glob)**/test-*' 2>/dev/null
  else grep -rIiqE --exclude='*.md' --exclude='test-*' --exclude-dir=tests "$1" "$2" 2>/dev/null; fi
}
# present <owner/repo>: the name GitHub has for it now, in small letters; nothing when GitHub does not answer
present() { local g; g=$(_pbm_gh) || return 0; "$g" repo view "$1" --json nameWithOwner --jq .nameWithOwner 2>/dev/null | tr '[:upper:]' '[:lower:]' | grep -xE '[a-z0-9_.-]+/[a-z0-9_.-]+' | head -1; }
# away_in <marketplace> <root>: its plugins whose files are not in this checkout, for a note
away_in() {
  python3 -I - "$2/.claude-plugin/marketplace.json" "$2" "$1" 2>/dev/null <<'PY'
import json, os, sys
for p in json.load(open(sys.argv[1])).get("plugins", []):
    s = p.get("source")
    if not isinstance(s, str) or "://" in s or not os.path.isdir(os.path.join(sys.argv[2], s)):
        print("away", p.get("name", "?"), sys.argv[3], sys.argv[2], sep="\t")
PY
}
# ships_in <marketplace> <root> <done>: one line for each of its plugins that may ship the binary, `ships|open <TAB> plugin
# <TAB> marketplace <TAB> dir`. A plugin whose files never have the name of the repository cannot download from it, so it is
# passed over at once. <done> has the plugins that an earlier checkout answered, as `|name|`.
ships_in() {
  local p d r rc src
  marketplace_plugin_names "$2" | while IFS= read -r p; do
    case "$3" in *"|$p|"*) continue ;; esac
    if ! d=$(resolve_plugin_dir "$2" "$p" 2>/dev/null); then
      # its files are elsewhere, or its folder is missing: only the source and the name are known
      src=$(plugin_source_of "$2" "$p" 2>/dev/null)
      if printf '%s\n' "$src" | grep -qiE "(^|[^A-Za-z0-9._-])$WANT_RE(\.git)?([^A-Za-z0-9._-]|\$)"; then printf 'ships\t%s\t%s\t%s\n' "$p" "$1" "$2"
      elif printf '%s\n%s\n' "$src" "$p" | grep -qiE "(^|[^A-Za-z0-9._-])$NAME_RE(\.git)?([^A-Za-z0-9._-]|\$)"; then printf 'open\t%s\t%s\t%s\n' "$p" "$1" "$2"
      else printf 'away\t%s\t%s\t%s\n' "$p" "$1" "$2"; fi
      continue
    fi
    names "(^|[^A-Za-z0-9._-])$NAME_RE(\.git)?([^A-Za-z0-9._-]|\$)" "$d" || continue
    r=$(plugin_binary_repo "$d"); rc=$?
    r=$(printf '%s' "$r" | tr '[:upper:]' '[:lower:]')
    if [ "$r" = "$WANT" ] || { [ -n "$r" ] && [ "$r" = "$NOW" ]; }; then printf 'ships\t%s\t%s\t%s\n' "$p" "$1" "$d"; continue; fi
    if [ "$rc" = 0 ]; then
      # The same name under another owner: a repository that moved keeps its old address, and GitHub knows the present one.
      case "${r#*/}" in "${WANT#*/}"|"${NOW#*/}") ;; *) continue ;; esac
      r=$(present "$r"); [ -n "$r" ] && [ "$r" = "${NOW:-$WANT}" ] && rc=ships || rc=open
      printf '%s\t%s\t%s\t%s\n' "$rc" "$p" "$1" "$d"; continue
    fi
    # the download site cannot be read, or stands outside bin/ and hooks/
    names "$_PBM_RELEASE_RE" "$d" || continue
    if names "(^|:-|[^A-Za-z0-9._-])$WANT_RE(\.git)?([^A-Za-z0-9._-]|\$)" "$d"; then printf 'ships\t%s\t%s\t%s\n' "$p" "$1" "$d"
    else printf 'open\t%s\t%s\t%s\n' "$p" "$1" "$d"; fi
  done
}

# mentions <pattern> <root>: a file of the checkout has the pattern. git grep does not enter a submodule, a nested clone or an
# ignored folder, so a plugin that stands in one is asked by itself.
mentions() {
  local d
  names "$1" "$2" && return 0
  python3 -I - "$2" <<'PY' 2>/dev/null | while IFS= read -r d; do ! names "$1" "$d" || { echo yes; break; }; done | grep -q yes
import json, os, subprocess, sys
root = os.path.realpath(sys.argv[1])
own, same = [], []
for p in json.load(open(os.path.join(root, ".claude-plugin/marketplace.json"))).get("plugins", []):
    s = p.get("source")
    d = os.path.realpath(os.path.join(root, s)) if isinstance(s, str) else ""
    if not d.startswith(root + os.sep) or not os.path.isdir(d): continue
    a = d
    while a != root and not os.path.exists(os.path.join(a, ".git")): a = os.path.dirname(a)
    (same if a == root else own).append(d)
if same:
    r = subprocess.run(["git", "-C", root, "check-ignore", "--stdin"], input="\n".join(same) + "\n", capture_output=True, text=True)
    own += r.stdout.splitlines()
print("\n".join(own))
PY
}
# scan: the rows of every marketplace, from lines `name <TAB> root` that are sorted by name. A function, because bash 3.2
# cannot read a `case` inside $( ).
scan() {
  local DONE="" LAST="" SEEN="" SUM GOT NEW mp root
  while IFS="$(printf '\t')" read -r mp root; do
    [ -n "$root" ] || continue
    [ "$mp" = "$LAST" ] || { DONE=""; SEEN=""; LAST=$mp; }
    SUM=$(cksum < "$root/.claude-plugin/marketplace.json" 2>/dev/null | tr ' ' '-')
    case "$SEEN" in *"|$SUM|"*) continue ;; esac
    if ! mentions "(^|[^A-Za-z0-9._-])$NAME_RE(\.git)?([^A-Za-z0-9._-]|\$)" "$root"; then
      case "$SEEN" in *"|away-$SUM|"*) ;; *) SEEN="$SEEN|away-$SUM|"; away_in "$mp" "$root" ;; esac
      continue
    fi
    GOT=$(ships_in "$mp" "$root" "$DONE"); [ -n "$GOT" ] || continue
    printf '%s\n' "$GOT"
    NEW=$(printf '%s\n' "$GOT" | awk -F'\t' '$1 == "ships" { printf "|%s|", $2 }')
    [ -z "$NEW" ] || { DONE="$DONE$NEW"; SEEN="$SEEN|$SUM|"; }
  done
}

case "$cmd" in
publish) [ -n "$DIR" ] || usage "publish needs --plugin-dir"; publish ;;
next)
  xyz "$VERSION" && xyz "$NEW" || usage "next needs --version and --new-pin as x.y.z"
  if version_gt "$NEW" "$VERSION"; then printf '%s\n' "$NEW"; exit 0; fi
  if [ "$NEW" = "$VERSION" ] && [ -n "$DIR" ]; then
    [ -n "$BASE" ] || BASE='@{u}'
    PUB=$(cd "$DIR" 2>/dev/null && m=$(plugin_manifest_path .) && git show "$BASE:./${m#./}" 2>/dev/null | python3 -I -c 'import json,sys; print(json.load(sys.stdin)["version"])' 2>/dev/null)
    if version_gt "$NEW" "$PUB"; then printf '%s\n' "$NEW"; exit 0; fi
  fi
  echo "plugin-release-check: the plugin is $VERSION and the binary $NEW is not above it: publish the binary as $(patch_after "$VERSION") or higher, then set both to that number" >&2
  exit 3 ;;
ships)
  case "$REPO" in */*/*|/*|*/|-*|*[!A-Za-z0-9._/-]*) usage "--repo must be owner/repo" ;; */*) ;; *) usage "ships needs --repo owner/repo" ;; esac
  WANT=$(printf '%s' "$REPO" | tr '[:upper:]' '[:lower:]')
  # A repository that was renamed or moved: its present name counts as well as the one given.
  NOW=$(present "$REPO"); [ "$NOW" != "$WANT" ] || NOW=""
  WANT_RE=$(printf '%s' "$WANT" | sed 's/\./\\./g'); NAME_RE=${WANT_RE#*/}
  if [ -n "$NOW" ]; then N=$(printf '%s' "$NOW" | sed 's/\./\\./g'); NAME_RE="($NAME_RE|${N#*/})"; WANT_RE="($WANT_RE|$N)"; fi
  # The source checkouts first, then the installed copies: those count for a marketplace whose source is not on this computer.
  COPIES="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/plugins/marketplaces"
  INDEX=$(marketplace_index)
  EXTRA=$(find "$COPIES" -maxdepth 3 -path '*/.claude-plugin/marketplace.json' 2>/dev/null | while IFS= read -r f; do
    n=$(_marketplace_name_of "$f") && _valid_name "$n" || continue
    printf '%s\n' "$INDEX" | cut -f1 | grep -qxF -- "$n" || printf '%s\t%s\n' "$n" "${f%/.claude-plugin/marketplace.json}"
  done)
  INDEX=$(printf '%s\n%s\n' "$INDEX" "$EXTRA" | grep .)
  [ -n "$INDEX" ] || { echo "plugin-release-check: no marketplace could be read on this computer, so nothing is known about its plugins" >&2; exit 1; }
  # A marketplace can have a hundred checkouts. One is passed over when no file in it has the name of the repository, and when
  # one with the same manifest already had a plugin that ships the binary.
  ROWS=$(printf '%s\n' "$INDEX" | sort -s -t "$(printf '\t')" -k1,1 | scan)
  # One line for each plugin of each marketplace: any checkout that ships it counts, else any that could not be decided.
  printf '%s\n' "$ROWS" | awk -F'\t' '$1 == "ships" && !seen[$2 FS $3]++ { print $2 "\t" $3 "\t" $4 }' | sort
  printf '%s\n' "$ROWS" | awk -F'\t' -v c="$COPIES/" '$1 == "ships" && index($4, c) == 1 && !seen[$2 FS $3]++ { print "plugin-release-check: only the installed copy of " $2 " (" $3 ") is on this computer; its source checkout was not found, so plugin-update cannot change it here" }' >&2
  OPEN=$(printf '%s\n' "$ROWS" | awk -F'\t' '{ k = $2 FS $3 } $1 == "ships" { s[k] = 1 } $1 == "open" { o[k] = $2 " (" $3 ")" } END { for (k in o) if (!(k in s)) print o[k] }' | sort)
  AWAY=$(printf '%s\n' "$ROWS" | awk -F'\t' '$1 == "away" && !seen[$2 FS $3]++ { n[$3]++ } END { for (m in n) print n[m] " of " m }' | sort -k3 | tr '\n' ',' | sed 's/,$//; s/,/, /g')
  [ -z "$AWAY" ] || echo "plugin-release-check: not looked at, because their files are elsewhere or missing, and neither name nor source points to $REPO: $AWAY" >&2
  [ -n "$OPEN" ] || exit 0
  printf '%s\n' "$OPEN" | sed 's/^/plugin-release-check: the repository that this plugin downloads from cannot be read: /' >&2
  exit 3 ;;
*) usage "unknown command '$cmd'" ;;
esac
