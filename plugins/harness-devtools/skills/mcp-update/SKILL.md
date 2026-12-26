---
name: mcp-update
description: |
  把既有的 MCP Server 專案升到最新版，只升版、不加功能：MCP protocol、SDK（例如 swift-sdk）與其他依賴。在分支上改好、跑過測試、開 PR 為止；合併與發布另外問使用者。版本一律現查官方來源。
  Use when: 「更新 MCP」「mcp-update」「protocol 要最新」「swift-sdk 出新版了」「這個 MCP 用的是舊版 SDK」；改 MCP Server 時發現它的 SDK 或 protocol 落後；MCP Server 閒著卻一直用 CPU。
  防止的失敗：protocol 出了新版而 server 停在舊版；SDK 的缺陷早就修好，自己的 server 還帶著它。
  要加功能或改善結構用 mcp-upgrade；裝新版 binary 用 mcp-install；發布用 mcp-deploy。
argument-hint: "[project-path]"
allowed-tools: Read, Write, Edit, Bash, Grep, Glob, WebFetch, AskUserQuestion, TaskCreate, TaskUpdate, mcp__plugin_livedocs_livedocs__latest_version, mcp__plugin_livedocs_livedocs__fetch_docs
---

# MCP Update — 把 MCP Server 升到最新版

只升版，不加功能，不順手整理程式。結果對不對由測試判斷，所以 Claude 可以自己啟動。

## 做到哪裡、哪裡要問

| 動作 | |
|---|---|
| 查版本、在分支上改、建置、測試、量測 | 直接做 |
| 推到分支、開 PR | 照使用者自己的規則；沒有規則就先問 |
| 新版提高了最低系統或語言版本 | **先問**：舊系統的使用者之後裝不了新版 |
| 舊版 protocol 的 client 會連不上 | **先問** |
| 合併、發布、安裝 | **先問**，這個 skill 不做 |

## Step 0: Bootstrap Stage Task List（強制）

```
TaskCreate(name="read_versions", description="Phase 1: 專案現在的 SDK、依賴、protocol、最低系統；SDK 是不是由共用套件提供")
TaskCreate(name="latest_versions", description="Phase 1–2: 現查 SDK release 與 protocol current 版本")
TaskCreate(name="check_other_work", description="Phase 3: 有沒有別的 session、分支或 issue 在做同一件事")
TaskCreate(name="update_and_test", description="Phase 3: 基準測試 → 分支上升版 → 照升級指南改名 → 建置與全部測試")
TaskCreate(name="run_the_server", description="Phase 4: 啟動真的 server 檢查 protocol、閒置、結束")
TaskCreate(name="report", description="Phase 5: 版本前後、行為變更、沒測的、要使用者決定的")
```

## Phase 1: 現在的版本與最新的版本

**先用 livedocs 讀 SDK 的官方 README，再查版本。** 套件會改名：舊名稱仍然查得到「最新版」，但那條線已經不再加新功能。README 的位置在 `mcp-new-app` 的 Phase 0.5。版本用 livedocs 的 `latest_version`；沒有 livedocs、或是 Swift 套件時用下表的指令。

| 語言 | 現在的 | 最新的 |
|---|---|---|
| Swift | `Package.swift` 的要求與 `Package.resolved` 的實際版本 | `gh release list --repo modelcontextprotocol/swift-sdk -L 5` |
| Python | `pyproject.toml` | `pip index versions mcp` |
| TypeScript | `package.json` | `npm view <README 寫的套件> version` |

其他依賴用同樣的方法查。不在這裡寫版本號，寫了就會過期。

`from: "0.x"` 這種要求不會自動選到 1.0，所以「套件管理員說沒有更新」不代表已經最新。

**SDK 由共用套件提供時，先升共用套件。** 專案透過另一個套件拿到 SDK，而那個套件鎖在舊版時，只改專案會解不出版本。

## Phase 2: Protocol 版本

SDK 套件版本和 MCP protocol 版本要分開查。這一步查的是 **MCP protocol 版本**——兩者是不同的東西，升一個不保證升另一個：

