import Foundation

/// Signs the items of a manifest in their order: nested code first, the enclosing app last.
enum SignCommand {
    static func run(_ arguments: [String], system: System) throws -> CommandResult {
        let options = try Options(arguments, values: ["--manifest", "--identity"])
        let file = try options.file("--manifest")
        let identity = try options.required("--identity")
        let directory = file.deletingLastPathComponent()
        let manifest = try SigningManifest(Data(contentsOf: file), in: directory)

        // Every item is checked before the first signature: a wrong build must not use up a timestamp request.
        for item in manifest.items { try checkArchitectures(of: item, manifest.architectures, system, in: directory) }
        for item in manifest.items {
            var arguments = ["--force", "--sign", identity, "--identifier", item.identifier, "--options", "runtime", "--timestamp"]
            if let entitlements = item.entitlements { arguments += ["--entitlements", entitlements.filePath] }
            try system.require("/usr/bin/codesign", arguments + [item.url.filePath], in: directory, failure: "\(item.path)：簽章失敗")
        }
        for item in manifest.items { try verify(item, system, in: directory) }
        let lines = try manifest.items.map { item in
            let names = try entitlements(of: item, system, in: directory)
            return "已簽章並驗證：\(item.path)（\(item.identifier)）\n  權限：\(names.isEmpty ? "無" : names.joined(separator: "、"))"
        }
        return CommandResult(.ok, output: lines.joined(separator: "\n"))
    }

    /// Shown in the result: an app that lost its sandbox is still validly signed.
    private static func entitlements(of item: SigningManifest.Item, _ system: System, in directory: URL) throws -> [String] {
        let result = try system.require("/usr/bin/codesign", ["--display", "--entitlements", "-", "--xml", item.url.filePath],
                                        in: directory, failure: "\(item.path)：讀不到權限")
        let plist = try? PropertyListSerialization.propertyList(from: result.output, format: nil) as? [String: Any]
        return (plist ?? [:]).keys.sorted()
    }

    private static func checkArchitectures(of item: SigningManifest.Item, _ wanted: [String], _ system: System, in directory: URL) throws {
        let binary = try item.binary()
        let result = try system.require("/usr/bin/lipo", ["-archs", binary.filePath], in: directory, failure: "\(item.path)：讀不到架構")
        let actual = Set(String(decoding: result.output, as: UTF8.self).split(whereSeparator: \.isWhitespace).map(String.init))
        let missing = wanted.filter { !actual.contains($0) }
        guard missing.isEmpty else {
            throw CommandFailure(.failed, "\(item.path) 缺少架構 \(missing.joined(separator: "、"))，沒有簽任何項目。")
        }
    }

    private static func verify(_ item: SigningManifest.Item, _ system: System, in directory: URL) throws {
        try system.require("/usr/bin/codesign", ["--verify", "--all-architectures", "--strict", "--deep", item.url.filePath],
                           in: directory, failure: "\(item.path)：簽章無效")
        try system.require("/usr/bin/codesign", ["--verify", "--all-architectures", "-R", SigningRequirement.identifier(item.identifier), item.url.filePath],
                           in: directory, failure: "\(item.path)：簽章識別名稱不是 \(item.identifier)")
    }
}

struct SigningManifest {
    struct Item {
        let path: String
        let url: URL
        let identifier: String
        let entitlements: URL?

        /// The executable that carries the architectures: the file itself, or the main executable of a bundle.
        func binary() throws -> URL {
            guard url.isDirectory else { return url }
            for (info, executables) in [("Contents/Info.plist", "Contents/MacOS"), ("Resources/Info.plist", "")] {
                guard let data = try? Data(contentsOf: url.appending(path: info)),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let name = plist["CFBundleExecutable"] as? String else { continue }
                return executables.isEmpty ? url.appending(path: name) : url.appending(path: executables).appending(path: name)
            }
            throw CommandFailure(.usage, "\(path) 讀不到 CFBundleExecutable，不是可以簽章的項目。")
        }
    }

    let architectures: [String]
    let items: [Item]

    private struct File: Decodable {
        struct Item: Decodable {
            let path: String
            let identifier: String
            let entitlements: String?
        }
        let architectures: [String]
        let items: [Item]
    }

    /// Paths are relative to the manifest.
    init(_ data: Data, in directory: URL) throws {
        func fail(_ reason: String) -> CommandFailure { CommandFailure(.usage, "簽章清單無效：\(reason)") }
        guard let file = try? JSONDecoder().decode(File.self, from: data) else { throw fail("需要 architectures 與 items，每一項要有 path 與 identifier。") }
        try Self.checkKeys(data, fail)
        guard !file.architectures.isEmpty, !file.items.isEmpty else { throw fail("architectures 與 items 不能是空的。") }
        items = try file.items.map { item in
            let url = directory.appending(path: item.path).standardizedFileURL
            guard !item.path.isEmpty, url.exists, !url.isSymbolicLink else { throw fail("找不到 \(item.path)，或它是符號連結。") }
            guard SigningRequirement.isIdentifier(item.identifier) else { throw fail("\(item.path) 的識別名稱不正確。") }
            let entitlements = item.entitlements.map { directory.appending(path: $0).standardizedFileURL }
            if let entitlements, !entitlements.exists || entitlements.isDirectory { throw fail("找不到 entitlements：\(item.entitlements ?? "")") }
            return Item(path: item.path, url: url, identifier: item.identifier, entitlements: entitlements)
        }
        architectures = file.architectures
        for (index, item) in items.enumerated() {
            for later in items[(index + 1)...] {
                guard later.url.filePath != item.url.filePath else { throw fail("\(item.path) 列了兩次。") }
                guard !later.url.filePath.hasPrefix(item.url.filePath + "/") else {
                    throw fail("\(item.path) 要排在它的內容 \(later.path) 之後。")
                }
            }
        }
    }

    /// A misspelled "entitlements" must not become a signature without them.
    private static func checkKeys(_ data: Data, _ fail: (String) -> CommandFailure) throws {
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        let items = object["items"] as? [[String: Any]] ?? []
        let unknown = Set(object.keys).subtracting(["architectures", "items"])
            .union(items.flatMap { Set($0.keys).subtracting(["path", "identifier", "entitlements"]) })
        guard unknown.isEmpty else { throw fail("不認得的欄位 \(unknown.sorted().joined(separator: "、"))。") }
    }
}
