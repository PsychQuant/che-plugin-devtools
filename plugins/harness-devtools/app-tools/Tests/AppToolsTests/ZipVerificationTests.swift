import CryptoKit
import Foundation
import Testing
@testable import AppTools

/// Builds ZIP files byte by byte, including ones no archiver would write.
struct ZipFixture {
    struct Entry {
        var name: String
        var data = Data()
        var mode: UInt16 = 0o100644
        var flags: UInt16 = 0
        var method: UInt16 = 0
        var extra = Data()
        /// The name in the local header, when it differs from the central directory.
        var localName: String?
        var localFlags: UInt16?
        /// The uncompressed size, when it differs from the data.
        var size: UInt32?
        var localSize: UInt32?
        /// Bytes after the data, for entries with a data descriptor.
        var descriptor = Data()
    }

    var entries: [Entry]
    var prefix = Data()
    var zip64Locator = false

    func data() -> Data {
        var body = prefix
        var central = Data()
        for entry in entries {
            let offset = UInt32(body.count)
            let name = Data(entry.name.utf8), local = Data((entry.localName ?? entry.name).utf8)
            let size = UInt32(entry.data.count)
            body += le32(0x0403_4b50) + le16(20) + le16(entry.localFlags ?? entry.flags) + le16(entry.method) + le32(0) + le32(crc32(entry.data))
            body += le32(entry.localSize ?? size) + le32(entry.size ?? size) + le16(UInt16(local.count)) + le16(0) + local + entry.data + entry.descriptor
            central += le32(0x0201_4b50) + le16(0x0314) + le16(20) + le16(entry.flags) + le16(entry.method) + le32(0)
            central += le32(crc32(entry.data)) + le32(size) + le32(entry.size ?? size) + le16(UInt16(name.count)) + le16(UInt16(entry.extra.count))
            central += le16(0) + le16(0) + le16(0) + le32(UInt32(entry.mode) << 16) + le32(offset) + name + entry.extra
        }
        let start = UInt32(body.count)
        body += central
        if zip64Locator { body += le32(0x0706_4b50) + Data(count: 16) }
        body += le32(0x0605_4b50) + le16(0) + le16(0) + le16(UInt16(entries.count)) + le16(UInt16(entries.count))
        return body + le32(UInt32(central.count)) + le32(start) + le16(0)
    }

    func descriptor(_ data: Data, size: UInt32? = nil, uncompressed: UInt32? = nil) -> Data {
        le32(0x0807_4b50) + le32(crc32(data)) + le32(size ?? UInt32(data.count)) + le32(uncompressed ?? UInt32(data.count))
    }

    private func le16(_ value: UInt16) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
    private func le32(_ value: UInt32) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }

    private func crc32(_ data: Data) -> UInt32 {
        ~data.reduce(~UInt32(0)) { sum, byte in
            (0..<8).reduce(sum ^ UInt32(byte)) { value, _ in value & 1 == 1 ? (value >> 1) ^ 0xEDB8_8320 : value >> 1 }
        }
    }
}

@Suite struct ZipVerificationTests {
    let sandbox = try! Sandbox()

