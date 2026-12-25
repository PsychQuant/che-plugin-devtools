import Foundation
import Testing
@testable import AppTools

@Suite struct SigningTests {
    let sandbox = try! Sandbox()
    let log = CommandLog()

    /// An app with a helper, and a command line tool beside it.
    func release() throws {
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Example", "CFBundleIdentifier": "org.example.App",
                                                                         "CFBundlePackageType": "APPL"], format: .xml, options: 0)
        try sandbox.file("release/Example.app/Contents/Info.plist", String(decoding: info, as: UTF8.self))
        for path in ["Example.app/Contents/MacOS/Example", "Example.app/Contents/Helpers/tool", "example"] {
            let target = sandbox.root.appending(path: "release/\(path)")
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: target)
        }
        try sandbox.file("app.entitlements", #"<?xml version="1.0"?><plist version="1.0"><dict><key>com.apple.security.cs.allow-jit</key><true/></dict></plist>"#)
    }

    static let items = """
    {"path": "release/Example.app/Contents/Helpers/tool", "identifier": "org.example.App.tool"},
    {"path": "release/example", "identifier": "org.example.cli"},
    {"path": "release/Example.app", "identifier": "org.example.App", "entitlements": "app.entitlements"}
    """

    func sign(_ items: String = items, architectures: String = #"["arm64","x86_64"]"#, system: System? = nil) throws -> CommandResult {
        try sandbox.file("manifest.json", #"{"architectures": \#(architectures), "items": [\#(items)]}"#)
        return AppToolsCommand.run(["sign", "--manifest", sandbox.root.appending(path: "manifest.json").filePath, "--identity", "-"],
                                   system: system ?? recording())
    }

    /// `missing` is a path whose binary has only arm64.
    func recording(missing: String? = nil) -> System {
        var system = System.live
        system.run = { [log] executable, arguments, _, _ in
            log.commands.append([executable] + arguments)
            let path = arguments.last ?? ""
            if executable == "/usr/bin/lipo" {
                return .init(status: 0, output: Data((missing.map(path.hasSuffix) == true ? "arm64\n" : "x86_64 arm64\n").utf8), errors: "")
            }
            return .init(status: 0, output: Data(), errors: "")
        }
        return system
    }

    var signatures: [[String]] { log.commands.filter { $0.contains("--sign") } }

    @Test func `each item keeps its own identifier and entitlements, the app comes last`() throws {
        try release()
        let result = try sign()
        #expect(result.status == .ok, "\(result.errors)")
        #expect(log.commands.prefix(3).allSatisfy { $0[0] == "/usr/bin/lipo" })
        #expect(signatures.map { $0[$0.firstIndex(of: "--identifier")! + 1] } == ["org.example.App.tool", "org.example.cli", "org.example.App"])
        #expect(signatures.allSatisfy { $0.contains("runtime") && $0.contains("--timestamp") && !$0.contains("--deep") })
        #expect(signatures.map { $0.contains("--entitlements") } == [false, false, true])
    }

    @Test func `a missing architecture signs nothing`() throws {
        try release()
        let result = try sign(system: recording(missing: "release/example"))
        #expect(result.status == .failed)
        #expect(result.errors.contains("release/example 缺少架構 x86_64"))
        #expect(signatures.isEmpty)
    }

    @Test(arguments: [
        (#"{"path": "release/Example.app", "identifier": "a"}, {"path": "release/Example.app/Contents/Helpers/tool", "identifier": "b"}"#, "之後"),
        (#"{"path": "release/example", "identifier": "a"}, {"path": "release/../release/example", "identifier": "b"}"#, "兩次"),
        (#"{"path": "release/nothing", "identifier": "a"}"#, "找不到"),
        (#"{"path": "release/example", "identifier": "a b"}"#, "識別名稱"),
        (#"{"path": "release/example", "identifier": "a", "entitlement": "app.entitlements"}"#, "entitlement"),
        (#"{"path": "release/example", "identifier": "a", "entitlements": "none"}"#, "entitlements"),
        (#"{"path": "release/example"}"#, "identifier"),
        ("", "不能是空的")
    ])
    func `an invalid manifest signs nothing`(items: String, reason: String) throws {
        try release()
        let result = try sign(items)
        #expect(result.status == .usage)
        #expect(result.errors.contains(reason), "\(result.errors)")
        #expect(log.commands.isEmpty)
    }

    @Test func `the executable of a framework is checked`() throws {
        let info = try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Kit"], format: .xml, options: 0)
        try sandbox.file("release/Kit.framework/Versions/A/Resources/Info.plist", String(decoding: info, as: UTF8.self))
        try sandbox.file("release/Kit.framework/Versions/A/Kit")
        for (link, target) in [("Versions/Current", "A"), ("Resources", "Versions/Current/Resources"), ("Kit", "Versions/Current/Kit")] {
            try FileManager.default.createSymbolicLink(atPath: sandbox.root.appending(path: "release/Kit.framework/\(link)").filePath, withDestinationPath: target)
        }
        let result = try sign(#"{"path": "release/Kit.framework", "identifier": "org.example.Kit"}"#)
        #expect(result.status == .ok, "\(result.errors)")
        #expect(log.commands[0].last?.hasSuffix("release/Kit.framework/Kit") == true)
    }

    /// Ad hoc signing needs no certificate, so the real tools can run.
    @Test func `the real codesign accepts the result`() throws {
        try release()
        var system = System.live
        let live = system.run
        system.run = { executable, arguments, directory, environment in
            // An ad hoc signature cannot carry a timestamp from Apple.
            try live(executable, arguments.filter { $0 != "--timestamp" }, directory, environment)
        }
        let result = try sign(architectures: #"["arm64e"]"#, system: system)
        #expect(result.status == .ok, "\(result.errors)")
        #expect(result.output.contains("（org.example.App）\n  權限：com.apple.security.cs.allow-jit"))
        #expect(result.output.contains("（org.example.cli）\n  權限：無"))
        let display = try Tool.run(URL(filePath: "/usr/bin/codesign"), ["-d", "--verbose=2", "--entitlements", "-", "release/Example.app"], in: sandbox.root)
        #expect(display.message.contains("runtime"))
        #expect(display.message.contains("allow-jit"))
    }
}
