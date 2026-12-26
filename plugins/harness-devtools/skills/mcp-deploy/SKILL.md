---
name: mcp-deploy
description: |
  部署 MCP Server 專案：編譯 binary、更新版本號、打包 .mcpb bundle、建立 GitHub Release 並上傳 asset。須在 MCP 專案目錄中執行。
  與鄰近 skill 的分工：本 skill 發到自己的 GitHub Release（讓人裝得到）；要讓人「找得到」需另外用 mcp-publish 上架官方 Registry；發完若懷疑改動沒生效，用 mcp-sync 檢查三處 binary 一致性。
argument-hint: [version]
allowed-tools: Read, Write, Edit, Bash(swift:*), Bash(bash:*), Bash(lipo:*), Bash(file:*), Bash(shasum:*), Bash(git:*), Bash(gh:*), Bash(zip:*), Bash(rm:*), Bash(cp:*), Bash(mkdir:*), Bash(ls:*), Bash(chmod:*), Bash(npm:*), Bash(python:*), Bash(pip:*), Bash(codesign:*), Grep, Glob, AskUserQuestion, Skill
disable-model-invocation: true
---

# MCP Deploy - 部署 MCP 專案

完整的 MCP 專案部署流程：編譯 → 打包 → 發布。

**建立新專案請用 `/harness-devtools:mcp-new-app`**

## 參數

- `$1` = 版本號（可選，如 `1.0.0`）

---

## Step 0: Bootstrap Stage Task List（強制）

**動任何事之前**先用 `TaskCreate` 建 stage-level todo list：

```
TaskCreate(name="detect_project", description="Phase 0: 確認 MCP 專案目錄 + 識別語言 + 讀當前版本 + 確認新版本號")
TaskCreate(name="compile_binary", description="Phase 1: 編譯（Swift/Python/TS），Swift 要做 universal binary + codesign + A5 簽章身分檢查（發布前必跑，#107）")
TaskCreate(name="check_idle_cpu", description="Phase 1.5: 啟動要發布的 server，量閒置 60 秒的 CPU；超過 0.01% 不發布（#119）")
TaskCreate(name="update_version_and_package", description="Phase 2: manifest.json + CHANGELOG + README + 打包 .mcpb + 驗證格式")
TaskCreate(name="publish_to_github", description="Phase 3: git commit/push + Step 3a release-tag.sh 打 v{version}（rc 非 0 不建 release，#42）+ gh release create + curl upload assets（大 binary 必須 curl）")
TaskCreate(name="verify_binary_consistency", description="Phase 3.5 (Swift only)：hash 比對 + 架構確認")
TaskCreate(name="publish_plugin", description="Phase 4: Step A（固定，#108）更新每一個帶這個 binary 的 plugin 並核對 pin 與 version；Step B（可選）第一次做成 plugin")
TaskCreate(name="report_completion", description="Phase 5: 輸出版本資訊、Release URL、下一步提示")
```

完成每一步立即 `TaskUpdate → completed`。**靜默完成 = 違規**。

**為什麼強制**：mcp-deploy 有 5+ phases、每個 phase 有多個 step（總共 ~30 sub-steps），沒 task list 很容易漏步——特別是 Phase 3.5 binary consistency check 和 Phase 4 Phase 4 的 plugin sync（兩者都是 silent failure 的常見點）。

---

## Phase 0: 檢測專案

**先看 repo 根目錄有沒有 `.harness-release.json`（#108）。** 有的話，整個發版交給 `scripts/one-release.sh`，不跑下面的步驟：

1. `bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/one-release.sh" plan`：列出上次發版後的改動與建議的號碼，給使用者看。要用別的號碼，下一步帶 `--version`。設定檔沒有 `plugin_dir`（plugin 在別的 repo）時，`plan` 與 `prepare` 會讀這台電腦的每一個 marketplace，可能要幾分鐘：Bash 的 timeout 設 600000。它印出 `note:` 時（有 plugin 的版號讀不到，會列出是哪一個），先查那個 plugin 的版號：新號碼要比它大。只改了別的 repo 的 plugin 時，`plan` 會說這裡沒有改動，並印出要用的 `prepare --version`。
2. `… prepare`：改所有版號、測試、建置，比對每個程式的簽章身分（#107），再量設定檔 `idle` 列出的程式閒置時的 CPU（#119，每個約一分鐘）。發布的是 MCP Server 而印出 `idle: not measured` 就停下，先把它加進 `idle`、commit、push（不是 release 檔案的 server 用 `command`，例如 `["node", "dist/index.js"]`）。超過或沒量到時 `prepare` 會停；使用者看過結果、明說照樣發布時，才帶 `--accept-idle-cpu` 重跑，並把結果寫進 CHANGELOG。沒有東西離開這台電腦。release commit 另外收著給 `publish` 用，不放在任何 branch 上；不論成功或失敗，結束時檔案都和之前一樣。它跑的時候不要在同一個資料夾 commit。失敗時改好、commit、push 之後再跑一次。回報簽章身分變了時**停下**，照它印的原因修好簽章；使用者明說要換身分時，先把印出的步驟寫進 CHANGELOG、commit、push，再帶 `--new-identity` 重跑；`publish` 完成後用 `gh release edit v<號碼> --notes-file <檔>` 把同樣的步驟加進 release notes（先用 `gh release view` 取出自動產生的內容，不要蓋掉）。
3. 把 `prepare` 最後一行（要推什麼、發布什麼）給使用者看，**他同意後**才跑 `… publish --version <號碼>`：公證、推 tag、發布 binary、下載回來核對，最後才推 plugin。中途失敗就照它印的原因處理，再跑一次 `publish`，做完的步驟不會重做。
4. 照它印的 `next:` 跑 `/harness-devtools:plugin-update`。


### Step 1: 確認目前在 MCP 專案目錄

檢查當前目錄是否為 MCP 專案：

```bash
pwd
ls -la
```

**必須存在的檔案/目錄**：
- `mcpb/` 目錄
- `mcpb/manifest.json`

如果不存在，提示使用者：
> 請先 `cd` 到 MCP 專案目錄，或使用 `/harness-devtools:mcp-new-app` 建立新專案

### Step 2: 識別語言類型

| 檔案 | 語言 |
|------|------|
| `Package.swift` | Swift |
| `pyproject.toml` 或 `setup.py` | Python |
| `package.json` + `tsconfig.json` | TypeScript |

### Step 3: 讀取當前版本

```bash
cat mcpb/manifest.json | grep '"version"'
```

### Step 4: 確認版本號

如果提供了 `$1`，使用該版本號。
否則使用 AskUserQuestion 詢問新版本號。

**版本號規則**（Semantic Versioning）：
- `MAJOR.MINOR.PATCH`
- 例：`1.0.0`、`0.8.1`、`2.1.0`

**與帶它的 plugin 一律同號（#108）**：新版本號要大過這個 binary **和** 每一個帶它的 plugin 目前的 version（用下面 Phase 4 Step A 的 `plugin-release-check.sh ships` 找，再讀各自的 `plugin.json`）。例：binary 0.17.0、plugin 1.14.0，下一版至少是 1.14.1。只改了 plugin 的 skill 時也從這裡發版，binary 用新號碼重新發布一次。

---

## Phase 1: 編譯

