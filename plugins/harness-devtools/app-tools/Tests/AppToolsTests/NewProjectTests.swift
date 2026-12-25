import Foundation
import Testing
@testable import AppTools

let hasXcodeGen = Tool.locate("xcodegen") != nil

func newProjectArguments(in directory: URL, platforms: String, _ more: String...) -> [String] {
    ["--templates", templatesDirectory.filePath, "--output", directory.filePath, "--name", "Example",
     "--bundle-id", "org.example.app", "--platforms", platforms] + more
}

@Suite("new-project")
struct NewProjectTests {
    /// Without a build: which platforms the project supports and that Xcode reads the values back.
    @Test(.enabled(if: hasXcodeGen, "沒有安裝 xcodegen"), arguments: ["iOS", "macOS", "iOS,macOS"])
    func xcodeReadsTheProject(platforms: String) throws {
        let sandbox = try Sandbox()
        let created = AppToolsCommand.run(["new-project"] + newProjectArguments(in: sandbox.root, platforms: platforms, "--display-name", #"範例 "A": #1"#))
        #expect(created.status == .ok, "\(created.errors)")
        #expect(created.output == "project.yml\nExample/ExampleApp.swift\nExample/ContentView.swift\nExample.xcodeproj\n")
        let info = AppToolsCommand.run(["project-info", "--project-dir", sandbox.root.filePath], system: .inside(sandbox))
        #expect(info.status == .ok, "\(info.errors)")
        #expect(try json(info.output) as NSDictionary == [
            "bundle_id": "org.example.app", "version": "0.1.0", "build": "1",
            "platforms": platforms.split(separator: ",").map(String.init), "product_name": "Example"
        ] as NSDictionary)
        #expect(AppToolsCommand.run(["project-info", "--project-dir", sandbox.root.filePath, "--scheme", "Other"], system: .inside(sandbox)).status == .usage)
    }

    /// One after another in one build directory: only the compiled SDK modules are kept between builds.
    @Test(.enabled(if: hasXcodeGen, "沒有安裝 xcodegen"), .serialized, arguments: [
        ("iOS", "iOS Simulator", false), ("macOS", "macOS", true), ("iOS,macOS", "iOS Simulator", true), ("iOS,macOS", "macOS", true)
    ])
    func builds(platforms: String, destination: String, launchAtLogin: Bool) throws {
        let sandbox = try Sandbox()
        let project = try sandbox.directory("project")
        var arguments = newProjectArguments(in: project, platforms: platforms, "--display-name", "範例 App")
        if launchAtLogin { arguments.append("--launch-at-login") }
        let created = try NewProjectCommand.run(arguments)
        #expect(created.status == .ok)
        #expect(sandbox.has("project/Example/LoginItem.swift") == launchAtLogin)
        let derived = URL.cachesDirectory.appending(path: "harness-devtools/template-builds", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: derived.appending(path: "Build"))
        let build = try Tool.run(URL(filePath: "/usr/bin/xcrun"), [
            "xcodebuild", "build", "-quiet", "-project", "Example.xcodeproj", "-scheme", "Example", "-configuration", "Debug",
            "-destination", "generic/platform=\(destination)", "-derivedDataPath", derived.filePath,
            "CODE_SIGNING_ALLOWED=NO", "ARCHS=arm64"
        ], in: project)
        #expect(!AppRoot.children(of: derived.appending(path: "Build/Products")).isEmpty)
        #expect(build.status == 0, "\(build.errors)\(String(decoding: build.output, as: UTF8.self))")
    }

    @Test func missingXcodeGenWritesNothing() throws {
        let sandbox = try Sandbox()
        let output = sandbox.root.appending(path: "new", directoryHint: .isDirectory)
        let failure = try #require(throws: CommandFailure.self) {
            try NewProjectCommand.run(newProjectArguments(in: output, platforms: "macOS"), searchPath: "/nonexistent")
        }
        #expect(failure.status == .invalid)
        #expect(failure.message.contains("brew install xcodegen"))
        #expect(!sandbox.has("new"))
    }

    @Test(.enabled(if: hasXcodeGen, "沒有安裝 xcodegen"),
          arguments: ["project.yml", "Example.xcodeproj/project.pbxproj", "Example/ContentView.swift", "Example", "Package.swift"])
    func existingFilesAreKept(path: String) throws {
        let sandbox = try Sandbox()
        try sandbox.file(path, "mine")
        let result = AppToolsCommand.run(["new-project"] + newProjectArguments(in: sandbox.root, platforms: "macOS"))
        #expect(result.status == .invalid)
        #expect(try sandbox.contents(path) == "mine")
        #expect(!sandbox.has("Example/ExampleApp.swift"))
        #expect(path == "project.yml" || !sandbox.has("project.yml"))
    }

    @Test(arguments: [
        ["--name", "My App"], ["--name", "1App"], ["--name", "../x"], ["--bundle-id", "example"], ["--bundle-id", "org.example.*"],
        ["--platforms", "tvOS"], ["--display-name", "a\nb: c"], ["--display-name", "$(HOME)"]
    ])
    func refusedArguments(change: [String]) throws {
        let sandbox = try Sandbox()
        var arguments = newProjectArguments(in: sandbox.root.appending(path: "new"), platforms: "macOS")
        if let index = arguments.firstIndex(of: change[0]) { arguments[index + 1] = change[1] } else { arguments += change }
        #expect(AppToolsCommand.run(["new-project"] + arguments).status == .usage)
        #expect(!sandbox.has("new"))
    }

    @Test func launchAtLoginNeedsMacOS() throws {
        let sandbox = try Sandbox()
        let arguments = newProjectArguments(in: sandbox.root, platforms: "iOS", "--launch-at-login")
        #expect(AppToolsCommand.run(["new-project"] + arguments).status == .usage)
    }
}
