import Foundation

/// Submits one archive, staples the ticket to a copy of the apps, and makes the ZIP to publish.
/// The input stays unchanged, so running again finds the same submission by the digest of its archive.
struct NotarizeCommand {
    private static let pollSeconds = 30
    private static let submissionPolls = 120
    private static let ticketAttempts = 21

    private let input: URL
    private let output: URL
    private let profile: String
    private let stateDirectory: URL
    private let system: System

    static func run(_ arguments: [String], system: System) throws -> CommandResult {
        let options = try Options(arguments, values: ["--input", "--output", "--profile", "--state-dir"])
        let input = try options.directory("--input").resolvingSymlinksInPath()
        guard !["Contents/Info.plist", "Info.plist"].contains(where: { input.appending(path: $0).exists }) else {
            throw CommandFailure(.usage, "--input 要是放著 App 的資料夾，不是 App 本身。")
        }
        let output = try URL(filePath: options.required("--output")).standardizedFileURL
        let state = try URL(filePath: options.required("--state-dir"), directoryHint: .isDirectory).standardizedFileURL
        guard output.pathExtension == "zip", !output.exists else { throw CommandFailure(.usage, "--output 必須是還不存在的 .zip 檔。") }
        guard output.deletingLastPathComponent().isDirectory else { throw CommandFailure(.usage, "--output 的資料夾不存在。") }
        for other in [output.deletingLastPathComponent(), state] where (other.resolvingSymlinksInPath().filePath + "/").hasPrefix(input.filePath + "/") {
            throw CommandFailure(.usage, "--output 與 --state-dir 不能放在 --input 裡面。")
        }
        try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        let command = try NotarizeCommand(input: input, output: output, profile: options.required("--profile"), stateDirectory: state, system: system)
        return try command.run()
    }

    private func run() throws -> CommandResult {
        let content = try Content(of: input)
        return try withScratchDirectory { scratch in
            let archive = scratch.appending(path: "archive.zip")
            try zip(input, to: archive)
            let id = try submission(of: archive, in: scratch)
            try waitForApproval(of: id)

            let copy = scratch.appending(path: "stapled", directoryHint: .isDirectory)
            try system.require("/usr/bin/ditto", [input.filePath, copy.filePath], in: scratch, failure: "無法複製要附票證的檔案")
            for app in content.apps {
                let path = copy.appending(path: app).filePath
                try system.require("/usr/bin/xcrun", ["stapler", "staple", path], in: scratch, failure: "\(app)：無法附上票證")
                try system.require("/usr/bin/xcrun", ["stapler", "validate", path], in: scratch, failure: "\(app)：票證無效")
            }
            for executable in content.executables { try waitForTicket(of: executable, at: copy.appending(path: executable)) }

            // Written beside its destination and renamed, so a failure leaves no partial file under the final name.
            return try withScratchDirectory(in: output.deletingLastPathComponent()) { staging in
                let finished = staging.appending(path: "output.zip")
                try zip(copy, to: finished)
                try FileManager.default.moveItem(at: finished, to: output)
                var lines = ["送件編號：\(id)"] + content.apps.map { "已附票證：\($0)" }
                lines += content.executables.map { "獨立執行檔不能附票證，已向 Apple 查到公證：\($0)" }
                return try CommandResult(.ok, output: (lines + ["輸出：\(output.filePath)", "SHA-256：\(Digest.sha256(of: output))"]).joined(separator: "\n"))
            }
        }
    }

    private func zip(_ directory: URL, to file: URL) throws {
        try system.require("/usr/bin/ditto", ["-c", "-k", "--norsrc", "--noextattr", "--noqtn", directory.filePath, file.filePath],
                           in: file.deletingLastPathComponent(), failure: "無法建立 ZIP")
    }

    // MARK: Submission

    /// `id` is missing when the process stopped before Apple's answer was stored.
    private struct State: Codable {
        let archiveSHA256: String
        var id: String?
    }

    private func submission(of archive: URL, in directory: URL) throws -> String {
        let digest = try Digest.sha256(of: archive)
        let file = stateDirectory.appending(path: "notarization-\(digest.prefix(16)).json")
        // The archive's name carries the digest, so Apple's history can be searched when the identifier was lost.
        let name = "app-tools-\(digest.prefix(32)).zip"
        if file.exists {
            guard let state = try? JSONDecoder().decode(State.self, from: Data(contentsOf: file)), state.archiveSHA256 == digest else {
                throw CommandFailure(.unknown, "讀不懂送件紀錄 \(file.filePath)。先用 notarytool history 確認有沒有送過，不要直接重送。")
            }
            if let id = state.id { return id }
            if let id = try submitted(name, in: directory) {
                try save(State(archiveSHA256: digest, id: id), to: file)
                return id
            }
        }
        try save(State(archiveSHA256: digest), to: file)
        let named = directory.appending(path: name)
        try FileManager.default.moveItem(at: archive, to: named)
        let result = try notarytool(["submit", named.filePath, "--no-wait"], in: directory)
        struct Answer: Decodable { let id: String }
        guard result.status == 0, let answer = try? JSONDecoder().decode(Answer.self, from: result.output), UUID(uuidString: answer.id) != nil else {
            throw CommandFailure(.unknown, "無法確認有沒有送出。同樣的內容再執行一次，會先查送件紀錄。\n\(result.message)")
        }
        try save(State(archiveSHA256: digest, id: answer.id), to: file)
        return answer.id
    }

