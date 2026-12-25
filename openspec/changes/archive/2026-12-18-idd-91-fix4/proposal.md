## Summary

把 #91 的 branch 收窄成只有 Phase 0.1 的 abort 訊息：pin reader 的例外撤掉，規格移除 `binary-pin-reading`。

## Motivation

維護者決定（issuecomment-7834732386）不再讓 pin reader 多認一種 shell 寫法：四輪 verify 每一輪都找到它讀錯的新寫法。che-apple-mail-mcp 的 wrapper 改成 reader 已經認得的形狀（PsychQuant/che-apple-mail-mcp#818）。深度改動由 #90 處理，已合併。

## Proposed Solution

- `plugin-binary-meta.sh` 與它的測試還原成 `main` 的內容。
- 移除 `binary-pin-reading` 的 requirement。
- `marketplace-discovery` 的 requirement 不變。

## Non-Goals (optional)

- 不改 che-apple-mail-mcp 的 wrapper（#818）。
- 不改 `resolve-marketplace.sh`（#90）。

## Impact

- Affected specs: `binary-pin-reading`（移除）
- Affected code: `plugins/harness-devtools/scripts/plugin-binary-meta.sh`、`plugins/harness-devtools/scripts/test-plugin-binary-meta.sh`、`plugins/harness-devtools/CHANGELOG.md`、`README.md`
