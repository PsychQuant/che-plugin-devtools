#!/usr/bin/env bash
# Does a new binary keep the identity macOS stored for the old one? (#107)
#
# macOS keeps a permission (Full Disk Access and others) with the code requirement of the program that was granted: its
# identifier and its certificate. A build with another requirement is refused, while System Settings still shows the
# switch as on. This script asks the question macOS asks, before a release and after every local install.
#
#   signing-identity.sh check    --old <file> --new <file>
#   signing-identity.sh released --repo <owner/repo> --asset <name> --new <file> [--release-tag <tag>]
#   signing-identity.sh install  --from <file> --to <file> [--identifier <id>]
#
# The answer is a line on stdout, `IDENTITY: <word> — <text>`, and the exit code belongs to the word:
#   0  same       the grants of the old file stay valid
#   3  changed    every grant of the old file stops working; the steps for the user are printed after the line. Also when the
#                 identity is the same and an entitlement of the old file is missing: macOS then refuses what it stood for
#   4  no-earlier there is no old file, or it had no lasting identity (ad-hoc or unsigned): nothing can be lost
#   1  unknown    it could not be compared: codesign failed, or a file is damaged or not a program. Not a pass
#   2  usage
# `install` puts the file in place first and then answers; when nothing was installed it exits 1 and says so.
#
# DEVELOPER_ID (a certificate in the keychain) is used by `install` to sign a file that has no lasting identity.
# Test seams: SI_CODESIGN, SI_GH.
set -uo pipefail
CS="${SI_CODESIGN:-/usr/bin/codesign}"; GH="${SI_GH:-gh}"; TMP=""; STAGED=""
trap '[ -z "$TMP" ] || rm -rf "$TMP"; [ -z "$STAGED" ] || rm -f "$STAGED"' EXIT

say() { printf 'IDENTITY: %s — %s\n' "$1" "$2"; }
usage() {
  printf 'signing-identity: %s\nusage: signing-identity.sh check --old F --new F\n       signing-identity.sh released --repo O/R --asset N --new F [--release-tag T]\n       signing-identity.sh install --from F --to F [--identifier ID]\n' "$1" >&2
  exit 2
}
unknown() { say unknown "$1"; exit 1; }
tmpdir() { TMP=$(mktemp -d "${TMPDIR:-/tmp}/signing-identity.XXXXXX") || unknown "mktemp failed"; }

# identity <file>: what macOS can remember of it. Sets KIND, and REQ (the designated requirement) or WHY.
#   lasting   a requirement the next build can satisfy     adhoc    a requirement on the bytes of the file (cdhash)
#   unsigned  a whole program or a script without a signature
#   unknown   anything else. codesign says "not signed at all" of a damaged file and of a web page too, so that text alone is no answer.
identity() {
  local out rc load
  KIND=unknown; REQ=""; WHY=""
  [ -r "$1" ] || { WHY="it cannot be read"; return 0; }
  [ -s "$1" ] || { WHY="it is empty"; return 0; }
  out=$("$CS" -d -r- "$1" 2>&1); rc=$?
  if [ "$rc" = 0 ]; then
    # an implicit requirement stands behind `# `
    REQ=$(printf '%s\n' "$out" | sed -n 's/^# *//; s/^designated => //p' | head -1)
    case "$REQ" in '') WHY="codesign printed no requirement" ;; cdhash*) KIND=adhoc ;; *) KIND=lasting ;; esac
    return 0
  fi
  case "$out" in *"code object is not signed at all"*) ;; *) WHY="codesign exited $rc: $(printf '%s\n' "$out" | head -1)"; return 0 ;; esac
  if [ "$(head -c 2 "$1")" = '#!' ]; then KIND=unsigned; return 0; fi
  load=$(otool -l "$1" 2>&1) || { WHY="it is damaged, or not a program: $(printf '%s\n' "$load" | head -1)"; return 0; }
  case "$load" in
    *LC_CODE_SIGNATURE*) WHY="it has a signature that cannot be read: the file is damaged" ;;
    *malformed*|*truncated*|*"not an object file"*) WHY="it is damaged, or not a program" ;;
    *"Load command"*) KIND=unsigned ;;
    *) WHY="it is not a program" ;;
  esac
}

steps() {
  cat <<'TXT'
Every user who granted a permission to the old file has to do this once, for each permission:
  1. System Settings, Privacy & Security, the permission: select the entry and remove it with "−".
     Turning the switch off and on does not help: it keeps the old identity.
  2. Add the new file again with "+", and turn the switch on.
  3. Restart the server or the program.
TXT
}

