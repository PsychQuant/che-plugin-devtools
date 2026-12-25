# App 專案骨架

一個 SwiftUI App 的起始檔案，以 [XcodeGen](https://github.com/yonaskolb/XcodeGen) 的 `project.yml` 產生 Xcode 專案。支援 iOS 17 以上、macOS 14 以上，或同一個 target 兩者都支援。

## 什麼時候用

建立新的 App。資料夾裡已經有 `project.yml` 或 `.xcodeproj` 時不要用。

## 複製哪些檔案

不要手動複製。`/harness-devtools:app-create` 會以 `app-tools new-project` 代換名稱並產生專案；已有同名檔案時停下，不覆寫。需要先安裝 XcodeGen：`brew install xcodegen`。

| 範本 | 產生的檔案 |
|---|---|
| `project.yml.template` | `project.yml` |
| `App.swift.template` | `<名稱>/<名稱>App.swift` |
| `ContentView.swift.template` | `<名稱>/ContentView.swift` |
| `SettingsScene.swift.template` | 決定提供「登入時開啟」時，放進 `<名稱>App.swift` 的設定視窗 |

## 可以改什麼

產生之後全部都是 App 自己的檔案。改了 `project.yml` 要重新執行 `xcodegen generate`。版本從 `0.1.0`、build 從 `1` 開始，都寫在 `project.yml`。

範本沒有設定開發團隊與 App 圖示，也沒有替出口合規問題作答，這些要由開發者決定。

## 怎麼檢查

用 Xcode 對每個支援的平台各建置一次。`app-tools` 的 `NewProjectTests` 會對三種平台選擇做同樣的事。
