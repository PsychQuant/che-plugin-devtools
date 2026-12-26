---
name: cli-deploy
description: |
  發布 Swift CLI 工具：先更新版本號與 CHANGELOG、再編譯 universal binary（arm64 + x86_64）、建立 GitHub Release 上傳 asset、安裝到 ~/bin。須在 Swift CLI 專案目錄中執行。
  Use when: CLI 改完要出新版；「發布 CLI」「deploy 這個工具」「出 v1.2.0」「release」。
  防止的失敗：先 build 再改版本號，導致 binary 內嵌舊版號（--version 說謊）；Release 只附單一架構 binary，Intel 或 Apple Silicon 其中一邊裝不起來；忘了同步 CHANGELOG，marketplace 顯示過時資訊。
argument-hint: [version]
allowed-tools: Read, Write, Edit, Bash(swift:*), Bash(bash:*), Bash(lipo:*), Bash(file:*), Bash(shasum:*), Bash(git:*), Bash(gh:*), Bash(rm:*), Bash(cp:*), Bash(mkdir:*), Bash(ls:*), Bash(chmod:*), Bash(codesign:*), Bash(xattr:*), Grep, Glob, AskUserQuestion, Skill
disable-model-invocation: true
---

# CLI Deploy — 部署 Swift CLI 工具

完整的 CLI 工具部署流程：版本更新 → 編譯 universal binary → GitHub Release。

**重要**：必須先 bump version 再 build，否則 binary 內嵌的版本號會是舊的。

## 參數

- `$1` = 版本號（可選，如 `1.0.0`）

---

## Phase 0: 檢測專案

**先看 repo 根目錄有沒有 `.harness-release.json`（#108）。** 有的話，整個發版交給 `scripts/one-release.sh`，不跑下面的步驟：

1. `bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/one-release.sh" plan`：列出上次發版後的改動與建議的號碼，給使用者看。要用別的號碼，下一步帶 `--version`。設定檔沒有 `plugin_dir`（plugin 在別的 repo）時，`plan` 與 `prepare` 會讀這台電腦的每一個 marketplace，可能要幾分鐘：Bash 的 timeout 設 600000。它印出 `note:` 時（有 plugin 的版號讀不到，會列出是哪一個），先查那個 plugin 的版號：新號碼要比它大。只改了別的 repo 的 plugin 時，`plan` 會說這裡沒有改動，並印出要用的 `prepare --version`。
2. `… prepare`：改所有版號、測試、建置，比對每個程式的簽章身分（#107），再量設定檔 `idle` 列出的程式閒置時的 CPU（#119，每個約一分鐘）。有常駐模式（daemon、`watch`、`serve`）而印出 `idle: not measured` 就停下，先把它加進 `idle`、commit、push。超過或沒量到時 `prepare` 會停；使用者看過結果、明說照樣發布時，才帶 `--accept-idle-cpu` 重跑，並把結果寫進 CHANGELOG。沒有東西離開這台電腦。release commit 另外收著給 `publish` 用，不放在任何 branch 上；不論成功或失敗，結束時檔案都和之前一樣。它跑的時候不要在同一個資料夾 commit。失敗時改好、commit、push 之後再跑一次。回報簽章身分變了時**停下**，照它印的原因修好簽章；使用者明說要換身分時，先把印出的步驟寫進 CHANGELOG、commit、push，再帶 `--new-identity` 重跑；`publish` 完成後用 `gh release edit v<號碼> --notes-file <檔>` 把同樣的步驟加進 release notes（先用 `gh release view` 取出自動產生的內容，不要蓋掉）。
3. 把 `prepare` 最後一行（要推什麼、發布什麼）給使用者看，**他同意後**才跑 `… publish --version <號碼>`：公證、推 tag、發布 binary、下載回來核對，最後才推 plugin。中途失敗就照它印的原因處理，再跑一次 `publish`，做完的步驟不會重做。
4. 照它印的 `next:` 跑 `/harness-devtools:plugin-update`。


### Step 1: 確認 Swift CLI 專案

```bash
pwd
ls Package.swift
```

**必須存在**：`Package.swift` 且包含 `executableTarget`

### Step 2: 取得 Binary 名稱

**重要**：Binary 名稱由 `products:` 區塊的 `.executable(name: ...)` 決定，**不是** `targets:` 區塊的 `executableTarget.name`。兩者可以不同（例如 `.executable(name: "gfh", targets: ["gfs"])` — binary 是 `gfh`，target 資料夾是 `gfs`）。抓錯的話後面 `lipo` / `curl` 會找不到檔案。

