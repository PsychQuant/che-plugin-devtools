---
name: mcp-new-app
description: |
  互動式建立新 MCP Server 專案骨架，支援 Swift / Python / TypeScript：收集專案資訊、建立目錄結構、設定 git 與 MCPB 打包配置。
  與鄰近 skill 的分工：建好之後用 mcp-deploy 編譯發布到 GitHub Release、用 mcp-publish 上架到官方 MCP Registry。需要 Developer ID 簽章的走 mcp-sign-pipeline。
argument-hint: [project-name]
allowed-tools: Write, Read, Bash(mkdir:*), Bash(git:*), Bash(chmod:*), Bash(swift:*), Bash(xcrun:*), Bash(npm:*), Bash(npx:*), Bash(node:*), Bash(python:*), Bash(uv:*), Bash(gh:*), Glob, WebFetch, AskUserQuestion, mcp__plugin_livedocs_livedocs__latest_version, mcp__plugin_livedocs_livedocs__fetch_docs
disable-model-invocation: true
---

# MCP New App - 建立新 MCP 專案

互動式建立完整的 MCP Server 專案結構。

**部署專案請用 `/harness-devtools:mcp-deploy`**

## 參數

- `$1` = 專案名稱（可選，如 `che-notes-mcp`）

---

## Step 0: Bootstrap Stage Task List（強制）

**動任何事之前**先用 `TaskCreate` 建 todo list：

```
TaskCreate(name="collect_info", description="Phase 0: 確認專案名稱 + 收集資訊 + 確認位置")
TaskCreate(name="look_up_current", description="Phase 0.5: 用 livedocs 讀官方 README，查套件名稱、最新版本與寫法")
TaskCreate(name="create_structure", description="Phase 1: 建立專案結構（Package.swift + Sources + Tests + mcpb）")
TaskCreate(name="setup_git_and_mcpb", description="Phase 2: Git init + .gitignore + .gitattributes + mcpb/manifest + PRIVACY + README + CHANGELOG + LICENSE")
TaskCreate(name="check_idle_cpu", description="Phase 2.5: 建置骨架，量閒置 60 秒的 CPU，門檻 0.01%（#119）")
TaskCreate(name="report", description="Phase 3: 完成報告")
```

完成每一步立即 `TaskUpdate → completed`。**靜默完成 = 違規**。

---

## Phase 0: 收集專案資訊

### Step 1: 確認專案名稱

如果沒有提供 `$1`，使用 AskUserQuestion 詢問：

**專案名稱規則**：
- 格式：`{prefix}-{name}-mcp`（如 `che-notes-mcp`）
- 小寫字母、數字、連字號
- 建議以 `mcp` 結尾

### Step 2: 收集專案資訊

使用 AskUserQuestion 詢問以下資訊：

1. **顯示名稱**（如 `Notes Manager`）
2. **簡短描述**（一句話說明功能）
3. **選擇語言**：
   - Swift（推薦，適合 macOS 原生整合）
   - Python（適合快速開發、跨平台）
   - TypeScript（適合 Node.js 生態系）

### Step 3: 確認專案位置

預設位置：主 umbrella `~/Developer/che-mcps/{project-name}`。
既有專案的解析一律經 `scripts/resolve-mcp-project.sh`（它同時涵蓋 `~/Developer/che-msg/` 與 `~/Developer/` 下的獨立專案），不要寫死路徑。

---

## Phase 0.5: 現查版本與寫法

**這個 skill 不寫任何依賴的版本號，也不憑記憶寫 SDK 的 API。** 兩者都會過期，而且過期時看不出來：套件改名之後，舊名稱仍然查得到「最新版」。所以順序固定，先讀官方 README，再查版本：

| 語言 | 官方 README | 套件 |
|---|---|---|
| Swift | `https://raw.githubusercontent.com/PsychQuant/che-mcp-kit-swift/main/README.md` | 它帶入官方的 swift-sdk |
| Python | `https://raw.githubusercontent.com/modelcontextprotocol/python-sdk/main/README.md` | README 的安裝指令寫的那一個 |
| TypeScript | `https://raw.githubusercontent.com/modelcontextprotocol/typescript-sdk/main/README.md` | README 的安裝指令寫的那一個 |

1. 用 livedocs 的 `fetch_docs` 讀 README。確認讀到的是目前的穩定版，不是預覽版；README 說套件改名或換了主版本時，照它說的。
2. 記下：套件名稱、最低的語言版本、最小的 server 範例。
3. 版本：Python 與 TypeScript 由 `uv add`、`npm install` 自己選最新的，不用填。Swift 要填進 `Package.swift`，見 A2。要確認時用 livedocs 的 `latest_version`。