# The entitlements of a file, one per line. get-task-allow marks a debug build and gives no permission.
entitlements() { "$CS" -d --entitlements - --xml "$1" 2>/dev/null | plutil -convert xml1 -o - - 2>/dev/null | sed -n 's/^	<key>\(.*\)<\/key>$/\1/p' | grep -v 'get-task-allow$'; }

compare() { # <old> <new>
  local old err rc lost
  [ -x "$CS" ] || unknown "codesign was not found ($CS)"
  [ -f "$2" ] || unknown "no such file: $2"
  if [ ! -e "$1" ]; then say no-earlier "there is no earlier file to compare with"; return 4; fi
  [ -f "$1" ] || unknown "not a file: $1"
  identity "$1"; old=$REQ
  case "$KIND" in
    unknown) unknown "the identity of the earlier file cannot be read: $WHY" ;;
    adhoc|unsigned) say no-earlier "the earlier file had no lasting identity (ad-hoc or unsigned)"; return 4 ;;
  esac
  identity "$2"
  case "$KIND" in
    unknown) unknown "the identity of the new file cannot be read: $WHY" ;;
    unsigned) say changed "the new file is unsigned; the earlier one satisfies: $old"; steps; return 3 ;;
    adhoc) say changed "the new file is signed ad-hoc; the earlier one satisfies: $old"; steps; return 3 ;;
  esac
  # Every slice of a universal file is asked. codesign answers 3 when the file does not satisfy the requirement.
  err=$("$CS" --verify --all-architectures -R="$old" "$2" 2>&1); rc=$?
  case "$rc" in
    0) lost=$(entitlements "$1" | grep -vxF -f <(entitlements "$2"; echo "-") | tr '\n' ' ')
       if [ -n "$lost" ]; then
         say changed "the identity is the same, but the new file lacks entitlements of the earlier one: $lost"
         echo "macOS can refuse a permission whose entitlement is missing. Sign the new file with --entitlements <the project's Entitlements.plist>; the users have nothing to do."
         return 3
       fi
       say same "the new file satisfies the requirement of the earlier one: $old"; return 0 ;;
    3) say changed "the earlier file satisfies: $old; the new one: $REQ"; steps; return 3 ;;
    *) unknown "codesign exited $rc: $(printf '%s' "$err" | head -1)" ;;
  esac
}

cmd="${1:-}"; [ $# -gt 0 ] && shift
OLD=""; NEW=""; REPO=""; ASSET=""; TAG=""; FROM=""; TO=""; ID=""
while [ $# -gt 0 ]; do
  [ $# -ge 2 ] && [ -n "$2" ] || usage "$1 needs a value"
  case "$1" in
    --old) OLD=$2 ;; --new) NEW=$2 ;; --repo) REPO=$2 ;; --asset) ASSET=$2 ;; --release-tag) TAG=$2 ;;
    --from) FROM=$2 ;; --to) TO=$2 ;; --identifier) ID=$2 ;; *) usage "unknown option $1" ;;
  esac
  shift 2
done

case "$cmd" in
check)
  [ -n "$OLD" ] && [ -n "$NEW" ] || usage "check needs --old and --new"
  compare "$OLD" "$NEW" ;;
released)
  [ -n "$REPO" ] && [ -n "$ASSET" ] && [ -n "$NEW" ] || usage "released needs --repo, --asset and --new"
  case "$REPO" in */*/*|/*|*/|-*|*[!A-Za-z0-9._/-]*) usage "--repo must be owner/repo" ;; */*) ;; *) usage "--repo must be owner/repo" ;; esac
  case "$ASSET" in -*|*/*|*[*?[]*) usage "--asset must be a plain file name" ;; esac
  case "$TAG" in -*) usage "--release-tag must be a tag" ;; esac
  tmpdir
  # The last published release (not a draft or a prerelease). "No release at all" is an answer; a failed question is not.
  if [ -z "$TAG" ]; then
    TAG=$("$GH" release list --repo "$REPO" --exclude-drafts --exclude-pre-releases --limit 1 --json tagName --jq '.[].tagName' 2>"$TMP/err") \
      || unknown "the releases of $REPO could not be read: $(head -1 "$TMP/err")"
    [ -n "$TAG" ] || { say no-earlier "$REPO has no release yet"; exit 4; }
  fi
  NAMES=$("$GH" release view "$TAG" --repo "$REPO" --json assets --jq '.assets[].name' 2>"$TMP/err") \
    || unknown "release $TAG of $REPO could not be read: $(head -1 "$TMP/err")"
  printf '%s\n' "$NAMES" | grep -qxF -- "$ASSET" || unknown "release $TAG of $REPO has no file named $ASSET (the name changed, or the file was not uploaded)"
  "$GH" release download "$TAG" --repo "$REPO" --pattern "$ASSET" --dir "$TMP/got" 2>"$TMP/err" && [ -s "$TMP/got/$ASSET" ] \
    || unknown "$ASSET of release $TAG could not be downloaded: $(head -1 "$TMP/err")"
  echo "compared with $ASSET of release $TAG of $REPO"
  compare "$TMP/got/$ASSET" "$NEW" ;;
