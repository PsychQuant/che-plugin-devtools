import CryptoKit
import Foundation
import zlib

/// Checks a downloaded app without opening it. Everything that can be read from the bytes is checked before extraction.
enum VerifyZipCommand {
    private struct Expected {
        let bundleID: String
        let version: String
        let team: String
    }

    static func run(_ arguments: [String], system: System) throws -> CommandResult {
        let nestedNames = ["--nested", "--nested-bundle-id", "--nested-version"]
        let options = try Options(arguments, values: Set(["--zip", "--sha256", "--team", "--bundle-id", "--version"] + nestedNames))
        let digest = try options.required("--sha256").lowercased()
        guard Digest.isSHA256(digest) else { throw CommandFailure(.usage, "--sha256 不是 SHA-256 值，請從可信來源取得。") }
        let team = try options.required("--team")
        guard team.wholeMatch(of: /[A-Z0-9]{10}/) != nil else { throw CommandFailure(.usage, "開發團隊識別碼格式不正確：\(team)") }
        let expected = try Expected(bundleID: options.required("--bundle-id"), version: options.required("--version"), team: team)
        var nested: (path: String, expected: Expected)?
        if nestedNames.contains(where: { options.optional($0) != nil }) {
            let path = try options.required("--nested")
            guard ZipDirectory.isSafe(path) else { throw CommandFailure(.usage, "--nested 的路徑不安全：\(path)") }
            guard path.hasPrefix("Contents/"), path.hasSuffix(".app") else { throw CommandFailure(.usage, "--nested 必須是位於 Contents 內的 .app。") }
            nested = try (path, Expected(bundleID: options.required("--nested-bundle-id"), version: options.required("--nested-version"), team: team))
        }
        for id in [expected.bundleID, nested?.expected.bundleID].compactMap({ $0 }) where !SigningRequirement.isIdentifier(id) {
            throw CommandFailure(.usage, "App 識別碼格式不正確：\(id)")
        }
        let zip = try options.file("--zip")

        return try withScratchDirectory { scratch in
            // Checks and extraction use one private copy, so the file cannot change between them.
            let copy = scratch.appending(path: "archive.zip")
            try FileManager.default.copyItem(at: zip.resolvingSymlinksInPath(), to: copy)
            let data = try Data(contentsOf: copy, options: .mappedIfSafe)
            guard Digest.sha256(data) == digest else { throw CommandFailure(.failed, "SHA-256 不符，停止解壓縮。") }
            let directory = try ZipDirectory(data)
            let appName = try directory.singleApp()
            var passed = ["ZIP 的 SHA-256 相符。", "ZIP 只有一個頂層 App，沒有不安全的路徑或符號連結。"]

            let unpacked = scratch.appending(path: "unpacked", directoryHint: .isDirectory)
            try system.require("/usr/bin/ditto", ["-x", "-k", copy.filePath, unpacked.filePath], in: scratch, failure: "無法解壓縮")
            let app = unpacked.appending(path: appName, directoryHint: .isDirectory)
            guard !hasSymbolicLink(under: unpacked), files(under: unpacked) == directory.files else {
                throw CommandFailure(.failed, "解壓縮的內容和 ZIP 的目錄紀錄不同。")
            }
            passed.append(try check(app, expected, system))
            if let nested { passed.append(try check(app.appending(path: nested.path, directoryHint: .isDirectory), nested.expected, system)) }
            return CommandResult(.ok, output: passed.joined(separator: "\n"))
        }
    }

