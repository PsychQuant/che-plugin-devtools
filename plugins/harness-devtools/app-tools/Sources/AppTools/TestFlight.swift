import Foundation

enum TestFlightPlatform: String {
    case ios, macos

    var platform: Platform { self == .ios ? .iOS : .macOS }
    var destination: String { "generic/platform=\(platform.rawValue)" }
    var fileExtension: String { self == .ios ? "ipa" : "pkg" }
    var apiName: String { self == .ios ? "IOS" : "MAC_OS" }
}

enum TestFlightCommand {
    static func run(_ arguments: [String], system: System) throws -> CommandResult {
        let extra: (values: Set<String>, flags: Set<String>)
        switch arguments.first {
        case "preflight": extra = ([], [])
        case "export": extra = (["--output-dir"], ["--allow-provisioning-updates"])
        case "upload": extra = (["--file", "--sha256"], [])
        case "status": extra = (["--build", "--wait-minutes"], [])
        default: throw CommandFailure(.usage, "testflight 需要 preflight、export、upload 或 status。")
        }
        let options = try Options(Array(arguments.dropFirst()), values: extra.values.union(["--project-dir", "--scheme", "--platform"]), flags: extra.flags)
        let name = try options.required("--platform")
        guard let platform = TestFlightPlatform(rawValue: name) else { throw CommandFailure(.usage, "--platform 只能是 ios 或 macos。") }
        let directory = try options.directory("--project-dir"), scheme = try options.required("--scheme")
        do {
            switch arguments[0] {
            case "preflight": return try preflight(AppArchive(directory, scheme, platform, system), system)
            case "export": return try AppArchive(directory, scheme, platform, system).export(options)
            case "upload": return try upload(options, platform, system)
            default: return try status(options, { try AppArchive(directory, scheme, platform, system) }, system)
            }
        } catch let failure as AppStoreConnect.QueryFailure { throw failure.failure }
    }

    // MARK: preflight

    private static func preflight(_ archive: AppArchive, _ system: System) throws -> CommandResult {
        let info = archive.info
        var passed: [String] = [], problems: [String] = []
        if BuildNumber(info.version) == nil {
            problems.append("版本 \(info.version) 不正確：要有一到三段數字，以句點分隔。")
        } else { passed.append("版本：\(info.version)") }
        if archive.team.isEmpty { problems.append("沒有設定開發團隊 DEVELOPMENT_TEAM，無法簽章。") } else { passed.append("開發團隊：\(archive.team)") }
        let build = BuildNumber(info.build)
        if build == nil { problems.append("組建編號 \(info.build) 不正確：要有一到三段數字，以句點分隔。") }
        if archive.declaresEncryption { passed.append("加密聲明：已設定") } else {
            problems.append("""
            沒有加密聲明 ITSAppUsesNonExemptEncryption。沒有設定時，上傳後要到 App Store Connect 回答才能測試。
            App 沒有使用需申報的加密時設為 NO；在 build setting 是 INFOPLIST_KEY_ITSAppUsesNonExemptEncryption。
            """)
        }
        var key: APIKey?
        do { key = try APIKey(system); passed.append("API 金鑰：\(key?.id ?? "")") } catch let failure as CommandFailure { problems.append(failure.message) }
        guard problems.isEmpty, let key, let build else {
            return CommandResult(.invalid, output: passed.joined(separator: "\n"), errors: problems.joined(separator: "\n"))
        }

        let store = AppStoreConnect(key: key, system: system)
        let numbers = try store.buildNumbers(app: store.appID(bundleID: info.bundleID), platform: archive.platform)
        let known = try numbers.map { text in
            guard let number = BuildNumber(text) else { throw CommandFailure(.unknown, "看不懂已上傳的組建編號 \(text)，無法比較。") }
            return number
        }
        guard let highest = known.max() else {
            return CommandResult(.ok, output: (passed + ["組建編號：\(info.build)（這個平台還沒有上傳過）"]).joined(separator: "\n"))
        }
        guard build > highest else {
            return CommandResult(.failed, output: passed.joined(separator: "\n"),
                                 errors: "組建編號 \(info.build) 不夠大，已上傳的最大編號是 \(highest)。下一個可用的編號：\(highest.next)")
        }
        return CommandResult(.ok, output: (passed + ["組建編號：\(info.build)（已上傳的最大編號是 \(highest)）"]).joined(separator: "\n"))
    }

    // MARK: upload

