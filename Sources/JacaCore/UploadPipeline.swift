import Foundation

public struct UploadJob: Sendable {
    public enum Target: Sendable, Equatable { case existing(String), new(NewCreation) }
    public struct Bethesda: Sendable {
        public var target: Target
        public var publish: Bool
        /// The user agreed to delete an unpublished release with the same version.
        public var replaceDraft: Bool
        public init(target: Target, publish: Bool, replaceDraft: Bool = false) {
            self.target = target; self.publish = publish; self.replaceDraft = replaceDraft
        }
    }
    public struct GitHub: Sendable {
        public var state: GitState
        public var changes: [GitChange]
        public var message: String
        public var identity: GitIdentity
        public init(state: GitState, changes: [GitChange], message: String, identity: GitIdentity) {
            self.state = state; self.changes = changes; self.message = message; self.identity = identity
        }
    }
    public var folder: AddonFolder
    public var excluded: Set<String>
    public var version: String
    public var note: String
    public var bethesda: Bethesda?
    public var github: GitHub?
    public init(folder: AddonFolder, excluded: Set<String>, version: String, note: String,
                bethesda: Bethesda?, github: GitHub?) {
        self.folder = folder; self.excluded = excluded; self.version = version; self.note = note
        self.bethesda = bethesda; self.github = github
    }
}

public enum UploadStep: String, Sendable, CaseIterable, Identifiable {
    case package, gitCheck, register, release, upload, inspect, publish, commit, push
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .package: return "ファイルの検証とZIP作成"
        case .gitCheck: return "GitHub への接続確認"
        case .register: return "Bethesda.net に新規登録"
        case .release: return "リリースの作成"
        case .upload: return "Bethesda.net へアップロード"
        case .inspect: return "Bethesda.net の検査待ち"
        case .publish: return "公開"
        case .commit: return "コミット"
        case .push: return "GitHub へプッシュ"
        }
    }

    public static func steps(for job: UploadJob) -> [UploadStep] {
        allCases.filter { step in
            switch step {
            case .package, .release, .upload, .inspect: return job.bethesda != nil
            case .register: if case .new = job.bethesda?.target { return true }; return false
            case .publish: return job.bethesda?.publish == true
            case .gitCheck, .commit, .push: return job.github != nil
            }
        }
    }
}

public enum StepState: Sendable, Equatable {
    case waiting, running(Double?), done(String), warning(String), failed(String)
}

public enum UploadError: LocalizedError, Equatable {
    case versionExists(String), versionOlder(String, latest: String), draftExists(String), rejected(String), blocked(String)
    public var errorDescription: String? {
        switch self {
        case .versionExists(let v): return "バージョン \(v) はすでに公開されています。バージョン番号を変えてください"
        case .versionOlder(let v, let latest): return "バージョン \(v) は公開済みの \(latest) より古い番号です。\(latest) より大きい番号にしてください"
        case .draftExists(let v): return "バージョン \(v) の未公開リリースがすでにあります"
        case .rejected(let m): return "\(m)。内容は Bethesda.net に下書きとして残っています"
        case .blocked(let m): return m
        }
    }
}

public struct UploadPipeline: Sendable {
    public enum Event: Sendable {
        case step(UploadStep, StepState)
        /// Sent as soon as a new add-on exists, so that a retry never registers it twice.
        case registered(String)
        /// The release is on Bethesda.net, so a retry only needs GitHub.
        case bethesdaFinished(published: Bool)
    }

    let client: BnetClient
    let pollInterval: Duration
    let pollLimit: Duration

    public init(client: BnetClient, pollInterval: Duration = .seconds(4), pollLimit: Duration = .seconds(600)) {
        self.client = client; self.pollInterval = pollInterval; self.pollLimit = pollLimit
    }