    private static func hasSymbolicLink(under directory: URL) -> Bool {
        let items = FileManager.default.enumerator(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey])
        return items?.contains { ($0 as? URL)?.isSymbolicLink == true } ?? true
    }

    private static func files(under directory: URL) -> Set<String> {
        let paths = FileManager.default.enumerator(atPath: directory.filePath)?.compactMap { $0 as? String } ?? []
        return Set(paths.filter { !directory.appending(path: $0).isDirectory }.map(\.precomposedStringWithCanonicalMapping))
    }

    private static func check(_ app: URL, _ expected: Expected, _ system: System) throws -> String {
        let name = app.lastPathComponent
        func fail(_ reason: String) -> CommandFailure { CommandFailure(.failed, "\(name)：\(reason)") }
        guard app.isDirectory else { throw fail("找不到這個 App。") }
        guard let info = InfoPlist(app.appending(path: "Contents/Info.plist")) else { throw fail("讀不到 Info.plist。") }
        guard info.bundleID == expected.bundleID else { throw fail("App 識別碼不符，實際是 \(info.bundleID)。") }
        guard info.version == expected.version else { throw fail("App 版本不符，實際是 \(info.version)。") }

        let directory = app.deletingLastPathComponent()
        try system.require("/usr/bin/codesign", ["--verify", "--all-architectures", "--deep", "--strict", app.filePath],
                           in: directory, failure: "\(name)：簽章無效")
        // codesign decides who signed; its text output could contain any line that a signer chose.
        for check in SigningRequirement.checks(identifier: expected.bundleID, team: expected.team) {
            try system.require("/usr/bin/codesign", ["--verify", "--all-architectures", "-R", check.requirement, app.filePath],
                               in: directory, failure: "\(name)：\(check.failure)")
        }
        try system.require("/usr/bin/xcrun", ["stapler", "validate", app.filePath], in: directory, failure: "\(name)：公證票證無效")
        try system.require("/usr/bin/syspolicy_check", ["distribution", app.filePath], in: directory, failure: "\(name)：不符合發布條件")
        try system.require("/usr/sbin/spctl", ["--assess", "--type", "execute", app.filePath], in: directory, failure: "\(name)：Gatekeeper 不接受")
        return "\(name) \(info.version)（\(info.build)）通過簽章、票證及 Gatekeeper 檢查。"
    }
}

/// Conditions in Apple's code signing requirement language.
enum SigningRequirement {
    static func isIdentifier(_ text: String) -> Bool { text.wholeMatch(of: /[A-Za-z0-9][A-Za-z0-9._-]*/) != nil }
    static func identifier(_ text: String) -> String { "=identifier \"\(text)\"" }

    static func checks(identifier: String, team: String) -> [(requirement: String, failure: String)] {
        [(Self.identifier(identifier), "簽章識別碼不符"),
         ("=anchor apple generic and certificate leaf[subject.OU] = \"\(team)\"", "簽章團隊不符"),
         // The two marks of a Developer ID Application certificate and of the authority that issues it.
         ("=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists and certificate leaf[field.1.2.840.113635.100.6.1.13] exists",
          "缺少 Developer ID Application 簽章")]
    }
}

/// The three values that identify an app. Nil when any is missing.
struct InfoPlist: Equatable {
    let bundleID: String
    let version: String
    let build: String

    init?(_ file: URL) {
        guard let data = try? Data(contentsOf: file),
              let info = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return nil }
        self.init(info)
    }

    init?(_ info: [String: Any]) {
        guard let bundleID = info["CFBundleIdentifier"] as? String, let version = info["CFBundleShortVersionString"] as? String,
              let build = info["CFBundleVersion"] as? String, !build.isEmpty else { return nil }
        self.bundleID = bundleID
        self.version = version
        self.build = build
    }
}

enum Digest {
    static func isSHA256(_ text: String) -> Bool { text.wholeMatch(of: /[a-fA-F0-9]{64}/) != nil }
    static func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }
    static func sha256(of file: URL) throws -> String { sha256(try Data(contentsOf: file, options: .mappedIfSafe)) }
}

/// The entries of a ZIP file. Only plain archives are accepted: whatever another reader could understand differently is refused.
struct ZipDirectory {
    let names: [String]

    private struct Entry {
        let name: Data
        let method: Int
        let flags: Int
        let checksum: Int
        let compressedSize: Int
        let size: Int
        let offset: Int
    }

