---
name: cli-check-cpu
description: |
  量會持續執行的命令列工具（daemon、watch、serve、背景程式）閒置時用多少 CPU，超過 0.1% 就找原因。
  Use when: CLI 加了常駐模式、計時器或檔案監看；「這個背景程式很耗 CPU」。執行完就結束的指令不適用。cli-deploy 已包含這項檢查。
argument-hint: "[執行檔路徑與子指令]"
allowed-tools: Read, Edit, Bash, Grep, Glob, AskUserQuestion
---

# CLI Check CPU — 常駐模式閒置時的用量

標準與理由在 `${CLAUDE_PLUGIN_ROOT}/docs/idle-cpu.md`。先讀它，門檻與修法只寫在那裡。

## 1. 列出會持續執行的模式

從 `--help` 與原始碼找出不會自己結束的子指令，以及由 launchd 啟動的程式。**一個都沒有，就回報「沒有常駐模式，不必量」，結束。**

## 2. 量

```bash
xcrun swift "${CLAUDE_PLUGIN_ROOT:?}/scripts/check-cpu.swift" --run -- <執行檔> <子指令> [參數…]
echo "exit: $?"
```

- 這會真的啟動它。先讀原始碼，看它一啟動會不會改檔案、送出資料或影響別的程式；會的話，用測試用的設定，沒有辦法時先問。
- 監看檔案的，指到大小接近實際使用的資料夾。
- 已經由 launchd 執行的，用 `--pid <pid>`，不要再開第二份。
- 每隔一段時間才醒來的，`--seconds` 給間隔的兩倍以上。

| 結束碼 | 意思 | 做什麼 |
|---|---|---|
| 0 | 在門檻內 | 回報那一行 |
| 1 | 超過 | 照 `docs/idle-cpu.md`〈沒過時怎麼找原因〉找原因，修正後用同一個指令再量，回報前後兩行 |
| 2 | **沒有量到**，不是通過 | 照印出的原因處理後重量；處理不了就回報沒量到 |

每個常駐模式各量一次，可以同時量。不要為了通過而調高 `--limit`。
