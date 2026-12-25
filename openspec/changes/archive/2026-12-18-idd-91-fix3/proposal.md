## Problem

第 3 輪 verify（這次 run 的第 1 輪）找到 `idd-91-fix2` 的封閉樣板仍有缺口：前一次讀取的行尾（`|| `、`&`、尾接命令）、外層的 `-f` 換成其他檔案、包住整段的群組、`printf "-v"`、拼接名稱、索引寫入、`&&` 後的 `.`、樣板之後的條件式寫入、`grep -o`、空的 then；abort 的範圍漏了搜尋根本身。

## Root Cause

樣板只檢查幾行之間的關係，每一行本身與樣板之外的內容仍由寬鬆的形狀規則判讀。

## Proposed Solution

- 這個 `else` 只在 che-apple-mail-mcp 那一段逐字相同（空白正規化）時讀：在頂層、前一行不延續到它、之前沒有 reader 追蹤不到的區塊開頭、檔案中只有一段；pin 的名稱在這段以外只以 `$VAR`／`${VAR…}` 出現；沒有 `eval`、`source`、`.` 命令、nameref；`printf -v` 與 `read` 的目標都是單純名稱。
- abort 的範圍寫成「搜尋根本身與底下一到三層的 repo」，測試斷言 `find 的深度 5` 與搜尋根路徑只在 stderr。

## Non-Goals (optional)

- 不改其他既有形狀（mailshape、pdfshape、che-keychain）的判讀；它們沿用的寬鬆規則另開 issue。
- 不改 #90 的搜尋。

## Success Criteria

逐字的 che-apple-mail-mcp 那一段（以及只多了對其他名稱的 `printf -v`、`read`、`unset`）回 rc 0；第 3 輪列出的每一種變體回 rc 4；本機 296 個 wrapper 只有 che-apple-mail-mcp 的 wrapper 改變。

## Impact

- Affected code: `plugins/harness-devtools/scripts/plugin-binary-meta.sh`、`plugins/harness-devtools/scripts/test-plugin-binary-meta.sh`、`plugins/harness-devtools/skills/plugin-update/SKILL.md`、`plugins/harness-devtools/scripts/test-plugin-update-fences.sh`、`plugins/harness-devtools/CHANGELOG.md`
