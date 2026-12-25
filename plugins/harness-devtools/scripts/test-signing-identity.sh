#!/usr/bin/env bash
# Tests of signing-identity.sh (#107). Real codesign on small programs; no certificate and no network.
set -uo pipefail
HERE=$(cd "$(dirname "$0")" && pwd); H="$HERE/signing-identity.sh"; T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
PASS=0; FAIL=0; unset DEVELOPER_ID
ok() { PASS=$((PASS+1)); echo "  ✓ $1"; }
bad() { FAIL=$((FAIL+1)); echo "  ✗ $1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/      /'; }
run() { OUT=$(bash "$H" "$@" 2>&1); RC=$?; }
want() { if [ "$RC" = "$2" ] && printf '%s' "$OUT" | grep -qF -- "$3"; then ok "$1"; else bad "$1 (exit $RC, wanted $2 and: $3)" "$OUT"; fi; }
build() { echo "int main(void){return $2;}" > "$T/$1.c"; xcrun clang -arch arm64 -arch x86_64 -o "$T/$1" "$T/$1.c" || exit 1; }
# A requirement on the identifier alone lasts from build to build, as a Developer ID one does, and needs no certificate.
lasting() { codesign -f -s - -i "$2" -r="designated => identifier \"$2\"" "$T/$1" 2>/dev/null; }
build v1 1; lasting v1 com.example.tool; build v2 2; lasting v2 com.example.tool; build other 3; lasting other tool
build adhoc 4; codesign -f -s - "$T/adhoc" 2>/dev/null; build plain 5; codesign --remove-signature "$T/plain" 2>/dev/null

# spec-example: release-signing-identity / identities of two builds
echo "== check"
run check --old "$T/v1" --new "$T/v2";     want "another build with the same requirement: same" 0 "IDENTITY: same"
run check --old "$T/v1" --new "$T/other";  want "another identifier: changed" 3 "IDENTITY: changed"
want "…and the steps for the user are printed" 3 'remove it with "−"'
run check --old "$T/v1" --new "$T/adhoc";  want "an ad-hoc build after a lasting one: changed" 3 "signed ad-hoc"
run check --old "$T/v1" --new "$T/plain";  want "an unsigned build: changed" 3 "unsigned"
run check --old "$T/adhoc" --new "$T/v1";  want "the earlier file was ad-hoc: nothing to lose" 4 "IDENTITY: no-earlier"
run check --old "$T/none" --new "$T/v1";   want "there is no earlier file" 4 "IDENTITY: no-earlier"
run check --old "$T/v1" --new "$T/none";   want "the new file is missing: unknown, not a pass" 1 "IDENTITY: unknown"
lipo "$T/v2" -thin arm64 -output "$T/a"; lipo "$T/other" -thin x86_64 -output "$T/b"; lipo -create "$T/a" "$T/b" -output "$T/mixed"
run check --old "$T/v1" --new "$T/mixed";  want "one slice of a universal file has another identity: changed" 3 "IDENTITY: changed"
run check --old "$T/v1";                   want "a missing option" 2 "usage:"
SI_CODESIGN="$T/none" run check --old "$T/v1" --new "$T/v2"; want "no codesign on this computer: unknown" 1 "codesign was not found"
run check --old "$T/plain" --new "$T/v1";  want "the earlier file was a whole program without a signature: nothing to lose" 4 "IDENTITY: no-earlier"
printf '#!/bin/sh\nexit 0\n' > "$T/script"
run check --old "$T/script" --new "$T/v1"; want "the earlier file was a script without a signature: nothing to lose" 4 "IDENTITY: no-earlier"
# spec-example: release-signing-identity / the earlier file cannot be read
: > "$T/empty"; echo '<html>not found</html>' > "$T/html"; head -c 20000 "$T/v1" > "$T/cut"
cp "$T/v1" "$T/closed"; chmod 000 "$T/closed"
cat > "$T/cs-broken" <<'C'
#!/bin/sh
case "$1" in -d) echo "internal error in Code Signing subsystem" >&2; exit 1 ;; esac
exec /usr/bin/codesign "$@"
C
chmod 755 "$T/cs-broken"
for f in empty html cut closed; do
  run check --old "$T/$f" --new "$T/v1";   want "the earlier file is damaged or not a program ($f): unknown, not no-earlier" 1 "IDENTITY: unknown"
  run check --old "$T/v1" --new "$T/$f";   want "the new file is damaged or not a program ($f): unknown, not changed" 1 "IDENTITY: unknown"