install)
  [ -n "$FROM" ] && [ -n "$TO" ] || usage "install needs --from and --to"
  [ ! -d "$TO" ] || usage "--to must name the file, not a folder"
  [ -f "$FROM" ] || unknown "nothing was installed: no such file: $FROM"
  [ ! -L "$TO" ] || unknown "nothing was installed: $TO is a link to $(readlink "$TO"). Give that file as --to, or remove the link first"
  tmpdir; HAD=no
  if [ -f "$TO" ]; then cp -p "$TO" "$TMP/earlier" || unknown "nothing was installed: the earlier file could not be read"; HAD=yes; fi
  # A new file next to the target, then a rename: a server that is running keeps its own copy.
  STAGED=$(mktemp "$(dirname "$TO")/.$(basename "$TO").XXXXXX") || unknown "nothing was installed: cannot write in $(dirname "$TO")"
  cp "$FROM" "$STAGED" && chmod 755 "$STAGED" || unknown "nothing was installed: the copy failed"
  xattr -c "$STAGED" 2>/dev/null
  identity "$STAGED"
  [ "$KIND" != unknown ] || unknown "nothing was installed: the identity of $FROM cannot be read: $WHY"
  if [ "$KIND" = lasting ] && "$CS" --verify --strict "$STAGED" 2>/dev/null; then
    echo "signature: kept as built"
  elif [ -z "${DEVELOPER_ID:-}" ] && "$CS" --verify --strict "$STAGED" 2>/dev/null; then
    echo "signature: kept as built, ad-hoc (DEVELOPER_ID is not set). The next build will not keep the permissions given to this one."
  else
    # The same identifier as before: the one given, else the one of the earlier file, else the file name.
    if [ -z "$ID" ] && [ "$HAD" = yes ] && { identity "$TMP/earlier"; [ "$KIND" = lasting ]; }; then
      ID=$("$CS" -dv "$TMP/earlier" 2>&1 | sed -n 's/^Identifier=//p' | head -1)
    fi
    [ -n "$ID" ] || ID=$(basename "$TO")
    if [ -n "${DEVELOPER_ID:-}" ]; then
      # Under the hardened runtime a missing entitlement is a refused permission. A plain local build has none: it gets those
      # of the file installed before.
      KEEP=--preserve-metadata=entitlements
      if [ "$HAD" = yes ] && [ -z "$(entitlements "$STAGED")" ] && [ -n "$(entitlements "$TMP/earlier")" ]; then
        "$CS" -d --entitlements - --xml "$TMP/earlier" > "$TMP/entitlements.plist" 2>/dev/null && KEEP="--entitlements=$TMP/entitlements.plist"
      fi
      "$CS" --force --options runtime "$KEEP" --identifier "$ID" --sign "$DEVELOPER_ID" "$STAGED" 2>"$TMP/err" \
        || unknown "nothing was installed: signing with DEVELOPER_ID failed: $(head -1 "$TMP/err")"
      echo "signature: signed again with DEVELOPER_ID as $ID"
    else
      "$CS" --force --preserve-metadata=entitlements --identifier "$ID" --sign - "$STAGED" 2>"$TMP/err" \
        || unknown "nothing was installed: ad-hoc signing failed: $(head -1 "$TMP/err")"
      echo "signature: ad-hoc as $ID (DEVELOPER_ID is not set). The next build will not keep the permissions given to this one."
    fi
  fi
  mv -f "$STAGED" "$TO" || unknown "nothing was installed: the rename failed"
  STAGED=""; echo "installed: $TO"
  compare "$TMP/earlier" "$TO" ;;
*) usage "unknown command '$cmd'" ;;
esac
