## Context

`app-*` 目前只有 `app-update`，處理 macOS App 的更新、簽章、公證與發布。維護者的 App 專案有只支援 iOS、只支援 macOS，以及同一個 target 同時支援兩者的，所以用平台當 skill 前綴會讓最後一類沒有歸屬。

限制：

- 外掛是公開的，範本與範例不能含本機路徑、帳號或金鑰。
- 維護者的程式一律用 Swift；開發 Apple App 的人一定有 Xcode，也就有 `swift`。
- 同一個 repo 可以有兩個以上的 App。
- IDD 的設定檔放在 `.claude/` 裡，在多個專案中被 git 忽略，換電腦就不見。

## Goals / Non-Goals

**Goals:**

- 每個 App 的決定只問一次，記下值、原因與日期，隨 git 保存。
- 以後加新題目時，不必改 skill 的流程，既有 App 會在下次使用時被補問。
- `app-*` 之後能獨立成另一個外掛，搬動範圍事先寫清楚。

**Non-Goals:**

- 簽章、公證與 GitHub Release（`split-app-deploy`）。
- 上傳 App Store Connect（`add-app-testflight`）。
- 送 App Store 審查；`app-submit` 這個名字先保留，不建立 skill。
- watchOS、tvOS、visionOS 的專案骨架。
- 修改既有的 App 專案；它們在各自的 repo 處理。
- 用 `ios-*`、`mac-*` 兩個前綴。TestFlight 上傳兩邊共用，分開就要寫兩份。
- 用 YAML 存決定。Swift 的 Foundation 內建 JSON 讀寫，YAML 要多一個相依套件；註解的需求由 `reason` 欄位滿足。
- 用 shell、Python 或 `jq` 寫共用程式或測試。

## Decisions

### app-* 的五條邊界規則

1. 共用的是程式與範本，不是 skill；`app-*` 之間不互相呼叫。
2. `app-*` 對系列以外只依賴 `release-tag.sh`。
3. App 專案自己的 skill 呼叫 `app-*`，不能反過來；專案專屬的步驟留在專案。
4. 能從 Xcode 專案讀到的，不另存一份。
5. 每個 skill 各有自己的 spec。

獨立成外掛時，搬動範圍是 `skills/app-*`、`app-tools/`（含測試）、`templates/app/` 與 `release-tag.sh`。

拆分條件：同一管道裡兩個平台有一半以上的步驟不同時，才拆成兩個 skill；`app-*` 達到五個，或有人只想安裝這一類時，才獨立成外掛。

### 決定檔用 JSON 並放在專案檔旁邊

檔名是 `app-decisions.json`，放在 App 根目錄。App 根目錄是含有 `project.yml` 或 `*.xcodeproj` 的目錄；整個搜尋範圍都沒有這兩者時，才是含有 `Package.swift` 的目錄。這是封閉列舉。

不放 `.claude/`，因為多個專案忽略它。不寫進 `CLAUDE.md`，因為程式無法可靠地判斷一題是「沒問過」還是「不要」。`CLAUDE.md` 只加一行指向決定檔。

### 題目目錄是唯一的題目來源

`templates/app/question-catalog.json` 列出每一題的 `key`、適用平台、值的型別、允許的值、問句、建議的判斷依據、範本目錄，以及 `verify` 用來判斷程式有沒有這個功能的文字（`code_evidence`）。skill 與程式都讀它，不各自寫一份題目。加一題就是加一筆資料，需要程式的題目再加一個範本目錄。

### 缺少欄位代表還沒決定

狀態只有三種：已決定、未決定、不適用。檔案不存在或缺少某個 key 是未決定；檔案讀不動、不是 JSON 物件、已知的 key 格式不合是錯誤，程式停下，不當成未決定，也不覆寫。不認得的 key 原樣保留，讓較新版本寫的檔案能被較舊版本讀取。

### 共用程式是一個 Swift package

`app-tools/` 是沒有外部相依的 Swift package：函式庫 `AppTools` 放邏輯，執行檔 `app-tools` 只解析引數，測試用 Swift Testing。後續提案在同一個 package 加子指令。使用者一定有 Xcode，所以從原始碼執行，不另外發布 binary。

比較過每支工具一個 Swift 單檔：不必等第一次編譯，但共用的程式要重複寫，也不能用 Swift Testing，所以不採用。

skill 以下面的方式呼叫，編譯產物放在使用者的快取目錄，不寫進外掛目錄：

```bash
xcrun swift run -c release --package-path "${CLAUDE_PLUGIN_ROOT}/app-tools" \
  --scratch-path "$HOME/Library/Caches/harness-devtools/app-tools" app-tools <子指令>
```

### 登入時開啟的範本以系統狀態為準

範本取自 mac-helpdesk 的兩個 App 共用的 `LoginItem`，以 `SMAppService.mainApp.status` 為唯一狀態來源，不另存設定。範本多加一項：App 回到前景時重新讀取狀態，因為使用者可能剛從系統設定改過。範本是複製進 App，不是相依套件，因為內容只有兩個小檔，且 App 會改外觀與文字。

