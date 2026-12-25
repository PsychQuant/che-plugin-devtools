## 1. App Store Connect 查詢

- [x] 1.1 核對當下的 App Store Connect API 文件與本機 `altool` 說明，確認查詢 build、處理狀態、上傳與等待所需的參數，並記在 `app-testflight` 的說明中；驗證：每個使用的端點與參數都附官方文件位置或本機說明段落。
- [x] 1.2 依「認證只用 API 金鑰」實作短期憑證與查詢，滿足 Credentials stay out of commands and logs；驗證：`AppStoreConnectTests` 以測試用金鑰驗證憑證簽章，並確認認證失敗的訊息不含憑證與金鑰內容。

## 2. TestFlight 指令

- [x] 2.1 依「組建編號與 App Store Connect 比對」實作 `preflight`，滿足 Preflight；驗證：`TestFlightTests` 通過規格表四列、查詢失敗與缺少加密聲明的案例，執行前後專案檔雜湊不變。
- [x] 2.2 依「先匯出到本機再上傳同一份檔案」、「每次使用全新的輸出目錄」與「系統的 rsync 優先」實作 `export`，滿足 Export one inspected file；驗證：`TestFlightTests` 以記錄指令的替身確認搜尋路徑、匯出設定、目錄非空時以 2 結束，內容不符時以 5 結束。
- [x] 2.3 實作 `upload`，檔案雜湊不符時不開始上傳，結果無法判斷時以 6 結束，滿足 Accepted means a clear answer，以及 Uncertain uploads are not repeated 的查詢前提；驗證：`TestFlightTests` 涵蓋接受、拒絕、連線中斷與雜湊不符。
- [x] 2.4 實作 `status`，滿足 Wait for processing，預設每 60 秒查一次、最多 30 分鐘；驗證：`TestFlightTests` 以假時鐘測試可測試、處理失敗、仍在處理三種結果。

## 3. Skill 與文件

- [x] 3.1 撰寫 `app-testflight` 的 SKILL.md，涵蓋 Decision checks before the upload、Regenerate the project、Upload needs authorization，並依「macOS 標示為未驗證」滿足 macOS support is stated accurately；description 以「iOS／macOS App」開頭且不超過 500 字元；驗證：以「只檢查」「上傳 iOS」「上傳 macOS」三種請求用替身試跑，只有取得授權的請求會走到上傳。
- [x] 3.2 更新外掛 `CLAUDE.md` 的前綴表、兩份 README 與 CHANGELOG，同步外掛與市集到下一個次版號；驗證：`claude plugin validate`、`check-skill-references.sh`、`swift test` 與既有測試全部通過。

## 4. 維護者驗收

- [ ] 4.1 [after: 3.1] 維護者選一個 iOS App 實際上傳一次；驗證：`app-tools testflight status` 回報可測試，且 TestFlight 顯示的版本與組建編號和專案一致。
