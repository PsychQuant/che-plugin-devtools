## Problem

`/harness-devtools:plugin-update` 對 che-apple-mail-mcp 有兩處讀不到（#91）：plugin 不在任何已註冊 marketplace 時，abort 沒有說它在哪裡、多深的範圍找過，`MARKETPLACE_SEARCH_ROOT` 這個繞法無從得知；wrapper 先寫 `DESIRED_VERSION=""`、讀 `binary_version`、在 `if [[ -n "$DESIRED_VERSION" ]] … else` 裡退回讀 `version`，pin reader 回 rc 4，Case E 不提議 bump。

## Root Cause

abort 只列出找過的 marketplace 名稱。pin reader 只接受它認得的區塊裡的寫入，`-n` 測試的 `else` 不在其中。第 1、2 輪 verify 也證明，把這個 `else` 當成一般規則接受時，reader 看不到的寫入（`+=`、`printf -v`）與條件（同一行的 `else if`、前綴、外層的 `-f`）會讓它回錯的 pin、rc 0。

## Proposed Solution

- Phase 0.1 的 abort 印出搜尋根目錄、範圍（根目錄底下一到三層的 repo，find 深度 5，與 #90 的 `_marketplace_manifests` 一致）與設定 `MARKETPLACE_SEARCH_ROOT` 的方法。
- pin reader 只在一個封閉樣板裡讀這個 `else`：che-apple-mail-mcp wrapper 的逐字形狀。其他形狀一律 rc 4。

## Non-Goals (optional)

- 搜尋深度：PR #90（#85）已改為深度 5，這裡不動 `_marketplace_manifests`。
- 不讓 reader 模擬 shell 控制流程，也不處理 grep 與 JSON 對冒號前空白的既有落差（#93）。
- 不升版號。

## Success Criteria

che-apple-mail-mcp 的 wrapper 讀得出 pin（rc 0）；第 1、2 輪 verify 列出的每一種變體都回 rc 4；abort 在 bash 與 zsh 下都以結束碼 1 把三段資訊寫到 stderr。

## Impact

- Affected code: `plugins/harness-devtools/scripts/plugin-binary-meta.sh`、`plugins/harness-devtools/skills/plugin-update/SKILL.md`、`plugins/harness-devtools/scripts/test-plugin-binary-meta.sh`、`plugins/harness-devtools/scripts/test-plugin-update-fences.sh`、`plugins/harness-devtools/CHANGELOG.md`
