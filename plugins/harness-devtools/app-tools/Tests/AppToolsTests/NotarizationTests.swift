import Foundation
import Testing
@testable import AppTools

/// Answers like Apple's tools; `ditto` really runs.
final class AppleFake {
    static let id = "2efe2717-52ef-43a5-96dc-0797e4ca1041"
    let log = CommandLog()
    var statuses = ["Accepted"]
    var submitOutput: String? = #"{"id": "\#(AppleFake.id)", "message": "Successfully uploaded file"}"#
    var historyKnowsSubmission = false
    var historyFails = false
    var staplerFails = false
    var ticketFailures = 0
    var slept = 0

    func count(_ word: String) -> Int { log.commands.count { $0.contains(word) } }

    var system: System {
        var system = System.live
        system.sleep = { self.slept += $0 }
        system.run = { executable, arguments, directory, _ in
            self.log.commands.append([executable] + arguments)
            func answer(_ text: String, status: Int32 = 0) -> Tool.Output { .init(status: status, output: Data(text.utf8), errors: "") }
            if executable == "/usr/bin/ditto" { return try Tool.run(URL(filePath: executable), arguments, in: directory) }
            if executable == "/usr/bin/codesign" {
                self.ticketFailures -= 1
                return answer("", status: self.ticketFailures >= 0 ? 3 : 0)
            }
            switch arguments[1] {
            case "submit": return self.submitOutput.map { answer($0) } ?? answer("connection lost", status: 1)
            case "history" where self.historyFails: return answer("offline", status: 1)
            case "staple" where self.staplerFails: return answer("no ticket", status: 65)
            case "history":
                let name = self.log.commands.first { $0.contains("submit") }.map { URL(filePath: $0[3]).lastPathComponent } ?? ""
                return answer(self.historyKnowsSubmission ? #"{"history": [{"id": "\#(Self.id)", "name": "\#(name)", "status": "In Progress"}]}"# : #"{"history": []}"#)
            case "info":
                let status = self.statuses.count > 1 ? self.statuses.removeFirst() : self.statuses[0]
                return status == "offline" ? answer("offline", status: 1) : answer(#"{"id": "\#(Self.id)", "status": "\#(status)"}"#)
            case "log": return answer(#"{"issues": [{"message": "The binary is not signed."}]}"#)
            case "staple":
                try Data("ticket".utf8).write(to: URL(filePath: arguments[2]).appending(path: "Contents/CodeResources"))
                return answer("")
            default: return answer("")
            }
        }
        return system
    }
}

@Suite struct NotarizationTests {
    let sandbox = try! Sandbox()
    let apple = AppleFake()

    init() throws {
        try sandbox.file("release/Example.app/Contents/MacOS/Example", "app")
        try sandbox.file("release/Example.app/Contents/Helpers/Inner.app/Contents/MacOS/Inner", "inner")
        try sandbox.file("release/README.txt", "text")
    }

    func addTool() throws {
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: sandbox.root.appending(path: "release/example"))
    }

    func notarize(output: String = "out.zip", state: String = "state") -> CommandResult {
        AppToolsCommand.run(["notarize", "--input", sandbox.root.appending(path: "release").filePath,
                             "--output", sandbox.root.appending(path: output).filePath, "--profile", "example-profile",
                             "--state-dir", sandbox.root.appending(path: state).filePath], system: apple.system)
    }

    @Test func `the approved app is stapled and packed again`() throws {
        apple.statuses = ["In Progress", "offline", "Accepted"]
        let result = notarize()
        #expect(result.status == .ok, "\(result.errors)")
        #expect(apple.slept == 60)
        #expect(apple.count("submit") == 1)
        #expect(apple.count("staple") == 1, "a nested app is not stapled on its own")
        let zip = try Data(contentsOf: sandbox.root.appending(path: "out.zip"))
        #expect(try ZipDirectory(zip).names.contains("Example.app/Contents/CodeResources"))
        #expect(result.output.contains(Digest.sha256(zip)))
        #expect(!sandbox.has("release/Example.app/Contents/CodeResources"), "the input stays unchanged")
        #expect(try FileManager.default.contentsOfDirectory(atPath: sandbox.root.filePath).sorted() == ["out.zip", "release", "state"])
    }

    @Test(arguments: ["Invalid", "Rejected"]) func `a refusal prints the reasons and makes no ZIP`(status: String) {
        apple.statuses = [status]
        let result = notarize()
        #expect(result.status == .failed)
        #expect(result.errors.contains("The binary is not signed."))
        #expect(!sandbox.has("out.zip"))
    }

    @Test func `running again waits for the same submission`() {
        apple.statuses = ["In Progress"]
        #expect(notarize().status == .unknown)
        #expect(!sandbox.has("out.zip"))
        apple.statuses = ["Accepted"]
        #expect(notarize().status == .ok)
        #expect(apple.count("submit") == 1)
    }

    @Test func `changed content is a new submission`() throws {
        #expect(notarize().status == .ok)
        try sandbox.file("release/README.txt", "changed")
        #expect(notarize(output: "second.zip").status == .ok)
        #expect(apple.count("submit") == 2)
    }

    @Test func `a lost answer is looked up before anything is sent again`() {
        apple.submitOutput = nil
        #expect(notarize().status == .unknown)
        apple.historyKnowsSubmission = true
        #expect(notarize().status == .ok)
        #expect(apple.count("submit") == 1)
    }

    @Test func `an answer that never reached Apple is sent again`() {
        apple.submitOutput = nil
        #expect(notarize().status == .unknown)
        apple.submitOutput = #"{"id": "\#(AppleFake.id)"}"#
        #expect(notarize().status == .ok)
        #expect(apple.count("submit") == 2)
    }

    @Test func `nothing is sent again while the history cannot be read`() {
        apple.submitOutput = nil
        #expect(notarize().status == .unknown)
        apple.historyFails = true
        #expect(notarize().status == .unknown)
        #expect(apple.count("submit") == 1)
    }

    @Test func `an unreadable record is not a reason to send again`() throws {
        #expect(notarize().status == .ok)
        let record = try #require(try FileManager.default.contentsOfDirectory(atPath: sandbox.root.appending(path: "state").filePath).first)
        try sandbox.file("state/\(record)", "{")
        #expect(notarize(output: "second.zip").status == .unknown)
        #expect(apple.count("submit") == 1)
    }

    @Test func `no ZIP is made when the ticket cannot be attached`() {
        apple.staplerFails = true
        #expect(notarize().status == .failed)
        #expect(!sandbox.has("out.zip"))
        apple.staplerFails = false
        #expect(notarize().status == .ok)
        #expect(apple.count("submit") == 1)
    }

    @Test func `the app itself is not an input`() throws {
        try sandbox.file("release/Example.app/Contents/Info.plist")
        let result = AppToolsCommand.run(["notarize", "--input", sandbox.root.appending(path: "release/Example.app").filePath, "--profile", "p",
                                          "--output", sandbox.root.appending(path: "out.zip").filePath, "--state-dir", sandbox.root.appending(path: "state").filePath],
                                         system: apple.system)
        #expect(result.status == .usage)
        #expect(apple.log.commands.isEmpty)
    }

    @Test func `a standalone executable is asked for until Apple answers`() throws {
        try addTool()
        apple.ticketFailures = 3
        let result = notarize()
        #expect(result.status == .ok, "\(result.errors)")
        #expect(apple.slept == 90)
        #expect(result.output.contains("獨立執行檔不能附票證"))
    }

    @Test func `a ticket that stays missing for ten minutes is unknown`() throws {
        try addTool()
        apple.ticketFailures = 1000
        let result = notarize()
        #expect(result.status == .unknown)
        #expect(apple.slept == 600)
        #expect(!sandbox.has("out.zip"))
    }

    @Test func `the paths are checked before anything is sent`() throws {
        #expect(notarize(output: "release/out.zip").status == .usage)
        #expect(notarize(state: "release/state").status == .usage)
        #expect(notarize(output: "out.dmg").status == .usage)
        try sandbox.file("old.zip")
        #expect(notarize(output: "old.zip").status == .usage)
        #expect(apple.log.commands.isEmpty)
        #expect(!sandbox.has("release/state"))
    }

    @Test func `no password can be passed`() {
        let result = AppToolsCommand.run(["notarize", "--password", "secret"], system: apple.system)
        #expect(result.status == .usage)
        #expect(!result.errors.contains("secret"))
    }
}
