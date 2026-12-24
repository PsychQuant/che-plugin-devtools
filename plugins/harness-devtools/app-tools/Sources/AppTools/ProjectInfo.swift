import Foundation

enum ProjectInfoCommand {
    static func run(_ arguments: [String]) throws -> CommandResult {
        let options = try Options(arguments, values: ["--project-dir", "--scheme"])
        let directory = try options.directory("--project-dir")
        let project = try project(in: directory)
        let schemes = try ProjectInfo.schemes(from: xcodebuild(["-list", "-json", "-project", project.lastPathComponent], in: directory))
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
            guard let only = schemes.first else { throw CommandFailure(.invalid, "\(project.lastPathComponent) 沒有 scheme。") }
            scheme = only
        }
        let settings = try xcodebuild(["-showBuildSettings", "-json", "-project", project.lastPathComponent, "-scheme", scheme], in: directory)
        return CommandResult(.ok, output: try ProjectInfo(buildSettings: settings, scheme: scheme).json())
    }

    private static func project(in directory: URL) throws -> URL {
        let projects = AppRoot.xcodeProjects(in: directory)
        if let project = projects.first, projects.count == 1 { return project }
        if projects.isEmpty, directory.appending(path: "project.yml").exists {
            throw CommandFailure(.invalid, "只有 project.yml，還沒有 .xcodeproj。請先執行 xcodegen generate。")
        }
        throw CommandFailure(.invalid, projects.isEmpty ? "\(directory.filePath) 沒有 .xcodeproj。"
            : "有 \(projects.count) 個 .xcodeproj：\(projects.map(\.lastPathComponent).joined(separator: "、"))")
    }

    private static func xcodebuild(_ arguments: [String], in directory: URL) throws -> Data {
        let result = try Tool.run(URL(filePath: "/usr/bin/xcrun"), ["xcodebuild"] + arguments, in: directory)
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

    init(buildSettings data: Data, scheme: String) throws {
        guard let targets = try? JSONDecoder().decode([Target].self, from: data) else {
            throw CommandFailure(.invalid, "讀不懂 xcodebuild 的 build settings。")
        }
        let apps = targets.filter { $0.buildSettings["PRODUCT_TYPE"] == "com.apple.product-type.application" }
        guard let app = apps.count == 1 ? apps.first : apps.first(where: { $0.target == scheme }) else {
            throw CommandFailure(.invalid, apps.isEmpty ? "scheme「\(scheme)」沒有 App target。"
                : "scheme「\(scheme)」有 \(apps.count) 個 App target：\(apps.map(\.target).joined(separator: "、"))")
        }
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
