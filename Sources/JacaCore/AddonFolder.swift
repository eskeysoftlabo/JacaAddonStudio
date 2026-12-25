import Foundation

/// The `.addon` manifest at the top of an add-on folder.
public struct AddonManifest: Sendable, Equatable {
    public var fields: [String: String] = [:]
    public var files: [String] = []

    public init(text: String) {
        for raw in text.replacingOccurrences(of: "\u{FEFF}", with: "").components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("##") {
                let body = line.dropFirst(2)
                guard let colon = body.firstIndex(of: ":") else { continue }
                let key = body[..<colon].trimmingCharacters(in: .whitespaces)
                if fields[key] == nil {
                    fields[key] = body[body.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                }
            } else if !line.isEmpty, !line.hasPrefix("#"), !line.hasPrefix(";") {
                files.append(line.replacingOccurrences(of: "\\", with: "/"))
            }
        }
    }

    public var version: String { fields["Version"] ?? "" }

    /// The title without ESO colour codes, icons and a trailing version number.
    public var title: String {
        var t = (fields["Title"] ?? "")
            .replacingOccurrences(of: #"\|c[0-9A-Fa-f]{6}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\|t.*?\|t"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "|r", with: "")
            .trimmingCharacters(in: .whitespaces)
        for suffix in ["v\(version)", version] where !version.isEmpty && t.hasSuffix(suffix) {
            t = String(t.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
        }
        return t
    }
}

public struct AddonFile: Sendable, Equatable, Identifiable {
    /// Path inside the add-on folder, e.g. `lang/jp.lua`.
    public let path: String
    public let size: Int
    public var id: String { path }
    public var topLevel: String { path.split(separator: "/", maxSplits: 1).first.map(String.init) ?? path }
}

public struct AddonIssue: Sendable, Equatable, Identifiable {
    public let message: String
    public let blocking: Bool
    public var id: String { message }
}

/// A scanned add-on folder: what would be uploaded and what is wrong with it.
public struct AddonFolder: Sendable, Equatable {
    public static let maxReleaseSize = 209_715_200            // the official uploader's limit
    public static let officialExcludedSuffixes = [".git", ".exe", ".dll", ".bat", ".zip", ".vs"]
    static let developmentNames: Set<String> = [
        "test", "tests", "scripts", "tools", "dist", "docs", "bkp", "backup", "node_modules",
    ]

    public let url: URL
    public let manifestName: String
    public let manifest: AddonManifest
    public let files: [AddonFile]
    /// Links and other special files, which are not uploaded.
    public let skipped: [String]

    public var name: String { url.lastPathComponent }

    public init(url: URL) throws {
        let url = url.standardizedFileURL
        self.url = url
        let manifests = Self.manifests(in: url)
        guard let first = manifests.first else { throw AddonFolderError.noManifest(url.lastPathComponent) }
        let preferred = manifests.first { $0.deletingPathExtension().lastPathComponent == url.lastPathComponent } ?? first
        manifestName = preferred.lastPathComponent
        manifest = AddonManifest(text: String(decoding: try Data(contentsOf: preferred), as: UTF8.self))

        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        guard let walker = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys),
                                                          options: [.producesRelativePathURLs]) else {
            throw AddonFolderError.unreadable(url.path)
        }
        var files: [AddonFile] = [], skipped: [String] = []
        for case let item as URL in walker {
            let values = try item.resourceValues(forKeys: keys)
            let name = item.lastPathComponent
            if name.hasPrefix(".") {                            // .git, .DS_Store, .claude ...
                if values.isDirectory == true { walker.skipDescendants() }
                continue
            }
            if values.isDirectory == true { continue }
            let path = item.relativePath
            if values.isRegularFile != true { skipped.append(path); continue }
            if Self.officialExcludedSuffixes.contains(where: { name.lowercased().hasSuffix($0) }) { continue }
            files.append(AddonFile(path: path, size: values.fileSize ?? 0))
        }
        self.files = files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
        self.skipped = skipped
    }

    /// Top-level files and folders, in display order.
    public var topLevelEntries: [(name: String, isFolder: Bool, count: Int, size: Int)] {
        Dictionary(grouping: files, by: \.topLevel).map { name, items in
            (name, items.contains { $0.path != name }, items.count, items.reduce(0) { $0 + $1.size })
        }.sorted { ($0.isFolder ? 0 : 1, $0.name.lowercased()) < ($1.isFolder ? 0 : 1, $1.name.lowercased()) }
    }