沒有安裝 livedocs 時，README 改用 WebFetch 讀。兩種都讀不到就停下來告訴使用者，不要照記憶寫。

---

## Phase 1: 建立專案結構

根據選擇的語言，建立對應的專案結構。

### 通用目錄結構

```bash
mkdir -p {project-path}
mkdir -p {project-path}/mcpb/server
mkdir -p {project-path}/docs
```

### 語言 A: Swift 專案

#### A1: 建立目錄結構

```bash
mkdir -p {project-path}/Sources/{ProjectName}
mkdir -p {project-path}/Sources/{ProjectName}Core
mkdir -p {project-path}/Tests/{ProjectName}Tests
```

#### A2: Package.swift

SDK 由 [che-mcp-kit-swift](https://github.com/PsychQuant/che-mcp-kit-swift) 帶入，專案不直接依賴 swift-sdk。三個值現查，不沿用別的專案的：

```bash
KIT=$(gh api repos/PsychQuant/che-mcp-kit-swift/releases/latest --jq .tag_name) && echo "kit-version: ${KIT#v}"
gh api "repos/PsychQuant/che-mcp-kit-swift/contents/Package.swift?ref=$KIT" -H 'Accept: application/vnd.github.raw' | grep -E 'swift-tools-version|\.macOS'
```

`{tools-version}` 與 `{macos}` 用第二個指令印出的值：專案的最低需求不能比它低。

```swift
// swift-tools-version: {tools-version}
import PackageDescription

let package = Package(
    name: "{ProjectName}",
    platforms: [.macOS(.v{macos})],
    products: [
        .library(name: "{ProjectName}Core", targets: ["{ProjectName}Core"])
    ],
    dependencies: [
        .package(url: "https://github.com/PsychQuant/che-mcp-kit-swift.git", .upToNextMinor(from: "{kit-version}"))
    ],
    targets: [
        .target(
            name: "{ProjectName}Core",
            dependencies: [.product(name: "CheMCPKit", package: "che-mcp-kit-swift")],
            path: "Sources/{ProjectName}Core"
        ),
        .executableTarget(
            name: "{ProjectName}",
            dependencies: ["{ProjectName}Core"],
            path: "Sources/{ProjectName}"
        ),
        .testTarget(
            name: "{ProjectName}Tests",
            dependencies: ["{ProjectName}Core"],
            path: "Tests/{ProjectName}Tests"
        )
    ]
)
```

以下的程式是架構的範例。和 Phase 0.5 讀到的 README 不同時，以 README 為準；建置不過時讀它指向的升級指南，不要退回舊版。

#### A3: main.swift

```swift
// Sources/{ProjectName}/main.swift
import {ProjectName}Core

await {ProjectName}Server().run()
```

#### A4: Server.swift

```swift
// Sources/{ProjectName}Core/Server.swift
import CheMCPKit

/// An actor: requests can arrive at the same time, and tools take turns between their `await`s.
public actor {ProjectName}Server {
    private let server = Server(
        name: "{project-name}",
        version: "0.1.0",
        capabilities: .init(tools: .init())
    )

    public init() {}

    /// Serves standard input and output until the input ends, and then ends the process.
    public func run() async -> Never {
        await server.setHandler(for: ListTools.self) { _, _ in
            ListTools.Result(tools: Self.tools)
        }
        await server.setHandler(for: CallTool.self) { params, _ in
            try await self.call(params)
        }
        await StdioServer.run(server)
    }

    // MARK: - Tool Definitions

    static let tools: [Tool] = [
        Tool(
            name: "hello_world",
            description: "A simple hello world tool",
            inputSchema: .object([
                "type": .string("object"),
                "properties": .object([
                    "name": .object([
                        "type": .string("string"),
                        "description": .string("Name to greet")
                    ])
                ]),
                "required": .array([])
            ])
        )
    ]

    // MARK: - Tool Calls

    func call(_ params: CallTool.Parameters) async throws -> CallTool.Result {
        switch params.name {
        case "hello_world":
            let name = params.arguments?["name"]?.stringValue ?? "World"
            return CallTool.Result(content: [.text("Hello, \(name)!")], isError: false)
        default:
            return CallTool.Result(content: [.text("Unknown tool: \(params.name)")], isError: true)
        }
    }
}
```

#### A5: 測試

```swift
// Tests/{ProjectName}Tests/ServerTests.swift
import Testing
@testable import {ProjectName}Core

@Test func toolsAreListed() {
    #expect({ProjectName}Server.tools.map(\.name) == ["hello_world"])
}
```

---

### 語言 B: Python 專案

#### B1: 建立目錄結構

```bash
mkdir -p {project-path}/src/{project_name}
```

#### B2: pyproject.toml

`requires-python` 用 README 寫的最低版本。`dependencies` 留空，由後面的 `uv add` 填：

```toml
[build-system]
requires = ["hatchling"]
build-backend = "hatchling.build"

[project]
name = "{project-name}"
version = "0.1.0"
description = "{description}"
requires-python = ">={README 寫的最低版本}"
dependencies = []

[project.scripts]
{project-name} = "{project_name}.server:main"
```

```bash
cd {project-path} && touch src/{project_name}/__init__.py      # 先有這個檔案，uv add 才建得出專案
uv add <README 寫的套件>     # 沒有 uv 時：pip install，再把裝到的版本寫成下限
```

#### B3: server.py

`src/{project_name}/__main__.py` 匯入 `server.main` 並執行它。

`src/{project_name}/server.py` 照 README 最小的 server 範例寫，不要用這裡沒有寫出來的記憶。內容要有：

- 名稱是 `{project-name}` 的 server，走標準輸入輸出
- 一個 `hello_world` 工具：選填的文字參數 `name`，回覆 `Hello, <name>!`，沒給時用 `World`
- `main()` 函式，啟動 server

---

### 語言 C: TypeScript 專案

#### C1: 建立目錄結構

```bash
mkdir -p {project-path}/src
```

#### C2: package.json

依賴不寫在這裡，下一步由 `npm install` 填：

```json
{
  "name": "{project-name}",
  "version": "0.1.0",
  "description": "{description}",
  "type": "module",
  "main": "dist/index.js",
  "scripts": {
    "build": "tsc",
    "start": "node dist/index.js"
  }
}
```

```bash
cd {project-path} && npm install <README 寫的套件> <README 的範例用到的其他套件> && npm install -D typescript @types/node
npx tsc --init --rootDir src --outDir dist --module nodenext --target es2023 --strict --skipLibCheck
```

`tsconfig.json` 由裝到的 `tsc` 產生，選項才會跟著它的版本。產生的 `types` 是空的時候，加上 `"node"`。

#### C3: index.ts

`src/index.ts` 照 README 最小的 server 範例寫，不要用這裡沒有寫出來的記憶。內容要有：

- 名稱是 `{project-name}`、版本 `0.1.0` 的 server，走標準輸入輸出
- 一個 `hello_world` 工具：選填的文字參數 `name`，回覆 `Hello, <name>!`，沒給時用 `World`

---

## Phase 2: 設定 Git 和 MCPB

### Step 1: 初始化 Git

```bash
cd {project-path}
git init
```

### Step 2: .gitignore

根據語言建立對應的 .gitignore：

**Swift**:
```
.build/
.swiftpm/
Package.resolved
*.xcodeproj
*.xcworkspace
DerivedData/
```

**Python**:
```
__pycache__/
*.py[cod]
.venv/
venv/
dist/
*.egg-info/
```

**TypeScript**:
```
node_modules/
dist/
*.js.map
```

### Step 3: .gitattributes（LFS 設定）

```
*.mcpb filter=lfs diff=lfs merge=lfs -text
mcpb/server/* filter=lfs diff=lfs merge=lfs -text
*.png filter=lfs diff=lfs merge=lfs -text binary
```

```bash
git lfs install
git add .gitattributes
```

### Step 4: mcpb/manifest.json

**重要**：MCPB 0.3 規範對欄位格式有嚴格要求，錯誤會導致 Claude Desktop 顯示 "Invalid manifest"。

```json
{
  "manifest_version": "0.3",
  "name": "{project-name}",
  "version": "0.1.0",
  "description": "{description}",
  "author": {
    "name": "Che Cheng"
  },
  "license": "MIT",
  "homepage": "https://github.com/kiki830621/{project-name}",
  "repository": {
    "type": "git",
    "url": "https://github.com/kiki830621/{project-name}"
  },
  "server": {
    "type": "binary",
    "entry_point": "server/{BinaryName}",
    "mcp_config": {
      "command": "$DIRNAME/server/{BinaryName}",
      "args": [],
      "env": {}
    }
  },
  "keywords": []
}
```

**不要使用的欄位**（會被拒絕）：
- ~~`id`~~ - 使用 `name` 即可
- ~~`platforms`~~ - 不支援
- ~~`capabilities`~~ - 不支援
- ~~`display_name`~~ - 不支援
- ~~`tools`~~ - 不支援（工具從 Server 動態取得）

### Step 5: mcpb/PRIVACY.md

```markdown
# Privacy Policy

## Data Collection

This MCP server:
- Runs entirely locally on your Mac
- Does not collect or transmit any personal data
- Does not connect to external servers
- Only accesses local system resources as required for functionality

## Data Storage

No data is stored by this extension beyond what is necessary for its operation.

## Third-Party Services

This extension does not use any third-party services.

## Contact

For questions about this privacy policy, please open an issue at:
https://github.com/kiki830621/{project-name}/issues
```

### Step 6: README.md

```markdown
# {project-name}

{description}

## Installation

### Claude Code CLI

```bash
mkdir -p ~/bin
# Download binary from releases
chmod +x ~/bin/{BinaryName}
claude mcp add --scope user --transport stdio {project-name} -- ~/bin/{BinaryName}
```

## Tools

| Tool | Description |
|------|-------------|
| `hello_world` | A simple hello world tool |

## License

MIT
```

### Step 7: CHANGELOG.md

```markdown
# Changelog

## [0.1.0] - {date}

### Added
- Initial release
- `hello_world` tool
```

### Step 8: LICENSE

```
MIT License

Copyright (c) {year} Che Cheng

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
```

---

## Phase 2.5: 建置並量閒置 CPU（#119）

每個開著的 session 各啟動一份 server，所以一開始就要是安靜的。骨架還沒有功能，這時超過門檻，原因就在 SDK 的版本或傳輸層。照所選的語言建置，再量：

```bash
xcrun swift "${CLAUDE_PLUGIN_ROOT:?}/scripts/check-cpu.swift" --mcp -- <建置出來的執行檔，或啟動指令>
echo "exit: $?"
```

結束碼 1 時照 `${CLAUDE_PLUGIN_ROOT}/docs/idle-cpu.md` 找原因並修好，再往下。結束碼 2 是沒有量到（多半是骨架啟動失敗），先修好啟動。把印出的那一行寫進完成報告。

---

## Phase 3: 完成報告

### 顯示建立的檔案清單

```markdown
# MCP 專案建立完成

## 專案資訊
- 名稱: {project-name}
- 語言: Swift / Python / TypeScript
- 位置: {project-path}

## 建立的檔案

### 核心檔案
- [ ] Package.swift / pyproject.toml / package.json
- [ ] Server 程式碼

### Git 設定
- [ ] .gitignore
- [ ] .gitattributes (LFS)

### MCPB 套件（用於 Claude Desktop Extension Marketplace）
- [ ] mcpb/manifest.json    - 套件 metadata
- [ ] mcpb/PRIVACY.md       - 隱私政策
- [ ] mcpb/server/          - Binary 存放目錄
- [ ] mcpb/{project}.mcpb   - 打包後的套件檔（部署時產生）

### 文件
- [ ] README.md
- [ ] CHANGELOG.md
- [ ] LICENSE

## 下一步

1. **編輯 Server 程式碼**，加入你的功能
2. **測試編譯**：
   - Swift: `swift build`
   - Python: `pip install -e .`
   - TypeScript: `npm install && npm run build`
3. **若 MCP 會用到 macOS 隱私 API**（EventKit / AppleEvents / Photos / Mic / Camera / Full Disk Access）→ **裝簽章 pipeline**：使用 `/harness-devtools:mcp-sign-pipeline`
   - macOS 26 的 TCC 不再對 ad-hoc 簽章的 binary 開放 permission dialog；若要 outside-MAS distribution 必須走 Developer ID + hardened runtime + notarization
   - 此 skill 會自動把 `scripts/sign-and-notarize.sh` + `Makefile release-signed` + `Sources/<Target>/Entitlements.plist` + README + CHANGELOG 補進你新建的 MCP
   - 純檔案 I/O / HTTP / 字串處理 MCP 不需要（簽章只影響 Gatekeeper warning，不影響功能）
4. **加計時器、輪詢或背景工作之後**，用 `/harness-devtools:mcp-check-cpu` 再量一次
5. **部署**：使用 `/harness-devtools:mcp-deploy`
   - 會自動編譯、打包 .mcpb、發布到 GitHub Release
   - 若已裝 sign-pipeline，可用 `make release-signed` 跑 signed release（macOS 26 必要）
```

---

## 快速參考

### 命名轉換

| 輸入 | 專案名 | Binary 名 | 類別名 |
|------|--------|-----------|--------|
| `che-notes-mcp` | `che-notes-mcp` | `CheNotesMCP` | `CheNotesMCPServer` |
| `my-tool-mcp` | `my-tool-mcp` | `MyToolMCP` | `MyToolMCPServer` |

### 語言選擇建議

| 情境 | 推薦語言 |
|------|----------|
| macOS 原生整合（AppleScript, EventKit） | Swift |
| 快速原型開發 | Python |
| Node.js 生態系整合 | TypeScript |
| 跨平台需求 | Python / TypeScript |
