import CryptoKit
import Foundation
import Testing
@testable import AppTools

/// Answers App Store Connect requests by path and filter.
final class StoreFake {
    static let keyID = "TESTKEY123"
    static let issuer = "57246542-96fe-1a63-e053-0824d011072a"

    let privateKey = P256.Signing.PrivateKey()
    var requests: [URLRequest] = []
    var slept = 0
    var onSleep: () -> Void = {}
    var appIDs = ["org.example.App"]
    var builds: [(number: String, state: String)] = []
    var uploads: [(number: String, state: String)] = []
    /// Used before the normal answers, one per request.
    var answers: [(status: Int, body: String)?] = []

    func system(home: URL, environment: [String: String]? = nil) throws -> System {
        let file = home.appending(path: ".appstoreconnect/private_keys/AuthKey_\(Self.keyID).p8")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(privateKey.pemRepresentation.utf8).write(to: file)
        var system = System.live
        system.home = home
        system.environment = environment ?? ["ASC_KEY_ID": Self.keyID, "ASC_ISSUER_ID": Self.issuer, "PATH": "/opt/homebrew/bin:/usr/bin"]
        system.sleep = { self.slept += $0; self.onSleep() }
        system.fetch = { request in
            self.requests.append(request)
            if !self.answers.isEmpty {
                guard let answer = self.answers.removeFirst() else { throw URLError(.notConnectedToInternet) }
                return .init(status: answer.status, body: Data(answer.body.utf8))
            }
            return .init(status: 200, body: Data(self.answer(request.url!).utf8))
        }
        return system
    }

