import AppKit
import JacaCore
import Observation

/// One add-on in the sidebar, with whatever is typed in its form.
struct AddonRecord: Codable, Identifiable, Equatable {
    enum Target: String, Codable { case undecided, existing, new }
    var id = UUID()
    var projectPath: String
    var folderPath: String
    var target = Target.undecided
    var contentID: String?
    var contentTitle: String?
    var version = ""
    /// The manifest version the field was filled with; it follows the manifest until the user types something else.
    var manifestVersion = ""
    var note = ""
    var newTitle = ""
    var newCategory = ""
    var newOverview = ""
    var newDescription = ""
    var useBethesda = true
    var useGitHub = true
    var publish = true
    /// Top-level entries left out of the upload; nil until the user changes the suggestion.
    var excluded: [String]?

    var folderURL: URL { URL(fileURLWithPath: folderPath, isDirectory: true) }
    var projectURL: URL { URL(fileURLWithPath: projectPath, isDirectory: true) }
}

/// What the sidebar can show: a source folder on this Mac, or an add-on that so far exists only on Bethesda.net.
enum SidebarItem: Hashable { case addon(UUID), creation(String) }

struct Scan {
    var folder: AddonFolder?
    var error: String?
    var candidates: [URL] = []
    var git: GitState?
    var gitError: String?
    var excluded: Set<String> = []
    var issues: [AddonIssue] = []
}

struct Run {
    var steps: [UploadStep]
    var states: [UploadStep: StepState] = [:]
    var running = true
    var error: String?
    var bethesdaDone = false
    var version: String
}

struct AppAlert: Identifiable {
    let id = UUID()
    var title: String
    var message: String
}

@MainActor @Observable
final class AppModel {
    private(set) var addons: [AddonRecord] = []
    var selected: SidebarItem?
    var selection: UUID? {
        get { if case .addon(let id) = selected { id } else { nil } }
        set { selected = newValue.map(SidebarItem.addon) }
    }
    private(set) var matching = false
    private(set) var scans: [UUID: Scan] = [:]
    private(set) var runs: [UUID: Run] = [:]
    private(set) var unchecked: [UUID: Set<String>] = [:]
    private(set) var account: String?
    private(set) var creations: [Creation] = []
    private(set) var creationsLoaded = false
    private(set) var loading = false
    private(set) var categories: [String] = []
    private(set) var releases: [String: [ReleaseNote]] = [:]
    private(set) var githubAccount: String?
    /// Add-ons that are being published or withdrawn right now.
    private(set) var switching: Set<String> = []
    var alert: AppAlert?
    var showLogin = false
    /// The add-on whose unpublished release of the same version may be replaced.
    var draftConflict: UUID?

    /// Connected to scripts/mock_bnet.py instead of Bethesda.net. Debug builds only.
    private(set) var isTest = false
    private let client: BnetClient
    private let file: URL
    private var tasks: [UUID: Task<Void, Never>] = [:]
    private var renameNotice: String?
    private var saveTask: Task<Void, Never>?

    init() {
        var base = URL(string: "https://api.bethesda.net")!
        var directory = URL.applicationSupportDirectory.appendingPathComponent("JacaAddonStudio", isDirectory: true)
        var store: SessionStoring = KeychainStore()
        var key = Bundle.main.url(forResource: "bnet-client", withExtension: "key")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        #if DEBUG
        // Runs the app against scripts/mock_bnet.py without touching the real account, keychain or data.
        if let test = ProcessInfo.processInfo.environment["JACA_TEST_SERVER"], let dir = ProcessInfo.processInfo.environment["JACA_TEST_DATA"] {
            base = URL(string: test)!
            directory = URL(fileURLWithPath: dir, isDirectory: true)
            store = MemoryStore()
            key = "test"
            isTest = true
        }
        #endif
        client = BnetClient(base: base, key: key, store: store)
        file = directory.appendingPathComponent("addons.json")
        if let data = try? Data(contentsOf: file) {
            do { addons = try JSONDecoder().decode([AddonRecord].self, from: data) } catch {
                // Keep an unreadable list instead of overwriting it.
                try? FileManager.default.copyItem(at: file, to: directory.appendingPathComponent("addons.\(Int(Date().timeIntervalSince1970)).json"))
            }
        }
        selection = addons.first?.id
    }

