import Foundation
import Testing
@testable import AppTools

/// Problems with the layout: a template without a README, or a question that names a missing template.
private func layoutProblems(templates: URL, catalog: Catalog) -> [String] {
    let directories = AppRoot.subdirectories(of: templates)
    let undocumented = directories.filter { !$0.appending(path: "README.md").exists }.map(\.lastPathComponent)
    let missing = catalog.questions.filter { question in
        question.template.map { !templates.appending(path: $0).isDirectory } ?? false
    }
    return undocumented + missing.map(\.key)
}

/// Files that hold something that must not be published.
private func unsafeFiles(in templates: URL) throws -> [String] {
    let patterns: [Regex<Substring>] = [
        /\/(?:Users|home)\/[A-Za-z0-9._-]+/,
        /DEVELOPMENT_TEAM[^\n]*[A-Z0-9]{10}/,
        /[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+\.[A-Za-z]{2,}/,
        /-----BEGIN [A-Z ]+-----/,
        /(?i)(?:password|secret|api[_-]?key|token)["']?\s*[:=]\s*["']?[A-Za-z0-9]/,
        /PRODUCT_BUNDLE_IDENTIFIER\s*[:=]\s*[A-Za-z0-9]/
    ]
    let enumerator = FileManager.default.enumerator(atPath: templates.filePath)
    return try (enumerator?.compactMap { $0 as? String } ?? []).sorted().filter { path in
        let url = templates.appending(path: path)
        guard !url.isDirectory else { return false }
        let text = try String(contentsOf: url, encoding: .utf8)
        return patterns.contains { text.contains($0) }
    }
}

private let launchAtLogin = templatesDirectory.appending(path: "launch-at-login", directoryHint: .isDirectory)

private func swiftc(_ arguments: [String], in directory: URL) throws -> Tool.Output {
    try Tool.run(URL(filePath: "/usr/bin/xcrun"), ["--sdk", "macosx", "swiftc", "-swift-version", "6"] + arguments, in: directory)
}

@Suite("範本")
struct TemplatesTests {
    @Test func everyTemplateIsDocumentedAndExists() throws {
        #expect(layoutProblems(templates: templatesDirectory, catalog: try Catalog(contentsOf: catalogFile)).isEmpty)
    }

    @Test func missingDirectoryNamesTheKey() throws {
        let sandbox = try Sandbox()
        try sandbox.file("undocumented/A.swift")
        #expect(layoutProblems(templates: sandbox.root, catalog: try Catalog(contentsOf: catalogFile)) == ["undocumented", "launch_at_login"])
    }

    /// `verify` has to recognize an app that uses the template.
    @Test func templatesHoldTheCodeThatVerifyLooksFor() throws {
        for question in try Catalog(contentsOf: catalogFile).questions {
            guard let template = question.template, let evidence = question.codeEvidence else { continue }
            #expect(try !SwiftSources.files(in: templatesDirectory.appending(path: template), containing: evidence).isEmpty, "\(question.key)")
        }
    }

    @Test func nothingPrivateIsPublished() throws {
        #expect(try unsafeFiles(in: templatesDirectory).isEmpty)
    }

    @Test func privateContentIsFound() throws {
        let sandbox = try Sandbox()
        let samples = ["team": "DEVELOPMENT_TEAM: ABCDE12345", "path": "/Users/" + "someone/x", "mail": "someone@" + "example.org",
                       "key": "api_key = abc123", "bundle": "PRODUCT_BUNDLE_IDENTIFIER: org.example.app"]
        for (name, text) in samples { try sandbox.file("t/\(name)", text) }
        try sandbox.file("t/fine", "PRODUCT_BUNDLE_IDENTIFIER: {{BUNDLE_ID}}")
        #expect(try unsafeFiles(in: sandbox.root) == ["t/bundle", "t/key", "t/mail", "t/path", "t/team"])
    }

    @Test func launchAtLoginCompilesForMacOS14() throws {
        let result = try swiftc(["-typecheck", "-warnings-as-errors", "-target", "arm64-apple-macos14.0", "-parse-as-library",
                                 "LoginItem.swift", "LaunchAtLoginToggle.swift"], in: launchAtLogin)
        #expect(result.status == 0, "\(result.errors)")
    }

    /// Runs LoginItem against a stand-in for the system service; nothing is registered on this Mac.
    @Test func launchAtLoginFollowsTheSystem() throws {
        let sandbox = try Sandbox()
        try sandbox.file("main.swift", """
        import Foundation
        import ServiceManagement

        final class Service: SMAppService {
            var current = SMAppService.Status.notRegistered
            var result = SMAppService.Status.enabled
            var fails = false
            var calls = 0
            override var status: SMAppService.Status { current }
            override func register() throws {
                calls += 1
                if fails { throw CocoaError(.fileNoSuchFile) }
                current = result
            }
            override func unregister() throws { calls += 1; current = .notRegistered }
        }
        func check(_ condition: Bool, _ name: String) { if !condition { print(name) } }

        let service = Service()
        let item = LoginItem(service: service, bundleURL: URL(filePath: "/Applications/Example.app"))
        check(!item.isOn && service.calls == 0, "off until the user turns it on")
        check(item.isInstalled, "installed in Applications")
        item.isOn = true
        check(item.isOn && service.calls == 1 && item.errorMessage == nil, "turned on")
        service.current = .notRegistered
        item.refresh()
        check(!item.isOn, "turned off in System Settings")
        service.fails = true
        item.isOn = true
        check(!item.isOn && item.errorMessage != nil, "a failure shows the error and the system state")
        service.fails = false
        service.result = .requiresApproval
        item.isOn = true
        check(!item.isOn && item.needsApproval && item.errorMessage == nil, "needs approval")
        item.isOn = false
        check(!item.needsApproval, "turned off")
        let home = String(cString: getpwuid(getuid()).pointee.pw_dir)
        check(LoginItem(service: service, bundleURL: URL(filePath: home + "/Applications/Example.app")).isInstalled, "installed in the user's folder")
        for path in ["/Users/Shared/Downloads/Example.app", "/ApplicationsOther/Example.app"] {
            check(!LoginItem(service: service, bundleURL: URL(filePath: path)).isInstalled, path)
        }
        """)
        let program = sandbox.root.appending(path: "check").filePath
        let build = try swiftc(["main.swift", launchAtLogin.appending(path: "LoginItem.swift").filePath, "-o", program], in: sandbox.root)
        #expect(build.status == 0, "\(build.errors)")
        // Like the app sandbox, this points Foundation's home directory somewhere else.
        let run = try Tool.run(URL(filePath: "/usr/bin/env"), ["CFFIXED_USER_HOME=\(sandbox.root.filePath)", program], in: sandbox.root)
        #expect(run.status == 0, "\(run.errors)")
        #expect(String(decoding: run.output, as: UTF8.self) == "")
    }
}
