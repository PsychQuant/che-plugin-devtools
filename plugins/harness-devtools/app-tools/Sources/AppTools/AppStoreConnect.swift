import CryptoKit
import Foundation

/// The API key, named by the environment. Its content is only read to sign a token and is never printed.
struct APIKey {
    let id: String
    let issuer: String
    let file: URL
    private let key: P256.Signing.PrivateKey

    init(_ system: System) throws {
        func value(_ name: String) -> String { system.environment[name] ?? "" }
        let missing = ["ASC_KEY_ID", "ASC_ISSUER_ID"].filter { value($0).isEmpty }
        guard missing.isEmpty else {
            throw CommandFailure(.invalid, """
            沒有設定 \(missing.joined(separator: "、"))。需要 App Store Connect 的團隊 API 金鑰：
            在 App Store Connect 的「使用者與存取權限」→「整合」建立，下載的 .p8 放在 ~/.appstoreconnect/private_keys/。
            """)
        }
        id = value("ASC_KEY_ID")
        issuer = value("ASC_ISSUER_ID")
        guard id.wholeMatch(of: /[A-Za-z0-9]+/) != nil else { throw CommandFailure(.invalid, "ASC_KEY_ID 只能有英文字母與數字。") }
        guard UUID(uuidString: issuer) != nil else { throw CommandFailure(.invalid, "ASC_ISSUER_ID 不是 UUID。") }
        let path = value("ASC_KEY_PATH")
        file = path.isEmpty ? system.home.appending(path: ".appstoreconnect/private_keys/AuthKey_\(id).p8")
            : URL(filePath: path.hasPrefix("~/") ? system.home.appending(path: String(path.dropFirst(2))).filePath : path).standardizedFileURL
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw CommandFailure(.invalid, "讀不到 API 金鑰檔：\(file.filePath)") }
        guard let key = try? P256.Signing.PrivateKey(pemRepresentation: text) else {
            throw CommandFailure(.invalid, "\(file.filePath) 不是 App Store Connect 的 .p8 金鑰。")
        }
        self.key = key
    }

    /// Apple refuses tokens that live longer than 20 minutes; this one lives for five.
    func token(now: Date) throws -> String {
        struct Header: Encodable { let alg = "ES256", typ = "JWT"; let kid: String }
        struct Payload: Encodable { let iss: String, iat: Int, exp: Int; let aud = "appstoreconnect-v1" }
        let issued = Int(now.timeIntervalSince1970)
        let parts = try [JSONEncoder().encode(Header(kid: id)), JSONEncoder().encode(Payload(iss: issuer, iat: issued, exp: issued + 300))]
        let content = parts.map(Self.base64URL).joined(separator: ".")
        return try content + "." + Self.base64URL(key.signature(for: Data(content.utf8)).rawRepresentation)
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacing("+", with: "-").replacing("/", with: "_").replacing("=", with: "")
    }
}

/// Read-only questions to App Store Connect. An answer that cannot be understood is a failure, never a guess.
struct AppStoreConnect {
    static let host = "api.appstoreconnect.apple.com"

    enum BuildState: Equatable {
        case ready
        case processing
        case failed(String)
        /// The record exists, but Apple has not received the whole file.
        case receiving
        /// Only an upload that failed is known. A new upload with the same number can take minutes to be listed.
        case uploadFailed(String)
        case absent
    }

    /// `isTransient`: asking again later can help.
    struct QueryFailure: Error {
        let message: String
        let isTransient: Bool
        var failure: CommandFailure { CommandFailure(.unknown, message) }
    }

    let key: APIKey
    let system: System

    func appID(bundleID: String) throws -> String {
        struct App: Decodable {
            struct Attributes: Decodable { let bundleId: String }
            let id: String
            let attributes: Attributes
        }
        // The filter also returns identifiers that only begin with this one.
        let apps: [App] = try list("/v1/apps", ["filter[bundleId]": bundleID, "fields[apps]": "bundleId"])
        guard let app = apps.first(where: { $0.attributes.bundleId == bundleID }) else {
            throw CommandFailure(.invalid, "App Store Connect 沒有 Bundle ID 為 \(bundleID) 的 App，或這把金鑰看不到它。")
        }
        return app.id
    }

    /// Every build number known for the platform. An upload that failed did not use up its number.
    func buildNumbers(app: String, platform: TestFlightPlatform) throws -> [String] {
        try builds(app: app, platform: platform).map(\.attributes.version)
            + uploads(app: app, platform: platform).filter { $0.attributes.state.state != "FAILED" }.map(\.attributes.cfBundleVersion)
    }