根據語言類型執行對應的編譯流程。

### 語言 A: Swift 編譯

#### A1: 清理舊 build（避免 Dropbox 衝突）

```bash
rm -rf .build 2>/dev/null || true
```

#### A2: 編譯兩種架構

```bash
swift build -c release --arch arm64
swift build -c release --arch x86_64
```

#### A3: 建立 Universal Binary

```bash
# 取得 binary 名稱（從 Package.swift）
BINARY_NAME=$(grep -A5 'executableTarget' Package.swift | grep 'name:' | head -1 | sed 's/.*"\([^"]*\)".*/\1/')

lipo -create \
    .build/arm64-apple-macosx/release/$BINARY_NAME \
    .build/x86_64-apple-macosx/release/$BINARY_NAME \
    -output mcpb/server/$BINARY_NAME

# 清除 Dropbox xattr 汙染（從 Dropbox 目錄 build 的 binary 帶 com.dropbox.attrs，macOS 會靜默 hang）
xattr -cr mcpb/server/$BINARY_NAME

# 重新簽名（lipo 會破壞原始 code signature，未簽名會被 macOS SIGKILL）
#
# 注意：這裡是 ad-hoc 簽名（`-` 表示無 identity），**僅適用 macOS ≤ 25 dev/test**。
# macOS 26 上 ad-hoc binary 無法觸發 Calendar / Reminders / AppleEvents 等 TCC dialog；
# 若 MCP 會打到隱私 API，必須走 Developer ID 簽章 + notarization。
#
# **若你的 MCP 走 macOS 26 production path**：
#   1. 確認專案已裝簽章 pipeline（`scripts/sign-and-notarize.sh` 存在?）
#   2. 沒裝 → 提示使用者跑 `/harness-devtools:mcp-sign-pipeline` 補裝（一次性 setup）
#   3. 已裝 → 改成呼叫 `./scripts/sign-and-notarize.sh mcpb/server/$BINARY_NAME`
#      (要求 `DEVELOPER_ID` + `NOTARY_PROFILE` env vars 已設)
#
if [ -f "scripts/sign-and-notarize.sh" ] && [ -n "${DEVELOPER_ID:-}" ]; then
    ./scripts/sign-and-notarize.sh mcpb/server/$BINARY_NAME
else
    codesign --force --sign - mcpb/server/$BINARY_NAME
    echo "⚠ ad-hoc signed: every build has another identity, so users have to grant permissions again after each update"
    echo "  Install the signing pipeline: /harness-devtools:mcp-sign-pipeline"
fi
```

#### A4: 驗證 Universal Binary

```bash
file mcpb/server/$BINARY_NAME
lipo -info mcpb/server/$BINARY_NAME
```

**預期輸出**：
```
mcpb/server/YourMCP: Mach-O universal binary with 2 architectures: [x86_64:Mach-O 64-bit executable x86_64] [arm64]
Architectures in the fat file: mcpb/server/YourMCP are: x86_64 arm64
```

#### A5: 簽章身分檢查（#107，發布前必跑）

macOS 把權限（完全取用磁碟、行事曆等）連同**簽章身分**一起記住：識別碼加憑證。新版的身分變了，使用者原本給的權限就全部失效，而系統設定裡的開關仍然顯示開啟。這裡用 macOS 自己的比較方式，問新的 binary 符不符合上一個發布版的要求：

```bash
# 與建 release 同一個 repo：從推送的 remote 推導，不讓 gh 自己選（fork 工作流兩者可能不同）
OWNER_REPO=$(git config --get "remote.$(git config "branch.$(git branch --show-current).remote").url" | sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##')
printf '%s\n' "$OWNER_REPO" | grep -qxE '[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*' || { echo "✗ 從推送的 remote 推不出 github.com 的 owner/repo（還沒有 remote，或用了 ssh host alias）" >&2; exit 1; }
[ -n "$BINARY_NAME" ] || { echo "✗ BINARY_NAME 是空的（shell 變數不跨 Bash 呼叫：在同一個區塊裡先重新取得）" >&2; exit 1; }
bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/signing-identity.sh" released --repo "$OWNER_REPO" --asset "$BINARY_NAME" --new mcpb/server/$BINARY_NAME
echo "exit: $?"
```

| 結束碼 | 印出的字 | 做什麼 |
|---|---|---|
| 0 | `same` | 繼續 |
| 4 | `no-earlier` | 第一次發布，或上一版沒有固定的身分（ad-hoc）：照實回報那一行，繼續 |
| 3 | `changed` | **停下**。告訴使用者：發布之後，每個給過權限的人都要移除舊項目、重新加入（script 已印出步驟）。印的是 `lacks entitlements` 時，身分沒變，是簽章時漏了 `--entitlements`：修好重簽，不要照樣發布。其他常見原因是這次沒有用原本的憑證簽，或識別碼變了。用 AskUserQuestion 問「中止並修好簽章（預設）」或「照樣發布」；選照樣發布時，把印出的步驟寫進這一版的 CHANGELOG 與 release notes |
| 1 | `unknown`，或上面那一行 `✗` | **停下**，把原因告訴使用者。沒比到不等於沒變。唯一的例外：這個專案還沒有任何 GitHub remote（`git remote` 沒有輸出），那就沒有上一版可比，照實回報後繼續 |
| 2 | 用法說明 | 指令寫錯了：**停下**，改正後重跑 |

---

### 語言 B: Python 打包

#### B1: 確認虛擬環境

```bash
python3 -m venv .venv 2>/dev/null || true
source .venv/bin/activate
pip install -e .
```

#### B2: 建立可執行腳本

```bash
# 建立 wrapper script
cat > mcpb/server/run.sh << 'EOF'
#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$SCRIPT_DIR/../.."
source .venv/bin/activate 2>/dev/null || true
python -m {project_name}
EOF
chmod +x mcpb/server/run.sh
```

**注意**：Python MCP 通常不打包成 binary，而是使用 wrapper script。

---

### 語言 C: TypeScript 編譯

#### C1: 安裝依賴

```bash
npm install
```

#### C2: 編譯

```bash
npm run build
```

#### C3: 建立可執行腳本

```bash
cat > mcpb/server/run.sh << 'EOF'
#!/bin/bash
SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
node "$SCRIPT_DIR/../../dist/index.js"
EOF
chmod +x mcpb/server/run.sh
```

---

## Phase 1.5: 閒置 CPU 檢查（🔴 BLOCKING，#119）

每個開著的 session 各啟動一份 server，閒置的用量會乘上份數，所以 MCP 的門檻是一顆核心的 0.01%。量要發布的那個執行檔；Python、TypeScript 照平常啟動它的指令寫：

```bash
xcrun swift "${CLAUDE_PLUGIN_ROOT:?}/scripts/check-cpu.swift" --mcp -- <mcpb/server 裡的執行檔，或啟動指令>
echo "exit: $?"
```

| 結束碼 | 做什麼 |
|---|---|
| 0 | 繼續，把那一行寫進完成報告 |
| 1 | **停下，不發布**。照 `${CLAUDE_PLUGIN_ROOT}/docs/idle-cpu.md` 找原因並修正，重新建置後再量。使用者看過數字、明說這一版照樣發布時才繼續，並把數字寫進 CHANGELOG |
| 2 | **停下**。沒有量到不等於通過：照印出的原因處理後重量。處理不了時說出原因，使用者明說照樣發布才繼續 |

