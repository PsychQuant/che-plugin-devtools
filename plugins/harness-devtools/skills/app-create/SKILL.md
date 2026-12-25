---
name: app-create
description: iOS／macOS App 專案的建立與產品決定。使用者要新建 iPhone、iPad 或 Mac App，或要替既有的 App 專案補上、修改產品決定（要不要「登入時開啟」、要發布到 TestFlight 還是 GitHub Release）時使用。把決定記在 app-decisions.json，同一題只問一次。安裝與更新用 app-update；發布用 app-deploy 或 app-testflight；命令列工具用 cli-new-app；MCP server 用 mcp-new-app；網頁 App 不適用。
---

# 建立 App 與記錄產品決定

產品決定是 Xcode 專案裡讀不到的選擇，例如要不要「登入時開啟」。每題只問一次，連同原因與日期記在 App 根目錄的 `app-decisions.json`，跟著 git 保存。題目只列在 [題目目錄](../../templates/app/question-catalog.json)，這裡不另外列一份。

| 情況 | 做什麼 |
|---|---|
| 還沒有 App | 步驟 1 到 6 |
| 已有 App 專案 | 跳過步驟 3，不改專案骨架 |
| 使用者要改某個決定 | 步驟 1，再以 `decisions set` 寫入新的值與原因，接著從步驟 5 做完 |

## 共用程式

以下用 `app_tools` 代表這個指令。shell 函式不會留到下一次 Bash 呼叫，每次都要重新定義：

```bash
app_tools() {
  xcrun swift run -c release --package-path "${CLAUDE_PLUGIN_ROOT}/app-tools" \
    --scratch-path "$HOME/Library/Caches/harness-devtools/app-tools" app-tools "$@"
}
TEMPLATES="${CLAUDE_PLUGIN_ROOT}/templates/app"
CATALOG="$TEMPLATES/question-catalog.json"
```

第一次執行要編譯約一分鐘。編譯訊息走 stderr，結果走 stdout。結束碼 2 是引數錯誤。`decisions` 的 4 是決定檔有問題，先告訴使用者哪裡有問題，不要刪掉或重寫那個檔案。

## 1. 找到 App

使用者明說要建新的 App 時，問清楚或採用他給的資料夾，直接到步驟 2。否則：

```bash
app_tools decisions find --from "$PWD"
```

- 結束碼 0：印出的就是 App 根目錄。
- 結束碼 1：沒有 App，當成要建新的。
- 結束碼 3：有兩個以上，列給使用者選，不要替他選。

既有的 App 用 `app_tools project-info --project-dir <根目錄>` 取得平台。結束碼 3 代表有多個 scheme，選 App 的那一個，再加上 `--scheme`。結束碼 4 時看錯誤訊息，不要停在這裡：

- 只有 `project.yml`：在根目錄執行 `xcodegen generate` 再試。
- 其他情況（例如版本直接寫在 Info.plist、有兩個 `.xcodeproj`、只有 `Package.swift`）：這裡只需要平台，從專案檔的 `SUPPORTED_PLATFORMS`、`SDKROOT` 或 `Package.swift` 的 `platforms` 判斷；看不出來就問使用者。

## 2. 一次問完

列出還沒決定的題目。新 App 還不知道平台時，先用 `iOS,macOS` 列出全部；資料夾不存在就先建立空的：

```bash
app_tools decisions check --catalog "$CATALOG" --project-dir <根目錄> --platforms <平台>
```

`undecided` 的題目才問；結束碼 0 代表都決定了，不用問。把所有問題放在同一則訊息：

- 新 App 加問：名稱（英文字母與數字，字母開頭）、要顯示的名稱、Bundle ID、平台（iOS、macOS，或兩者）。使用者說過的不重問。
- 每一題照 `question` 問，再依 `guidance` 與這個 App 的用途給一個建議，附上原因。
- 只適用某個平台的題目，註明「選了該平台才需要回答」。

等使用者回答。他沒有回答的題目維持未決定，不要用建議的答案代填。

## 3. 產生專案（只有新 App）

```bash
app_tools new-project --templates "$TEMPLATES" --output <根目錄> --name <名稱> \
  --bundle-id <Bundle ID> --platforms <平台> --display-name <要顯示的名稱>
```

`launch_at_login` 決定為 `true` 時加上 `--launch-at-login`。

結束碼 4 時照錯誤訊息處理：缺少 XcodeGen 就轉告安裝方式 `brew install xcodegen`；資料夾裡已有專案或同名檔案時，不要刪除或覆寫，請使用者決定。

## 4. 寫入決定

每題一次。原因用使用者說的；他沒說原因時，答案和建議相同就寫建議的理由，不同就寫「使用者決定，未說明原因」，不要替他想一個：

```bash
app_tools decisions set --catalog "$CATALOG" --project-dir <根目錄> --platforms <平台> \
  --key launch_at_login --value true --reason "選單列工具，需要一直開著"
```

`--value` 是 JSON，清單寫成 `'["testflight"]'`，都不選寫成 `'[]'`。版本、Bundle ID、帳號與密碼不記在這個檔案。

接著看 App 根目錄的 `CLAUDE.md`。沒有任何一行提到 `app-decisions.json` 時，在檔尾加上這一行；檔案不存在就建立，已經有就不再加：

```markdown
- 產品決定記在 `app-decisions.json`；要補問或修改時用 `/harness-devtools:app-create`。
```

## 5. 核對決定與程式

```bash
app_tools decisions verify --catalog "$CATALOG" --project-dir <根目錄> --platforms <平台>
```

結束碼 5 代表不一致，依輸出處理：

- **決定要，程式沒有**：讀 [範本說明](../../templates/app/launch-at-login/README.md)，列出要加的檔案，以及要改哪一個設定畫面。使用者同意後才加，並維持說明裡「必須維持的行為」。
- **決定不要，程式卻有**：指出檔案，問使用者要改決定還是移除功能，不自己刪。

結束碼 1 代表還有題目沒決定，列在回報裡。

## 6. 建置一次

新 App，或這次改了程式時，對每個支援的平台各建置一次。有 Xcode 的 MCP 工具時用它，否則：

```bash
xcodebuild build -quiet -project <名稱>.xcodeproj -scheme <名稱> \
  -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO   # iOS：'generic/platform=iOS Simulator'
```

建置失敗就先修好，不要回報成功。

最後回報：App 的位置、記錄了哪些決定、哪些還沒決定、哪些平台建置通過。提供「登入時開啟」時，另外說明範本說明裡的實機檢查還沒做。
