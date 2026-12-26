import Foundation
import Testing
@testable import JacaCore

/// scripts/mock_bnet.py on a free port.
final class MockServer {
    let process = Process()
    let base: URL
    init() throws {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("scripts/mock_bnet.py")
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = [script.path]
        let out = Pipe()
        process.standardOutput = out
        try process.run()
        let port = String(decoding: out.fileHandleForReading.availableData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        base = URL(string: "http://127.0.0.1:\(port)")!
    }
    deinit { process.terminate() }

    func set(_ values: [String: Any]) async throws {
        var r = URLRequest(url: base.appendingPathComponent("_test"))
        r.httpMethod = "PUT"
        r.httpBody = try JSONSerialization.data(withJSONObject: values)
        _ = try await URLSession.shared.data(for: r)
    }
    func state() async throws -> JSON {
        try JSON(data: await URLSession.shared.data(from: base.appendingPathComponent("_test")).0)["platform"]["response"]
    }
    func calls(_ text: String) async throws -> Int {
        try await state()["log"].array!.filter { $0.string!.contains(text) }.count
    }
}

final class Events: @unchecked Sendable {
    private let lock = NSLock()
    private var all: [UploadPipeline.Event] = []
    func add(_ e: UploadPipeline.Event) { lock.withLock { all.append(e) } }
    var registered: String? { lock.withLock { all.compactMap { if case .registered(let id) = $0 { return id }; return nil }.last } }
    var published: Bool? { lock.withLock { all.compactMap { if case .bethesdaFinished(let p) = $0 { return p }; return nil }.last } }
    func last(_ step: UploadStep) -> StepState? {
        lock.withLock { all.compactMap { if case .step(step, let s) = $0 { return s }; return nil }.last }
    }
}

@Suite struct PipelineTests {
    let server: MockServer
    let store = MemoryStore()
    let client: BnetClient
    let pipeline: UploadPipeline
    let box: Sandbox
    let events = Events()

    init() async throws {
        server = try MockServer()
        client = BnetClient(base: server.base, key: "k", store: store)
        pipeline = UploadPipeline(client: client, pollInterval: .milliseconds(20), pollLimit: .seconds(5))
        box = try Sandbox()
        try box.write("P/Sample/Sample.addon", manifest)
        try box.write("P/Sample/Main.lua", "print(1)")
        _ = try await client.login(username: "tester", password: "test-password", remember: false)
    }

    func job(_ bethesda: UploadJob.Bethesda?, version: String = "1.2.0", github: UploadJob.GitHub? = nil) throws -> UploadJob {
        UploadJob(folder: try AddonFolder(url: box.url.appendingPathComponent("P/Sample")), excluded: [], version: version,
                  note: "説明\n2行目", bethesda: bethesda, github: github)
    }

    /// Turns P into a repository with a bare "GitHub" next to it.
    func makeRepository() async throws -> GitState {
        try await box.git("init", "-q", "--bare", "-b", "main", "hub.git")
        try await box.git("init", "-q", "-b", "main", at: "P")
        try await box.git("config", "user.name", "T", at: "P")
        try await box.git("config", "user.email", "t@example.com", at: "P")
        try await box.git("remote", "add", "origin", box.url.appendingPathComponent("hub.git").path, at: "P")
        return try #require(try await GitService().state(of: box.url.appendingPathComponent("P/Sample")))
    }

    func github(_ s: GitState, _ changes: [GitChange]? = nil) -> UploadJob.GitHub {
        .init(state: s, changes: changes ?? s.changes, message: "Sample 1.2.0\n\n説明", identity: .init(name: "", email: ""))
    }

    @Test func updateIsUploadedPublishedAndPushed() async throws {
        let existing = try #require(try await client.creations().first { $0.title == "PinkB's Reticle" })
        #expect(existing.state == .published)
        let repo = try await makeRepository()
        try await pipeline.run(try job(.init(target: .existing(existing.id), publish: true), github: github(repo)), emit: events.add)

        let state = try await server.state()
        let upload = try #require(state["uploads"].array?.first)
        #expect(upload["entries"].array?.compactMap(\.string) == ["Sample/Main.lua", "Sample/Sample.addon"])
        let releases = try await client.releases(of: existing.id)
        #expect(releases.first { $0.version == "1.2.0" }?.published == true)
        #expect(releases.first { $0.version == "1.2.0" }?.note == "説明\n2行目")
        #expect(events.published == true)
        #expect(try await box.git("log", "-1", "--format=%s", "main", at: "hub.git") == "Sample 1.2.0")
        #expect(try await box.git("status", "--porcelain", at: "P") == "")
    }

    @Test func newAddonIsRegisteredAndCanStayADraft() async throws {
        let new = NewCreation(title: "PB's Sample", category: "Utility", overview: "o", description: "d")
        try await pipeline.run(try job(.init(target: .new(new), publish: false)), emit: events.add)
        let id = try #require(events.registered)
        let mine = try #require(try await client.creations().first { $0.id == id })
        #expect(mine.state == .draft && mine.category == "Utility" && ContentStatus(mine.status) == .readyToPublish)
        #expect(events.published == false)
        try await client.publish(id)
        #expect(try await client.creations().first { $0.id == id }?.state == .published)
    }

