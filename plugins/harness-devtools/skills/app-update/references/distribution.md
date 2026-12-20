# 發行與下載驗證

## 先確認交付形式

- 優先沿用專案可重現的建置和發行指令。保留已發布的版本和 SHA-256，變更內容時使用新版本。不要把私密金鑰、帳號、鑰匙圈內容或完整公證紀錄放進版本庫或發行檔。
- 直接發布 App 或自製安裝 App 時使用 Developer ID Application。若採用 PKG，另需 Developer ID Installer。檢查憑證種類及到期狀態，別把兩者混用。
- 在乾淨目錄建置並測試公開的原始碼。確認 App 的版本、組建編號、支援的 macOS 和架構。檢查壓縮檔內容不含本機路徑或測試用資料。

## 由內而外簽署

1. 先簽署內含程式，再簽外層，使用強化執行環境及安全時間戳記。內含 App 可放在安裝程式的 `Contents/Helpers`。不要用遞迴簽署取代各層自己的簽章設定。
2. 若需確保安裝後的 App 和安裝程式都各自附有票證，可先公證內含 App、附上並驗證票證，封裝後再簽署與公證外層。沿用既有可驗證兩層票證的流程也可以。ZIP 是傳輸用的容器，票證附在支援的 App、DMG 或 PKG 上。
3. 用鑰匙圈設定檔交給 notarytool。保存每次提交的識別碼與檔案雜湊。遇到中斷，先查原送件狀態並接續等待。若無法判斷是否送達，先釐清，避免重複送件。
4. 確認 Apple 結果為 Accepted，讀取公證紀錄、處理問題項目，核對送件檔案雜湊。對核准的 App 執行 stapler staple 與 validate。簽章後若修改程式內容，從受影響的那一層重新簽章與公證。
5. 重新封裝最終 ZIP，從 ZIP 另行解壓縮，檢查檔案模式與票證可讀性。確認簽章及 Gatekeeper 驗證成功，再計算要公開的校驗值。

參考 Apple 的[程式碼簽署說明](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/Procedures/Procedures.html)及[公證流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。

## 檢查 ZIP，不啟動下載內容

使用本技能附帶的 [verify-app-zip.sh](../scripts/verify-app-zip.sh)。在 macOS 上需有 Xcode 命令列工具及 syspolicy_check。從已驗證的本機建置或可信發行資料取得預期值，避免只採信同一下載來源自報的雜湊與開發者身分。

```bash
verify="${CLAUDE_PLUGIN_ROOT}/skills/app-update/scripts/verify-app-zip.sh"
# 單一 App
/bin/bash "$verify" "$zip" "$sha256" "$team" "$appID" "$version"
# 安裝程式內含 App，最後三個參數為內層相對路徑、識別碼及版本
/bin/bash "$verify" "$zip" "$sha256" "$team" "$installerID" "$version" \
    "Contents/Helpers/Example.app" "$appID" "$version"
```

這支工具支援只有一個頂層 App、沒有符號連結的 ZIP。若封裝包含帶符號連結的 framework、其他頂層檔案、不同簽章團隊或其他發行格式，請改用專案對應的驗證流程，保留原有的簽章與隔離屬性。不要把工具不支援的格式判定為已驗證或損毀。

## 公開發布

- 核對合併結果、原始碼版本、版本標籤與測試所用內容一致。標籤已指向不同內容時停止，保留既有標籤。
- 先以發行草稿上傳 ZIP 和 SHA-256 校驗檔。把草稿檔案下載回來逐一比對。正式下載連結要使用正式標籤，草稿的暫時網址不放進 README。
- 若已授權更新這台 Mac，先用相同的最終 ZIP 實際安裝，驗證舊版有備份、設定保留、實際執行路徑與版本正確，且沒有重複程序。
- 發布後從使用者能存取的連結重新下載，核對 ZIP、校驗檔、簽章、票證、版本與原始碼。公開專案可用未登入的下載方式驗證。檢查最新版指向正確發行頁。任何一項失敗都要留存結果並說明，避免重複發布。