需要憑證才啟動的 server，用測試用的憑證。只在 macOS 上能量。在別的系統上發布等於沒有量到：同樣停下來，說明後由使用者決定。

---

## Phase 2: 更新版本和打包

### Step 1: 更新 mcpb/manifest.json 版本

讀取並更新版本號：

```bash
# 使用 Edit 工具更新 "version": "x.x.x"
```

### Step 2: 更新 Server.swift / package.json 版本（如適用）

確保所有地方的版本號一致。下面是 Phase 3 Step 3a（`scripts/release-tag.sh`）會讀的版本來源，封閉列舉，與 helper 同一份；repo 裡有哪個就改哪個，漏改任何一個，Step 3a 會因版本不一致而停止、不建 release（#42）：
- `mcpb/manifest.json` 的 `version`
- Swift：`Sources/*/Server.swift` 的 `version: "x.x.x"`（字串必須是整個引數，不能串接或插值；只計以「數字.數字」開頭的字串，`"v1.2.3"`、`"dev"` 不算來源。檔案裡每個這種 `version:` 都算，不是套件版本的（例如回應結構的欄位）會讓發版停下——它是檔案裡唯一的 `version:` 時回 20（不一致），與真正的版本並存時回 21（兩個不同的值）：改成具名常數，或移出 Server.swift）、`Sources/*/Version.swift` 的 `static let|var version|current`（可帶 `: String`；有這個宣告就必須是字串常值）
- Python：`pyproject.toml` 的 `[project].version`；版本是 `dynamic` 時，`[tool.hatch.version].path` 指到的檔案裡的 `__version__`
- TypeScript：`package.json` 的 `version`
- repo 根目錄若有 `.claude-plugin/plugin.json` 或 `plugin.json`，它的 `version`

樹裡完全沒有版本字串（build 時才算出來）也可以：Step 3a 會直接用這次的 `{version}`。

### Step 3: 更新 CHANGELOG.md

在 CHANGELOG.md 頂部加入新版本：

```markdown
## [{version}] - {date}

### Added
- 新功能描述

### Changed
- 變更描述

### Fixed
- 修復描述
```

使用 AskUserQuestion 詢問這個版本的變更摘要。

### Step 4: 更新 README.md 版本歷史

**重要**：更新所有語言版本的 README（如 `README.md`、`README_zh-TW.md` 等）

需要更新的內容：
1. **Technical Details / 技術細節** 區塊的版本號
   - `Current Version: v{version}`
   - Framework 版本（如 MCP Swift SDK 版本）

2. **Version History / 版本歷史** 表格加入新版本：

```markdown
## Version History

| Version | Changes |
|---------|---------|
| v{version} | {change-summary} |
| ... | ... |
```

**檢查清單**：
- [ ] README.md 已更新
- [ ] README_zh-TW.md 已更新（如存在）
- [ ] 其他語言版本已更新（如存在）

如果 README.md 沒有 Version History 區塊，在 `## Installation` 之前加入。

### Step 4.5: 更新功能文檔（如有重要功能變更）

如果此版本新增了重要功能或 breaking change，除了 Version History 表格外，還需更新 README 中的功能說明。

使用 AskUserQuestion 確認：
> 這個版本有需要更新 README 功能文檔的重大變更嗎？
> - 是（新增工具參數 / response format 變更 / 新功能）
> - 否（只是 bug fix 或小改動，Version History 就夠了）

如果選「是」，根據 CHANGELOG 的變更內容，更新 README 中對應的段落：

| 變更類型 | Version History | Tool 描述 | 使用範例 | 新功能區塊 |
|---------|:-:|:-:|:-:|:-:|
| Bug fix (PATCH) | ✅ | ❌ | ❌ | ❌ |
| 小功能 (MINOR) | ✅ | ✅ | 可選 | ❌ |
| 大功能/Breaking (MAJOR) | ✅ | ✅ | ✅ | ✅ |

**具體更新項目**：
1. **Tool 描述表格**：更新受影響工具的描述（在「All Tools」區塊）
2. **使用範例**：新增展示新功能的範例
3. **新功能說明**：如有重大功能（如新的日期格式、新的參數），考慮新增獨立區塊說明

**提醒**：所有語言版本的 README 都要同步更新。

### Step 4.6: Tool-list ↔ README 一致性檢查（🔴 BLOCKING）

規則見 `rules/tool-readme-sync.md`。這步是上兩步 README 更新的**驗證**，不是重複。

```bash
# 1. 實際 tool count（從 Server source 數，或啟動後打 tools/list）
ACTUAL_COUNT=$(grep -oE 'name:\s*"[a-z_]+"' Sources/*/Server.swift 2>/dev/null | sort -u | wc -l | tr -d ' ')
# 若 Python / TS project，改用對應抓法

# 2. README 宣稱的 count
README_COUNT_EN=$(grep -oE '[0-9]+ (MCP )?[Tt]ools' README.md | head -1 | grep -oE '[0-9]+')
README_COUNT_ZH=$(grep -oE '[0-9]+ 個 MCP 工具' README_zh-TW.md 2>/dev/null | head -1 | grep -oE '[0-9]+')

echo "Actual: $ACTUAL_COUNT / README EN: $README_COUNT_EN / README zh-TW: $README_COUNT_ZH"

# 3. Comparison table 的數字
grep -E 'Tools Count|工具數量' README*.md
```

**BLOCKING**：如果 actual ≠ README（任何一種語言），**停止 deploy**，要求先更新 README。
使用者可明確覆蓋（「我知道這次 tool count 沒變」）才繼續。

補救清單（出現不一致時）：
- [ ] Features 列表的 "X MCP Tools"
- [ ] Available Tools (X Total) heading
- [ ] 分類工具表格每一列（新增的 tool）
- [ ] Comparison table 的 Tools Count 行
- [ ] 雙語 README 同步

### Step 4.7: GitHub repo About metadata audit（WARN，不 BLOCK）

規則見 `rules/tool-readme-sync.md` 的 GitHub Repo About Metadata 章節。
非 BLOCKING，但 minor / major bump 時強烈建議同步；patch 一般可略。

```bash
# 先確認 gh 已登入，且這個 repo 在 GitHub 上
gh auth status >/dev/null 2>&1 || { echo "⚠️ gh 未登入，跳過 metadata audit"; exit 0; }

REPO_SLUG=$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)
[ -z "$REPO_SLUG" ] && { echo "⚠️ 非 GitHub repo 或無權限"; exit 0; }

# 1. Description 長度與時效
DESC=$(gh repo view --json description -q .description)
DESC_LEN=${#DESC}
echo "Description ($DESC_LEN chars): $DESC"
[ "$DESC_LEN" -lt 50 ] && echo "⚠️ Description 太短（<50 chars），建議補到 200-350 chars"

# 2. Description 是否反映目前 tool count
TOOL_COUNT=$(grep -oE 'name:\s*"[a-z_]+"' Sources/*/Server.swift 2>/dev/null | sort -u | wc -l | tr -d ' ')
if [ "$TOOL_COUNT" -gt 0 ]; then
    echo "$DESC" | grep -qE "$TOOL_COUNT (MCP |tools|tool)" || echo "⚠️ Description 未反映 $TOOL_COUNT tools"
fi

# 3. Topics
TOPIC_COUNT=$(gh repo view --json repositoryTopics -q '.repositoryTopics | length')
echo "Topics: $TOPIC_COUNT 個"
[ "$TOPIC_COUNT" -lt 5 ] && echo "⚠️ Topics 太少（$TOPIC_COUNT < 5），search visibility 幾乎是零"
[ "$TOPIC_COUNT" -lt 15 ] && echo "💡 建議補到 15-20 個 topics"

# 4. Homepage URL
HOMEPAGE=$(gh repo view --json homepageUrl -q .homepageUrl)
[ -z "$HOMEPAGE" ] && echo "💡 建議設 Homepage = https://github.com/$REPO_SLUG/releases"
```