    /// Development leftovers to leave out by default when the add-on folder is the project root itself.
    /// Anything the manifest loads stays in.
    public func suggestedExclusions() -> Set<String> {
        Set(topLevelEntries.filter { entry in
            let lower = entry.name.lowercased()
            let looksLikeDevelopment = entry.isFolder
                ? Self.developmentNames.contains(lower)
                : [".md", ".py", ".sh"].contains { lower.hasSuffix($0) }
            return looksLikeDevelopment
                && !manifest.files.contains { $0 == entry.name || $0.hasPrefix(entry.name + "/") }
        }.map(\.name))
    }

    public func included(excluding excluded: Set<String>) -> [AddonFile] {
        files.filter { !excluded.contains($0.topLevel) }
    }

    /// The official uploader's rules, plus checks that catch a broken package before it is published.
    public func issues(excluding excluded: Set<String>) -> [AddonIssue] {
        let files = included(excluding: excluded)
        var issues: [AddonIssue] = []
        func block(_ m: String) { issues.append(.init(message: m, blocking: true)) }
        func warn(_ m: String) { issues.append(.init(message: m, blocking: false)) }

        let addonFiles = files.filter { !$0.path.contains("/") && $0.path.lowercased().hasSuffix(".addon") }
        if addonFiles.count != 1 { block("フォルダ直下の .addon ファイルは1つだけ必要です（現在 \(addonFiles.count) 個）") }
        if (manifestName as NSString).deletingPathExtension != name {
            warn("フォルダ名「\(name)」と \(manifestName) の名前が違うため、ゲームに読み込まれない可能性があります")
        }
        let total = files.reduce(0) { $0 + $1.size }
        if total > Self.maxReleaseSize { block("合計サイズが上限の200MBを超えています") }
        for file in files {
            let base = (file.path as NSString).lastPathComponent
            if file.size == 0 { block("空のファイルは含められません: \(file.path)") }
            if ["manifest.json", "modinfo.json"].contains(base.lowercased()) { block("使用できないファイル名です: \(file.path)") }
            if file.path.contains("\n") { block("ファイル名に改行が含まれています: \(base)") }
            if base.range(of: #"^[a-zA-Z0-9!*’._-]+$"#, options: .regularExpression) == nil {
                warn("公式ツールでは拒否される文字を含むファイル名です: \(file.path)")
            }
        }
        for path in skipped { warn("リンクなどの特殊ファイルは含まれません: \(path)") }
        let present = Set(files.map { $0.path.lowercased() })
        for entry in manifest.files where !entry.contains("$(") && !present.contains(entry.lowercased()) {
            warn("マニフェストに書かれたファイルがありません: \(entry)")
        }
        return issues
    }

    static func manifests(in url: URL) -> [URL] {
        let items = (try? FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                  options: .skipsHiddenFiles)) ?? []
        return items.filter { $0.pathExtension.lowercased() == "addon" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Add-on folders in a project: the folder itself, or its direct subfolders.
    public static func candidates(in project: URL) -> [URL] {
        let project = project.standardizedFileURL
        let children = ((try? FileManager.default.contentsOfDirectory(
            at: project, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        // A subfolder named like the project is the likeliest one.
        let nested = children.filter { !manifests(in: $0).isEmpty }
        let sameName = nested.filter { $0.lastPathComponent == project.lastPathComponent }
        let others = nested.filter { $0.lastPathComponent != project.lastPathComponent }
        return (manifests(in: project).isEmpty ? [] : [project]) + (sameName + others).map(\.standardizedFileURL)
    }

    /// Writes `<folder>/<path>` entries to a zip and checks that all of them arrived.
    public func zip(files: [AddonFile], to output: URL) async throws {
        let names = files.map { "\(name)/\($0.path)" }
        let list = Data((names.joined(separator: "\n") + "\n").utf8)
        let zip = try await Shell.run("/usr/bin/zip", ["-X", "-D", "-9", "-q", output.path, "-@"],
                                      cwd: url.deletingLastPathComponent(), input: list)
        guard zip.status == 0 else { throw AddonFolderError.zipFailed(zip.stderr + zip.text) }
        let check = try await Shell.run("/usr/bin/zipinfo", ["-1", output.path])
        let count = check.text.split(separator: "\n").count
        guard check.status == 0, count == names.count else {
            throw AddonFolderError.zipFailed("ファイル数が一致しません（\(count)/\(names.count)）")
        }
    }
}

public enum AddonFolderError: LocalizedError, Equatable {
    case noManifest(String), unreadable(String), zipFailed(String)
    public var errorDescription: String? {
        switch self {
        case .noManifest(let n): return "「\(n)」に .addon ファイルが見つかりません"
        case .unreadable(let p): return "フォルダを読み取れません: \(p)"
        case .zipFailed(let m): return "ZIPの作成に失敗しました: \(m)"
        }
    }
}