```bash
# 優先從 products 區塊抓 .executable(name: "X")
BINARY_NAME=$(grep -E '\.executable\(name:' Package.swift | head -1 | sed 's/.*name: *"\([^"]*\)".*/\1/')

# Fallback：只有當沒有 products 區塊時才用 executableTarget 名稱
if [ -z "$BINARY_NAME" ]; then
    BINARY_NAME=$(grep -A2 'executableTarget' Package.swift | grep 'name:' | head -1 | sed 's/.*"\([^"]*\)".*/\1/')
fi

echo "Binary: $BINARY_NAME"
```

若 `BINARY_NAME` 為空，**停下來**請使用者確認 — 繼續往下做會寫壞路徑。

### Step 3: 取得當前版本

搜尋版本號來源（依優先順序）：

1. `Sources/*/Version.swift` — 找 `static let current = "x.x.x"` 或類似
2. 最近的版號 tag：只認 `v` 加數字開頭的 tag（下面的區塊）。走 IDD 的 repo 最近的 tag 常是 `idd-N-baseline`／`idd-N-verified`，`git describe` 不加 `--match` 會把它當成版本（#45）
3. 如果都沒有，預設 `0.1.0`，Step 4 詢問時說明這個值不是從 repo 讀到的

```bash
# Phase 0 Step 3 備援：Version.swift 讀不到版本時才跑（#45）。只認 v 加數字開頭的 tag，idd-* 等其他 tag 不算
TAG=$(git describe --tags --abbrev=0 --match 'v[0-9]*' 2>/dev/null)
CUR=${TAG#v}
case "$CUR" in
  ''|[!0-9]*|*[!0-9A-Za-z.+-]*) echo "→ Phase 0 Step 3: 找不到可用的版號 tag（v 加數字開頭、只含 0-9 A-Z a-z . + -）：目前版本預設 0.1.0" ;;
  *) echo "→ Phase 0 Step 3: 目前版本 ${CUR}（取自 tag ${TAG}）" ;;
esac
```

### Step 4: 確認新版本號

如果提供了 `$1`，使用該版本。否則用 AskUserQuestion 詢問，預設 patch bump。

**與帶它的 plugin 一律同號（#108）**：新版本號要大過這個 binary **和** 每一個帶它的 plugin 目前的 version（用下面 `plugin-release-check.sh ships` 找，再讀各自的 `plugin.json`）。例：binary 0.17.0、plugin 1.14.0，下一版至少是 1.14.1。只改了 plugin 的 skill 時也從這裡發版，binary 用新號碼重新發布一次。

---

## Phase 1: 更新版本與文檔（先於 build！）

### Step 1: 更新版本號

找到版本號所在的檔案並更新：

- `Sources/*/Version.swift` — 更新版本字串
- 其他可能的位置由 Step 0.3 決定

Phase 3 Step 1.5（`scripts/release-tag.sh`）會讀的版本來源是封閉列舉：`Sources/*/Version.swift` 的 `static let|var version|current`（可帶 `: String`）、`Sources/*/Server.swift` 的 `version: "…"`（字串必須是整個引數；只計以「數字.數字」開頭的字串，`"v1.2.3"`、`"dev"` 不算來源。檔案裡每個這種 `version:` 都算，不是套件版本的（例如回應結構的欄位）會讓發版停下——它是檔案裡唯一的 `version:` 時回 20（不一致），與真正的版本並存時回 21（兩個不同的值）：改成具名常數，或移出 Server.swift）、`mcpb/manifest.json`、`package.json`、`pyproject.toml`（或 hatch `path` 指到的檔案，照 hatch 自己的讀法）、`.claude-plugin/plugin.json` 或根目錄的 `plugin.json`。repo 裡有的都要改成同一個版本，漏改一個 Step 1.5 就會停止、不建 release（#42）。樹裡沒有任何版本字串（build 時才算）也可以，Step 1.5 會直接用這次的 `{version}`。Phase 3 Step 1 會把清單裡改過的檔案都 stage 進 release commit；改了 hatch `path` 指到的檔案時，那個檔案要自己 `git add`。

### Step 2: 更新 CHANGELOG.md

**先檢查是否已有 `[Unreleased]` 區塊**：

- **若有** `[Unreleased]` 區塊 → 把標題改成 `[{version}] - {date}`（promote 既有內容，避免重複）：
  ```
  ## [Unreleased]        →   ## [{version}] - {date}
  ```
