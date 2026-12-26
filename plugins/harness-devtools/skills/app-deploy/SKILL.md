---
name: app-deploy
description: macOS App 的公開發布：Developer ID 簽章、送 Apple 公證、附票證、打包 ZIP、發布到 GitHub Release，再下載回來核對。使用者要把 Mac App 給別人下載、替 .app 簽章或公證、檢查下載的 App ZIP 是否可信時使用。更新這台 Mac 上已安裝的 App 用 app-update；上傳 TestFlight 或 App Store Connect 用 app-testflight；命令列工具用 cli-deploy；MCP server 用 mcp-deploy；iOS App 不適用。
---

# 發布 macOS App

把 App 簽章、公證、發布到 GitHub Release，並確認使用者下載到的就是這次建置的檔案。

| 請求 | 做到哪裡 |
|---|---|
| 「測試打包」「看看能不能發布」 | 步驟 1 到 4。不送 Apple，不建立發行版本 |
| 「送公證」 | 步驟 1 到 6 |
| 「發布」「出新版」 | 全部 |
| 「檢查這個下載檔」 | 只做 [檢查 ZIP](references/distribution.md#檢查-zip不啟動下載內容) |

**送公證與公開發布都會把檔案送出這台 Mac。** 使用者這次的要求點名了該動作才做；要求「發布」就包含送公證、推標籤與公開，不必每一步再問。沒有點名時，列出版本、檔案與目的地，問一次。要求建置或測試不算同意發布。

## 共用程式

以下用 `app_tools` 代表這個指令。函式與變數都不會留到下一次 Bash 呼叫，每次都要重新定義（`CATALOG`、`WORK`、`REPO_TAG` 也是）。`WORK` 建立後記下實際路徑，之後直接寫那個路徑，**不要再執行一次 `mktemp`**：

```bash
app_tools() {
  xcrun swift run -c release --package-path "${CLAUDE_PLUGIN_ROOT}/app-tools" \
    --scratch-path "$HOME/Library/Caches/harness-devtools/app-tools" app-tools "$@"
}
CATALOG="${CLAUDE_PLUGIN_ROOT}/templates/app/question-catalog.json"
```

第一次執行要編譯約一分鐘。結束碼 2 是引數或清單有誤；4 是專案設定或決定檔有問題，照訊息處理，不要重寫檔案；5 是檢查沒過；6 是**結果無法判斷**，先查清楚，不要直接重做。以下指令都在 App 根目錄執行。

## 1. 確認可以發布

1. 用 `app_tools decisions find --from "$PWD"` 找 App 根目錄。結束碼 1 代表找不到 App，停下；3 代表有兩個以上，請使用者選。
2. 專案有 `project.yml` 時先執行 `xcodegen generate`。git 因此出現差異時，列出差異並停下來問。
3. 用 `app_tools project-info --project-dir <根目錄>` 讀版本、Bundle ID 與平台。結束碼 3 時加上 `--scheme`。
4. 平台沒有 `macOS`：停下，說明 iOS App 改用 `/harness-devtools:app-testflight`。
5. 核對產品決定：

   ```bash
   app_tools decisions check  --catalog "$CATALOG" --project-dir <根目錄> --platforms <平台>
   app_tools decisions verify --catalog "$CATALOG" --project-dir <根目錄> --platforms <平台>
   ```

   - 有 `undecided` 的題目：照 `question` 與 `guidance` 一次問完，再用 `decisions set` 寫入使用者的答案與原因；沒說原因時寫「使用者決定，未說明原因」。
   - `distribution` 沒有 `github-release`：停下，說出記錄的原因，問要不要改決定。
   - `verify` 結束碼 5：停下，指出不一致的地方；缺少功能時附上 `templates/app` 裡對應範本的位置。
6. 版本必須是 `x.y.z`，例如 `1.0` 要請使用者改成 `1.0.0`。工作目錄必須乾淨，HEAD 必須已推到預設分支。標籤名稱見步驟 7；先用 `git ls-remote --tags origin "refs/tags/<標籤>*"` 查，已指向別的 commit 就是這個版本發過了，停下來請使用者改版本。只是測試打包時，這一項只提醒。

**專案已有發行腳本時，改用那個腳本**做步驟 2 到 5，不另外簽一次。先讀腳本，看它會不會自己送公證或發布；會的話，執行前就要有使用者的同意。產物是 DMG 或 PKG 時，步驟 6 與 8 照 [不是 ZIP 的產物](references/distribution.md#不是-zip-的產物) 檢查。

## 2. 建置

所有產物放在一個新的工作資料夾，不放進專案：

```bash
WORK=$(mktemp -d "${TMPDIR:-/tmp}/app-deploy.XXXXXX")
xcodebuild build -quiet -project <專案>.xcodeproj -scheme <scheme> -configuration Release \
  -destination 'generic/platform=macOS' -derivedDataPath "$WORK/build" \
  CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= PROVISIONING_PROFILE_SPECIFIER=
mkdir "$WORK/release" && ditto "$WORK/build/Build/Products/Release/<名稱>.app" "$WORK/release/<名稱>.app"
```

這裡用臨時簽章，不能改成 `CODE_SIGNING_ALLOWED=NO`：沙盒這類權限可能只寫在 build setting，Xcode 要簽章時才會產生。把它取出來，並拿掉只供除錯的那一項：

```bash
codesign -d --entitlements - --xml "$WORK/release/<名稱>.app" > "$WORK/app.entitlements"
plutil -remove 'com\.apple\.security\.get-task-allow' "$WORK/app.entitlements"
plutil -p "$WORK/app.entitlements"     # 核對是不是這個 App 該有的權限
```

檔案是空的代表 App 沒有任何權限，清單裡就不寫 `entitlements`。內嵌的執行檔與 App 有自己的權限時，各自取出一份。

App 使用 iCloud、推播、App Groups 這類需要描述檔的權限時，這個做法簽不出可用的 App。改用 `xcodebuild archive`，再以 `method` 為 `developer-id` 匯出，把匯出的 App 放進 `release`，跳過步驟 4。

專案有測試就先跑，沒過就停下。

## 3. 寫簽章清單

在 `$WORK/manifest.json` 列出要簽的每一項，路徑相對於清單檔。**順序就是簽章順序：內嵌的執行檔、framework 與 App 在前，外層 App 最後。**

```json
{
  "architectures": ["arm64", "x86_64"],
  "items": [
    { "path": "release/Example.app/Contents/Helpers/tool", "identifier": "org.example.App.tool" },
    { "path": "release/Example.app", "identifier": "org.example.App", "entitlements": "app.entitlements" }
  ]
}
```

- `find "$WORK/release" -type f -perm +111` 可以列出候選的執行檔，不要漏掉 App 裡的輔助程式。
- App 的 `identifier` 要和 Bundle ID 相同。
- `entitlements` 用步驟 2 取出的檔案，不直接用專案裡的：專案的檔案可能不完整，或含有還沒代換的 `$(...)`。
- 只支援 Apple 晶片的 App，`architectures` 只寫 `arm64`。

## 4. 簽章

```bash
security find-identity -v -p codesigning     # 要有 Developer ID Application
app_tools sign --manifest "$WORK/manifest.json" --identity "<憑證的 SHA-1>"
```

輸出會列出每一項的權限。**沙盒或其他該有的權限不見了就停下**：這種 App 的簽章仍然有效，後面的檢查抓不到。

**量閒置時的 CPU（#119）**，在送公證之前。先看同一個 App 是不是已經在執行（`pgrep -x <執行檔名稱>`）：是的話，問使用者能不能先結束它，兩份同時開會共用設定與資料。再於背景開啟簽好的這一份，關閉它的視窗，不要操作，量完結束它：

```bash
open -g "$WORK/release/<名稱>.app"; sleep 5; pgrep -x <執行檔名稱>      # 記下 pid
xcrun swift "${CLAUDE_PLUGIN_ROOT:?}/scripts/check-cpu.swift" --pid <pid>
echo "exit: $?"
```

結束碼 0 繼續。1 是超過 0.1%：停下，照 `${CLAUDE_PLUGIN_ROOT}/docs/idle-cpu.md` 找原因；定期更新是這個 App 的功能時，說出間隔與用量，由使用者決定。2 是**沒有量到**，不是通過：照原因處理後重量。使用者不讓你開啟 App，也是沒有量到：停下，說明後由使用者決定要不要照樣送公證，回報寫「沒做」。

只是測試打包時，到這裡為止，回報哪些檢查還沒做。沒有 Developer ID 憑證也能測試，用 `--identity -`，並回報沒有驗證 Developer ID。

## 5. 公證與打包

需要同意（見開頭）。憑證存在鑰匙圈的設定檔裡，這裡只用它的名稱；不知道名稱就問使用者。還沒建立時，請使用者自己執行 `xcrun notarytool store-credentials <名稱>`，**不要經手密碼**。

```bash
mkdir "$WORK/output"
app_tools notarize --input "$WORK/release" --output "$WORK/output/<名稱>-<版本>.zip" \
  --profile <設定檔名稱> --state-dir "$WORK/state"
```

最多等一小時，用背景執行。輸出是附好票證的 ZIP 與 SHA-256。

- 結束碼 5：Apple 沒有通過，訊息裡有原因。修正後回到步驟 2。
- 結束碼 6：還不知道結果。**用同樣的參數再執行一次**，它會接著等原來的送件，不會重送。工作資料夾要留著。

## 6. 核對要發布的 ZIP

```bash
app_tools verify-zip --zip <ZIP> --sha256 <步驟 5 的值> --team <團隊識別碼> --bundle-id <Bundle ID> --version <版本>
```

ZIP 裡有 framework（含符號連結）或另外的執行檔時，這支工具會拒絕。那不代表檔案壞了，改照 [不支援的內容](references/distribution.md#工具不支援的內容) 檢查，並在回報裡寫明。

## 7. 發布

需要同意（見開頭）。先放草稿，核對後才公開。產物不是 ZIP 時，把下面的檔名換成實際的產物：

```bash
REPO_TAG=<標籤>
(cd "$WORK/output" && shasum -a 256 *.zip > "<名稱>-<版本>.zip.sha256")
gh release create "$REPO_TAG" "$WORK"/output/* --draft --target "$(git rev-parse HEAD)" --title "<名稱> <版本>" --notes-file <說明檔>
gh release download "$REPO_TAG" --dir "$WORK/draft" && cmp "$WORK/output/<名稱>-<版本>.zip" "$WORK/draft/<名稱>-<版本>.zip"
```

標籤由共用的腳本決定。先加 `--dry-run` 看名稱，公開前才真的執行：

```bash
TAG_TOOL="${CLAUDE_PLUGIN_ROOT}/scripts/release-tag.sh"
bash "$TAG_TOOL" --dir <App 根目錄> --commit HEAD --name-style v --expect <版本> --dry-run            # repo 只有一個 App：v0.2.0
bash "$TAG_TOOL" --dir <App 根目錄> --commit HEAD --name-style plugin --plugin <App 名稱> \
  --expect <版本> --dry-run                                                                          # 有兩個以上：mac-link-v0.2.0
```

`--dry-run` 不會查同名標籤，所以步驟 1 要先查。真的執行時，結束碼 0 才能繼續；10 代表同名標籤在別的 commit 上，停下來問，不移動標籤。標籤推上去之後執行 `gh release edit "$REPO_TAG" --draft=false --verify-tag`。有兩個以上 App 的 repo 再加 `--latest=false`，下載連結用標籤的網址，不用 `releases/latest`。

## 8. 核對公開的檔案

從使用者拿得到的網址重新下載到新的資料夾。公開的 repo 用沒有登入的方式：

```bash
curl -fL -o "$WORK/public.zip" "https://github.com/<owner>/<repo>/releases/download/$REPO_TAG/<名稱>-<版本>.zip"
app_tools verify-zip --zip "$WORK/public.zip" --sha256 <步驟 5 的值> --team <團隊識別碼> --bundle-id <Bundle ID> --version <版本>
```

不符就回報發布失敗，留下檔案，不要再發一次。產物不是 ZIP 時，先比對 SHA-256，再照 [不是 ZIP 的產物](references/distribution.md#不是-zip-的產物) 檢查。

## 回報

列出版本、標籤、下載網址與 SHA-256，每一項檢查寫「通過」「沒過」或「沒做」。沒做的不能寫成通過。要用這份 ZIP 更新這台 Mac 時，使用者可以接著用 `/harness-devtools:app-update`。