發現問題時，詢問使用者要不要順手 `gh repo edit` 更新：

```bash
AskUserQuestion "Repo metadata 和 README 不一致，要順便更新嗎？"
  - 是，現在更新（我提供新 description + topics 草案）
  - 否，deploy 後手動處理
  - Dry run 看草案再決定
```

AI 草擬 description + topics 時的模板見 `rules/tool-readme-sync.md`。

### Step 5: 清理舊的 mcpb 檔案

```bash
rm -f mcpb/*.mcpb 2>/dev/null || true
```

### Step 6: 打包 MCPB

```bash
# 取得專案名稱
PROJECT_NAME=$(cat mcpb/manifest.json | grep '"id"' | head -1 | sed 's/.*"\([^"]*\)".*/\1/' | tr -d ' ')

# 打包到 mcpb/ 目錄內
cd mcpb && zip -r ${PROJECT_NAME}.mcpb . -x ".*" -x "*.mcpb" && cd ..
```

### Step 7: 驗證 MCPB 套件

```bash
ls -lh mcpb/*.mcpb
unzip -l mcpb/*.mcpb | head -20
```

**必須包含**：
- `manifest.json`
- `PRIVACY.md`
- `server/` 目錄（含 binary 或 script）
- `icon.png`（推薦）

### Step 8: 驗證 manifest.json 格式

**重要**：manifest.json 必須符合 MCPB 0.3 規範，否則 Claude Desktop 會顯示 "Invalid manifest" 錯誤。

**必要欄位**：
```json
{
  "manifest_version": "0.3",
  "name": "{project-name}",
  "version": "{version}",
  "description": "{description}",
  "author": {
    "name": "Che Cheng"
  },
  "server": {
    "type": "binary",
    "entry_point": "server/{BinaryName}",
    "mcp_config": {
      "command": "${__dirname}/server/{BinaryName}",
      "args": [],
      "env": {}
    }
  }
}
```

**常見錯誤**：
| 錯誤格式 | 正確格式 |
|---------|---------|
| `"author": "Name"` | `"author": { "name": "Name" }` |
| `"repository": "url"` | `"repository": { "type": "git", "url": "..." }` |
| `"entrypoint": {...}` | `"server": {...}` |
| 缺少 `manifest_version` | `"manifest_version": "0.3"` |
| `"path": "..."` | `"entry_point": "..."` |

**不支援的欄位**（會導致錯誤）：
- ~~`id`~~ - 使用 `name`
- ~~`platforms`~~ - 不支援
- ~~`capabilities`~~ - 不支援
- ~~`display_name`~~ - 不支援
- ~~`tools`~~ - 工具從 Server 動態取得

---

## Phase 3: 發布到 GitHub

### Step 1: Git 狀態檢查

```bash
git status
```

### Step 2: 提交變更

```bash
git add -A
git commit -m "v{version}: {change-summary}

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>"
```

### Step 3: 推送到 GitHub

```bash
git push origin main
```

**注意**：如果使用 Git LFS，會自動上傳大型檔案。

推送前若要向使用者確認，同一個確認要列出 Step 3a 接著會推的 tag `v{version}`（#42）：推 tag 與推 branch 一樣是對外、收不回的動作，不另外問一次。

### Step 3a: 在 release commit 打版號 tag（#42）

**先打 tag，再建 release。** 以前是讓 release API 帶 `target_commitish="main"`，由 GitHub 在建 release 那一刻的 remote main 上自動建 tag——那不保證是剛推的 commit，也沒有比對版號。現在由 `scripts/release-tag.sh`（四個發版 skill 共用）在推送後的 HEAD 打 `v{version}`：

- 版本從 commit 的內容讀，repo 根目錄找得到的版本來源（Phase 2 Step 2 的清單）都要等於這次要發的 `{version}`（`--expect`）。
- 樹裡沒有版本、版本是 build 時才算出來的 repo，就直接用 `{version}`。
- 打完確認 tag 在 **release 要建的那個 GitHub repo** 上，並且名稱就是 `v{version}`。
- **只在 remote 的預設 branch 上發版**：看的是目前 branch 追蹤的 upstream branch，不是本機 branch 名。feature branch 上打的 `v{version}` 會指向還沒合併的 commit，而且 tag 不會移動（#42 verify 第 2 輪）。
- owner/repo 從 upstream remote 的網址推出，只認 `github.com` 的網址；ssh host alias、GitHub Enterprise 會停下（不印網址，網址可能帶憑證）。

binary repo 的 tag 名稱固定是 `v{version}`：wrapper 從 `releases/download/v{version}/…` 下載，不能改。推送前的確認（Step 3）要一併列出這個 tag。

代入 `{version}` 前先核對它只含 `0-9 A-Z a-z . + -`：值裡有單引號會先跳出字串，fence 裡的檢查就擋不到了。

