## 1. Pin reader

- [x] 1.1 在 `plugins/harness-devtools/scripts/test-plugin-binary-meta.sh` 加測試（標記 `spec-example: binary-pin-reading / the che-apple-mail-mcp wrapper shape` 與 `spec-example: binary-pin-reading / shapes that stay rc 4`）：`r3harmless` 回 rc 0；`r3outerwrap`、`r3guardswap`、`r3group`、`r3group2`、`r3contline`、`r3printfq`、`r3printfcat`、`r3index`、`r3dot`、`r3laterguard`、`r3nameref`、`r3readq`、`r3tail`、`r3grepo`、`r3emptythen`、`r3two` 回 rc 4，並確認這些 fixture 與 `negmail` 確實不同；`negsingle`、`negsingle2`、`r2braced`、`r2unq` 改為 rc 4。驗證：每個 rc 4 fixture 的拒絕原因由 `mail_block` 對應到預期的那一項。
- [x] 1.2 [after: 1.1] 實作「The che-apple-mail-mcp block is read only verbatim」：`plugin-binary-meta.sh` 的 `MAIL_BLOCK`、`mail_block`、`mail_block_pin`，`mode_pin` 在其他規則之前呼叫；其餘回到 main 的規則（`-n` 的 `else` 一律 rc 4）。驗證：`test-plugin-binary-meta.sh` 全部通過；本機 296 個 wrapper 的結果與第 1 輪相同，只有 che-apple-mail-mcp 的 wrapper 改變。

## 2. 找不到時的訊息

- [x] 2.1 實作「The not-found message names the search root, the depth and MARKETPLACE_SEARCH_ROOT」的修訂：範圍寫成「本身與底下一到三層的 repo」；`plugins/harness-devtools/scripts/test-plugin-update-fences.sh`（標記 `spec-example: marketplace-discovery / abort output of an unlisted plugin`）在 bash 與 zsh 下斷言 `find 的深度 5` 在 stderr，且它與搜尋根路徑不在 stdout。驗證：測試通過。

## 3. 紀錄

- [x] 3.1 `plugins/harness-devtools/CHANGELOG.md` 的 `[Unreleased]` 改寫成這一版。驗證：內容檢查。