    func creation(_ id: String) async throws -> Creation { try #require(try await client.creations().first { $0.id == id }) }

    @Test(arguments: [0, 2])
    func publicTitleIsChangedAndPublished(delay: Int) async throws {
        try await server.set(["publish_delay": delay])
        let old = try #require(try await client.creations().first { $0.title == "PinkB's Reticle" })
        let change = TitleChange(client: client, pollInterval: .milliseconds(10))
        #expect(try await change.run(old, title: "PinkB's Reticle & More", publish: true) == .published)
        let new = try await creation(old.id)
        #expect(new.title == "PinkB's Reticle & More" && new.state == .published && new.category == old.category)
        #expect(try await client.releases(of: old.id).map(\.version) == ["1.0.0"])
    }

    @Test func titleCanWaitForTheNextPublishing() async throws {
        let old = try #require(try await client.creations().first { $0.title == "PinkB's Reticle" })
        let change = TitleChange(client: client, pollInterval: .milliseconds(10))
        #expect(try await change.run(old, title: "New", publish: false) == .saved)
        let waiting = try await creation(old.id)
        #expect(waiting.title == "New" && waiting.state == .changed && waiting.canPublish)
        #expect(try await server.calls("/publish") == 0)
        try await client.publish(old.id)
        #expect(try await creation(old.id).title == "New")
    }

    @Test func refusedTitleChangesNothingAndSlowPublishingIsReported() async throws {
        let old = try #require(try await client.creations().first { $0.title == "PinkB's Reticle" })
        let change = TitleChange(client: client, pollInterval: .milliseconds(5), tries: 2)
        await #expect(throws: BnetError.self) { try await change.run(old, title: "badword", publish: true) }
        #expect(try await creation(old.id) == old)
        try await server.set(["publish_delay": 50])
        #expect(try await change.run(old, title: "New", publish: true) == .waiting("検査中"))
        try await client.unpublish(old.id)                          // a withdrawn add-on is renamed but stays hidden
        let hidden = try await creation(old.id)
        #expect(try await change.run(hidden, title: "Hidden", publish: false) == .saved)
        let renamed = try await creation(old.id)
        #expect(renamed.title == "Hidden" && !renamed.isPublic)
    }

    @Test func olderVersionIsRefusedBeforeAnythingIsSent() async throws {
        let id = try #require(try await client.creations().first { $0.title == "PinkB's Tetris" }).id       // 1.16.0 is public
        await #expect(throws: UploadError.versionOlder("1.9.0", latest: "1.16.0")) {
            try await pipeline.run(try job(.init(target: .existing(id), publish: true), version: "1.9.0"), emit: events.add)
        }
        #expect(try await client.releases(of: id).count == 2)
        #expect(try await server.calls("/upload") == 0)
    }

    @Test(arguments: [("1.9", "1.10", true), ("1.10", "1.9", false), ("1.2", "1.2.0", false), ("v1.1", "1.2 beta", true),
                      ("0.9.9", "1", true), ("2.0", "1.99.99", false), ("beta", "1.0", false), ("1.0", "final", false)])
    func versionsAreComparedByNumber(version: String, other: String, older: Bool) {
        #expect(VersionOrder.isOlder(version, than: other) == older)
    }

    @Test(arguments: ["STATUS_BINARY_PASSED", "STATUS_SUCCESS"])
    func publicAddonCanBeWithdrawnAndPublishedAgain(status: String) async throws {
        try await server.set(["unpublished_status": status])
        func reticle() async throws -> Creation { try #require(try await client.creations().first { $0.title == "PinkB's Reticle" }) }
        let before = try await reticle()
        #expect(before.isPublic && before.canUnpublish && !before.canPublish)
        try await client.unpublish(before.id)
        let withdrawn = try await reticle()                         // still listed, whatever the status
        #expect(withdrawn.state == .draft && withdrawn.canPublish && !withdrawn.canUnpublish)
        #expect(try await client.releases(of: before.id).map(\.version) == ["1.0.0"])
        await #expect(throws: BnetError.self) { try await client.unpublish(before.id) }
        try await client.publish(before.id)
        #expect(try await reticle().state == .published)
    }

    @Test func releaseWaitingToBePublishedBlocksWithdrawing() async throws {
        let id = try #require(try await client.creations().first { $0.title == "PinkB's Reticle" }).id
        try await pipeline.run(try job(.init(target: .existing(id), publish: false)), emit: events.add)
        let mine = try #require(try await client.creations().first { $0.id == id })
        #expect(mine.state == .changed && mine.canPublish && !mine.canUnpublish)
    }

    @Test func publishedVersionIsRefusedAndDraftNeedsConsent() async throws {
        let id = try #require(try await client.creations().first { $0.title == "PinkB's Reticle" }).id
        await #expect(throws: UploadError.versionExists("1.0.0")) {
            try await pipeline.run(try job(.init(target: .existing(id), publish: true), version: "1.0.0"), emit: events.add)
        }
        _ = try await client.createRelease(contentID: id, version: "1.2.0", note: "")
        await #expect(throws: UploadError.draftExists("1.2.0")) {
            try await pipeline.run(try job(.init(target: .existing(id), publish: true)), emit: events.add)
        }
        try await pipeline.run(try job(.init(target: .existing(id), publish: true, replaceDraft: true)), emit: events.add)
        #expect(try await client.releases(of: id).filter { $0.version == "1.2.0" }.count == 1)
    }