```bash
VERSION='{version}'   # Phase 0 Step 4 決定的版本
case "$VERSION" in ''|*[!0-9A-Za-z.+-]*) echo "✗ Step 3a: VERSION 未代入或不合法"; exit 1 ;; esac
HELPER="${CLAUDE_PLUGIN_ROOT}/scripts/release-tag.sh"   # 用不帶 :? 的寫法：skill 載入時會被代換成 plugin 路徑（#39）
[ -f "$HELPER" ] || { echo "✗ Step 3a: 找不到 ${HELPER}（plugin 路徑沒有代換，或 cache 不完整）— 停止，不建 release"; exit 1; }
BRANCH=$(git branch --show-current)
REMOTE=$(git config "branch.$BRANCH.remote" 2>/dev/null)
case "$REMOTE" in ''|.) echo "✗ Step 3a: $BRANCH 沒有指向 remote 的 upstream — 先 git push -u <remote> $BRANCH 再重跑這一步"; exit 1 ;; esac
git remote | grep -qxF -- "$REMOTE" || { echo "✗ Step 3a: $BRANCH 的 upstream 不是這個 repo 設定過的 remote 名稱 — 停止，不建 release"; exit 1; }
[ "$(git rev-parse '@{u}')" = "$(git rev-parse HEAD)" ] || { echo "✗ Step 3a: HEAD 與 upstream 不同（Step 3 沒推成功，或 fetch 之後 upstream 已經前進）— 停止，不建 release"; exit 1; }
UPSTREAM_BRANCH=$(git config "branch.$BRANCH.merge" 2>/dev/null); UPSTREAM_BRANCH=${UPSTREAM_BRANCH#refs/heads/}
DEFAULT=$(git ls-remote --symref "$REMOTE" HEAD 2>/dev/null | awk '/^ref:/{sub("refs/heads/","",$(2)); print $(2)}')
if [ -z "$DEFAULT" ] || [ "$UPSTREAM_BRANCH" != "$DEFAULT" ]; then
    echo "✗ Step 3a: ${BRANCH} 追蹤的是 $REMOTE 的 ${UPSTREAM_BRANCH:-?}，不是預設 branch（${DEFAULT:-讀不到}）— 合併到預設 branch 後再發版；停止，不建 release"; exit 1
fi
# @{u} 是本機記錄的位置；remote 上那個 branch 實際指向哪裡要問 remote（#42 verify 第 7 輪）
LIVE=$(git ls-remote "$REMOTE" "refs/heads/$UPSTREAM_BRANCH" 2>/dev/null | awk -F'\t' -v r="refs/heads/$UPSTREAM_BRANCH" '$(2)==r{print $(1)}')
if [ -z "$LIVE" ] || [ "$LIVE" != "$(git rev-parse HEAD)" ]; then
    echo "✗ Step 3a: $REMOTE 上的 ${UPSTREAM_BRANCH} 目前是 ${LIVE:-讀不到}，不是 HEAD：有人在 release commit 之後推了 commit，或 remote 被改寫。不要 pull 之後重跑這一步——這一步打在 HEAD，tag 會落在別人的 commit；先確認要發的是哪一個 commit。停止，不建 release"; exit 1
fi
OWNER_REPO=$(git config --get "remote.$REMOTE.url" | sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##')
printf '%s\n' "$OWNER_REPO" | grep -qxE '[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*' \
  || { echo "✗ Step 3a: 從 remote $REMOTE 的網址推不出 github.com 的 owner/repo（ssh host alias、GitHub Enterprise 不支援）— 停止，不建 release"; exit 1; }
LINE=$(bash "$HELPER" --dir . --commit HEAD --name-style v --remote "$REMOTE" --expect "$VERSION"); RC=$?
echo "$LINE"
TAG=$(printf '%s\n' "$LINE" | sed -n 's/^RELEASE_TAG: [a-z-]* name=\([^ ]*\) .*/\1/p')
if [ "$RC" != 0 ] || [ "$TAG" != "v$VERSION" ]; then
    case "$RC" in
      10) echo "✗ Step 3a: v$VERSION 已在別的 commit 上：這個版本發過，或上次發版推了 tag 之後中止。前者要先升版號；後者確認那個 tag 該不該留（刪 remote 上的 tag 由你決定）" ;;
      20) echo "✗ Step 3a: 版本檔與 $VERSION 不一致（見上方各來源的值）— 回 Phase 2 Step 2 改成同一個版本" ;;
      21) echo "✗ Step 3a: 有版本檔讀不出值（見上方的原因；pyproject.toml 需要 python3 3.11 以上，見 #48）— 修好後重跑這一步" ;;
      30) echo "✗ Step 3a: tag 沒推成（見上方的原因：push URL 指向別的 repo 時先改 remote 設定，其他情況照上方的重跑指令）" ;;
      *)  echo "✗ Step 3a: release-tag rc=${RC}、tag=${TAG:-?}（預期 v${VERSION}）" ;;
    esac
    echo "  停止，不建 release：沒有 tag 就建 release，GitHub 會在預設 branch 上自動建一個。"; exit 1
fi
# GitHub 上的那個 tag 必須就是剛推到 $REMOTE 的那一個（同一個 tag 物件），不只是同名（#42 verify 第 3 輪）
GH_TAG_OBJ=$(gh api "repos/$OWNER_REPO/git/ref/tags/$TAG" --jq .object.sha 2>/dev/null)
PUSHED_TAG_OBJ=$(git ls-remote "$REMOTE" "refs/tags/$TAG" 2>/dev/null | cut -f1)
if [ -z "$GH_TAG_OBJ" ] || [ "$GH_TAG_OBJ" != "$PUSHED_TAG_OBJ" ]; then
    echo "✗ Step 3a: $OWNER_REPO 上的 ${TAG} 與推到 $REMOTE 的不是同一個 tag（或找不到）— tag 推到的 remote 與 release 的 repo 不是同一個？停止，不建 release"; exit 1
fi
echo "→ Step 3a: $TAG 已在 ${OWNER_REPO}；Step 4 在同一個 repo 用這個 tag 建 release"
```

**沒有走到最後那行就不進 Step 4。**

### Step 4: 建立 GitHub Release

使用 AskUserQuestion 詢問：
1. Release 標題（預設：`v{version}`）
2. Release 說明（可從 CHANGELOG.md 複製）

**Release Notes 模板**：

在 CHANGELOG 內容之前加入安裝指引（用 `---` 分隔）：

```markdown
## Install

### Claude Desktop (One-Click)
Download `{project-name}.mcpb` below and double-click to install.

### Claude Code (CLI)
\```bash
curl -L https://github.com/{owner}/{repo}/releases/download/v{version}/{BinaryName} -o ~/bin/{BinaryName}
chmod +x ~/bin/{BinaryName}
claude mcp add --scope user --transport stdio {project-name} -- ~/bin/{BinaryName}
\```

### MCP Registry
Published as `io.github.{owner}/{project-name}` on the [Official MCP Registry](https://registry.modelcontextprotocol.io).

---

{CHANGELOG 內容}
```

#### 方法 A: 使用 gh api + curl（推薦）

`gh release create` 上傳大型 binary 容易卡住或 timeout。改用分步驟方式更可靠：

```bash
# 準備變數
VERSION='{version}'   # 與 Step 3a 同一個版本；代入前核對只含 0-9 A-Z a-z . + -
case "$VERSION" in ''|*[!0-9A-Za-z.+-]*) echo "✗ VERSION 未代入或不合法"; exit 1 ;; esac
PROJECT_NAME=$(cat mcpb/manifest.json | grep '"name"' | head -1 | sed 's/.*"\([^"]*\)".*/\1/' | tr -d ' ')
BINARY_NAME=$(ls mcpb/server/ | grep -v '.sh' | grep -v '.gitkeep' | head -1)
MCPB_FILE=$(ls mcpb/*.mcpb | head -1)
# 與 Step 3a 同一個 repo：從推送的 remote 推導，不讓 gh 自己選（#42 verify：fork 工作流兩者可能不同）
OWNER_REPO=$(git config --get "remote.$(git config "branch.$(git branch --show-current).remote").url" | sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##')
printf '%s\n' "$OWNER_REPO" | grep -qxE '[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*' || { echo "✗ 推不出 owner/repo — 先跑完 Step 3a"; exit 1; }
gh api "repos/$OWNER_REPO/git/ref/tags/v$VERSION" --jq .object.sha >/dev/null || { echo "✗ $OWNER_REPO 上沒有 v$VERSION — 先跑完 Step 3a"; exit 1; }

# Step 1: 建立 Release（不帶 assets，秒完成）
# tag_name 用 Step 3a 已推上去的 tag；tag 已存在時 GitHub 直接用它，不另外指定 commit（#42）
RELEASE_ID=$(gh api repos/$OWNER_REPO/releases --method POST \
  -f tag_name="v$VERSION" \
  -f name="v$VERSION - {title}" \
  -f body="{release-notes}" \
  -F draft=false \
  -F prerelease=false \
  --jq '.id')

echo "Release created: ID=$RELEASE_ID"

# Step 2: 用 curl 上傳 Binary（支援進度條，不會 timeout）
TOKEN=$(gh auth token)

curl -L -X POST \
  -H "Accept: application/vnd.github+json" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/octet-stream" \
  "https://uploads.github.com/repos/$OWNER_REPO/releases/$RELEASE_ID/assets?name=$BINARY_NAME" \
  --data-binary "@mcpb/server/$BINARY_NAME" \
  --progress-bar -o /dev/null -w "Binary upload: HTTP %{http_code}, %{size_upload} bytes\n"

# Step 3: 用 curl 上傳 MCPB
MCPB_FILENAME=$(basename $MCPB_FILE)
curl -L -X POST \
  -H "Accept: application/vnd.github+json" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/octet-stream" \
  "https://uploads.github.com/repos/$OWNER_REPO/releases/$RELEASE_ID/assets?name=$MCPB_FILENAME" \
  --data-binary "@$MCPB_FILE" \
  --progress-bar -o /dev/null -w "MCPB upload: HTTP %{http_code}, %{size_upload} bytes\n"

# Step 4: 驗證
gh release view "v$VERSION" --repo "$OWNER_REPO" --json assets --jq '.assets[] | "\(.name) (\(.size) bytes)"'
```

