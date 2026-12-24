## Why

`app-update` 同時負責兩件事：把已安裝的 App 換成新版，以及簽章、公證、發布給別人下載。這是兩個不同的結果，合在一起不容易拆分，發布的步驟也只有文字說明，沒有可重用的程式。che-vpn 已在 2026-12-18 用真的憑證跑通含 `.app` 的簽章與公證流程，現在有實際驗證過的步驟可以沿用。

## What Changes

- 新增 `/harness-devtools:app-deploy`：把 macOS App 簽章、公證、附上票證、打包成 ZIP，發布到 GitHub Release，再下載回來核對。
- `app-update` 縮小為只管安裝與更新；發布的說明移到 `app-deploy`。
- `app-tools` 新增 `sign`、`notarize`、`verify-zip` 三個子指令。
- **BREAKING**：移除 `verify-app-zip.sh`，由 `app-tools verify-zip` 取代，行為相同，不再內嵌 Python。
- `app-deploy` 執行前檢查 `app-decisions.json`，未決定的題目先問，決定與程式不一致時停下。

依賴 `add-app-create` 先完成。

## Capabilities

### New Capabilities

- `app-direct-distribution`: macOS App 在 App Store 以外的簽章、公證、打包、發布與下載核對。

### Modified Capabilities

- `macos-app-update`: 移除公開發布與發行檔驗證的要求，只保留安裝與更新。

## Impact

- Affected specs: `app-direct-distribution`（新增）、`macos-app-update`（修改）
- Affected code:
  - New:
    - plugins/harness-devtools/skills/app-deploy/SKILL.md
    - plugins/harness-devtools/skills/app-deploy/references/distribution.md
    - plugins/harness-devtools/app-tools/Sources/AppTools/Signing.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/Notarization.swift
    - plugins/harness-devtools/app-tools/Sources/AppTools/ZipVerification.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/SigningTests.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/NotarizationTests.swift
    - plugins/harness-devtools/app-tools/Tests/AppToolsTests/ZipVerificationTests.swift
  - Modified:
    - plugins/harness-devtools/app-tools/Sources/app-tools/main.swift
    - plugins/harness-devtools/skills/app-update/SKILL.md
    - plugins/harness-devtools/CLAUDE.md
    - plugins/harness-devtools/README.md
    - plugins/harness-devtools/CHANGELOG.md
    - plugins/harness-devtools/.claude-plugin/plugin.json
    - .claude-plugin/marketplace.json
    - README.md
  - Removed:
    - plugins/harness-devtools/skills/app-update/references/distribution.md
    - plugins/harness-devtools/skills/app-update/scripts/verify-app-zip.sh
    - plugins/harness-devtools/scripts/test-app-update.sh