done
mkdir "$T/shut"; cp "$T/v1" "$T/shut/tool"; chmod 000 "$T/shut"
run check --old "$T/shut/tool" --new "$T/v1"; want "the folder of the earlier file cannot be entered: unknown, not absent" 1 "IDENTITY: unknown"
chmod 755 "$T/shut"
# the linker signs arm64 and not x86_64: codesign then calls the whole file unsigned, and it is neither damaged nor lasting
echo 'int main(void){return 7;}' > "$T/l.c"; xcrun clang -arch arm64 -arch x86_64 -o "$T/linker" "$T/l.c"
run check --old "$T/linker" --new "$T/v1"; want "the earlier file has only the linker's signature: nothing to lose" 4 "IDENTITY: no-earlier"
run check --old "$T/v1" --new "$T/linker"; want "the new file has only the linker's signature: changed" 3 "IDENTITY: changed"
SI_CODESIGN="$T/cs-broken" run check --old "$T/v1" --new "$T/v2"; want "codesign fails while it reads: unknown" 1 "IDENTITY: unknown"

echo "== released"
cat > "$T/gh" <<'G'
case "$1 $2" in
  "release list") [ "${GH_MODE:-}" != fail ] || { echo "HTTP 502" >&2; exit 1; }; [ "${GH_MODE:-}" = none ] || echo v1.0.0 ;;
  "release view") echo tool ;;
  "release download") while [ $# -gt 0 ]; do if [ "$1" = --dir ]; then mkdir -p "$2"; cp "$GH_FILE" "$2/tool"; fi; shift; done ;;
esac
G
{ echo '#!/usr/bin/env bash'; cat "$T/gh"; } > "$T/gh2"; chmod 755 "$T/gh2"; export SI_GH="$T/gh2" GH_FILE="$T/v1"
run released --repo o/r --asset tool --new "$T/v2";    want "the last release has the same identity" 0 "compared with tool of release v1.0.0"
run released --repo o/r --asset tool --new "$T/other"; want "the last release has another one" 3 "IDENTITY: changed"
run released --repo o/r --asset gone --new "$T/v2";    want "the release has no such file: unknown" 1 "has no file named gone"
GH_MODE=none run released --repo o/r --asset tool --new "$T/v2"; want "no release yet" 4 "no release yet"
# spec-example: release-signing-identity / GitHub does not answer
GH_MODE=fail run released --repo o/r --asset tool --new "$T/v2"; want "GitHub does not answer: unknown, not a first release" 1 "HTTP 502"
run released --repo o --asset tool --new "$T/v2";      want "a repository without an owner is refused" 2 "owner/repo"

echo "== install"
mkdir "$T/bin"; D="$T/bin/tool"
run install --from "$T/v1" --to "$D";     want "first install" 4 "IDENTITY: no-earlier"
INODE=$(stat -f %i "$D")
run install --from "$T/v2" --to "$D";     want "the next build keeps its signature and the identity" 0 "signature: kept as built"
if cmp -s "$T/v2" "$D" && [ "$(stat -f %i "$D")" != "$INODE" ]; then ok "the file was replaced, not written over"; else bad "the file was not replaced"; fi
# spec-example: release-signing-identity / an unsigned build without a certificate
run install --from "$T/plain" --to "$D";  want "an unsigned build, no certificate: installed under the same identifier, and changed" 3 "signature: ad-hoc as com.example.tool"
want "…with the steps" 3 "Add the new file again"
if codesign --verify "$D" 2>/dev/null; then ok "the installed file has a valid signature, so macOS starts it"; else bad "invalid signature after install"; fi
cp "$T/v1" "$D"; run install --from "$T/adhoc" --to "$D"
want "an ad-hoc build, no certificate: kept as built, and changed" 3 "signature: kept as built, ad-hoc"
if cmp -s "$T/adhoc" "$D"; then ok "…byte for byte, so the hash comparison after it holds"; else bad "the file was changed"; fi
cp "$T/v1" "$D"; DEVELOPER_ID="No Such Certificate 107" run install --from "$T/plain" --to "$D"
# spec-example: release-signing-identity / signing fails
want "a certificate that cannot sign: nothing is installed" 1 "nothing was installed"
if cmp -s "$T/v1" "$D" && [ "$(ls -A "$T/bin")" = tool ]; then ok "…the earlier file is still there and nothing is left over"; else bad "the target was touched" "$(ls -A "$T/bin")"; fi
run install --from "$T/none" --to "$D";   want "no such build" 1 "nothing was installed"
run install --from "$T/v1" --to "$T/bin"; want "a folder as the target is refused" 2 "not a folder"
cp "$T/v1" "$T/dev-build"; ln -s "$T/dev-build" "$T/bin/linked"
run install --from "$T/v2" --to "$T/bin/linked"; want "the target is a link: nothing is installed, and the file behind it is named" 1 "$T/dev-build"
if [ -L "$T/bin/linked" ] && cmp -s "$T/v1" "$T/dev-build"; then ok "…the link and its file are as before"; else bad "the link was touched"; fi
rm "$T/bin/linked"; cp "$T/v1" "$D"
run install --from "$T/html" --to "$D";   want "not a program: nothing is installed" 1 "nothing was installed"
if cmp -s "$T/v1" "$D"; then ok "…the earlier file is still there"; else bad "the target was touched"; fi

# spec-example: release-signing-identity / the entitlements of the earlier file
echo "== entitlements"
ent() { printf '<?xml version="1.0" encoding="UTF-8"?>\n<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">\n<plist version="1.0"><dict>%s</dict></plist>\n' "$1" > "$T/$2.plist"; }
ent '<key>com.apple.security.automation.apple-events</key><true/>' events
ent '<key>com.apple.security.get-task-allow</key><true/>' debug
signed() { codesign -f -s - -i com.example.tool --entitlements "$T/$2.plist" -r='designated => identifier "com.example.tool"' "$T/$1" 2>/dev/null; }
cp "$T/v1" "$T/e1"; signed e1 events; cp "$T/v2" "$T/e2"; signed e2 events; cp "$T/v1" "$T/dbg"; signed dbg debug
run check --old "$T/e1" --new "$T/e2";     want "the same entitlements: same" 0 "IDENTITY: same"
run check --old "$T/e1" --new "$T/v2";     want "one is missing in the new file: not same, and it is named" 3 "com.apple.security.automation.apple-events"
run check --old "$T/v1" --new "$T/e2";     want "one more than before: same" 0 "IDENTITY: same"
run check --old "$T/dbg" --new "$T/v2";    want "the entitlement of a debug build is not missed" 0 "IDENTITY: same"
ent '<key>com.apple.security.automation.apple-events</key><false/>' off
ent '<key>com.apple.security.application-groups</key><array><string>a</string><string>b</string></array>' two
ent '<key>com.apple.security.application-groups</key><array><string>a</string></array>' one
cp "$T/v2" "$T/eoff"; signed eoff off; cp "$T/v1" "$T/etwo"; signed etwo two; cp "$T/v2" "$T/eone"; signed eone one
run check --old "$T/e1" --new "$T/eoff";   want "an entitlement was turned off: not same" 3 "automation.apple-events"
run check --old "$T/etwo" --new "$T/eone"; want "a list lost a value: not same" 3 "application-groups"
run check --old "$T/eone" --new "$T/etwo"; want "a list gained a value: same" 0 "IDENTITY: same"
lipo "$T/e2" -thin arm64 -output "$T/a"; lipo "$T/v2" -thin x86_64 -output "$T/b"; lipo -create "$T/a" "$T/b" -output "$T/half"
run check --old "$T/e1" --new "$T/half";   want "one architecture lacks it: not same" 3 "automation.apple-events"
cat > "$T/cs-noent" <<'C'
#!/bin/sh
case " $* " in *" --entitlements - "*) echo "cannot read" >&2; exit 1 ;; esac
exec /usr/bin/codesign "$@"
C
chmod 755 "$T/cs-noent"
SI_CODESIGN="$T/cs-noent" run check --old "$T/e1" --new "$T/v2"; want "the entitlements cannot be read: unknown, not same" 1 "IDENTITY: unknown"
# a stand-in that signs like a certificate would: any --sign becomes an ad-hoc one with a requirement that lasts
cat > "$T/cs-cert" <<'C'
#!/bin/bash
args=(); id=""; sign=no
while [ $# -gt 0 ]; do
  case "$1" in --sign) sign=yes; shift ;; --identifier) id=$2; args+=("$1" "$2"); shift ;; *) args+=("$1") ;; esac; shift
