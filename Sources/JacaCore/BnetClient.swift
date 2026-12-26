import CryptoKit
import Foundation

public enum BnetError: LocalizedError, Equatable {
    case missingKey, notSignedIn, sessionExpired
    case loginFailed(String)
    case api(http: Int, code: Int, message: String)
    case unexpected(String)

    public var errorDescription: String? {
        switch self {
        case .missingKey: return "Bethesda.net のクライアントキーが見つかりません。scripts/build_app.sh でアプリを作り直してください"
        case .notSignedIn: return "Bethesda.net にサインインしてください"
        case .sessionExpired: return "Bethesda.net のセッションが切れました。もう一度サインインしてください"
        case .loginFailed(let m): return "サインインできませんでした（\(m)）"
        case .api(_, 100901, let m): return "不適切な表現が検出されました: \(m)"
        case .api(let http, let code, let m): return "Bethesda.net エラー: \(m)（HTTP \(http) / コード \(code)）"
        case .unexpected(let m): return "Bethesda.net から想定外の応答がありました: \(m)"
        }
    }

    var isNotFound: Bool {
        if case .api(let http, let code, _) = self { return http == 404 || code == 100001 }
        return false
    }
}

/// An add-on entry on Bethesda.net.
public struct Creation: Sendable, Equatable, Identifiable, Codable {
    public enum State: String, Sendable, Codable { case published, changed, draft }
    public var id: String
    public var title: String
    public var category: String
    public var status: String
    public var state: State
    public var modified: Double

    init?(_ json: JSON, state: State) {
        guard let id = json["content_id"].text else { return nil }
        self.id = id
        title = (json["title"].string ?? "").htmlDecoded           // Bethesda.net returns "PB&#39;s Clock"
        category = (json["categories"].array?.first?.string ?? "").htmlDecoded
        status = json["status"].string ?? ""
        self.state = state
        modified = json["utime"].double ?? json["ctime"].double ?? 0
    }

    public var isPublic: Bool { state != .draft }
    /// Passed the checks, or was public before and has been withdrawn.
    public var canPublish: Bool {
        switch ContentStatus(status) {
        case .readyToPublish: return state != .published
        case .published: return state == .draft
        default: return false
        }
    }
    /// Like the official uploader: not while a new release is waiting to be published.
    public var canUnpublish: Bool { isPublic && !canPublish }

    public var webURL: URL { URL(string: "https://mods.bethesda.net/en/elderscrollsonline/details/\(id)")! }
}

extension String {
    /// Resolves the character references Bethesda.net escapes text with.
    var htmlDecoded: String {
        guard contains("&") else { return self }
        let named = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " "]
        return replacing(/&(?:#[xX]([0-9a-fA-F]{1,6})|#([0-9]{1,7})|([a-z]+));/) { match in
            let (whole, hex, decimal, name) = match.output
            if let name { return named[String(name)] ?? String(whole) }
            let code = hex.flatMap { UInt32($0, radix: 16) } ?? decimal.flatMap { UInt32($0) }
            return code.flatMap(Unicode.Scalar.init).map { String($0) } ?? String(whole)
        }
    }
}

public struct ReleaseNote: Sendable, Equatable, Identifiable {
    public let id: String
    public let version: String
    public let note: String
    public let published: Bool
    public let created: Double
}

/// Where Bethesda.net's checks of an uploaded release stand.
public enum ContentStatus: Equatable, Sendable {
    case processing, readyToPublish, published, failed(String), other(String)
    public init(_ raw: String) {
        switch raw {
        case "STATUS_BINARY_PASSED": self = .readyToPublish
        case "STATUS_SUCCESS": self = .published
        case "STATUS_CLIENT_UPLOADS_COMPLETE", "STATUS_BINARY_PENDING", "STATUS_META_PENDING": self = .processing
        case "STATUS_BINARY_FAILED": self = .failed("リリースの検査に失敗しました")
        case "STATUS_BINARY_TIMEOUT": self = .failed("リリースの検査がタイムアウトしました")
        case "STATUS_META_FAILED": self = .failed("アドオン情報の検査に失敗しました")
        case "STATUS_META_TIMEOUT": self = .failed("アドオン情報の検査がタイムアウトしました")
        default: self = .other(raw)
        }
    }
    public var label: String {
        switch self {
        case .processing: return "検査中"
        case .readyToPublish: return "公開できます"
        case .published: return "公開中"
        case .failed(let m): return m
        case .other(let raw): return raw == "STATUS_INITIAL" ? "作成済み（リリースなし）" : raw
        }
    }
}

public struct NewCreation: Sendable, Equatable {
    public var title, category, overview, description: String
    public init(title: String, category: String, overview: String, description: String) {
        self.title = title; self.category = category; self.overview = overview; self.description = description
    }
}

