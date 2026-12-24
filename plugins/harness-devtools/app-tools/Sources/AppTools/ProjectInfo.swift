import Foundation

enum ProjectInfoCommand {
    static func run(_ arguments: [String], system: System) throws -> CommandResult {
        let options = try Options(arguments, values: ["--project-dir", "--scheme"])
        let project = try XcodeProject(in: options.directory("--project-dir"), system: system)
        let schemes = try project.schemes()
        let scheme: String
        if let wanted = options.optional("--scheme") {
            guard schemes.contains(wanted) else {
                throw CommandFailure(.usage, "沒有 scheme「\(wanted)」。可用的是：\(schemes.joined(separator: "、"))")
            }
            scheme = wanted
        } else {
            guard schemes.count < 2 else {
                return CommandResult(.ambiguous, output: schemes.joined(separator: "\n"), errors: "有 \(schemes.count) 個 scheme，請以 --scheme 指定。")
            }
            guard let only = schemes.first else { throw CommandFailure(.invalid, "\(project.name) 沒有 scheme。") }
            scheme = only
        }
        return CommandResult(.ok, output: try ProjectInfo(buildSettings: project.buildSettings(scheme: scheme), scheme: scheme).json())
    }
}

/// The only `.xcodeproj` of a directory.
struct XcodeProject {
    let directory: URL
    let name: String
    private let system: System

    init(in directory: URL, system: System) throws {
        let projects = AppRoot.xcodeProjects(in: directory)
        guard let project = projects.first, projects.count == 1 else {
            if projects.isEmpty, directory.appending(path: "project.yml").exists {
                throw CommandFailure(.invalid, "只有 project.yml，還沒有 .xcodeproj。請先執行 xcodegen generate。")
            }
            throw CommandFailure(.invalid, projects.isEmpty ? "\(directory.filePath) 沒有 .xcodeproj。"
                : "有 \(projects.count) 個 .xcodeproj：\(projects.map(\.lastPathComponent).joined(separator: "、"))")
        }
        self.directory = directory
        self.system = system
        name = project.lastPathComponent
    }

    func schemes() throws -> [String] { try ProjectInfo.schemes(from: xcodebuild(["-list", "-json", "-project", name])) }

    /// `options` come first: with `archive` and a destination, these are the settings of that archive.
    func buildSettings(scheme: String, options: [String] = []) throws -> Data {
        try xcodebuild(["-showBuildSettings", "-json", "-project", name, "-scheme", scheme] + options)
    }

    private func xcodebuild(_ arguments: [String]) throws -> Data {
        let result = try system.run("/usr/bin/xcrun", ["xcodebuild"] + arguments, directory, nil)
        guard result.status == 0 else {
            throw CommandFailure(.invalid, "xcodebuild \(arguments[0]) 失敗（結束碼 \(result.status)）：\n\(result.errors)")
        }
        return result.output
    }
}

/// What Xcode knows about an app. These values are read each time and never stored.
struct ProjectInfo: Codable, Equatable {
    let bundleID: String
    let version: String
    let build: String
    let platforms: [Platform]
    let productName: String

    enum CodingKeys: String, CodingKey {
        case version, build, platforms
        case bundleID = "bundle_id"
        case productName = "product_name"
    }

    private struct Target: Decodable {
        let target: String
        let buildSettings: [String: String]
    }

    init(buildSettings data: Data, scheme: String, platform: Platform? = nil) throws {
        try self.init(Self.appTarget(in: data, scheme: scheme, platform: platform))
    }

    /// The settings of the app that a scheme builds.
    static func appSettings(from data: Data, scheme: String, platform: Platform? = nil) throws -> [String: String] {
        try appTarget(in: data, scheme: scheme, platform: platform).buildSettings
    }

    /// The settings of every target that a scheme builds.
    static func allSettings(from data: Data) throws -> [[String: String]] { try targets(in: data).map(\.buildSettings) }

    private static func targets(in data: Data) throws -> [Target] {
        guard let targets = try? JSONDecoder().decode([Target].self, from: data) else {
            throw CommandFailure(.invalid, "讀不懂 xcodebuild 的 build settings。")
        }
        return targets
    }

    private static func appTarget(in data: Data, scheme: String, platform: Platform?) throws -> Target {
        let all = try targets(in: data).filter { $0.buildSettings["PRODUCT_TYPE"] == "com.apple.product-type.application" }
        // A watch app is an application target too; the app it belongs to is the one meant.
        let wanted: Set<Platform> = platform.map { [$0] } ?? [.iOS, .macOS]
        let matching = all.filter { !wanted.isDisjoint(with: platforms($0.buildSettings["SUPPORTED_PLATFORMS"] ?? "")) }
        let apps = matching.isEmpty ? all : matching
        guard let app = apps.count == 1 ? apps.first : apps.first(where: { $0.target == scheme }) else {
            throw CommandFailure(.invalid, apps.isEmpty ? "scheme「\(scheme)」沒有 App target。"
                : "scheme「\(scheme)」有 \(apps.count) 個 App target：\(apps.map(\.target).joined(separator: "、"))")
        }
        return app
    }

    private init(_ app: Target) throws {
        let settings = app.buildSettings
        let platforms = Self.platforms(settings["SUPPORTED_PLATFORMS"] ?? "")
        let names = ["PRODUCT_BUNDLE_IDENTIFIER", "MARKETING_VERSION", "CURRENT_PROJECT_VERSION", "PRODUCT_NAME"]
        var missing = names.filter { (settings[$0] ?? "").isEmpty }
        if platforms.isEmpty { missing.append("SUPPORTED_PLATFORMS") }
        guard missing.isEmpty else {
            throw CommandFailure(.invalid, "target「\(app.target)」的 build settings 缺少 \(missing.joined(separator: "、"))。")
        }
        bundleID = settings["PRODUCT_BUNDLE_IDENTIFIER"] ?? ""
        version = settings["MARKETING_VERSION"] ?? ""
        build = settings["CURRENT_PROJECT_VERSION"] ?? ""
        productName = settings["PRODUCT_NAME"] ?? ""
        self.platforms = platforms
    }

    static func schemes(from data: Data) throws -> [String] {
        struct List: Decodable {
            struct Project: Decodable { let schemes: [String]? }
            let project: Project
        }
        guard let list = try? JSONDecoder().decode(List.self, from: data) else {
            throw CommandFailure(.invalid, "讀不懂 xcodebuild 的 scheme 清單。")
        }
        return list.project.schemes ?? []
    }

    func json() throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(self), as: UTF8.self)
    }

    private static func platforms(_ setting: String) -> [Platform] {
        let names: [Platform: String] = [.iOS: "iphoneos", .macOS: "macosx", .tvOS: "appletvos", .watchOS: "watchos", .visionOS: "xros"]
        let supported = Set(setting.split(separator: " ").map(String.init))
        return Platform.allCases.filter { supported.contains(names[$0] ?? "") }
    }
}
