## Why

每個 Mac App 都要決定要不要提供「登入時開啟」，但現在沒有任何一步會問，決定也沒有地方記。檢查維護者現有的 11 個能在 Mac 上執行的專案，只有 3 個有這個功能，其餘 8 個看不出是決定不要，還是沒想過。有這個功能的 3 個裡，1 個自己另存開關狀態，會和系統設定不一致。

這份提案也替整個 `app-*` 系列定下邊界，讓它以後容易拆分。後續的 `split-app-deploy` 與 `add-app-testflight` 兩份提案都依賴這裡建立的決定檔與共用程式。

## What Changes

- 新增 `/harness-devtools:app-create`：建立 iOS／macOS App 專案，並逐題詢問建立時必須決定的事。對既有專案執行時，只補問還沒決定的題目，不改專案骨架。
- 新增每個 App 一份的決定檔 `app-decisions.json`，放在該 App 的專案檔旁邊，隨 git 保存。
- 新增題目目錄，第一版有兩題：`launch_at_login`（登入時開啟，只問 macOS）與 `distribution`（發布到哪裡）。
- 新增範本：App 專案骨架，以及「登入時開啟」的程式與設定頁開關。
- 新增 Swift package `app-tools`，提供 `app-*` 共用的指令；這份提案加入讀寫決定檔、讀取 Xcode 專案資訊與產生新專案。
- 在設計原則文件寫下 `app-*` 的五條邊界規則與拆分條件。

## Capabilities

### New Capabilities

- `app-decisions`: 每個 App 的決定檔格式、題目目錄、讀寫與檢查規則。
- `app-templates`: 外掛提供的 App 範本，包含登入時開啟的行為要求。
- `app-creation`: `app-create` 建立新專案與補問既有專案的流程。

### Modified Capabilities

(none)

## Impact

- Affected specs: `app-decisions`、`app-templates`、`app-creation`（皆為新增）
- Affected code:
  - New:
    - plugins/harness-devtools/skills/app-create/SKILL.md
    - plugins/harness-devtools/app-tools/Package.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/Decisions.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/ProjectInfo.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/NewProject.swift
    - plugins/harness-devtools/app-tools/Sources/app-tools/main.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/DecisionsTests.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/ProjectInfoTests.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/NewProjectTests.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/TemplatesTests.swift
    - plugins/harness-devtools/templates/app/question-catalog.json
    - plugins/harness-devtools/templates/app/project/README.md
    - plugins/harness-devtools/templates/app/project/project.yml.template
    - plugins/harness-devtools/templates/app/project/App.swift.template
    - plugins/harness-devtools/templates/app/project/ContentView.swift.template
    - plugins/harness-devtools/templates/app/project/SettingsScene.swift.template
    - plugins/harness-devtools/app-tools/Sources/AppTools/Command.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/Catalog.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/AppRoot.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/SwiftSources.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/Tool.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/Support.swift
    - plugins/harness-devtools/templates/app/launch-at-login/README.md
    - plugins/harness-devtools/templates/app/launch-at-login/LoginItem.swift
    - plugins/harness-devtools/templates/app/launch-at-login/LaunchAtLoginToggle.swift
  - Modified:
    - plugins/harness-devtools/docs/design-principles.md
    - plugins/harness-devtools/CLAUDE.md
    - plugins/harness-devtools/README.md
    - plugins/harness-devtools/CHANGELOG.md
    - plugins/harness-devtools/.claude-plugin/plugin.json
    - .claude-plugin/marketplace.json
    - README.md
  - Removed: (none)
