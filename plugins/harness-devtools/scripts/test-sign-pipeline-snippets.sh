#!/bin/bash
# Smoke test for mcp-sign-pipeline Step 3.2 (#36): the bash block that installs
# scripts/sign-and-notarize.sh is pulled out of SKILL.md as written, run against a
# throwaway project, and the installed script is then executed up to its pre-flight
# checks. Signing and notarization themselves (codesign, xcrun notarytool) are NOT
# run here — `security` is a stub, so the script stops at "identity not found".
#
# Run: bash plugins/harness-devtools/scripts/test-sign-pipeline-snippets.sh [shell]   (default bash; zsh also works)
set -u
SH="${1:-bash}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SKILL_DIR="$(cd "$SCRIPT_DIR/../skills/mcp-sign-pipeline" && pwd)"
PASS=0; FAIL=0
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
ok()  { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; [ -n "${2:-}" ] && printf '%s\n' "$2" | sed 's/^/      | /' | head -10; }
has()   { case "$2" in *"$3"*) ok "$1" ;; *) bad "$1 (missing [$3])" "$2" ;; esac; }
hasnt() { case "$2" in *"$3"*) bad "$1 (found [$3])" "$2" ;; *) ok "$1" ;; esac; }
same()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (expected [$3], got [$2])"; fi; }
command -v "$SH" >/dev/null 2>&1 || { echo "skipped: no $SH on this machine"; exit 0; }

# block <text> — the one ```bash block of SKILL.md that contains <text>
block() { python3 -I - "$SKILL_DIR/SKILL.md" "$1" <<'PY'
import re, sys
s = open(sys.argv[1], encoding="utf-8").read()
blocks = [b for b in re.findall(r"```bash\n(.*?)```", s, re.S) if sys.argv[2] in b]
if len(blocks) != 1:
    sys.exit(f"{len(blocks)} bash blocks contain {sys.argv[2]!r}")
sys.stdout.write(blocks[0])
PY
}
block 'templates/sign-and-notarize.sh' > "$T/step32.sh"
[ -s "$T/step32.sh" ] && ok "found the Step 3.2 block" || bad "Step 3.2 block not found"
block "SIGNING_IDENTIFIER='<identifier>'" > "$T/identifier.sh"
[ -s "$T/identifier.sh" ] && ok "found the signing identifier block (#107)" || bad "signing identifier block not found"

# install <project dir> <target name> — run the block the way the skill does: the three
# values are shell variables of the calling shell
install() {
  OUT=$(TARGET="$1" TARGET_NAME="$2" SKILL_DIR="$SKILL_DIR" "$SH" "$T/step32.sh" 2>&1); RC=$?
}
# identify <project dir> <identifier> — run the second block, with the value filled in as the skill says
identify() {
  sed "s/<identifier>/$2/" "$T/identifier.sh" > "$T/identifier-filled.sh"
  OUT=$(TARGET="$1" "$SH" "$T/identifier-filled.sh" 2>&1); RC=$?
}
# `security` stub: no identities. The installed script reaches its keychain pre-flight and
# stops there on every platform, without touching a real keychain.
mkdir -p "$T/bin"; printf '#!/bin/sh\nexit 0\n' > "$T/bin/security"; chmod +x "$T/bin/security"
# sign <project dir> [VAR=value] — run the installed script on a dummy binary
sign() {
  local dir=$1; shift
  OUT=$(cd "$dir" && env PATH="$T/bin:$PATH" DEVELOPER_ID='Developer ID Application: Fixture (TEAMID)' \
        NOTARY_PROFILE=fixture "$@" ./scripts/sign-and-notarize.sh ./fxtool 2>&1); RC=$?
}

echo "template (#36)"
TPL=$(cat "$SKILL_DIR/templates/sign-and-notarize.sh")
hasnt "the template does not name another project's target" "$TPL" "CheICalMCP"
has   "the template's ENTITLEMENTS default uses the placeholder" "$TPL" 'ENTITLEMENTS="${ENTITLEMENTS:-$PROJECT_DIR/Sources/{{TARGET_NAME}}/Entitlements.plist}"'