- **若無** `[Unreleased]` 區塊 → 在 CHANGELOG.md 頂部新增：
  ```markdown
  ## [{version}] - {date}

  ### Added
  - ...

  ### Changed
  - ...

  ### Fixed
  - ...
  ```

在沒有 `[Unreleased]` 的情況下，用 AskUserQuestion 詢問變更摘要。

### Step 3: 更新 README.md（如適用）

如果 README.md 有 Version History 區塊，加入新版本。

**CLI 特化檢查項目**（逐一核對；任何有改動的都必須連動 README）：

| 改動 | README 需要同步的位置 |
|------|--------------------|
| 新增 / 移除 subcommand | Usage 表格、Examples section |
| 改 flag / 預設值翻轉 | Flag 說明表、所有範例命令 |
| 位置參數順序變 | 所有範例命令 |
| 新增外部依賴（如 playwright） | Prerequisites / Installation |
| 新增輸出格式 / format matrix 變動 | Format matrix / Supported Formats 表 |

### Step 3.5: CLI surface ↔ README 一致性檢查（🔴 BLOCKING）

規則見 `rules/tool-readme-sync.md`。

```bash
# 先 build，能跑 --help 再檢查
swift build -c release 2>/dev/null || cargo build --release 2>/dev/null || true

# 1. 抓實際 subcommand 集合
ACTUAL=$(./.build/release/$BINARY_NAME --help 2>&1 | awk '/SUBCOMMANDS|Subcommands|COMMANDS/{flag=1;next} /^$/{flag=0} flag && /^  [a-z]/{print $1}' | sort -u)

# 2. 抓 README 文件化的 subcommand（基於 $BINARY_NAME xxx 這種 pattern）
DOCUMENTED=$(grep -oE "$BINARY_NAME [a-z-]+" README.md | awk '{print $2}' | sort -u)

# 3. diff
diff <(echo "$ACTUAL") <(echo "$DOCUMENTED") && echo "✅ README subcommand 對齊" || echo "⚠️ README 與 --help 不一致"
```

**BLOCKING**：不一致就停止 deploy，要求先更新 README（或使用者明確覆蓋）。

### Step 3.6: GitHub repo About metadata audit（WARN，不 BLOCK）

規則見 `rules/tool-readme-sync.md` 的 GitHub Repo About Metadata 章節。

```bash
gh auth status >/dev/null 2>&1 || { echo "⚠️ gh 未登入，跳過"; exit 0; }

REPO_SLUG=$(gh repo view --json nameWithOwner -q .nameWithOwner 2>/dev/null)
[ -z "$REPO_SLUG" ] && { echo "⚠️ 非 GitHub repo 或無權限"; exit 0; }

# 1. Description 長度
DESC=$(gh repo view --json description -q .description)
DESC_LEN=${#DESC}
echo "Description ($DESC_LEN chars): $DESC"
[ "$DESC_LEN" -lt 50 ] && echo "⚠️ Description 太短（<50 chars）"

# 2. Description 是否提及主要 subcommand
MAJOR_SUBCMDS=$(./.build/release/$BINARY_NAME --help 2>&1 | awk '/SUBCOMMANDS|Subcommands|COMMANDS/{f=1;next} /^$/{f=0} f && /^  [a-z]/{print $1}' | head -3)
for s in $MAJOR_SUBCMDS; do
    echo "$DESC" | grep -qi "$s" || echo "💡 Description 未提到主要 subcommand: $s"
done

# 3. Topics
TOPIC_COUNT=$(gh repo view --json repositoryTopics -q '.repositoryTopics | length')
echo "Topics: $TOPIC_COUNT 個"
[ "$TOPIC_COUNT" -lt 5 ] && echo "⚠️ Topics 太少（$TOPIC_COUNT < 5）"
[ "$TOPIC_COUNT" -lt 15 ] && echo "💡 建議 15-20 個 topics（CLI 必備：cli, command-line-tool, swift/rust/go, macos/linux）"

# 4. Homepage
HOMEPAGE=$(gh repo view --json homepageUrl -q .homepageUrl)
[ -z "$HOMEPAGE" ] && echo "💡 建議設 Homepage = https://github.com/$REPO_SLUG/releases"
```

發現問題時用 AskUserQuestion 問要不要順手 `gh repo edit`。

---

## Phase 2: 編譯 Universal Binary

### Step 1: 清理舊 build

```bash
rm -rf .build 2>/dev/null || true
```