    func state(app: String, platform: TestFlightPlatform, version: String, build: String) throws -> BuildState {
        let found = try builds(app: app, platform: platform, filters: ["filter[version]": build, "filter[preReleaseVersion.version]": version])
        if let match = found.first(where: { $0.attributes.version == build })?.attributes {
            switch match.processingState {
            case "VALID": return match.expired == true ? .failed("這個組建已過期。") : .ready
            case "PROCESSING": return .processing
            case "FAILED", "INVALID": return .failed("App Store Connect 的處理結果是 \(match.processingState)。")
            default: throw QueryFailure(message: "不認得的處理狀態：\(match.processingState)", isTransient: false)
            }
        }
        // An upload shows here before it becomes a build, and stays here when it never does.
        let uploads = try uploads(app: app, platform: platform, filters: ["filter[cfBundleVersion]": build, "filter[cfBundleShortVersionString]": version])
            .filter { $0.attributes.cfBundleVersion == build }
        guard let latest = uploads.first(where: { $0.attributes.state.state != "FAILED" }) ?? uploads.first else { return .absent }
        switch latest.attributes.state.state {
        case "PROCESSING", "COMPLETE": return .processing
        case "AWAITING_UPLOAD": return .receiving
        case "FAILED":
            let time = latest.attributes.uploadedDate ?? latest.attributes.createdDate ?? "時間不明"
            let reasons = (latest.attributes.state.errors ?? []).compactMap { $0.description ?? $0.code }
            return .uploadFailed((["App Store Connect 沒有接受上傳（\(time)）。"] + reasons).joined(separator: "\n"))
        case let state: throw QueryFailure(message: "不認得的上傳狀態：\(state)", isTransient: false)
        }
    }

    // MARK: Requests

    private struct Page<Item: Decodable>: Decodable {
        struct Links: Decodable { let next: String? }
        let data: [Item]
        let links: Links?
    }

    private struct Build: Decodable {
        struct Attributes: Decodable { let version: String; let processingState: String; let expired: Bool? }
        let attributes: Attributes
    }

    private struct Upload: Decodable {
        struct Attributes: Decodable {
            struct State: Decodable {
                struct Detail: Decodable { let code: String?; let description: String? }
                let state: String
                let errors: [Detail]?
            }
            let cfBundleVersion: String
            let state: State
            let createdDate: String?
            let uploadedDate: String?
        }
        let attributes: Attributes
    }

    private func builds(app: String, platform: TestFlightPlatform, filters: [String: String] = [:]) throws -> [Build] {
        try list("/v1/builds", filters.merging(["filter[app]": app, "filter[preReleaseVersion.platform]": platform.apiName,
                                                "fields[builds]": "version,processingState,expired", "sort": "-uploadedDate", "limit": "200"]) { $1 })
    }

    private func uploads(app: String, platform: TestFlightPlatform, filters: [String: String] = [:]) throws -> [Upload] {
        try list("/v1/apps/\(app)/buildUploads", filters.merging(["filter[platform]": platform.apiName, "sort": "-uploadedDate", "limit": "200"]) { $1 })
    }

    private func list<Item: Decodable>(_ path: String, _ query: [String: String]) throws -> [Item] {
        var components = URLComponents()
        components.scheme = "https"
        components.host = Self.host
        components.path = path
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        var next = components.url
        var items: [Item] = [], seen: Set<URL> = []
        while let url = next {
            // The token goes to Apple only, whatever the answer links to.
            guard url.scheme == "https", url.host() == Self.host, seen.insert(url).inserted else {
                throw QueryFailure(message: "App Store Connect 的下一頁網址不正確。", isTransient: false)
            }
            let body = try get(url)
            guard let page = try? JSONDecoder().decode(Page<Item>.self, from: body) else {
                throw QueryFailure(message: "讀不懂 App Store Connect 的回應（\(path)）。", isTransient: false)
            }
            items += page.data
            next = page.links?.next.flatMap(URL.init(string:))
        }
        return items
    }

    private func get(_ url: URL) throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer \(try key.token(now: system.now()))", forHTTPHeaderField: "Authorization")
        let response: System.Response
        do { response = try system.fetch(request) } catch {
            throw QueryFailure(message: "連不到 App Store Connect：\(error.localizedDescription)", isTransient: true)
        }
        guard response.status != 200 else { return response.body }
        struct Answer: Decodable {
            struct Item: Decodable { let code: String?; let title: String? }
            let errors: [Item]
        }
        let items = (try? JSONDecoder().decode(Answer.self, from: response.body))?.errors ?? []
        let reasons = items.compactMap { [$0.code, $0.title].compactMap { $0 }.joined(separator: "：") }.joined(separator: "\n")
        let who = [401, 403].contains(response.status) ? "App Store Connect 不接受金鑰 \(key.id)" : "App Store Connect 查詢失敗"
        throw QueryFailure(message: "\(who)（HTTP \(response.status)）。\n\(reasons)", isTransient: response.status == 429 || response.status >= 500)
    }
}
