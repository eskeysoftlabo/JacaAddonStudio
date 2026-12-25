import Foundation

public enum GitError: LocalizedError, Equatable {
    case gitMissing, ghMissing, noRemote, detachedHead, busy, behind(Int), noIdentity
    case failed(String, String)
    public var errorDescription: String? {
        switch self {
        case .gitMissing: return "git が見つかりません"
        case .ghMissing: return "GitHub CLI（gh）が見つからないか、サインインしていません。ターミナルで gh auth login を実行してください"
        case .noRemote: return "GitHub のリモート（origin）が設定されていません"
        case .detachedHead: return "ブランチがチェックアウトされていません（detached HEAD）"
        case .busy: return "マージやリベースの途中です。先にターミナルなどで完了させてください"
        case .behind(let n): return "GitHub 側に取り込んでいないコミットが \(n) 件あります。先に git pull してください"
        case .noIdentity: return "コミットに使う名前とメールアドレスが未設定です。設定画面で入力してください"
        case .failed(let step, let message): return "\(step)に失敗しました: \(message)"
        }
    }
}

public struct GitChange: Sendable, Equatable, Identifiable {
    public enum Kind: Sendable { case added, modified, deleted, conflicted }
    public let path: String
    public let kind: Kind
    /// Whether the working copy differs from the index, so that `git add` has something to do.
    let needsAdd: Bool
    public var id: String { path }

    /// Files that usually hold secrets are left out of the commit unless the user ticks them.
    public var looksSecret: Bool {
        let name = (path as NSString).lastPathComponent.lowercased()
        return name == ".env" || name.hasPrefix(".env.") || name.hasPrefix("credentials") || name.hasPrefix("id_rsa")
            || name.hasPrefix("id_ed25519") || [".pem", ".key", ".p12", ".pfx"].contains { name.hasSuffix($0) }
    }
}

public struct GitIdentity: Sendable, Equatable {
    public var name, email: String
    public init(name: String, email: String) { self.name = name; self.email = email }
    public var isComplete: Bool { !name.isEmpty && !email.isEmpty }
}

public struct GitState: Sendable, Equatable {
    public var root: URL
    public var branch: String?
    public var remote: String?
    public var changes: [GitChange]
    /// Commits not yet on GitHub, as far as the last fetch knows.
    public var unpushed: Int
    public var identity: GitIdentity

    public var webURL: URL? {
        guard var r = remote else { return nil }
        if r.hasPrefix("git@github.com:") { r = "https://github.com/" + r.dropFirst("git@github.com:".count) }
        guard r.hasPrefix("https://"), var parts = URLComponents(string: r) else { return nil }
        parts.user = nil; parts.password = nil
        if parts.path.hasSuffix(".git") { parts.path.removeLast(4) }
        return parts.url
    }
}

public struct GitService: Sendable {
    let git: String
    let gh: String?

    public init() throws {
        guard let git = Shell.find("git") else { throw GitError.gitMissing }
        self.git = git
        gh = Shell.find("gh")
    }

    private func run(_ args: [String], in dir: URL, input: Data? = nil) async throws -> Shell.Output {
        var prefix = ["--literal-pathspecs"]
        // Falls back to the GitHub CLI's sign-in when the keychain has no GitHub credentials.
        if let gh { prefix += ["-c", "credential.https://github.com.helper=!'\(gh)' auth git-credential"] }
        return try await Shell.run(git, prefix + args, cwd: dir, input: input, environment: [
            "GIT_TERMINAL_PROMPT": "0", "GIT_EDITOR": "true", "LC_ALL": "C",
            "GIT_HTTP_LOW_SPEED_LIMIT": "1", "GIT_HTTP_LOW_SPEED_TIME": "60",
            "GIT_SSH_COMMAND": "ssh -o BatchMode=yes",
        ])
    }

    @discardableResult
    private func check(_ step: String, _ args: [String], in dir: URL, input: Data? = nil) async throws -> Shell.Output {
        let out = try await run(args, in: dir, input: input)
        guard out.status == 0 else {
            throw GitError.failed(step, Self.clean(out.stderr.isEmpty ? out.text : out.stderr))
        }
        return out
    }

