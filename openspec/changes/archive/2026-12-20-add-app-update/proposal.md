## Why

macOS App 更新時需要辨識原安裝位置、保留舊版以便回復，並確認實際下載的安裝程式能啟動。既有外掛、命令列工具與 MCP 發布技能沒有涵蓋這些操作。

## What Changes

- 新增 app-update 技能，提供原位更新、測試、簽章、公證與發布指引。
- 將安裝程式、內含 App 及公開下載檔的檢查整理成分段指引與可重用的本機驗證工具。
- 更新外掛和市集版本至 2.9.0，並同步使用說明。

## Non-Goals

技能本身不會自動安裝、停止程式、送件或發布，也不會改變其他工具的發布流程。

## Capabilities

### New Capabilities

- `macos-app-update` 涵蓋 macOS App 的安全取代與發布驗證。

### Modified Capabilities

無。

## Impact

- Affected specs: macos-app-update
- Affected code:
  - New: `plugins/harness-devtools/skills/app-update/SKILL.md`, `plugins/harness-devtools/skills/app-update/references/distribution.md`, `plugins/harness-devtools/skills/app-update/scripts/verify-app-zip.sh`, `plugins/harness-devtools/scripts/test-app-update.sh`
  - Modified: `plugins/harness-devtools/.claude-plugin/plugin.json`, `.claude-plugin/marketplace.json`, `README.md`, `plugins/harness-devtools/README.md`, `plugins/harness-devtools/CHANGELOG.md`, `plugins/harness-devtools/CLAUDE.md`
