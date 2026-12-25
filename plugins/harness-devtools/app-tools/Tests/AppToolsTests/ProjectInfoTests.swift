import Foundation
import Testing
@testable import AppTools

/// The shape `xcodebuild -showBuildSettings -json` prints, with only the settings that are read.
private func buildSettings(_ changes: [String: String] = [:], without removed: String? = nil,
                           target: String = "Example", type: String = "application") -> [String: Any] {
    var settings: [String: String] = [
        "PRODUCT_TYPE": "com.apple.product-type.\(type)", "PRODUCT_BUNDLE_IDENTIFIER": "org.example.app",
        "MARKETING_VERSION": "1.2.0", "CURRENT_PROJECT_VERSION": "7", "PRODUCT_NAME": "Example",
        "SUPPORTED_PLATFORMS": "iphoneos iphonesimulator macosx"
    ]
    settings.merge(changes) { _, new in new }
    if let removed { settings[removed] = nil }
    return ["action": "build", "target": target, "buildSettings": settings]
}

private func info(_ targets: [[String: Any]], scheme: String = "Example") throws -> ProjectInfo {
    try ProjectInfo(buildSettings: JSONSerialization.data(withJSONObject: targets), scheme: scheme)
}

@Suite("project-info")
struct ProjectInfoTests {
    @Test func readsTheAppTarget() throws {
        let result = try json(info([buildSettings(target: "Kit", type: "framework"), buildSettings()]).json())
        #expect(result as NSDictionary == [
            "bundle_id": "org.example.app", "version": "1.2.0", "build": "7",
            "platforms": ["iOS", "macOS"], "product_name": "Example"
        ] as NSDictionary)
    }

    @Test(arguments: ["MARKETING_VERSION", "CURRENT_PROJECT_VERSION", "PRODUCT_BUNDLE_IDENTIFIER", "SUPPORTED_PLATFORMS"])
    func missingValueIsNamed(setting: String) throws {
        let failure = try #require(throws: CommandFailure.self) { try info([buildSettings(without: setting)]) }
        #expect(failure.status == .invalid)
        #expect(failure.message.contains(setting))
    }

    @Test func helperAppIsNotTakenForTheApp() throws {
        let helper = buildSettings(["PRODUCT_BUNDLE_IDENTIFIER": "org.example.helper"], target: "Helper")
        #expect(try info([helper, buildSettings()]).bundleID == "org.example.app")
        #expect(throws: CommandFailure.self) { try info([helper, buildSettings()], scheme: "Everything") }
    }

    @Test func projectThatWasNotGenerated() throws {
        let sandbox = try Sandbox()
        try sandbox.file("project.yml")
        let result = AppToolsCommand.run(["project-info", "--project-dir", sandbox.root.filePath])
        #expect(result.status == .invalid)
        #expect(result.errors.contains("xcodegen"))
    }

    @Test func schemes() throws {
        let list = #"{"project":{"configurations":["Debug"],"name":"Example","schemes":["Example","Kit"],"targets":["Example"]}}"#
        #expect(try ProjectInfo.schemes(from: Data(list.utf8)) == ["Example", "Kit"])
    }
}
