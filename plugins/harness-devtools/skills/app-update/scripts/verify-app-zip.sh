#!/bin/bash
# 驗證已下載的 macOS App ZIP。只在暫存區解壓縮，不啟動、安裝或更改下載內容。
set -euo pipefail
if [ "$#" -ne 5 ] && [ "$#" -ne 8 ]; then
    echo "用法：verify-app-zip.sh ZIP SHA256 團隊識別碼 App識別碼 版本 [內層相對路徑 內層識別碼 內層版本]" >&2
    exit 64
fi
exec /usr/bin/python3 -I - "$@" <<'PYTHON'
import hashlib
import pathlib
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import zipfile

def require(condition, message):
    if not condition:
        raise SystemExit(message)

def run(*args):
    result = subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    require(result.returncode == 0, f"{pathlib.Path(args[0]).name} 驗證失敗（結束碼 {result.returncode}）。")
    return result.stdout.decode("utf-8", "replace")

def relative(name):
    require(not name.startswith("/") and "\\" not in name and
            all(part not in ("", ".", "..") for part in name.rstrip("/").split("/")),
            "檔案路徑不安全或格式不支援。")
    return pathlib.PurePosixPath(name)

def check_app(app, identifier, version, team):
    require(app.is_dir() and app.suffix == ".app" and not app.is_symlink(), "找不到指定的 App。")
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == identifier, "App 識別碼不符。")
    require(info.get("CFBundleShortVersionString") == version, "App 版本不符。")
    require(info.get("CFBundleVersion"), "缺少 App 組建編號。")
    run("/usr/bin/codesign", "--verify", "--all-architectures", "--deep", "--strict", app)
    signature = run("/usr/bin/codesign", "--display", "--verbose=4", app).splitlines()
    require("Identifier=" + identifier in signature, "簽章識別碼不符。")
    require("TeamIdentifier=" + team in signature, "簽章團隊不符。")
    require(any(line.startswith("Authority=Developer ID Application:") for line in signature),
            "缺少 Developer ID Application 簽章。")
    run("/usr/bin/xcrun", "stapler", "validate", app)
    run("/usr/bin/syspolicy_check", "distribution", app)
    run("/usr/sbin/spctl", "--assess", "--type", "execute", app)
    print(f"{app.name} {version}（{info['CFBundleVersion']}）通過簽章、票證及 Gatekeeper 檢查。")

def main():
    archive, digest, team, bundle, version, *nested = sys.argv[1:]
    require(re.fullmatch(r"[a-fA-F0-9]{64}", digest), "請提供可信來源的 SHA-256 值。")
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "開發團隊識別碼格式不正確。")
    if nested:
        subpath = relative(nested[0])
        require(subpath.parts[0] == "Contents" and subpath.suffix == ".app", "內層 App 必須位於 Contents 內。")
    with tempfile.TemporaryDirectory(prefix="app-update-") as tmp:
        copy = pathlib.Path(tmp) / "archive.zip"
        checksum = hashlib.sha256()
        with open(archive, "rb") as source, copy.open("xb") as dest:
            for chunk in iter(lambda: source.read(1024 * 1024), b""):
                checksum.update(chunk)
                dest.write(chunk)
        require(checksum.hexdigest() == digest.lower(), "SHA-256 不符，停止解壓縮。")
        print("ZIP 的 SHA-256 相符。", flush=True)
        with zipfile.ZipFile(copy) as z:
            roots = set()
            for item in z.infolist():
                path = relative(item.filename)
                require(stat.S_IFMT(item.external_attr >> 16) in (0, stat.S_IFREG, stat.S_IFDIR),
                        "不支援含符號連結或特殊檔案的 ZIP，請改用專案的驗證流程。")
                roots.add(path.parts[0])
            require(len(roots) == 1 and next(iter(roots)).endswith(".app"), "只接受一個頂層 App。")
        unpacked = pathlib.Path(tmp) / "unpacked"
        run("/usr/bin/ditto", "-x", "-k", copy, unpacked)
        entries = list(unpacked.iterdir())
        require(len(entries) == 1, "解壓縮後應只有一個頂層 App。")
        app = entries[0]
        check_app(app, bundle, version, team)
        if nested:
            check_app(app / subpath, nested[1], nested[2], team)

try:
    main()
except (OSError, ValueError, zipfile.BadZipFile, plistlib.InvalidFileException) as error:
    raise SystemExit(f"無法驗證發行檔（{error}）。")
PYTHON