    func start() async {
        #if DEBUG
        if isTest { _ = try? await client.login(username: "tester", password: "test-password", remember: false) }
        #endif
        account = await client.account()
        async let categories = client.categories()
        async let github = (try? GitService())?.githubAccount()
        async let mine: Void = loadCreationsIfSignedIn()            // must not wait for the folders
        for addon in addons { await scan(addon.id) }
        self.categories = (try? await categories) ?? []
        githubAccount = await github
        await mine
    }

    private func loadCreationsIfSignedIn() async { if account != nil { await loadCreations() } }

    var isBusy: Bool { runs.values.contains(where: \.running) }

    // MARK: Records

    subscript(id: UUID) -> AddonRecord? { addons.first { $0.id == id } }

    func update(_ id: UUID, _ change: (inout AddonRecord) -> Void) {
        guard let i = addons.firstIndex(where: { $0.id == id }) else { return }
        var record = addons[i]
        change(&record)
        guard record != addons[i] else { return }
        addons[i] = record
        saveTask?.cancel()
        saveTask = Task { try? await Task.sleep(for: .milliseconds(400)); if !Task.isCancelled { save() } }
    }

    func save() {
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(addons).write(to: file, options: .atomic)
        } catch { alert = .init(title: "一覧を保存できませんでした", message: error.localizedDescription) }
    }

    func title(of addon: AddonRecord) -> String {
        if let t = addon.contentTitle, !t.isEmpty, addon.target == .existing { return t }
        if addon.target == .new, !addon.newTitle.isEmpty { return addon.newTitle }
        if let t = scans[addon.id]?.folder?.manifest.title, !t.isEmpty { return t }
        return addon.folderURL.lastPathComponent
    }

    func chooseFolders() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        panel.prompt = "追加"
        panel.message = "アドオンのソースのフォルダを選んでください（複数選択できます）"
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func add(_ urls: [URL]) {
        var rejected: [String] = []
        for url in urls {
            let found = AddonFolder.candidates(in: url)
            guard let folder = found.first else { rejected.append(url.lastPathComponent); continue }
            if let known = addons.first(where: { $0.folderPath == folder.path(percentEncoded: false).trimmedSlash }) { selection = known.id; continue }
            let record = AddonRecord(projectPath: url.standardizedFileURL.path(percentEncoded: false).trimmedSlash,
                                     folderPath: folder.path(percentEncoded: false).trimmedSlash)
            addons.append(record)
            selection = record.id
            Task { await scan(record.id) }
        }
        save()
        if !rejected.isEmpty {
            alert = .init(title: ".addon ファイルが見つかりません",
                          message: rejected.joined(separator: "、") + "\nアドオンのフォルダか、その1つ上のフォルダを選んでください。")
        }
    }

    /// Registered add-ons that have no source folder on this Mac yet.
    var unlinked: [Creation] {
        let linked = Set(addons.compactMap(\.contentID))
        return creations.filter { !linked.contains($0.id) }
    }

    /// Asks for the source folder of an add-on that is already on Bethesda.net.
    func chooseFolder(for creation: Creation) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "選択"
        panel.message = "「\(creation.title)」のソースのフォルダを選んでください"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let found = AddonFolder.candidates(in: url)
        guard let folder = found.first(where: { (try? AddonFolder(url: $0)).map { AddonMatcher.matches($0, title: creation.title) } ?? false }) ?? found.first else {
            alert = .init(title: ".addon ファイルが見つかりません", message: "アドオンのフォルダか、その1つ上のフォルダを選んでください。")
            return
        }
        let path = folder.path(percentEncoded: false).trimmedSlash
        if let known = addons.first(where: { $0.folderPath == path }) {
            if known.target == .existing, known.contentID != creation.id {
                alert = .init(title: "このフォルダは別のアドオンで使っています", message: "「\(title(of: known))」に紐づいています。")
                return
            }
            link(known.id, to: creation)
            selection = known.id
        } else {
            let id = append(project: url, folder: folder, creation: creation)
            selection = id
            Task { await scan(id); await loadReleases(creation.id) }
        }
        save()
    }

    private func append(project: URL, folder: URL, creation: Creation) -> UUID {
        let record = AddonRecord(projectPath: project.standardizedFileURL.path(percentEncoded: false).trimmedSlash,
                                 folderPath: folder.path(percentEncoded: false).trimmedSlash,
                                 target: .existing, contentID: creation.id, contentTitle: creation.title)
        addons.append(record)
        return record.id
    }

    /// Links every registered add-on whose folder can be told by its title, from one parent folder.
    func chooseParentFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "探す"
        panel.message = "アドオンのソースがまとめて入っている、親のフォルダを選んでください"
        if panel.runModal() == .OK, let url = panel.url { Task { await matchFolders(in: url) } }
    }

    func matchFolders(in parent: URL) async {
        guard !matching else { return }
        matching = true
        defer { matching = false }
        let titles = Dictionary(unlinked.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        let result = await Task.detached { AddonMatcher.find(in: parent, titles: titles) }.value
        var new: [UUID] = []
        for match in result.found {
            let path = match.folder.path(percentEncoded: false).trimmedSlash
            guard let creation = unlinked.first(where: { $0.id == match.contentID }) else { continue }
            if let known = addons.first(where: { $0.folderPath == path }) {
                if known.target != .existing { link(known.id, to: creation); new.append(known.id) }
            } else { new.append(append(project: match.project, folder: match.folder, creation: creation)) }
        }
        addons.sort { title(of: $0).localizedStandardCompare(title(of: $1)) == .orderedAscending }
        if let first = new.first, selection == nil { selection = first }
        save()
        let ambiguous = result.ambiguous.compactMap { titles[$0] }.sorted()
        alert = .init(title: new.isEmpty ? "一致するフォルダが見つかりませんでした" : "\(new.count) 本のフォルダを紐づけました",
                      message: (unlinked.isEmpty ? "" : "残りの \(unlinked.count) 本は、一覧で選んでフォルダを指定してください。")
                        + (ambiguous.isEmpty ? "" : "\n候補が複数あったもの: " + ambiguous.joined(separator: "、")))
        for id in new { await scan(id) }
    }

    func remove(_ id: UUID) {
        guard runs[id]?.running != true else { return }
        addons.removeAll { $0.id == id }
        if selection == id { selection = addons.first?.id }
        save()
    }

    // MARK: Folder and repository

    func scan(_ id: UUID) async {
        guard let addon = self[id] else { return }
        let url = addon.folderURL, project = addon.projectURL
        let (folder, candidates) = await Task.detached { (Result { try AddonFolder(url: url) }, AddonFolder.candidates(in: project)) }.value
        var scan = Scan(candidates: candidates)
        do { scan.git = try await GitService().state(of: url) } catch { scan.gitError = error.localizedDescription }
        switch folder {
        case .failure(let error): scan.error = error.localizedDescription
        case .success(let folder):
            scan.folder = folder
            let isRoot = scan.git.map { $0.root.standardizedFileURL.path == url.standardizedFileURL.path } ?? (url == project)
            scan.excluded = self[id]?.excluded.map(Set.init) ?? (isRoot ? folder.suggestedExclusions() : [])
            scan.issues = folder.issues(excluding: scan.excluded)
        }
        if unchecked[id] == nil, let git = scan.git {
            unchecked[id] = Set(git.changes.filter(\.looksSecret).map(\.path))
        } else if let git = scan.git {
            let known = Set(scans[id]?.git?.changes.map(\.path) ?? [])
            unchecked[id]?.formUnion(git.changes.filter { $0.looksSecret && !known.contains($0.path) }.map(\.path))
        }
        scans[id] = scan
        if let manifest = scan.folder?.manifest {
            update(id) {
                if $0.version.isEmpty || $0.version == $0.manifestVersion { $0.version = manifest.version }
                $0.manifestVersion = manifest.version
                if $0.newTitle.isEmpty { $0.newTitle = manifest.title }
            }
        }
        suggestTarget(id)
        if let identity = scan.git?.identity, identity.isComplete, !savedIdentity.isComplete { savedIdentity = identity }
    }

    func setExcluded(_ name: String, _ out: Bool, for id: UUID) {
        guard var scan = scans[id], let folder = scan.folder else { return }
        if out { scan.excluded.insert(name) } else { scan.excluded.remove(name) }
        scan.issues = folder.issues(excluding: scan.excluded)
        scans[id] = scan
        update(id) { $0.excluded = scan.excluded.sorted() }
    }

    func setChecked(_ path: String, _ on: Bool, for id: UUID) {
        if on { unchecked[id]?.remove(path) } else { unchecked[id, default: []].insert(path) }
    }

    func checkedChanges(_ id: UUID) -> [GitChange] {
        (scans[id]?.git?.changes ?? []).filter { unchecked[id]?.contains($0.path) != true }
    }

    func useFolder(_ url: URL, for id: UUID) {
        update(id) {
            $0.folderPath = url.path(percentEncoded: false).trimmedSlash
            $0.target = .undecided; $0.contentID = nil; $0.contentTitle = nil
            $0.excluded = nil; $0.version = ""; $0.newTitle = ""
        }
        Task { await scan(id) }
    }

    /// Used for repositories that have no name and address of their own.
    var savedIdentity: GitIdentity {
        get { GitIdentity(name: UserDefaults.standard.string(forKey: "gitName") ?? "", email: UserDefaults.standard.string(forKey: "gitEmail") ?? "") }
        set { UserDefaults.standard.set(newValue.name, forKey: "gitName"); UserDefaults.standard.set(newValue.email, forKey: "gitEmail") }
    }

    func createRepository(for id: UUID, name: String, isPrivate: Bool) async -> Bool {
        guard let addon = self[id] else { return false }
        do {
            try await GitService().createRepository(in: addon.projectURL, name: name, isPrivate: isPrivate, identity: savedIdentity)
            await scan(id)
            return true
        } catch {
            await scan(id)
            alert = .init(title: "GitHub リポジトリを作成できませんでした", message: error.localizedDescription)
            return false
        }
    }

    // MARK: Bethesda.net

    func login(_ username: String, _ password: String, remember: Bool) async -> String? {
        do {
            account = try await client.login(username: username, password: password, remember: remember)
            showLogin = false
            UserDefaults.standard.set(username, forKey: "username")
            await loadCreations()
            return nil
        } catch { return error.localizedDescription }
    }

    func logout() async {
        await client.logout()
        account = nil
        creations = []
        creationsLoaded = false
        releases = [:]
        if case .creation = selected { selected = addons.first.map { .addon($0.id) } }
    }

    func loadCreations() async {
        guard !loading else { return }
        loading = true
        defer { loading = false }
        do {
            creations = try await client.creations().sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            creationsLoaded = true
            if categories.isEmpty { categories = (try? await client.categories()) ?? [] }
            for addon in addons {
                if let mine = creations.first(where: { $0.id == addon.contentID }) { update(addon.id) { $0.contentTitle = mine.title } }
                suggestTarget(addon.id)
            }
            if let id = selection.flatMap({ self[$0]?.contentID }) { await loadReleases(id) }
        } catch { report(error, title: "アドオン一覧を取得できませんでした") }
    }

    func loadReleases(_ contentID: String) async {
        guard account != nil, let found = try? await client.releases(of: contentID) else { return }
        releases[contentID] = found
    }

    private func report(_ error: Error, title: String) {
        if error as? BnetError == .sessionExpired || error as? BnetError == .notSignedIn {
            account = nil
            showLogin = true
        } else {
            alert = .init(title: title, message: error.localizedDescription)
        }
    }

    /// Links a folder to the add-on that has exactly its title. The user can still pick another one.
    private func suggestTarget(_ id: UUID) {
        guard let addon = self[id], addon.target == .undecided, let folder = scans[id]?.folder else { return }
        let matches = creations.filter { AddonMatcher.matches(folder, title: $0.title) }
        if matches.count == 1 { link(id, to: matches[0]) }
    }

    func link(_ id: UUID, to creation: Creation) {
        update(id) { $0.target = .existing; $0.contentID = creation.id; $0.contentTitle = creation.title }
        Task { await loadReleases(creation.id) }
    }

    func setNew(_ id: UUID) {
        // A first release is worth a look before it goes public.
        update(id) { $0.target = .new; $0.contentID = nil; $0.contentTitle = nil; $0.publish = false }
    }

    func creation(for addon: AddonRecord) -> Creation? { creations.first { $0.id == addon.contentID } }

    func publish(_ creation: Creation) async {
        guard switching.insert(creation.id).inserted else { return }
        defer { switching.remove(creation.id) }
        do {
            try await client.publish(creation.id)
            // Registered as a draft, now public: later updates publish themselves again.
            for addon in addons where addon.contentID == creation.id { update(addon.id) { $0.publish = true } }
            await loadCreations()
        } catch { report(error, title: "公開できませんでした") }
    }

    func unpublish(_ creation: Creation) async {
        guard switching.insert(creation.id).inserted else { return }
        defer { switching.remove(creation.id) }
        do {
            try await client.unpublish(creation.id)
        } catch { return report(error, title: "非公開に戻せませんでした") }
        // The next upload must not make it public again by itself.
        for addon in addons where addon.contentID == creation.id { update(addon.id) { $0.publish = false } }
        while loading { try? await Task.sleep(for: .milliseconds(100)) }        // that list may predate the change
        await loadCreations()
        if alert == nil, creations.first(where: { $0.id == creation.id })?.isPublic != false {
            alert = .init(title: "反映を確認できていません",
                          message: "Bethesda.net は取り消しを受け付けましたが、一覧ではまだ非公開になっていません。少し待ってから「アドオン一覧を更新」で確かめてください。")
        }
    }

    /// Returns what went wrong, to be shown where the title was typed.
    func rename(_ creation: Creation, to title: String, publish: Bool) async -> String? {
        guard switching.insert(creation.id).inserted else { return "ほかの操作が終わるまで待ってください" }
        defer { switching.remove(creation.id) }
        let outcome: TitleChange.Outcome
        do {
            outcome = try await TitleChange(client: client).run(creation, title: title, publish: publish)
        } catch {
            if error as? BnetError == .sessionExpired { account = nil }
            return error.localizedDescription
        }
        while loading { try? await Task.sleep(for: .milliseconds(100)) }        // that list may predate the change
        await loadCreations()
        if case .waiting(let reason) = outcome {
            renameNotice = "新しい名称は保存しましたが、公開側にはまだ反映されていません（\(reason)）。少し待ってから「アドオン一覧を更新」で確かめてください。「公開する…」が出ていれば、押すと公開されます。"
        }
        return nil
    }

    /// Hands over the note a rename left behind, once its sheet is gone: an alert cannot open under a sheet.
    func showRenameNotice() {
        guard let text = renameNotice else { return }
        renameNotice = nil
        alert = .init(title: "名称はまだ公開されていません", message: text)
    }

    // MARK: Upload

    /// What still has to be fixed before the button can be pressed.
    func problems(_ id: UUID) -> [String] {
        guard let addon = self[id], let scan = scans[id] else { return ["フォルダを確認しています…"] }
        var list: [String] = []
        if !addon.useBethesda && !addon.useGitHub { list.append("送信先を選んでください") }
        if let error = scan.error { list.append(error) }
        if addon.version.trimmingCharacters(in: .whitespaces).isEmpty { list.append("バージョンを入力してください") }
        if addon.version.utf16.count > 255 { list.append("バージョンは255文字までです") }
        if addon.note.utf16.count > 10_000 { list.append("Description は10,000文字までです") }
        if addon.useBethesda {
            if account == nil { list.append("Bethesda.net にサインインしてください") }
            list += scan.issues.filter(\.blocking).map(\.message)
            switch addon.target {
            case .undecided: list.append("Bethesda.net の登録先を選んでください")
            case .new:
                if addon.newTitle.trimmingCharacters(in: .whitespaces).isEmpty { list.append("名前を入力してください") }
                if addon.newTitle.utf16.count > 255 { list.append("名前は255文字までです") }
                if addon.newCategory.isEmpty { list.append("カテゴリーを選んでください") }
                if addon.newOverview.utf16.count > 500 { list.append("Overview は500文字までです") }
                if addon.newDescription.utf16.count > 10_000 { list.append("アドオンの Description は10,000文字までです") }
            case .existing:
                let version = addon.version.trimmingCharacters(in: .whitespaces)
                if let known = addon.contentID.flatMap({ releases[$0] }) {
                    if known.contains(where: { $0.published && $0.version == version }) {
                        list.append("バージョン \(version) はすでに公開されています")
                    } else if let latest = known.latestPublished, VersionOrder.isOlder(version, than: latest.version) {
                        list.append("バージョン \(version) は公開済みの \(latest.version) より古い番号です")
                    }
                }
            }
        }
        if addon.useGitHub {
            if let error = scan.gitError { list.append(error) }
            else if scan.git == nil { list.append("Git リポジトリがありません。GitHub リポジトリを作成するか、GitHub をオフにしてください") }
            else if scan.git?.remote == nil { list.append("GitHub のリモート（origin）がありません") }
            else if scan.git?.branch == nil { list.append("ブランチがチェックアウトされていません") }
        }
        return list
    }

    func commitMessage(_ addon: AddonRecord) -> String {
        let note = addon.note.trimmingCharacters(in: .whitespacesAndNewlines)
        return "\(title(of: addon)) \(addon.version.trimmingCharacters(in: .whitespaces))" + (note.isEmpty ? "" : "\n\n\(note)")
    }

    func upload(_ id: UUID, replaceDraft: Bool = false, onlyGitHub: Bool = false) {
        guard runs[id]?.running != true, let addon = self[id] else { return }
        // Claim the slot before the rescan, so that a double click cannot start two uploads.
        runs[id] = Run(steps: [], version: addon.version)
        tasks[id] = Task {
            await scan(id)
            await perform(id, replaceDraft: replaceDraft, onlyGitHub: onlyGitHub)
            tasks[id] = nil
        }
    }

    private func perform(_ id: UUID, replaceDraft: Bool, onlyGitHub: Bool) async {
        guard let addon = self[id], let scan = scans[id], let folder = scan.folder else {
            runs[id]?.running = false
            runs[id]?.error = scans[id]?.error ?? "フォルダを読み取れません"
            return
        }
        // The fresh scan may have found something new.
        if !onlyGitHub, let problem = problems(id).first {
            runs[id]?.running = false
            runs[id]?.error = problem
            return
        }
        var bethesda: UploadJob.Bethesda?
        if addon.useBethesda && !onlyGitHub {
            let target: UploadJob.Target = addon.target == .new
                ? .new(.init(title: addon.newTitle.trimmingCharacters(in: .whitespaces), category: addon.newCategory,
                             overview: addon.newOverview, description: addon.newDescription))
                : .existing(addon.contentID ?? "")
            bethesda = .init(target: target, publish: addon.publish, replaceDraft: replaceDraft)
        }
        var github: UploadJob.GitHub?
        if addon.useGitHub, let git = scan.git {
            github = .init(state: git, changes: checkedChanges(id), message: commitMessage(addon), identity: savedIdentity)
        }
        let job = UploadJob(folder: folder, excluded: scan.excluded, version: addon.version.trimmingCharacters(in: .whitespaces),
                            note: addon.note, bethesda: bethesda, github: github)
        runs[id] = Run(steps: UploadStep.steps(for: job), version: job.version)

        let (events, sink) = AsyncStream.makeStream(of: UploadPipeline.Event.self)
        let pipeline = UploadPipeline(client: client)
        let work = Task.detached {
            defer { sink.finish() }
            try await pipeline.run(job) { sink.yield($0) }
        }
        await withTaskCancellationHandler {
            for await event in events { apply(event, to: id, title: addon.newTitle) }
        } onCancel: { work.cancel() }

        do {
            try await work.value
            update(id) { $0.note = "" }
        } catch let error as UploadError {
            if case .draftExists = error { draftConflict = id }
            runs[id]?.error = error.localizedDescription
        } catch {
            runs[id]?.error = error is CancellationError || (error as? URLError)?.code == .cancelled ? "中止しました" : error.localizedDescription
            if error as? BnetError == .sessionExpired { account = nil; showLogin = true }
        }
        runs[id]?.running = false
        await self.scan(id)
        if bethesda != nil, account != nil { await loadCreations() }
    }

    private func apply(_ event: UploadPipeline.Event, to id: UUID, title: String) {
        switch event {
        case .step(let step, let state): runs[id]?.states[step] = state
        case .registered(let contentID):
            update(id) { $0.target = .existing; $0.contentID = contentID; $0.contentTitle = title }
            save()                                              // must survive a crash
        case .bethesdaFinished: runs[id]?.bethesdaDone = true
        }
    }

    func cancel(_ id: UUID) { tasks[id]?.cancel() }
    func dismissRun(_ id: UUID) { if runs[id]?.running == false { runs[id] = nil } }
}

extension String {
    var trimmedSlash: String { count > 1 && hasSuffix("/") ? String(dropLast()) : self }
}