    @Test func failedCheckIsNotPublishedOrPushed() async throws {
        try await server.set(["fail_check": true])
        let id = try #require(try await client.creations().first).id
        let repo = try await makeRepository()
        await #expect(throws: UploadError.self) {
            try await pipeline.run(try job(.init(target: .existing(id), publish: true), github: github(repo)), emit: events.add)
        }
        #expect(try await server.calls("/publish") == 0)
        #expect(events.last(.commit) == nil)
        #expect(try await box.git("branch", at: "hub.git") == "")
    }

    @Test func unusableRepositoryStopsBeforeBethesda() async throws {
        let id = try #require(try await client.creations().first).id
        var repo = try await makeRepository()
        try await box.git("clone", "-q", "hub.git", "other")
        try box.write("other/a", "1")
        for args in [["add", "a"], ["-c", "user.name=O", "-c", "user.email=o@example.com", "commit", "-qm", "o"], ["push", "-q", "origin", "HEAD:main"]] {
            #expect(try await Shell.run(Shell.find("git")!, args, cwd: box.url.appendingPathComponent("other")).status == 0)
        }
        repo = try #require(try await GitService().state(of: repo.root))
        await #expect(throws: GitError.behind(1)) {
            try await pipeline.run(try job(.init(target: .existing(id), publish: true), github: github(repo)), emit: events.add)
        }
        #expect(try await server.calls("release-notes") == 0)
    }

    @Test func onlyChosenChangesAreCommitted() async throws {
        try box.write("P/日本語 メモ.md")
        try box.write("P/.env", "SECRET=1")
        try box.write("P/gone.txt")
        var repo = try await makeRepository()
        #expect(repo.changes.filter(\.looksSecret).map(\.path) == [".env"])
        let git = try GitService()
        try await git.commit(repo.changes.filter { !$0.looksSecret }, message: "first", state: repo, identity: .init(name: "", email: ""))
        repo = try #require(try await git.state(of: repo.root))
        #expect(repo.changes.map(\.path) == [".env"] && repo.unpushed == 1)
        // A deletion, staged and unstaged, next to an unrelated staged file.
        try await box.git("rm", "-q", "gone.txt", at: "P")
        try FileManager.default.removeItem(at: box.url.appendingPathComponent("P/日本語 メモ.md"))
        try await box.git("add", ".env", at: "P")
        repo = try #require(try await git.state(of: repo.root))
        try await git.commit(repo.changes.filter { $0.kind == .deleted }, message: "second", state: repo, identity: .init(name: "", email: ""))
        #expect(try await box.git("ls-tree", "-r", "--name-only", "HEAD", at: "P") == "Sample/Main.lua\nSample/Sample.addon")
        #expect(try await box.git("status", "--porcelain", at: "P") == "A  .env")
    }

    @Test func largeFilesGoInPartsAndSurviveServerErrors() async throws {
        try await server.set(["fail_put": 1])
        var bytes = Data(count: 12_000_000)
        bytes.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        try bytes.write(to: box.url.appendingPathComponent("P/Sample/big.dds"))
        let id = try #require(try await client.creations().first).id
        try await pipeline.run(try job(.init(target: .existing(id), publish: true)), emit: events.add)
        #expect(try await server.calls("PUT s3") == 4)          // three parts, one of them twice
        #expect(events.published == true)
    }

    @Test func sessionIsRenewedOnceAndExpiryIsReported() async throws {
        try await server.set(["ttl": 200])                       // under five minutes: renew on the next call
        _ = try await client.login(username: "tester", password: "test-password", remember: false)
        try await server.set(["ttl": 7200])
        let shared = client
        async let a = shared.creations()
        async let b = shared.creations()
        _ = try await (a, b)
        #expect(try await server.calls("refresh-session") == 1)

        try await server.set(["ttl": -10])
        _ = try await client.login(username: "tester", password: "test-password", remember: false)
        #expect(await client.account() == nil)
        await #expect(throws: BnetError.sessionExpired) { try await client.creations() }
        _ = try await client.login(username: "tester", password: "test-password", remember: true)
        try await server.set(["ttl": 7200])
        #expect(try await client.creations().count == 2)         // signed in again with the saved password
        await #expect(throws: BnetError.self) { try await client.login(username: "tester", password: "no", remember: false) }
        await client.logout()
        #expect(store.read("session") == nil && store.read("password") == nil)
    }
}
