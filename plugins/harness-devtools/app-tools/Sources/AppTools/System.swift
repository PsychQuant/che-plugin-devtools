import Foundation

/// Everything the commands do outside this process. Tests replace it, so they never sign, submit or upload.
struct System {
    struct Response {
        let status: Int
        let body: Data
    }

    var run: (_ executable: String, _ arguments: [String], _ directory: URL, _ environment: [String: String]?) throws -> Tool.Output
    var fetch: (URLRequest) throws -> Response
    var sleep: (_ seconds: Int) -> Void
    var now: () -> Date
    var environment: [String: String]
    var home: URL

    static var live: System {
        System(
            run: { try Tool.run(URL(filePath: $0), $1, in: $2, environment: $3) },
            fetch: { try liveFetch($0) },
            sleep: { Thread.sleep(forTimeInterval: TimeInterval($0)) },
            now: { Date() },
            environment: ProcessInfo.processInfo.environment,
            home: FileManager.default.homeDirectoryForCurrentUser
        )
    }

    /// Runs a tool that must succeed. Its own message is part of the failure.
    @discardableResult
    func require(_ executable: String, _ arguments: [String], in directory: URL, environment: [String: String]? = nil,
                 failure: String) throws -> Tool.Output {
        let result = try run(executable, arguments, directory, environment)
        guard result.status == 0 else {
            throw CommandFailure(.failed, "\(failure)（結束碼 \(result.status)）。\n\(result.message)")
        }
        return result
    }

    private final class Box: @unchecked Sendable {
        var result: Result<Response, any Error> = .failure(URLError(.unknown))
    }

    private static func liveFetch(_ request: URLRequest) throws -> Response {
        let box = Box()
        let done = DispatchSemaphore(value: 0)
        let session = URLSession(configuration: .ephemeral)
        session.dataTask(with: request) { data, response, error in
            if let response = response as? HTTPURLResponse {
                box.result = .success(Response(status: response.statusCode, body: data ?? Data()))
            } else {
                box.result = .failure(error ?? URLError(.badServerResponse))
            }
            done.signal()
        }.resume()
        done.wait()
        session.invalidateAndCancel()
        return try box.result.get()
    }
}

extension Tool.Output {
    /// Both streams as one text, for messages.
    var message: String {
        [String(decoding: output, as: UTF8.self), errors].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// A private directory that is removed when the work ends.
func withScratchDirectory<T>(in parent: URL = FileManager.default.temporaryDirectory, _ body: (URL) throws -> T) throws -> T {
    let scratch = parent.appending(path: ".app-tools-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    defer { try? FileManager.default.removeItem(at: scratch) }
    return try body(scratch)
}
