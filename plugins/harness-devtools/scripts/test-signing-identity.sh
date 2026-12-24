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