### Step 2: 編譯兩種架構

```bash
swift build -c release --arch arm64
swift build -c release --arch x86_64
```

### Step 3: 建立 Universal Binary

```bash
mkdir -p .release
lipo -create \
    .build/arm64-apple-macosx/release/$BINARY_NAME \
    .build/x86_64-apple-macosx/release/$BINARY_NAME \
    -output .release/$BINARY_NAME

# 清除 xattr 汙染（Dropbox 目錄 build 的 binary 帶 com.dropbox.attrs）
xattr -cr .release/$BINARY_NAME

# 重新簽名（lipo 破壞原始 code signature）
#
# 注意：這是 ad-hoc 簽名（`-` = 無 identity），**僅 macOS ≤ 25 dev path**。
# macOS 26 上 ad-hoc binary 無法觸發 TCC dialog；對外分發需走 Developer ID + notarization。
#
# **若 CLI 走 macOS 26 production path**：
#   1. 確認專案已裝簽章 pipeline（`scripts/sign-and-notarize.sh` 存在?）
#   2. 沒裝 → 提示使用者跑 `/harness-devtools:mcp-sign-pipeline`（CLI 同樣適用）
#   3. 已裝 + `DEVELOPER_ID` 已 export → 改呼叫 `./scripts/sign-and-notarize.sh .release/$BINARY_NAME`
#
if [ -f "scripts/sign-and-notarize.sh" ] && [ -n "${DEVELOPER_ID:-}" ]; then
    ./scripts/sign-and-notarize.sh .release/$BINARY_NAME
else
    codesign --force --sign - .release/$BINARY_NAME
    echo "⚠ ad-hoc signed: every build has another identity, so users have to grant permissions again after each update"
    echo "  Install the signing pipeline: /harness-devtools:mcp-sign-pipeline"
fi
```

### Step 4: 驗證 binary + 內嵌版本

```bash
file .release/$BINARY_NAME
lipo -info .release/$BINARY_NAME
.release/$BINARY_NAME version 2>/dev/null || .release/$BINARY_NAME --version 2>/dev/null
```

**預期**：
- `Mach-O universal binary with 2 architectures: [x86_64] [arm64]`
- 版本號顯示 `{version}`（如果顯示舊版本，表示 Phase 1 的 version bump 沒生效，**停下來檢查**）

### Step 5: 簽章身分檢查（#107，發布前必跑）

macOS 把權限（完全取用磁碟、行事曆等）連同**簽章身分**一起記住：識別碼加憑證。新版的身分變了，使用者原本給的權限就全部失效，而系統設定裡的開關仍然顯示開啟。這裡用 macOS 自己的比較方式，問新的 binary 符不符合上一個發布版的要求：

```bash
# 與建 release 同一個 repo：從推送的 remote 推導，不讓 gh 自己選（fork 工作流兩者可能不同）
OWNER_REPO=$(git config --get "remote.$(git config "branch.$(git branch --show-current).remote").url" | sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##')
printf '%s\n' "$OWNER_REPO" | grep -qxE '[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*' || { echo "✗ 從推送的 remote 推不出 github.com 的 owner/repo（還沒有 remote，或用了 ssh host alias）" >&2; exit 1; }
[ -n "$BINARY_NAME" ] || { echo "✗ BINARY_NAME 是空的（shell 變數不跨 Bash 呼叫：在同一個區塊裡先重新取得）" >&2; exit 1; }
bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/signing-identity.sh" released --repo "$OWNER_REPO" --asset "$BINARY_NAME" --new .release/$BINARY_NAME
echo "exit: $?"
```

| 結束碼 | 印出的字 | 做什麼 |
|---|---|---|
| 0 | `same` | 繼續 |
| 4 | `no-earlier` | 第一次發布，或上一版沒有固定的身分（ad-hoc）：照實回報那一行，繼續 |
| 3 | `changed` | **停下**。告訴使用者：發布之後，每個給過權限的人都要移除舊項目、重新加入（script 已印出步驟）。印的是 `lacks entitlements` 時，身分沒變，是簽章時漏了 `--entitlements`：修好重簽，不要照樣發布。其他常見原因是這次沒有用原本的憑證簽，或識別碼變了。用 AskUserQuestion 問「中止並修好簽章（預設）」或「照樣發布」；選照樣發布時，把印出的步驟寫進這一版的 CHANGELOG 與 release notes |
| 1 | `unknown`，或上面那一行 `✗` | **停下**，把原因告訴使用者。沒比到不等於沒變。唯一的例外：這個專案還沒有任何 GitHub remote（`git remote` 沒有輸出），那就沒有上一版可比，照實回報後繼續 |
| 2 | 用法說明 | 指令寫錯了：**停下**，改正後重跑 |