    private static func upload(_ options: Options, _ platform: TestFlightPlatform, _ system: System) throws -> CommandResult {
        let file = try options.file("--file"), digest = try options.required("--sha256").lowercased()
        guard Digest.isSHA256(digest) else { throw CommandFailure(.usage, "--sha256 不是 SHA-256 值。") }
        guard file.pathExtension == platform.fileExtension else { throw CommandFailure(.usage, "\(platform.rawValue) 要上傳 .\(platform.fileExtension) 檔。") }
        guard try Digest.sha256(of: file) == digest else { throw CommandFailure(.failed, "檔案和匯出時不同（SHA-256 不符），沒有上傳。") }
        let key = try APIKey(system)
        let result = try system.run("/usr/bin/xcrun", ["altool", "--upload-package", file.filePath, "--api-key", key.id, "--api-issuer", key.issuer,
                                                       "--p8-file-path", key.file.filePath, "--output-format", "json"],
                                    file.deletingLastPathComponent(), nil)
        let message = redacted(result.message)
        // altool can exit with 0 after an error, so the exit code alone does not mean accepted.
        let hasError = message.contains(/product-errors|\bERROR:/)
        if result.status == 0, !hasError, message.contains(/success-message|UPLOAD SUCCEEDED/) {
            let id = message.firstMatch(of: /(?i)delivery[ _-]?(?:uuid|id)\W+([0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12})/)?.1
            return CommandResult(.ok, output: "已接受上傳。\n" + (id.map { "識別碼：\($0)" } ?? message))
        }
        // Only an answer about the content is a refusal. After anything else, the build may have arrived.
        if message.contains(/STATE_ERROR|ENTITY_ERROR|ENTITY_UNPROCESSABLE|FailedToExpandPackage/) {
            throw CommandFailure(.failed, "上傳被拒絕：\n\(message)")
        }
        throw CommandFailure(.unknown, "無法判斷是否已上傳。先用 testflight status 查這個組建編號，不要直接重傳。\n\(message)")
    }

    static func redacted(_ text: String) -> String {
        text.replacing(/eyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+/, with: "<token>")
            .replacing(/-----BEGIN [A-Z ]*PRIVATE KEY-----[\s\S]*?(?:-----END [A-Z ]*PRIVATE KEY-----|\z)/, with: "<key>")
    }

    // MARK: status

    private static let minutesUntilListed = 5

    private static func status(_ options: Options, _ archive: () throws -> AppArchive, _ system: System) throws -> CommandResult {
        let build = try options.required("--build")
        guard BuildNumber(build) != nil else { throw CommandFailure(.usage, "--build 要有一到三段數字，以句點分隔。") }
        guard let minutes = Int(options.optional("--wait-minutes") ?? "30"), (0...1440).contains(minutes) else {
            throw CommandFailure(.usage, "--wait-minutes 要是 0 到 1440 的整數。")
        }
        let archive = try archive()
        let info = archive.info, name = "\(info.bundleID) \(info.version)（\(build)）"
        let store = try AppStoreConnect(key: APIKey(system), system: system)
        var app: String?
        var last: Result<AppStoreConnect.BuildState, AppStoreConnect.QueryFailure> = .success(.absent)
        for minute in 0...minutes {
            do {
                let id = try app ?? store.appID(bundleID: info.bundleID)
                app = id
                let state = try store.state(app: id, platform: archive.platform, version: info.version, build: build)
                last = .success(state)
                if state == .ready { return CommandResult(.ok, output: "可測試：\(name)") }
                if case .failed(let reason) = state { throw CommandFailure(.failed, "處理失敗：\(name)\n\(reason)") }
                if case .uploadFailed(let reason) = state, minute >= min(minutes, Self.minutesUntilListed) {
                    throw CommandFailure(.failed, "上傳失敗：\(name)\n\(reason)")
                }
            } catch let failure as AppStoreConnect.QueryFailure where failure.isTransient {
                last = .failure(failure)
            }
            if minute < minutes { system.sleep(60) }
        }
        switch try last.get() {
        case .receiving:
            throw CommandFailure(.unknown, "Apple 還沒收到完整的檔案：\(name)。上傳可能中斷了；確認沒有正在進行的上傳之後，才能再傳一次。")
        case .absent: return CommandResult(.incomplete, errors: "App Store Connect 沒有這個組建：\(name)")
        default: return CommandResult(.processing, output: "仍在處理：\(name)。這不是失敗，不要重新上傳，稍後再查一次。")
        }
    }
}

/// One to three numbers separated by periods, compared as numbers: 10 is greater than 9.
struct BuildNumber: Comparable, CustomStringConvertible {
    private let parts: [Int]

