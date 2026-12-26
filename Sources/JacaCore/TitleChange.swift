import Foundation

/// Gives an add-on on Bethesda.net another title.
/// A public add-on keeps its old title until the change is published, like in the official uploader.
public struct TitleChange: Sendable {
    public static let limit = 255

    public enum Outcome: Sendable, Equatable {
        /// Stored with the unpublished changes.
        case saved
        /// Everybody sees the new title.
        case published
        /// Stored, but not public yet, for this reason.
        case waiting(String)
    }

    let client: BnetClient
    let pollInterval: Duration
    let tries: Int
    public init(client: BnetClient, pollInterval: Duration = .seconds(3), tries: Int = 10) {
        self.client = client; self.pollInterval = pollInterval; self.tries = tries
    }

    /// Throws only if the title was not stored.
    public func run(_ creation: Creation, title: String, publish: Bool) async throws -> Outcome {
        try await client.rename(creation.id, to: title)
        guard publish else { return .saved }
        do {
            return try await makePublic(creation)
        } catch { return .waiting(error.localizedDescription) }
    }

    private func makePublic(_ creation: Creation) async throws -> Outcome {
        var status = try await client.status(of: creation.id)
        for _ in 0..<tries where status == .processing {
            try await Task.sleep(for: pollInterval)
            status = try await client.status(of: creation.id)
        }
        switch status {
        case .readyToPublish, .published: try await client.publish(creation.id)
        case .failed(let message): return .waiting(message)
        case .processing, .other: return .waiting(status.label)
        }
        // Publishing only starts another check, so look at what is public.
        for attempt in 0..<tries {
            if attempt > 0 { try await Task.sleep(for: pollInterval) }
            guard let now = try await client.creations().first(where: { $0.id == creation.id }) else { continue }
            if now.state == .published && now.title != creation.title { return .published }
            if case .failed(let message) = ContentStatus(now.status) { return .waiting(message) }
        }
        return .waiting(ContentStatus.processing.label)
    }
}