### Step 6: 閒置 CPU 檢查（#119）

只有會持續執行的模式（daemon、`watch`、`serve`、launchd 啟動的程式）要量。從 `--help` 與原始碼找；一個都沒有，就在完成報告寫「沒有常駐模式」，跳過這一步。每個模式各量一次。啟動它會改檔案或送出資料時，用測試用的設定：

```bash
xcrun swift "${CLAUDE_PLUGIN_ROOT:?}/scripts/check-cpu.swift" --run -- .release/<執行檔> <子指令> [參數…]
echo "exit: $?"
```

| 結束碼 | 做什麼 |
|---|---|
| 0 | 繼續，把那一行寫進完成報告 |
| 1 | **停下，不發布**。照 `${CLAUDE_PLUGIN_ROOT}/docs/idle-cpu.md` 找原因並修正，重新建置後再量。使用者看過數字、明說這一版照樣發布時才繼續，並把數字寫進 CHANGELOG |
| 2 | **停下**。沒有量到不等於通過：照印出的原因處理後重量。處理不了時說出原因，使用者明說照樣發布才繼續 |

---

## Phase 3: 發布到 GitHub

### Step 1: Commit + Push

**只 stage 本次 deploy 實際動過的檔案** — `git add -A` 會把使用者 working tree 裡無關的 modified files（例如 session-start hook 改的 `.claude/*`、`CLAUDE.md`）全部塞進 release commit，污染歷史。

```bash
# Phase 3 Step 1: stage Phase 1 改過的檔案——CHANGELOG、README，以及 Step 1.5 會讀的版本來源（封閉列舉，
# 與 Phase 1 Step 1 同一份），只限已追蹤且有修改的；untracked 的只收 CHANGELOG.md（Phase 1 Step 2 可能新建它）。
# 原本就存在、與這次無關的 untracked package.json 之類不會被收進來。不存在的路徑不會報錯
# （#42 verify 第 2–4 輪：原本只 stage Version.swift 與 CHANGELOG.md，其他來源的改動沒進 commit）。
# :(glob)：pathspec 的 * 預設會跨過 /，Sources/A/B/Version.swift 不是版本來源（#42 verify 第 8 輪）
{ git -c core.quotePath=false ls-files -m -- CHANGELOG.md README.md ':(glob)Sources/*/Version.swift' ':(glob)Sources/*/Server.swift' \
      mcpb/manifest.json package.json pyproject.toml .claude-plugin/plugin.json plugin.json
  git -c core.quotePath=false ls-files -o --exclude-standard -- CHANGELOG.md; } \
  | while IFS= read -r f; do git add -- "$f"; done

# 檢查 staging 內容，確認沒混進無關檔案
git diff --cached --stat

git commit -m "v{version}: {change-summary}"
git push origin main
```

如果 `git diff --cached --stat` 顯示了非預期的檔案，停下來檢查 — 可能是 working tree 本來就髒。

### Step 1.5: 在 release commit 打版號 tag（#42）

**先打 tag，再建 release。** 以前是讓 release API 帶 `target_commitish="main"`，由 GitHub 在建 release 那一刻的 remote main 上自動建 tag——那不保證是剛推的 commit，也沒有比對版號。現在由 `scripts/release-tag.sh`（四個發版 skill 共用）在推送後的 HEAD 打 `v{version}`：

- 版本從 commit 的內容讀，找得到的版本來源都要等於這次要發的 `{version}`（`--expect`）。
- 樹裡沒有版本、版本是 build 時才算出來的 repo（例如 safari-browser 由 `git describe` 算），就直接用 `{version}`。
- `Version.swift` 裡沒有 `static let|var version|current` 宣告時（例如只在 `run()` 裡 print 版本），不算版本來源；有宣告但值不是字串常值時停下（rc 21）。
- 打完確認 tag 在 release 要建的那個 GitHub repo 上，並且名稱就是 `v{version}`。
- **只在 remote 的預設 branch 上發版**：看的是目前 branch 追蹤的 upstream branch，不是本機 branch 名。feature branch 上打的 `v{version}` 會指向還沒合併的 commit，而且 tag 不會移動（#42 verify 第 2 輪）。
- owner/repo 從 upstream remote 的網址推出，只認 `github.com` 的網址；ssh host alias、GitHub Enterprise 會停下（不印網址，網址可能帶憑證）。