    public func run(_ job: UploadJob, emit: @escaping @Sendable (Event) -> Void) async throws {
        /// Runs one step and reports how it went. The work returns the line shown next to the step.
        func step<T>(_ step: UploadStep, _ work: () async throws -> (T, StepState)) async throws -> T {
            try Task.checkCancellation()
            emit(.step(step, .running(nil)))
            do {
                let (value, state) = try await work()
                emit(.step(step, state))
                return value
            } catch {
                emit(.step(step, .failed(error is CancellationError ? "中止しました" : error.localizedDescription)))
                throw error
            }
        }

        let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("JacaAddonStudio-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let zip = temporary.appendingPathComponent("release.zip")

        if job.bethesda != nil {
            try await step(.package) {
                // Scan again: the files may have changed since the window last looked.
                let folder = try AddonFolder(url: job.folder.url)
                if let issue = folder.issues(excluding: job.excluded).first(where: \.blocking) { throw UploadError.blocked(issue.message) }
                try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
                let files = folder.included(excluding: job.excluded)
                try await folder.zip(files: files, to: zip)
                let size = try zip.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
                return ((), .done("\(files.count) ファイル / ZIP \(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file))"))
            }
        }
        if let github = job.github {
            try await step(.gitCheck) {
                try await GitService().preflight(github.state, identity: github.identity, willCommit: !github.changes.isEmpty)
                return ((), .done(github.state.branch ?? ""))
            }
        }
        if let bethesda = job.bethesda {
            let published = try await sendToBethesda(job, bethesda, zip: zip, emit: emit, step: { s, w in try await step(s, w) })
            emit(.bethesdaFinished(published: published))
        }
        if let github = job.github {
            let git = try GitService()
            try await step(.commit) {
                guard !github.changes.isEmpty else { return ((), .done("新しい変更はありません")) }
                try await git.commit(github.changes, message: github.message, state: github.state, identity: github.identity)
                return ((), .done("\(try await git.head(github.state)) / \(github.changes.count) ファイル"))
            }
            try await step(.push) {
                try await git.push(github.state)
                return ((), .done("origin/\(github.state.branch ?? "")"))
            }
        }
    }

    private func sendToBethesda(
        _ job: UploadJob, _ bethesda: UploadJob.Bethesda, zip: URL, emit: @escaping @Sendable (Event) -> Void,
        step: (UploadStep, () async throws -> (String, StepState)) async throws -> String
    ) async throws -> Bool {
        let contentID: String
        switch bethesda.target {
        case .existing(let id): contentID = id
        case .new(let new):
            contentID = try await step(.register) {
                let id = try await client.create(new)
                emit(.registered(id))
                return (id, .done(new.title))
            }
        }
        let noteID = try await step(.release) {
            let releases = try await client.releases(of: contentID)
            let same = releases.first { $0.version == job.version }
            if same?.published == true { throw UploadError.versionExists(job.version) }
            if let latest = releases.latestPublished, VersionOrder.isOlder(job.version, than: latest.version) {
                throw UploadError.versionOlder(job.version, latest: latest.version)
            }
            if let same {
                guard bethesda.replaceDraft else { throw UploadError.draftExists(job.version) }
                try await client.deleteRelease(contentID: contentID, noteID: same.id)
            }
            return (try await client.createRelease(contentID: contentID, version: job.version, note: job.note), .done(job.version))
        }
        _ = try await step(.upload) {
            try await client.upload(zip: zip, contentID: contentID, noteID: noteID) { emit(.step(.upload, .running($0))) }
            return ("", .done("完了"))
        }
        let ready = try await step(.inspect) {
            switch try await waitForChecks(contentID) {
            case .readyToPublish: return ("yes", .done("合格"))
            case .failed(let message): throw UploadError.rejected(message)
            default: return ("", .warning("まだ検査中です。終わったあとに「公開する」ボタンで公開できます"))
            }
        }
        guard bethesda.publish else { return false }
        return try await !step(.publish) {
            guard !ready.isEmpty else { return ("", .warning("検査が終わっていないため、まだ公開していません")) }
            try await client.publish(contentID)
            return ("yes", .done("公開しました"))
        }.isEmpty
    }

    private func waitForChecks(_ contentID: String) async throws -> ContentStatus {
        let deadline = ContinuousClock.now + pollLimit
        var status = ContentStatus.processing
        var failures = 0
        while true {
            do {
                status = try await client.status(of: contentID)
                failures = 0
            } catch let error as URLError where error.code != .cancelled {
                failures += 1                                   // ride out a short network drop
                if failures > 5 { throw error }
            }
            // Anything else, STATUS_SUCCESS included, can be left over from the previous release.
            switch status {
            case .readyToPublish, .failed: return status
            default: break
            }
            if ContinuousClock.now >= deadline { return status }
            try await Task.sleep(for: pollInterval)
        }
    }
}
