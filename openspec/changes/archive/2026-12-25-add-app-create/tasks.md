## 1. 共用工具與決定檔

- [x] 1.1 依「共用程式是一個 Swift package」建立 `app-tools`，沒有外部相依，未知子指令以 2 結束，編譯產物不寫進外掛目錄；驗證：以設計中的呼叫方式執行後，外掛目錄沒有新增 `.build`，且 `swift test` 可執行。
- [x] 1.2 依「題目目錄是唯一的題目來源」建立題目目錄，滿足 Question catalog：含 `launch_at_login` 與 `distribution` 的平台、型別、允許值、問句、建議依據與範本目錄；驗證：`DecisionsTests` 檢查兩題的必要欄位與適用平台。
- [x] 1.3 先寫 `DecisionsTests` 的失敗測試，涵蓋 Decision file location（零個、一個、兩個 App 根目錄）、Decision states（範例表四列）、Invalid files are never overwritten（截斷的 JSON、陣列、缺 reason）；驗證：實作前執行 `swift test`，這些案例都失敗。
- [x] 1.4 實作 `decisions` 的 `find` 與 `check`，遵守「決定檔用 JSON 並放在專案檔旁邊」與「缺少欄位代表還沒決定」，輸出與結束碼符合設計的指令表；驗證：1.3 的案例全部通過。
- [x] 1.5 實作 `set`，滿足 Writing a decision 與 No derived values or secrets：原子寫入、保留不認得的 key、拒絕目錄外的 key、拒絕 iOS 的 `github-release`；驗證：`DecisionsTests` 新增的案例通過，失敗案例比對檔案內容未變。
- [x] 1.6 實作 `verify`，滿足 Decisions match the code：決定為要而沒有程式、決定為不要卻有程式，都以 5 結束，註解中的文字不算；驗證：`DecisionsTests` 以三個小型 Swift 檔案測試通過。

## 2. 專案資訊

- [x] 2.1 實作 `project-info`，滿足 Project information comes from Xcode：輸出 Bundle ID、版本、組建編號、平台、產品名稱的 JSON，scheme 有兩個以上時列出並以 3 結束，缺值時以 4 結束；驗證：`ProjectInfoTests` 以存好的 build settings 輸出測試，並對一個暫存專案實跑一次。

## 3. 範本

- [x] 3.1 依「登入時開啟的範本以系統狀態為準」建立範本兩個 Swift 檔與 README，滿足 Launch at login is off until the user turns it on、Launch at login reflects the system state、Launch at login handles approval and location；驗證：逐條對照三項需求審查內容，README 列出手動檢查步驟。
- [x] 3.2 依「範本骨架使用 XcodeGen」建立專案骨架範本與 `new-project`，三種平台選擇都能產生專案，版本從 `0.1.0` 開始，已有同名檔案或缺少 `xcodegen` 時不寫任何檔案；驗證：`NewProjectTests` 產生三個專案並各建置支援的平台，沒有 `xcodegen` 時明確標示略過而不是通過。
- [x] 3.3 建立 `TemplatesTests`，檢查 Template layout、Templates are safe to publish、Templates compile；驗證：現有範本通過，且放入缺目錄與含團隊識別碼的測試資料時會失敗。

## 4. Skill 與文件

- [x] 4.1 撰寫 `app-create` 的 SKILL.md，涵蓋 Create a new app project、Existing files are kept、Ask every applicable question、Add the feature that was chosen、Point project instructions to the decisions；description 以「iOS／macOS App」開頭且不超過 500 字元；驗證：在暫存目錄各跑一次新專案與既有專案，比對產生的檔案、決定檔與 `CLAUDE.md`，既有專案的專案檔雜湊不變。
- [x] 4.2 在設計原則文件寫入「app-* 的五條邊界規則」、搬動範圍與拆分條件，並更新外掛 `CLAUDE.md` 的前綴表；驗證：內容審查，且 `check-skill-references.sh` 通過。
- [x] 4.3 同步外掛與市集到下一個次版號，更新兩份 README、CHANGELOG 與技能數；驗證：`claude plugin validate` 通過，兩處版本相同，既有測試與 `swift test` 全部通過。

## 5. 維護者驗收

- [ ] 5.1 [after: 4.1] 維護者在一個 Mac App 中打開「登入時開啟」，登出再登入，再從系統設定關閉後回到 App；驗證：App 在登入後自動開啟，關閉後開關顯示為關。