tag 名稱固定是 `v{version}`：安裝指令從 `releases/latest/download` 與 `releases/download/v{version}` 下載。Step 1 推送前若要向使用者確認，同一個確認要列出這個 tag。

代入 `{version}` 前先核對它只含 `0-9 A-Z a-z . + -`：值裡有單引號會先跳出字串，fence 裡的檢查就擋不到了（`git describe` 的備援值尤其要看，#45）。

```bash
VERSION='{version}'   # Phase 0 Step 4 決定的版本
case "$VERSION" in ''|*[!0-9A-Za-z.+-]*) echo "✗ Step 1.5: VERSION 未代入或不合法"; exit 1 ;; esac
HELPER="${CLAUDE_PLUGIN_ROOT}/scripts/release-tag.sh"   # 用不帶 :? 的寫法：skill 載入時會被代換成 plugin 路徑（#39）
[ -f "$HELPER" ] || { echo "✗ Step 1.5: 找不到 ${HELPER}（plugin 路徑沒有代換，或 cache 不完整）— 停止，不建 release"; exit 1; }
BRANCH=$(git branch --show-current)
REMOTE=$(git config "branch.$BRANCH.remote" 2>/dev/null)
case "$REMOTE" in ''|.) echo "✗ Step 1.5: $BRANCH 沒有指向 remote 的 upstream — 先 git push -u <remote> $BRANCH 再重跑這一步"; exit 1 ;; esac
git remote | grep -qxF -- "$REMOTE" || { echo "✗ Step 1.5: $BRANCH 的 upstream 不是這個 repo 設定過的 remote 名稱 — 停止，不建 release"; exit 1; }
[ "$(git rev-parse '@{u}')" = "$(git rev-parse HEAD)" ] || { echo "✗ Step 1.5: HEAD 與 upstream 不同（Step 1 沒推成功，或 fetch 之後 upstream 已經前進）— 停止，不建 release"; exit 1; }
UPSTREAM_BRANCH=$(git config "branch.$BRANCH.merge" 2>/dev/null); UPSTREAM_BRANCH=${UPSTREAM_BRANCH#refs/heads/}
DEFAULT=$(git ls-remote --symref "$REMOTE" HEAD 2>/dev/null | awk '/^ref:/{sub("refs/heads/","",$(2)); print $(2)}')
if [ -z "$DEFAULT" ] || [ "$UPSTREAM_BRANCH" != "$DEFAULT" ]; then
    echo "✗ Step 1.5: ${BRANCH} 追蹤的是 $REMOTE 的 ${UPSTREAM_BRANCH:-?}，不是預設 branch（${DEFAULT:-讀不到}）— 合併到預設 branch 後再發版；停止，不建 release"; exit 1
fi
# @{u} 是本機記錄的位置；remote 上那個 branch 實際指向哪裡要問 remote（#42 verify 第 7 輪）
LIVE=$(git ls-remote "$REMOTE" "refs/heads/$UPSTREAM_BRANCH" 2>/dev/null | awk -F'\t' -v r="refs/heads/$UPSTREAM_BRANCH" '$(2)==r{print $(1)}')
if [ -z "$LIVE" ] || [ "$LIVE" != "$(git rev-parse HEAD)" ]; then
    echo "✗ Step 1.5: $REMOTE 上的 ${UPSTREAM_BRANCH} 目前是 ${LIVE:-讀不到}，不是 HEAD：有人在 release commit 之後推了 commit，或 remote 被改寫。不要 pull 之後重跑這一步——這一步打在 HEAD，tag 會落在別人的 commit；先確認要發的是哪一個 commit。停止，不建 release"; exit 1
fi
OWNER_REPO=$(git config --get "remote.$REMOTE.url" | sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##')
printf '%s\n' "$OWNER_REPO" | grep -qxE '[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*' \
  || { echo "✗ Step 1.5: 從 remote $REMOTE 的網址推不出 github.com 的 owner/repo（ssh host alias、GitHub Enterprise 不支援）— 停止，不建 release"; exit 1; }
LINE=$(bash "$HELPER" --dir . --commit HEAD --name-style v --remote "$REMOTE" --expect "$VERSION"); RC=$?
echo "$LINE"
TAG=$(printf '%s\n' "$LINE" | sed -n 's/^RELEASE_TAG: [a-z-]* name=\([^ ]*\) .*/\1/p')
if [ "$RC" != 0 ] || [ "$TAG" != "v$VERSION" ]; then
    case "$RC" in
      10) echo "✗ Step 1.5: v$VERSION 已在別的 commit 上：這個版本發過，或上次發版推了 tag 之後中止。前者要先升版號；後者確認那個 tag 該不該留（刪 remote 上的 tag 由你決定）" ;;
      20) echo "✗ Step 1.5: 版本檔與 $VERSION 不一致（見上方各來源的值）— 回 Phase 1 Step 1 改成同一個版本" ;;
      21) echo "✗ Step 1.5: 有版本檔讀不出值（見上方的原因；pyproject.toml 需要 python3 3.11 以上，見 #48）— 修好後重跑這一步" ;;
      30) echo "✗ Step 1.5: tag 沒推成（見上方的原因：push URL 指向別的 repo 時先改 remote 設定，其他情況照上方的重跑指令）" ;;
      *)  echo "✗ Step 1.5: release-tag rc=${RC}、tag=${TAG:-?}（預期 v${VERSION}）" ;;
    esac
    echo "  停止，不建 release：沒有 tag 就建 release，GitHub 會在預設 branch 上自動建一個。"; exit 1
fi
# GitHub 上的那個 tag 必須就是剛推到 $REMOTE 的那一個（同一個 tag 物件），不只是同名（#42 verify 第 3 輪）
GH_TAG_OBJ=$(gh api "repos/$OWNER_REPO/git/ref/tags/$TAG" --jq .object.sha 2>/dev/null)
PUSHED_TAG_OBJ=$(git ls-remote "$REMOTE" "refs/tags/$TAG" 2>/dev/null | cut -f1)
if [ -z "$GH_TAG_OBJ" ] || [ "$GH_TAG_OBJ" != "$PUSHED_TAG_OBJ" ]; then
    echo "✗ Step 1.5: $OWNER_REPO 上的 ${TAG} 與推到 $REMOTE 的不是同一個 tag（或找不到）— tag 推到的 remote 與 release 的 repo 不是同一個？停止，不建 release"; exit 1
fi
echo "→ Step 1.5: $TAG 已在 ${OWNER_REPO}；Step 2 在同一個 repo 用這個 tag 建 release"
```

