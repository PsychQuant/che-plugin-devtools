---
name: app-check-cpu
description: |
  量 macOS App 沒有人操作時用多少 CPU，超過 0.1% 就找原因。適用選單列 App、背景更新、定期重新整理。
  Use when: Mac App 加了計時器、輪詢或動畫；「這個 App 很耗電」「放著也在用 CPU」。app-deploy 已包含這項檢查。iOS App 改用 Xcode 的 Energy 量測，不適用。
argument-hint: "[App 名稱或路徑]"
allowed-tools: Read, Edit, Bash, Grep, Glob, AskUserQuestion
---

# App Check CPU — 沒有人操作時的用量

標準與理由在 `${CLAUDE_PLUGIN_ROOT}/docs/idle-cpu.md`。先讀它，門檻與修法只寫在那裡。

## 1. 準備好要量的 App

- 同一個 App 已經在執行時，先看它是不是要量的那一版：`ps -o comm= -p <pid>` 印出它的位置。不是的話，**先問使用者能不能結束它**。兩份同時開會共用設定與資料。
- 沒有在執行時，用 `open -g <App 路徑>` 在背景開啟。會讀寫使用者的資料或連到網路的 App，先說明再開。
- 量的時候關閉它的視窗，不要操作它。選單列 App 收起選單；面板打開時的用量另外量，分開回報。

## 2. 量

```bash
xcrun swift "${CLAUDE_PLUGIN_ROOT:?}/scripts/check-cpu.swift" --pid <pid>
echo "exit: $?"
```

量 60 秒。定期更新的 App，`--seconds` 給間隔的兩倍以上。

| 結束碼 | 意思 | 做什麼 |
|---|---|---|
| 0 | 在門檻內 | 回報那一行 |
| 1 | 超過 | 照 `docs/idle-cpu.md`〈沒過時怎麼找原因〉找原因。App 另外看：視窗關閉後動畫與計時器有沒有停、面板關著時還有沒有在更新 |
| 2 | **沒有量到**，不是通過 | 照印出的原因處理後重量；處理不了就回報沒量到 |

定期更新是 App 的功能而因此超過時，說出更新的間隔與用量，由使用者決定要不要拉長間隔。你開啟的 App，量完結束它。