    private func submitted(_ name: String, in directory: URL) throws -> String? {
        struct History: Decodable {
            struct Item: Decodable { let id: String; let name: String? }
            let history: [Item]
        }
        let result = try notarytool(["history"], in: directory)
        guard result.status == 0, let history = try? JSONDecoder().decode(History.self, from: result.output) else {
            throw CommandFailure(.unknown, "上次送件中斷，而且查不到送件紀錄，沒有重送。\n\(result.message)")
        }
        return history.history.first { $0.name == name }?.id
    }

    private func save(_ state: State, to file: URL) throws { try JSONEncoder().encode(state).write(to: file, options: .atomic) }

    private func notarytool(_ arguments: [String], in directory: URL) throws -> Tool.Output {
        try system.run("/usr/bin/xcrun", ["notarytool"] + arguments + ["--keychain-profile", profile, "--output-format", "json"], directory, nil)
    }

    private func waitForApproval(of id: String) throws {
        struct Info: Decodable { let status: String }
        var last = ""
        for attempt in 1...Self.submissionPolls {
            let result = try notarytool(["info", id], in: stateDirectory)
            let status = result.status == 0 ? (try? JSONDecoder().decode(Info.self, from: result.output))?.status : nil
            switch status {
            case "Accepted": return
            case "In Progress", nil: last = status ?? result.message
            case let status?:
                let log = try notarytool(["log", id], in: stateDirectory)
                throw CommandFailure(.failed, "Apple 沒有通過公證（\(status)），送件編號 \(id)：\n\(log.message)")
            }
            if attempt < Self.submissionPolls { system.sleep(Self.pollSeconds) }
        }
        throw CommandFailure(.unknown, "等了一小時仍沒有結果，送件編號 \(id)。同樣的內容再執行一次會接著等，不會重送。\n\(last)")
    }

    /// Apple can take minutes to answer for a tool that has just been approved.
    private func waitForTicket(of name: String, at file: URL) throws {
        for attempt in 1...Self.ticketAttempts {
            let arguments = ["--verify", "--strict", "--check-notarization", "-R", "=notarized", file.filePath]
            if try system.run("/usr/bin/codesign", arguments, file.deletingLastPathComponent(), nil).status == 0 { return }
            if attempt < Self.ticketAttempts { system.sleep(Self.pollSeconds) }
        }
        throw CommandFailure(.unknown, "\(name)：公證已通過，但十分鐘內還查不到。稍後以同樣的內容再執行一次，不會重送。")
    }

    // MARK: Content

    /// The outermost apps, and the executables that belong to no app. Paths are relative to the input.
    private struct Content {
        var apps: [String] = []
        var executables: [String] = []

        init(of directory: URL) throws {
            let files = FileManager.default
            var pending = try files.contentsOfDirectory(atPath: directory.filePath).sorted()
            while !pending.isEmpty {
                let path = pending.removeFirst()
                let url = directory.appending(path: path)
                if url.isSymbolicLink { continue }
                if url.isDirectory {
                    if path.hasSuffix(".app") { apps.append(path) } else {
                        pending += try files.contentsOfDirectory(atPath: url.filePath).sorted().map { "\(path)/\($0)" }
                    }
                } else if Self.isMachO(url) { executables.append(path) }
            }
            guard !apps.isEmpty || !executables.isEmpty else { throw CommandFailure(.usage, "--input 裡沒有 App 或執行檔。") }
        }

        private static func isMachO(_ file: URL) -> Bool {
            guard let handle = try? FileHandle(forReadingFrom: file) else { return false }
            defer { try? handle.close() }
            let magic = (try? handle.read(upToCount: 4)).flatMap { $0 }.map { [UInt8]($0) } ?? []
            return [[0xCA, 0xFE, 0xBA, 0xBE], [0xCA, 0xFE, 0xBA, 0xBF], [0xCF, 0xFA, 0xED, 0xFE], [0xCE, 0xFA, 0xED, 0xFE]].contains(magic)
        }
    }
}