**沒有走到最後那行就不進 Step 2。**

### Step 2: 建立 GitHub Release

```bash
VERSION='{version}'   # 與 Step 1.5 同一個版本；代入前核對只含 0-9 A-Z a-z . + -
case "$VERSION" in ''|*[!0-9A-Za-z.+-]*) echo "✗ VERSION 未代入或不合法"; exit 1 ;; esac
# 與 Step 1.5 同一個 repo：從推送的 remote 推導，不讓 gh 自己選（#42 verify：fork 工作流兩者可能不同）
OWNER_REPO=$(git config --get "remote.$(git config "branch.$(git branch --show-current).remote").url" | sed -E 's#\.git$##; s#^(https?://([^/@]*@)?|ssh://([^/@]*@)?|[^/@:]+@)github\.com[:/]+##')
printf '%s\n' "$OWNER_REPO" | grep -qxE '[A-Za-z0-9_][A-Za-z0-9_.-]*/[A-Za-z0-9_][A-Za-z0-9_.-]*' || { echo "✗ 推不出 owner/repo — 先跑完 Step 1.5"; exit 1; }
gh api "repos/$OWNER_REPO/git/ref/tags/v$VERSION" --jq .object.sha >/dev/null || { echo "✗ $OWNER_REPO 上沒有 v$VERSION — 先跑完 Step 1.5"; exit 1; }

# 建立 Release：tag_name 用 Step 1.5 已推上去的 tag；tag 已存在時 GitHub 直接用它，不另外指定 commit（#42）
RELEASE_ID=$(gh api repos/$OWNER_REPO/releases --method POST \
  -f tag_name="v$VERSION" \
  -f name="v$VERSION" \
  -f body="{release-notes}" \
  -F draft=false \
  -F prerelease=false \
  --jq '.id')

echo "Release created: ID=$RELEASE_ID"

# 上傳 Binary（用 curl，支援進度條）
TOKEN=$(gh auth token)
curl -L -X POST \
  -H "Accept: application/vnd.github+json" \
  -H "Authorization: Bearer $TOKEN" \
  -H "Content-Type: application/octet-stream" \
  "https://uploads.github.com/repos/$OWNER_REPO/releases/$RELEASE_ID/assets?name=$BINARY_NAME" \
  --data-binary "@.release/$BINARY_NAME" \
  --progress-bar -o /dev/null -w "Upload: HTTP %{http_code}, %{size_upload} bytes\n"

# 驗證
gh release view "v$VERSION" --repo "$OWNER_REPO" --json assets --jq '.assets[] | "\(.name) (\(.size) bytes)"'
```

