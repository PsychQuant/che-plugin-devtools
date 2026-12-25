import Foundation

/// Exit codes shared by every subcommand.
public enum ToolStatus: Int32, Sendable {
    case ok = 0
    /// Nothing was found, or a question is still undecided.
    case incomplete = 1
    case usage = 2
    /// More than one candidate; they are listed and none is chosen.
    case ambiguous = 3
    /// A file or setting is missing, unreadable or invalid.
    case invalid = 4
    /// The decisions disagree with the code, or a tool that was run failed.
    case failed = 5
    /// The outcome is unknown. Check it before trying again.
    case unknown = 6
    /// Apple is still working on it.
    case processing = 7
}

public struct CommandResult: Equatable, Sendable {
    public let status: ToolStatus
    public let output: String
    public let errors: String

    init(_ status: ToolStatus, output: String = "", errors: String = "") {
        self.status = status
        self.output = Self.line(output)
        self.errors = Self.line(errors)
    }

    private static func line(_ text: String) -> String {
        text.isEmpty || text.hasSuffix("\n") ? text : text + "\n"
    }
}

/// Stops a command with an exit code and a message for the user.
struct CommandFailure: Error {
    let status: ToolStatus
    let message: String

    init(_ status: ToolStatus, _ message: String) {
        self.status = status
        self.message = message
    }
}

public enum AppToolsCommand {
    static let usage = """
    用法：app-tools <子指令>
      decisions find   [--from DIR]
      decisions check  --catalog FILE --project-dir DIR --platforms LIST
      decisions set    --catalog FILE --project-dir DIR --platforms LIST --key K --value JSON --reason TEXT
      decisions verify --catalog FILE --project-dir DIR --platforms LIST
      project-info     --project-dir DIR [--scheme NAME]
      new-project      --templates DIR --output DIR --name NAME --bundle-id ID --platforms LIST
                       [--display-name TEXT] [--launch-at-login]
      sign             --manifest FILE --identity ID
      notarize         --input DIR --output ZIP --profile NAME --state-dir DIR
      verify-zip       --zip FILE --sha256 HEX --team ID --bundle-id ID --version V
                       [--nested PATH --nested-bundle-id ID --nested-version V]
      testflight preflight --project-dir DIR --scheme NAME --platform ios|macos
      testflight export    （同上） --output-dir DIR [--allow-provisioning-updates]
      testflight upload    （同上） --file FILE --sha256 HEX
      testflight status    （同上） --build N [--wait-minutes M]
    LIST 以逗號分隔，例如 iOS,macOS。
    """

    public static func run(_ arguments: [String]) -> CommandResult { run(arguments, system: .live) }

    static func run(_ arguments: [String], system: System) -> CommandResult {
        do {
            switch arguments.first {
            case "decisions": return try DecisionsCommand.run(Array(arguments.dropFirst()))
            case "project-info": return try ProjectInfoCommand.run(Array(arguments.dropFirst()), system: system)
            case "new-project": return try NewProjectCommand.run(Array(arguments.dropFirst()))
            case "sign": return try SignCommand.run(Array(arguments.dropFirst()), system: system)
            case "notarize": return try NotarizeCommand.run(Array(arguments.dropFirst()), system: system)
            case "verify-zip": return try VerifyZipCommand.run(Array(arguments.dropFirst()), system: system)
            case "testflight": return try TestFlightCommand.run(Array(arguments.dropFirst()), system: system)
            case let name?: throw CommandFailure(.usage, "不認得的子指令：\(name)\n\(usage)")
            case nil: throw CommandFailure(.usage, usage)
            }
        } catch let failure as CommandFailure {
            return CommandResult(failure.status, errors: failure.message)
        } catch {
            return CommandResult(.invalid, errors: error.localizedDescription)
        }
    }
}

/// `--name value` pairs and `--flag` switches. Unknown, repeated and valueless options are refused.
struct Options {
    private let values: [String: String]
    private let flags: Set<String>

    init(_ arguments: [String], values allowed: Set<String>, flags allowedFlags: Set<String> = []) throws {
        var values: [String: String] = [:]
        var flags: Set<String> = []
        var rest = arguments[...]
        while let option = rest.popFirst() {
            let isNew: Bool
            if allowedFlags.contains(option) {
                isNew = flags.insert(option).inserted
            } else if allowed.contains(option) {
                guard let value = rest.popFirst() else { throw CommandFailure(.usage, "\(option) 需要一個值。") }
                isNew = values.updateValue(value, forKey: option) == nil
            } else {
                throw CommandFailure(.usage, "不認得的引數：\(option)")
            }
            guard isNew else { throw CommandFailure(.usage, "\(option) 只能給一次。") }
        }
        self.values = values
        self.flags = flags
    }

    func optional(_ name: String) -> String? { values[name] }
    func has(_ flag: String) -> Bool { flags.contains(flag) }

    func required(_ name: String) throws -> String {
        guard let value = values[name], !value.isEmpty else { throw CommandFailure(.usage, "缺少 \(name)。") }
        return value
    }

    func directory(_ name: String) throws -> URL {
        let path = try required(name)
        let url = URL(filePath: path, directoryHint: .isDirectory).standardizedFileURL
        guard url.isDirectory else { throw CommandFailure(.usage, "\(name) 不是資料夾：\(path)") }
        return url
    }

    func file(_ name: String) throws -> URL {
        let path = try required(name)
        let url = URL(filePath: path).standardizedFileURL
        guard url.exists, !url.isDirectory else { throw CommandFailure(.usage, "\(name) 不是檔案：\(path)") }
        return url
    }

    func platforms() throws -> Set<Platform> {
        let names = try required("--platforms").split(separator: ",", omittingEmptySubsequences: false)
        return try Set(names.map { name in
            guard let platform = Platform(rawValue: name.trimmingCharacters(in: .whitespaces)) else {
                throw CommandFailure(.usage, "不認得的平台：\(name)。可用的是 \(Platform.allCases.map(\.rawValue).joined(separator: "、"))。")
            }
            return platform
        })
    }
}

public enum Platform: String, Codable, CaseIterable, Sendable {
    case iOS, macOS, tvOS, watchOS, visionOS
}

extension URL {
    /// Follows symbolic links, so a linked project folder is accepted.
    var isDirectory: Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: filePath, isDirectory: &isDirectory) && isDirectory.boolValue
    }
    var isSymbolicLink: Bool { (try? resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == true }
    var exists: Bool { FileManager.default.fileExists(atPath: path(percentEncoded: false)) }
    var filePath: String {
        let text = path(percentEncoded: false)
        return text.count > 1 && text.hasSuffix("/") ? String(text.dropLast()) : text
    }
}