done
[ "$sign" = yes ] || exec /usr/bin/codesign "${args[@]}"
exec /usr/bin/codesign --sign - -r="designated => identifier \"$id\"" "${args[@]}"
C
chmod 755 "$T/cs-cert"; cp "$T/e1" "$D"
SI_CODESIGN="$T/cs-cert" DEVELOPER_ID=stand-in run install --from "$T/adhoc" --to "$D"
want "signed again over a file with entitlements: they are kept" 0 "IDENTITY: same"
ent '<key>com.apple.security.automation.apple-events</key><true/><key>com.apple.security.get-task-allow</key><true/>' mixed
cp "$T/v1" "$T/bin/dbg"; cp "$T/v1" "$T/mix"; signed mix mixed; cp "$T/mix" "$T/bin/dbg"
SI_CODESIGN="$T/cs-cert" DEVELOPER_ID=stand-in run install --from "$T/adhoc" --to "$T/bin/dbg"
if codesign -d --entitlements - --xml "$T/bin/dbg" 2>/dev/null | grep -q get-task-allow; then bad "the entitlement of a debug build was carried over"; else ok "…without the one of a debug build"; fi
rm -f "$T/bin/dbg"
if codesign -d --entitlements - --xml "$D" 2>/dev/null | grep -q automation.apple-events; then ok "…in the installed file"; else bad "the entitlements are gone"; fi