echo "Step 3.2 installs the script for the target ($SH)"
P="$T/proj"; mkdir -p "$P/Sources/FxTool"; printf 'bin\n' > "$P/fxtool"
cp "$SKILL_DIR/templates/Entitlements.plist" "$P/Sources/FxTool/Entitlements.plist"
install "$P" FxTool
same "exit 0" "$RC" "0"
has  "says what it installed" "$OUT" "default ENTITLEMENTS: Sources/FxTool/Entitlements.plist"
[ -x "$P/scripts/sign-and-notarize.sh" ] && ok "scripts/sign-and-notarize.sh is executable" || bad "scripts/sign-and-notarize.sh missing or not executable"
INSTALLED=$(cat "$P/scripts/sign-and-notarize.sh" 2>/dev/null)
hasnt "no {{TARGET_NAME}} left in the installed script" "$INSTALLED" "{{TARGET_NAME}}"
has   "the default points at the target's own plist" "$INSTALLED" 'ENTITLEMENTS="${ENTITLEMENTS:-$PROJECT_DIR/Sources/FxTool/Entitlements.plist}"'
same  "everything except the placeholder lines is the template" \
  "$(printf '%s\n' "$INSTALLED" | grep -v 'FxTool' | cksum)" "$(printf '%s\n' "$TPL" | grep -v '{{TARGET_NAME}}' | cksum)"

echo "the second block sets the signing identifier (#107)"
sign "$P"
has   "before it: the installed script stops and says why" "$OUT" "the signing identifier is not set"
identify "$P" com.example.fxtool
same  "exit 0" "$RC" "0"
INSTALLED=$(cat "$P/scripts/sign-and-notarize.sh" 2>/dev/null)
has   "the identifier is in the installed script" "$INSTALLED" 'DEFAULT_IDENTIFIER="com.example.fxtool"'
hasnt "after both blocks no placeholder is left" "$INSTALLED" "{{"

echo "the installed script finds the plist Step 3.1 put there"
sign "$P"
hasnt "ENTITLEMENTS unset: no 'entitlements file not found'" "$OUT" "entitlements file not found"
has   "…it gets as far as the keychain pre-flight" "$OUT" "codesigning identity not found in keychain"
rm -f "$P/Sources/FxTool/Entitlements.plist"
sign "$P"
has   "plist removed: the error names Sources/FxTool, not another project" "$OUT" "entitlements file not found at $P/Sources/FxTool/Entitlements.plist"
printf '<plist/>\n' > "$T/custom.plist"
sign "$P" ENTITLEMENTS="$T/custom.plist"
hasnt "ENTITLEMENTS set: the override is still honoured" "$OUT" "entitlements file not found"

echo "Step 3.2 refuses a TARGET_NAME it cannot substitute safely"
for bad_name in '' 'a/b' 'a&b' 'a b' '.hidden' '-flag' 'a\b' 'a|b'; do
  Q="$T/refuse"; rm -rf "$Q"; mkdir -p "$Q"
  install "$Q" "$bad_name"
  if [ "$RC" -ne 0 ] && [ ! -e "$Q/scripts/sign-and-notarize.sh" ]; then ok "refused, nothing written: [$bad_name]"
  else bad "accepted [$bad_name] (rc=$RC)" "$OUT"; fi
done
Q="$T/accept"; mkdir -p "$Q"; install "$Q" 'che-ical_mcp.v2'
same "letters, digits, . _ - are accepted" "$RC" "0"
has  "…and substituted as written" "$(cat "$Q/scripts/sign-and-notarize.sh" 2>/dev/null)" 'Sources/che-ical_mcp.v2/Entitlements.plist}"'

echo
echo "PASS: $PASS   FAIL: $FAIL  ($SH)"
[ "$FAIL" -eq 0 ]
