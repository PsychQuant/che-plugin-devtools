import Foundation
import Testing
@testable import AppTools

private let distribution = #""distribution":{"value":["github-release"],"reason":"給別人下載","decided":"2026-12-24"}"#

private func decisions(_ command: String, in sandbox: Sandbox, _ platforms: String = "macOS", _ more: String...) -> CommandResult {
    AppToolsCommand.run(["decisions", command, "--catalog", catalogFile.filePath,
                         "--project-dir", sandbox.root.filePath, "--platforms", platforms] + more)
}

private func find(_ url: URL) -> CommandResult { AppToolsCommand.run(["decisions", "find", "--from", url.filePath]) }

private func status(of key: String, in result: CommandResult) throws -> String? {
    let entries = try json(result.output)["decisions"] as? [[String: Any]]
    return entries?.first { $0["key"] as? String == key }?["status"] as? String
}

@Suite("題目目錄")
struct CatalogTests {
    @Test func bothQuestionsAreDefined() throws {
        let catalog = try Catalog(contentsOf: catalogFile)
        let launch = try #require(catalog.question("launch_at_login"))
        #expect(launch.platforms == [.macOS])
        #expect(launch.type == .boolean)
        let distribution = try #require(catalog.question("distribution"))
        #expect(distribution.platforms == [.iOS, .macOS])
        #expect(distribution.choices?.map(\.value) == ["testflight", "github-release"])
        #expect(catalog.questions.allSatisfy { !$0.question.isEmpty && !$0.guidance.isEmpty })
    }

    @Test(arguments: [
        "{",
        #"{"questions":[]}"#,
        #"{"questions":[{"key":"a","platforms":["macOS"],"type":"list","question":"q","guidance":"g"}]}"#,
        #"{"questions":[{"key":"a","platforms":[],"type":"boolean","question":"q","guidance":"g"}]}"#,
        #"{"questions":[{"key":"a","platforms":["macOS"],"type":"boolean","question":"q","guidance":"g"},{"key":"a","platforms":["macOS"],"type":"boolean","question":"q","guidance":"g"}]}"#
    ])
    func invalidCatalogIsAUsageError(text: String) throws {
        let sandbox = try Sandbox()
        let catalog = try sandbox.file("catalog.json", text)
        let result = AppToolsCommand.run(["decisions", "check", "--catalog", catalog.filePath,
                                          "--project-dir", sandbox.root.filePath, "--platforms", "macOS"])
        #expect(result.status == .usage)
    }
}

@Suite("decisions find")
struct FindTests {
    @Test func noAppRoot() throws {
        let sandbox = try Sandbox()
        try sandbox.directory("repo/.git")
        let result = find(sandbox.root.appending(path: "repo"))
        #expect(result.status == .incomplete)
        #expect(result.output.isEmpty)
    }

    @Test(arguments: ["repo", "repo/Example/Views"])
    func findsTheRootFromItselfAndFromBelow(start: String) throws {
        let sandbox = try Sandbox()
        try sandbox.directory("repo/.git")
        try sandbox.directory("repo/Example.xcodeproj")
        try sandbox.directory("repo/Example/Views")
        let result = find(sandbox.root.appending(path: start))
        #expect(result == CommandResult(.ok, output: sandbox.root.appending(path: "repo").filePath))
    }

    @Test func twoAppsAreListedAndNoneIsChosen() throws {
        let sandbox = try Sandbox()
        try sandbox.directory("repo/.git")
        try sandbox.file("repo/tools/one/project.yml")
        try sandbox.directory("repo/tools/two/Two.xcodeproj")
        let result = find(sandbox.root.appending(path: "repo"))
        #expect(result.status == .ambiguous)
        #expect(result.output == ["one", "two"].map { sandbox.root.appending(path: "repo/tools/\($0)").filePath + "\n" }.joined())
    }

    @Test func buildProductsWorktreesAndPackagesAreSkipped() throws {
        let sandbox = try Sandbox()
        try sandbox.directory("repo/.git")
        try sandbox.file("repo/app/project.yml")
        for skipped in ["build/x", "DerivedData/x", "node_modules/x", "Packages/x", ".claude/worktrees"] {
            try sandbox.file("repo/\(skipped)/project.yml")
        }
        #expect(find(sandbox.root.appending(path: "repo")).status == .ok)
    }