    init?(_ text: String) {
        guard text.wholeMatch(of: /[0-9]{1,18}(\.[0-9]{1,18}){0,2}/) != nil else { return nil }
        parts = text.split(separator: ".").compactMap { Int($0) }
    }

    private init(parts: [Int]) { self.parts = parts }

    var next: BuildNumber { BuildNumber(parts: parts.dropLast() + [(parts.last ?? 0) + 1]) }
    var description: String { parts.map(String.init).joined(separator: ".") }

    private var padded: [Int] { parts + Array(repeating: 0, count: 3 - parts.count) }
    static func == (left: Self, right: Self) -> Bool { left.padded == right.padded }
    static func < (left: Self, right: Self) -> Bool { left.padded.lexicographicallyPrecedes(right.padded) }
}

/// The app as its archive will be built for one platform.
struct AppArchive {
    let info: ProjectInfo
    let platform: TestFlightPlatform
    let declaresEncryption: Bool
    let team: String
    private let profiles: [String: String]
    private let missingProfile: Bool
    private let project: XcodeProject
    private let scheme: String
    private let system: System

    init(_ directory: URL, _ scheme: String, _ platform: TestFlightPlatform, _ system: System) throws {
        project = try XcodeProject(in: directory, system: system)
        let data = try project.buildSettings(scheme: scheme, options: ["-destination", platform.destination, "archive"])
        info = try ProjectInfo(buildSettings: data, scheme: scheme, platform: platform.platform)
        guard info.platforms.contains(platform.platform) else { throw CommandFailure(.invalid, "scheme「\(scheme)」不支援 \(platform.platform.rawValue)。") }
        let settings = try ProjectInfo.appSettings(from: data, scheme: scheme, platform: platform.platform)
        declaresEncryption = Self.declaresEncryption(settings, in: directory)
        team = settings["DEVELOPMENT_TEAM"] ?? ""
        // With manual signing, the export has to be told the profile of the app and of each extension.
        let manual = try ProjectInfo.allSettings(from: data).filter { $0["CODE_SIGN_STYLE"] == "Manual" }
        profiles = manual.reduce(into: [:]) { result, target in
            guard let id = target["PRODUCT_BUNDLE_IDENTIFIER"], let name = target["PROVISIONING_PROFILE_SPECIFIER"], !id.isEmpty, !name.isEmpty else { return }
            result[id] = name
        }
        missingProfile = settings["CODE_SIGN_STYLE"] == "Manual" && profiles[info.bundleID] == nil
        self.platform = platform
        self.scheme = scheme
        self.system = system
    }

