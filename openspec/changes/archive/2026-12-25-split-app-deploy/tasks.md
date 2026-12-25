## 1. 下載檔驗證

- [x] 1.1 先把舊測試的 11 項拒絕條件寫成 `ZipVerificationTests`，再加上 ZIP64 與加密的案例，對應 Verify a download without opening it；驗證：實作前執行 `swift test`，這些案例都失敗，且逐項列出與舊測試的對應。
- [x] 1.2 依「下載檔驗證改寫為 Swift」實作 `app-tools verify-zip`，解壓前完成雜湊、路徑、連結與頂層檢查；驗證：1.1 的案例通過，並以一份已公證的公開 ZIP 實跑通過。

## 2. 簽章與公證

- [x] 2.1 依「簽章項目由內而外且各有識別名稱」實作 `app-tools sign`，滿足 Sign from the inside out；驗證：`SigningTests` 以記錄指令的替身確認順序、參數、缺架構時沒有任何簽章指令。
- [x] 2.2 依「整包公證一次後附票證並重新打包」實作 `app-tools notarize`，滿足 Notarize once and staple，獨立執行檔的查詢每 30 秒重試、最多 10 分鐘；驗證：`NotarizationTests` 涵蓋核准、拒絕與逾時，拒絕時沒有輸出 ZIP。
- [x] 2.3 依「公證中斷時先查原送件」實作 Resume an interrupted submission；驗證：`NotarizationTests` 模擬中斷後重跑，新送件次數為 0。

## 3. Skill 拆分

- [x] 3.1 撰寫 `app-deploy` 的 SKILL.md，涵蓋 Platform and decision checks come first、Outgoing actions need authorization、Check the published file，並依「沿用專案既有的發行腳本」處理 Follow an existing release script；description 以「macOS App」開頭且不超過 500 字元；驗證：以 iOS 專案、只要求測試、已有 DMG 腳本三種請求試跑，確認沒有送件或發布。
- [x] 3.2 依「標籤沿用 release-tag.sh」實作 Tag matches the built version；驗證：在暫存 git repo 以 `--dry-run` 測試 `1.0` 被拒、單一 App 得到 `v0.2.0`、兩個 App 得到 `mac-link-v0.2.0`。
- [x] 3.3 將發行說明移到 `app-deploy`，並縮小 `app-update`，滿足修改後的「辨識工作範圍」並移除「驗證發行檔」；驗證：內容審查確認兩個 skill 沒有重複的步驟，也不互相呼叫，`check-skill-references.sh` 通過。
- [x] 3.4 移除舊的 ZIP 驗證程式與測試，CHANGELOG 列出新指令，同步外掛與市集到下一個次版號並更新文件；驗證：repo 中除 CHANGELOG 與 `openspec/changes/` 外沒有舊檔名，`claude plugin validate` 與全部測試通過。

## 4. 維護者驗收

- [ ] 4.1 [after: 3.1] 維護者選一個 macOS App，以真的憑證執行到發行草稿，再決定是否公開；驗證：從草稿下載的 ZIP 通過 `app-tools verify-zip`，版本與標籤一致。