**為什麼不用 `gh release create` 帶 assets**：
- 大型 binary（>10MB）上傳容易卡住，無進度回報
- 上傳失敗時 release 會變成 untagged draft，需手動清理
- `curl` 有進度條且不會 timeout

#### 方法 B: 使用 gh release create（小型專案 Fallback）

只適合 binary < 10MB 的小型專案：

```bash
VERSION='{version}'   # 與 Step 3a 同一個版本；代入前核對只含 0-9 A-Z a-z . + -
case "$VERSION" in ''|*[!0-9A-Za-z.+-]*) echo "✗ VERSION 未代入或不合法"; exit 1 ;; esac
# --verify-tag：tag 不在 remote 就中止，不讓 gh 自己建 tag（#42，tag 由 Step 3a 建）；--repo 與 Step 3a 同一個 repo
OWNER_REPO=$(git config --get "remote.$(git config "branch.$(git branch --show-current).remote").url" | sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##')
printf '%s\n' "$OWNER_REPO" | grep -qxE '[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*' || { echo "✗ 推不出 owner/repo — 先跑完 Step 3a"; exit 1; }
gh release create "v$VERSION" --verify-tag --repo "$OWNER_REPO" \
  --title "v$VERSION - {title}" \
  --notes "{release-notes}" \
  mcpb/server/$BINARY_NAME \
  $MCPB_FILE
```

**注意**：如果遇到 `workflow scope may be required` 錯誤，必須改用方法 A。

### Step 4.5: 更新 GitHub Repo About 描述

如果工具數量、主要功能、或支援範圍有變更，更新 repo 的 About 描述：

```bash
gh repo edit {owner}/{repo} --description "{updated-description}"
```

**常見需更新的情況**：
- 工具數量變更（如 20 → 24）
- 新增重要功能關鍵字
- 支援平台變更

用 `gh repo view --json description` 先確認現有描述，再決定是否需要更新。

### Step 5: 本地安裝（可選）

使用 AskUserQuestion 詢問：
> 是否要將 binary 安裝到 ~/bin？（如果使用 plugin wrapper 的自動下載機制，可以跳過）

如果選擇「是」：

```bash
bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/signing-identity.sh" install --from mcpb/server/$BINARY_NAME --to ~/bin/$BINARY_NAME
echo "exit: $?"
```

它換上新檔、保留原本的簽章（檔案沒有固定身分而 `DEVELOPER_ID` 有設定時，用那張憑證與先前安裝的識別碼重簽），再與**先前安裝的那一份**比較。印出 `IDENTITY: changed`（exit 3）時，檔案已經裝好，但先前給它的權限都失效了：把印出的三個步驟原樣告訴使用者。印出 `lacks entitlements` 時是另一回事：身分沒變，是重建的檔少了權限宣告，使用者不必重新授權；用專案的 `Entitlements.plist` 重簽再裝一次。exit 1 是沒有裝成功，或沒有比成功，原因在那一行。

**驗證**：
```bash
file ~/bin/$BINARY_NAME
lipo -info ~/bin/$BINARY_NAME
codesign -dv ~/bin/$BINARY_NAME
```

如果選擇「否」，跳到 Phase 4。Binary 已在 `mcpb/server/` 和 GitHub Release 中，plugin wrapper 會在需要時自動下載。

---

## Phase 3.5: Binary 一致性驗證（Swift 專案限定，僅在 Step 5 選「是」時執行）

**注意**：此 Phase 只適用於 Swift 專案且已安裝到 ~/bin 的情況。

### Step 1: Hash 比對

```bash
echo "=== Binary Consistency Check ==="
shasum -a 256 mcpb/server/$BINARY_NAME ~/bin/$BINARY_NAME
```

**預期**：兩個 hash 完全一致。例外只有一種：Step 5 印了 `signature: signed again with DEVELOPER_ID`，那時 ~/bin 那一份多了簽章，hash 一定不同，不算不一致。

### Step 2: 架構確認

```bash
echo "=== mcpb/server ==="
lipo -info mcpb/server/$BINARY_NAME

echo "=== ~/bin ==="
lipo -info ~/bin/$BINARY_NAME
```

**預期**：兩者都顯示 `x86_64 arm64`（universal binary）。

### Step 3: 驗證結果

如果 hash 不一致，**停止並報錯**：

> ❌ Binary 一致性驗證失敗！mcpb/server 和 ~/bin 的 binary 不一致。
> 請使用 `/harness-devtools:mcp-sync` 修復。

---

## Phase 4: 更新 Claude Code Plugin

### Step A: 已經有 plugin 帶這個 binary（固定步驟，#108）

這一步不問要不要做。先找這台電腦上有沒有 plugin 從這個 repo 下載 binary（要讀每一個 marketplace，可能要幾分鐘：Bash 的 timeout 設 600000）：

```bash
# 與建 release 同一個 repo：從推送的 remote 推導，不讓 gh 自己選（fork 工作流兩者可能不同）
OWNER_REPO=$(git config --get "remote.$(git config "branch.$(git branch --show-current).remote").url" | sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##')
printf '%s\n' "$OWNER_REPO" | grep -qxE '[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*' || { echo "✗ 從推送的 remote 推不出 github.com 的 owner/repo（還沒有 remote，或用了 ssh host alias）" >&2; exit 1; }
bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/plugin-release-check.sh" ships --repo "$OWNER_REPO"
echo "exit: $?"
```