    private static func declaresEncryption(_ settings: [String: String], in directory: URL) -> Bool {
        let name = "ITSAppUsesNonExemptEncryption"
        if settings["GENERATE_INFOPLIST_FILE"] == "YES", settings["INFOPLIST_KEY_\(name)"]?.isEmpty == false { return true }
        guard let path = settings["INFOPLIST_FILE"], !path.isEmpty else { return false }
        let root = URL(filePath: settings["SRCROOT"] ?? directory.filePath, directoryHint: .isDirectory)
        guard let data = try? Data(contentsOf: URL(filePath: path, relativeTo: root)),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return false }
        return plist[name] != nil
    }

    /// Archives into a new directory, exports to this Mac, and compares the file with the project.
    func export(_ options: Options) throws -> CommandResult {
        guard !missingProfile else {
            throw CommandFailure(.invalid, "這個 App 用手動簽章，但沒有設定 PROVISIONING_PROFILE_SPECIFIER，無法匯出。")
        }
        let files = FileManager.default
        let output = try URL(filePath: options.required("--output-dir"), directoryHint: .isDirectory).standardizedFileURL
        if output.exists {
            guard output.isDirectory, try files.contentsOfDirectory(atPath: output.filePath).isEmpty else {
                throw CommandFailure(.usage, "--output-dir 不是空的資料夾，裡面可能是上次的檔案：\(output.filePath)")
            }
        }
        try files.createDirectory(at: output, withIntermediateDirectories: true)
        let archive = output.appending(path: "App.xcarchive", directoryHint: .isDirectory)
        let signing = options.has("--allow-provisioning-updates") ? try provisioning() : []
        try xcodebuild(["archive", "-project", project.name, "-scheme", scheme, "-destination", platform.destination,
                        "-archivePath", archive.filePath] + signing, log: output.appending(path: "archive.log"), failure: "建立 archive 失敗")
        try compare(archivedInfo(archive), "archive")

        var settings: [String: Any] = ["method": "app-store-connect", "destination": "export", "manageAppVersionAndBuildNumber": false]
        if !profiles.isEmpty { settings.merge(["signingStyle": "manual", "provisioningProfiles": profiles]) { $1 } }
        let plist = output.appending(path: "ExportOptions.plist")
        try PropertyListSerialization.data(fromPropertyList: settings, format: .xml, options: 0).write(to: plist)
        let exported = output.appending(path: "export", directoryHint: .isDirectory)
        try xcodebuild(["-exportArchive", "-archivePath", archive.filePath, "-exportPath", exported.filePath,
                        "-exportOptionsPlist", plist.filePath] + signing, log: output.appending(path: "export.log"), failure: "匯出失敗")

        let results = try files.contentsOfDirectory(atPath: exported.filePath).filter { $0.hasSuffix(".\(platform.fileExtension)") }
        guard let name = results.first, results.count == 1 else {
            throw CommandFailure(.failed, "匯出後應該恰好有一個 .\(platform.fileExtension)，實際有 \(results.count) 個。")
        }
        let file = exported.appending(path: name)
        try compare(packagedInfo(file), name)
        return try CommandResult(.ok, output: """
        檔案：\(file.filePath)
        SHA-256：\(Digest.sha256(of: file))
        Bundle ID：\(info.bundleID)
        版本：\(info.version)
        組建編號：\(info.build)
        """)
    }

    private func compare(_ actual: InfoPlist?, _ name: String) throws {
        guard let actual else { throw CommandFailure(.failed, "讀不到 \(name) 裡的 App 版本。") }
        let pairs = [("Bundle ID", info.bundleID, actual.bundleID), ("版本", info.version, actual.version), ("組建編號", info.build, actual.build)]
        let different = pairs.filter { $0.1 != $0.2 }.map { "\($0.0)：專案是 \($0.1)，\(name) 是 \($0.2)" }
        guard different.isEmpty else { throw CommandFailure(.failed, "內容和專案不符。\n" + different.joined(separator: "\n")) }
    }

    private func archivedInfo(_ archive: URL) -> InfoPlist? {
        guard let data = try? Data(contentsOf: archive.appending(path: "Info.plist")),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        return (plist["ApplicationProperties"] as? [String: Any]).flatMap { InfoPlist($0) }
    }

    private func packagedInfo(_ file: URL) throws -> InfoPlist? {
        try withScratchDirectory { scratch in
            let content = scratch.appending(path: "content", directoryHint: .isDirectory)
            let command = platform == .ios ? ("/usr/bin/ditto", ["-x", "-k"]) : ("/usr/sbin/pkgutil", ["--expand-full"])
            try system.require(command.0, command.1 + [file.filePath, content.filePath], in: scratch, failure: "無法展開 \(file.lastPathComponent)")
            let suffix = platform == .ios ? "/Info.plist" : "/Contents/Info.plist"
            let paths = FileManager.default.enumerator(atPath: content.filePath)?.compactMap { $0 as? String } ?? []
            // The outermost app is the one with the shortest path; extensions and helpers are inside it.
            let app = paths.filter { $0.hasSuffix(".app" + suffix) }.min { $0.count < $1.count }
            return app.flatMap { InfoPlist(content.appending(path: $0)) }
        }
    }

    /// Lets Xcode create profiles and certificates in the developer account.
    private func provisioning() throws -> [String] {
        let key = try APIKey(system)
        return ["-allowProvisioningUpdates", "-authenticationKeyPath", key.file.filePath, "-authenticationKeyID", key.id,
                "-authenticationKeyIssuerID", key.issuer]
    }

    private func xcodebuild(_ arguments: [String], log: URL, failure: String) throws {
        // The rsync of Homebrew makes the export fail, so the system's tools come first.
        var environment = system.environment
        environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + (environment["PATH"] ?? "")
        let result = try system.run("/usr/bin/xcrun", ["xcodebuild"] + arguments, project.directory, environment)
        let message = TestFlightCommand.redacted(result.message)
        try Data(message.utf8).write(to: log)
        guard result.status == 0 else {
            let lines = message.split(separator: "\n")
            let errors = lines.filter { $0.contains("error:") }
            throw CommandFailure(.failed, "\(failure)，完整紀錄在 \(log.filePath)：\n" + (errors.isEmpty ? lines.suffix(20) : errors.prefix(20)).joined(separator: "\n"))
        }
    }
}
