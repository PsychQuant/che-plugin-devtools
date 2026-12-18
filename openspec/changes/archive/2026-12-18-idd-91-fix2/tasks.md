## 1. 找不到時的訊息

- [x] 1.1 實作「The not-found message names the search root, the depth and MARKETPLACE_SEARCH_ROOT」並加測試（標記 `spec-example: marketplace-discovery / abort output of an unlisted plugin`）：`plugins/harness-devtools/skills/plugin-update/SKILL.md` Phase 0.1 的 abort 印出搜尋根目錄、`底下一到三層的 repo` 與 `MARKETPLACE_SEARCH_ROOT`；`plugins/harness-devtools/scripts/test-plugin-update-fences.sh` 在 bash 與 zsh 下斷言結束碼 1、三段在 stderr、stdout 沒有。驗證：修改前跑測試失敗，修改後通過。

## 2. Pin reader

- [x] 2.1 在 `plugins/harness-devtools/scripts/test-plugin-binary-meta.sh` 加測試（標記 `spec-example: binary-pin-reading / the che-apple-mail-mcp wrapper shape` 與 `spec-example: binary-pin-reading / shapes that stay rc 4`），涵蓋兩張表的每一列。驗證：修改前跑，rc 4 那張表裡第 2 輪的八種變體失敗。
- [x] 2.2 [after: 2.1] 實作「The else of a non-empty test is read only in one closed template」：`plugin-binary-meta.sh` 的 `neg_template_ok` 與 `OTHER_WRITE`，`block_stacks` 的 `if`／`else` frame 帶上行號。驗證：2.1 通過；`test-plugin-binary-meta.sh` 全部通過；本機 296 個 wrapper 新舊比對只有 che-apple-mail-mcp 的 wrapper 改變（rc 4 → rc 0）。

## 3. 紀錄

- [x] 3.1 `plugins/harness-devtools/CHANGELOG.md` 的 `[Unreleased]` 記錄兩項修正（#91），不改版號。驗證：內容檢查。