    /// Never shows credentials that are embedded in a remote URL.
    static func clean(_ message: String) -> String {
        message.replacingOccurrences(of: #"://[^/@\s]+@"#, with: "://", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// nil when the folder is not in a git repository.
    public func state(of folder: URL) async throws -> GitState? {
        let top = try await run(["rev-parse", "--show-toplevel"], in: folder)
        guard top.status == 0 else { return nil }
        let root = URL(fileURLWithPath: top.trimmed, isDirectory: true)
        let branch = try await run(["symbolic-ref", "--short", "-q", "HEAD"], in: root)
        let remote = try await run(["remote", "get-url", "origin"], in: root)
        let status = try await check("変更の確認", ["status", "--porcelain=v1", "-z", "--no-renames", "--untracked-files=all"], in: root)
        let name = try await run(["config", "user.name"], in: root)
        let email = try await run(["config", "user.email"], in: root)
        let branchName = branch.status == 0 ? branch.trimmed : nil
        var unpushed = 0
        if let branchName, try await run(["rev-parse", "-q", "--verify", "HEAD"], in: root).status == 0 {
            let known = try await run(["rev-parse", "-q", "--verify", "refs/remotes/origin/\(branchName)"], in: root).status == 0
            let range = known ? ["refs/remotes/origin/\(branchName)..HEAD"] : ["HEAD"]
            unpushed = Int(try await run(["rev-list", "--count"] + range, in: root).trimmed) ?? 0
        }
        return GitState(root: root, branch: branchName, remote: remote.status == 0 ? remote.trimmed : nil,
                        changes: Self.parse(status.stdout), unpushed: unpushed,
                        identity: .init(name: name.trimmed, email: email.trimmed))
    }

    static func parse(_ data: Data) -> [GitChange] {
        data.split(separator: 0).compactMap { entry in
            let line = String(decoding: entry, as: UTF8.self)
            guard line.count > 3 else { return nil }
            let code = Array(line.prefix(2)), path = String(line.dropFirst(3))
            let kind: GitChange.Kind
            if code.contains("U") || code == ["A", "A"] || code == ["D", "D"] { kind = .conflicted }
            else if code.contains("D") { kind = .deleted }
            else if code.contains("?") || code.contains("A") { kind = .added }
            else { kind = .modified }
            return GitChange(path: path, kind: kind, needsAdd: code[1] != " ")
        }
    }

    /// Everything that could make the push fail, checked before anything is sent to Bethesda.net.
    public func preflight(_ state: GitState, identity: GitIdentity, willCommit: Bool) async throws {
        guard state.remote != nil else { throw GitError.noRemote }
        guard let branch = state.branch else { throw GitError.detachedHead }
        let gitDir = URL(fileURLWithPath: try await check("リポジトリの確認", ["rev-parse", "--absolute-git-dir"], in: state.root).trimmed)
        let unfinished = ["MERGE_HEAD", "rebase-merge", "rebase-apply", "CHERRY_PICK_HEAD", "REVERT_HEAD"]
            .contains { FileManager.default.fileExists(atPath: gitDir.appendingPathComponent($0).path) }
        if unfinished || state.changes.contains(where: { $0.kind == .conflicted }) { throw GitError.busy }
        if willCommit, !(state.identity.isComplete || identity.isComplete) { throw GitError.noIdentity }

        try await check("GitHub への接続", ["fetch", "--quiet", "origin"], in: state.root)
        let remoteRef = "refs/remotes/origin/\(branch)"
        let hasCommits = try await run(["rev-parse", "-q", "--verify", "HEAD"], in: state.root).status == 0
        let onRemote = try await run(["rev-parse", "-q", "--verify", remoteRef], in: state.root).status == 0
        if onRemote {
            let range = hasCommits ? "HEAD..\(remoteRef)" : remoteRef
            let behind = Int(try await run(["rev-list", "--count", range], in: state.root).trimmed) ?? 0
            if behind > 0 { throw GitError.behind(behind) }
        }
        if hasCommits {
            try await check("GitHub への書き込み確認", ["push", "--dry-run", "--quiet", "origin", "HEAD:refs/heads/\(branch)"], in: state.root)
        }
    }

    /// Commits exactly the given changes. Other staged or unstaged work is left alone.
    public func commit(_ changes: [GitChange], message: String, state: GitState, identity: GitIdentity) async throws {
        guard !changes.isEmpty else { return }
        func list(_ items: [GitChange]) -> Data { Data(items.map { $0.path + "\0" }.joined().utf8) }
        let toAdd = changes.filter(\.needsAdd)
        if !toAdd.isEmpty {
            try await check("ファイルの追加", ["add", "-A", "--pathspec-from-file=-", "--pathspec-file-nul"],
                            in: state.root, input: list(toAdd))
        }
        var config: [String] = []
        if !state.identity.isComplete {
            guard identity.isComplete else { throw GitError.noIdentity }
            config = ["-c", "user.name=\(identity.name)", "-c", "user.email=\(identity.email)"]
        }
        try await check("コミット", config + ["commit", "--quiet", "-m", message, "--pathspec-from-file=-", "--pathspec-file-nul"],
                        in: state.root, input: list(changes))
    }

    public func push(_ state: GitState) async throws {
        guard let branch = state.branch else { throw GitError.detachedHead }
        try await check("プッシュ", ["push", "--quiet", "-u", "origin", "HEAD:refs/heads/\(branch)"], in: state.root)
    }

    public func head(_ state: GitState) async throws -> String {
        try await run(["rev-parse", "--short", "HEAD"], in: state.root).trimmed
    }

    // MARK: New repository

    public func githubAccount() async -> String? {
        guard let gh, let out = try? await Shell.run(gh, ["api", "user", "--jq", ".login"]), out.status == 0 else { return nil }
        return out.trimmed.isEmpty ? nil : out.trimmed
    }

    /// Makes the folder a repository if needed and creates an empty GitHub repository as its origin.
    /// The first commit is made by the next upload.
    public func createRepository(in folder: URL, name: String, isPrivate: Bool, identity: GitIdentity) async throws {
        guard let gh else { throw GitError.ghMissing }
        var root = folder
        if let state = try await state(of: folder) {
            root = state.root
        } else {
            try await check("リポジトリの初期化", ["init", "--quiet", "-b", "main"], in: folder)
            if identity.isComplete {
                try await check("リポジトリの設定", ["config", "user.name", identity.name], in: folder)
                try await check("リポジトリの設定", ["config", "user.email", identity.email], in: folder)
            }
            let ignore = folder.appendingPathComponent(".gitignore")
            if !FileManager.default.fileExists(atPath: ignore.path) {
                try Data(".DS_Store\n*.swp\n*~\n*.zip\n".utf8).write(to: ignore)
            }
        }
        let out = try await Shell.run(gh, ["repo", "create", name, isPrivate ? "--private" : "--public",
                                           "--source", root.path, "--remote", "origin"], cwd: root,
                                      environment: ["GH_PROMPT_DISABLED": "1"])
        guard out.status == 0 else { throw GitError.failed("GitHub リポジトリの作成", Self.clean(out.stderr)) }
    }
}