- **印出一行以上**（`plugin<TAB>marketplace<TAB>目錄`；目錄是讀到它的那份 checkout，不必用）：每一個不同的 plugin 用 Skill tool 呼叫**一次** `/harness-devtools:plugin-update <plugin>`。它的 Case E 會把 pin 與 **plugin 自己的 version** 都改成剛發布的版本：version 沒變時 Claude Code 不會換掉已安裝的 plugin，新的 binary 到不了使用者。推送之前照它自己的步驟確認。順序固定是 release 先、plugin 後。
- 每次 `plugin-update` 結束後**核對**：plugin 的 pin 與 version 是不是都是剛發布的版本。它印了 `pin-unreadable`、`no-pin` 或 `release_ahead=unknown` 時 Case E 不會出現，pin 仍是舊的：告訴使用者，跟他一起手動改 pin 與 version；不改就在完成報告寫明「這個 plugin 仍指向舊版」。
- **沒有印出任何一行，而且結束碼是 0**：沒有現有的 plugin，走下面的 Step B。
- **結束碼 3**：stderr 點名的 plugin 判定不出來，它們可能也帶這個 binary。告訴使用者名字並問他。名字與這個專案相同或相近的，當成**已經有 plugin**，不要走 Step B：Step B 會用範本蓋掉它的檔案。
- stderr 寫 `only the installed copy` 的 plugin：它存在，但這台電腦沒有它的原始碼 checkout，`plugin-update` 改不到它。告訴使用者，請他說明原始碼在哪裡；不要當成沒有 plugin。
- stderr 的 `not looked at` 那一行（每個 marketplace 幾個）：那些 plugin 的檔案不在這台電腦上，名字與來源也都沒指向這個 repo。寫進完成報告，不必問。
- **結束碼 1 或 2，或指令逾時**：不知道有沒有 plugin，不等於沒有。停下來告訴使用者原因。
- 使用者明說這次不要動 plugin 時照他的意思，並在完成報告寫明 plugin 仍指向舊版。

做完 Step A（有找到 plugin）就跳到 Phase 5。

### Step B: 第一次做成 plugin（可選）

使用 AskUserQuestion 詢問：
> 是否要同時發布為 Claude Code Plugin？

如果選擇「否」，跳到 Phase 5。

### Step 0: 動態解析環境變數

在開始之前，動態取得所有需要的路徑和名稱（避免硬編碼）：

```bash
# 1. 當前 MCP 專案的 GitHub owner/repo
MCP_REPO_FULL=$(gh repo view --json nameWithOwner -q '.nameWithOwner')
MCP_OWNER="${MCP_REPO_FULL%%/*}"

# 2. 找到 plugins marketplace repo 的本地路徑
#    搜尋包含此 project 的 marketplace.json
PLUGINS_REPO=$(find ~/Developer ~/Library/CloudStorage -maxdepth 5 -name "marketplace.json" -path "*/.claude-plugin/*" -exec grep -l "{project-name}" {} \; 2>/dev/null | head -1 | sed 's|/.claude-plugin/marketplace.json||')

# 3. 衍生變數
MARKETPLACE_NAME=$(basename "$PLUGINS_REPO")
PLUGIN_DIR="$PLUGINS_REPO/plugins/{project-name}"
MARKETPLACE_JSON="$PLUGINS_REPO/.claude-plugin/marketplace.json"
```

**如果 `PLUGINS_REPO` 找不到**，使用 AskUserQuestion 詢問 plugins marketplace repo 的本地路徑。

### Step 1: 確認 Plugin 目錄存在

```bash
mkdir -p "$PLUGIN_DIR/.claude-plugin"
mkdir -p "$PLUGIN_DIR/bin"
```

### Step 2: 建立 .mcp.json

```bash
cat > "$PLUGIN_DIR/.mcp.json" << 'EOF'
{
  "{project-name}": {
    "type": "stdio",
    "command": "${CLAUDE_PLUGIN_ROOT}/bin/{project-name}-wrapper.sh",
    "description": "{description}"
  }
}
EOF
```

### Step 3: 建立 plugin.json

```bash
cat > "$PLUGIN_DIR/.claude-plugin/plugin.json" << 'EOF'
{
  "name": "{project-name}",
  "version": "{version}",
  "description": "{description}",
  "author": { "name": "Che Cheng" },
  "license": "MIT",
  "keywords": ["mcp", "{keywords}"]
}
EOF
```

### Step 4: 建立 wrapper script

Wrapper script 會自動從 GitHub Release 下載 binary（如果本機沒有）。

heredoc 帶引號（`'WRAPPER'`），讓 `$HOME`、`$BINARY`、`$@` 原樣寫進 wrapper；`REPO=` 那一行因此先寫固定標記 `__MCP_REPO_FULL__`，heredoc 之後再用 `sed` 換成 Step 0 的 `$MCP_REPO_FULL`（#59）。換之前先核對它是單獨一行的 `owner/repo`：Step 0 的變數沒帶到這個 shell（每個 bash block 可能是獨立的呼叫）時這裡會停下，不寫出 `REPO=""` 的 wrapper；值裡有換行也停下（`grep -x` 是逐行比對，只看 grep 會讓每一行各自合格的多行值通過）。之後任何一步失敗都會刪掉寫到一半、還帶著標記的 wrapper。

```bash
# 恰好一行（grep -x 逐行比對，多行值會每行各自合格），且那一行是 owner/repo
[ "$(printf '%s\n' "${MCP_REPO_FULL:-}" | wc -l | tr -d ' ')" = 1 ] \
  && printf '%s\n' "${MCP_REPO_FULL:-}" | grep -qxE '[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*' \
  || { echo "✗ Step 4: MCP_REPO_FULL 不是 owner/repo（${MCP_REPO_FULL:-空}）— 先在同一個 shell 重跑 Step 0；停止，不建立 wrapper"; exit 1; }
WRAPPER_FILE="$PLUGIN_DIR/bin/{project-name}-wrapper.sh"
cat > "$WRAPPER_FILE" << 'WRAPPER'
#!/bin/bash
# Auto-download wrapper for {BinaryName}
REPO="__MCP_REPO_FULL__"
BINARY_NAME="{BinaryName}"
INSTALL_DIR="$HOME/bin"

BINARY=""
for loc in "$INSTALL_DIR/$BINARY_NAME" "/usr/local/bin/$BINARY_NAME" "$HOME/.local/bin/$BINARY_NAME"; do
    [[ -x "$loc" ]] && BINARY="$loc" && break
done

if [[ -z "$BINARY" ]]; then
    echo "$BINARY_NAME not found. Downloading from GitHub..." >&2
    mkdir -p "$INSTALL_DIR"
    URL=$(curl -sL "https://api.github.com/repos/$REPO/releases/latest" \
        | grep '"browser_download_url"' | grep "$BINARY_NAME" | head -1 \
        | sed 's/.*"\(https[^"]*\)".*/\1/')
    if [[ -z "$URL" ]]; then
        echo "ERROR: No download URL found. Install manually: https://github.com/$REPO/releases" >&2
        exit 1
    fi
    curl -sL "$URL" -o "$INSTALL_DIR/$BINARY_NAME" && chmod +x "$INSTALL_DIR/$BINARY_NAME" \
        || { echo "ERROR: Download failed." >&2; exit 1; }
    BINARY="$INSTALL_DIR/$BINARY_NAME"
    echo "Installed $BINARY_NAME to $INSTALL_DIR/" >&2
fi

exec "$BINARY" "$@"
WRAPPER
# 標記換成實際的 owner/repo（上面已核對是單獨一行、只含 A-Z a-z 0-9 _ . - 與一個 /，所以 sed 的 # 分隔與替換字串都不會被誤讀）
# 失敗時連同 wrapper 一起刪掉，不留下帶著標記、REPO 不對的檔案
sed "s#__MCP_REPO_FULL__#$MCP_REPO_FULL#" "$WRAPPER_FILE" > "$WRAPPER_FILE.tmp" && mv "$WRAPPER_FILE.tmp" "$WRAPPER_FILE" \
  || { echo "✗ Step 4: 無法把 owner/repo 寫進 wrapper — 停止"; rm -f "$WRAPPER_FILE.tmp" "$WRAPPER_FILE"; exit 1; }
grep -qxF "REPO=\"$MCP_REPO_FULL\"" "$WRAPPER_FILE" && ! grep -qF '__MCP_REPO_FULL__' "$WRAPPER_FILE" \
  || { echo "✗ Step 4: wrapper 的 REPO= 不是 $MCP_REPO_FULL — 停止"; rm -f "$WRAPPER_FILE"; exit 1; }
chmod +x "$WRAPPER_FILE"
```

