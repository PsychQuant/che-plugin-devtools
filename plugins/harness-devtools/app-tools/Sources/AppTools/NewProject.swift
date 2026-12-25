import Foundation

/// Creates an app project from the templates. Everything is checked before the first file is written.
enum NewProjectCommand {
    private struct File {
        let path: String
        let contents: String
    }

    static func run(_ arguments: [String], searchPath: String? = ProcessInfo.processInfo.environment["PATH"]) throws -> CommandResult {
        let options = try Options(arguments, values: ["--templates", "--output", "--name", "--bundle-id", "--platforms", "--display-name"],
                                  flags: ["--launch-at-login"])
        let files = try files(options)
        let output = URL(filePath: try options.required("--output"), directoryHint: .isDirectory).standardizedFileURL
        guard let xcodegen = Tool.locate("xcodegen", path: searchPath) else {
            throw CommandFailure(.invalid, "找不到 xcodegen，沒有寫任何檔案。請先安裝：brew install xcodegen")
        }
        try checkIsFree(output, for: files)
        for file in files { try write(file, in: output) }

        let result = try Tool.run(xcodegen, ["generate", "--quiet"], in: output)
        guard result.status == 0 else {
            throw CommandFailure(.failed, "xcodegen 失敗（結束碼 \(result.status)），已寫入的檔案留在 \(output.filePath)：\n"
                + result.errors + String(decoding: result.output, as: UTF8.self))
        }
        let created = files.map(\.path) + AppRoot.xcodeProjects(in: output).map(\.lastPathComponent)
        return CommandResult(.ok, output: created.joined(separator: "\n"))
    }

    private static func files(_ options: Options) throws -> [File] {
        let name = try options.required("--name")
        guard name.wholeMatch(of: /[A-Za-z][A-Za-z0-9]*/) != nil else {
            throw CommandFailure(.usage, "--name 只能用英文字母與數字，並以字母開頭。要顯示的名稱用 --display-name。")
        }
        let bundleID = try options.required("--bundle-id")
        guard bundleID.wholeMatch(of: /[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+/) != nil else {
            throw CommandFailure(.usage, "--bundle-id 不合格式：\(bundleID)")
        }
        let platforms = try options.platforms()
        guard platforms.isSubset(of: [.iOS, .macOS]) else { throw CommandFailure(.usage, "專案範本只支援 iOS 與 macOS。") }
        let displayName = options.optional("--display-name") ?? name
        // "$" would be expanded by Xcode.
        guard !displayName.isEmpty, !displayName.contains(where: { $0.isNewline || $0 == "$" }) else {
            throw CommandFailure(.usage, "--display-name 不能是空白，也不能有換行或 $。")
        }
        let launchAtLogin = options.has("--launch-at-login")
        guard !launchAtLogin || platforms.contains(.macOS) else { throw CommandFailure(.usage, "--launch-at-login 只適用於 macOS。") }

        let templates = try options.directory("--templates")
        func template(_ path: String) throws -> String {
            do { return try String(contentsOf: templates.appending(path: path), encoding: .utf8) } catch {
                throw CommandFailure(.usage, "讀不到範本 \(path)：\(error.localizedDescription)")
            }
        }
        let replacements = [
            "SETTINGS_SCENE": launchAtLogin ? try template("project/SettingsScene.swift.template") : "",
            "PLATFORMS": Platform.allCases.filter(platforms.contains).map(\.rawValue).joined(separator: ", "),
            "BUNDLE_ID": bundleID,
            "NAME": name,
            // A JSON string is also a YAML string.
            "DISPLAY_NAME": try JSON.text(displayName).trimmingCharacters(in: .newlines)
        ]
        func filled(_ path: String) throws -> String {
            try template(path).replacing(/{{([A-Z_]+)}}/) { replacements[String($0.output.1)] ?? String($0.output.0) }
        }
        var files = [
            File(path: "project.yml", contents: try filled("project/project.yml.template")),
            File(path: "\(name)/\(name)App.swift", contents: try filled("project/App.swift.template")),
            File(path: "\(name)/ContentView.swift", contents: try filled("project/ContentView.swift.template"))
        ]
        if launchAtLogin {
            files += try ["LoginItem.swift", "LaunchAtLoginToggle.swift"].map {
                File(path: "\(name)/\($0)", contents: try template("launch-at-login/\($0)"))
            }
        }
        return files
    }

    private static func checkIsFree(_ output: URL, for files: [File]) throws {
        guard !output.exists || output.isDirectory else { throw CommandFailure(.invalid, "\(output.filePath) 不是資料夾。") }
        guard !AppRoot.isXcodeRoot(output), !AppRoot.isPackage(output) else {
            throw CommandFailure(.invalid, "\(output.filePath) 已經有 Xcode 專案或 Swift package，沒有寫任何檔案。")
        }
        let folders = Set(files.map { ($0.path as NSString).deletingLastPathComponent }).subtracting([""])
        let blocked = folders.sorted().filter { output.appending(path: $0).exists && !output.appending(path: $0).isDirectory }
        let taken = blocked + files.map(\.path).filter { output.appending(path: $0).exists || output.appending(path: $0).isSymbolicLink }
        guard taken.isEmpty else {
            throw CommandFailure(.invalid, "已經有同名的檔案，沒有寫任何檔案：\(taken.joined(separator: "、"))")
        }
    }

    private static func write(_ file: File, in output: URL) throws {
        let url = output.appending(path: file.path)
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(file.contents.utf8).write(to: url, options: .withoutOverwriting)
        } catch {
            throw CommandFailure(.failed, "寫不進 \(url.filePath)：\(error.localizedDescription)")
        }
    }
}