```
SDK 版本        swift-sdk 0.12.0 / @modelcontextprotocol/sdk 1.x   ← 函式庫
protocol 版本   YYYY-MM-DD                                          ← spec 本身
```

### Step 1: 查官方 current 版本

**絕不把版本號寫進本 skill。** protocol 版本每隔數月就換一次，寫死等於埋一個保證過期的事實。每次執行都現查：

```bash
# 首選：llms.txt 的 versioning 頁（權威且穩定）
curl -fsSL https://modelcontextprotocol.io/llms.txt \
  | grep -oE 'docs/[0-9]{4}-[0-9]{2}-[0-9]{2}/' | head -1 | tr -d 'docs/'
```

或用 `livedocs:look-up` / WebFetch 讀 `modelcontextprotocol.io/docs/<ver>/learn/versioning.md`，該頁明文寫「The **current** protocol version is ...」。

同頁也列出版本規則：格式 `YYYY-MM-DD`，**只在 backwards-incompatible 變更時才遞增**。所以兩個版本之間的距離不是「幾個月」，是「幾次 breaking change」。

**要算「落後幾代」就需要完整版本序列。** `llms.txt` 只列 current 一個，改從 spec repo 的目錄拿（可機器讀、無需解析 HTML）：

```bash
ALL_VERSIONS=$(gh api repos/modelcontextprotocol/modelcontextprotocol/contents/docs/specification \
  --jq '.[] | select(.type=="dir") | .name' 2>/dev/null \
  | grep -E '^[0-9]{4}-[0-9]{2}-[0-9]{2}$' | sort)

# 落後幾代 = 序列中位於 DECLARED 之後的版本數
GENERATIONS=$(printf '%s\n' "$ALL_VERSIONS" | awk -v d="$DECLARED_ONE" '$0 > d' | wc -l | tr -d ' ')
```

日期字串按 `YYYY-MM-DD` 格式做字典序比較即等同時間序，不需轉換。若 `gh` 不可用或 repo 結構改變，**退回只報「落後 / 未落後」而不報代數** —— 報不出代數是可接受的降級，報錯的代數不是。

### Step 2: 偵測專案宣告的版本

三種情況要分開判定——**它們的風險完全不同**：

```bash
# 用 protocolVersion 當錨點，而不是裸抓日期字串
#（裸抓會撈到測試用的 date fixture，實測撈到過 "2026-13-01" 這種 13 月的假日期）
#
# --exclude-dir 不可省：.build/checkouts/ 底下是整包 MCP SDK 原始碼，
# 裡面當然有 protocolVersion 與各版本日期。不排除的話，一個「未宣告、
# 完全交給 SDK」的乾淨專案會被報成「硬編碼三個版本」。
HITS=$(grep -rhiE "protocolVersion" . \
  --include="*.swift" --include="*.py" --include="*.ts" --include="*.json" \
  --exclude-dir=.build --exclude-dir=node_modules --exclude-dir=.git \
  --exclude-dir=venv --exclude-dir=.venv --exclude-dir=__pycache__ \
  --exclude-dir=dist --exclude-dir=Pods 2>/dev/null || true)

DECLARED=$(printf '%s' "$HITS" | grep -oE '20[0-9]{2}-[0-9]{2}-[0-9]{2}' | sort -u || true)
MENTIONS=$(printf '%s' "$HITS" | grep -c . || true)   # `|| true`：無匹配時 grep exit 1，set -e 下會中斷
```

> **兩個親手踩過的坑，都會靜默給出錯的答案：**
>
> 1. **漏了 `--exclude-dir=.build`** —— 在 Claude Code 環境裡不會發現，因為它注入的 `grep` 其實是 `ugrep --ignore-files`（自動遵守 `.gitignore`，而 `.build/` 正在裡面）。同一個專案用原生 `grep` 掃出 184 行、用 Claude Code 的 `grep` 掃出 0 行。**skill 是給原生環境跑的，必須自己排除。**
>
> 2. **寫成 `|| echo 0`** —— `grep -c` 無匹配時**已經印了 `0`**，再 echo 一次會得到 `0\n0`，後續 `[ "$MENTIONS" -gt 0 ]` 直接報 `integer expression expected`。用 `|| true`。

