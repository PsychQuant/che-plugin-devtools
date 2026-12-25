import Foundation
@testable import AppTools

/// The plugin directory: app-tools/Tests/AppToolsTests/Support.swift is four levels below it.
let pluginDirectory = URL(filePath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
let templatesDirectory = pluginDirectory.appending(path: "templates/app", directoryHint: .isDirectory)
let catalogFile = templatesDirectory.appending(path: "question-catalog.json")

/// A temporary directory that is removed with the test.
final class Sandbox {
    let root: URL

    init() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appending(path: "app-tools-tests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    deinit { try? FileManager.default.removeItem(at: root) }

    @discardableResult
    func directory(_ path: String) throws -> URL {
        let url = root.appending(path: path, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func file(_ path: String, _ text: String = "") throws -> URL {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    func contents(_ path: String) throws -> String {
        try String(contentsOf: root.appending(path: path), encoding: .utf8)
    }

    func has(_ path: String) -> Bool { root.appending(path: path).exists }
}

func json(_ text: String) throws -> [String: Any] {
    try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any] ?? [:]
}

extension System {
    /// The real tools, with Xcode's intermediate files in the sandbox instead of the user's DerivedData.
    static func inside(_ sandbox: Sandbox) -> System {
        var system = System.live
        let derivedData = sandbox.root.appending(path: ".derived-data").filePath
        system.run = { executable, arguments, directory, environment in
            let extra = arguments.first == "xcodebuild" ? ["-IDECustomDerivedDataLocation=\(derivedData)"] : []
            return try Tool.run(URL(filePath: executable), arguments + extra, in: directory, environment: environment)
        }
        return system
    }
}

/// The commands a test ran, in order.
final class CommandLog {
    var commands: [[String]] = []
}
