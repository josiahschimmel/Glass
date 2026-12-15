/// Temporarily release the engine's criteria. The playback owner cancels the
/// returned task on exit or replacement, when an empty slot belongs to a new session.
public enum DisplayResync {
    @MainActor
    public static func begin<Criteria>(delay: Duration = .milliseconds(600),
                                       read: @escaping @MainActor () -> Criteria?,
                                       write: @escaping @MainActor (Criteria?) -> Void) -> Task<Void, Never>? {
        guard let original = read() else { return nil }
        write(nil)
        return Task { @MainActor in
            do { try await Task.sleep(for: delay) } catch { return }
            guard !Task.isCancelled, read() == nil else { return }
            write(original)
        }
    }
}