### Step 5: 建立 README.md

從專案的 README.md 複製並簡化，或使用 manifest.json 中的資訊生成：

```markdown
# {project-name}

**{description}**

## 安裝

### 1. 編譯 Binary

\```bash
cd /path/to/{project-name}
swift build -c release
cp .build/release/{BinaryName} ~/bin/
\```

### 2. 安裝 Plugin

\```bash
claude /plugin {project-name}
\```

## 版本

- **當前版本**: {version}
- **GitHub**: https://github.com/$MCP_REPO_FULL
```

### Step 6: 同步到已安裝的 plugins 目錄

```bash
INSTALLED_DIR="$HOME/.claude/plugins/marketplaces/$MARKETPLACE_NAME/plugins/{project-name}"
mkdir -p "$INSTALLED_DIR/.claude-plugin"
mkdir -p "$INSTALLED_DIR/bin"
cp "$PLUGIN_DIR/.mcp.json" "$INSTALLED_DIR/.mcp.json"
cp "$PLUGIN_DIR/.claude-plugin/plugin.json" "$INSTALLED_DIR/.claude-plugin/plugin.json"
cp "$PLUGIN_DIR/bin/{project-name}-wrapper.sh" "$INSTALLED_DIR/bin/"
```

### Step 7: 更新 marketplace.json（必要！）

**這一步經常被遺忘，會導致 `/plugin` 顯示舊版本號。**

讀取並更新 marketplace.json 中對應 plugin 的 `version` 和 `description`：

```bash
MARKETPLACE="$MARKETPLACE_JSON"
# 用 Edit 工具更新 marketplace.json 中 {project-name} 的 version 和 description
```

**必須更新的欄位**：
- `"version": "{version}"` — 新版本號
- `"description": "..."` — 如果 tool 數量或功能描述有變

### Step 8: 更新 installed_plugins.json

更新 `~/.claude/plugins/installed_plugins.json` 中對應 plugin 的記錄：

```bash
# 用 Edit 工具更新以下欄位：
# - "installPath": 指向新版本的 cache 目錄
# - "version": 新版本號
# - "lastUpdated": 當前時間 (ISO 8601)
# - "gitCommitSha": plugins marketplace repo 的最新 commit SHA
```

同時同步 cache 目錄：

```bash
CACHE_DIR="$HOME/.claude/plugins/cache/$MARKETPLACE_NAME/{project-name}/{version}"
mkdir -p "$CACHE_DIR/.claude-plugin" "$CACHE_DIR/bin"
cp "$PLUGIN_DIR/.claude-plugin/plugin.json" "$CACHE_DIR/.claude-plugin/"
cp "$PLUGIN_DIR/.mcp.json" "$CACHE_DIR/"
cp "$PLUGIN_DIR/bin/{project-name}-wrapper.sh" "$CACHE_DIR/bin/"
cp "$PLUGIN_DIR/README.md" "$CACHE_DIR/" 2>/dev/null || true
```

### Step 9: 提交 Plugin 變更

```bash
cd "$PLUGINS_REPO"
git add plugins/{project-name} .claude-plugin/marketplace.json
git commit -m "Update {project-name} plugin to v{version}

Co-Authored-By: Claude Opus 4.5 <noreply@anthropic.com>"
git push origin main
```

---

## Phase 5: 完成報告

```markdown
# MCP 部署完成

## 版本資訊
- 專案: {project-name}
- 版本: v{version}
- 語言: Swift / Python / TypeScript

## 發布的檔案
- Binary: `mcpb/server/{BinaryName}`
- MCPB: `{project-name}.mcpb`

## GitHub Release
- URL: https://github.com/$MCP_REPO_FULL/releases/tag/v{version}
- **Tag**: v{version}（Step 3a 的 `RELEASE_TAG:` 那一行：tagged 或 exists、commit）

## 本地安裝
- [ ] 已安裝到 ~/bin（如選擇安裝）
- [ ] 未安裝（plugin wrapper 會在需要時自動從 GitHub Release 下載）

## Claude Code Plugin（如有發布）
- Plugin 目錄: `$MARKETPLACE_NAME/plugins/{project-name}`
- 已同步到: `~/.claude/plugins/marketplaces/$MARKETPLACE_NAME/plugins/{project-name}`

## 下一步
- 測試: `claude mcp list` 確認 MCP 已連線
- 重啟 Claude Code 以載入新版本
```

---

## 快速參考

### 版本號建議

| 變更類型 | 版本變更 | 範例 |
|---------|---------|------|
| 新功能 | MINOR +1 | 1.0.0 → 1.1.0 |
| Bug 修復 | PATCH +1 | 1.0.0 → 1.0.1 |
| 破壞性變更 | MAJOR +1 | 1.0.0 → 2.0.0 |
| 文檔更新 | PATCH +1 | 1.0.0 → 1.0.1 |

### CHANGELOG 格式

```markdown
## [版本] - 日期

### Added（新功能）
### Changed（變更）
### Fixed（修復）
### Removed（移除）
```

### 常見問題

| 問題 | 解決方案 |
|------|----------|
| Dropbox 衝突導致 build 失敗 | `rm -rf .build` 後重新編譯 |
| lipo 失敗 | 確認兩種架構都編譯成功 |
| gh release create 卡住（大型 binary） | 改用方法 A（`gh api` + `curl`，見 Step 4） |
| gh release 失敗（workflow scope） | 改用方法 A（`gh api` + `curl`） |
| Release 變成 untagged draft | `gh release delete` 清理後重建 |
| Fork tag 衝突 | `git tag -d vX.Y.Z` 刪本地舊 tag，或 `git fetch fork --no-tags` |
| LFS lock 認證錯誤 | `GIT_LFS_SKIP_PUSH=1 git push` 跳過 LFS lock 驗證 |
| curl 上傳 binary 失敗 | 確認 `gh auth token` 有效，檔案路徑正確 |

### MCP Server 對應表

| MCP Server | Binary 名稱 |
|------------|------------|
| che-things-mcp | CheThingsMCP |
| che-ical-mcp | CheICalMCP |
| che-apple-mail-mcp | CheAppleMailMCP |
| che-word-mcp | CheWordMCP |