    init(_ data: Data) throws {
        let bytes = Bytes(data: data)
        let end = try Self.endRecord(bytes)
        guard try bytes.u16(end + 4) == 0, try bytes.u16(end + 6) == 0, try bytes.u16(end + 8) == bytes.u16(end + 10) else {
            throw Self.unsupported("分割的壓縮檔")
        }
        let count = try bytes.u16(end + 10), size = try bytes.u32(end + 12), start = try bytes.u32(end + 16)
        let hasLocator = end >= 20 ? try bytes.u32(end - 20) == 0x0706_4b50 : false
        guard count != 0xFFFF, size != 0xFFFF_FFFF, start != 0xFFFF_FFFF, !hasLocator else { throw Self.unsupported("ZIP64") }
        guard start + size == end else { throw Self.unsupported("目錄紀錄的位置不對") }

        var names: [String] = [], entries: [Entry] = []
        var position = start
        for _ in 0..<count {
            guard try bytes.u32(position) == 0x0201_4b50 else { throw Self.unsupported("目錄紀錄損毀") }
            let flags = try bytes.u16(position + 8), method = try bytes.u16(position + 10)
            let compressed = try bytes.u32(position + 20), uncompressed = try bytes.u32(position + 24)
            let nameLength = try bytes.u16(position + 28), extraLength = try bytes.u16(position + 30), comment = try bytes.u16(position + 32)
            let offset = try bytes.u32(position + 42)
            try Self.checkFeatures(flags: flags, method: method)
            guard compressed != 0xFFFF_FFFF, uncompressed != 0xFFFF_FFFF, offset != 0xFFFF_FFFF else { throw Self.unsupported("ZIP64") }
            let nameData = try bytes.slice(position + 46, nameLength)
            try Self.checkExtra(bytes, position + 46 + nameLength, extraLength)
            guard let name = String(data: nameData, encoding: .utf8) else { throw Self.unsupported("檔名不是 UTF-8") }
            guard Self.isSafe(Self.withoutTrailingSlash(name)) else {
                throw CommandFailure(.failed, "檔案路徑不安全：\(name.debugDescription)")
            }
            let kind = try bytes.u32(position + 38) >> 28
            guard [0, 0o10, 0o04].contains(kind) else {
                throw CommandFailure(.failed, "不支援含符號連結或特殊檔案的 ZIP，請改用專案的驗證流程：\(name)")
            }
            names.append(name)
            try entries.append(Entry(name: nameData, method: method, flags: flags, checksum: bytes.u32(position + 16),
                                     compressedSize: compressed, size: uncompressed, offset: offset))
            position += 46 + nameLength + extraLength + comment
        }
        guard position == end else { throw Self.unsupported("目錄紀錄的數量不對") }
        try Self.checkLocalHeaders(bytes, entries, end: start)
        let onDisk = names.map { Self.withoutTrailingSlash($0).precomposedStringWithCanonicalMapping.lowercased() }
        guard Set(onDisk).count == onDisk.count else { throw CommandFailure(.failed, "ZIP 有重複的檔名。") }
        self.names = names
    }

    /// The entries that are not directories, as they are compared with the disk.
    var files: Set<String> {
        Set(names.filter { $0.utf8.last != UInt8(ascii: "/") }.map(\.precomposedStringWithCanonicalMapping))
    }

    /// The one top-level item, which must be an app.
    func singleApp() throws -> String {
        let roots = Set(names.compactMap { Self.components($0).first })
        guard let app = roots.first, roots.count == 1, app.hasSuffix(".app") else {
            throw CommandFailure(.failed, "只接受一個頂層 App，實際有：\(roots.sorted().joined(separator: "、"))")
        }
        return app
    }

    /// Compared byte by byte: Swift joins "/" and a following combining mark into one character, the file system does not.
    static func isSafe(_ path: String) -> Bool {
        path.utf8.allSatisfy { $0 >= 0x20 && $0 != 0x7F && $0 != UInt8(ascii: "\\") }
            && components(path).allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." }
    }

    private static func components(_ path: String) -> [String] {
        path.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
    }

    private static func withoutTrailingSlash(_ name: String) -> String {
        name.utf8.last == UInt8(ascii: "/") ? String(decoding: name.utf8.dropLast(), as: UTF8.self) : name
    }

    private static func unsupported(_ reason: String) -> CommandFailure { CommandFailure(.failed, "ZIP 格式不支援：\(reason)。") }

    private static func endRecord(_ bytes: Bytes) throws -> Int {
        let last = bytes.count - 22
        guard last >= 0 else { throw unsupported("不是 ZIP") }
        for position in stride(from: last, through: max(0, last - 0xFFFF), by: -1)
        where try bytes.u32(position) == 0x0605_4b50 && position + 22 + bytes.u16(position + 20) == bytes.count {
            return position
        }
        throw unsupported("不是完整的 ZIP")
    }

    /// Bits 1 and 2 describe the compression, 3 a data descriptor, 11 UTF-8 names. Any other bit means encryption or a patch.
    private static func checkFeatures(flags: Int, method: Int) throws {
        guard flags & ~0x080E == 0 else { throw unsupported("加密或未知的旗標") }
        guard method == 0 || method == 8 else { throw unsupported("壓縮方法 \(method)") }
    }