Release Notes 模板：

```markdown
## Install

\```bash
curl -fsSL https://github.com/{owner}/{repo}/releases/latest/download/{binary} -o ~/bin/{binary} && chmod +x ~/bin/{binary}
\```

---

{CHANGELOG 內容}
```

### Step 3: 安裝到本地

```bash
bash "${CLAUDE_PLUGIN_ROOT:?}/scripts/signing-identity.sh" install --from .release/$BINARY_NAME --to ~/bin/$BINARY_NAME
echo "exit: $?"
```

它換上新檔、保留原本的簽章，再與**先前安裝的那一份**比較（#107）。印出 `IDENTITY: changed`（exit 3）時，檔案已經裝好，但先前給它的權限都失效了：把印出的步驟原樣告訴使用者。印出 `lacks entitlements` 時是另一回事：身分沒變，是重建的檔少了權限宣告，使用者不必重新授權；用專案的 `Entitlements.plist` 重簽再裝一次。exit 1 是沒有裝成功，或沒有比成功，原因在那一行。exit 0 與 4 繼續。

驗證：

```bash
~/bin/$BINARY_NAME version 2>/dev/null || ~/bin/$BINARY_NAME --version 2>/dev/null
```

### Step 4: 清理

```bash
rm -rf .release
```

---

## Phase 3.5: 更新帶這個 binary 的 plugin（固定步驟，#108）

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
- **沒有印出任何一行，而且結束碼是 0**：這個 CLI 沒有對應的 plugin，直接到 Phase 4。
- **結束碼 3**：stderr 點名的 plugin 判定不出來，它們可能也帶這個 binary。告訴使用者名字並問他。名字與這個專案相同或相近的，當成**已經有 plugin**，照上面更新它。
- stderr 寫 `only the installed copy` 的 plugin：它存在，但這台電腦沒有它的原始碼 checkout，`plugin-update` 改不到它。告訴使用者，請他說明原始碼在哪裡；不要當成沒有 plugin。
- stderr 的 `not looked at` 那一行（每個 marketplace 幾個）：那些 plugin 的檔案不在這台電腦上，名字與來源也都沒指向這個 repo。寫進完成報告，不必問。
- **結束碼 1 或 2，或指令逾時**：不知道有沒有 plugin，不等於沒有。停下來告訴使用者原因。
- 使用者明說這次不要動 plugin 時照他的意思，並在完成報告寫明 plugin 仍指向舊版。

---

## Phase 4: 完成報告

```markdown
# CLI Deploy 完成

- **專案**: {project-name}
- **版本**: v{version}
- **Binary**: {binary-name} (universal: arm64 + x86_64)
- **Release**: https://github.com/{owner}/{repo}/releases/tag/v{version}
- **Tag**: v{version}（Step 1.5 的 `RELEASE_TAG:` 那一行：tagged 或 exists、commit）
- **本地**: ~/bin/{binary-name}

安裝指令（其他使用者）：
curl -fsSL https://github.com/{owner}/{repo}/releases/latest/download/{binary} -o ~/bin/{binary} && chmod +x ~/bin/{binary}
```

---

## 快速參考

### 版本號建議

| 變更類型 | 版本變更 | 範例 |
|---------|---------|------|
| 新功能 | MINOR +1 | 1.0.0 → 1.1.0 |
| Bug 修復 | PATCH +1 | 1.0.0 → 1.0.1 |
| 破壞性變更 | MAJOR +1 | 1.0.0 → 2.0.0 |

### 常見問題

| 問題 | 解決方案 |
|------|----------|
| Dropbox 衝突導致 build 失敗 | `rm -rf .build` 後重新編譯 |
| lipo 失敗 | 確認兩種架構都編譯成功 |
| gh release create 卡住 | 用 `gh api` + `curl` 分步驟上傳 |
| codesign 失敗 | 先修好憑證。改用 ad-hoc（`codesign --force --sign -`）會換掉簽章身分，使用者給過的權限全部失效（#107） |
| binary 版本號是舊的 | 確認 Phase 1 已更新 Version.swift 再 build（不能先 build 再 bump） |
