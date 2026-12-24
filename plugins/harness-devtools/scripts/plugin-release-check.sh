#!/usr/bin/env bash
# A plugin that ships a binary: may this state be published? And which plugins ship this repository's binary? (#108)
#
# Claude Code keeps an installed plugin by the plugin's own version. When only the binary pin changes, that version stays
# the same, no installed plugin is replaced, and the new binary reaches nobody. So the version rises with every pin.
#
#   plugin-release-check.sh publish --plugin-dir <dir> [--base <ref>]     default base: the branch's upstream
#   plugin-release-check.sh next    --version <x.y.z> --old-pin <x.y.z> --new-pin <x.y.z>
#   plugin-release-check.sh ships   --repo <owner/repo>
#
# publish compares the working tree with what is published (<base>) and prints one line `PUBLISH: <word> — <text>`:
#   0  ok       the pin did not change, or the plugin version rose with it and the release has the files
#   3  refused  the pin changed and the version did not rise, or the release or one of its files is missing
#   1  unknown  it could not be decided. Not a pass
#   2  usage
# next prints the plugin version that goes with a new pin: the new pin itself for a plugin whose version was the old pin,
#   one patch step otherwise (the two numbers need not be equal, because a plugin has versions of its own).
# ships prints `<plugin><TAB><marketplace><TAB><dir>` for every plugin on this computer whose wrapper downloads from the
#   repository. Exit 0 with no line: none was found here. A plugin whose repository cannot be read is named on stderr.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd)
. "$HERE/plugin-binary-meta.sh" && . "$HERE/resolve-marketplace.sh" || { echo "plugin-release-check: the helper scripts next to this file could not be loaded" >&2; exit 1; }
set +e
TMP=""; trap '[ -z "$TMP" ] || rm -rf "$TMP"' EXIT

usage() { printf 'plugin-release-check: %s\nusage: plugin-release-check.sh publish --plugin-dir D [--base REF] | next --version V --old-pin P --new-pin N | ships --repo O/R\n' "$1" >&2; exit 2; }
say() { printf 'PUBLISH: %s — %s\n' "$1" "$2"; }
unknown() { say unknown "$1"; exit 1; }
refused() { say refused "$1"; exit 3; }
version_of() { python3 -I -c 'import json,sys
v = json.load(open(sys.argv[1])).get("version")
print(v if isinstance(v, str) else "")' "$1" 2>/dev/null; }
xyz() { version_gt "$1" 0.0.0; [ $? != 2 ]; }
next_version() { # <version> <old pin> <new pin>
  if [ "$1" = "$2" ]; then printf '%s\n' "$3"; else printf '%s\n' "$1" | awk -F. '{ print $1 "." $2 "." $3 + 1 }'; fi
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
DIR=""; BASE=""; VERSION=""; OLD=""; NEW=""; REPO=""
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] && [ -n "$2" ] || usage "$1 needs a value"
  case "$1" in
    --plugin-dir) DIR=$2 ;; --base) BASE=$2 ;; --version) VERSION=$2 ;; --old-pin) OLD=$2 ;; --new-pin) NEW=$2 ;; --repo) REPO=$2 ;;
    *) usage "unknown option $1" ;;
  esac
  shift 2
done

