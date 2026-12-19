import Foundation

/// Deadline independent of the speech framework. A stalled recognizer must
/// never hold the microphone UI or commit a stale result to a newer turn.
@MainActor
public final class TranscriptionDeadline {
    private var timer: Task<Void, Never>?
    private var active: UUID?

    public init() {}

    public func start(_ id: UUID, timeout: Duration = .seconds(5),
                      expired: @escaping @MainActor () -> Void) {
        cancel()
        active = id
        timer = Task { [weak self] in
            do { try await Task.sleep(for: timeout) } catch { return }
            guard let self, self.finish(id) else { return }
            expired()
        }
    }

    public func finish(_ id: UUID) -> Bool {
        guard id == active else { return false }
        cancel()
        return true
    }

    public func cancel() {
        active = nil
        timer?.cancel()
        timer = nil
    }
}
