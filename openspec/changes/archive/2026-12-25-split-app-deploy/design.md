## Context

`mcp-sign-pipeline` 的範本一次只處理一個執行檔，不支援 `.app`、多個識別名稱與票證（#97）。che-vpn 的實際流程證實了可行的順序，並寫回 #97。現有的 `verify-app-zip.sh` 能安全檢查下載的 ZIP，有 11 項測試，但內嵌 Python。

`release-tag.sh` 不讀 Xcode 專案的版本；專案沒有它認得的版本來源時，會採用呼叫者以 `--expect` 給的版本，而且只接受 `x.y.z`。

## Goals / Non-Goals

**Goals:**

- `app-deploy` 與 `app-update` 各負責一個結果，互不呼叫。
- 簽章、公證與下載核對由有測試的 Swift 程式執行，不靠每次重寫指令。

**Non-Goals:**

- 修改 `mcp-sign-pipeline`；該範本留在 #97 處理。
- 修改 `release-tag.sh`。
- 產生 DMG 或 PKG。專案已有自己的 DMG／PKG 發行腳本時，沿用該腳本。
- 上傳 App Store Connect、背景自動更新服務。
- 替既有 App 專案改發行腳本。

## Decisions

### 簽章項目由內而外且各有識別名稱

`sign` 先檢查每一項的架構，全部合格才開始簽；內嵌的執行檔、framework 與內含 App 先簽，外層 `.app` 最後簽。簽章後列出每一項的權限：Xcode 可能只在簽章時才產生沙盒權限，遺失時簽章仍然有效，只能靠核對發現。不用遞迴簽署，因為它會用同一份設定覆蓋各層的 entitlements。

### 整包公證一次後附票證並重新打包

一次送出整包，核准後對 `.app` 附上票證，再重新產生要發布的 ZIP。獨立執行檔不能附票證，要向 Apple 線上查詢；che-vpn 觀察到通過後約五分鐘才查得到，所以查詢失敗時每 30 秒重試，最多 10 分鐘。

### 公證中斷時先查原送件

送件後立刻把送件編號與檔案雜湊寫進工作目錄。再次執行時若檔案雜湊相同，就接續等待原送件，不重送。票證附在副本上，輸入資料夾不變，所以同樣的內容會得到同樣的雜湊。送件途中中斷而沒有編號時，以含有雜湊的檔名查詢送件紀錄，查不到才送。

### 下載檔驗證改寫為 Swift

`verify-zip` 直接讀 ZIP 的目錄紀錄來檢查路徑、符號連結與頂層項目，通過後才以 `ditto` 解壓到私有暫存目錄。原有 11 項拒絕條件逐項搬成 Swift Testing，再移除舊程式。

### 標籤沿用 release-tag.sh

`app-deploy` 要求工作目錄乾淨、`MARKETING_VERSION` 是 `x.y.z`，再以 `--expect` 傳入版本。一個 repo 有多個 App 時用 `--name-style plugin --plugin <App 名稱>`，標籤是 `<App 名稱>-v<版本>`；只有一個 App 時是 `v<版本>`。版本不是 `x.y.z` 時停下，請使用者改版本。

### 沿用專案既有的發行腳本

專案已有發行腳本時，`app-deploy` 執行該腳本，自己只負責決定檢查、授權確認與發布後核對。產物不是 ZIP 時，明確回報 `verify-zip` 不適用，改以 `codesign`、`stapler` 與 `spctl` 檢查並列出結果。

## Implementation Contract

**行為**

`app-deploy` 依序執行：確認專案支援 macOS → 檢查決定檔 → 讀版本 → 建置 → 簽章 → 公證 → 附票證並打包 → 本機核對 → 建立發行草稿 → 使用者確認 → 公開 → 重新下載核對。iOS 專案在第一步停下，並指向 `app-testflight`。

送公證與公開發布都會把內容送出本機。使用者當次的要求已點名該動作時照做，否則列出版本、檔案與目的地後詢問一次。

**指令**

| 指令 | 結果 | 結束碼 |
|---|---|---|
| `app-tools sign --manifest FILE --identity ID` | 依清單簽章並驗證 | 0 完成；2 清單無效；5 架構或簽章不合 |
| `app-tools notarize --input DIR --output ZIP --profile NAME --state-dir DIR` | 公證、附票證、產生 ZIP，輸出 SHA-256 | 0 完成；5 Apple 拒絕並印出原因；6 狀態無法判斷 |
| `app-tools verify-zip --zip FILE --sha256 HEX --team ID --bundle-id ID --version V [--nested PATH --nested-bundle-id ID --nested-version V]` | 逐項列出通過的檢查 | 0 全部通過；2 引數不合；5 任一項不符 |

簽章清單是 JSON：`architectures` 與 `items`；每一項有 `path`、`identifier`，可選 `entitlements`。順序就是簽章順序，外層 `.app` 必須排在它的內容之後，否則以 2 結束。

**安全**：程式只接受 keychain profile 名稱，不接受密碼引數；驗證下載檔時不啟動內容。

**驗收**：`swift test` 通過，涵蓋舊有 11 項拒絕條件；一個 macOS App 以真的憑證完成草稿發行，下載後核對通過。

**範圍**：只動外掛 repo。更新本機已安裝的 App 屬於 `app-update`。

## Risks / Trade-offs

- [自己讀 ZIP 目錄紀錄可能漏掉格式變化] → 遇到 ZIP64、加密、檔案標頭與目錄紀錄不一致，或無法辨識的紀錄一律拒絕，不嘗試解讀。
- [簽章與公證無法在沒有憑證的環境測試] → 指令執行以可替換的介面測試；真實憑證的結果列為維護者驗收，不算在自動測試裡。
- [移除舊路徑會影響直接呼叫它的人] → CHANGELOG 列出對應的新指令。

## Migration Plan

1. 先加入新程式與測試，並確認 11 項條件都有對應案例。
2. 再搬移說明文件並移除舊程式。
3. 需要退回時，還原這次的合併即可；沒有資料格式變更。
