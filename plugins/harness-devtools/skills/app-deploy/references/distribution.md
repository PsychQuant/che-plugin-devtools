# 發行與下載驗證

## 簽章與票證

- 直接發布 App 或自製安裝 App 用 Developer ID Application；PKG 另需 Developer ID Installer。先檢查憑證種類與到期日。
- 不要用遞迴簽署（`codesign --deep --sign`）。它會用同一份權限設定覆蓋每一層。
- 票證附在 App、DMG 或 PKG 上，ZIP 只是傳輸用的容器。所以順序是：公證、附票證、**重新**打包，發布重新打包的那一份。`app-tools notarize` 就是這樣做。
- 獨立的執行檔不能附票證，使用者第一次執行時由 macOS 向 Apple 查詢。剛通過的幾分鐘內可能查不到，`notarize` 會每 30 秒再查一次，最多十分鐘。
- 簽章之後改了任何內容，就從被改的那一層重新簽章與公證。
- 要讓安裝程式和裡面的 App 各有票證時，跑兩次 `notarize`：先公證裡面的 App，把附好票證的 App 放進安裝程式，再簽署並公證外層。

參考 Apple 的[程式碼簽署說明](https://developer.apple.com/library/archive/documentation/Security/Conceptual/CodeSigningGuide/Procedures/Procedures.html)及[公證流程](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)。

## 檢查 ZIP，不啟動下載內容

`app-tools verify-zip` 先核對 SHA-256 與 ZIP 的目錄紀錄，通過後才解壓縮到私有的暫存資料夾，再核對識別碼、版本、團隊、簽章、票證與 Gatekeeper。它不啟動也不安裝下載的內容。

**預期值要來自本機的建置或可信的發行紀錄。** 只採信同一個下載來源自己寫的雜湊與團隊，等於沒有核對。

安裝程式裡還有另一個 App 時，加上內層的三個值：

```bash
app_tools verify-zip --zip <ZIP> --sha256 <值> --team <團隊> --bundle-id <安裝程式的識別碼> --version <版本> \
  --nested "Contents/Helpers/Example.app" --nested-bundle-id <App 的識別碼> --nested-version <App 的版本>
```

## 工具不支援的內容

只接受一個頂層 App、沒有符號連結的一般 ZIP。含 framework 的 App 通常有符號連結；發行檔也可能另外放執行檔。遇到時不要把它寫成已驗證或損毀，改為：

1. 核對 SHA-256，再用 `zipinfo -1` 看檔名，確認沒有 `..` 或以 `/` 開頭的路徑。
2. 解壓縮到新的空資料夾，對每個 App 執行下面的檢查。
3. 獨立的執行檔用 `codesign --verify --strict --check-notarization -R '=notarized' <檔案>`，需要網路。

```bash
codesign --verify --all-architectures --deep --strict <App>
codesign --display --verbose=4 <App>          # 核對 Identifier、TeamIdentifier、Developer ID Application
xcrun stapler validate <App>
spctl --assess --type execute --verbose <App>
```

## 不是 ZIP 的產物

`verify-zip` 不適用，回報時要寫明，並列出每一項的結果。先核對 SHA-256，再執行下表。

| 產物 | 檢查 |
|---|---|
| DMG | `codesign --verify --strict <檔案>`、`xcrun stapler validate <檔案>`、`spctl --assess --type open --context context:primary-signature --verbose <檔案>` |
| PKG | `pkgutil --check-signature <檔案>`、`xcrun stapler validate <檔案>`、`spctl --assess --type install --verbose <檔案>` |

這些指令只證明檔案有效，不證明是誰簽的：

- DMG 用 `codesign -dv --verbose=4 <檔案>`、PKG 用 `pkgutil --check-signature <檔案>` 的輸出核對團隊識別碼。
- 裡面的 App 也要核對識別碼、版本與簽章。DMG 用 `hdiutil attach -readonly -nobrowse` 掛載，PKG 用 `pkgutil --expand-full` 展開到暫存資料夾，再執行上一節的指令。

## 公開之前

- 發行檔不含本機路徑、測試資料、金鑰或完整的公證紀錄。
- 標籤、原始碼的版本與測試過的內容要一致。標籤已指向別的內容時停止，不移動它。
- 已發布的版本與雜湊不更換檔案。要改內容就用新的版本。
- 草稿的暫時網址不放進 README。
