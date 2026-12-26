---
name: mcp-check-cpu
description: |
  量 MCP Server 閒置時用多少 CPU，超過 0.01% 就找原因。每個 session 各開一份 server，用量會累積。
  Use when: 在 MCP Server 裡加計時器、輪詢、背景工作或檔案監看時；「MCP 很耗 CPU」「電腦很卡，開了很多 MCP」。
  mcp-new-app、mcp-update、mcp-test、mcp-deploy 已包含這項檢查，不必另外叫。CLI 用 cli-check-cpu，App 用 app-check-cpu。
argument-hint: "[執行檔路徑或 server 名稱]"
allowed-tools: Read, Edit, Bash, Grep, Glob, AskUserQuestion
---

# MCP Check CPU — 閒置時的用量

標準與理由在 `${CLAUDE_PLUGIN_ROOT}/docs/idle-cpu.md`。先讀它，門檻與修法只寫在那裡。

## 1. 量

```bash
xcrun swift "${CLAUDE_PLUGIN_ROOT:?}/scripts/check-cpu.swift" --mcp -- <執行檔> [參數…]
echo "exit: $?"
```

它啟動 server、完成 `initialize` 與 `tools/list`，之後不送任何東西，量 60 秒。可以同時量好幾個。

- Python、TypeScript 的 server 照平常啟動它的指令寫，例如 `-- node dist/index.js`。
- 啟動 server 會照平常的方式讀使用者的資料；它不會呼叫任何工具。需要憑證才啟動的 server，用測試用的憑證，不要把真的寫進指令。
- 已經在執行的 server 用 `--pid <pid> --limit 0.01`。那時的用量包含 session 正在叫它做的事，只能當參考。

| 結束碼 | 意思 | 做什麼 |
|---|---|---|
| 0 | 在門檻內 | 回報那一行 |
| 1 | 超過 | 做步驟 2 |
| 2 | **沒有量到**，不是通過 | 照印出的原因處理後重量；處理不了就回報沒量到 |

## 2. 找原因並修正

1. 照 `docs/idle-cpu.md`〈沒過時怎麼找原因〉找。原因在 SDK 時改用 `/harness-devtools:mcp-update`。
2. 說出原因與改法。改了會影響使用者看得到的行為時先問。
3. 改完用同一個指令再量一次，回報前後兩行。

不要為了通過而調高 `--limit`，也不要縮短 `--seconds`。