    static func app(_ name: String = "Example App.app", id: String = "org.example.App", version: String = "2.0",
                    under parent: String = "") throws -> [ZipFixture.Entry] {
        let info = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleVersion": "8"]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        return [.init(name: "\(parent)\(name)/Contents/Info.plist", data: plist),
                .init(name: "\(parent)\(name)/Contents/MacOS/Example", data: Data("#!/bin/bash\nexit 1\n".utf8), mode: 0o100755)]
    }

    func verify(_ data: Data, digest: String? = nil, team: String = "TESTTEAM01", id: String = "org.example.App",
                version: String = "2.0", nested: [String] = [], system: System = .live) throws -> CommandResult {
        let zip = sandbox.root.appending(path: "archive.zip")
        try data.write(to: zip)
        let sum = digest ?? SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return AppToolsCommand.run(["verify-zip", "--zip", zip.filePath, "--sha256", sum, "--team", team,
                                    "--bundle-id", id, "--version", version] + nested, system: system)
    }

    /// Records what runs. `ditto` really extracts; `refusing` is a part of a signing requirement that is not met.
    func signed(refusing: String? = nil, log: CommandLog) -> System {
        var system = System.live
        system.run = { executable, arguments, directory, environment in
            log.commands.append([executable] + arguments)
            if executable == "/usr/bin/ditto" { return try Tool.run(URL(filePath: executable), arguments, in: directory) }
            let refused = refusing.map { part in arguments.contains { $0.contains(part) } } ?? false
            return .init(status: refused ? 3 : 0, output: Data(), errors: "")
        }
        return system
    }

    // The eleven refusals of the former verify-app-zip.sh, in its order.

    @Test func `1 missing arguments are a usage error`() {
        let result = AppToolsCommand.run(["verify-zip", "--zip", catalogFile.filePath])
        #expect(result.status == .usage)
        #expect(result.errors.contains("--sha256"))
    }

    @Test func `2 a digest that is not SHA-256 is a usage error`() throws {
        let result = try verify(ZipFixture(entries: Self.app()).data(), digest: "none")
        #expect(result.status == .usage)
        #expect(result.errors.contains("可信來源"))
    }

    @Test func `3 a different digest stops before extraction`() throws {
        let log = CommandLog()
        let result = try verify(ZipFixture(entries: Self.app()).data(), digest: String(repeating: "0", count: 64), system: signed(log: log))
        #expect(result.status == .failed)
        #expect(result.errors.contains("SHA-256 不符"))
        #expect(log.commands.isEmpty)
    }

    @Test func `4 a malformed team is a usage error`() throws {
        let result = try verify(ZipFixture(entries: Self.app()).data(), team: "wrong")
        #expect(result.status == .usage)
        #expect(result.errors.contains("團隊識別碼格式"))
    }

    @Test func `5 a different bundle identifier is refused`() throws {
        let result = try verify(ZipFixture(entries: Self.app()).data(), id: "org.example.Other")
        #expect(result.status == .failed)
        #expect(result.errors.contains("識別碼不符"))
    }

    @Test func `6 a different version is refused`() throws {
        let result = try verify(ZipFixture(entries: Self.app()).data(), version: "2.1")
        #expect(result.status == .failed)
        #expect(result.errors.contains("版本不符"))
    }

    @Test func `7 an unsigned app is refused by the real codesign`() throws {
        let result = try verify(ZipFixture(entries: Self.app()).data())
        #expect(result.status == .failed)
        #expect(result.errors.contains("簽章無效"))
    }

    @Test(arguments: [("../Outside.app", "路徑不安全"), ("Another.app", "位於 Contents")])
    func `8 and 9 a nested path outside Contents is a usage error`(path: String, reason: String) throws {
        let nested = ["--nested", path, "--nested-bundle-id", "org.example.Payload", "--nested-version", "2.0"]
        let result = try verify(ZipFixture(entries: Self.app()).data(), nested: nested)
        #expect(result.status == .usage)
        #expect(result.errors.contains(reason))
    }

    @Test func `10 two top-level apps are refused`() throws {
        let result = try verify(ZipFixture(entries: [.init(name: "A.app/x"), .init(name: "B.app/y")]).data())
        #expect(result.status == .failed)
        #expect(result.errors.contains("一個頂層"))
    }

    @Test func `11 a symbolic link is refused`() throws {
        let link = ZipFixture.Entry(name: "Example.app/link", data: Data("Contents".utf8), mode: 0o120777)
        let result = try verify(ZipFixture(entries: [link]).data())
        #expect(result.status == .failed)
        #expect(result.errors.contains("符號連結"))
    }

    // Refusals the former script did not have.

    @Test(arguments: ["../outside", "/etc/outside", "A.app/../../outside", "A.app\\..\\outside", "A.app//x", "A.app/\u{1}x",
                      "../\u{301}x", "A.app/../\u{301}x/../../y", "/\u{301}x", "A.app\\\u{301}x"])
    func `an unsafe entry name is refused`(name: String) throws {
        let log = CommandLog()
        let result = try verify(ZipFixture(entries: [.init(name: name)]).data(), system: signed(log: log))
        #expect(result.status == .failed)
        #expect(result.errors.contains("路徑不安全"))
        #expect(log.commands.isEmpty)
    }

    @Test func `unsupported ZIP features are refused before extraction`() throws {
        let entry = try #require(Self.app().first)
        var encrypted = entry, zip64 = entry, method = entry, unicode = entry, renamed = entry, flags = entry, size = entry, descriptor = entry
        encrypted.flags = 1
        zip64.extra = Data([1, 0, 8, 0] + [UInt8](repeating: 0, count: 8))
        method.method = 12
        unicode.extra = Data([0x75, 0x70, 5, 0, 1, 0, 0, 0, 0])
        renamed.localName = "Example App.app/Contents/Info.other"
        flags.localFlags = 0x0800
        size.localSize = UInt32(entry.data.count) - 1
        descriptor.flags = 8
        descriptor.descriptor = ZipFixture(entries: []).descriptor(entry.data, size: 1)
        let archives = [ZipFixture(entries: [encrypted]), .init(entries: [zip64]), .init(entries: [method]), .init(entries: [unicode]),
                        .init(entries: [renamed]), .init(entries: [flags]), .init(entries: [size]), .init(entries: [descriptor]),
                        .init(entries: [entry], zip64Locator: true),
                        .init(entries: [entry], prefix: Data("hidden".utf8))]
        for (index, archive) in archives.enumerated() {
            let log = CommandLog()
            let result = try verify(archive.data(), system: signed(log: log))
            #expect(result.status == .failed, "archive \(index)")
            #expect(result.errors.contains("ZIP 格式不支援"), "archive \(index): \(result.errors)")
            #expect(log.commands.isEmpty, "archive \(index)")
        }
    }

    /// The attack of a reader that decompresses until the stream ends: the rest of the entry would be read as more entries.
    @Test func `data after the compressed stream is refused`() throws {
        let text = Data(String(repeating: "text ", count: 500).utf8)
        let stream = try (text as NSData).compressed(using: .zlib) as Data
        func archive(_ content: Data) -> Data {
            var entry = ZipFixture.Entry(name: "A.app/x", data: content, flags: 8, method: 8)
            entry.size = UInt32(text.count)
            entry.descriptor = ZipFixture(entries: []).descriptor(content, uncompressed: entry.size)
            return ZipFixture(entries: [entry]).data()
        }
        #expect(try ZipDirectory(archive(stream)).names == ["A.app/x"])
        let hidden = ZipFixture(entries: [.init(name: "A.app/link", data: Data("/tmp".utf8), mode: 0o120777)]).data()
        for content in [stream + hidden, stream.dropLast(3), Data("not compressed".utf8)] {
            let failure = try #require(throws: CommandFailure.self) { try ZipDirectory(archive(content)) }
            #expect(failure.message.contains("壓縮內容的長度"))
        }
    }

    @Test func `a linked ZIP is copied, not linked`() throws {
        let data = try ZipFixture(entries: Self.app()).data()
        try data.write(to: sandbox.root.appending(path: "real.zip"))
        try FileManager.default.createSymbolicLink(atPath: sandbox.root.appending(path: "link.zip").filePath, withDestinationPath: "real.zip")
        let result = AppToolsCommand.run(["verify-zip", "--zip", sandbox.root.appending(path: "link.zip").filePath, "--sha256", Digest.sha256(data),
                                          "--team", "TESTTEAM01", "--bundle-id", "org.example.App", "--version", "2.0"], system: signed(log: CommandLog()))
        #expect(result.status == .ok, "\(result.errors)")
    }

    @Test func `extracted files that the directory does not list are refused`() throws {
        var system = signed(log: CommandLog())
        let run = system.run
        system.run = { executable, arguments, directory, environment in
            let result = try run(executable, arguments, directory, environment)
            if executable == "/usr/bin/ditto" { try Data().write(to: URL(filePath: arguments[3]).appending(path: "Example App.app/Contents/extra")) }
            return result
        }
        let result = try verify(ZipFixture(entries: Self.app()).data(), system: system)
        #expect(result.status == .failed)
        #expect(result.errors.contains("目錄紀錄不同"))
    }

    @Test func `names that collide on a Mac are refused`() throws {
        let result = try verify(ZipFixture(entries: [.init(name: "A.app/x"), .init(name: "A.app/X")]).data())
        #expect(result.status == .failed)
        #expect(result.errors.contains("重複"))
    }

    @Test(arguments: [Data(), Data("not a zip".utf8), Data(count: 200)])
    func `a file that is not a ZIP is refused`(data: Data) throws {
        #expect(try verify(data).status == .failed)
    }

    @Test func `a truncated ZIP is refused without a crash`() throws {
        let whole = try ZipFixture(entries: Self.app()).data()
        for length in stride(from: 1, to: whole.count, by: 7) {
            #expect(throws: CommandFailure.self) { try ZipDirectory(Data(whole.prefix(length))) }
            #expect(throws: CommandFailure.self) { try ZipDirectory(Data(whole.suffix(length))) }
        }
    }

    // Accepted archives.

    @Test func `every check runs on a signed app`() throws {
        let log = CommandLog()
        let result = try verify(ZipFixture(entries: Self.app()).data(), system: signed(log: log))
        #expect(result.status == .ok, "\(result.errors)")
        #expect(result.output.contains("Example App.app 2.0（8）"))
        let names = log.commands.map { $0.prefix(3).filter { !$0.hasSuffix(".app") }.joined(separator: " ") }
        let verify = "/usr/bin/codesign --verify --all-architectures"
        #expect(names == ["/usr/bin/ditto -x -k", verify, verify, verify, verify,
                          "/usr/bin/xcrun stapler validate", "/usr/bin/syspolicy_check distribution",
                          "/usr/sbin/spctl --assess --type"])
    }

    @Test(arguments: [("identifier \"org.example.App\"", "簽章識別碼不符"), ("subject.OU] = \"TESTTEAM01\"", "團隊不符"), ("6.1.13", "Developer ID Application")])
    func `another signer is refused`(part: String, reason: String) throws {
        let result = try verify(ZipFixture(entries: Self.app()).data(), system: signed(refusing: part, log: CommandLog()))
        #expect(result.status == .failed)
        #expect(result.errors.contains(reason))
    }

    @Test func `a bundle identifier cannot change the signing requirement`() throws {
        let result = try verify(ZipFixture(entries: Self.app()).data(), id: "x\" or anchor apple or identifier \"y")
        #expect(result.status == .usage)
    }

    /// The real codesign must read the requirements; an Apple tool meets the identifier but not Developer ID.
    @Test func `the requirements are valid`() throws {
        let tool = try Tool.run(URL(filePath: "/usr/bin/codesign"), ["--display", "--verbose=2", "/usr/bin/true"], in: sandbox.root).message
        let id = try #require(tool.firstMatch(of: /Identifier=(\S+)/)?.1)
        let answers = try SigningRequirement.checks(identifier: String(id), team: "TESTTEAM01").map { check in
            try Tool.run(URL(filePath: "/usr/bin/codesign"), ["--verify", "-R", check.requirement, "/usr/bin/true"], in: sandbox.root)
        }
        #expect(answers.map(\.status) == [0, 3, 3], "\(answers.map(\.message))")
    }

    @Test(arguments: [("org.example.Payload", ToolStatus.ok), ("org.example.Different", .failed)])
    func `a nested app is checked too`(id: String, status: ToolStatus) throws {
        let payload = try Self.app("Payload.app", id: "org.example.Payload", under: "Example App.app/Contents/Helpers/")
        let nested = ["--nested", "Contents/Helpers/Payload.app", "--nested-bundle-id", id, "--nested-version", "2.0"]
        let result = try verify(ZipFixture(entries: Self.app() + payload).data(), nested: nested, system: signed(log: CommandLog()))
        #expect(result.status == status)
        #expect((result.output + result.errors).contains("Payload.app"))
    }

    @Test func `an archive made by ditto is readable`() throws {
        try sandbox.file("in/Example.app/Contents/資料 é.txt", String(repeating: "x", count: 5000))
        let zip = sandbox.root.appending(path: "ditto.zip")
        let result = try Tool.run(URL(filePath: "/usr/bin/ditto"), ["-c", "-k", "in", zip.filePath], in: sandbox.root)
        #expect(result.status == 0)
        #expect(try ZipDirectory(Data(contentsOf: zip)).names.contains { $0.hasSuffix(".txt") })
    }
}