publish() {
  local dir manifest rel root base was wasv now nowv rc rcb rows asset repo pin src names checked=0 mrel
  dir=$(cd "$DIR" 2>/dev/null && pwd -P) || unknown "no such folder: $DIR"
  root=$(git -C "$dir" rev-parse --show-toplevel 2>/dev/null) || unknown "$DIR is not in a git repository"
  root=$(cd "$root" && pwd -P); rel=${dir#"$root"}; rel=${rel#/}
  manifest=$(plugin_manifest_path "$dir") || unknown "$DIR has no plugin manifest"
  mrel=${manifest#"$dir"/}
  now=$(plugin_binary_pin "$dir" "$manifest"); rc=$?; now=${now%%|*}
  [ "$rc" != 1 ] || { say ok "this plugin pins no binary"; return 0; }
  nowv=$(version_of "$manifest"); xyz "$nowv" || unknown "the plugin version '$nowv' is not x.y.z"
  if [ -z "$BASE" ]; then
    BASE=$(git -C "$root" rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null) || unknown "this branch has no upstream to compare with; give --base"
  fi
  base=$(git -C "$root" rev-parse -q --verify "$BASE^{commit}" 2>/dev/null) || unknown "$BASE is not a commit here"
  TMP=$(mktemp -d "${TMPDIR:-/tmp}/plugin-release-check.XXXXXX") || unknown "mktemp failed"
  was=""; wasv=""; rcb=0
  if git -C "$root" cat-file -e "$base:${rel:+$rel/}$mrel" 2>/dev/null; then
    git -C "$root" archive "$base" -- ${rel:+"$rel"} | tar -x -C "$TMP" || unknown "the published plugin could not be read from $BASE"
    was=$(plugin_binary_pin "$TMP/$rel" "$TMP/${rel:+$rel/}$mrel"); rcb=$?; was=${was%%|*}
    # an earlier state whose pin cannot be read, or that had none, is not "unchanged": the version has to rise then too
    [ "$rcb" = 0 ] || was="(none)"
    wasv=$(version_of "$TMP/${rel:+$rel/}$mrel")
  fi
  if [ "$rc" != 0 ]; then
    # Wrappers with different pins, or a pin this plugin's helper cannot read: the files that hold it are compared instead.
    if [ -z "$wasv" ]; then say ok "a new plugin; its pin cannot be read, so its release was not checked"; return 0; fi
    if [ -z "$(git -C "$root" status --porcelain --untracked-files=all -- "$dir/bin" "$dir/hooks" "$manifest")" ] \
       && git -C "$root" diff --quiet "$base" -- "$dir/bin" "$dir/hooks" "$manifest"; then
      say ok "the pin cannot be read, and the files that hold it are as published"; return 0
    fi
    version_gt "$nowv" "$wasv"
    case $? in
      0) say ok "the pin cannot be read; the plugin version rose ($wasv → $nowv). Its release was not checked"; return 0 ;;
      1) refused "a file that can hold the pin changed (bin/, hooks/ or $mrel), the pin cannot be read, and the plugin version did not rise (published $wasv, here $nowv). Raise \"version\" in $mrel" ;;
      *) unknown "the published plugin version '$wasv' is not x.y.z" ;;
    esac
  fi
  if [ "$was" = "$now" ]; then say ok "the pin is v$now, as published"; return 0; fi
  if [ -n "$wasv" ]; then
    version_gt "$nowv" "$wasv"
    case $? in
      0) ;;
      1) refused "the pin went from $was to v$now and the plugin version did not rise (published $wasv, here $nowv). Set \"version\" in $mrel to $(xyz "$wasv" && next_version "$wasv" "$was" "$now") or higher: installed plugins are replaced only when that number changes" ;;
      *) unknown "the published plugin version '$wasv' is not x.y.z" ;;
    esac
  fi
  # The release comes first: a plugin never names one that does not exist or lacks its file.
  rows=$(plugin_binary_wrappers "$dir" "$manifest")
  while IFS='|' read -r _ src asset _ repo pin _; do
    [ -n "$pin" ] || continue
    if [ -z "$repo" ]; then echo "note: the repository $src downloads from cannot be read; its release was not checked"; continue; fi
    names=$(release_assets "$repo" "$pin") || refused "the pin names v$pin, and that release of $repo could not be read: publish the binary first (or sign in to gh and try again)"
    if [ -z "$asset" ]; then echo "note: $src does not declare the name of its file; only the release v$pin of $repo was checked"; checked=$((checked + 1)); continue; fi
    printf '%s\n' "$names" | grep -qxF -- "$asset" || refused "release v$pin of $repo has no file named $asset: upload it first"
    checked=$((checked + 1))
  done <<EOF
$rows
EOF
  say ok "pin ${was:-(new plugin)} → v$now, plugin version ${wasv:-(new)} → $nowv; $checked wrapper(s) checked against their release"
}

case "$cmd" in
publish) [ -n "$DIR" ] || usage "publish needs --plugin-dir"; publish ;;
next)
  xyz "$VERSION" && xyz "$NEW" && [ -n "$OLD" ] || usage "next needs --version, --old-pin and --new-pin as x.y.z"
  next_version "$VERSION" "$OLD" "$NEW" ;;
ships)
  case "$REPO" in */*/*|/*|*/|-*|*[!A-Za-z0-9._/-]*) usage "--repo must be owner/repo" ;; */*) ;; *) usage "ships needs --repo owner/repo" ;; esac
  WANT=$(printf '%s' "$REPO" | tr '[:upper:]' '[:lower:]')
  marketplace_index | while IFS="$(printf '\t')" read -r mp root; do
    [ -n "$root" ] || continue
    marketplace_plugin_names "$root" | while IFS= read -r p; do
      d=$(resolve_plugin_dir "$root" "$p" 2>/dev/null) || continue
      m=$(plugin_manifest_path "$d") || continue
      plugin_is_binary_backed "$d" "$m" >/dev/null || continue
      r=$(plugin_binary_repo "$d"); rc=$?
      [ "$rc" != 1 ] || continue
      if [ "$(printf '%s' "$r" | tr '[:upper:]' '[:lower:]')" = "$WANT" ]; then printf '%s\t%s\t%s\n' "$p" "$mp" "$d"
      elif [ "$rc" != 0 ]; then echo "plugin-release-check: the repository of plugin $p ($mp) cannot be read" >&2; fi
    done
  done | sort -u ;;
*) usage "unknown command '$cmd'" ;;
esac
