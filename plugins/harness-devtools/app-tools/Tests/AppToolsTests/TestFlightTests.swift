import Foundation
import Testing
@testable import AppTools

@Suite struct TestFlightTests {
    let sandbox = try! Sandbox()
    let store = StoreFake()
    let xcode = XcodeFake()

    init() throws { try sandbox.directory("app/Example.xcodeproj") }

    func testflight(_ command: String, _ arguments: [String] = [], platform: String = "ios", scheme: String = "Example", environment: [String: String]? = nil) throws -> CommandResult {
        var system = try store.system(home: sandbox.root, environment: environment)
        system.run = xcode.run
        return AppToolsCommand.run(["testflight", command, "--project-dir", sandbox.root.appending(path: "app").filePath,
                                    "--scheme", scheme, "--platform", platform] + arguments, system: system)
    }

    // MARK: preflight

    /// The table of the specification.
    @Test(arguments: [(nil, "1", ToolStatus.ok, nil), ("36", "37", .ok, nil), ("36", "36", .failed, "37"), ("9", "10", .ok, nil)] as [(String?, String, ToolStatus, String?)])
    func `the build number is compared as a number`(highest: String?, build: String, status: ToolStatus, next: String?) throws {
        store.builds = highest.map { [("2", "VALID"), ($0, "VALID")] } ?? []
        xcode.settings["CURRENT_PROJECT_VERSION"] = build
        try sandbox.file("app/Example.xcodeproj/project.pbxproj", "unchanged")
        let result = try testflight("preflight")
        #expect(result.status == status, "\(result.errors)")
        if let next { #expect(result.errors.contains("下一個可用的編號：\(next)")) }
        #expect(try sandbox.contents("app/Example.xcodeproj/project.pbxproj") == "unchanged")
        #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.root.appending(path: "app").filePath) == ["Example.xcodeproj"])
    }

    @Test func `an upload in progress counts, a failed one does not`() throws {
        store.uploads = [("40", "FAILED"), ("37", "PROCESSING")]
        xcode.settings["CURRENT_PROJECT_VERSION"] = "38"
        #expect(try testflight("preflight").status == .ok)
        xcode.settings["CURRENT_PROJECT_VERSION"] = "37"
        #expect(try testflight("preflight").status == .failed)
    }

    @Test func `the platform is part of the question`() throws {
        #expect(try testflight("preflight", platform: "macos").status == .ok)
        #expect(store.requests.contains { $0.url?.query(percentEncoded: false)?.contains("filter[preReleaseVersion.platform]=MAC_OS") == true })
        #expect(xcode.log.commands[0].contains("generic/platform=macOS"))
    }

    @Test(arguments: [(500, ToolStatus.unknown), (401, .unknown)]) func `a failed query does not approve the number`(status: Int, expected: ToolStatus) throws {
        store.answers = [(status, "{}")]
        let result = try testflight("preflight")
        #expect(result.status == expected)
        #expect(result.output.isEmpty)
    }

    @Test func `every missing setting is listed before any query`() throws {
        xcode.settings["INFOPLIST_KEY_ITSAppUsesNonExemptEncryption"] = nil
        xcode.settings["MARKETING_VERSION"] = "1.0-beta"
        xcode.settings["DEVELOPMENT_TEAM"] = nil
        let result = try testflight("preflight", environment: [:])
        #expect(result.status == .invalid)
        for text in ["ITSAppUsesNonExemptEncryption", "1.0-beta", "ASC_KEY_ID", "DEVELOPMENT_TEAM"] { #expect(result.errors.contains(text)) }
        #expect(store.requests.isEmpty)
    }

    @Test func `the encryption declaration may be in an Info.plist file`() throws {
        xcode.settings["INFOPLIST_KEY_ITSAppUsesNonExemptEncryption"] = nil
        xcode.settings["INFOPLIST_FILE"] = "Example/Info.plist"
        xcode.settings["SRCROOT"] = sandbox.root.appending(path: "app").filePath
        #expect(try testflight("preflight").status == .invalid)
        try sandbox.file("app/Example/Info.plist", #"<plist version="1.0"><dict><key>ITSAppUsesNonExemptEncryption</key><false/></dict></plist>"#)
        #expect(try testflight("preflight").status == .ok)
    }

    @Test func `a date and time is a build number`() throws {
        store.builds = [("202612241530", "VALID")]
        xcode.settings["CURRENT_PROJECT_VERSION"] = "202612241531"
        #expect(try testflight("preflight").status == .ok)
    }

    @Test func `a watch app beside the app does not make the scheme ambiguous`() throws {
        xcode.others = ["Example Watch App": ["PRODUCT_TYPE": "com.apple.product-type.application", "PRODUCT_BUNDLE_IDENTIFIER": "org.example.App.watch",
                                              "SUPPORTED_PLATFORMS": "watchos watchsimulator"]]
        let result = try testflight("preflight", scheme: "Example Release")
        #expect(result.status == .ok, "\(result.errors)")
    }

    @Test func `an unsupported platform is refused`() throws {
        xcode.settings["SUPPORTED_PLATFORMS"] = "macosx"
        #expect(try testflight("preflight").status == .invalid)
        #expect(try testflight("preflight", platform: "tvos").status == .usage)
    }

    // MARK: export

    var output: [String] { ["--output-dir", sandbox.root.appending(path: "out").filePath] }

    @Test(arguments: ["ios", "macos"]) func `one inspected file is exported`(platform: String) throws {
        let result = try testflight("export", output, platform: platform)
        #expect(result.status == .ok, "\(result.errors)")
        let file = sandbox.root.appending(path: "out/export/Example.\(platform == "ios" ? "ipa" : "pkg")")
        #expect(result.output.contains(file.filePath))
        #expect(result.output.contains(try Digest.sha256(of: file)))
        #expect(result.output.contains("組建編號：37"))
        #expect(xcode.exportOptions?["manageAppVersionAndBuildNumber"] as? Bool == false)
        #expect(xcode.exportOptions?["destination"] as? String == "export")
        #expect(xcode.exportOptions?["method"] as? String == "app-store-connect")
        #expect(xcode.paths.count == 2 && xcode.paths.allSatisfy { $0.hasPrefix("/usr/bin:") && $0.hasSuffix("/opt/homebrew/bin:/usr/bin") })
        #expect(!xcode.log.commands.contains { $0.contains("-allowProvisioningUpdates") })
        #expect(store.requests.isEmpty)
    }

    @Test func `a directory with an older file is refused`() throws {
        try sandbox.file("out/Old.ipa")
        let result = try testflight("export", output)
        #expect(result.status == .usage)
        #expect(!xcode.log.commands.contains { $0.contains("-archivePath") })
    }

    @Test func `another build number in the archive or in the file is refused`() throws {
        xcode.archivedBuild = "36"
        let archive = try testflight("export", output)
        #expect(archive.status == .failed)
        #expect(archive.errors.contains("組建編號：專案是 37，archive 是 36"))
        #expect(!xcode.log.commands.contains { $0.contains("-exportArchive") })
        xcode.archivedBuild = nil
        xcode.packagedBuild = "38"
        let package = try testflight("export", ["--output-dir", sandbox.root.appending(path: "out2").filePath])
        #expect(package.status == .failed)
        #expect(package.errors.contains("Example.ipa 是 38"))
    }

    @Test func `manual signing names every profile`() throws {
        xcode.settings.merge(["CODE_SIGN_STYLE": "Manual"]) { $1 }
        let refused = try testflight("export", output)
        #expect(refused.status == .invalid)
        #expect(!sandbox.has("out"))
        xcode.settings["PROVISIONING_PROFILE_SPECIFIER"] = "App Profile"
        xcode.others = ["Widget": ["PRODUCT_TYPE": "com.apple.product-type.app-extension", "PRODUCT_BUNDLE_IDENTIFIER": "org.example.App.Widget",
                                   "CODE_SIGN_STYLE": "Manual", "PROVISIONING_PROFILE_SPECIFIER": "Widget Profile"]]
        #expect(try testflight("export", output).status == .ok)
        #expect(xcode.exportOptions?["provisioningProfiles"] as? [String: String] == ["org.example.App": "App Profile", "org.example.App.Widget": "Widget Profile"])
        #expect(xcode.exportOptions?["signingStyle"] as? String == "manual")
    }

    @Test func `two exported files are refused`() throws {
        xcode.exportedNames = ["Example", "Other"]
        #expect(try testflight("export", output).status == .failed)
    }

    @Test func `a failed build names the errors and keeps the log`() throws {
        xcode.failure = "note: a\nExample.swift:1: error: no such module\nnote: b"
        let result = try testflight("export", output)
        #expect(result.status == .failed)
        #expect(result.errors.contains("no such module"))
        #expect(try sandbox.contents("out/archive.log").contains("note: b"))
    }

    @Test func `changes to the developer account need the flag`() throws {
        #expect(try testflight("export", output + ["--allow-provisioning-updates"]).status == .ok)
        #expect(xcode.log.commands.count { $0.contains("-allowProvisioningUpdates") && $0.contains(StoreFake.keyID) } == 2)
    }

    // MARK: upload

    func upload(_ answer: String, status: Int32 = 0, digest: String? = nil) throws -> CommandResult {
        let file = try sandbox.file("Example.ipa", "content")
        xcode.altool = .init(status: status, output: Data(answer.utf8), errors: "")
        return try testflight("upload", ["--file", file.filePath, "--sha256", digest ?? Digest.sha256(of: file)])
    }

    @Test func `an accepted upload prints the identifier`() throws {
        let id = "2efe2717-52ef-43a5-96dc-0797e4ca1041"
        for answer in [#"{"success-message": "No errors uploading", "details": {"delivery-uuid": "\#(id)"}}"#, "UPLOAD SUCCEEDED\nDelivery UUID: \(id)"] {
            let result = try upload(answer)
            #expect(result.status == .ok)
            #expect(result.output.contains(id))
        }
        let command = try #require(xcode.log.commands.last)
        #expect(command.contains("--p8-file-path"))
        #expect(!command.joined().contains("PRIVATE KEY") && !command.contains("--auth-string") && !command.contains("--password"))
    }

    /// altool exits with 0 after an authentication error (Xcode 27.3).
    @Test(arguments: [
        ("", Int32(0), ToolStatus.unknown),
        ("ERROR: [altool] failed to authenticate. code = \"NOT_AUTHORIZED\"; status = 401;", 0, .unknown),
        ("2026 ERROR: [altool] warning\nDelivery UUID: 2efe2717-52ef-43a5-96dc-0797e4ca1041", 0, .unknown),
        ("ERROR: [altool] first line\nUPLOAD SUCCEEDED", 0, .unknown),
        ("Delivery UUID: 2efe2717-52ef-43a5-96dc-0797e4ca1041", 0, .unknown),
        ("The network connection was lost.", 1, .unknown),
        (#"{"product-errors": [{"message": "Validation failed", "userInfo": {"code": "STATE_ERROR.VALIDATION_ERROR.90189"}}]}"#, 1, .failed),
        ("ERROR: FailedToExpandPackage", 1, .failed)
    ])
    func `only a clear answer decides the result`(answer: String, status: Int32, expected: ToolStatus) throws {
        #expect(try upload(answer, status: status).status == expected)
    }

    @Test func `a changed file is not uploaded`() throws {
        #expect(try upload("", digest: String(repeating: "0", count: 64)).status == .failed)
        #expect(xcode.log.commands.isEmpty)
    }

    @Test func `the wrong kind of file is not uploaded`() throws {
        let file = try sandbox.file("Example.ipa", "content")
        let result = try testflight("upload", ["--file", file.filePath, "--sha256", Digest.sha256(of: file)], platform: "macos")
        #expect(result.status == .usage)
        #expect(xcode.log.commands.isEmpty)
    }

    @Test func `tokens and keys are removed from messages`() throws {
        let result = try upload("failed eyJhbGci.eyJpc3Mi.c2ln-_x end\n\(store.privateKey.pemRepresentation)", status: 1)
        #expect(result.errors.contains("<token> end"))
        #expect(!result.errors.contains("eyJ") && !result.errors.contains("PRIVATE KEY"))
    }

    // MARK: status

    @Test(arguments: [("VALID", ToolStatus.ok, 0), ("INVALID", .failed, 0), ("FAILED", .failed, 0), ("PROCESSING", .processing, 1800), ("NEW", .unknown, 0)])
    func `the processing state decides the result`(state: String, status: ToolStatus, slept: Int) throws {
        store.builds = [("37", state)]
        let result = try testflight("status", ["--build", "37"])
        #expect(result.status == status, "\(result.errors)")
        #expect(store.slept == slept)
    }

    @Test func `an upload is followed until it is a build`() throws {
        store.uploads = [("37", "PROCESSING")]
        #expect(try testflight("status", ["--build", "37", "--wait-minutes", "0"]).status == .processing)
        store.uploads = [("37", "FAILED")]
        let failed = try testflight("status", ["--build", "37", "--wait-minutes", "0"])
        #expect(failed.status == .failed)
        #expect(failed.errors.contains("Missing icon"))
        store.uploads = []
        #expect(try testflight("status", ["--build", "37", "--wait-minutes", "0"]).status == .incomplete)
    }

    @Test func `an upload that Apple did not receive completely is unknown`() throws {
        store.uploads = [("37", "AWAITING_UPLOAD")]
        let result = try testflight("status", ["--build", "37", "--wait-minutes", "2"])
        #expect(result.status == .unknown)
        #expect(result.errors.contains("還沒收到完整的檔案"))
        store.uploads = [("37", "COMPLETE")]
        #expect(try testflight("status", ["--build", "37", "--wait-minutes", "0"]).status == .processing)
        store.uploads = [("37", "NEW")]
        #expect(try testflight("status", ["--build", "37", "--wait-minutes", "0"]).status == .unknown)
    }

    @Test func `an old failure does not decide a new upload`() throws {
        store.uploads = [("37", "FAILED")]
        store.onSleep = { if self.store.slept == 180 { self.store.uploads = [("37", "PROCESSING")]; self.store.builds = [("37", "VALID")] } }
        #expect(try testflight("status", ["--build", "37"]).status == .ok)
        store.builds = []
        store.uploads = [("37", "FAILED")]
        store.onSleep = {}
        store.slept = 0
        #expect(try testflight("status", ["--build", "37"]).status == .failed)
        #expect(store.slept == 300)
    }

    @Test func `a lost connection is asked again`() throws {
        store.builds = [("37", "VALID")]
        store.answers = [nil, (503, "")]
        #expect(try testflight("status", ["--build", "37"]).status == .ok)
        #expect(store.slept == 120)
        store.answers = [nil]
        #expect(try testflight("status", ["--build", "37", "--wait-minutes", "0"]).status == .unknown)
    }

    @Test func `a refused key is not asked again`() throws {
        store.answers = [(403, "{}")]
        #expect(try testflight("status", ["--build", "37"]).status == .unknown)
        #expect(store.slept == 0)
    }

    /// Reads the real settings of an archive from a generated project; nothing is built or signed.
    @Test(.enabled(if: Tool.locate("xcodegen") != nil), arguments: ["ios", "macos"]) func `a real project can be read`(platform: String) throws {
        let app = try sandbox.directory("real")
        let made = AppToolsCommand.run(["new-project", "--templates", templatesDirectory.filePath, "--output", app.filePath, "--name", "Real",
                                        "--bundle-id", "org.example.App", "--platforms", "iOS,macOS"])
        #expect(made.status == .ok, "\(made.errors)")
        var system = try store.system(home: sandbox.root)
        system.run = System.inside(sandbox).run
        let result = AppToolsCommand.run(["testflight", "preflight", "--project-dir", app.filePath, "--scheme", "Real", "--platform", platform], system: system)
        // The template leaves two decisions to the owner of the app: the team and the encryption declaration.
        #expect(result.status == .invalid)
        #expect(result.output.contains("版本：0.1.0"), "\(result.output)\(result.errors)")
        #expect(result.errors.contains("DEVELOPMENT_TEAM") && result.errors.contains("ITSAppUsesNonExemptEncryption"))
    }
}

/// Answers for xcodebuild, altool and pkgutil. `ditto` really runs.
final class XcodeFake {
    let log = CommandLog()
    var settings = ["PRODUCT_TYPE": "com.apple.product-type.application", "PRODUCT_BUNDLE_IDENTIFIER": "org.example.App", "PRODUCT_NAME": "Example",
                    "MARKETING_VERSION": "1.2.0", "CURRENT_PROJECT_VERSION": "37", "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator macosx",
                    "GENERATE_INFOPLIST_FILE": "YES", "DEVELOPMENT_TEAM": "TESTTEAM01", "INFOPLIST_KEY_ITSAppUsesNonExemptEncryption": "NO"]
    var others: [String: [String: String]] = [:]
    var archivedBuild: String?
    var packagedBuild: String?
    var exportedNames = ["Example"]
    var failure: String?
    var altool = Tool.Output(status: 1, output: Data(), errors: "")
    var paths: [String] = []
    var exportOptions: [String: Any]?

    private func info(build: String?) -> [String: String] {
        ["CFBundleIdentifier": settings["PRODUCT_BUNDLE_IDENTIFIER"]!, "CFBundleShortVersionString": settings["MARKETING_VERSION"]!,
         "CFBundleVersion": build ?? settings["CURRENT_PROJECT_VERSION"]!]
    }

    private func write(_ value: Any, to file: URL) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0).write(to: file)
    }

    func run(_ executable: String, _ arguments: [String], _ directory: URL, _ environment: [String: String]?) throws -> Tool.Output {
        let done = Tool.Output(status: 0, output: Data(), errors: "")
        func value(_ name: String) -> URL { URL(filePath: arguments[arguments.firstIndex(of: name)! + 1]) }
        log.commands.append([executable] + arguments)
        if executable == "/usr/bin/ditto" { return try Tool.run(URL(filePath: executable), arguments, in: directory) }
        if executable == "/usr/sbin/pkgutil" {
            try write(info(build: packagedBuild), to: URL(filePath: arguments[2]).appending(path: "a.pkg/Payload/Example.app/Contents/Info.plist"))
            return done
        }
        if arguments.first == "altool" { return altool }
        if arguments.contains("-showBuildSettings") {
            let targets: [[String: Any]] = [["target": "Example", "buildSettings": settings]] + others.map { ["target": $0.key, "buildSettings": $0.value] }
            return .init(status: 0, output: try JSONSerialization.data(withJSONObject: targets), errors: "")
        }
        paths.append(environment?["PATH"] ?? "")
        if let failure { return .init(status: 65, output: Data(failure.utf8), errors: "") }
        if arguments.contains("-exportArchive") {
            exportOptions = try PropertyListSerialization.propertyList(from: Data(contentsOf: value("-exportOptionsPlist")), format: nil) as? [String: Any]
            let export = value("-exportPath")
            try FileManager.default.createDirectory(at: export, withIntermediateDirectories: true)
            let isPhone = log.commands.contains { $0.contains("generic/platform=iOS") }
            for name in exportedNames {
                let file = export.appending(path: "\(name).\(isPhone ? "ipa" : "pkg")")
                guard isPhone else { try Data("pkg".utf8).write(to: file); continue }
                let content = export.appending(path: ".content-\(name)")
                try write(info(build: packagedBuild), to: content.appending(path: "Payload/\(name).app/Info.plist"))
                try write(info(build: "999"), to: content.appending(path: "Payload/\(name).app/PlugIns/Widget.appex/Info.plist"))
                _ = try Tool.run(URL(filePath: "/usr/bin/ditto"), ["-c", "-k", content.filePath, file.filePath], in: export)
            }
        } else {
            try write(["ApplicationProperties": info(build: archivedBuild)], to: value("-archivePath").appending(path: "Info.plist"))
        }
        return done
    }
}
