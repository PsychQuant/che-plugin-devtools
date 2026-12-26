## Why

每個開著的 session 都會各自啟動一份 MCP Server。一份閒置時用 0.7% 的核心沒有人會發現，780 份加起來是 5.3 顆核心。目前沒有任何 skill 會量這件事，`mcp-new-app` 還在用會輪詢的舊版 SDK 建立新專案（#119）。

## What Changes

- 新增一支量閒置 CPU 的程式。門檻：MCP Server 是一顆核心的 0.01%，其他是 0.1%。
- 建立、更新、測試、發布的 skill 都會執行它；發布時沒過就停下。
- 新增三個單獨檢查用的 skill：`mcp-check-cpu`、`cli-check-cpu`、`app-check-cpu`。
- 範本不寫依賴的版本。建立專案時先讀 SDK 的官方 README，再查版本。

## Non-Goals

- 不替 plugin 本身做檢查：plugin 沒有自己的程序，它帶的 server 與 CLI 各自在發布時量。
- iOS App 不能用這個方法在 Mac 上量。

## Capabilities

### New Capabilities

- `idle-processor-use`: 閒置的程式可以用多少 CPU、怎麼量、發布時怎麼處理結果。
- `project-templates`: 建立新專案的 skill 可以自己寫什麼、哪些要現查。

### Modified Capabilities

(none)

## Impact

- Affected specs: `idle-processor-use`, `project-templates` (both new)
- Affected code:
  - New:
    - plugins/harness-devtools/scripts/check-cpu.swift
    - plugins/harness-devtools/scripts/test-check-cpu.sh
    - plugins/harness-devtools/scripts/test-mcp-new-app-template.sh
    - plugins/harness-devtools/docs/idle-cpu.md
    - plugins/harness-devtools/skills/mcp-check-cpu/SKILL.md
    - plugins/harness-devtools/skills/cli-check-cpu/SKILL.md
    - plugins/harness-devtools/skills/app-check-cpu/SKILL.md
  - Modified:
    - plugins/harness-devtools/scripts/one-release.sh
    - plugins/harness-devtools/scripts/test-one-release.sh
    - plugins/harness-devtools/skills/mcp-new-app/SKILL.md
    - plugins/harness-devtools/skills/mcp-update/SKILL.md
    - plugins/harness-devtools/skills/mcp-test/SKILL.md
    - plugins/harness-devtools/skills/mcp-deploy/SKILL.md
    - plugins/harness-devtools/skills/cli-new-app/SKILL.md
    - plugins/harness-devtools/skills/cli-deploy/SKILL.md
    - plugins/harness-devtools/skills/app-deploy/SKILL.md
  - Removed: (none)