    private func answer(_ url: URL) -> String {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        func filter(_ name: String) -> String? { query.first { $0.name == "filter[\(name)]" }?.value }
        let items: [String]
        switch url.path() {
        case "/v1/apps": items = appIDs.enumerated().map { #"{"id": "\#($0.offset + 1)", "attributes": {"bundleId": "\#($0.element)"}}"# }
        case "/v1/builds":
            items = builds.filter { filter("version") == nil || filter("version") == $0.number }
                .map { #"{"id": "b", "attributes": {"version": "\#($0.number)", "processingState": "\#($0.state)", "expired": false}}"# }
        default:
            items = uploads.filter { filter("cfBundleVersion") == nil || filter("cfBundleVersion") == $0.number }.map {
                #"{"id": "u", "attributes": {"cfBundleVersion": "\#($0.number)", "state": {"state": "\#($0.state)", "errors": [{"code": "90001", "description": "Missing icon"}]}}}"#
            }
        }
        return #"{"data": [\#(items.joined(separator: ","))], "links": {"self": "x"}}"#
    }
}

@Suite struct AppStoreConnectTests {
    let sandbox = try! Sandbox()
    let store = StoreFake()

    func client() throws -> AppStoreConnect {
        let system = try store.system(home: sandbox.root)
        return AppStoreConnect(key: try APIKey(system), system: system)
    }

    @Test func `the token is signed with the key and lives for five minutes`() throws {
        let token = try APIKey(store.system(home: sandbox.root)).token(now: Date(timeIntervalSince1970: 1000))
        let parts = token.split(separator: ".").map(String.init)
        func decode(_ text: String) throws -> Data {
            let base64 = text.replacing("-", with: "+").replacing("_", with: "/")
            return try #require(Data(base64Encoded: base64 + String(repeating: "=", count: (4 - base64.count % 4) % 4)))
        }
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: decode(parts[2]))
        #expect(store.privateKey.publicKey.isValidSignature(signature, for: Data("\(parts[0]).\(parts[1])".utf8)))
        let header = try json(String(decoding: decode(parts[0]), as: UTF8.self)), payload = try json(String(decoding: decode(parts[1]), as: UTF8.self))
        #expect(header as? [String: String] == ["alg": "ES256", "typ": "JWT", "kid": StoreFake.keyID])
        #expect(payload["iss"] as? String == StoreFake.issuer)
        #expect(payload["aud"] as? String == "appstoreconnect-v1")
        #expect(payload["iat"] as? Int == 1000)
        #expect(payload["exp"] as? Int == 1300)
    }

    @Test(arguments: [
        ([:], "ASC_KEY_ID、ASC_ISSUER_ID"),
        (["ASC_KEY_ID": "TESTKEY123"], "ASC_ISSUER_ID"),
        (["ASC_KEY_ID": "../x", "ASC_ISSUER_ID": StoreFake.issuer], "ASC_KEY_ID"),
        (["ASC_KEY_ID": "TESTKEY123", "ASC_ISSUER_ID": "me"], "UUID"),
        (["ASC_KEY_ID": "OTHER", "ASC_ISSUER_ID": StoreFake.issuer], "AuthKey_OTHER.p8")
    ])
    func `an incomplete key is explained`(environment: [String: String], reason: String) throws {
        let system = try store.system(home: sandbox.root, environment: environment)
        let failure = try #require(throws: CommandFailure.self) { try APIKey(system) }
        #expect(failure.status == .invalid)
        #expect(failure.message.contains(reason))
    }

    @Test func `ASC_KEY_PATH names the file, and a wrong file is refused without printing it`() throws {
        try sandbox.file("key.p8", "secret text")
        let system = try store.system(home: sandbox.root, environment: ["ASC_KEY_ID": "A", "ASC_ISSUER_ID": StoreFake.issuer, "ASC_KEY_PATH": "~/key.p8"])
        let failure = try #require(throws: CommandFailure.self) { try APIKey(system) }
        #expect(failure.message.contains("key.p8"))
        #expect(!failure.message.contains("secret"))
    }

    @Test func `an authentication error names the key and hides the token`() throws {
        store.answers = [(401, #"{"errors": [{"code": "NOT_AUTHORIZED", "title": "Authentication credentials are missing or invalid."}]}"#)]
        let client = try client()
        let failure = try #require(throws: AppStoreConnect.QueryFailure.self) { try client.appID(bundleID: "org.example.App") }
        #expect(failure.message.contains(StoreFake.keyID))
        #expect(failure.message.contains("NOT_AUTHORIZED"))
        #expect(!failure.isTransient)
        #expect(store.requests[0].value(forHTTPHeaderField: "Authorization")?.hasPrefix("Bearer eyJ") == true)
        #expect(!failure.message.contains("eyJ"))
    }

    @Test func `the bundle identifier must match completely`() throws {
        store.appIDs = ["org.example.App.beta", "org.example.App"]
        #expect(try client().appID(bundleID: "org.example.App") == "2")
        store.appIDs = ["org.example.App.beta"]
        #expect(throws: CommandFailure.self) { try client().appID(bundleID: "org.example.App") }
    }

    @Test func `every page is read, and only from Apple`() throws {
        func page(_ number: String, next: String) -> (Int, String) {
            (200, #"{"data": [{"attributes": {"version": "\#(number)", "processingState": "VALID"}}], "links": {"next": "\#(next)"}}"#)
        }
        store.answers = [page("1", next: "https://\(AppStoreConnect.host)/v1/builds?cursor=2"), (200, #"{"data": [{"attributes": {"version": "2", "processingState": "VALID"}}]}"#)]
        #expect(try client().buildNumbers(app: "1", platform: .ios) == ["1", "2"])
        let count = store.requests.count
        store.answers = [page("1", next: "https://example.org/v1/builds?cursor=2")]
        #expect(throws: AppStoreConnect.QueryFailure.self) { try client().buildNumbers(app: "1", platform: .ios) }
        #expect(store.requests.count == count + 1)
    }

    @Test(arguments: ["", "{}", #"{"data": [{"attributes": {}}]}"#]) func `an answer that cannot be read is a failure`(body: String) throws {
        store.answers = [(200, body)]
        #expect(throws: AppStoreConnect.QueryFailure.self) { try client().appID(bundleID: "org.example.App") }
    }
}