/// Talks to Bethesda.net the way ZOS's own ESO Add-On Uploader does.
public actor BnetClient {
    public static let platforms = ["WINDOWS", "PLAYSTATION5", "XBOXSERIESX"]
    static let smallPart = 5 * 1045 * 1045
    static let largePart = 25 * 1045 * 1045

    private let base: URL
    private let key: String
    private let http: URLSession
    private let store: SessionStoring
    private var session: BnetSession?
    private var renewal: Task<BnetSession, Error>?

    public init(base: URL = URL(string: "https://api.bethesda.net")!, key: String,
                http: URLSession? = nil, store: SessionStoring = KeychainStore()) {
        self.base = base
        self.key = key
        self.store = store
        if let http { self.http = http } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 60
            config.httpAdditionalHeaders = ["User-Agent": "JacaAddonStudio/1.0"]
            self.http = URLSession(configuration: config)
        }
        session = store.read("session").flatMap { try? JSONDecoder().decode(BnetSession.self, from: $0) }
    }

    // MARK: Session

    /// The signed-in account, if its session can still be used or renewed.
    public func account() -> String? {
        guard let session else { return nil }
        return session.refreshTime > Date().timeIntervalSince1970 || store.read("password") != nil ? session.username : nil
    }

    public func login(username: String, password: String, remember: Bool) async throws -> String {
        let new = try await requestLogin(username: username, password: password)
        store.write("password", remember ? Data(password.utf8) : nil)
        return new.username
    }

    private func requestLogin(username: String, password: String) async throws -> BnetSession {
        guard !key.isEmpty else { throw BnetError.missingKey }
        let response: JSON
        do {
            response = try await send("POST", "/session/login", body: ["username": username, "password": password, "language": "en"],
                                      headers: ["x-src-fp": fingerprint()], token: nil)
        } catch BnetError.api(_, let code, let message) {
            throw BnetError.loginFailed("\(message) / コード \(code)")
        }
        return try save(response, username: username)
    }

    private func save(_ response: JSON, username: String) throws -> BnetSession {
        guard let token = response["session_token"].text else {
            throw BnetError.loginFailed("セッションが返されませんでした。Bethesda.net のサイトで追加の確認が必要な可能性があります")
        }
        let new = BnetSession(username: username, token: token, buid: response["buid"].string ?? "",
                              refreshTime: response["refresh_time"].double ?? 0)
        session = new
        store.write("session", try? JSONEncoder().encode(new))
        return new
    }

    public func logout() async {
        if let session {
            _ = try? await send("POST", "/session/logout", body: ["session_token": session.token],
                                headers: ["x-src-fp": fingerprint()], token: nil)
        }
        session = nil
        store.write("session", nil)
        store.write("password", nil)
    }

    private func fingerprint() -> String {
        if let saved = store.read("fingerprint") { return String(decoding: saved, as: UTF8.self) }
        let new = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        store.write("fingerprint", Data(new.utf8))
        return new
    }

    /// A usable token. Renews a session that has under five minutes left, like the official uploader.
    private func token() async throws -> String {
        if let renewal { return try await renewal.value.token }
        guard let session else { throw BnetError.notSignedIn }
        let left = session.refreshTime - Date().timeIntervalSince1970
        if left > 300 { return session.token }
        let task = Task { try await self.renew(session, expired: left <= 0) }
        renewal = task
        defer { renewal = nil }
        return try await task.value.token
    }

    private func renew(_ old: BnetSession, expired: Bool) async throws -> BnetSession {
        if !expired {
            do {
                let response = try await send("POST", "/session/refresh-session",
                                              body: ["session_token": old.token, "lang": "en"],
                                              headers: ["x-src-fp": fingerprint()], token: nil, withKey: false)
                return try save(response, username: old.username)
            } catch { return old }                              // still valid for a few minutes
        }
        guard let password = store.read("password") else { throw BnetError.sessionExpired }
        do {
            return try await requestLogin(username: old.username, password: String(decoding: password, as: UTF8.self))
        } catch let error as BnetError {
            // One attempt only: repeated failed logins can get the account locked.
            store.write("password", nil)
            throw error
        }
    }

    // MARK: Requests

    private func send(_ method: String, _ path: String, query: [(String, String)] = [], body: [String: Any]? = nil,
                      headers: [String: String] = [:], token: String?, withKey: Bool = true) async throws -> JSON {
        guard !key.isEmpty else { throw BnetError.missingKey }
        var parts = URLComponents(url: base.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty { parts.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) } }
        var request = URLRequest(url: parts.url!)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if withKey { request.setValue(key, forHTTPHeaderField: "x-bnet-key") }
        if let token { request.setValue(token, forHTTPHeaderField: "x-session-token") }
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let (data, response) = try await http.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = data.isEmpty ? JSON.null : (try? JSON(data: data)) ?? .null
        guard (200..<300).contains(status) else {
            if token != nil, status == 401 {
                // Drop a token the server no longer accepts, but keep who was signed in.
                session?.refreshTime = 0
                throw BnetError.sessionExpired
            }
            let platform = json["platform"]
            let message = platform["message"].text ?? json["message"].text ?? HTTPURLResponse.localizedString(forStatusCode: status)
            throw BnetError.api(http: status, code: platform["code"].double.map { Int($0) } ?? 0, message: message)
        }
        return json["platform"]["response"]
    }

    private func call(_ method: String, _ path: String, query: [(String, String)] = [],
                      body: [String: Any]? = nil) async throws -> JSON {
        try await send(method, "/ugcmods/v2" + path, query: query, body: body, token: token())
    }

    // MARK: Content

    public func categories() async throws -> [String] {
        let response = try await send("GET", "/ugcmods/v2/categories",
                                      query: [("product", "ESO"), ("counts_platform", "WINDOWS")], token: nil)
        return (response["categories"].array ?? []).compactMap { $0["name"].text }.sorted()
    }

    private func list(draft: Bool) async throws -> [JSON] {
        var all: [JSON] = []
        for page in 1...100 {
            let response: JSON
            do {
                response = try await call("GET", "/content/me", query: [
                    ("sort", "ctime"), ("time_period", "all_time"), ("order", "DESC"), ("page", "\(page)"),
                    ("size", "50"), ("product", "ESO"), ("download", "false"), ("draft", "\(draft)"),
                ])
            } catch let error as BnetError where error.isNotFound { break }
            let items = response["data"].array ?? []
            all += items
            if items.isEmpty { break }
            if let total = response["total"].double, Double(all.count) >= total { break }
        }
        return all
    }

    /// The account's add-ons, split into published / published with changes / draft.
    public func creations() async throws -> [Creation] {
        let published = try await list(draft: false)
        let publishedIDs = Set(published.compactMap { $0["content_id"].string })
        // STATUS_SUCCESS on a public add-on's draft means its changes were discarded: not a draft any more.
        // Without a public entry it is a withdrawn add-on, which must stay in the list.
        let drafts = try await list(draft: true).filter {
            $0["status"].string != "STATUS_SUCCESS" || !publishedIDs.contains($0["content_id"].string ?? "")
        }
        let draftIDs = Set(drafts.compactMap { $0["content_id"].string })
        return published.filter { !draftIDs.contains($0["content_id"].string ?? "") }.compactMap { Creation($0, state: .published) }
            + drafts.compactMap { Creation($0, state: publishedIDs.contains($0["content_id"].string ?? "") ? .changed : .draft) }
    }

    public func create(_ new: NewCreation) async throws -> String {
        let response = try await call("POST", "/content", body: [
            "product": "ESO", "title": new.title, "overview": new.overview, "description": new.description,
            "categories": [new.category], "hardware_platforms": Self.platforms,
        ])
        guard let id = response["content_id"].text else { throw BnetError.unexpected("content_id がありません") }
        return id
    }

    /// Changes only the title. On a public add-on this makes an unpublished change; see TitleChange.
    public func rename(_ contentID: String, to title: String) async throws {
        _ = try await call("PUT", "/content/\(contentID)", body: ["title": title, "hardware_platforms": Self.platforms])
    }

    public func status(of contentID: String) async throws -> ContentStatus {
        let response = try await call("GET", "/content/\(contentID)/minimal", query: [("draft", "true")])
        return ContentStatus(response["status"].string ?? "")
    }

    public func publish(_ contentID: String) async throws {
        _ = try await call("PUT", "/content/\(contentID)/publish")
    }

    /// Takes the add-on out of public view. Nothing is deleted; it can be published again.
    public func unpublish(_ contentID: String) async throws {
        _ = try await call("DELETE", "/content/\(contentID)/publish")
    }

    // MARK: Releases

    public func releases(of contentID: String) async throws -> [ReleaseNote] {
        var found: [String: ReleaseNote] = [:]
        for draft in [false, true] {
            let response: JSON
            do {
                response = try await call("GET", "/content/\(contentID)/release-notes", query: [("draft", "\(draft)")])
            } catch let error as BnetError where error.isNotFound { continue }
            for platform in response.array ?? [] {
                for note in platform["release_notes"].array ?? [] {
                    guard let id = note["note_id"].text else { continue }
                    let published = note["published"].bool ?? !draft
                    found[id] = ReleaseNote(id: id, version: note["version_name"].string ?? "", note: note["note"].string ?? "",
                                            published: published || found[id]?.published == true,
                                            created: note["ctime"].double ?? 0)
                }
            }
        }
        return found.values.sorted {
            $0.created != $1.created ? $0.created > $1.created : $0.version.compare($1.version, options: .numeric) == .orderedDescending
        }
    }

    public func createRelease(contentID: String, version: String, note: String) async throws -> String {
        let response = try await call("POST", "/content/\(contentID)/release-notes", body: [
            "version_name": version, "note": note, "hardware_platforms": Self.platforms,
        ])
        guard let id = response["note_id"].text else { throw BnetError.unexpected("note_id がありません") }
        return id
    }

    public func deleteRelease(contentID: String, noteID: String) async throws {
        _ = try await call("DELETE", "/content/\(contentID)/release-notes/\(noteID)")
    }

    // MARK: Upload

    /// Uploads a release's zip in parts and hands it over to Bethesda.net's checks.
    public func upload(zip: URL, contentID: String, noteID: String,
                       progress: @escaping @Sendable (Double) -> Void) async throws {
        try await clearPendingUploads(contentID)
        let size = try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size > 0 else { throw BnetError.unexpected("ZIPが空です") }
        let partSize = size < Self.largePart ? Self.smallPart : Self.largePart
        let parts = (size + partSize - 1) / partSize
        let name = "\(noteID)-compressed.zip"
        let response = try await call("POST", "/upload/initiate", body: [
            "content_id": contentID, "parts_number": parts, "filename": name, "hardware_platforms": Self.platforms,
            "type": "client", "slot_name": name, "note_id": noteID, "content_length": size,
        ])
        guard let uploadID = response["upload_id"].text else { throw BnetError.unexpected("upload_id がありません") }
        do {
            let handle = try FileHandle(forReadingFrom: zip)
            defer { try? handle.close() }
            for part in 1...parts {
                try Task.checkCancellation()
                guard let data = try handle.read(upToCount: partSize), !data.isEmpty else {
                    throw BnetError.unexpected("ZIPを最後まで読み取れませんでした")
                }
                let digest = Insecure.MD5.hash(data: data).map { String(format: "%02x", $0) }.joined()
                let target = try await call("POST", "/upload/part", body: [
                    "upload_id": uploadID, "part_number": part, "part_digest": digest,
                ])
                guard let url = target["presigned_url"].text.flatMap(URL.init(string:)) else {
                    throw BnetError.unexpected("presigned_url がありません")
                }
                let sent = (part - 1) * partSize
                try await put(data, to: url) { progress(Double(sent + $0) / Double(size)) }
            }
            _ = try await call("POST", "/upload/complete", body: ["upload_id": uploadID])
        } catch {
            // Runs in its own task so that it still happens when this one was cancelled.
            await Task { _ = try? await self.call("DELETE", "/upload/\(uploadID)") }.value
            throw error
        }
        progress(1)
        _ = try await call("PUT", "/content/\(contentID)/status", body: [
            "status": "STATUS_CLIENT_UPLOADS_COMPLETE", "reason": "Uploaded from JACA Addon Studio",
        ])
    }

    private func clearPendingUploads(_ contentID: String) async throws {
        let pending: JSON
        do {
            pending = try await call("GET", "/content/\(contentID)/upload",
                                     query: [("status", "ACTIVE"), ("page", "1"), ("size", "100")])
        } catch let error as BnetError {
            if error == .sessionExpired { throw error }
            return                                              // the official uploader carries on as well
        }
        for item in pending["data"].array ?? [] {
            if let id = item["upload_id"].text { _ = try? await call("DELETE", "/upload/\(id)") }
        }
    }

    private func put(_ data: Data, to url: URL, sent: @escaping @Sendable (Int) -> Void) async throws {
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.timeoutInterval = 600
        for attempt in 0... {
            do {
                let (body, response) = try await http.upload(for: request, from: data, delegate: UploadProgress(sent))
                let status = (response as? HTTPURLResponse)?.statusCode ?? 0
                if (200..<300).contains(status) { return }
                guard attempt < 2, status >= 500 else {
                    throw BnetError.api(http: status, code: 0, message: "ファイルの転送に失敗しました " + String(decoding: body.prefix(200), as: UTF8.self))
                }
            } catch let error as URLError where error.code != .cancelled && attempt < 2 {}
            try await Task.sleep(for: .seconds(1 << attempt))
        }
    }
}

private final class UploadProgress: NSObject, URLSessionTaskDelegate {
    let report: @Sendable (Int) -> Void
    init(_ report: @escaping @Sendable (Int) -> Void) { self.report = report }
    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                    totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        report(Int(totalBytesSent))
    }
}