| 情況 | 判定 | 風險 |
|---|---|---|
| `DECLARED` 非空 | **硬編碼**——版本鎖死在原始碼 | **最高**：SDK 升級也不會帶動它 |
| `DECLARED` 空但 `MENTIONS > 0` | 引用 SDK 提供的常數 | 中：跟著 SDK 走，但要確認 SDK 夠新 |
| 兩者皆空 | 完全由 SDK 處理 | 低：升 SDK 即可 |

### Step 3: 判定遷移工作量

若 `DECLARED` 落後於 current，**不要報告成「改個字串」**。跨越 breaking change 時實際要做的事，以 `2025-11-25 → 2026-07-28` 為例（現查該版 versioning 頁的 Negotiation 段確認細節）：

```
舊（handshake-based）  initialize 一次議定版本，之後沿用
新（per-request）      每個 request 在 _meta 帶 io.modelcontextprotocol/protocolVersion
                       server 逐一接受或拒絕，不支援時回 UnsupportedProtocolVersionError
                       Streamable HTTP 另在 MCP-Protocol-Version header 帶同值
                       新增 mandatory RPC: server/discover
```

四個必要項，**缺一不可**：

1. per-request `_meta` 版本宣告
2. 實作 `server/discover`（**mandatory**）
3. Streamable HTTP 的 header 處理（若有 HTTP transport）
4. **保留對 handshake-based 舊版的相容**

第 4 項最容易漏——直接切到新機制會讓還在跑舊 client 的環境全斷。官方有 Backward Compatibility 專節，遷移前必讀。

**報告時只列查證到的事實**：目前宣告什麼、官方 current 是什麼、該版本的 Negotiation 段實際要求什麼。不要憑記憶複述遷移步驟——那正是會過期的部分。

## Phase 3: 升版

1. **先看有沒有人在做**：這個 repo 與共用套件的 open issue、PR、分支。有的話先協調，不重做。
2. **先跑一次現在的測試**，記下結果。本來就失敗的，不算在這次頭上。同時建置現在的 release 版，用 Phase 4 的指令量一次閒置的 CPU，把那一行記下來；升版後就量不到舊的了。
3. 開分支，改版本要求，讀 SDK 的升級指南再改程式。跨大版本時照指南改名，不憑記憶：

   ```bash
   gh api "repos/modelcontextprotocol/swift-sdk/contents/docs/migration.md?ref=<版本>" -H 'Accept: application/vnd.github.raw'
   ```

4. **編得過不代表行為一樣。** 升級指南與 CHANGELOG 裡的行為變更要逐項看：輸入結束時還在處理的請求、訊息長度上限、錯誤碼、取消、同時執行。
5. 建置並跑全部測試。
6. 更新 README 的需求（SDK、最低系統；提高了就寫明最後一個支援舊系統的版本）與 CHANGELOG。版本號留給發布時改。

## Phase 4: 啟動真的 server 檢查

單元測試看不到的四件事，用建置出來的執行檔檢查：

- **新版 protocol**：`server/discover` 列出最新版，帶著 `_meta` 版本的 `tools/list` 有回答。
- **舊版 protocol**：`initialize` 之後 `tools/list` 有回答。還有 client 在用舊版。
- **閒置**：用下面的指令量 60 秒，超過 0.01% 就照 `${CLAUDE_PLUGIN_ROOT}/docs/idle-cpu.md` 找原因，修好再往下。結束碼 2 是沒有量到，不是通過。舊版 SDK 會輪詢 stdin，每個 session 各開一份，加起來很可觀。
- **結束**：輸入關閉之後，已讀進來的請求都有回答，程式以 0 結束。

```bash
xcrun swift "${CLAUDE_PLUGIN_ROOT:?}/scripts/check-cpu.swift" --mcp -- <release 建置的執行檔>
echo "exit: $?"
```

## Phase 5: 回報

- 每一項的版本：之前、之後、來源與查詢日期
- 閒置 CPU：升版前（Phase 3 第 2 步）與升版後（Phase 4）各一行
- 使用者或 client 會注意到的行為變更
- 測了什麼、沒測什麼
- 要使用者決定的：最低系統、合併、發布（`/harness-devtools:mcp-deploy`）
