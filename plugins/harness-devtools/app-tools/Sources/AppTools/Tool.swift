import Foundation

/// Runs a command line tool. Output goes to files, so a tool that prints a lot cannot fill a pipe and hang.
struct Tool {
    struct Output {
        let status: Int32
        let output: Data
        let errors: String
    }

    /// Finds a tool on PATH, or nil.
    static func locate(_ name: String, path: String? = ProcessInfo.processInfo.environment["PATH"]) -> URL? {
        (path ?? "").split(separator: ":").lazy
            .map { URL(filePath: String($0), directoryHint: .isDirectory).appending(path: name) }
            .first { FileManager.default.isExecutableFile(atPath: $0.filePath) && !$0.isDirectory }
    }

    static func run(_ executable: URL, _ arguments: [String], in directory: URL,
                    environment: [String: String]? = nil) throws -> Output {
        let files = FileManager.default
        let scratch = files.temporaryDirectory.appending(path: "app-tools-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: scratch) }
        let output = scratch.appending(path: "output")
        let errors = scratch.appending(path: "errors")
        try Data().write(to: output)
        try Data().write(to: errors)

        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.currentDirectoryURL = directory
        if let environment { process.environment = environment }
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = try FileHandle(forWritingTo: output)
        process.standardError = try FileHandle(forWritingTo: errors)
        try process.run()
        process.waitUntilExit()
        return try Output(status: process.terminationStatus, output: Data(contentsOf: output),
                          errors: String(decoding: Data(contentsOf: errors), as: UTF8.self))
    }
}
