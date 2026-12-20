#!/bin/bash
# 不需 Apple 憑證即可驗證拒絕條件。另可傳入已公證的實際發行檔，測試成功與身分不符情境。
set -euo pipefail
verify="$(cd "$(dirname "$0")/../skills/app-update/scripts" && pwd)/verify-app-zip.sh"
work=$(mktemp -d)
trap 'rm -r "$work"' EXIT
passed=0
reject() {
    local expected="$1"
    shift
    if /bin/bash "$verify" "$@" > "$work/check.log" 2>&1; then
        echo "未拒絕不符的輸入" >&2
        exit 1
    fi
    if ! grep -Fq "$expected" "$work/check.log"; then
        cat "$work/check.log" >&2
        exit 1
    fi
    passed=$((passed + 1))
}
hash_zip() { shasum -a 256 "$1" | awk '{ print $1 }'; }
/usr/bin/python3 -I - "$work" <<'PYTHON'
import pathlib, plistlib, sys, zipfile
base=pathlib.Path(sys.argv[1])
with zipfile.ZipFile(base/'Example App.zip', 'w') as z:
    z.writestr("Example App.app/Contents/Info.plist", plistlib.dumps(dict(
        CFBundleIdentifier="org.example.App", CFBundleShortVersionString="2.0", CFBundleVersion="8")))
    z.writestr("Example App.app/Contents/MacOS/Example", "#!/bin/bash\nexit 1\n")
with zipfile.ZipFile(base/'more.zip','w') as z:
    z.writestr("A.app/x", "a")
    z.writestr("B.app/y", "b")
with zipfile.ZipFile(base/'link.zip','w') as z:
    info=zipfile.ZipInfo('Example.app/link')
    info.external_attr=0o120777<<16
    z.writestr(info, 'Contents')
PYTHON
zip="$work/Example App.zip"
sum=$(hash_zip "$zip")
team=TESTTEAM01
reject "用法" "$zip"
reject "可信來源" "$zip" none "$team" org.example.App 2.0
reject "SHA-256 不符" "$zip" "$(printf '%064d' 0)" "$team" org.example.App 2.0
reject "團隊識別碼格式" "$zip" "$sum" wrong org.example.App 2.0
reject "識別碼不符" "$zip" "$sum" "$team" org.example.Other 2.0
reject "版本不符" "$zip" "$sum" "$team" org.example.App 2.1
reject "codesign 驗證失敗" "$zip" "$sum" "$team" org.example.App 2.0
reject "路徑不安全" "$zip" "$sum" "$team" org.example.App 2.0 "../Outside.app" org.example.Payload 2.0
reject "位於 Contents" "$zip" "$sum" "$team" org.example.App 2.0 "Another.app" org.example.Payload 2.0
reject "一個頂層" "$work/more.zip" "$(hash_zip "$work/more.zip")" "$team" org.example.App 2.0
reject "符號連結" "$work/link.zip" "$(hash_zip "$work/link.zip")" "$team" org.example.App 2.0
if [ "$#" -gt 0 ]; then
    /bin/bash "$verify" "$@"
    passed=$((passed + 1))
    reject "簽章團隊不符" "$1" "$2" TESTTEAM02 "$4" "$5"
    if [ "$#" -eq 8 ]; then
        reject "識別碼不符" "$1" "$2" "$3" "$4" "$5" "$6" org.example.Different "$8"
        reject "版本不符" "$1" "$2" "$3" "$4" "$5" "$6" "$7" 0.0.0-invalid
    fi
fi
echo "app-update 通過 $passed 項測試。"