    /// 0x0001 holds ZIP64 sizes; 0x7075 holds a second name.
    private static func checkExtra(_ bytes: Bytes, _ start: Int, _ length: Int) throws {
        var position = start
        while position < start + length {
            let kind = try bytes.u16(position)
            guard kind != 0x0001, kind != 0x7075 else { throw unsupported(kind == 1 ? "ZIP64" : "另有一個檔名") }
            position += 4 + (try bytes.u16(position + 2))
        }
        guard position == start + length else { throw unsupported("額外欄位損毀") }
    }

    /// An extractor may read the file from the start, so the local headers must say the same and leave no gap.
    private static func checkLocalHeaders(_ bytes: Bytes, _ entries: [Entry], end: Int) throws {
        var position = 0
        for entry in entries.sorted(by: { $0.offset < $1.offset }) {
            let gap = entry.offset - position
            guard gap == 0, try bytes.u32(entry.offset) == 0x0403_4b50 else { throw unsupported("檔案之間有目錄沒列出的資料") }
            let nameLength = try bytes.u16(entry.offset + 26), extraLength = try bytes.u16(entry.offset + 28)
            let hasDescriptor = entry.flags & 8 != 0
            let values = try [14, 18, 22].map { try bytes.u32(entry.offset + $0) }, expected = [entry.checksum, entry.compressedSize, entry.size]
            guard try bytes.slice(entry.offset + 30, nameLength) == entry.name, try bytes.u16(entry.offset + 6) == entry.flags,
                  try bytes.u16(entry.offset + 8) == entry.method, values == expected || (hasDescriptor && values == [0, 0, 0]) else {
                throw unsupported("檔案標頭和目錄紀錄不同")
            }
            try checkExtra(bytes, entry.offset + 30 + nameLength, extraLength)
            let content = entry.offset + 30 + nameLength + extraLength
            position = content + entry.compressedSize
            guard hasDescriptor else { continue }
            // Without sizes in front, a reader finds the end by decompressing, so that end must be the listed one.
            guard entry.method == 8, try inflatedSize(bytes.slice(content, entry.compressedSize)) == entry.size else {
                throw unsupported("壓縮內容的長度和目錄紀錄不同")
            }
            // The signature before the three values is optional.
            let start = try bytes.u32(position) == 0x0807_4b50 ? position + 4 : position
            guard try [0, 4, 8].map({ try bytes.u32(start + $0) }) == expected else { throw unsupported("檔案標頭和目錄紀錄不同") }
            position = start + 12
        }
        guard position == end else { throw unsupported("檔案之間有目錄沒列出的資料") }
    }

    /// The size after decompression, or nil unless the stream ends exactly with the last byte.
    /// zlib reports where a stream ends; Apple's Compression framework consumes what follows without a word.
    private static func inflatedSize(_ data: Data) throws -> Int? {
        var stream = z_stream()
        // A negative window means raw deflate, as ZIP stores it.
        guard inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
        defer { inflateEnd(&stream) }
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        return data.withUnsafeBytes { source -> Int? in
            guard let base = source.bindMemory(to: UInt8.self).baseAddress, let length = UInt32(exactly: source.count) else { return nil }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = length
            var size = 0
            while true {
                let (status, produced) = buffer.withUnsafeMutableBufferPointer { target -> (Int32, Int) in
                    stream.next_out = target.baseAddress
                    stream.avail_out = UInt32(target.count)
                    return (inflate(&stream, Z_NO_FLUSH), target.count - Int(stream.avail_out))
                }
                size += produced
                if status == Z_STREAM_END { return stream.avail_in == 0 ? size : nil }
                guard status == Z_OK, produced > 0 || stream.avail_in > 0 else { return nil }
            }
        }
    }

    private struct Bytes {
        let data: Data
        var count: Int { data.count }

        func slice(_ offset: Int, _ length: Int) throws -> Data {
            guard offset >= 0, length >= 0, offset + length <= data.count else { throw ZipDirectory.unsupported("檔案不完整") }
            return data.subdata(in: data.startIndex + offset ..< data.startIndex + offset + length)
        }

        func u16(_ offset: Int) throws -> Int { try slice(offset, 2).reversed().reduce(0) { $0 << 8 | Int($1) } }
        func u32(_ offset: Int) throws -> Int { try slice(offset, 4).reversed().reduce(0) { $0 << 8 | Int($1) } }
    }
}