### 範本骨架使用 XcodeGen

維護者的多數 App 用 `project.yml` 產生 Xcode 專案，差異容易審查。缺少 `xcodegen` 時停下並說明安裝方式，不改用手寫的 `project.pbxproj`。

產生專案由 `app-tools new-project` 做，不由 skill 逐檔代換：「不覆寫」與「缺少 `xcodegen` 就不寫檔」需要能測試，測試與 skill 也要走同一份程式。

## Implementation Contract

**行為**

- 在空目錄執行 `app-create`：問名稱、Bundle ID、平台，再逐題問題目目錄中適用的題目；產生專案、決定檔，並在 `CLAUDE.md` 加一行指向決定檔；最後以 Xcode 建置確認。
- 在既有 App 執行 `app-create`：不改 `project.yml` 與 `.xcodeproj` 的骨架，只問未決定的題目。`launch_at_login` 決定為 true 而程式沒有時，詢問後才加入範本。

**決定檔格式**

```json
{
  "launch_at_login": {
    "value": true,
    "reason": "選單列工具，需要一直開著",
    "decided": "2026-12-24"
  },
  "distribution": {
    "value": ["github-release"],
    "reason": "給別人下載",
    "decided": "2026-12-24"
  }
}
```

- `launch_at_login`：布林值，只適用 macOS。
- `distribution`：陣列，允許 `testflight`、`github-release`，不可重複；空陣列代表只裝在自己的裝置。`github-release` 需要專案支援 macOS。
- 每一題都要有 `value`、非空白的 `reason`、`YYYY-MM-DD` 格式的 `decided`。

**`app-tools decisions` 的指令**（`check`、`set`、`verify` 另以 `--catalog PATH` 指定題目目錄）

| 指令 | 輸出 | 結束碼 |
|---|---|---|
| `find [--from DIR]` | 每行一個 App 根目錄 | 0 恰一個；1 沒有；3 兩個以上 |
| `check --project-dir DIR --platforms LIST` | JSON：每題的狀態與值 | 0 全部已決定或不適用；1 有未決定；4 檔案無效 |
| `set --project-dir DIR --platforms LIST --key K --value JSON --reason TEXT` | 寫入後的那一題 | 0 已寫入；2 引數或值不合；4 既有檔案無效或寫入失敗 |
| `verify --project-dir DIR --platforms LIST` | 每行一個決定與程式不一致的說明 | 0 一致；1 有未決定；4 檔案無效；5 不一致（同時有未決定時也是 5） |

引數錯誤一律是 2。`find` 先看起點是否為 App 根目錄，再往上找到 git repo 的最上層；都沒有才往下找三層，略過隱藏目錄、`build`、`DerivedData`、`node_modules` 與 `Packages`。`set` 用同目錄的暫存檔加上改名寫入，保留其他 key。

`verify` 對 `launch_at_login` 的判斷：App 根目錄的 Swift 檔案，去掉註解與字串內容後有 `SMAppService.mainApp` 或 `SMAppService.loginItem` 就算有這個功能；略過隱藏目錄、`build`、`DerivedData`、`node_modules`，以及底下其他 App 的根目錄。

**`app-tools project-info`**：輸入 App 根目錄與 scheme，輸出 JSON：`bundle_id`、`version`、`build`、`platforms`、`product_name`。值取自 Xcode 的 build settings。scheme 有兩個以上而未指定時，列出後以 3 結束；讀不到必要的值時以 4 結束並指出缺哪一個。

**`app-tools new-project`**：`--templates DIR --output DIR --name NAME --bundle-id ID --platforms LIST [--display-name TEXT] [--launch-at-login]`。產生 `project.yml` 與原始碼，再執行 `xcodegen`，每行印出一個產生的檔案。結束碼：0 完成；2 引數不合；4 缺少 `xcodegen`、目的地已是 App 根目錄或已有同名檔案，此時不寫任何檔案；5 寫檔或 `xcodegen` 失敗，已寫入的檔案留著。

**驗收**：`swift test` 全部通過；範本能以 macOS 14 為目標通過型別檢查；以 `app-create` 在暫存目錄產生的 iOS、macOS、兩者皆支援的專案各能建置一次。

**範圍**：只動外掛 repo。不發布到任何地方，不建立 GitHub repo，不修改既有 App。

## Risks / Trade-offs

- [複製出去的範本會各自演變] → 範本只有兩個小檔；README 列出必須維持的行為，供之後比對。
- [`verify` 用文字判斷，可能誤判] → 只用來停下詢問，不自動改程式；判斷依據寫在輸出裡。
- [第一次執行要先編譯] → 沒有外部相依，之後沿用快取；外掛更新後會重新編譯一次。
- [skill 變多，清單預算增加] → 每個 description 不超過 500 字元，並以「iOS／macOS App」開頭，避免和網頁 App 混淆。