    @Test func swiftPackageCountsOnlyWithoutAnXcodeProject() throws {
        let sandbox = try Sandbox()
        try sandbox.directory("repo/.git")
        try sandbox.file("repo/lib/Package.swift")
        #expect(find(sandbox.root.appending(path: "repo")).output == sandbox.root.appending(path: "repo/lib").filePath + "\n")
        try sandbox.file("repo/app/project.yml")
        #expect(find(sandbox.root.appending(path: "repo")).output == sandbox.root.appending(path: "repo/app").filePath + "\n")
    }

    @Test func doesNotLeaveTheRepository() throws {
        let sandbox = try Sandbox()
        try sandbox.file("project.yml")
        try sandbox.directory("repo/.git")
        #expect(find(sandbox.root.appending(path: "repo")).status == .incomplete)
    }
}

@Suite("decisions check")
struct CheckTests {
    @Test(arguments: [
        (nil, "undecided", ToolStatus.incomplete),
        ("{\(distribution)}", "undecided", .incomplete),
        (#"{"launch_at_login":{"value":false,"reason":"用完就關","decided":"2026-12-24"},\#(distribution)}"#, "decided", .ok),
        (#"{"launch_at_login":{"value":true,"reason":"常駐","decided":"2026-12-24"},\#(distribution)}"#, "decided", .ok)
    ] as [(String?, String, ToolStatus)])
    func statusOfLaunchAtLogin(content: String?, expected: String, exit: ToolStatus) throws {
        let sandbox = try Sandbox()
        if let content { try sandbox.file("app-decisions.json", content) }
        let result = decisions("check", in: sandbox)
        #expect(result.status == exit)
        #expect(try status(of: "launch_at_login", in: result) == expected)
    }

    @Test func launchAtLoginDoesNotApplyToIOS() throws {
        let sandbox = try Sandbox()
        try sandbox.file("app-decisions.json", #"{"distribution":{"value":[],"reason":"自己用","decided":"2026-12-24"}}"#)
        let result = decisions("check", in: sandbox, "iOS")
        #expect(result.status == .ok)
        #expect(try status(of: "launch_at_login", in: result) == "not_applicable")
        #expect(try status(of: "distribution", in: result) == "decided")
    }

    @Test func choicesForOtherPlatformsAreNotOffered() throws {
        let result = decisions("check", in: try Sandbox(), "iOS")
        let entries = try #require(try json(result.output)["decisions"] as? [[String: Any]])
        let choices = try #require(entries.first { $0["key"] as? String == "distribution" }?["choices"] as? [[String: Any]])
        #expect(choices.compactMap { $0["value"] as? String } == ["testflight"])
    }

    @Test func questionAddedLaterIsUndecided() throws {
        let sandbox = try Sandbox()
        let original = #"{"launch_at_login":{"value":true,"reason":"常駐","decided":"2026-12-24"},\#(distribution)}"#
        try sandbox.file("app-decisions.json", original)
        var catalog = try json(String(contentsOf: catalogFile, encoding: .utf8))
        var questions = try #require(catalog["questions"] as? [[String: Any]])
        questions.append(["key": "dock_icon", "platforms": ["macOS"], "type": "boolean", "question": "q", "guidance": "g"])
        catalog["questions"] = questions
        let later = sandbox.root.appending(path: "later.json")
        try JSONSerialization.data(withJSONObject: catalog).write(to: later)
        let result = AppToolsCommand.run(["decisions", "check", "--catalog", later.filePath,
                                          "--project-dir", sandbox.root.filePath, "--platforms", "macOS"])
        #expect(result.status == .incomplete)
        #expect(try status(of: "dock_icon", in: result) == "undecided")
        #expect(try status(of: "launch_at_login", in: result) == "decided")
        #expect(try sandbox.contents("app-decisions.json") == original)
    }
}

private let invalidFiles = [
    #"{"launch_at_login": {"value": tr"#,
    "",
    "[]",
    "true",
    #"{"launch_at_login":true}"#,
    #"{"launch_at_login":{"value":true,"decided":"2026-12-24"}}"#,
    #"{"launch_at_login":{"value":true,"reason":"  ","decided":"2026-12-24"}}"#,
    #"{"launch_at_login":{"value":true,"reason":"常駐"}}"#,
    #"{"launch_at_login":{"value":true,"reason":"常駐","decided":"2026-02-30"}}"#,
    #"{"launch_at_login":{"value":true,"reason":"常駐","decided":"24/12/2026"}}"#,
    #"{"launch_at_login":{"value":1,"reason":"常駐","decided":"2026-12-24"}}"#,
    #"{"launch_at_login":{"value":"yes","reason":"常駐","decided":"2026-12-24"}}"#,
    #"{"distribution":{"value":"testflight","reason":"測試","decided":"2026-12-24"}}"#,
    #"{"distribution":{"value":["web"],"reason":"測試","decided":"2026-12-24"}}"#,
    #"{"distribution":{"value":["testflight","testflight"],"reason":"測試","decided":"2026-12-24"}}"#
]

@Suite("無效的決定檔")
struct InvalidFileTests {
    @Test(arguments: invalidFiles)
    func everyCommandStopsAndLeavesTheFile(content: String) throws {
        let sandbox = try Sandbox()
        try sandbox.file("app-decisions.json", content)
        for result in [decisions("check", in: sandbox), decisions("verify", in: sandbox),
                       decisions("set", in: sandbox, "macOS", "--key", "launch_at_login", "--value", "false", "--reason", "不需要")] {
            #expect(result.status == .invalid)
            #expect(result.errors.contains("app-decisions.json"))
        }
        #expect(try sandbox.contents("app-decisions.json") == content)
    }

    @Test func invalidEntryIsFoundWhenTheQuestionDoesNotApply() throws {
        let sandbox = try Sandbox()
        let content = #"{"launch_at_login":{"value":"yes"}}"#
        try sandbox.file("app-decisions.json", content)
        #expect(decisions("check", in: sandbox, "iOS").status == .invalid)
        #expect(decisions("set", in: sandbox, "iOS", "--key", "distribution", "--value", "[]", "--reason", "自己用").status == .invalid)
        #expect(try sandbox.contents("app-decisions.json") == content)
    }

    @Test func linkOrDirectoryIsNotReplaced() throws {
        let sandbox = try Sandbox()
        let target = try sandbox.file("elsewhere.json", "{}")
        let file = sandbox.root.appending(path: "app-decisions.json")
        try FileManager.default.createSymbolicLink(at: file, withDestinationURL: target)
        #expect(decisions("check", in: sandbox).status == .invalid)
        try FileManager.default.removeItem(at: file)
        try sandbox.directory("app-decisions.json")
        #expect(decisions("check", in: sandbox).status == .invalid)
    }
}

@Suite("decisions set")
struct SetTests {
    @Test func writesValueReasonAndToday() throws {
        let sandbox = try Sandbox()
        let result = decisions("set", in: sandbox, "macOS", "--key", "launch_at_login", "--value", "true", "--reason", " 選單列工具 ")
        #expect(result.status == .ok)
        let entry = try #require(try json(sandbox.contents("app-decisions.json"))["launch_at_login"] as? [String: Any])
        #expect(entry["value"] as? Bool == true)
        #expect(entry["reason"] as? String == "選單列工具")
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        #expect(entry["decided"] as? String == formatter.string(from: .now))
        #expect(try status(of: "launch_at_login", in: decisions("check", in: sandbox)) == "decided")
    }

    @Test func otherKeysAreKept() throws {
        let sandbox = try Sandbox()
        try sandbox.file("app-decisions.json", #"{"from_the_future":{"nested":[1,2.5,true,null,"a/b"]},\#(distribution)}"#)
        #expect(decisions("set", in: sandbox, "macOS", "--key", "launch_at_login", "--value", "false", "--reason", "不需要").status == .ok)
        let saved = try json(sandbox.contents("app-decisions.json"))
        let expected = try json(#"{"nested":[1,2.5,true,null,"a/b"]}"#)
        #expect(saved["from_the_future"] as? NSDictionary == expected as NSDictionary)
        #expect(saved["distribution"] != nil)
        #expect(try sandbox.contents("app-decisions.json").contains("a/b"))
    }

    @Test(arguments: [
        ("iOS", "distribution", #"["github-release"]"#, "給別人下載"),
        ("iOS", "launch_at_login", "true", "常駐"),
        ("macOS", "version", #""1.0.0""#, "版本"),
        ("macOS", "launch_at_login", "yes", "常駐"),
        ("macOS", "launch_at_login", "1", "常駐"),
        ("macOS", "launch_at_login", "true", "  "),
        ("macOS", "distribution", #"["web"]"#, "網站")
    ])
    func refusedInputWritesNothing(platforms: String, key: String, value: String, reason: String) throws {
        let sandbox = try Sandbox()
        #expect(decisions("set", in: sandbox, platforms, "--key", key, "--value", value, "--reason", reason).status == .usage)
        #expect(!sandbox.has("app-decisions.json"))
    }

    @Test func emptyListIsADecision() throws {
        let sandbox = try Sandbox()
        #expect(decisions("set", in: sandbox, "iOS", "--key", "distribution", "--value", "[]", "--reason", "自己用").status == .ok)
        #expect(decisions("check", in: sandbox, "iOS").status == .ok)
    }
}

@Suite("decisions verify")
struct VerifyTests {
    private func sandbox(launchAtLogin: Bool) throws -> Sandbox {
        let sandbox = try Sandbox()
        try sandbox.file("app-decisions.json",
                         #"{"launch_at_login":{"value":\#(launchAtLogin),"reason":"r","decided":"2026-12-24"},\#(distribution)}"#)
        return sandbox
    }

    @Test func decidedAndImplemented() throws {
        let sandbox = try sandbox(launchAtLogin: true)
        try sandbox.file("App/LoginItem.swift", "let a = \"// \"; try SMAppService\n    .mainApp.register()")
        #expect(decisions("verify", in: sandbox).status == .ok)
    }

    @Test func textInCommentsAndStringsIsNotTheFeature() throws {
        let sandbox = try sandbox(launchAtLogin: true)
        try sandbox.file("App/App.swift", """
        // SMAppService.mainApp.register()
        /* outer /* SMAppService.mainApp */ SMAppService.mainApp */
        let help = "SMAppService.mainApp"
        let raw = #"a " SMAppService.mainApp"#
        """)
        let result = decisions("verify", in: sandbox)
        #expect(result.status == .failed)
        #expect(result.output.contains("launch_at_login"))
    }

    @Test func declinedButImplementedNamesTheFile() throws {
        let sandbox = try sandbox(launchAtLogin: false)
        try sandbox.file("App/Login.swift", "try SMAppService.mainApp.register()")
        let result = decisions("verify", in: sandbox)
        #expect(result.status == .failed)
        #expect(result.output.hasSuffix("：App/Login.swift\n"))
    }

    @Test func otherAppsAndBuildProductsAreNotRead() throws {
        let sandbox = try sandbox(launchAtLogin: false)
        try sandbox.file("Other/project.yml")
        for path in ["Other/A.swift", ".build/A.swift", "build/A.swift", "DerivedData/A.swift"] {
            try sandbox.file(path, "SMAppService.mainApp")
        }
        #expect(decisions("verify", in: sandbox).status == .ok)
    }

    @Test func undecidedIsNotAgreement() throws {
        #expect(decisions("verify", in: try Sandbox()).status == .incomplete)
    }

    @Test func notApplicableIsNotCompared() throws {
        let sandbox = try Sandbox()
        try sandbox.file("app-decisions.json", #"{"distribution":{"value":["testflight"],"reason":"r","decided":"2026-12-24"}}"#)
        try sandbox.file("A.swift", "SMAppService.mainApp")
        #expect(decisions("verify", in: sandbox, "iOS").status == .ok)
    }
}

@Suite("引數")
struct ArgumentTests {
    @Test(arguments: [
        [], ["unknown"], ["decisions"], ["decisions", "delete"], ["decisions", "find", "--from"],
        ["decisions", "find", "--from", "/", "--from", "/"], ["decisions", "check"], ["decisions", "find", "extra"],
        ["decisions", "check", "--catalog", "x", "--project-dir", "/no/such/place", "--platforms", "macOS"],
        ["decisions", "check", "--catalog", "x", "--project-dir", "/", "--platforms", "Android"],
        ["decisions", "check", "--catalog", "x", "--project-dir", "/", "--platforms", "iOS,"]
    ])
    func usageErrors(arguments: [String]) {
        #expect(AppToolsCommand.run(arguments).status == .usage)
    }
}
