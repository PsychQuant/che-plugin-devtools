## Why

維護者的兩個 iOS App 各自寫了一套上傳 TestFlight 的流程，而且踩到相同的問題，例如 Homebrew 的 `rsync` 讓匯出失敗。其他常見錯誤還有組建編號沒有遞增、忘了重新產生 Xcode 專案、上傳到上次留下的檔案。把共通的部分抽成一個 skill，每個 App 就不必再各踩一次。

## What Changes

- 新增 `/harness-devtools:app-testflight`：檢查版本與設定、建立 archive、匯出、上傳 App Store Connect，等到 build 處理完成。
- 平台是參數。iOS 為支援項目；macOS 走同一套流程，但在第一次真的上傳成功之前，標示為「未驗證」。
- `app-tools` 新增 `testflight` 子指令：`preflight`、`export`、`upload`、`status`。
- 執行前檢查 `app-decisions.json`，與 `app-deploy` 相同。

依賴 `add-app-create` 先完成；與 `split-app-deploy` 互不依賴，可以同時進行。

## Capabilities

### New Capabilities

- `app-testflight-upload`: iOS 與 macOS App 上傳 App Store Connect、供 TestFlight 測試的流程。

### Modified Capabilities

(none)

## Impact

- Affected specs: `app-testflight-upload`（新增）
- Affected code:
  - New:
    - plugins/harness-devtools/skills/app-testflight/SKILL.md
    - plugins/harness-devtools/app-tools/Sources/AppTools/AppStoreConnect.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/TestFlight.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/AppStoreConnectTests.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/TestFlightTests.swift
  - Modified:
    - plugins/harness-devtools/app-tools/Sources/app-tools/main.swift
    - plugins/harness-devtools/CLAUDE.md
    - plugins/harness-devtools/README.md
    - plugins/harness-devtools/CHANGELOG.md
    - plugins/harness-devtools/.claude-plugin/plugin.json
    - .claude-plugin/marketplace.json
    - README.md
  - Removed: (none)