echo "== the skills and the template use it"
SK="$HERE/../skills"; TPL="$SK/mcp-sign-pipeline/templates/sign-and-notarize.sh"
HITS=$(grep -rn 'codesign .*--sign - ~/bin' "$SK" --include=SKILL.md | grep -v 'SIGNING_IDENTIFIER')
if [ -z "$HITS" ]; then ok "no skill signs ~/bin ad-hoc by itself"; else bad "a skill signs ~/bin ad-hoc by itself" "$HITS"; fi
for s in mcp-deploy cli-deploy; do
  if grep -qF 'signing-identity.sh" released --repo' "$SK/$s/SKILL.md"; then ok "$s compares with the last release"; else bad "$s does not compare with the last release"; fi
done
if grep -qF -- '--identifier "$IDENTIFIER"' "$TPL"; then ok "the template signs with one fixed identifier"; else bad "the template passes no identifier"; fi
# spec-example: release-signing-identity / the placeholder was not replaced
OUT=$(DEVELOPER_ID=x NOTARY_PROFILE=x bash "$TPL" "$T/v1" 2>&1); RC=$?; want "the template refuses to run with the placeholder still in it" 1 "the signing identifier is not set"
sed 's/{{SIGNING_IDENTIFIER}}/com.example.tool/' "$TPL" > "$T/sign.sh"
OUT=$(DEVELOPER_ID="" bash "$T/sign.sh" "$T/v1" 2>&1); RC=$?; want "…and passes that point once it is filled in" 1 "DEVELOPER_ID is not set"

echo; echo "signing-identity: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
