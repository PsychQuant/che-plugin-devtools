## Context

現有兩個實例：一個用 shell 腳本加 `altool` 與 API 金鑰，另一個以 Xcode 帳號匯出時直接上傳。兩者都成功上傳過 iOS build。macOS 版沒有上傳過的實例。

本機 `altool` 的說明列出 `--upload-package`、`--build-status`、`--wait`，平台包含 `ios` 與 `macos`。

## Goals / Non-Goals

**Goals:**

- 「發 TestFlight」的結果是 build 在 App Store Connect 處理完成，不只是上傳指令成功。
- 上傳的檔案就是這次建置、檢查過的那一份。

**Non-Goals:**

- 建立 App Store Connect 的 App 紀錄、填寫測試資訊、管理測試群組、邀請測試者。
- 送 Beta 審查或 App Store 審查。
- CloudKit 部署、官網、changelog 等專案專屬步驟；由專案自己的 skill 在呼叫前後處理。
- watchOS、tvOS、visionOS。
- 建立或下載 API 金鑰。

## Decisions

### 先匯出到本機再上傳同一份檔案

匯出目的地設為本機，檢查版本、組建編號與 Bundle ID 後，把同一個檔案交給 `altool`。不採用匯出時直接上傳，因為上傳前看不到最終檔案。匯出設定關閉自動改組建編號，避免上傳的編號和專案不同。

### 每次使用全新的輸出目錄

archive 與匯出檔放在這次執行專用的新目錄，匯出後必須恰好有一個 `.ipa` 或 `.pkg`。這樣不會選到舊檔，也不必刪除使用者的檔案。

### 組建編號與 App Store Connect 比對

`preflight` 以 App Store Connect API 查該 App 在同一平台已上傳的最大組建編號，專案的編號必須更大。同時查 `buildUploads`，把已上傳、還沒變成組建的編號也算進去；失敗的上傳不算。`preflight` 也檢查開發團隊。只提示下一個可用編號，經使用者同意才修改專案。

### 認證只用 API 金鑰

金鑰編號、發行者編號與 `.p8` 路徑從環境變數 `ASC_KEY_ID`、`ASC_ISSUER_ID`、`ASC_KEY_PATH` 讀取；沒有設定路徑時，找 `~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8`。查詢用的短期憑證以 CryptoKit 在本機產生。不支援帳號密碼，避免密碼進入指令或紀錄。

### 系統的 rsync 優先

執行匯出時，把 `/usr/bin` 放在 `PATH` 最前面。兩個現有專案都遇過 Homebrew 的 `rsync` 讓匯出失敗。

### macOS 標示為未驗證

macOS 使用相同指令與不同的平台參數。skill 在上傳前說明尚未有成功實例；第一次成功後，再以文件修改移除標示。

## Implementation Contract

**行為**

`app-testflight` 依序執行：檢查決定檔 → 專案有 `project.yml` 時重新產生 Xcode 專案 → `preflight` → 專案的測試 → `export` → 使用者確認 → `upload` → `status`。重新產生專案後若 git 出現差異，列出差異並停下，請使用者確認後再繼續。

使用者當次的要求已點名上傳時照做，否則在上傳前列出 App、版本、組建編號與平台後詢問一次。上傳無法撤回，組建編號用過就不能再用。

**指令**（都需要 `--project-dir DIR --scheme NAME --platform ios|macos`）

| 指令 | 結果 | 結束碼 |
|---|---|---|
| `app-tools testflight preflight` | 逐項列出版本、組建編號、加密聲明、金鑰的結果 | 0 可上傳；4 設定缺漏；5 組建編號不夠大；6 無法查詢 |
| `app-tools testflight export --output-dir DIR [--allow-provisioning-updates]` | 產生一個檔案，輸出路徑、SHA-256、版本與組建編號 | 0 完成；2 目錄不是空的；5 建置、匯出或內容不符 |
| `app-tools testflight upload --file FILE --sha256 HEX` | 上傳並輸出識別碼 | 0 已接受；5 被拒絕；6 結果無法判斷 |
| `app-tools testflight status --build N [--wait-minutes M]` | App Store Connect 的處理狀態 | 0 可測試；1 沒有這個組建；5 處理失敗；6 無法查詢；7 仍在處理 |

只有加上 `--allow-provisioning-updates` 才讓 Xcode 在開發者帳號建立描述檔與憑證。

`status` 預設等 30 分鐘，每 60 秒查一次。逾時代表仍在處理，不代表失敗，也不重新上傳。同一個編號可能先失敗過、再傳一次，所以只查到失敗的上傳時，先等五分鐘確認沒有新的紀錄；上傳一直沒有完成時以 6 結束。

**上傳結果**：`altool` 認證失敗時結束碼仍可能是 0（Xcode 27.3 實測），所以要看到明確的成功訊息才回 0；只有對內容的拒絕才回 5，其餘一律回 6。

**失敗處理**：`upload` 結果無法判斷時，先以 `status` 查該組建編號是否已存在，不直接重傳。錯誤訊息與紀錄不得包含短期憑證或金鑰內容。

**驗收**：`swift test` 通過；一個 iOS App 由維護者實際上傳一次，`status` 回報可測試。

**範圍**：只動外掛 repo。既有 App 改用這個 skill，在各自的 repo 處理。

## Risks / Trade-offs

- [App Store Connect API 或 `altool` 會變動] → 實作時先核對當下的官方文件與本機說明，解析不了的回應以 6 結束，不猜測結果。
- [只有 Xcode 帳號、沒有 API 金鑰的使用者無法使用] → `preflight` 說明如何建立金鑰；查詢編號與處理狀態本來就需要它。
- [上傳無法在自動測試中驗證] → 網路與指令以替身測試，真實上傳列為維護者驗收。
